import SwiftUI

struct EveningView: View {
    @ObservedObject var model: AudioJournal
    let recap: EveningReview
    let review: DayReview
    let open: (UUID) -> Void
    let edit: (Entry) -> Void
    @State private var feelingFilter: String?
    @State private var showApps = false
    @State private var showAllMoments = false
    @State private var showIdeas = false
    @State private var showPending = false
    private let tint = CompanionStyle.forest
    private let honey = DayTrace.Lane.feeling.tint

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            timeCard
            feelingsCard
            nextCard
        }
    }

    private func heading(_ title: String, _ symbol: String, _ color: Color) -> some View {
        Label {
            Text(title).font(.system(size: 18, weight: .medium, design: .serif))
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
                .frame(width: 32, height: 32).background(color.opacity(0.10), in: Circle())
        }
    }

    private var timeCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            heading("时间花在哪里？", "clock", tint)
            if recap.desktopSeconds > 0 {
                HStack(alignment: .firstTextBaseline) {
                    Text(reviewDuration(recap.desktopSeconds)).font(.title2.weight(.medium)).foregroundStyle(tint)
                    Text("电脑活动").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text("点开查看时段").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(recap.activities.prefix(showApps ? recap.activities.count : 3)) { group in
                    activity(group)
                }
                if recap.activities.count > 3 {
                    Button(showApps ? "收起" : "查看全部 \(recap.activities.count) 项") { showApps.toggle() }
                }
                Text("总时长已合并重叠时段。前台时间可能包含空闲。").hint()
            } else {
                Text("当天没有可统计的电脑时段。可以在 Mac 上选择想记录的应用。").hint()
            }
            if review.recordingSeconds > 0 || review.notes > 0 {
                Divider()
                HStack(spacing: 16) {
                    if review.recordingSeconds > 0 {
                        Label("录音 " + reviewDuration(review.recordingSeconds), systemImage: "waveform")
                            .foregroundStyle(DayTrace.Lane.voice.tint)
                    }
                    if review.notes > 0 {
                        Label("随记 \(review.notes) 条", systemImage: "square.and.pencil")
                            .foregroundStyle(DayTrace.Lane.note.tint)
                    }
                }.font(.callout)
                if review.recordingSeconds > 0 {
                    Text("原声按录音开始日统计，与电脑时长分开计算。").hint()
                }
            }
        }.recapCard()
    }

    private func activity(_ group: EveningReview.Activity) -> some View {
        DisclosureGroup {
            ForEach(group.segments) { segment in
                let end = segment.end == recap.day.end ? "24:00" : CompanionStyle.time(segment.end)
                Button { open(segment.item.id) } label: {
                    HStack {
                        Text(CompanionStyle.time(segment.start) + " – " + end).monospacedDigit()
                        Spacer()
                        Text(segment.carried ? "跨天" : segment.item.categoryName)
                        Text(reviewDuration(segment.duration))
                        Image(systemName: "chevron.right")
                    }.font(.callout).padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(tint)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(group.id.label).lineLimit(2)
                    Spacer()
                    Text(reviewDuration(group.seconds)).font(.callout.monospacedDigit()).fixedSize()
                }
                GeometryReader { area in
                    let fraction = group.seconds / max(1, recap.desktopSeconds)
                    Capsule().fill(tint.opacity(0.08))
                    Capsule().fill(group.id.app ? tint : CompanionStyle.lavender)
                        .frame(width: max(3, fraction * area.size.width))
                }.frame(height: 5).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.tint(tint)
    }

    private var feelingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("什么时候有精力，什么时候累？", "leaf", honey)
            if recap.moments.isEmpty {
                Text("没有记下感受。下次录音时，点「记下此刻的感受」，或在随记里补上一句。").hint()
            } else {
                let groups = Dictionary(grouping: recap.moments, by: { $0.event.title })
                let filtered = feelingFilter.flatMap { groups[$0] } ?? recap.moments
                if groups.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            filterButton(nil, count: recap.moments.count)
                            ForEach(groups.keys.sorted(), id: \.self) { name in
                                filterButton(name, count: groups[name]?.count ?? 0)
                            }
                        }
                    }
                }
                ForEach(filtered.prefix(showAllMoments ? filtered.count : 3)) { moment in
                    momentRow(moment)
                }
                if filtered.count > 3 {
                    Button(showAllMoments ? "收起" : "查看全部 \(filtered.count) 次感受") {
                        showAllMoments.toggle()
                    }
                }
                Text("感受来自你的标记。同期活动只帮助回忆当时的情景。").hint()
            }
        }.recapCard()
        .onChange(of: recap.moments.map { $0.event.title }) { _, names in
            if let feelingFilter, !names.contains(feelingFilter) { self.feelingFilter = nil }
        }
    }

    private func filterButton(_ name: String?, count: Int) -> some View {
        let selected = name == feelingFilter
        return Button {
            model.stopPlayer()
            feelingFilter = name
            showAllMoments = false
        } label: {
            Text((name ?? "全部") + " \(count)").font(.callout)
                .lineLimit(1).frame(maxWidth: 155).padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : honey)
                .background(selected ? honey : honey.opacity(0.09), in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func momentRow(_ moment: EveningReview.Moment) -> some View {
        let event = moment.event
        let item = event.item
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(CompanionStyle.time(event.start)).font(.callout.monospacedDigit())
                Text(event.title).font(.headline).foregroundStyle(honey)
                Spacer()
                if let offset = event.offset { play(item, offset) }
                Button("原记录") { open(item.id) }.font(.callout).fixedSize()
            }
            Text(moment.text).textSelection(.enabled)
            let origin = moment.nearbyLine != nil ? "标记附近的机器转写" :
                (item.kind == .voice ? "录音标题" : "随记")
            let context = moment.activities.map(\.label).joined(separator: "、")
            Text(origin + (context.isEmpty ? "" : "  ·  同时段  " + context)).hint()
            #if os(iOS)
            if item.kind == .voice && item.seconds > 0 {
                HealthButton(item: item).font(.callout)
            }
            #endif
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var nextCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(recap.isToday ? "明天想继续什么？" : "那天留下了哪些想法？", "arrow.turn.down.right", CompanionStyle.lavender)
            if !recap.yesterday.isEmpty {
                DisclosureGroup("昨天留下的待跟进 · \(recap.yesterday.count)") {
                    ForEach(recap.yesterday) { idea($0) }
                }
            }
            if !recap.pending.isEmpty {
                Text("待跟进 · \(recap.pending.count)").font(.callout.bold()).foregroundStyle(tint)
                ForEach(recap.pending.prefix(showPending ? recap.pending.count : 3)) { idea($0) }
                if recap.pending.count > 3 {
                    Button(showPending ? "收起" : "展开全部待跟进") { showPending.toggle() }
                }
            }
            if !recap.completed.isEmpty {
                DisclosureGroup("已完成 · \(recap.completed.count)") {
                    ForEach(recap.completed) { idea($0) }
                }
            }
            if !recap.suggestions.isEmpty {
                Text("从原文中找出的线索，确认后才会加入待跟进。").hint()
                ForEach(recap.suggestions.prefix(showIdeas ? recap.suggestions.count : 2)) { suggestion in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(suggestion.text).textSelection(.enabled)
                        HStack {
                            let label = suggestion.lineOffset == nil ? suggestion.item.categoryName : "机器转写"
                            Button { open(suggestion.id) } label: {
                                Label(CompanionStyle.time(suggestion.item.start) + " · " + label,
                                      systemImage: "doc.text.magnifyingglass").font(.caption)
                            }.accessibilityHint("打开原记录")
                            if let offset = suggestion.offset { play(suggestion.item, offset) }
                            Spacer()
                            Button("留作想法") { edit(suggestion.draft) }.fixedSize()
                        }
                    }
                }
                if recap.suggestions.count > 2 {
                    Button(showIdeas ? "收起" : "全部 \(recap.suggestions.count) 条线索") { showIdeas.toggle() }
                }
            } else if recap.pending.isEmpty && recap.completed.isEmpty {
                Text("还没有留下想法。可以写下一个想继续的小步骤。").hint()
            }
            Button {
                let start = recap.isToday ? Date() : Calendar.current.date(bySettingHour: 12, minute: 0, second: 0,
                                                                            of: recap.day.start) ?? recap.day.start
                var memory = Entry(.memory, title: "", start: start)
                memory.memoryDetails = MemoryDetails(category: .idea)
                edit(memory)
            } label: { Label("写下一个想法", systemImage: "plus.circle") }
        }.recapCard()
    }

    private func idea(_ item: Entry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(item.title).textSelection(.enabled)
            HStack {
                IdeaProgressButton(model: model, item: item)
                Spacer()
                if let voice = item.playableSource(in: model.items), let offset = item.sourceOffset {
                    play(voice, offset)
                }
                Button("编辑") { edit(item) }
            }.font(.callout)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }

    private func play(_ item: Entry, _ offset: Double) -> some View {
        let active = model.playing == item.id
        return Button {
            if active { model.stopPlayer() }
            else if (item.expires ?? .distantFuture) > Date() { model.play(item, at: offset) }
            else { model.reload() }
        } label: {
            Label(active ? "停止" : "回听", systemImage: active ? "stop.fill" : "play.fill")
                .font(.callout).fixedSize()
        }
    }
}

private extension View {
    func recapCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.white, in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
    }

    func hint() -> some View {
        font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
