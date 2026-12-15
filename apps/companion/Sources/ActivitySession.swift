import Foundation

// Only the user-selected mapping is retained for this session. No raw process history.
struct ActivitySession {
    private let allowed: [String: String]
    let deadline: Date
    private var last: Date
    private var current: (id: String, start: Date)?
    private(set) var stopped = false

    init(applications: [String: String], start: Date, minutes: Int) {
        allowed = applications
        last = start
        deadline = start.addingTimeInterval(Double(min(max(minutes, 1), 240)) * 60)
    }

    // Split on switches and every 15 minutes. A missing heartbeat is an unknown interval.
    mutating func observe(_ bundleID: String?, at date: Date, ending: Bool = false) -> Entry? {
        guard !stopped else { return nil }
        let elapsed = date.timeIntervalSince(last)
        let gap = elapsed < 0 || elapsed > 30
        let time = min(gap ? last : date, deadline)
        stopped = ending || gap || time >= deadline
        last = time
        let next = stopped ? nil : bundleID.flatMap { allowed[$0] == nil ? nil : $0 }
        if let current, current.id == next, time.timeIntervalSince(current.start) < 900 { return nil }
        let previous = current
        current = next.map { ($0, time) }
        guard let previous, let name = allowed[previous.id] else { return nil }
        let duration = time.timeIntervalSince(previous.start)
        guard duration >= 10 else { return nil }
        var entry = Entry(.desktop, title: String(name.prefix(120)), start: previous.start, temporary: true)
        entry.seconds = duration
        entry.foregroundApp = true
        return entry
    }
}

func reviewDuration(_ seconds: Double) -> String {
    let t = Int(seconds.rounded())
    return t < 60 ? "\(t) 秒" : t < 3600 ? "\(t / 60) 分钟" : "\(t / 3600) 小时 \(t / 60 % 60) 分钟"
}
