import Foundation

extension JournalTests {
    static func testDelivery(_ store: Journal) throws {
        let payload = Data("不随回执返回的内容".utf8)
        let hash = WatchPacket.hash(payload)
        let outcomes: [Delivery] = [.saved, .matched, .conflict, .declined, .expired, .failed]
        let receipt = TransferReceipt(outcomes, digest: hash)
        let bytes = try JSONEncoder().encode(receipt)
        func validate(_ body: Data, hash: String, count: Int = 6) -> TransferReceipt? {
            try? TransferReceipt.verified(body, count: count, digest: hash)
        }
        try check(validate(bytes, hash: hash)?.outcomes == outcomes &&
                  receipt.result == TransferResult(saved: 1, skipped: 3, failed: 2),
                  "detailed receipt and legacy totals agree")
        try check(validate(bytes, hash: "stale") == nil && validate(bytes, hash: hash, count: 5) == nil,
                  "reject a receipt for another batch or a different record count")
        var object = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        object["saved"] = 2
        object["skipped"] = 2
        try check(try validate(JSONSerialization.data(withJSONObject: object), hash: hash) == nil,
                  "reject totals that contradict individual delivery results")
        object.removeValue(forKey: "outcomes")
        try check(try validate(JSONSerialization.data(withJSONObject: object), hash: hash) == nil,
                  "reject incomplete itemized receipts")
        let old = try JSONEncoder().encode(receipt.result)
        try check(validate(old, hash: hash)?.result == receipt.result &&
                  (try JSONDecoder().decode(TransferResult.self, from: bytes)) == receipt.result,
                  "legacy peer in either direction can still use counts")
        let maximum = TransferReceipt(Array(repeating: .conflict, count: 20), digest: hash)
        try check(try JSONEncoder().encode(maximum).count <= 1024 && bytes.range(of: payload) == nil,
                  "bounded receipt omits original data")
        let now = Date()
        let entries = outcomes.map { _ in Entry(.note, title: "私人文字") }
        let ids = entries.map(\.id)
        let first = try RetrySelection(ids: ids, now: now)
        try check((try? RetrySelection(ids: [])) == nil && (try? RetrySelection(ids: [ids[0],ids[0]])) == nil,
                  "retry selections must be nonempty and unique")
        for item in entries { try store.create(item) }
        defer {
            try? store.forgetRetry()
            for entry in entries { try? store.remove(entry.id) }
        }
        try store.rememberRetry(first)
        let stored = try Data(contentsOf: store.root.appendingPathComponent(".retry-selection.json"))
        let json = try JSONSerialization.jsonObject(with: stored) as! [String: Any]
        try check(Set(json.keys) == ["attempt", "created", "ids"] && stored.range(of: Data("私人文字".utf8)) == nil,
                  "persist only attempt ID, creation time and source IDs")
        try store.settleRetry(first, receipt: receipt)
        try check(try store.retrySelection()?.ids == [ids[5]], "only unverified writes remain eligible after a receipt")
        let newer = try RetrySelection(ids: ids)
        try store.rememberRetry(newer)
        try store.settleRetry(first, receipt: receipt)
        try check(try store.retrySelection() == newer, "late callback cannot clear a newer send attempt")
        try store.remove(ids[5])
        _ = try store.read()
        try check(try store.retrySelection()?.ids == Array(ids.dropLast()), "refresh removes deleted records from retry")
        try store.settleRetry(newer, receipt: receipt)
        try check(try store.retrySelection() == nil, "partial acknowledgement never restores deleted selections")
        try store.rememberRetry(first)
        try check(try store.retrySelection(now: first.until) == nil && (try store.read()).count == 5,
                  "expire the retry hint after one day without deleting source material")
        try store.rememberRetry(first)
        try store.settleRetry(first, receipt: validate(old, hash: hash)!)
        try check(try store.retrySelection() == nil, "old aggregate receipt never preselects declined records")
    }
}
