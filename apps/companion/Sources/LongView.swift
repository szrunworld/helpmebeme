import SwiftUI

struct LongView: View {
    @ObservedObject var model: AudioJournal
    let ending: Date
    let span: LongReview.Span
    let open: (UUID) -> Void
    let week: (Date) -> Void

    private struct Input: Equatable {
        let items: [Entry]
        let ending: Date
        let span: LongReview.Span
    }

    private struct Search: Equatable {
        let query: String
        let generation: UUID
    }

    @State private var report: LongReview?
    @State private var feeling: String?
    @State private var topic: String?
    @State private var draft = ""
    @State private var query = ""
    @State private var result: LongReview.Topic?
    @State private var feelingLimit = 2
    @State private var topicLimit = 3
    private let tint = CompanionStyle.forest
    private let gold = DayTrace.Lane.feeling.tint

    var body: some View {
        let input = Input(items: model.items, ending: ending, span: span)
        VStack(alignment: .leading, spacing: 14) {
            if let report {
                overview(report)
                if report.recordedDays > 0 {
                    feelings(report)
                    topics(report)
                } else {
                    Text("这段时间没有可用的录音、随记、感受或记忆。可以换个截止日期，或从今天写一句开始。")
                        .font(.callout)
                }
                Text("每 7 个本地自然日为一组，最右一组截至所选日期。只看仍保留的记录，空白不代表没有活动。电脑活动保留期短，不计入长期统计。")
                    .font(.caption).foregroundStyle(.secondary)
            } else { ProgressView("正在整理本机记录…") }
        }
        .task(id: input) {
            model.stopPlayer()
            report = nil
            result = nil
            let work = Task.detached(priority: .userInitiated) {
                LongReview(items: input.items, ending: input.ending, span: input.span)
            }
            let next = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled else { return }
            if !next.feelings.contains(where: { $0.id == feeling }) { feeling = nil }
            if !next.topics.contains(where: { $0.id == topic }) { topic = nil }
            report = next
        }
        .onChange(of: ending) { _, _ in resetCounts() }
        .onChange(of: span) { _, _ in resetCounts() }
        .onDisappear { model.stopPlayer() }
    }

