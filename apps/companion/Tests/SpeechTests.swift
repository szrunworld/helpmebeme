import Foundation

@MainActor
private final class ScriptedSpeech: SpeechService {
    var indices: [Int] = []
    var failAt: Int?
    var beforeResult: (() -> Void)?
    var cancelled = false
    var deny = false
    func authorize(locale: String) async throws {
        if deny { throw SpeechFailure.denied }
    }
    func recognize(_ slice: SpeechSlice, url: URL, legacyLongFile: Bool) async throws -> [Transcript.Line] {
        indices.append(slice.part)
        if slice.part == failAt { throw SpeechFailure.timeout }
        beforeResult?()
        return [.init(offset: slice.offset, text: "听写片段 \(slice.part)")]
    }
    func cancel() { cancelled = true }
}

extension JournalTests {
    @MainActor
    static func testSpeech(_ store: Journal) async throws {
        let slices = SpeechSlice.make([105, 12.5])
        try check(slices.map(\.offset) == [0, 50, 100, 105], "split legacy file; preserve global offsets")
        try check(slices.map(\.duration) == [50, 50, 5, 12.5], "bound legacy requests without overlap")
        let text = "想试一次。明天再聊！"
        let lines = Transcript.group(text, words: [
            .init(start: 0.2, duration: 0.4, range: NSRange(location: 0, length: 4)),
            .init(start: 0.9, duration: 0.8, range: NSRange(location: 5, length: 4))
        ], slice: slices[1])
        try check(lines.map(\.text) == ["想试一次。", "明天再聊！"] && lines.map(\.offset) == [50.2, 50.9],
                  "Chinese punctuation and time mapping")
        let english = "An idea 💡 for later"
        let words: [Transcript.Word] = ["An", "idea", "for", "later"].enumerated().map { index, word in
            .init(start: [0.0, 0.3, 3, 3.4][index], duration: 0.2, range: (english as NSString).range(of: word))
        }
        let grouped = Transcript.group(english, words: words, slice: slices[0])
        try check(grouped.map(\.text) == ["An idea 💡", "for later"], "preserve spacing, emoji and pause boundaries")
        try check(Transcript.group("  ", words: [], slice: slices[0]).isEmpty, "ignore silent slices")

        let model = AudioJournal(store: store)
        var clip = Entry(.voice, title: "模拟听写")
        clip.seconds = 90
        clip.partDurations = [45, 45]
        try model.save(clip)
        let denied = ScriptedSpeech()
        denied.deny = true
        await model.transcribe(clip, locale: "zh-CN", using: denied)?.value
        try check(denied.indices.isEmpty && model.items.first?.transcript == nil, "no audio on denied authorization")
        let first = ScriptedSpeech()
        first.failAt = 1
        await model.transcribe(clip, locale: "zh-CN", using: first)?.value
        let partial = try store.read()[0]
        try check(partial.transcript?.completed == 1 && model.transcribing == nil, "save partial text before timeout")
        let reopened = AudioJournal(store: store)
        let second = ScriptedSpeech()
        await reopened.transcribe(partial, locale: "zh-CN", using: second)?.value
        try check(second.indices == [1], "resume at the first uncommitted file after restart")
        try check(store.read()[0].transcript?.lines.map(\.offset) == [0, 45], "no duplicate lines after resuming")
        reopened.clearTranscript(clip.id)
        try check(store.read()[0].transcript == nil, "erase the transcript independently")
        let cancelled = ScriptedSpeech()
        cancelled.beforeResult = { reopened.cancelSpeech() }
        await reopened.transcribe(clip, locale: "en-US", using: cancelled)?.value
        try check(cancelled.cancelled && reopened.items[0].transcript == nil, "discard late result after cancellation")
        let deleted = ScriptedSpeech()
        deleted.beforeResult = { reopened.remove(clip) }
        await reopened.transcribe(clip, locale: "en-US", using: deleted)?.value
        try check(store.read().isEmpty && deleted.cancelled, "late callback cannot revive deleted entry")
    }
}
