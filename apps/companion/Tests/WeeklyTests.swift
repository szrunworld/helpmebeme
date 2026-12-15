import Foundation

extension JournalTests {
    static func testActivity(_ store: Journal) throws {
        let start = Date().addingTimeInterval(-4000)
        func t(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let applications = ["test.editor": "Editor", "test.notes": "Notes"]
        var session = ActivitySession(applications: applications, start: start, minutes: 1)
        try check(session.observe("not.selected", at: start) == nil, "ignore unselected foreground application")
        try check(session.observe("test.editor", at: t(4)) == nil, "start selected app without recording previous activity")
        try check(session.observe("test.notes", at: t(9)) == nil, "drop switches under ten seconds")
        _ = session.observe("test.notes", at: t(12))
        guard let entry = session.observe("not.selected", at: t(24)) else { throw JournalError.invalid }
        try check(entry.start == t(9) && entry.seconds == 15 && entry.title == "Notes" &&
                  entry.foregroundApp == true && entry.kind == .desktop, "finish foreground span at the switch")
        try check(entry.expires == t(9 + 7 * 86400), "foreground activity expires seven days after start")
        try check(!String(decoding: try JSONEncoder().encode(entry), as: UTF8.self).contains("test.notes"),
                  "do not persist app identifiers")
        _ = session.observe("test.editor", at: t(45))
        let last = session.observe("test.editor", at: t(63))
        try check(session.stopped && last?.seconds == 15, "truncate at automatic stop time")
        try check(session.observe("test.editor", at: t(68)) == nil, "ignore late callbacks after stop")
        var gap = ActivitySession(applications: applications, start: start, minutes: 60)
        _ = gap.observe("test.notes", at: start)
        _ = gap.observe("test.notes", at: t(20))
        let recovered = gap.observe("test.notes", at: t(100))
        try check(gap.stopped && recovered?.seconds == 20, "exclude suspended time after missing heartbeat")
        var reversed = ActivitySession(applications: applications, start: start, minutes: 60)
        _ = reversed.observe("test.notes", at: start)
        try check(reversed.observe(nil, at: t(-1)) == nil && reversed.stopped, "stop on backwards clock change")
        var long = ActivitySession(applications: applications, start: start, minutes: 60)
        for offset in stride(from: 0, to: 900, by: 10) {
            _ = long.observe("test.notes", at: t(Double(offset)))
        }
        let checkpoint = long.observe("test.notes", at: t(900))
        let tail = long.observe(nil, at: t(915), ending: true)
        try check(checkpoint?.seconds == 900 && tail?.seconds == 15 && tail?.start == t(900) && long.stopped,
                  "save consecutive 15-minute checkpoint and final span without overlap")
        let manual = Entry(.desktop, title: "Manual", start: t(2), temporary: true)
        try check(manual.foregroundApp == nil, "legacy manual summaries keep distinct provenance")
        let encoded = try DesktopSummary.encode(entry)
        try check(DesktopSummary.decode(encoded).foregroundApp == true, "preserve foreground label in manual exchange")
        try store.create(entry)
        let nearby = try TransferBatch.preview(store.package([entry]))
        try check(nearby.first?.item.foregroundApp == true && nearby.first?.item.expires == entry.expires,
                  "preserve foreground provenance and expiry across device transfer")
        try store.remove(entry.id)
    }

    static func testWeek() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let end = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 8))!
        let midnight = calendar.startOfDay(for: end)
        func t(_ seconds: Double) -> Date { midnight.addingTimeInterval(seconds) }
        func desktop(_ name: String, _ offset: Double, _ length: Double, auto: Bool) -> Entry {
            var value = Entry(.desktop, title: name, start: t(offset), temporary: true)
            value.foregroundApp = auto ? true : nil
            value.seconds = length
            return value
        }
        let cross = desktop("Editor", -600, 1200, auto: true)
        let overlap = desktop("Editor", -300, 1500, auto: true)
        let manual = desktop("Manual", 600, 900, auto: false)
        var old = desktop("Expired", -3600, 1200, auto: true)
        old.expires = end
        var voice = Entry(.voice, title: "声音", start: t(-60))
        voice.seconds = 90
        voice.feeling = "放松"
        voice.checkIns = [.init(offset: 64, observedAt: t(4), feeling: "兴奋")]
        let note = Entry(.note, title: "午间想法", start: t(1200))
        let memory = Entry(.memory, title: "留下的句子", start: t(1200))
        let oldNote = Entry(.note, title: "窗口外", start: t(-8 * 86400))
        let week = WeeklyReview(items: [cross, overlap, manual, old, voice, note, memory, oldNote],
                                ending: end, now: end, calendar: calendar)
        try check(week.days.count == 7 && week.days[5].interval.duration == 23 * 3600,
                  "use local days across spring DST transition")
        try check(week.uniqueSources == 5 && week.memoryCount == 1 && week.notes == 1,
                  "count a cross-midnight source once, separate memories and exclude expired entries")
        try check(week.desktopSeconds == 2100 && week.days[6].review.desktopSeconds == 1500,
                  "union overlap across manual and automatic desktop entries per day")
        try check(week.apps.count == 1 && week.apps[0].seconds == 1800 && week.apps[0].dates.count == 2,
                  "app totals exclude manual summaries and combine overlapping copies")
        try check(week.recordingSeconds == 90 && week.recordings == 1 && week.days[5].review.recordingSeconds == 90,
                  "assign full audio duration to recording start day")
        try check(week.reportedCount == 2 && week.days[5].feelings == ["放松"] && week.days[6].feelings == ["兴奋"],
                  "split self-reports by observed date across midnight")
        let today = DayReview(items: [voice], date: end, now: end, calendar: calendar)
        try check(today.sources.isEmpty && today.reports.first?.entryID == voice.id &&
                  today.reports.first?.offset == 64 && today.reports.first?.time == t(4),
                  "carry after-midnight self-report into next day with original seek offset")
        try check(week.days[5].review.reports.count == 1 && week.days[5].review.reports.first?.feeling == "放松",
                  "do not show next-day self-report on recording start day")
        try check(week.days[0].hasRecords == false && week.days[6].memories.first == memory,
                  "preserve blank dates and keep confirmed text separate")
        try check(week.days[5].night.duration == 17 * 3600 && week.days[6].night.end == end,
                  "night windows follow DST and stop at the present instant")
        let sleep = [DateInterval(start: t(-7 * 3600), end: t(3600)),
                     DateInterval(start: t(-3600), end: t(6000))]
        try check(week.days[6].sleepDuration(sleep) == 6 * 3600 + 6000, "clip night range and deduplicate sleep samples")
        try check(week.days[6].sleepDuration([]) == nil, "missing sleep is not reported as zero")
        try check(!week.days[6].review.modelInput.contains("留下的句子") && !week.days[5].review.modelInput.contains("放松"),
                  "exclude independent memories and structured feelings from generated daily input")
    }
}
