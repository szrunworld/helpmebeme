import Foundation

// Day boundaries use local civil time. Audio offsets are not wall-clock times.
struct DayTrace {
    enum Lane: String, CaseIterable {
        case desktop = "电脑", voice = "录音", note = "随记", feeling = "感受"
    }

    struct Event: Identifiable {
        struct ID: Hashable {
            let record: UUID
            let lane: Lane
            let marker: Int?
        }
        let item: Entry
        let lane: Lane
        let start: Date
        let end: Date
        let marker: Int?
        var id: ID { ID(record: item.id, lane: lane, marker: marker) }
        var carried: Bool { marker == nil && item.start < start }
        var estimated: Bool { lane == .voice && item.endedAt == nil }
        var duration: TimeInterval { end.timeIntervalSince(start) }
        var mark: Entry.CheckIn? { marker.map { item.checkIns[$0] } }
        var title: String {
            if lane == .feeling { return mark?.feeling ?? item.feeling }
            if item.kind == .voice, item.title == "一段录音", let line = item.transcript?.lines.first {
                return line.text
            }
            return item.title
        }
        var offset: TimeInterval? {
            guard item.kind == .voice, item.seconds > 0 else { return nil }
            if let mark { return (0..<item.seconds).contains(mark.offset) ? mark.offset : nil }
            return 0
        }
    }

    let day: DateInterval
    let now: Date
    let events: [Event]
    let desktopSeconds: Double
    let ticks: [Date]
    var isToday: Bool { day.start <= now && now < day.end }

    init(items: [Entry], date: Date, now: Date, calendar: Calendar = .current) {
        let day = calendar.dateInterval(of: .day, for: min(date, now))!
        self.day = day
        self.now = now
        ticks = [6, 12, 18].compactMap {
            calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day.start)
        }
        var events = [Event]()
        var desktop = [DateInterval]()
        for item in items where item.kind != .memory && (item.expires ?? .distantFuture) > now
            && item.start < day.end && item.start <= now {
            if item.kind == .voice {
                for (index, mark) in item.checkIns.enumerated() where mark.observedAt >= day.start &&
                    mark.observedAt < day.end && mark.observedAt <= now && mark.observedAt >= item.start {
                    events.append(Event(item: item, lane: .feeling, start: mark.observedAt,
                                        end: mark.observedAt, marker: index))
                }
            }
            let lane: Lane
            var finish = item.start
            switch item.kind {
            case .memory: continue
            case .note: lane = .note
            case .voice:
                lane = .voice
                finish = item.endedAt ?? item.start.addingTimeInterval(item.seconds)
            case .desktop:
                lane = .desktop
                finish = item.start.addingTimeInterval(item.seconds)
            }
            guard item.start >= day.start || finish > day.start else { continue }
            let start = max(day.start, item.start)
            let end = max(start, min(finish, now, day.end))
            if lane == .desktop { desktop.append(DateInterval(start: start, end: end)) }
            events.append(Event(item: item, lane: lane, start: start, end: end, marker: nil))
        }
        self.events = events.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start > rhs.start }
            if lhs.item.id != rhs.item.id { return lhs.item.id.uuidString < rhs.item.id.uuidString }
            return (lhs.marker ?? -1) > (rhs.marker ?? -1)
        }
        desktopSeconds = coveredSeconds(desktop, in: day)
    }

    func fraction(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(day.start) / day.duration))
    }

    func rows(_ lane: Lane?) -> [Event] {
        guard let lane else { return events }
        guard lane == .feeling else { return events.filter { $0.lane == lane } }
        // Inline feelings are visible on their parent rows. Project them as points only
        // when filtering, so the full day does not contain a duplicate record.
        return events.compactMap { event in
            if event.lane == .feeling { return event }
            guard !event.carried, (event.lane == .voice || event.lane == .note),
                  !event.item.feeling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Event(item: event.item, lane: .feeling, start: event.start, end: event.start, marker: nil)
        }
    }

    // Temporary health overlay. Does not modify the journal, search, summaries or transfers.
    func sleepSegments(_ samples: [DateInterval]) -> [DateInterval] {
        var ranges = [DateInterval]()
        for sample in samples.sorted(by: { $0.start < $1.start }) {
            let start = max(day.start, sample.start)
            let end = min(day.end, sample.end, now)
            guard start < end else { continue }
            if let last = ranges.last, last.end >= start {
                ranges[ranges.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
            } else { ranges.append(DateInterval(start: start, end: end)) }
        }
        return ranges
    }
}
