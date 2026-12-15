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
        try check(receiver.receiveRecords([all.last!], selected: [voice.id], now: voice.expires!) == [.expired] && (try receiver.read()).isEmpty,
                  "recheck expiry between preview and confirm")
        try check(receiver.receiveRecords(all, selected: Set(all.map(\.id))) == Array(repeating: .saved, count: 4) && (try receiver.read()).count == 4, "commit a verified batch only on approval")
        try check(try Data(contentsOf: receiver.partURL(voice.id, 1)) == Data(contentsOf: sender.partURL(voice.id, 1)),
                  "second audio part survives transfer byte for byte")
        try check(receiver.receiveRecords(all, selected: []) == Array(repeating: .declined, count: 4),
                  "a declined item never discloses whether the receiver has it")
        try check(receiver.receiveRecords(preview, selected: [voice.id]).last == .matched &&
                  (try receiver.read()).first(where: { $0.id == voice.id })?.feeling == voice.feeling,
                  "compare only supplied fields and preserve receiver-only feelings")
        var wrongTiming = all.last!.item
        wrongTiming.partDurations = [0.1, wrongTiming.seconds - 0.1]
        try receiver.update(wrongTiming)
        try check(receiver.receiveRecords(all, selected: [voice.id]).last == .conflict,
                  "inconsistent local segment timing cannot pass as a matching audio copy")
        try receiver.update(all.last!.item)
        let part = receiver.partURL(voice.id, 1)
        let original = try Data(contentsOf: part)
        try Data(original.dropLast()).write(to: part)
        try check(receiver.receiveRecords(all, selected: [voice.id]).last == .conflict &&
                  (try Data(contentsOf: part)) == Data(original.dropLast()),
                  "never acknowledge or overwrite a damaged stored audio part")
        try original.write(to: part)
        try Data().write(to: receiver.deletionMarker(voice.id))
        try check(receiver.receiveRecords(all, selected: [voice.id]).last == .conflict,
                  "a watch deletion marker blocks even an otherwise matching receipt")
        try FileManager.default.removeItem(at: receiver.deletionMarker(voice.id))
        try check(try sender.package(selected, includeText: true, includeFeelings: true) != optIn,
                  "fresh attempt identifier distinguishes retries of the same batch")
        var edited = record
        edited.title = "手机上的新标题"
        try receiver.update(edited)
        try check(receiver.receiveRecords(all, selected: Set(all.map(\.id))) == [.matched,.matched,.matched,.conflict] && (try receiver.read()).contains(edited),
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
        func connect(wrong: Bool = false, payload: Data? = nil,
                     handler: @escaping @MainActor (TransferReceipt) -> Void = { _ in }) async throws {
            try host.receive(loopback: true)
            try await wait { host.port != nil && !host.code.isEmpty }
            let code = wrong ? PairCode().formatted : host.code
            try client.send(payload ?? optIn, count: 4, code: code, loopbackPort: host.port!, onReceipt: handler)
        }
        try host.receive(loopback: true)
        try await wait { host.port != nil && !host.code.isEmpty }
        try client.send(optIn, count: 4, code: host.code, loopbackPort: host.port!, validUntil: .distantPast)
        try await wait { client.phase == .finished }
        try check(client.status.contains("到期") && client.receipt == nil && host.incoming.isEmpty,
                  "expiry while connecting blocks transmission before the first payload frame")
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
        try check(client.receipt?.outcomes == [.saved, .declined, .declined, .saved],
                  "ordered receipt identifies the actual records approved for saving")

        // Simulate loss after the commit and before the return frame.
        let lost = try RetrySelection(ids: selected.map(\.id))
        try sender.rememberRetry(lost)
        try await connect { receipt in try? sender.settleRetry(lost, receipt: receipt) }
        try await wait { host.phase == .preview }
        _ = receiver.receiveRecords(host.incoming, selected: [memory.id])
        host.reset()
        try await wait { client.phase == .finished }
        let restarted = try Journal(root: sender.root)
        try check(client.receipt == nil && (try restarted.retrySelection()) == lost &&
                  (try receiver.read()).count == 3, "disconnect after commit retains pending selection across restart")
        let next = try RetrySelection(ids: lost.ids)
        try restarted.rememberRetry(next)
        let fresh = try sender.package(selected, includeText: true, includeFeelings: true)
        try await connect(payload: fresh) { receipt in try? restarted.settleRetry(next, receipt: receipt) }
        try await wait { host.phase == .preview }
        host.confirm(Set(next.ids), store: receiver)
        try await wait { client.phase == .finished }
        try check(client.receipt?.outcomes == [.matched, .matched, .saved, .matched] &&
                  (try restarted.retrySelection()) == nil && (try receiver.read()).count == 4,
                  "re-pair and verify existing copies, write only the missing item and clear the queue")
        try check(client.receipt?.digest == WatchPacket.hash(fresh), "receipt bound to the retry payload")
    }
}
