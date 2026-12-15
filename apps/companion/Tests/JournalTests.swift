import Foundation
import AVFoundation

// Synthetic fixtures only. --extended also exercises TLS over loopback without Bonjour.
@main
struct JournalTests {
    static func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try value() else { fatalError(label) }
        print("PASS", label)
    }

    static func tone(_ url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<44100 {
            buffer.floatChannelData![0][i] = Float(sin(Double(i) * 440 * 2 * .pi / 44100)) * 0.1
        }
        try file.write(from: buffer)
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Journal(root: root)
        try testReview(store)
        try testDayTrace()
        try testEvening(store)
        try testLongReview()
        try testDelivery(store)
        try testQuestions(store)
        try testActivity(store)
        try testWeek()
        try testRecall()
        try await testTransfer(store, loopback: CommandLine.arguments.contains("--extended") || CommandLine.arguments.contains("--loopback"))
        try testWatch(store)
        try testVoiceImport(store)
        try testParts(store)
        try await testSpeech(store)
        if CommandLine.arguments.contains("--extended") { try longRecording(store) }
        let now = Date(timeIntervalSince1970: 1800000000)
        var clip = Entry(.voice, title: "个人口述", start: now)
        clip.markers = [0.2, 0.75]
        clip.checkIns = [.init(offset: 0.5, observedAt: now.addingTimeInterval(3), feeling: "放松")]
        try store.create(clip)
        try check(store.read(excluding: clip.id).isEmpty, "ignore active recording")
        try tone(store.audio(clip.id))
        var finished = try store.finalize(clip, interrupted: false)
        try check((0.98...1.12).contains(finished.seconds), "decode local AAC and measure duration")
        finished.feeling = "放松"
        try store.update(finished)
        let opened = try Journal(root: root)
        try check(opened.read(now: now) == [finished], "reopen with original markers and feeling")
        try check(opened.read(now: now).first?.checkIns.first?.offset == 0.5,
                  "preserve check-in playback position independently of wall clock")
        let broken = Entry(.note, title: "损坏的样本")
        try store.create(broken)
        let json = root.appendingPathComponent(broken.id.uuidString).appendingPathComponent("entry.json")
        try Data([0xff]).write(to: json)
        var warned = false
        let readable = try opened.read(now: now) { warned = true }
        try check(warned && readable == [finished], "report unreadable record without hiding healthy recordings")
        try store.remove(broken.id)
        let player = try AVAudioPlayer(contentsOf: opened.audio(clip.id))
        player.currentTime = 0.75
        try check(abs(player.currentTime - 0.75) < 0.05, "seek to a marker without audio output")

        var block = Entry(.desktop, title: "修改注册页", start: now.addingTimeInterval(-3600), temporary: true)
        block.feeling = "不得导出的备注"
        block.seconds = 1200
        let bytes = try DesktopSummary.encode(block)
        try check(!String(decoding: bytes, as: UTF8.self).contains("备注"), "export includes only approved fields")
        try check((try? DesktopSummary.encode(finished)) == nil, "never export voice as activity")
        let imported = try DesktopSummary.decode(bytes, now: now)
        try store.create(imported)
        try check(opened.read(now: now).map(\.id) == [clip.id, block.id], "combined timeline order")
        do { try store.create(imported); fatalError("overwrote an existing entry") }
        catch JournalError.duplicate { print("PASS duplicate import") }
        try check((try? DesktopSummary.decode(Data([0x7b]), now: now)) == nil, "invalid format")
        try check((try? DesktopSummary.decode(bytes, now: now.addingTimeInterval(7 * 86400))) == nil, "reject stale import")
        try check((try? DesktopSummary.decode(bytes, now: now.addingTimeInterval(-7200))) == nil, "reject future activity")
        try check((try? DesktopSummary.decode(Data(count: 16385), now: now)) == nil, "reject oversized file")
        let recovery = Entry(.voice, title: "中断", start: now, temporary: true)
        try store.create(recovery)
        try tone(store.audio(recovery.id))
        try check(opened.read(now: now).contains { $0.id == recovery.id && $0.interrupted && $0.seconds > 0 },
                  "recover playable draft")
        let incomplete = Entry(.voice, title: "空文件", start: now)
        try store.create(incomplete)
        try check(store.read(now: now).contains { $0.id == incomplete.id && $0.interrupted && $0.seconds == 0 },
                  "unplayable draft remains visible for deletion")
        try store.remove(incomplete.id)
        try check(store.read(now: now.addingTimeInterval(7 * 86400)) == [finished], "expire temporary entries only")
        try check(!FileManager.default.fileExists(atPath: store.audio(recovery.id).path), "expired audio removed")
        try store.remove(clip.id)
        try check(opened.read().isEmpty && !FileManager.default.fileExists(atPath: opened.audio(clip.id).path),
                  "delete source and metadata")
    }
}
