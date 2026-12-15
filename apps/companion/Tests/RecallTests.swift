import Foundation

extension JournalTests {
    static func testRecall() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let now = day.addingTimeInterval(12 * 3600)
        func query(_ text: String) -> RecallQuery { RecallQuery(text, now: now, calendar: cal) }
        var voice = Entry(.voice, title: "散步", start: day.addingTimeInterval(-900))
        voice.seconds = 90
        voice.transcript = Transcript(locale: "zh-CN", total: 2, completed: 2, lines: [
            .init(offset: 4, text: "今天想了很久"), .init(offset: 58, text: "体验之后再问邮箱")
        ])
        voice.feeling = "放松"
        voice.checkIns = [.init(offset: 60, observedAt: day.addingTimeInterval(5), feeling: "疲惫")]
        var expired = Entry(.note, title: "邮箱", start: day)
        expired.feeling = "不可显示"
        expired.expires = now
        let monday = Entry(.note, title: "Inbox", start: day.addingTimeInterval(-86400))
        let sunday = Entry(.note, title: "Inbox", start: day.addingTimeInterval(-86401))
        let items = [voice, expired, monday, sunday]
        let hits = query("昨晚我提到的邮箱").search(items, now: now)
        try check(hits.count == 1 && hits.first?.offset == 58 && hits.first?.excerpt == "体验之后再问邮箱",
                  "find exact transcript offset with relative evening phrase")
        try check(query("昨天 散步 邮箱").search(items, now: now).first?.offset == 58, "match title and quote together")
        try check(query("今天 邮箱").search(items, now: now).isEmpty, "do not return a previous-day quote or expired note")
        try check(query("今天凌晨 疲惫").search(items, now: now).first?.offset == 60,
                  "search check-ins by observation day while keeping playback offset")
        try check(query("上周 inbox").search(items, now: now).map(\.id) == [sunday.id] &&
                  query("本周 INBOX").search(items, now: now).map(\.id) == [monday.id],
                  "weeks start on Monday and search ignores case")
        let week = StateWeek(items, now: now, calendar: cal)
        try check(week.counts == [0,0,0,0,0,1,1] && week.total == 2, "count explicit state reports without filling gaps")
        try check(query("最近七天").search(items, now: now, feeling: "疲惫").first?.offset == 60,
                  "state filter jumps to the selected self-report")
        try check(query("我昨天说了什么？").search(items, now: now).map(\.id) == [voice.id],
                  "spoken question excludes unrelated notes from the same day")
        var during = Entry(.desktop, title: "标记时", start: day)
        during.seconds = 30
        var before = Entry(.desktop, title: "恰好结束", start: day.addingTimeInterval(-10))
        before.seconds = 15
        let marked = query("今天凌晨 疲惫").search(items, now: now).first!
        try check(marked.desktopContext(in: [before, during], now: now) == [during],
                  "use true observation time to match coincident activity, excluding touching end")
        voice.endedAt = day.addingTimeInterval(20)
        let quote = query("昨晚 邮箱").search([voice], now: now).first!
        try check(quote.desktopContext(in: [during, before], now: now) == [before, during],
                  "use recording window, not transcript offset, for overlapping summaries")
        var memory = Entry(.memory, title: "改写后的记忆", start: voice.start)
        memory.sourceID = voice.id
        memory.sourceOffset = 58
        try check(memory.playableSource(in: items, now: now)?.id == voice.id, "saved words point to retained audio")
        voice.expires = now
        try check(memory.playableSource(in: [voice], now: now) == nil &&
                  memory.playableSource(in: [], now: now) == nil, "expired or deleted source cannot be replayed")
    }
}
