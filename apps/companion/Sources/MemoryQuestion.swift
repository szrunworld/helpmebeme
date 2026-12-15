import Foundation

// A local annotation is independent of the recording, and is never part of a transfer.
struct MemoryDetails: Codable, Equatable {
    enum Category: String, Codable, CaseIterable {
        case plain, idea, decision
        var title: String {
            switch self {
            case .plain: return "记忆"
            case .idea: return "想法"
            case .decision: return "决定"
            }
        }
    }

    var category: Category = .plain
    var reason = ""
    var completed = false

    var normalized: MemoryDetails? {
        guard category != .plain else { return nil }
        return MemoryDetails(category: category,
                             reason: category == .decision ? reason.trimmingCharacters(in: .whitespacesAndNewlines) : "",
                             completed: category == .idea && completed)
    }
}

struct MemoryQuestion {
    enum Intent { case activity, ideas, feelings, decisions, lookup }
    static let examples = ["我最近主要在忙什么？", "我上周有哪些值得继续推进的想法？",
                           "哪些事情让我感到兴奋，哪些让我疲惫？", "我上次为什么做出这个决定？"]
    let intent: Intent
    let scope: String
    let range: DateInterval?
    let topic: [String]
    let states: [String]
    let speechOnly: Bool
    let pendingOnly: Bool
    let completedOnly: Bool
    let lastDecision: Bool
    let now: Date

    init(_ input: String, now: Date = Date(), calendar: Calendar = .current) {
        self.now = now
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = [("「","」"), ("“","”"), ("\"","\"")].compactMap { left, right -> String? in
            guard let start = text.range(of: left),
                  let end = text.range(of: right, range: start.upperBound..<text.endIndex) else { return nil }
            return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }.first
        if let quoted, !quoted.isEmpty { text = text.replacingOccurrences(of: quoted, with: "") }
        func has(_ phrases: [String]) -> Bool { phrases.contains(where: text.contains) }
        let moods = ["放松","专注","兴奋","紧张","疲惫","焦虑","开心","难过","平静","压力","愉快"].filter(text.contains)
        states = moods
        let type: Intent
        if !moods.isEmpty || has(["感受", "心情", "情绪", "状态如何"]) { type = .feelings }
        else if has(["为什么", "原因", "决定", "决策", "理由", "为何"]) { type = .decisions }
        else if has(["想法", "点子", "灵感", "待跟进", "待办", "继续推进", "要做什么"]) { type = .ideas }
        else if has(["忙什么", "忙些什么", "忙了什么", "做了什么", "做些什么", "电脑活动", "时间花在", "用了哪些应用", "主要在做"]) { type = .activity }
        else { type = .lookup }
        intent = type
        speechOnly = type == .lookup && has(["说了什么","我说过","我提到","我提过","录音","原话"])
        pendingOnly = has(["待跟进", "还没完成", "未完成", "待办"])
        completedOnly = has(["已完成", "做完的", "已经完成"])
        lastDecision = type == .decisions && has(["上次", "最近一次", "上一次"])

        let all = has(["全部时间", "所有时间", "一直以来", "所有的", "全部"])
        let periods = ["最近七天","最近7天","近七天","近7天","今天","昨天","前天","本周","这周","上星期","上周"]
        let period = periods.first(where: text.contains)
        let recent = has(["最近","这几天","近期"]) && !lastDecision
        let defaultWeek = type == .activity || type == .feelings || (type == .ideas && !pendingOnly && !completedOnly)
        let label = all ? nil : period ?? ((defaultWeek || recent) ? "最近七天" : nil)
        range = label.flatMap { RecallQuery($0, now: now, calendar: calendar).days }
        scope = label ?? "全部时间"
        if let quoted, !quoted.isEmpty {
            topic = [quoted]
            return
        }
        // Restrict by the user's remaining words. Never treat an unrelated decision as a match.
        let common = ["全部时间","所有时间","一直以来","所有的","全部","最近一次","上一次","上次","最近","近期","这几天",
                      "帮我找找","帮我看看","帮我查查","帮我找","请问","我记得","我当时","当时","我之前","之前","我曾经","曾经",
                      "我说过的","我提到的","我提过的","我说的","我说过","我提到过","我提过","我提到","我说了","关于",
                      "有哪些","有什么","有没有","哪些","什么","的记录","说过","提到过","提过","说了","记录过"]
        let extra: [String]
        switch type {
        case .activity:
            extra = ["忙些什么","忙了什么","忙什么","做了什么","做些什么","主要在做","电脑活动","时间花在","用了哪些应用","主要","在忙","都在","哪里","忙了","做了","用了","应用","在做","忙"]
        case .ideas:
            extra = ["值得继续推进的","继续推进","值得","还没完成","未完成","已经完成","已完成","做完的","待跟进","待办","想法","点子","灵感","要做什么","需要","还有"]
        case .decisions:
            extra = ["为什么要","为什么会","为什么","为何","做出这个决定","做这个决定","做出决定","这个决定","这项决定","决定了","决定","决策","原因","理由","选择了","要不要","是什么"]
        case .feelings:
            extra = moods + ["哪些事情","什么事情","什么时候","事情","让我感到","让我觉得","让我","感到","感觉","感受","心情","情绪","状态如何","怎么样","什么时候","做什么","哪些时候","时候","为什么","最","还有","哪天"]
        case .lookup: extra = ["的录音", "的原话", "录音", "原话", "提到了什么"]
        }
        for phrase in periods + extra + common {
            text = text.replacingOccurrences(of: phrase, with: " ")
        }
        let filler: Set<String> = ["我","我在","在","有","我有","的","我都","都","和","是","吗","了","或","也","跟","时","呢","过","我还","我有哪些","我还想"]
        topic = text.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .map { word in
                var value = word
                if value.hasPrefix("我在") { value = String(value.dropFirst(2)) }
                if value.hasSuffix("的") { value.removeLast() }
                return value
            }.filter { !$0.isEmpty && !filler.contains($0) }
    }

