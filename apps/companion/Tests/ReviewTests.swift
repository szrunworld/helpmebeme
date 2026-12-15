import Foundation

extension JournalTests {
    static func testReview(_ store: Journal) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        func t(_ seconds: Double) -> Date { midnight.addingTimeInterval(seconds) }
        let now = t(7200)
        var left = Entry(.desktop, title: "跨天", start: t(-900))
        left.seconds = 1500
        var right = Entry(.desktop, title: "重叠", start: t(400))
        right.seconds = 600
        let memory = Entry(.memory, title: "私密文字", start: t(100))
        var expired = Entry(.note, title: "已到期", start: t(600))
        expired.expires = now
        var voice = Entry(.voice, title: "录音", start: t(3600))
        voice.feeling = "私密感受"
        voice.seconds = 60
        voice.markers = [39]
        voice.transcript = Transcript(locale: "zh-CN", total: 1, completed: 1, lines: [
            .init(offset: 2, text: "开头"), .init(offset: 38, text: "重点"), .init(offset: 40, text: "结束")
        ])
        let tomorrow = Entry(.note, title: "明天", start: t(23 * 3600))
        let note = Entry(.note, title: "今天", start: t(90))
        let review = DayReview(items: [memory, expired, right, left, note, voice, tomorrow],
                               date: now, now: now, calendar: calendar)
        try check(review.desktopSeconds == 1000 && review.sources.first?.start == midnight, "clip cross-midnight and union desktop intervals")
        try check(review.notes == 1 && review.sources.count == 4 && review.recordingSeconds == 60, "use local DST day and skip expired or saved items")
        try check(review.sources.last?.offset == 38 && review.sources.last?.excerpt == "重点", "recover marked quote and playback time")
        try check(!review.modelInput.contains("私密") && !review.modelInput.contains("开头"), "omit separate feelings, memories and unselected transcript")
        let many = (0..<15).map { Entry(.note, title: String(repeating: "字", count: 100), start: t(Double($0))) }
        let prompt = DayReview(items: many, date: now, now: now, calendar: calendar).modelInput
        try check(prompt.filter { $0 == "字" }.count == 960, "bound generation input to 12 excerpts of 80 characters")
        try store.create(note)
        try store.create(memory)
        try store.remove(note.id)
        try check(store.read(now: now) == [memory], "explicit memory survives source deletion")
        try store.remove(memory.id)
        try check(HealthWindow(voice, calendar: calendar).estimated, "missing end flagged as estimated")
        voice.endedAt = t(3720)
        let window = HealthWindow(voice, calendar: calendar)
        try check(window.recording.duration == 120 && !window.estimated, "use elapsed time including pauses for health")
        try check(window.night.start == t(-21600) && window.night.end == voice.start, "bound previous night by actual recording start")
        let snapshot = window.summarize(pulse: [(t(3599), 88), (t(3600), 70), (t(3700), 90), (t(3720), 97)],
                                        sleep: [DateInterval(start: t(-400), end: t(3640)),
                                                DateInterval(start: t(-600), end: t(3630))])
        try check(snapshot.count == 2 && snapshot.mean == 80, "only count heart samples inside half-open window")
        try check(snapshot.night == 4200 && snapshot.overlap == 40, "merge overlapping sleep without double counting")
        let empty = window.summarize(pulse: [], sleep: [])
        try check(empty.mean == nil && empty.count == 0 && empty.overlap == 0, "no fabricated reading when samples are missing")
    }

    static func testWatch(_ store: Journal) throws {
        let url = store.root.appendingPathComponent("fixture.m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try tone(url)
        let bytes = try WatchPacket.load(url)
        let start = Date()
        let end = start.addingTimeInterval(1)
        let id = UUID()
        let packet = WatchPacket(id: id, start: start, end: end, interrupted: true, bytes: bytes)
        let decoded = try JSONDecoder().decode(WatchPacket.self, from: JSONEncoder().encode(packet))
        try check(decoded == packet && decoded.accepts(bytes, now: end), "watch metadata roundtrip and digest")
        try check(!decoded.accepts(bytes, now: start.addingTimeInterval(-100)), "reject future watch clocks")
        let expiry = start.addingTimeInterval(WatchPacket.lifetime)
        try check(!decoded.accepts(bytes, now: expiry), "reject stale delivery at expiry")
        func rejected(_ p: WatchPacket, _ data: Data) -> Bool {
            (try? store.receiveWatch(p, bytes: data, now: end)) == nil
        }
        try check(rejected(packet, Data(bytes.dropLast())), "reject partial watch file")
        let junk = Data([0,1,2])
        try check(rejected(WatchPacket(id: id, start: start, end: end, interrupted: false, bytes: junk), junk),
                  "reject invalid audio even with matching digest")
        let existing = Entry(.note, title: "原有内容", id: id)
        try store.create(existing)
        try check(rejected(packet, bytes) && (try store.read(now: end)) == [existing], "protect existing entry against conflicting id")
        try store.remove(id)
        var saved = try store.receiveWatch(decoded, bytes: bytes, now: end)
        try check(saved.pairedWatch == true && saved.expires == expiry && saved.interrupted, "paired import retains interruption and original expiry")
        saved.title = "编辑后"
        try store.update(saved)
        let reopened = try Journal(root: store.root)
        try check(reopened.receiveWatch(packet, bytes: bytes, now: end) == saved && (try reopened.read(now: end)) == [saved],
                  "retry after restart preserves edits and creates no duplicate")
        saved.expires = end
        try store.update(saved)
        try check(rejected(packet, bytes), "never acknowledge an expired iPhone copy awaiting cleanup")
        saved.expires = nil
        try store.update(saved)
        try check(reopened.receiveWatch(packet, bytes: bytes, now: end).expires == nil,
                  "redelivery never resets chosen retention")
        try junk.write(to: store.audio(id))
        try check(rejected(packet, bytes), "never acknowledge a damaged stored copy")
        try store.remove(id)
        try check(rejected(packet, bytes) && (try store.read(now: end)).isEmpty, "prevent redelivery after deleting a clip with indefinite retention")
        _ = try store.read(now: expiry)
        try check(!FileManager.default.fileExists(atPath: store.deletionMarker(id).path), "forget deletion marker at expiry")
        _ = try store.receiveWatch(packet, bytes: bytes, now: end)
        try store.remove(id)
        try check(rejected(packet, bytes), "prevent redelivery after deleting a temporary clip")
        _ = try store.read(now: expiry)
    }
}
