import Foundation

struct RecallQuery {
    let days: DateInterval?
    let hours: Range<Int>?
    let terms: [String]
    let scope: String
    let calendar: Calendar
    let voiceOnly: Bool

    init(_ input: String, now: Date = Date(), calendar: Calendar = .current) {
        self.calendar = calendar
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("我") && ["今天","昨天","前天","昨晚","今晚","上周","本周","最近","这周","上星期"]
            .contains(where: { text.dropFirst().hasPrefix($0) }) {
            text = String(text.dropFirst())
        }
        for (alias, phrase) in [("昨晚", "昨天晚上"), ("今晚", "今天晚上"), ("昨早", "昨天早上"),
                                ("今早", "今天早上"), ("前晚", "前天晚上"), ("上星期", "上周")] {
            if text.hasPrefix(alias) { text = phrase + text.dropFirst(alias.count); break }
        }
        func consume(_ prefix: String) -> Bool {
            guard text.hasPrefix(prefix) else { return false }
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return true
        }
        let today = calendar.startOfDay(for: now)
        func day(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today)! }
        let monday = -((calendar.component(.weekday, from: today) + 5) % 7)
        var dateRange: DateInterval?
        var label = ""
        for (name, first, end) in [("今天",0,1), ("昨天",-1,0), ("前天",-2,-1), ("最近七天",-6,1),
                                   ("最近7天",-6,1), ("近七天",-6,1), ("近7天",-6,1),
                                   ("本周",monday,1), ("这周",monday,1), ("上周",monday-7,monday)] {
            if consume(name) {
                dateRange = DateInterval(start: day(first), end: day(end))
                label = name
                break
            }
        }
        var timeRange: Range<Int>?
        for (name, range) in [("凌晨",0..<6), ("早上",6..<10), ("上午",6..<12),
                              ("中午",11..<14), ("下午",12..<18), ("晚上",18..<24)] {
            if consume(name) { timeRange = range; label += name; break }
        }
        days = dateRange
        hours = timeRange
        var spoken = false
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "？?。 "))
        for prefix in ["我说过的", "我提到的", "我说的", "关于", "我在"] {
            if text.count > prefix.count, consume(prefix) {
                spoken = prefix != "关于" && prefix != "我在"
                break
            }
        }
        for suffix in ["时说了什么", "我说了什么", "我提到了什么", "说了什么", "提到了什么", "的原话", "的录音"] {
            if text.hasSuffix(suffix) { text = String(text.dropLast(suffix.count)); spoken = true; break }
        }
        if text == "录音" || text == "原话" { text = ""; spoken = true }
        voiceOnly = spoken
        scope = label + (spoken ? "录音" : "")
        terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func contains(_ date: Date) -> Bool {
        if let days, date < days.start || date >= days.end { return false }
        if let hours, !hours.contains(calendar.component(.hour, from: date)) { return false }
        return true
    }

    struct Hit: Identifiable {
        var id: UUID { entry.id }
        let entry: Entry
        let excerpt: String
        let offset: Double?
        let label: String
        let instant: Date
    }

    func search(_ items: [Entry], now: Date = Date(), feeling: String? = nil) -> [Hit] {
        items.compactMap { item -> Hit? in
            guard !voiceOnly || item.kind == .voice, (item.expires ?? .distantFuture) > now, item.start <= now else { return nil }
            let within = contains(item.start)
            let lines = within ? item.transcript?.lines ?? [] : []
            let moments = item.checkIns.filter { $0.observedAt <= now && contains($0.observedAt) }
            guard within || !moments.isEmpty else { return nil }
            for term in terms {
                if within && (item.title.localizedCaseInsensitiveContains(term)
                    || item.feeling.localizedCaseInsensitiveContains(term)) { continue }
                if moments.contains(where: { $0.feeling.localizedCaseInsensitiveContains(term) }) { continue }
                if !lines.contains(where: { $0.text.localizedCaseInsensitiveContains(term) }) { return nil }
            }
            func score(_ text: String) -> Int {
                terms.filter { text.localizedCaseInsensitiveContains($0) }.count
            }
            let selected = moments.first { moment in
                if let feeling { return moment.feeling == feeling }
                return score(moment.feeling) > 0 || !within
            }
            if let feeling, selected == nil && (!within || item.feeling != feeling) { return nil }
            let best = terms.isEmpty ? nil : lines.max { score($0.text) < score($1.text) }
            if let selected, feeling != nil || best.map({ score($0.text) }) ?? 0 == 0 {
                return Hit(entry: item, excerpt: selected.feeling, offset: selected.offset,
                           label: "感受标记", instant: selected.observedAt)
            }
            if let best, score(best.text) > 0 {
                return Hit(entry: item, excerpt: best.text, offset: best.offset, label: "机器转写", instant: item.start)
            }
            if !item.feeling.isEmpty && (feeling != nil || score(item.feeling) > 0) {
                return Hit(entry: item, excerpt: item.feeling, offset: item.seconds > 0 && item.kind == .voice ? 0 : nil,
                           label: "我的感受", instant: item.start)
            }
            if item.kind == .voice, terms.isEmpty, let line = lines.first {
                return Hit(entry: item, excerpt: line.text, offset: line.offset, label: "机器转写", instant: item.start)
            }
            return Hit(entry: item, excerpt: item.title, offset: item.kind == .voice && item.seconds > 0 ? 0 : nil,
                       label: item.categoryName, instant: item.start)
        }.sorted { $0.instant > $1.instant }
    }
}

