import Foundation

extension JournalTests {
    static func testVoiceImport(_ store: Journal) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        try check((try? VoiceImport(url: url)) == nil, "reject invalid M4A")
        try tone(url)
        // The URL was just reused. Cached file size belongs to the invalid file.
        let file = try VoiceImport(url: url)
        let now = Date()
        let start = now.addingTimeInterval(-15 * 86400)
        let item = try store.importVoice(file, title: "散步自述", start: start, watch: true,
                                         temporary: true, now: now)
        try check(item.start == start && item.expires == now.addingTimeInterval(7 * 86400),
                  "retention starts at import, timeline at capture")
        try check(store.read().first?.importedFromWatch == true && item.transcript == nil,
                  "preserve explicit watch source, no automatic speech recognition")
        try check(Data(contentsOf: store.audio(item.id)) == file.bytes, "copy verified original bytes")
        do {
            _ = try store.importVoice(file, title: "same bytes", start: start, watch: false, temporary: false)
            fatalError("duplicate import")
        } catch VoiceImportError.duplicate { print("PASS reject repeated audio regardless of title") }
        try store.remove(item.id)
        try check(Data(contentsOf: url) == file.bytes && store.read().isEmpty, "delete local copy only")
    }
}