    private func resetCounts() {
        feelingLimit = 2
        topicLimit = 3
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(CompanionStyle.chinese))
    }

    private func overview(_ report: LongReview) -> some View {
        let days = report.days
        let weeks = days.count / 7
        return VStack(alignment: .leading, spacing: 12) {
            Text(report.recordedDays == 0 ? "这 \(days.count) 天还没有记录" : "\(days.count) 天里，有 \(report.recordedDays) 天留下记录")
                .font(.system(size: 21, weight: .medium, design: .serif)).minimumScaleFactor(0.75)
            HStack(spacing: 12) {
                metric(days.map(\.recordings).reduce(0,+), "段录音")
                metric(days.map(\.notes).reduce(0,+), "条随记")
                metric(days.map(\.memories).reduce(0,+), "条记忆")
            }
            Divider().overlay(.white.opacity(0.3))
            Text("每周有记录的天数 · 点一列回看那一周").font(.caption)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<weeks, id: \.self) { i in
                    let slice = days[i*7..<(i+1)*7]
                    let count = slice.filter(\.recorded).count
                    Button {
                        week(days[i*7+6].id)
                    } label: {
                        VStack(spacing: 6) {
                            Text(count == 0 ? "–" : "\(count)").font(.caption.monospacedDigit())
                            VStack(spacing: 3) {
                                ForEach(0..<7, id: \.self) { n in
                                    Capsule().fill(n < 7-count ? Color.white.opacity(0.14) : CompanionStyle.gold)
                                        .frame(maxWidth: 48, minHeight: 4, maxHeight: 4)
                                }
                            }
                            if weeks == 4 { Text(stamp(days[i*7].id)).font(.caption) }
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("从" + CompanionStyle.date(days[i*7].id) + "起的七天，有 \(count) 天留有记录")
                }
            }
            if weeks == 12 {
                HStack { Text(stamp(days[0].id)); Spacer(); Text(stamp(days[days.count-1].id)) }.font(.caption)
            }
        }.padding(17).foregroundStyle(.white)
            .background(LinearGradient(colors: [tint, Color(red: 0.075, green: 0.245, blue: 0.254)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
    }

    private func metric(_ value: Int, _ unit: String) -> some View {
        Text("\(value) \(unit)").font(.callout).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func feelings(_ report: LongReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("我记下的状态", systemImage: "leaf").font(.headline).foregroundStyle(gold)
            if let state = report.feelings.first(where: { $0.id == feeling }) ?? report.feelings.first {
                chips(report.feelings.map(\.id), active: state.id, color: gold) { value in
                    feeling = value
                    feelingLimit = 2
                }
                Text("有 \(report.feelingDays) 天写过感受，其中 \(state.days) 天记下「\(state.id)」。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(state.daysPerWeek.indices, id: \.self) { i in
                        let count = state.daysPerWeek[i]
                        VStack(spacing: 5) {
                            Text(count == 0 ? "–" : "\(count)").font(.caption.monospacedDigit())
                            ZStack(alignment: .bottom) {
                                Capsule().fill(gold.opacity(0.07)).frame(height: 42)
                                Capsule().fill(gold.opacity(0.85)).frame(height: CGFloat(count) * 6)
                            }.frame(maxWidth: 32)
                            if state.daysPerWeek.count == 4 { Text(stamp(report.days[i*7].id)).font(.caption) }
                        }.frame(maxWidth: .infinity)
                            .accessibilityLabel("第 \(i+1) 周，\(count) 天记下" + state.id)
                    }
                }
                if state.daysPerWeek.count == 12 {
                    HStack {
                        Text(stamp(report.days[0].id))
                        Spacer()
                        Text(stamp(report.days[report.days.count-1].id))
                    }.longHint()
                }
                Text("每周提到的天数 · 下方按时段统计标记次数").longHint()
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { i in
                        VStack(spacing: 4) {
                            Text(["00–06","06–12","12–18","18–24"][i]).font(.caption.monospacedDigit())
                            Text("\(state.timeSlots[i]) 次").font(.callout.weight(.medium))
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(gold.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                Text("共 \(state.sources.count) 次自述。整条记录的感受按开始时间展示，未标记的时段保留空白。").longHint()
                evidence(state.sources, limit: $feelingLimit)
            } else {
                Text("还没有感受记录。可以在录音时标记「精力充沛」或「疲惫」，也可以用自己的话写下感受。").longHint()
            }
        }.longCard()
    }

    private func topics(_ report: LongReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("反复提到的事", systemImage: "quote.bubble").font(.headline).foregroundStyle(tint)
            if let current = report.topics.first(where: { $0.id == topic }) ?? report.topics.first {
                chips(report.topics.map(\.id), active: query.isEmpty ? current.id : nil, color: tint) { value in
                    topic = value
                    search("")
                }
            } else {
                Text("还没找到跨两周重复的关键词。试试输入一个你关心的词。").longHint()
            }
            HStack {
                TextField("在这段时间里查一个词", text: $draft)
                    .textFieldStyle(.roundedBorder).onSubmit { search(draft) }
                if !query.isEmpty || !draft.isEmpty {
                    Button { search("") } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清除关键词")
                }
                Button("查找") { search(draft) }.fixedSize()
            }
            if !query.isEmpty {
                if let result { topicResults(result) }
                else { ProgressView("正在查找…") }
            } else if let current = report.topics.first(where: { $0.id == topic }) ?? report.topics.first {
                topicResults(current)
            }
            Text("自动列出在至少两周的记忆或想法线索中重复出现的词。手动查找也会搜索随记、录音标题和机器转写。相同词可能有不同含义，点开原记录核对。").longHint()
        }.longCard()
        .task(id: Search(query: query, generation: report.generation)) {
            let text = query
            guard !text.isEmpty else { return }
            let work = Task.detached(priority: .userInitiated) { report.search(text) }
            let matches = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            if !Task.isCancelled && query == text { result = matches }
        }
    }

    private func search(_ text: String) {
        model.stopPlayer()
        draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft != query { result = nil }
        query = draft
        topicLimit = 3
    }

    @ViewBuilder private func topicResults(_ term: LongReview.Topic) -> some View {
        if term.sources.isEmpty {
            Text("没有找到「\(term.id)」的记录。").longHint()
        } else {
            Text("「\(term.id)」出现在 \(term.weekCount) 周、\(term.dayCount) 天的记录里。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if term.savedCount > 0 {
                Text("其中有 \(term.savedCount) 条已保存的记忆，已合并关联原文。").longHint()
            }
            evidence(term.sources, limit: $topicLimit)
        }
    }

    private func chips(_ names: [String], active: String?, color: Color, choose: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(names, id: \.self) { name in
                    let chosen = active == name
                    Button { model.stopPlayer(); choose(name) } label: {
                        Text(name).font(.callout).lineLimit(1).frame(maxWidth: 170)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .foregroundStyle(chosen ? .white : color)
                            .background(chosen ? color : color.opacity(0.09), in: Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private func evidence(_ rows: [LongReview.Evidence], limit: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows.prefix(limit.wrappedValue)) { source in
                Divider()
                HStack {
                    Text(stamp(source.time) + "  " + CompanionStyle.time(source.time) + " · " + source.label)
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let offset = source.offset,
                       let audio = source.item.kind == .memory ? source.item.playableSource(in: model.items) : source.item,
                       audio.kind == .voice, (0..<audio.seconds).contains(offset) {
                        Button(model.playing == audio.id ? "停止" : "回听") {
                            if model.playing == audio.id { model.stopPlayer() }
                            else if (audio.expires ?? .distantFuture) > Date() { model.play(audio, at: offset) }
                            else { model.reload() }
                        }.fixedSize()
                    }
                    Button("原记录") { open(source.item.id) }.fixedSize()
                }
                Text(source.text).lineLimit(3).textSelection(.enabled)
                if source.item.kind == .memory { IdeaProgressButton(model: model, item: source.item) }
            }
            if rows.count > limit.wrappedValue {
                Button("再看几条 · 还有 \(rows.count - limit.wrappedValue) 条") { limit.wrappedValue += 5 }
            }
        }.font(.callout)
    }
}

private extension View {
    func longCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.white, in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
    }
    func longHint() -> some View {
        font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