// Count explicit self-reports. Offsets are for playback only, never a substitute for wall time.
struct StateWeek {
    let dates: [Date]
    let counts: [Int]
    let feelings: [(name: String, count: Int)]
    var total: Int { counts.reduce(0, +) }

    init(_ items: [Entry], now: Date = Date(), calendar: Calendar = .current) {
        let end = calendar.startOfDay(for: now)
        let days = (-6...0).map { calendar.date(byAdding: .day, value: $0, to: end)! }
        var totals = [String: Int]()
        var perDay = Array(repeating: 0, count: days.count)
        func add(_ name: String, at date: Date) {
            guard date <= now, !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  let index = days.firstIndex(of: calendar.startOfDay(for: date)) else { return }
            perDay[index] += 1
            totals[name, default: 0] += 1
        }
        for item in items where (item.expires ?? .distantFuture) > now && item.kind != .memory {
            add(item.feeling, at: item.start)
            for moment in item.checkIns { add(moment.feeling, at: moment.observedAt) }
        }
        dates = days
        counts = perDay
        feelings = totals.map { (name: $0.key, count: $0.value) }.sorted {
            $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
        }
    }
}

extension Entry {
    func playableSource(in items: [Entry], now: Date = Date()) -> Entry? {
        guard kind == .memory, let sourceID, let sourceOffset else { return nil }
        return items.first { $0.id == sourceID && $0.kind == .voice && $0.seconds > sourceOffset
            && sourceOffset >= 0 && ($0.expires ?? .distantFuture) > now }
    }
}

extension RecallQuery.Hit {
    func desktopContext(in items: [Entry], now: Date = Date()) -> [Entry] {
        // Use the actual check-in time, or the recording interval (including pauses).
        // Never infer the clock time of a quote from its audio offset.
        guard entry.kind == .voice else { return [] }
        let point = label == "感受标记"
        let end = entry.endedAt ?? entry.start.addingTimeInterval(entry.seconds)
        return items.filter { activity in
            guard activity.kind == .desktop, (activity.expires ?? .distantFuture) > now else { return false }
            let finish = activity.start.addingTimeInterval(activity.seconds)
            if point { return activity.start <= instant && instant < finish }
            return activity.start < end && finish > entry.start
        }.sorted { $0.start < $1.start }
    }
}
