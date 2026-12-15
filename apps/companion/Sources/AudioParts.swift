import Foundation
import AVFoundation

struct PlaybackPoint: Equatable {
    let index: Int
    let start: Double
    let local: Double

    static func locate(_ offset: Double, in durations: [Double]) -> Self? {
        guard offset.isFinite else { return nil }
        let target = max(0, offset)
        var start = 0.0
        for (index, duration) in durations.enumerated() {
            guard duration > 0, duration.isFinite else { return nil }
            if target < start + duration {
                return Self(index: index, start: start, local: target - start)
            }
            start += duration
        }
        return nil
    }
}

extension Entry {
    var durations: [Double] { partDurations ?? (seconds > 0 ? [seconds] : []) }
}

extension Journal {
    func partURL(_ id: UUID, _ index: Int) -> URL {
        if index == 0 { return audio(id) } // includes the original single-file format
        return audio(id).deletingLastPathComponent().appendingPathComponent("part-\(index).m4a")
    }

    func availableParts(_ id: UUID) -> (seconds: [Double], damaged: Bool) {
        var parts: [Double] = []
        while true {
            let url = partURL(id, parts.count)
            guard FileManager.default.fileExists(atPath: url.path) else { return (parts, false) }
            guard let duration = try? AVAudioPlayer(contentsOf: url).duration,
                  duration > 0, duration.isFinite else { return (parts, true) }
            parts.append(duration)
        }
    }
}

// One input tap stays connected across file boundaries. A bounded queue keeps
// encoding off the audio callback and fails visibly if storage can't keep up.
final class PartWriter: @unchecked Sendable {
    private let journal: Journal
    private let id: UUID
    private let limit: Double
    private let queue = DispatchQueue(label: "me.helpmebe.audio.writer")
    private let slots = DispatchSemaphore(value: 32)
    private let gate = NSLock()
    private var accepting = true
    private var failed = false
    private var snapshot: (time: Double, parts: Int) = (0, 0)

    // Only the serial writer queue may touch these properties.
    private var file: AVAudioFile?
    private var duration = 0.0
    private var committed = 0.0
    private var index = 0

    init(journal: Journal, id: UUID, limit: Double = 45) {
        self.journal = journal
        self.id = id
        self.limit = limit
    }

    var status: (time: Double, parts: Int, failed: Bool) {
        gate.withLock { (snapshot.time, snapshot.parts, failed) }
    }

    func submit(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        gate.lock()
        defer { gate.unlock() }
        guard accepting, !failed else { return }
        guard let source = buffer.floatChannelData, !buffer.format.isInterleaved,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let dest = copy.floatChannelData, slots.wait(timeout: .now()) == .success else {
            failed = true
            return
        }
        copy.frameLength = buffer.frameLength
        for channel in 0..<Int(buffer.format.channelCount) {
            dest[channel].update(from: source[channel], count: Int(buffer.frameLength))
        }
        queue.async { [self] in
            defer { slots.signal() }
            guard !status.failed else { return }
            do { try append(copy) }
            catch { gate.withLock { failed = true } }
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) throws {
        if file == nil {
            file = try AVAudioFile(forWriting: journal.partURL(id, index), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: buffer.format.sampleRate,
                AVNumberOfChannelsKey: Int(buffer.format.channelCount), AVEncoderBitRateKey: 64000
            ])
        }
        guard let file, file.processingFormat.sampleRate == buffer.format.sampleRate,
              file.processingFormat.channelCount == buffer.format.channelCount else {
            throw JournalError.damaged
        }
        try file.write(from: buffer)
        duration += Double(buffer.frameLength) / buffer.format.sampleRate
        gate.withLock { snapshot = (committed + duration, index) }
        if duration >= limit { closePart() }
    }

    private func closePart() {
        guard file != nil else { return }
        file = nil
        committed += duration
        duration = 0
        index += 1
        gate.withLock { snapshot = (committed, index) }
    }

    func flush() {
        gate.withLock { accepting = false }
        queue.sync { closePart() }
    }

    func resume() { gate.withLock { accepting = true } }
}

@MainActor
final class Capture {
    private let engine = AVAudioEngine()
    let writer: PartWriter
    private var installed = false
    var running: Bool { engine.isRunning }

    init(journal: Journal, id: UUID) {
        writer = PartWriter(journal: journal, id: id)
    }

    func start() throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw JournalError.damaged }
        node.installTap(onBus: 0, bufferSize: 4096, format: nil) { [writer] buffer, _ in
            writer.submit(buffer)
        }
        installed = true
        do { try engine.start() }
        catch { stop(); throw error }
    }

    func pause() {
        engine.pause()
        writer.flush()
    }

    func resume() throws {
        writer.resume()
        try engine.start()
    }

    func stop() {
        if installed {
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        engine.stop()
        writer.flush()
    }
}
