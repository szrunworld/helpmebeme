import SwiftUI

struct ReviewView<Detail: View>: View {
    @ObservedObject var model: AudioJournal
    @Binding var selectedDay: Date?
    let detail: (Entry) -> Detail
    @State private var original: UUID?
    @State private var clock = Date()
    @State private var snapshot: Snapshot?
    private var day: Date { Calendar.current.startOfDay(for: selectedDay ?? clock) }

    private struct Snapshot {
        let review: DayReview
        let recap: EveningReview
    }

    private enum RangeMode { case daily, weekly, longTerm }
    @State private var mode: RangeMode = .daily
    @State private var weekEnd: Date?
    @State private var longEnd: Date?
    @State private var span: LongReview.Span = .month
    @State private var suggestion: String?
    @State private var running = false
    @State private var status: String?
    @State private var candidate: Entry?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @Environment(\.scenePhase) private var phase
    private let accent = CompanionStyle.forest

    var body: some View {
        let entry = original.flatMap { id in model.items.first { $0.id == id } }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Picker("时间范围", selection: $mode) {
                    Text("每日回顾").tag(RangeMode.daily)
                    Text("七天回顾").tag(RangeMode.weekly)
                    Text("长期回顾").tag(RangeMode.longTerm)
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    DatePicker(mode == .daily ? "回顾日期" : "回顾截至", selection: dateSelection,
                               in: ...Date(), displayedComponents: .date).font(.headline)
                        .environment(\.locale, CompanionStyle.chinese)
                    if mode == .longTerm {
                        Spacer()
                        Picker("周数", selection: $span) {
                            Text("4 周").tag(LongReview.Span.month)
                            Text("12 周").tag(LongReview.Span.quarter)
                        }.labelsHidden().fixedSize()
                    }
                }
                if mode == .longTerm {
                    LongView(model: model, ending: dateSelection.wrappedValue, span: span,
                             open: showOriginal) { date in
                        weekEnd = date
                        mode = .weekly
                    }
                } else if mode == .weekly {
                    WeeklyView(model: model, ending: dateSelection.wrappedValue) { date in
                        select(date)
                        mode = .daily
                    }
                } else if let snapshot {
                    EveningView(model: model, recap: snapshot.recap, review: snapshot.review, open: showOriginal) { draft in
                        model.stopPlayer()
                        candidate = draft
                    }.id(day)
                    if !snapshot.review.sources.isEmpty { sources(snapshot.review) }
                }
            }.padding(.horizontal, CompanionStyle.inset).padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHidden(entry != nil)
        .allowsHitTesting(entry == nil)
        .overlay {
            if let entry {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button {
                            model.stopPlayer()
                            original = nil
                        } label: { Label("返回回顾", systemImage: "chevron.left") }
                        Spacer()
                        Text(CompanionStyle.date(entry.start)).font(.callout).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        detail(entry).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.horizontal, CompanionStyle.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(CompanionStyle.paper)
            }
        }
        .sheet(item: $candidate) { memory in
            let existing = model.items.contains { $0.id == memory.id }
            MemoryEditor(model: model, memory: memory, existing: existing)
        }
        .onReceive(model.$items) { items in
            if let original, !items.contains(where: { $0.id == original }) { self.original = nil }
            refresh(items)
        }
        .onChange(of: snapshot?.review.sources) { _, _ in reset() }
        .onChange(of: mode) { _, _ in reset() }
        .onChange(of: day) { _, _ in reset(); refresh(model.items) }
        .onChange(of: phase) { _, value in
            if value == .background { reset() }
            if value == .active { clock = Date(); model.reload() }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                clock = Date()
                if model.items.contains(where: { ($0.expires ?? .distantFuture) <= clock }) { model.reload() }
                else { refresh(model.items) }
            }
        }
        .onDisappear { reset() }
    }

    private var dateSelection: Binding<Date> {
        Binding(get: {
            switch mode {
            case .daily: return day
            case .weekly: return Calendar.current.startOfDay(for: weekEnd ?? clock)
            case .longTerm: return Calendar.current.startOfDay(for: longEnd ?? clock)
            }
        }, set: { date in
            let value = Calendar.current.isDateInToday(date) ? nil : date
            switch mode {
            case .daily: select(date)
            case .weekly: weekEnd = value
            case .longTerm: longEnd = value
            }
        })
    }

    private func showOriginal(_ id: UUID) {
        model.stopPlayer()
        model.reload()
        if model.items.contains(where: { $0.id == id }) { original = id }
        else { model.message = "原记录已删除或到期。" }
    }

    private func select(_ date: Date) {
        selectedDay = Calendar.current.isDateInToday(date) ? nil : Calendar.current.startOfDay(for: date)
    }

    // Recompute on journal changes, never on each audio playback tick.
    private func refresh(_ items: [Entry]) {
        let now = Date()
        snapshot = Snapshot(review: DayReview(items: items, date: day, now: now),
                            recap: EveningReview(items: items, date: day, now: now))
    }

    @ViewBuilder private func sources(_ review: DayReview) -> some View {
        Text("当天来源 · \(review.sources.count)").font(.headline).padding(.top, 6)
        if DeviceReview.supported {
            if running { ProgressView("正在本机生成…") }
            else {
                Button(suggestion == nil ? "在本机生成 AI 回顾" : "重新生成") {
                    generate(review.modelInput)
                }.buttonStyle(.borderedProminent)
            }
            Text("只使用下方前 12 条来源各自的前 80 个字符。生成内容仅供核对，不会自动保存。")
                .font(.caption).foregroundStyle(.secondary)
            if let suggestion { Text(suggestion).textSelection(.enabled) }
        }
        if let status { Text(status).foregroundStyle(.secondary) }
        ForEach(Array(review.sources.enumerated()), id: \.element.id) { i, source in
            sourceCard(source, number: i + 1)
        }
    }

    private func sourceCard(_ source: DayReview.Source, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("[\(number)]  " + source.start.formatted(date: .omitted, time: .shortened))
                Text(source.type)
                if source.isTranscript { Text("· 机器转写") }
            }.font(.callout).foregroundStyle(accent)
            Text(source.excerpt).textSelection(.enabled).font(.body)
            if let entry = model.items.first(where: { $0.id == source.id }) {
                if entry.kind == .desktop {
                    let end = entry.start.addingTimeInterval(entry.seconds)
                    let dayEnd = Calendar.current.dateInterval(of: .day, for: day)!.end
                    Text("当天 " + reviewDuration(min(end, dayEnd, Date()).timeIntervalSince(source.start)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                #if os(iOS)
                if entry.kind == .voice { HealthButton(item: entry) }
                #endif
            }
            HStack {
                if let offset = source.offset, let entry = model.items.first(where: { $0.id == source.id }) {
                    Button(model.playing == entry.id ? "停止" : "回听原声") {
                        if model.playing == entry.id { model.stopPlayer() } else { model.play(entry, at: offset) }
                    }
                }
                Spacer()
                Button("原记录") { showOriginal(source.id) }
                Button("留作记忆") { model.stopPlayer(); candidate = source.memoryDraft }
            }.foregroundStyle(accent)
        }.padding(16).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
    }

    private func reset() {
        generation = UUID()
        job?.cancel()
        running = false
        status = nil
        suggestion = nil
        model.stopPlayer()
    }

    private func generate(_ input: String) {
        reset()
        let token = generation
        running = true
        job = Task {
            defer { if token == generation { running = false } }
            do {
                let draft = try await DeviceReview.suggest(input)
                guard !Task.isCancelled, generation == token else { return }
                suggestion = draft
                if draft == nil { status = "设备端模型暂不可用。" }
            } catch {
                if !Task.isCancelled && generation == token { status = "生成未完成，请直接查看原始记录。" }
            }
        }
    }
}

private extension DayReview.Source {
    var memoryDraft: Entry {
        var memory = Entry(.memory, title: excerpt, start: start)
        memory.sourceID = id
        memory.sourceOffset = offset
        return memory
    }
}