    func includes(_ date: Date) -> Bool {
        guard date <= now else { return false }
        guard let range else { return true }
        return date >= range.start && date < range.end
    }

    func matches(_ fields: String...) -> Bool {
        topic.allSatisfy { term in fields.contains { $0.localizedCaseInsensitiveContains(term) } }
    }
}

struct MemoryAnswer {
    struct Source: Equatable {
        let entryID: UUID
        let date: Date
        let label: String
        let text: String
        let offset: Double?
        let reason: String?

        init(_ entry: Entry, text: String? = nil, date: Date? = nil, label: String? = nil, offset: Double? = nil) {
            entryID = entry.id
            self.date = date ?? entry.start
            self.text = text ?? entry.title
            self.label = label ?? entry.memoryDetails?.category.title ?? entry.categoryName
            self.offset = offset
            reason = entry.memoryDetails?.category == .decision ? entry.memoryDetails?.reason : nil
        }
    }

    struct Group {
        let title: String
        let sources: [Source]
    }

    let headline: String
    let note: String
    let groups: [Group]

    static func answer(_ question: MemoryQuestion, items: [Entry]) -> Self {
        let available = items.filter { ($0.expires ?? .distantFuture) > question.now && $0.start <= question.now }
            .sorted { $0.start > $1.start }
        switch question.intent {
        case .activity: return activity(question, items: available)
        case .feelings: return feelings(question, items: available)
        case .ideas, .decisions, .lookup: return words(question, items: available)
        }
    }

    private static func empty(_ tip: String) -> Self {
        Self(headline: "没有找到足够的记录", note: tip, groups: [])
    }

