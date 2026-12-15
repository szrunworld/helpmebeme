import Foundation

enum Delivery: String, Codable {
    case saved, matched, conflict, declined, expired, failed

    var title: String {
        switch self {
        case .saved: return "新增并核对"
        case .matched: return "已有一致副本"
        case .conflict: return "版本不同或无法核对"
        case .declined: return "未勾选"
        case .expired: return "已到期"
        case .failed: return "保存未确认"
        }
    }
}

// Keep v1 counts at the top level. The ordered outcomes refer only to the exact
// batch bytes sent over this connection. No local titles, IDs or reasons go back.
struct TransferReceipt: Codable {
    let saved: Int
    let skipped: Int
    let failed: Int
    let digest: String?
    let outcomes: [Delivery]?

    var result: TransferResult { TransferResult(saved: saved, skipped: skipped, failed: failed) }

    init(_ statuses: [Delivery], digest: String) {
        saved = statuses.filter { $0 == .saved }.count
        failed = statuses.filter { $0 == .failed || $0 == .expired }.count
        skipped = statuses.count - saved - failed
        outcomes = statuses
        self.digest = digest
    }

    static func verified(_ bytes: Data, count: Int, digest: String) throws -> Self {
        guard (1...TransferBatch.countLimit).contains(count), bytes.count <= 1024,
              let receipt = try? JSONDecoder().decode(Self.self, from: bytes),
              [receipt.saved, receipt.skipped, receipt.failed].allSatisfy({ (0...count).contains($0) }),
              receipt.saved + receipt.skipped + receipt.failed == count else { throw TransferError.invalid }
        if let outcomes = receipt.outcomes {
            guard outcomes.count == count, receipt.digest == digest,
                  Self(outcomes, digest: digest).result == receipt.result else { throw TransferError.invalid }
        } else if receipt.digest != nil { throw TransferError.invalid }
        return receipt
    }
}

// One short-lived, local selection. Reopening it never initiates a connection.
// The pairing code, opt-ins, device identity and record contents are never stored.
struct RetrySelection: Codable, Equatable {
    let attempt: UUID
    let created: Date
    var ids: [UUID]
    var until: Date { created.addingTimeInterval(86400) }

    init(ids: [UUID], now: Date = Date()) throws {
        guard (1...TransferBatch.countLimit).contains(ids.count), Set(ids).count == ids.count else {
            throw TransferError.invalid
        }
        attempt = UUID()
        created = now
        self.ids = ids
    }
}

extension Journal {
    private var retryURL: URL { root.appendingPathComponent(".retry-selection.json") }

    func retrySelection(now: Date = Date()) throws -> RetrySelection? {
        guard FileManager.default.fileExists(atPath: retryURL.path) else { return nil }
        let selection = try JSONDecoder().decode(RetrySelection.self, from: Data(contentsOf: retryURL))
        guard selection.until > now, (1...TransferBatch.countLimit).contains(selection.ids.count),
              Set(selection.ids).count == selection.ids.count else {
            try forgetRetry()
            return nil
        }
        return selection
    }

    func forgetRetry() throws {
        if FileManager.default.fileExists(atPath: retryURL.path) {
            try FileManager.default.removeItem(at: retryURL)
        }
    }

    func rememberRetry(_ selection: RetrySelection) throws {
        if selection.ids.isEmpty { try forgetRetry(); return }
        try JSONEncoder().encode(selection).write(to: retryURL, options: .atomic)
    }

    func pruneRetry(keeping active: Set<UUID>, now: Date) throws {
        guard var selection = try retrySelection(now: now) else { return }
        let previous = selection.ids.count
        selection.ids.removeAll { !active.contains($0) }
        if selection.ids.count != previous { try rememberRetry(selection) }
    }

    // Never resurrect pruned entries or let an older connection clear a newer attempt.
    func settleRetry(_ selection: RetrySelection, receipt: TransferReceipt, now: Date = Date()) throws {
        guard var current = try retrySelection(now: now), current.attempt == selection.attempt else { return }
        guard let outcomes = receipt.outcomes else {
            // An old peer supplied totals only. Do not preselect possibly declined entries.
            try forgetRetry()
            return
        }
        guard outcomes.count == selection.ids.count else { throw TransferError.invalid }
        let retry = Set(zip(selection.ids, outcomes).compactMap { id, status in status == .failed ? id : nil })
        current.ids.removeAll { !retry.contains($0) }
        try rememberRetry(current)
    }
}
