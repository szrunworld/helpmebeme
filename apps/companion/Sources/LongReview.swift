import Foundation
import NaturalLanguage

/// A disposable projection of the journal. No rollups survive removal of their sources.
struct LongReview {
    enum Span: Int, CaseIterable { case month = 4, quarter = 12 }

    struct Day: Identifiable {
        let id: Date
        var notes = 0
        var recordings = 0
        var memories = 0
        var feelings = 0
        var recorded: Bool { notes + recordings + memories + feelings > 0 }
    }

    struct Evidence: Identifiable {
        struct ID: Hashable {
            let record: UUID
            let marker: Int?
        }
        let item: Entry
        let time: Date
        let text: String
        let offset: Double?
        let marker: Int?
        let isTranscript: Bool

        var id: ID { ID(record: item.id, marker: marker) }
        var label: String {
            if isTranscript { return "机器转写" }
            if let details = item.memoryDetails {
                if details.category == .idea { return details.completed ? "已完成的想法" : "待跟进的想法" }
                return details.category.title
            }
            return item.categoryName
        }

        init(_ item: Entry, time: Date? = nil, marker: Int? = nil, line: Transcript.Line? = nil) {
            self.item = item
            self.time = time ?? item.start
            self.marker = marker
            self.text = line?.text ?? item.title
            self.isTranscript = line != nil
            if item.kind == .voice {
                let position = marker.map { item.checkIns[$0].offset } ?? line?.offset ?? 0
                offset = (0..<item.seconds).contains(position) ? position : nil
            } else { offset = item.sourceOffset }
        }
    }

    struct Feeling: Identifiable {
        let id: String
        let sources: [Evidence]
        let daysPerWeek: [Int]
        let timeSlots: [Int]
        var days: Int { daysPerWeek.reduce(0,+) }
    }

    struct Topic: Identifiable {
        let id: String
        let sources: [Evidence]
        let dayCount: Int
        let weekCount: Int
        let savedCount: Int
    }

    let generation = UUID()
    let days: [Day]
    let feelings: [Feeling]
    let topics: [Topic]
    let recordedDays: Int
    let feelingDays: Int
    private let records: [Entry]
    private let dayIndex: [Date: Int]
    private let calendar: Calendar

