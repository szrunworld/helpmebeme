import Foundation

struct WeeklyReview {
    struct Day: Identifiable {
        var id: Date { interval.start }
        let interval: DateInterval
        let review: DayReview
        let memories: [Entry]
        let feelings: [String]
        let night: DateInterval
        var hasRecords: Bool { !review.sources.isEmpty || !memories.isEmpty || !feelings.isEmpty }

        // Silence in the store is not a measured zero.
        func sleepDuration(_ samples: [DateInterval]) -> TimeInterval? {
            let seconds = coveredSeconds(samples, in: night)
            return seconds > 0 ? seconds : nil
        }
    }

    struct Application: Identifiable {
        var id: String { name }
        let name: String
        let seconds: Double
        let dates: [Date]
    }

    let days: [Day]
    let apps: [Application]
    let desktopSeconds: Double
    let recordingSeconds: Double
    let recordings: Int
    let notes: Int
    let uniqueSources: Int
    let memoryCount: Int
    let reportedCount: Int

    init(items: [Entry], ending date: Date, now: Date = Date(), calendar: Calendar = .current) {
        let anchor = calendar.startOfDay(for: min(now, date))
        let active = items.filter { ($0.expires ?? .distantFuture) > now && $0.start <= now }
        var result: [Day] = []
        var sourceIDs = Set<UUID>()
        for offset in -6...0 {
            let start = calendar.date(byAdding: .day, value: offset, to: anchor)!
            let day = calendar.dateInterval(of: .day, for: start)!
            func contains(_ instant: Date) -> Bool {
                instant >= day.start && instant < day.end && instant <= now
            }
            let review = DayReview(items: active, date: start, now: now, calendar: calendar)
            sourceIDs.formUnion(review.sources.map(\.id))
            let memories = active.filter { $0.kind == .memory && contains($0.start) }
            let yesterday = calendar.date(byAdding: .day, value: -1, to: day.start)!
            let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: yesterday)!
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day.start)!
            let night = DateInterval(start: evening, end: min(noon, now))
            result.append(Day(interval: day, review: review, memories: memories,
                              feelings: review.reports.map(\.feeling), night: night))
        }
        days = result
        uniqueSources = sourceIDs.count
        memoryCount = result.reduce(0) { $0 + $1.memories.count }
        reportedCount = result.reduce(0) { $0 + $1.feelings.count }
        desktopSeconds = result.reduce(0) { $0 + $1.review.desktopSeconds }
        recordingSeconds = result.reduce(0) { $0 + $1.review.recordingSeconds }
        recordings = result.flatMap { $0.review.sources }.filter { $0.offset != nil }.count
        notes = result.reduce(0) { $0 + $1.review.notes }

        let appEntries = active.filter { $0.kind == .desktop && $0.foregroundApp == true && sourceIDs.contains($0.id) }
        let groups = Dictionary(grouping: appEntries, by: \.title)
        apps = groups.map { name, entries in
            let ranges = entries.map { DateInterval(start: $0.start, duration: $0.seconds) }
            var times = 0.0
            let dates = result.compactMap { day -> Date? in
                let seconds = coveredSeconds(ranges, in: day.interval)
                times += seconds
                return seconds > 0 ? day.id : nil
            }
            return Application(name: name, seconds: times, dates: dates)
        }.sorted { $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds }
    }
}