    private static func activity(_ q: MemoryQuestion, items: [Entry]) -> Self {
        let window = DateInterval(start: q.range?.start ?? .distantPast, end: min(q.range?.end ?? q.now, q.now))
        var spans = [DateInterval]()
        var desktop: [String: [(Entry, DateInterval)]] = [:]
        var spoken = [Source]()
        for item in items {
            if item.kind == .desktop {
                guard q.matches(item.title), item.seconds > 0 else { continue }
                let first = max(item.start, window.start)
                let last = min(item.start.addingTimeInterval(item.seconds), window.end)
                guard first < last else { continue }
                let span = DateInterval(start: first, end: last)
                spans.append(span)
                let name = (item.foregroundApp == true ? "前台应用 · " : "电脑摘要 · ") + item.title
                desktop[name, default: []].append((item, span))
            } else if q.includes(item.start), item.kind != .memory {
                if let line = item.transcript?.lines.first(where: { q.matches($0.text) }) {
                    spoken.append(Source(item, text: line.text, label: "机器转写", offset: line.offset))
                } else if q.matches(item.title), item.kind == .note || (item.kind == .voice && item.seconds > 0) {
                    spoken.append(Source(item, offset: item.kind == .voice ? 0 : nil))
                }
            }
        }
        var ranked: [(name: String, seconds: Double, entries: [Source])] = []
        for (name, pieces) in desktop {
            let intervals: [DateInterval] = pieces.map { $0.1 }
            let duration = coveredSeconds(intervals, in: window)
            let entries: [Source] = pieces.map { Source($0.0) }
            ranked.append((name, duration, entries))
        }
        ranked.sort { lhs, rhs in
            if lhs.seconds == rhs.seconds { return lhs.name < rhs.name }
            return lhs.seconds > rhs.seconds
        }
        var groups = ranked.map { Group(title: $0.name + " · " + reviewDuration($0.seconds), sources: $0.entries) }
        if !spoken.isEmpty { groups.append(Group(title: "同期录音和随记", sources: spoken)) }
        guard !groups.isEmpty else { return empty("可以添加电脑摘要或随记。已过期的电脑活动不会参与统计。") }
        let headline: String
        if let top = ranked.first {
            headline = "电脑活动共 " + reviewDuration(coveredSeconds(spans, in: window)) +
                "。时长最多的是「" + top.name + "」，共 " + reviewDuration(top.seconds) + "。"
        } else {
            headline = "找到 \(spoken.count) 条录音和随记，没有可用的电脑活动时长。"
        }
        return Self(headline: headline, note: "总时长已合并重叠时段。前台应用可能包含空闲时间，不能据此判断专注程度。", groups: groups)
    }

    private static func feelings(_ q: MemoryQuestion, items: [Entry]) -> Self {
        var byName: [String: [Source]] = [:]
        for item in items where item.kind == .voice || item.kind == .note {
            func add(_ raw: String, at time: Date, offset: Double?) {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard q.includes(time), !name.isEmpty, q.states.isEmpty || q.states.contains(name) else { return }
                let line = offset.flatMap { t in item.transcript?.lines.last(where: { $0.offset <= t && t - $0.offset <= 30 }) }
                let text = line?.text ?? item.title
                guard q.matches(text, item.title, name) else { return }
                let label = line == nil ? "感受 · " + name : "感受 · " + name + " · 附近转写"
                byName[name, default: []].append(Source(item, text: text, date: time, label: label, offset: offset))
            }
            add(item.feeling, at: item.start, offset: nil)
            for check in item.checkIns { add(check.feeling, at: check.observedAt, offset: check.offset) }
        }
        let groups = byName.keys.sorted().map { name in
            Group(title: name + " · \(byName[name]!.count) 次", sources: byName[name]!.sorted { $0.date > $1.date })
        }.sorted { $0.sources.count > $1.sources.count }
        guard !groups.isEmpty else { return empty("只检索你自己填写的感受和标记。没有记录时，无法判断当时的状态。") }
        let counts = groups.prefix(3).map(\.title).joined(separator: "，")
        let missing = q.states.filter { byName[$0] == nil }
        let absent = missing.isEmpty ? "" : "未找到「" + missing.joined(separator: "、") + "」标记。"
        return Self(headline: "你记下了" + counts + "。" + absent,
                    note: "下方是标记时的记录。时间相近不能说明是什么引起了感受。", groups: groups)
    }

    private static func snippet(_ text: String, limit: Int) -> String {
        let short = String(text.prefix(limit))
        return short == text ? short : short + "…"
    }

