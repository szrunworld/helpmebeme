import Foundation

// All sections are projections of live local records. Only a confirmed draft is persisted.
struct EveningReview {
    static let quickFeelings = ["精力充沛", "专注", "兴奋", "放松", "紧张", "疲惫"]
    static let ideaCues = ["我想", "想法", "可以试", "打算", "不如", "建议", "下一步", "计划",
                           "准备做", "考虑做", "试试看", "明天先", "明天要", "明天继续", "接下来"]

    struct Activity: Identifiable {
        struct Key: Hashable {
            let name: String
            let app: Bool
            var label: String { app ? name : "摘要 · " + name }
        }
        let id: Key
        let segments: [DayTrace.Event]
        let seconds: TimeInterval
    }

    struct Moment: Identifiable {
        let event: DayTrace.Event
        let nearbyLine: String?
        let activities: [Activity.Key]
        var id: DayTrace.Event.ID { event.id }
        var text: String { nearbyLine ?? event.item.title }
    }

    struct Suggestion: Identifiable {
        let item: Entry
        let text: String
        let lineOffset: Double?
        var id: UUID { item.id }
        var offset: Double? { item.kind == .voice ? lineOffset ?? 0 : nil }
        var draft: Entry {
            var memory = Entry(.memory, title: text, start: item.start)
            memory.sourceID = item.id
            memory.sourceOffset = offset
            memory.memoryDetails = MemoryDetails(category: .idea)
            return memory
        }
    }

    let day: DateInterval
    let desktopSeconds: TimeInterval
    let activities: [Activity]
    let moments: [Moment]
    let pending: [Entry]
    let completed: [Entry]
    let yesterday: [Entry]
    let suggestions: [Suggestion]
    let isToday: Bool

    init(items: [Entry], date: Date, now: Date = Date(), calendar: Calendar = .current) {
        let trace = DayTrace(items: items, date: date, now: now, calendar: calendar)
        day = trace.day
        isToday = trace.isToday
        desktopSeconds = trace.desktopSeconds
        let desktop = trace.rows(.desktop).filter { $0.duration > 0 }
        let groups = Dictionary(grouping: desktop) {
            Activity.Key(name: $0.item.title, app: $0.item.foregroundApp == true)
        }
        let ranked = groups.map { key, entries in
            let spans = entries.map { DateInterval(start: $0.start, end: $0.end) }
            return Activity(id: key, segments: entries.reversed(), seconds: coveredSeconds(spans, in: trace.day))
        }.sorted { a, b in
            if a.seconds != b.seconds { return a.seconds > b.seconds }
            if a.id.app != b.id.app { return a.id.app }
            return a.id.name < b.id.name
        }
        activities = ranked
        moments = trace.rows(.feeling).reversed().compactMap { event in
            guard !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            // Check-in clock time identifies concurrent activities. A seek offset only
            // identifies a position in the audio, especially when a recording was paused.
            let line: String?
            if let offset = event.mark?.offset, event.offset != nil {
                line = event.item.transcript?.lines.last {
                    $0.offset >= 0 && $0.offset <= offset && offset - $0.offset <= 30
                }?.text
            } else { line = nil }
            let context = ranked.filter { activity in
                activity.segments.contains { $0.start <= event.start && event.start < $0.end }
            }
            return Moment(event: event, nearbyLine: line, activities: context.map(\.id))
        }

        let ideas = items.filter {
            $0.kind == .memory && $0.memoryDetails?.category == .idea && $0.start <= now &&
                ($0.expires ?? .distantFuture) > now
        }.sorted { $0.start > $1.start }
        let sameDay = ideas.filter { $0.start >= trace.day.start && $0.start < trace.day.end }
        pending = sameDay.filter { $0.memoryDetails?.completed == false }
        completed = sameDay.filter { $0.memoryDetails?.completed == true }
        let previous = calendar.date(byAdding: .day, value: -1, to: trace.day.start)!
        yesterday = trace.isToday ? ideas.filter {
            $0.start >= previous && $0.start < trace.day.start && $0.memoryDetails?.completed == false
        } : []

        // Match the same cues as “问记忆”. A completed idea is still tracked.
        let tracked = Dictionary(grouping: ideas.filter { $0.sourceID != nil }, by: \.sourceID)
        func matches(_ text: String) -> Bool { Self.ideaCues.contains(where: text.contains) }
        suggestions = trace.events.compactMap { event in
            let item = event.item
            guard !event.carried, event.lane == .note || (event.lane == .voice && item.seconds > 0) else { return nil }
            let saved = tracked[item.id] ?? []
            if event.lane == .voice, let line = item.transcript?.lines.first(where: { line in
                (0..<item.seconds).contains(line.offset) && matches(line.text) &&
                    !saved.contains { $0.sourceOffset == line.offset }
            }) {
                return Suggestion(item: item, text: line.text, lineOffset: line.offset)
            }
            guard saved.isEmpty, matches(item.title) else { return nil }
            return Suggestion(item: item, text: item.title, lineOffset: nil)
        }
    }
}
