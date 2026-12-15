import Foundation

extension JournalTests {
    @MainActor static func testTransfer(_ sender: Journal, loopback: Bool) async throws {
        let receiver = try Journal(root: sender.root.appendingPathComponent("Receiver"))
        defer { try? FileManager.default.removeItem(at: receiver.root) }
        let now = Date()
        let note = Entry(.note, title: "一条随记", start: now.addingTimeInterval(-120))
        var voice = Entry(.voice, title: "分段测试", start: now.addingTimeInterval(-90), temporary: true)
        voice.feeling = "私密自述"
        voice.markers = [0.3]
        voice.checkIns = [.init(offset: 1.2, observedAt: now, feeling: "另一种感受")]
        voice.transcript = Transcript(locale: "zh-CN", total: 2, completed: 2, lines: [.init(offset: 1.3, text: "原话")])
        voice.endedAt = now
        voice.importedFromWatch = true
        voice.pairedWatch = true
        var memory = Entry(.memory, title: "一句记忆", start: now)
        memory.sourceID = voice.id
        memory.sourceOffset = 1.3
        var desktop = Entry(.desktop, title: "电脑摘要", start: now.addingTimeInterval(-200), temporary: true)
        desktop.seconds = 100
        let items = [note, memory, desktop, voice]
        for item in items { try sender.create(item) }
        defer { for item in items { try? sender.remove(item.id) } }
        try tone(sender.audio(voice.id))
        try tone(sender.partURL(voice.id, 1))
        voice = try sender.finalize(voice, interrupted: false)
        let selected = [note, memory, desktop, voice]
        let plain = try sender.package(selected)
        let preview = try TransferBatch.preview(plain)
        let record = preview.last!.item
        try check(preview.count == 4 && record.durations.count == 2 && record.endedAt == now, "decode four entry types and segmented audio")
        try check(record.transcript == nil && record.feeling.isEmpty && record.checkIns.isEmpty,
                  "exclude transcript and feelings by default")
        try check(preview[1].item.sourceID == nil && record.pairedWatch == nil && record.importedFromWatch == true,
                  "strip private source links and watch pairing authority")
        let optIn = try sender.package(selected, includeText: true, includeFeelings: true)
        let all = try TransferBatch.preview(optIn)
        try check(all.last?.item.transcript == voice.transcript && all.last?.item.checkIns == voice.checkIns,
                  "preserve selected transcript and feelings")
        try check((try? TransferBatch.preview(Data(plain.dropLast()))) == nil, "reject truncated batch")
        try check((try? TransferBatch.preview(plain, now: voice.expires!)) == nil, "reject expired batch")
        try check((try? sender.package(Array(repeating: note, count: 21))) == nil, "enforce sender batch limit")
        let duplicate = try sender.package([note, note])
        try check((try? TransferBatch.preview(duplicate)) == nil, "reject duplicate identifiers in a batch")
        let junk = TransferBatch.Record(voice, audio: [Data([1,2,3])], includeText: false, includeFeelings: false)
        try check((try? junk.entry(now: Date())) == nil, "reject unreadable transferred audio")
        try check(receiver.accept([all.last!], now: voice.expires!).failed == 1 && (try receiver.read()).isEmpty,
                  "recheck expiry between preview and confirm")
        try check(receiver.accept(all).saved == 4 && (try receiver.read()).count == 4, "commit a verified batch only on approval")
        try check(try Data(contentsOf: receiver.partURL(voice.id, 1)) == Data(contentsOf: sender.partURL(voice.id, 1)),
                  "second audio part survives transfer byte for byte")
        var edited = record
        edited.title = "手机上的新标题"
        try receiver.update(edited)
        try check(receiver.accept(all).skipped == 4 && (try receiver.read()).contains(edited),
                  "skip existing identifiers without overwriting edits")
        for item in items { try receiver.remove(item.id) }
        let pin = PairCode()
        try check(PairCode(pin.formatted.lowercased())?.formatted == pin.formatted && PairCode("bad") == nil,
                  "normalize full-length pairing code only")
        guard loopback else { return }

        let host = Nearby()
        let client = Nearby()
        defer { host.reset(); client.reset() }
        func wait(_ test: () -> Bool) async throws {
            for _ in 0..<300 {
                if test() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            print("Timed out", host.phase, host.status, client.phase, client.status)
            throw TransferError.missing
        }
        func connect(wrong: Bool = false) async throws {
            try host.receive(loopback: true)
            try await wait { host.port != nil && !host.code.isEmpty }
            let code = wrong ? PairCode().formatted : host.code
            try client.send(optIn, count: 4, code: code, loopbackPort: host.port!)
        }
        try await connect(wrong: true)
        try await wait { client.phase == .finished }
        try check(client.result == nil && host.incoming.isEmpty && (try receiver.read()).isEmpty,
                  "TLS rejects a mismatched one-time code")
        try await connect()
        try await wait { host.phase == .preview }
        host.reset()
        try await wait { client.phase == .finished }
        try check(client.result == nil && (try receiver.read()).isEmpty, "cancel preview without persisting or acknowledging")
        try await connect()
        try await wait { host.phase == .preview }
        try check(client.result == nil && (try receiver.read()).isEmpty, "no acknowledgement before approval")
        host.confirm([voice.id, note.id], store: receiver)
        try await wait { client.phase == .finished }
        try check(client.result == TransferResult(saved: 2, skipped: 2) && (try receiver.read()).count == 2,
                  "loopback TLS delivers selected audio and returns exact save counts")
    }
}