    private static func words(_ q: MemoryQuestion, items: [Entry]) -> Self {
        let idea = q.intent == .ideas
        let decision = q.intent == .decisions
        let lookup = q.intent == .lookup
        if lookup && !q.speechOnly && q.topic.isEmpty { return empty("请补充一个具体关键词，例如「邮箱」。") }
        let cues = idea ? ["我想", "想法", "可以试", "打算", "不如", "建议", "下一步", "计划", "准备做", "考虑做", "试试看"] :
            ["决定","因为","原因","所以","选择了","理由","改成","放弃了","推迟了","改为"]
        var confirmed = [Source]()
        var related = [Source]()
        let tracked = items.filter { $0.memoryDetails?.category == .idea }
        for item in items where q.includes(item.start) {
            if q.speechOnly && item.kind != .voice { continue }
            if item.kind == .voice && item.seconds <= 0 { continue }
            let detail = item.memoryDetails
            if item.kind == .memory, let detail {
                if idea && detail.category == .idea {
                    guard q.completedOnly == detail.completed,
                          q.matches(item.title) else { continue }
                    confirmed.append(Source(item, label: detail.completed ? "已完成的想法" : "待跟进的想法"))
                    continue
                }
                if decision && detail.category == .decision && q.matches(item.title, detail.reason) {
                    confirmed.append(Source(item))
                    continue
                }
                if !lookup { continue }
            }
            guard !q.pendingOnly && !q.completedOnly else { continue }
            if item.kind == .desktop && !lookup { continue }
            func relevant(_ text: String) -> Bool {
                q.matches(text, item.title, detail?.reason ?? "") && (lookup || cues.contains(where: text.contains))
            }
            func trackedLine(_ offset: Double?) -> Bool {
                idea && tracked.contains { $0.sourceID == item.id && (offset == nil || $0.sourceOffset == offset) }
            }
            if let line = item.transcript?.lines.first(where: { line in
                let matches = lookup ? q.matches(line.text) : relevant(line.text)
                return matches && !trackedLine(line.offset)
            }) {
                related.append(Source(item, text: line.text, label: "机器转写", offset: line.offset))
            } else if relevant(item.title) && !trackedLine(nil) {
                related.append(Source(item, offset: item.kind == .voice && item.seconds > 0 ? 0 : nil))
            }
        }
        if lookup {
            guard let first = related.first else { return empty("试试更短的关键词，或在「搜记录」中按日期查找。") }
            return Self(headline: "找到 \(related.count) 条相关记录。最近的" + first.label + "为「" + snippet(first.text, limit: 72) + "」。",
                        note: "按关键词匹配，以下按经历时间从近到远排列。", groups: [Group(title: "相关记录", sources: related)])
        }
        var groups = [Group]()
        if idea {
            if !confirmed.isEmpty {
                groups.append(Group(title: q.completedOnly ? "已完成" : "你标记为待跟进的想法", sources: confirmed))
            }
            if !related.isEmpty { groups.append(Group(title: "包含想法线索的原文", sources: related)) }
            guard !groups.isEmpty else { return empty("可以从「回顾」里选一句原话，留作想法。没有明确标记的内容不会自动变成待办。") }
            let headline = q.completedOnly ? "已完成 \(confirmed.count) 个想法。" :
                "有 \(confirmed.count) 个待跟进的想法。" + (related.isEmpty ? "" : "另找到 \(related.count) 条可能相关的记录。")
            return Self(headline: headline, note: "只按你的标记判断进度，原文中的提议需要你自己确认。", groups: groups)
        }
        if !confirmed.isEmpty { groups.append(Group(title: "你保存的决定", sources: confirmed)) }
        if !related.isEmpty { groups.append(Group(title: "可能相关的原文", sources: related)) }
        guard !groups.isEmpty else { return empty("没有匹配的决定或理由。可以用引号指定主题，例如「注册页」，或在记忆里补充理由。") }
        let headline: String
        if let first = confirmed.first {
            let reason = first.reason ?? ""
            let decision = snippet(first.text, limit: 90)
            let explanation = reason.isEmpty ? "你没有填写理由。" : "你写下的理由是「" + snippet(reason, limit: 120) + "」"
            headline = (q.lastDecision ? "上次的决定是" : "最近一条决定是") + "「" + decision + "」。" + explanation
        } else { headline = "没有找到你明确保存的决定。以下是可能相关的原文，尚不能确认理由。" }
        return Self(headline: headline, note: "按经历日期排列，只引用你明确填写的决定理由。", groups: groups)
    }
}
