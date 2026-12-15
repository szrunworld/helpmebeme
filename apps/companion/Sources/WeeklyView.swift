import SwiftUI

struct WeeklyView: View {
    @ObservedObject var model: AudioJournal
    let ending: Date
    let openDay: (Date) -> Void
    @State private var selected: Date?
    private let accent = Color(red: 0.23, green: 0.36, blue: 0.32)
    private let cn = Locale(identifier: "zh_CN")

    var body: some View {
        let week = WeeklyReview(items: model.items, ending: ending)
        let day = week.days.first(where: { $0.id == selected }) ?? week.days.last(where: \.hasRecords) ?? week.days[6]
        VStack(alignment: .leading, spacing: 16) {
            overview(week)
            daySelector(week, selectedDay: day.id)
            details(day)
            if !week.apps.isEmpty {
                appSummary(week)
            }
            #if os(iOS)
            WeeklySleepButton(week: week)
            #endif
            Text("只统计仍保留的记录。跨天电脑活动按日拆分，重叠时段只算一次。录音归到开始日，记忆按原始经历日期排列。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: ending) { _, _ in selected = nil; model.stopPlayer() }
        .onChange(of: selected) { _, _ in model.stopPlayer() }
        .onDisappear { model.stopPlayer() }
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().locale(cn))
    }

    private func overview(_ week: WeeklyReview) -> some View {
        let recorded = week.days.filter(\.hasRecords).count
        return VStack(alignment: .leading, spacing: 12) {
            Text(shortDate(week.days[0].id) + " 至 " + shortDate(week.days[6].id))
                .font(.callout).foregroundStyle(accent)
            Text(recorded == 0 ? "这七天还没有可用记录。" : "有 \(recorded) 天留下了记录")
                .font(.system(size: 23, weight: .medium, design: .serif))
            if recorded > 0 {
                Text("\(week.uniqueSources) 条原始记录 · \(week.memoryCount) 条记忆 · \(week.reportedCount) 次感受")
                    .font(.callout)
                Divider()
                if week.desktopSeconds > 0 { metric("电脑活动", reviewDuration(week.desktopSeconds), "laptopcomputer") }
                if week.recordings > 0 { metric("录音 \(week.recordings) 段", reviewDuration(week.recordingSeconds), "waveform") }
                if week.notes > 0 { metric("文字随记", "\(week.notes) 条", "square.and.pencil") }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private func metric(_ title: String, _ value: String, _ icon: String) -> some View {
        HStack {
            Image(systemName: icon).frame(width: 20).foregroundStyle(accent)
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    private func daySelector(_ week: WeeklyReview, selectedDay: Date) -> some View {
        HStack(spacing: 4) {
            ForEach(week.days) { day in
                let active = day.id == selectedDay
                Button { selected = day.id } label: {
                    VStack(spacing: 7) {
                        Text(day.id.formatted(.dateTime.weekday().locale(cn))).font(.caption)
                        Text(day.id.formatted(.dateTime.day())).font(.headline)
                        Circle().fill(day.hasRecords ? (active ? Color.white : accent) : Color.clear)
                            .frame(width: 5, height: 5)
                    }
                    .foregroundStyle(active ? Color.white : accent)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(active ? accent : .white, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                    .accessibilityLabel(shortDate(day.id) + (day.hasRecords ? "有记录" : "无记录"))
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func details(_ day: WeeklyReview.Day) -> some View {
        let quote = day.review.sources.first(where: \.isTranscript) ??
            day.review.sources.first(where: { $0.offset != nil }) ?? day.review.sources.first
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(shortDate(day.id)).font(.headline)
                Spacer()
                if !day.review.sources.isEmpty || !day.review.reports.isEmpty {
                    Button("查看当天") { openDay(day.id) }.foregroundStyle(accent)
                }
            }
            if !day.hasRecords {
                Text("这一天没有可用记录。").foregroundStyle(.secondary)
            }
            if day.review.desktopSeconds > 0 {
                Text("电脑活动 " + reviewDuration(day.review.desktopSeconds)).font(.callout)
            }
            if !day.feelings.isEmpty {
                Text("我记下的感受 · " + day.feelings.joined(separator: "、"))
                    .font(.callout).foregroundStyle(accent).textSelection(.enabled)
            }
            if let quote {
                Divider()
                Text(quote.start.formatted(date: .omitted, time: .shortened) + " · " + quote.type +
                     (quote.isTranscript ? " · 机器转写" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Text(quote.excerpt).textSelection(.enabled)
                if let offset = quote.offset, let item = model.items.first(where: { $0.id == quote.id }) {
                    playback(item, at: offset)
                    #if os(iOS)
                    HealthButton(item: item)
                    #endif
                }
            }
            ForEach(day.memories) { memory in
                Divider()
                Label("我留下的记忆", systemImage: "bookmark").font(.caption).foregroundStyle(accent)
                Text(memory.title).textSelection(.enabled)
                if let item = memory.playableSource(in: model.items), let offset = memory.sourceOffset {
                    playback(item, at: offset)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
    }

    private func playback(_ item: Entry, at offset: Double) -> some View {
        Button {
            if model.playing == item.id { model.stopPlayer() }
            else { model.play(item, at: offset) }
        } label: {
            Label(model.playing == item.id ? "停止" : "回听原声",
                  systemImage: model.playing == item.id ? "stop.fill" : "play.fill")
        }.foregroundStyle(accent)
    }

    private func appSummary(_ week: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("应用前台时长").font(.headline)
            ForEach(week.apps) { app in
                DisclosureGroup {
                    ForEach(app.dates, id: \.self) { date in
                        Button("查看 " + shortDate(date)) { openDay(date) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }
                } label: {
                    HStack {
                        Text(app.name)
                        Spacer()
                        Text(reviewDuration(app.seconds)).monospacedDigit()
                    }
                }
            }
            Text("只汇总主动开启的应用记录。时长可能包含人离开电脑的时间。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(.white, in: RoundedRectangle(cornerRadius: 16))
    }
}
