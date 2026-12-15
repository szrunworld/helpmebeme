import Foundation

extension JournalTests {
    static func testDayTrace() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        func t(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let now = t(12 * 3600)
        var voice = Entry(.voice, title: "跨天", start: t(-300))
        voice.seconds = 60
        voice.endedAt = t(120)
        voice.checkIns = [.init(offset: 10, observedAt: t(-260), feeling: "昨天"),
                          .init(offset: 45, observedAt: t(30), feeling: "今天"),
                          .init(offset: 52, observedAt: t(60), feeling: "再一次")]
        var desk = Entry(.desktop, title: "跨天摘要", start: t(-50))
        desk.seconds = 250
        var overlap = Entry(.desktop, title: "应用", start: t(150))
        overlap.seconds = 180
        var ended = Entry(.desktop, title: "在午夜结束", start: t(-90))
        ended.seconds = 90
        var expired = Entry(.note, title: "已到期", start: t(5))
        expired.expires = now
        let note = Entry(.note, title: "今天", start: t(0))
        let later = Entry(.note, title: "未来", start: t(14 * 3600))
        let memory = Entry(.memory, title: "长期记忆", start: t(40))
        let entries = [ended, voice, desk, overlap, expired, note, memory, later]
        let trace = DayTrace(items: entries, date: now, now: now, calendar: cal)
        try check(trace.isToday && trace.events.count == 6 && trace.rows(.note).first?.item.id == note.id,
                  "local midnight includes today but excludes expired, future, memory and just-ended records")
        try check(trace.desktopSeconds == 330 && trace.rows(.desktop).count == 2, "clip and union cross-day desktop overlap")
        try check(trace.rows(.voice).first?.duration == 120 && trace.rows(.voice).first?.carried == true,
                  "show elapsed recording window, including pauses after midnight")
        try check(trace.rows(.feeling).map(\.title) == ["再一次", "今天"] &&
                  trace.rows(.feeling).map(\.offset) == [52,45], "keep actual check-in order and independent seek positions")
        try check(Set(trace.events.map(\.id)).count == trace.events.count,
                  "distinct row identifiers for multiple points on one recording")
        let previous = DayTrace(items: entries, date: t(-1), now: now, calendar: cal)
        try check(!previous.isToday && previous.rows(.feeling).count == 1 &&
                  previous.rows(.voice).first?.duration == 300, "slice previous day independently")
        try check(trace.day.duration == 23 * 3600 && trace.ticks.first == t(5 * 3600),
                  "DST spring clock ticks use local civil hours")
        try check(trace.fraction(t(-1)) == 0 && trace.fraction(t(90000)) == 1 &&
                  trace.fraction(t(11.5 * 3600)) == 0.5, "limit timeline positions to the displayed day")
        let fallback = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 8))!
        let autumn = DayTrace(items: [], date: fallback, now: fallback, calendar: cal)
        try check(autumn.day.duration == 25 * 3600 && autumn.events.isEmpty && autumn.ticks.count == 3,
                  "empty fall-back day spans both repeated hours")
        let sleep = [DateInterval(start: t(-1000), end: t(10)), DateInterval(start: t(0), end: t(65)),
                     DateInterval(start: t(50), end: t(90)), DateInterval(start: t(100), end: t(95000))]
        let segments = trace.sleepSegments(sleep.reversed())
        try check(segments == [DateInterval(start: t(0), end: t(90)), DateInterval(start: t(100), end: now)],
                  "combine sleep stages and clip at midnight and now without bridging gaps")
        try check(trace.sleepSegments([]).isEmpty && trace.events.count == 6, "sleep overlay creates no records or fake samples")
        var reported = note
        reported.feeling = "专注"
        let withState = DayTrace(items: [reported, voice], date: now, now: now, calendar: cal)
        try check(withState.rows(.feeling).map(\.title) == ["再一次", "今天", "专注"] &&
                  withState.events.count == trace.events.count - 2, "include inline feelings without duplicating timeline entries")
        voice.feeling = "上一天"
        try check(DayTrace(items: [voice], date: now, now: now, calendar: cal).rows(.feeling).count == 2,
                  "do not repeat previous-day attached feelings on a carried recording")
        var legacy = Entry(.voice, title: "旧录音", start: t(100))
        legacy.seconds = 75
        var broken = Entry(.voice, title: "未完成", start: t(150))
        broken.interrupted = true
        let old = DayTrace(items: [legacy, broken], date: t(100000), now: now, calendar: cal)
        try check(old.isToday && old.events.last?.estimated == true && old.events.last?.duration == 75,
                  "future date selection clamps to today and imported voice interval is estimated")
        try check(old.events.first?.offset == nil && old.events.first?.item.interrupted == true,
                  "keep interrupted drafts visible without offering playback")
    }
}
