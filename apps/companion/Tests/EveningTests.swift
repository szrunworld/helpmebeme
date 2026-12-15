import Foundation

extension JournalTests {
    @MainActor static func testEvening(_ store: Journal) throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 9))!
        func t(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let now = t(7200)
        func recap(_ items: [Entry], _ date: Date = now) -> EveningReview {
            EveningReview(items: items, date: date, now: now, calendar: cal)
        }
        func computer(_ name: String, _ when: Double, _ length: Double, app: Bool = true) -> Entry {
            var item = Entry(.desktop, title: name, start: t(when))
            item.seconds = length
            item.foregroundApp = app
            return item
        }
        let first = computer("画板", -600, 1200)
        let second = computer("画板", 400, 800)
        let manual = computer("画板", 600, 300, app: false)
        let active = computer("文档", 7000, 600)
        var expired = computer("到期", 0, 7200)
        expired.expires = now
        let items = [manual, first, second, expired, active, computer("以后", 7201, 60)]
        let review = recap(items)
        try check(review.activities.map(\.seconds) == [1200,300,200] && review.desktopSeconds == 1400,
                  "rank clipped app and manual durations separately, union total through now")
        try check(review.activities[0].segments.map(\.start) == [start, t(400)] &&
                  review.activities[1].id.app == false, "keep ordered segments behind each activity")
        try check(DayReview(items: items, date: now, now: now, calendar: cal).desktopSeconds == review.desktopSeconds,
                  "daily source and evening computer totals agree for open intervals")
        try check(review.moments.isEmpty && review.suggestions.isEmpty, "no state or ideas inferred from computer time")

        var voice = Entry(.voice, title: "原声标题", start: t(-120))
        voice.seconds = 150
        voice.endedAt = t(1100)
        voice.transcript = Transcript(locale: "zh-CN", total: 1, completed: 1, lines: [
            .init(offset: 20, text: "我想试试看"), .init(offset: 65, text: "接下来画原型"),
            .init(offset: 83, text: "后一句")
        ])
        voice.checkIns = [.init(offset: 10, observedAt: t(-50), feeling: "昨天"),
                          .init(offset: 80, observedAt: t(900), feeling: "精力充沛"),
                          .init(offset: 130, observedAt: t(1050), feeling: "疲惫")]
        var note = Entry(.note, title: "明天先约同事试用", start: t(600))
        note.feeling = "平静"
        var invalid = Entry(.voice, title: "我想", start: t(5))
        invalid.interrupted = true
        var oldNote = Entry(.note, title: "下一步不要推荐", start: t(10))
        oldNote.expires = now
        let all = items + [voice, note, invalid, oldNote, Entry(.note, title: "下一步写文档", start: t(8000))]
        let day = recap(all)
        try check(day.moments.map(\.event.title) == ["平静", "精力充沛", "疲惫"],
                  "preserve explicit state labels only, including an after-midnight mark")
        try check(day.moments[0].activities.count == 2 && day.moments[1].activities.map(\.label) == ["画板"],
                  "point-in-time desktop context respects half-open spans and deduplicates overlaps")
        try check(day.moments[1].nearbyLine == "接下来画原型" && day.moments[1].event.offset == 80,
                  "nearest preceding transcript for context, original check-in offset for seeking")
        try check(day.moments[2].nearbyLine == nil && day.moments[2].text == voice.title,
                  "do not attach a stale transcript line")
        try check(day.suggestions.map(\.id) == [note.id] && day.pending.isEmpty,
                  "suggest only same-day note or playable voice, no automatic tasks")
        let previous = recap(all, t(-1))
        try check(previous.suggestions.first?.lineOffset == 20 && previous.suggestions.first?.text == "我想试试看",
                  "attribute voice idea to start day and preserve its speech location")
        let draft = previous.suggestions[0].draft
        try check(draft.memoryDetails?.category == .idea && draft.sourceOffset == 20 && draft.sourceID == voice.id,
                  "idea draft links exact source and offset")
        let withDraft = recap(all + [draft], t(-1))
        try check(withDraft.suggestions.first?.lineOffset == 65 && withDraft.pending.map(\.id) == [draft.id],
                  "tracked line is suppressed without hiding the next distinct idea")
        var tooOld = Entry(.memory, title: "两天前", start: t(-23*3600-1))
        tooOld.memoryDetails = MemoryDetails(category: .idea)
        try check(recap(all + [draft, tooOld]).yesterday.map(\.id) == [draft.id] && !previous.isToday,
                  "yesterday carry uses the previous civil day across DST")
        var done = draft
        done.memoryDetails?.completed = true
        try check(recap(all + [done]).yesterday.isEmpty && recap(all + [done], t(-1)).completed.map(\.id) == [draft.id],
                  "finished items stay on origin date and leave yesterday carry")
        let q = MemoryQuestion("今天什么时候精力充沛", now: now, calendar: cal)
        try check(MemoryAnswer.answer(q, items: all).groups.first?.sources.first?.offset == 80,
                  "energy check-in remains searchable with the same seek position")
        let saved = day.suggestions[0].draft
        try check(recap(all + [saved]).suggestions.isEmpty, "confirmed note no longer offered")
        let prompt = DayReview(items: all + [draft, saved], date: now, now: now, calendar: cal).modelInput
        try check(!prompt.contains("精力充沛") && !prompt.contains("我想试试看") && !prompt.contains("平静"),
                  "evening state and prior tasks stay out of the generation prompt")

        let model = AudioJournal(store: store)
        try model.save(voice)
        try model.save(draft)
        try model.changeIdeaStatus(draft.id)
        model.remove(voice)
        let live = try store.read(now: now)
        try check(recap(live, t(-1)).completed.first?.id == draft.id && draft.playableSource(in: live, now: now) == nil,
                  "source deletion leaves completed idea with no playback link after reload")
        try store.remove(draft.id)
    }
}
