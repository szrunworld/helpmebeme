import Foundation

extension JournalTests {
    @MainActor static func testQuestions(_ store: Journal) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12))!
        func t(_ delta: Double) -> Date { now.addingTimeInterval(delta) }
        func q(_ prompt: String) -> MemoryQuestion { MemoryQuestion(prompt, now: now, calendar: calendar) }
        func ask(_ text: String, _ items: [Entry]) -> MemoryAnswer {
            MemoryAnswer.answer(q(text), items: items)
        }
        let questions = MemoryQuestion.examples
        let prompts = questions.map(q)
        for question in prompts where !question.topic.isEmpty { print("unexpected topic", question.topic) }
        try check(prompts.map(\.intent) == [.activity, .ideas, .feelings, .decisions] &&
                  prompts.allSatisfy { $0.topic.isEmpty }, "route all four suggested questions without spurious filters")
        try check(prompts.allSatisfy { MemoryAnswer.answer($0, items: []).groups.isEmpty },
                  "never invent an answer for an empty journal")
        var editor = Entry(.desktop, title: "Editor", start: t(-3600))
        editor.foregroundApp = true
        editor.seconds = 1800
        var meeting = Entry(.desktop, title: "整理访谈", start: t(-3000))
        meeting.seconds = 900
        var expired = Entry(.desktop, title: "删除的项目", start: t(-11000))
        expired.seconds = 5000
        expired.expires = now
        let activity = ask(questions[0], [meeting, expired, editor])
        try check(activity.headline.contains("30 分钟") && activity.headline.contains("Editor") &&
                  activity.groups.count == 2 && activity.groups[0].sources[0].entryID == editor.id,
                  "rank foreground spans and union overlap without expired content")
        let yesterday = t(-43200)
        var across = Entry(.desktop, title: "夜间", start: yesterday.addingTimeInterval(-600))
        across.seconds = 1200
        try check(ask("我今天在忙什么？", [across]).headline.contains("10 分钟"), "clip activity at local midnight")

        var voice = Entry(.voice, title: "讨论注册页", start: t(-3 * 86400))
        voice.seconds = 100
        voice.transcript = Transcript(locale: "zh-CN", total: 2, completed: 2, lines: [
            .init(offset: 0, text: "出门散步。"), .init(offset: 15, text: "我想先提供一次体验。"),
            .init(offset: 60, text: "因为大家都想先试用，决定延后收集邮箱。")
        ])
        voice.checkIns = [.init(offset: 17, observedAt: t(-3 * 86400 + 17), feeling: "兴奋")]
        try check(ask("关于「注册页」", [voice]).groups.first?.sources.first?.text == voice.title,
                  "a match on the recording title does not cite an unrelated transcript line")
        let stray = Entry(.note, title: "一段随记", start: voice.start)
        try check(ask("我上周说了什么？", [voice, stray]).groups.first?.sources.map(\.entryID) == [voice.id],
                  "spoken question searches recordings only")
        let old = Entry(.note, title: "我想整理一次采访。", start: t(-30 * 86400))
        let idea = ask(questions[1], [old, voice])
        try check(idea.groups.count == 1 && idea.groups[0].sources.count == 1 &&
                  idea.groups[0].sources[0].offset == 15 && idea.groups[0].sources[0].text.contains("体验"),
                  "find previous-week proposal with playable quote")
        var tracked = Entry(.memory, title: "先体验再注册", start: voice.start)
        tracked.sourceID = voice.id
        tracked.sourceOffset = 15
        tracked.memoryDetails = MemoryDetails(category: .idea)
        let pending = ask(questions[1], [voice, tracked])
        try check(pending.groups.count == 1 && pending.groups[0].sources[0].entryID == tracked.id,
                  "confirmed idea supersedes the same transcript line")
        tracked.memoryDetails?.completed = true
        try check(ask(questions[1], [voice, tracked]).groups.isEmpty,
                  "completed idea is not proposed again from the original quote")
        try check(ask("上周已完成的想法", [tracked]).groups.first?.sources.first?.entryID == tracked.id,
                  "completed ideas remain retrievable explicitly")
        var titleOnly = voice
        titleOnly.title = "我想改进注册页"
        titleOnly.transcript = nil
        var finishedTitle = tracked
        finishedTitle.sourceOffset = 0
        try check(ask(questions[1], [titleOnly, finishedTitle]).groups.isEmpty,
                  "completed title-only voice proposal does not return as an untracked idea")
        var mood = Entry(.note, title: "晚间步行", start: t(-90))
        mood.feeling = "疲惫"
        let feelings = ask(questions[2], [voice, mood, tracked])
        try check(feelings.groups.count == 2 && feelings.groups.flatMap(\.sources).contains {
            $0.offset == 17 && $0.date == voice.checkIns[0].observedAt && $0.text.contains("体验")
        }, "use the self-report timestamp and nearby quote, not an inferred mood")
        try check(ask(questions[2], [voice]).headline.contains("未找到「疲惫」"),
                  "show a missing mood instead of inferring it")
        try check(ask("今天疲惫", [Entry(.note, title: "疲惫", start: now)]).groups.isEmpty,
                  "a word in a note is not a structured state report")
        var night = voice
        night.start = t(-8 * 86400)
        night.checkIns = [.init(offset: 5, observedAt: t(-20), feeling: "紧张")]
        try check(ask("今天紧张", [night]).groups.first?.sources.first?.date == t(-20),
                  "filter by observation time across recording dates")
        let unconfirmed = ask(questions[3], [voice])
        try check(unconfirmed.headline.contains("尚不能确认理由") &&
                  unconfirmed.groups.first?.sources.first?.offset == 60, "unconfirmed reasons appear as quotes only")
        var decision = Entry(.memory, title: "推迟注册页", start: t(-300))
        decision.memoryDetails = MemoryDetails(category: .decision, reason: "访谈者希望先试用")
        let answer = ask(questions[3], [decision, voice])
        try check(answer.headline.contains("访谈者希望先试用") &&
                  answer.groups.first?.sources.first?.entryID == decision.id, "attribute reason to an explicit saved decision")
        try check(ask("为什么要推迟「注册页」？", [decision]).groups.count == 1 &&
                  ask("为什么要推迟「付款页」？", [decision, voice]).groups.isEmpty, "constrain rationale to quoted subject")
        var unknown = decision
        unknown.memoryDetails?.reason = ""
        try check(ask(questions[3], [unknown]).headline.contains("没有填写理由"), "no fabricated reason when missing")
        try check(ask("关于「邮箱」", [voice]).groups.first?.sources.first?.offset == 60,
                  "keyword fallback returns the matching transcript position")
        try check(MemoryDetails(category: .idea, reason: "discard").normalized?.reason.isEmpty == true &&
                  MemoryDetails(category: .decision, completed: true).normalized?.completed == false &&
                  MemoryDetails(category: .plain, reason: "discard").normalized == nil,
                  "remove stale private fields when changing memory category")
        try store.create(decision)
        try store.create(tracked)
        defer { try? store.remove(decision.id); try? store.remove(tracked.id) }
        let model = AudioJournal(store: store)
        try model.changeIdeaStatus(tracked.id)
        try check(store.read().first(where: { $0.id == tracked.id })?.memoryDetails?.completed == false,
                  "reopen a completed idea and persist the change")
        try check(ask("待跟进", model.items).groups.first?.sources.first?.entryID == tracked.id,
                  "retrieve pending idea independently of age")
        let bytes = try store.package([decision], includeText: true, includeFeelings: true, now: now)
        try check(!String(decoding: bytes, as: UTF8.self).contains("访谈者") &&
                  (try TransferBatch.preview(bytes, now: now)).first?.item.memoryDetails == nil,
                  "nearby transfer excludes local classification, reason and progress")
        try check(DayReview(items: model.items, date: now, now: now, calendar: calendar).modelInput.isEmpty,
                  "personal Q&A annotations are never model inputs")
        try check(ask(questions[3], []).groups.isEmpty && tracked.playableSource(in: [tracked]) == nil,
                  "removed sources cannot be retrieved or played")
    }
}