    init(items: [Entry], ending: Date, span: Span, now: Date = Date(), calendar: Calendar = .current) {
        self.calendar = calendar
        let end = calendar.startOfDay(for: min(ending, now))
        var dates = (1 - span.rawValue * 7...0).map {
            Day(id: calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0, to: end)!))
        }
        let indices = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($0.element.id, $0.offset) })
        dayIndex = indices
        var reports = [String: [Evidence]]()
        var entries = [Entry]()
        for item in items where item.kind != .desktop && item.start <= now && (item.expires ?? .distantFuture) > now {
            if Task.isCancelled { break }
            if item.kind == .voice {
                for (n, check) in item.checkIns.enumerated() where check.observedAt >= item.start && check.observedAt <= now {
                    let name = check.feeling.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, let i = indices[calendar.startOfDay(for: check.observedAt)] else { continue }
                    dates[i].feelings += 1
                    reports[name, default: []].append(Evidence(item, time: check.observedAt, marker: n))
                }
            }
            guard let i = indices[calendar.startOfDay(for: item.start)] else { continue }
            let name = item.feeling.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && (item.kind == .note || item.kind == .voice) {
                dates[i].feelings += 1
                reports[name, default: []].append(Evidence(item))
            }
            switch item.kind {
            case .desktop: continue
            case .voice:
                guard item.seconds > 0 else { continue }
                dates[i].recordings += 1
            case .note: dates[i].notes += 1
            case .memory: dates[i].memories += 1
            }
            entries.append(item)
        }
        days = dates
        recordedDays = dates.filter(\.recorded).count
        feelingDays = dates.filter { $0.feelings > 0 }.count
        feelings = reports.map { name, points in
            var slots = [Int](repeating: 0, count: 4)
            var weeks = [Int](repeating: 0, count: span.rawValue)
            var seen = Set<Int>()
            for point in points {
                let i = indices[calendar.startOfDay(for: point.time)]!
                if seen.insert(i).inserted { weeks[i / 7] += 1 }
                slots[calendar.component(.hour, from: point.time) / 6] += 1
            }
            return Feeling(id: name, sources: points.sorted { $0.time > $1.time }, daysPerWeek: weeks, timeSlots: slots)
        }.sorted { $0.days == $1.days ? $0.id < $1.id : $0.days > $1.days }
        records = entries.sorted { $0.start > $1.start }
        topics = Self.findTopics(records, calendar: calendar, indices: indices)
    }

    // One mention per source per phrase. Prefer the user's saved words over
    // a linked recording or note. Multiple mentions on a day count as one day.
    private static func group(_ term: String, hits: [Evidence], calendar: Calendar, indices: [Date: Int]) -> Topic {
        var unique = [UUID: Evidence]()
        for hit in hits {
            let key = hit.item.sourceID ?? hit.item.id
            if let existing = unique[key] {
                if existing.item.kind == .memory || hit.item.kind != .memory { continue }
            }
            unique[key] = hit
        }
        let sorted = unique.values.sorted { a,b in
            a.time == b.time ? a.item.id.uuidString < b.item.id.uuidString : a.time > b.time
        }
        let days = Set(sorted.compactMap { indices[calendar.startOfDay(for: $0.time)] })
        return Topic(id: term, sources: sorted, dayCount: days.count, weekCount: Set(days.map { $0 / 7 }).count,
                     savedCount: sorted.filter { $0.item.kind == .memory }.count)
    }

    func search(_ raw: String) -> Topic? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var hits = [Evidence]()
        for item in records {
            if Task.isCancelled { return nil }
            if let line = item.transcript?.lines.first(where: {
                (0..<item.seconds).contains($0.offset) && $0.text.localizedCaseInsensitiveContains(query)
            }) {
                hits.append(Evidence(item, line: line))
            } else if item.title.localizedCaseInsensitiveContains(query) {
                hits.append(Evidence(item))
            }
        }
        return Self.group(query, hits: hits, calendar: calendar, indices: dayIndex)
    }

    // Keep only exact, repeated words or adjacent word pairs. No semantic,
    // medical, or causal classification. Explicit searches have no cue limit.
    private static func findTopics(_ records: [Entry], calendar: Calendar, indices: [Date: Int]) -> [Topic] {
        let tokenizer = NLTokenizer(unit: .word)
        let skip = Set(EveningReview.ideaCues + ["今天","明天","昨天","这次","现在","最近","一个","一下","可以","需要",
            "继续","开始","完成","自己","还是","已经","时候","如果","然后","我们","他们","应该","下次","下周","这周",
            "这个","那个","怎么","什么","一下子","进行","试试","觉得","希望","先把","准备","不能","没有","是否",
            "起来","可能","再来","有点","and","the","for","to","with","of","is","in","on","my","this","we","do"])
        var hits = [String: [Evidence]]()
        var seen = Set<String>()
        func index(_ hit: Evidence) {
            let text = String(hit.text.prefix(240)).lowercased()
            tokenizer.string = text
            var previous: Range<String.Index>?
            func add(_ key: String) {
                if seen.insert(key).inserted { hits[key, default: []].append(hit) }
            }
            for range in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
                let word = String(text[range])
                guard (2...20).contains(word.count), !skip.contains(word), word.contains(where: \.isLetter) else {
                    previous = nil
                    continue
                }
                add(word)
                if let previous, text[previous.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace) {
                    let pair = String(text[previous.lowerBound..<range.upperBound])
                    if pair.count <= 24 { add(pair) }
                }
                previous = range
            }
        }
        for item in records {
            if Task.isCancelled { return [] }
            seen.removeAll(keepingCapacity: true)
            if item.kind == .memory || EveningReview.ideaCues.contains(where: item.title.contains) { index(Evidence(item)) }
            if item.kind == .voice, let lines = item.transcript?.lines {
                for line in lines where (0..<item.seconds).contains(line.offset) {
                    if Task.isCancelled { return [] }
                    if EveningReview.ideaCues.contains(where: line.text.contains) { index(Evidence(item, line: line)) }
                }
            }
        }
        let ranked = hits.compactMap { term, evidence -> Topic? in
            guard evidence.count >= 2 else { return nil }
            let topic = group(term, hits: evidence, calendar: calendar, indices: indices)
            return topic.weekCount >= 2 ? topic : nil
        }.sorted { a,b in
            if (a.savedCount > 0) != (b.savedCount > 0) { return a.savedCount > 0 }
            if a.weekCount != b.weekCount { return a.weekCount > b.weekCount }
            if a.savedCount != b.savedCount { return a.savedCount > b.savedCount }
            if a.dayCount != b.dayCount { return a.dayCount > b.dayCount }
            if a.id.count != b.id.count { return a.id.count > b.id.count }
            return a.id < b.id
        }
        var result = [Topic]()
        var groups = Set<Set<UUID>>()
        for topic in ranked {
            guard !result.contains(where: { $0.id.contains(topic.id) || topic.id.contains($0.id) }) else { continue }
            // Repeated sentences often yield a dozen overlapping phrases with identical evidence.
            guard groups.insert(Set(topic.sources.map { $0.item.id })).inserted else { continue }
            result.append(topic)
            if result.count == 6 { break }
        }
        return result
    }
}
