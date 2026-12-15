import Foundation
import AVFoundation

extension JournalTests {
    static func testParts(_ store: Journal) throws {
        let sampleRate = 48000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        samples.frameLength = samples.frameCapacity
        for frame in 0..<Int(samples.frameLength) {
            samples.floatChannelData![0][frame] = Float(sin(Double(frame) * 440 * 2 * .pi / sampleRate)) * 0.1
        }
        var clip = Entry(.voice, title: "分段恢复")
        clip.markers = [0.2, 1.25, 2.99, 3.5]
        clip.checkIns = [.init(offset: 3.2, observedAt: Date(), feeling: "未完成")]
        try store.create(clip)
        let writer = PartWriter(journal: store, id: clip.id, limit: 0.99)
        for _ in 0..<14 { writer.submit(samples) }
        writer.flush()
        try check(!writer.status.failed && writer.status.parts == 2, "rotate and flush partial file on pause")
        writer.submit(samples)
        try check(abs(writer.status.time - 1.4) < 0.001, "ignore samples while paused")
        writer.resume()
        for _ in 0..<16 { writer.submit(samples) }
        writer.flush()
        try check(writer.status.parts == 4, "resume into a new file")
        try Data([0,1,2]).write(to: store.partURL(clip.id, 4))
        let recovered = try store.read().first { $0.id == clip.id }!
        print("Playback durations", recovered.durations)
        try check(recovered.interrupted && recovered.durations.count == 4, "recover four closed parts after damaged tail")
        try check(abs(recovered.seconds - 3) < 0.15, "elapsed time measures audio, excluding pauses")
        try check(recovered.markers.count == 3 && recovered.checkIns.isEmpty, "trim unplayable marks")
        let boundary = recovered.durations[0]
        try check(PlaybackPoint.locate(boundary, in: recovered.durations)?.index == 1, "seek at part boundary")
        let point = PlaybackPoint.locate(1.25, in: recovered.durations)!
        try check(point.index == 1 && point.local + point.start == 1.25, "seek to a marker across files")
        try check(PlaybackPoint.locate(recovered.seconds, in: recovered.durations) == nil, "stop at exact end")
        let oldJSON = try JSONEncoder().encode(clip)
        let legacy = try JSONDecoder().decode(Entry.self, from: oldJSON)
        try check(legacy.partDurations == nil, "decode legacy metadata")
        try store.remove(clip.id)
        try check(!FileManager.default.fileExists(atPath: store.partURL(clip.id, 4).path), "remove damaged tail too")
    }
}

extension JournalTests {
    static func longRecording(_ store: Journal) throws {
        let clip = Entry(.voice, title: "30 min synthetic recording")
        try store.create(clip)
        defer { try? store.remove(clip.id) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<2 {
            for i in 0..<4410 {
                buffer.floatChannelData![channel][i] = Float(sin(Double(i) * 440 * 2 * .pi / 44100)) * 0.1
            }
        }
        let writer = PartWriter(journal: store, id: clip.id)
        // Run faster than real time, without outrunning the bounded writer.
        let deadline = Date().addingTimeInterval(240)
        for second in 1...1800 {
            for _ in 0..<10 { writer.submit(buffer) }
            while writer.status.time < Double(second) - 0.001 {
                guard !writer.status.failed, Date() < deadline else { throw JournalError.damaged }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        writer.flush()
        try check(!writer.status.failed, "30-minute accelerated stereo encoding")
        let saved = try store.finalize(clip, interrupted: false)
        print("30-minute sample", saved.seconds, "seconds in", saved.durations.count, "files")
        try check(abs(saved.seconds - 1800) < 0.1 && !saved.interrupted, "complete 30 minutes with no timeline drift")
        try check(saved.durations.allSatisfy { $0 > 0 && $0 < 46 }, "all files bounded")
        let reloaded = try store.read().first { $0.id == clip.id }!
        for second in 0..<1800 {
            let point = PlaybackPoint.locate(Double(second), in: reloaded.durations)!
            guard point.local >= 0, point.local < reloaded.durations[point.index],
                  abs(point.start + point.local - Double(second)) < 0.001 else { throw JournalError.damaged }
        }
        print("PASS seek map at every second after reopening")
    }
}
