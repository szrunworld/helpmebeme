import Foundation

extension JournalTests {
    static func testLongReview() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let end = cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        func at(_ daysAgo: Int, _ hour: Int = 0) -> Date {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: end)!
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        }
        let now = at(0, 19)
        func report(_ items: [Entry], _ span: LongReview.Span = .month, ending: Date = now) -> LongReview {
            LongReview(items: items, ending: ending, span: span, now: now, calendar: cal)
        }
        var desktop = Entry(.desktop, title: "电脑活动", start: at(1))
        desktop.seconds = 3600
        var expired = Entry(.note, title: "过期", start: at(5))
        expired.expires = now
        expired.feeling = "过期感受"
        let future = Entry(.memory, title: "未来", start: at(0, 21))
        let empty = report([desktop, expired, future], ending: at(-4))
        try check(empty.recordedDays == 0 && empty.feelings.isEmpty && empty.topics.isEmpty &&
                  empty.days.first?.id == at(27) && empty.days.last?.id == end,
                  "long view drops desktop, expired and future data and clamps the end")
        try check(empty.days.count == 28 && empty.days[26].id.timeIntervalSince(empty.days[25].id) == 23*3600,
                  "four complete rolling groups across spring DST")
        var note = Entry(.note, title: "准备访谈", start: at(27, 6))
        note.feeling = " 疲惫 "
        var midnight = Entry(.voice, title: "昨晚", start: at(28, 23))
        midnight.seconds = 500
        midnight.endedAt = at(27, 1)
        midnight.checkIns = [.init(offset: 25, observedAt: at(27), feeling: "疲惫")]
        var second = Entry(.voice, title: "晚上", start: at(1, 23))
        second.seconds = 420
        second.endedAt = at(0, 1)
        second.checkIns = [.init(offset: 80, observedAt: at(0), feeling: "疲惫"),
                           .init(offset: 90, observedAt: at(0).addingTimeInterval(10), feeling: "疲惫")]
        var another = Entry(.note, title: "午后", start: at(7, 12))
        another.feeling = "精力充沛"
        var unrelated = Entry(.memory, title: "练习", start: at(7, 18))
        unrelated.memoryDetails = MemoryDetails(category: .decision, reason: "内部理由")
        let old = Entry(.note, title: "十二周", start: at(83))
        let tooOld = Entry(.note, title: "越界", start: at(84, 22))
        let journal = [note, midnight, second, another, unrelated, old, tooOld, expired, future, desktop]
        let month = report(journal)
        try check(month.recordedDays == 4 && month.feelingDays == 3 && month.days.first?.recordings == 0 &&
                  month.days.first?.feelings == 2, "include overnight marks without moving audio to next day")
        let tired = month.feelings.first { $0.id == "疲惫" }
        try check(tired?.daysPerWeek == [1,0,0,1] && tired?.days == 2 && tired?.sources.count == 4,
                  "multiple self reports retain all points but count once per day")
        try check(tired?.timeSlots == [3,1,0,0] && tired?.sources.first?.offset == 90 &&
                  month.feelings.last?.timeSlots == [0,0,1,0], "bucket by local clock and keep every seek position")
        try check(Set(tired?.sources.map(\.id) ?? []).count == 4, "distinct links for repeated marks")
        let quarter = report(journal, .quarter)
        try check(quarter.days.count == 84 && quarter.days.first?.id == at(83) &&
                  quarter.search("十二周")?.dayCount == 1 && quarter.search("越界")?.sources.isEmpty == true,
                  "twelve week range uses inclusive first day and exclusive end")
        try check(report(journal, ending: at(1)).feelings.first?.sources.count == 2 &&
                  report(journal, ending: at(1)).days.last?.recordings == 1,
                  "selected historical end excludes following midnight check-ins")
        try check(["内部理由","疲惫","电脑活动","过期","未来"].allSatisfy {
            month.search($0)?.sources.isEmpty == true
        }, "manual long search excludes separate reasons, feelings, desktop, expired and future sources")
        try check(month.search("  ") == nil, "blank query never lists private records")

        func idea(_ title: String, ago: Int) -> Entry {
            var m = Entry(.memory, title: title, start: at(ago, 11))
            m.memoryDetails = MemoryDetails(category: .idea)
            return m
        }
        var clip = Entry(.voice, title: "路上", start: at(1, 11))
        clip.seconds = 180
        clip.transcript = Transcript(locale: "zh-CN", total: 1, completed: 1, lines: [
            .init(offset: 7, text: "我想试试 Moonrise"), .init(offset: 50, text: "下一步再看 Moonrise"),
            .init(offset: 999, text: "失效转写")
        ])
        let memory = idea("之前的 Moonrise", ago: 10)
        let sameWeek = idea("再次提到 Moonrise", ago: 3)
        let single = report([clip, sameWeek])
        try check(single.topics.isEmpty && single.search("MOONRISE")?.dayCount == 2,
                  "same week repetition is searchable but not a recurring topic")
        let repeated = report([clip, memory])
        let word = repeated.topics.first { $0.id == "moonrise" }
        try check(word?.weekCount == 2 && word?.sources.count == 2 && word?.sources.first?.offset == 7 &&
                  word?.sources.first?.isTranscript == true, "automatic cross-week topics cite the first matching speech line")
        try check(repeated.search("失效转写")?.sources.isEmpty == true, "never offer a stale transcript location")
        var saved = idea("修改后的 Moonrise", ago: 1)
        saved.sourceID = clip.id
        saved.sourceOffset = 7
        saved.memoryDetails?.completed = true
        let kept = report([clip, saved, memory])
        let custom = kept.search(" moonrise ")
        try check(custom?.sources.count == 2 && custom?.sources.first?.item.id == saved.id &&
                  custom?.sources.first?.label == "已完成的想法", "prefer confirmed idea over its source and preserve progress")
        try check(kept.topics.first?.sources.first?.item.id == saved.id &&
                  report([memory]).topics.isEmpty, "deleted sources disappear when long view is rebuilt")
        let chinese = report([idea("重新设计注册流程", ago: 7), idea("简化注册流程", ago: 0)])
        try check(chinese.search("注册流程")?.weekCount == 2 &&
                  chinese.topics.contains { "注册流程".contains($0.id) }, "detect repeated Chinese wording over a seven-day boundary")
        let repeatedVoice = [2, 11, 17, 25].map { index in
            Entry(.note, title: "我想试试 Evergreen Trail", start: at(index, 9))
        }
        let sorted = report(repeatedVoice + [idea("Moonrise", ago: 1), idea("Moonrise", ago: 8)])
        try check(sorted.topics.first?.id == "moonrise" && sorted.topics.first?.savedCount == 2,
                  "give saved topics priority over unconfirmed repeated wording")
        try check(sorted.topics.count == 2 && sorted.topics.last?.weekCount == 4,
                  "collapse phrases with identical evidence to a single topic")
        let simple = Entry(.note, title: "沿湖散步", start: at(2))
        try check(report([simple]).search("散步")?.sources.first?.item.id == simple.id,
                  "literal manual search covers ordinary notes without an idea cue")
    }
}
