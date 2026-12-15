import SwiftUI
import UniformTypeIdentifiers

private let forest = CompanionStyle.forest
private let paper = CompanionStyle.paper
private let ink = CompanionStyle.ink

private func clock(_ seconds: Double) -> String {
    String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
}

private struct SummaryFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(_ entry: Entry) throws { data = try DesktopSummary.encode(entry) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw JournalError.invalid }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@main
struct Companion: App {
    #if os(iOS)
    // Register WatchConnectivity at application startup, including background launches.
    private let journal = AudioJournal()
    #endif
    var body: some Scene {
        #if os(macOS)
        Window("HelpMeBe.Me", id: "timeline") {
            Timeline().frame(minWidth: 430, minHeight: 600)
        }
        .defaultSize(width: 530, height: 790)
        #else
        WindowGroup { Timeline(model: journal) }
        #endif
    }
}

private struct Timeline: View {
    #if os(iOS)
    @ObservedObject var model: AudioJournal
    #else
    @StateObject private var model = AudioJournal()
    @StateObject private var activity = MacActivity()
    @State private var choosingApps = false
    #endif
    @State private var editing: Entry?
    @State private var removing: Entry?
    @State private var preview: Entry?
    @State private var importing = false
    @State private var audioImport = false
    @State private var incoming: PendingVoice?
    @State private var exporting = false
    @State private var file: SummaryFile?
    @State private var chooseRetention = false
    @State private var center: CenterPage?
    @State private var browsingDate: Date?
    @State private var archive = false
    private enum Section: String, CaseIterable { case timeline = "时间线", review = "回顾", recall = "找回", memories = "记忆" }
    @State private var section: Section = .timeline
    @State private var memoryFilter = MemoryListFilter.all
    @State private var query = ""
    @State private var expanded: Set<UUID> = []
    @State private var eraseText: Entry?
    @AppStorage("voiceRetention") private var retention = ""
    private var busy: Bool { model.draft != nil || model.pending }
    private var filtered: [Entry] {
        model.items.filter {
            section == .memories ? $0.kind == .memory && memoryFilter.matches($0) : $0.kind != .memory
        }.filter { item in
            query.isEmpty || item.title.localizedCaseInsensitiveContains(query)
                || item.feeling.localizedCaseInsensitiveContains(query)
                || item.memoryDetails?.reason.localizedCaseInsensitiveContains(query) == true
                || item.transcript?.lines.contains { $0.text.localizedCaseInsensitiveContains(query) } == true
                || item.checkIns.contains { $0.feeling.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ZStack {
                    Circle().trim(from: 0.13, to: 0.98)
                        .stroke(forest, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-64))
                    Circle().fill(forest).frame(width: 4, height: 4).offset(x: 8, y: -7)
                }.frame(width: 22, height: 22)
                Text("HelpMeBe.Me").font(.system(size: 20, design: .serif)).lineLimit(1).minimumScaleFactor(0.68)
                Spacer()
                Button { openCenter(.devices) } label: {
                    Label("设备", systemImage: "laptopcomputer.and.iphone").font(.callout)
                }.disabled(busy)
                Button { openCenter(.privacy) } label: {
                    Label("隐私", systemImage: "lock").font(.callout)
                }.disabled(busy)
            }.padding(.horizontal, 22).padding(.vertical, 15)
            #if os(macOS)
            if let deadline = activity.deadline {
                HStack {
                    Label("正在记录所选应用 · 至 " + deadline.formatted(date: .omitted, time: .shortened), systemImage: "macwindow")
                    Spacer()
                    Button("停止") { activity.stop() }
                }.font(.callout).foregroundStyle(forest).padding(.horizontal, 22).padding(.bottom, 10)
            }
            #endif
            HStack(spacing: 4) {
                ForEach(Section.allCases, id: \.self) { page in
                    Button {
                        if page == .timeline && section == page { showToday() }
                        section = page
                    } label: {
                        Text(page.rawValue).font(.callout.weight(section == page ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(section == page ? forest : CompanionStyle.muted)
                            .background(section == page ? Color.white : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(section == page ? .isSelected : [])
                }
            }.padding(4).background(forest.opacity(0.07), in: Capsule()).disabled(busy)
                .padding(.horizontal, CompanionStyle.inset).padding(.bottom, 14)
            if section == .review {
                ReviewView(model: model, selectedDay: $browsingDate) { row($0) }
            } else if section == .recall {
                FindView(model: model)
            } else if section == .timeline && !archive {
                if busy { recorder.padding(.horizontal, 20).padding(.bottom, 12) }
                TodayView(model: model, date: $browsingDate, record: {
                    if retention.isEmpty { chooseRetention = true } else { begin(retention) }
                }, note: { date in
                    editing = Entry(.note, title: "", start: date)
                }, archive: {
                    model.stopPlayer()
                    model.reload()
                    archive = true
                }, devices: { openCenter(.devices) }, privacy: { openCenter(.privacy) },
                   detail: { row($0) }, actions: { addActions })
            } else {
                timeline
            }
        }
        .onChange(of: section) { _, _ in query = ""; archive = false; memoryFilter = .all; model.stopPlayer(); model.reload() }
        #if os(macOS)
        .sheet(isPresented: $choosingApps) {
            ActivitySetup { apps, minutes in activity.start(apps, minutes: minutes, model: model) }
        }
        .onDisappear { activity.stop() }
        #endif
        .sheet(item: $center) { page in DeviceCenter(model: model, page: page) }
        .modifier(TimelineActions(model: model, editing: $editing, incoming: $incoming,
                    importing: $importing, audioImport: $audioImport, preview: $preview, file: $file,
                    exporting: $exporting, removing: $removing, eraseText: $eraseText,
                    chooseRetention: $chooseRetention, browsingDate: $browsingDate, query: $query,
                    retention: $retention, begin: begin))
    }

    private func openCenter(_ page: CenterPage) {
        model.stopPlayer()
        model.reload()
        center = page
    }

    private func showToday() {
        query = ""
        archive = false
        browsingDate = nil
        model.stopPlayer()
        model.reload()
    }

    @ViewBuilder private var addActions: some View {
        #if os(macOS)
        if section == .timeline && activity.deadline == nil {
            Button { choosingApps = true } label: { Label("记录应用", systemImage: "macwindow") }
                .disabled(busy || !model.ready)
        }
        #endif
        Menu {
            Button("导入手表或手机录音") { audioImport = true; importing = true }
            #if os(macOS)
            Button("添加电脑活动摘要") {
                editing = Entry(.desktop, title: "", start: Date().addingTimeInterval(-1800), temporary: true)
            }
            #endif
            Button("导入 Mac 摘要") { audioImport = false; importing = true }
        } label: { Label("添加记录", systemImage: "plus.circle") }
        .fixedSize().disabled(busy || !model.ready)
    }

    private var timeline: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(section == .memories ? "我选择留下的" : "全部记录").font(.title3.bold())
                        Spacer()
                        if section == .memories {
                            Button {
                                memoryFilter = .all
                                editing = Entry(.memory, title: "")
                            } label: { Label("写记忆", systemImage: "plus.circle") }.disabled(!model.ready)
                        }
                        if section == .timeline {
                            Button { showToday() } label: { Label("回到今天", systemImage: "calendar") }
                        }
                    }
                    if section == .memories {
                        Picker("分类", selection: $memoryFilter) {
                            ForEach(MemoryListFilter.allCases, id: \.self) { value in
                                Text(value.rawValue).tag(value)
                            }
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    if !model.items.isEmpty {
                        TextField(section == .memories ? "搜索记忆" : "搜索标题、感受和转写文字", text: $query)
                            .textFieldStyle(.roundedBorder)
                    }
                    if filtered.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "leaf").font(.title2).foregroundStyle(forest)
                            Text(query.isEmpty && memoryFilter == .all ? (section == .memories ? "还没有确认的记忆" : "时间线还是空的") : "没有匹配的记录")
                                .font(.headline)
                            Text(query.isEmpty ? (section == .memories ? "在「回顾」里留下一句话，或直接写一条想法和决定。" : "录音、随记和导入的电脑活动\n会按发生时间排列在这里。") : "试试另一个关键词。")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 35)
                    }
                    let dates = Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.start) }
                    ForEach(dates.keys.sorted(by: >), id: \.self) { date in
                        Text(date.formatted(.dateTime.year().month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                            .font(.callout.weight(.medium)).foregroundStyle(forest)
                        ForEach(dates[date] ?? []) { item in row(item) }
                    }
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            }
    }

    private func begin(_ policy: String) {
        retention = policy
        query = ""
        Task { await model.start(temporary: policy == "week") }
    }

    private var recorder: some View {
        VStack(spacing: 15) {
            if let draft = model.draft {
                HStack {
                    Circle().fill(model.paused ? .orange : .red).frame(width: 9, height: 9)
                    Text(model.paused ? "已暂停" : "正在录音")
                    Spacer()
                    Text(clock(model.elapsed)).monospacedDigit().font(.title2)
                }
                HStack(spacing: 20) {
                    Button(model.paused ? "继续" : "暂停") { model.togglePause() }
                    Button("标记 · \(draft.markers.count)") { model.mark() }.disabled(model.paused)
                    Spacer()
                    Button("结束录音") { model.finish() }.buttonStyle(.borderedProminent)
                }
                HStack {
                    Menu {
                        ForEach(EveningReview.quickFeelings, id: \.self) { feeling in
                            Button(feeling) { model.mark(feeling: feeling) }
                        }
                    } label: { Label("记下此刻的感受", systemImage: "leaf") }
                    .fixedSize().disabled(model.paused)
                    Spacer()
                    if let moment = draft.checkIns.last {
                        Text(clock(moment.offset) + " · " + moment.feeling).font(.caption)
                    }
                }
                if model.savedParts > 0 {
                    Text("已分段保存 · \(model.savedParts) 段").font(.caption).foregroundStyle(forest)
                }
                Text("请保持应用在前台，中断时会尝试保留已录部分。").font(.caption)
            } else if model.pending {
                ProgressView("等待麦克风授权")
                Button("取消") { model.cancelRequest() }
            }
        }.frame(maxWidth: .infinity).padding(20)
            .background(Color(red: 0.91, green: 0.94, blue: 0.92), in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private func transcriptControls(_ item: Entry) -> some View {
        let active = model.transcribing == item.id
        let text = item.transcript
        if active {
            HStack {
                ProgressView().controlSize(.small)
                Text("本机转写 · 已完成 \(text?.completed ?? 0) 段").font(.caption)
                Spacer()
                Button("取消") { model.cancelSpeech() }
            }
        } else if let text, !text.done {
            Button("继续转写 · 已完成 \(text.completed)/\(text.total) 段") {
                model.transcribe(item, locale: text.locale)
            }.disabled(model.transcribing != nil)
        } else if text == nil {
            Menu {
                Button("普通话") { model.transcribe(item, locale: "zh-CN") }
                Button("英语（美国）") { model.transcribe(item, locale: "en-US") }
            } label: {
                Label("本机转写", systemImage: "text.bubble")
            }.fixedSize().disabled(model.transcribing != nil)
        }
        if let text {
            let matching = text.lines.filter { !query.isEmpty && $0.text.localizedCaseInsensitiveContains(query) }
            if text.lines.isEmpty && text.done {
                Text("没有识别出语音，可以回听原声。").font(.callout)
            } else if !text.lines.isEmpty {
                DisclosureGroup("转写文字 · \(text.locale == "zh-CN" ? "普通话" : "英语")",
                    isExpanded: Binding(get: { expanded.contains(item.id) }, set: { open in
                        if open { expanded.insert(item.id) } else { expanded.remove(item.id) }
                    })) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(text.lines.indices, id: \.self) { i in
                            lineButton(text.lines[i], in: item)
                        }
                    }.padding(.top, 6)
                }
                if !expanded.contains(item.id) {
                    ForEach(Array(matching.prefix(3).enumerated()), id: \.offset) { _, line in
                        lineButton(line, in: item)
                    }
                }
                Text("机器转写可能有误，点句子回听原声。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lineButton(_ line: Transcript.Line, in item: Entry) -> some View {
        Button {
            model.play(item, at: line.offset)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(clock(line.offset)).font(.caption.monospacedDigit()).foregroundStyle(forest)
                Text(line.text).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func row(_ item: Entry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                let voice = item.kind == .voice
                Image(systemName: voice ? "waveform" : item.kind == .desktop ? "laptopcomputer" : "pencil")
                Text(item.start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                Text(voice ? clock(item.seconds) : item.kind == .desktop ? item.categoryName + " · " + reviewDuration(item.seconds) : item.kind == .memory ? (item.memoryDetails?.category.title ?? "记忆") : "随记")
                Spacer()
                Menu {
                    if item.kind != .desktop {
                        Button(item.kind == .memory ? "编辑记忆" : "编辑记录和感受") { editing = item }.disabled(model.transcribing == item.id)
                        if item.transcript != nil {
                            Button("删除转写文字", role: .destructive) { eraseText = item }
                        }
                    } else {
                        Button("导出明文摘要") {
                            do { file = try SummaryFile(item); exporting = true }
                            catch { model.message = error.localizedDescription }
                        }
                    }
                    Button("删除", role: .destructive) { removing = item }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 38, height: 30) }
                .fixedSize().accessibilityLabel("记录选项")
            }.foregroundStyle(forest).font(.callout)
            if item.receivedCopy == true {
                Label(item.importedFromWatch == true ? "附近传输 · 手表录音" : "附近传输 · 本机副本", systemImage: "arrow.left.arrow.right")
                    .font(.caption).foregroundStyle(forest)
            } else if let watch = item.importedFromWatch {
                Label(item.pairedWatch == true ? "配对手表录音" : watch ? "手表录音 · 手动导入" : "录音文件 · 手动导入", systemImage: watch ? "applewatch" : "doc")
                    .font(.caption).foregroundStyle(forest)
            }
            Text(item.title).font(.headline).textSelection(.enabled)
            if let details = item.memoryDetails {
                if details.category == .decision {
                    Text(details.reason.isEmpty ? "尚未填写理由" : "当时的理由 · " + details.reason)
                        .font(.callout).textSelection(.enabled)
                } else if details.category == .idea {
                    HStack {
                        Text(details.completed ? "已完成" : "待跟进").foregroundStyle(forest)
                        Spacer()
                        IdeaProgressButton(model: model, item: item)
                    }
                }
            }
            if item.kind == .memory && item.sourceOffset != nil {
                if let source = item.playableSource(in: model.items) {
                    Button(model.playing == source.id ? "停止" : "回听记忆原声") {
                        if model.playing == source.id { model.stopPlayer() }
                        else { model.play(source, at: item.sourceOffset ?? 0) }
                    }
                } else { Text("原声已删除或到期，文字仍保留。").font(.caption).foregroundStyle(.secondary) }
            }
            if !item.feeling.isEmpty { Text("当时的感受 · " + item.feeling).font(.callout) }
            if item.interrupted {
                Text(item.seconds > 0 ? "录音曾中断，请回听确认" : "录音未完成，无法播放")
                    .foregroundStyle(.orange).font(.callout)
            }
            if item.kind == .voice && item.seconds > 0 {
                let playing = model.playing == item.id
                HStack {
                    Button {
                        if playing { model.stopPlayer() } else { model.play(item) }
                    } label: {
                        Label(playing ? "停止" : "回放", systemImage: playing ? "stop.fill" : "play.fill")
                    }
                    if playing {
                        Slider(value: Binding(get: { model.position }, set: { model.seek($0) }), in: 0...item.seconds)
                        Text(clock(model.position)).monospacedDigit().font(.caption)
                    } else {
                        Spacer()
                        Button("补记感受") { editing = item }.disabled(model.transcribing == item.id)
                    }
                }.frame(minHeight: 34)
                #if os(iOS)
                HealthButton(item: item)
                #endif
                transcriptControls(item)
                if !item.checkIns.isEmpty {
                    Text("我的感受 · 点击回听").font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(item.checkIns.indices, id: \.self) { i in
                                let moment = item.checkIns[i]
                                Button(clock(moment.offset) + "  " + moment.feeling) {
                                    model.play(item, at: moment.offset)
                                }.padding(8).background(forest.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
                if !item.markers.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(item.markers.indices, id: \.self) { i in
                                Button("▸ " + clock(item.markers[i])) { model.play(item, at: item.markers[i]) }
                            }
                        }
                    }
                }
            }
            Text(item.expires.map { $0.formatted() + " 到期" } ?? "本机保存，直到你删除")
                .foregroundStyle(.secondary).font(.caption)
        }.padding(15).background(Color.white, in: RoundedRectangle(cornerRadius: 16)).disabled(busy)
    }
}

private struct EditItem: View {
    @State var item: Entry
    let existing: Bool
    let commit: (Entry, Bool) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var end = Date()
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.kind == .desktop ? "一段电脑活动" : item.kind == .memory ? "编辑记忆" : "记下这一刻").font(.title2)
            TextField(item.kind == .voice ? "给录音起个名字" : "发生了什么？", text: $item.title, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
            if item.kind == .desktop {
                DatePicker("开始", selection: $item.start, in: Date().addingTimeInterval(-7 * 86400)...Date())
                DatePicker("结束", selection: $end, in: ...Date())
                Text("只写愿意分享的摘要，最多 120 字。七天后清除。").font(.caption)
            } else {
                if item.kind != .memory {
                    HStack {
                        TextField("当时感觉怎么样？（选填）", text: $item.feeling).textFieldStyle(.roundedBorder)
                        Menu("选感受") {
                            ForEach(EveningReview.quickFeelings, id: \.self) { feeling in
                                Button(feeling) { item.feeling = feeling }
                            }
                        }.fixedSize()
                    }
                }
                if item.kind == .voice {
                    Toggle("保留到我删除", isOn: Binding(get: { item.expires == nil }, set: {
                        item.expires = $0 ? nil : Date().addingTimeInterval(7 * 86400)
                    }))
                    if !item.checkIns.isEmpty {
                        Button("移除所有感受标记（保存后生效）", role: .destructive) { item.checkIns = [] }
                    }
                    if let until = item.expires { Text("清理日期 " + until.formatted()).font(.caption) }
                } else if !existing {
                    DatePicker("发生时间", selection: $item.start, in: ...Date())
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("保存") {
                    do {
                        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if item.kind == .desktop {
                            item.seconds = end.timeIntervalSince(item.start)
                            guard item.title.count <= 120, (1...86400).contains(item.seconds) else {
                                issue = "摘要最多 120 字。请检查起止时间，时长不超过一天。"; return
                            }
                            item.expires = item.start.addingTimeInterval(7 * 86400)
                        }
                        try commit(item, existing)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(25).tint(forest).frame(minWidth: 300)
    }
}

private struct ImportVoiceSheet: View {
    let pending: PendingVoice
    let commit: (VoiceImport, String, Date, Bool, Bool) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var start = Date()
    @State private var watch = false
    @State private var temporary = true
    @State private var file: VoiceImport?
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("将原声放回时间线").font(.title2)
            if let file {
                Text("M4A · " + clock(file.seconds)).font(.callout.monospacedDigit())
                TextField("录音标题（选填）", text: $title).textFieldStyle(.roundedBorder)
                DatePicker("录制时间", selection: $start, in: ...Date())
                Text("时间默认是现在，请按实际录制时间修改。").font(.caption)
                Toggle("来自 Apple Watch", isOn: $watch)
                Toggle("导入 7 天后清除本机副本", isOn: $temporary)
                Text("请确认你有权保存这段声音。只复制到本机，保留外部原文件。转写需单独启动。").font(.callout)
            } else if issue.isEmpty { ProgressView("正在检查录音") }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("确认导入") {
                    guard let file else { return }
                    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        try commit(file, clean.isEmpty ? "导入的录音" : clean, start, watch, temporary)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(file == nil)
            }
        }.padding(24).frame(minWidth: 300).tint(forest)
        .task {
            let url = pending.url
            do { file = try await Task.detached(priority: .userInitiated) { try VoiceImport(url: url) }.value }
            catch { issue = error.localizedDescription }
        }
    }
}


private struct TimelineActions: ViewModifier {
    @ObservedObject var model: AudioJournal
    @Environment(\.scenePhase) private var scenePhase
    @Binding var editing: Entry?
    @Binding var incoming: PendingVoice?
    @Binding var importing: Bool
    @Binding var audioImport: Bool
    @Binding var preview: Entry?
    @Binding var file: SummaryFile?
    @Binding var exporting: Bool
    @Binding var removing: Entry?
    @Binding var eraseText: Entry?
    @Binding var chooseRetention: Bool
    @Binding var browsingDate: Date?
    @Binding var query: String
    @Binding var retention: String
    let begin: (String) -> Void

    func body(content: Content) -> some View {
        content
        .background(paper).foregroundStyle(ink).tint(forest).preferredColorScheme(.light)
        .buttonStyle(.borderless)
        .onChange(of: scenePhase) { _, phase in model.sceneChanged(phase) }
        .onDisappear { model.cancelRequest(); model.cancelSpeech(); model.finish(interrupted: true); model.stopPlayer() }
        .sheet(item: $editing) { item in
            let existing = model.items.contains(where: { $0.id == item.id })
            if item.kind == .memory {
                MemoryEditor(model: model, memory: item, existing: existing) { query = "" }
            } else {
                EditItem(item: item, existing: existing) { updated, existing in
                    try model.save(updated, edit: existing)
                    if !existing { reveal(updated.start) }
                    query = ""
                }
            }
        }
        .sheet(item: $incoming) { pending in
            ImportVoiceSheet(pending: pending) { file, title, start, watch, temporary in
                try model.importVoice(file, title: title, start: start, watch: watch, temporary: temporary)
                reveal(start)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: audioImport ? [.mpeg4Audio] : [.json]) { result in
            do {
                let url = try result.get()
                if audioImport { incoming = PendingVoice(url: url); return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                preview = try DesktopSummary.decode(handle.read(upToCount: 16385) ?? Data())
            } catch { model.message = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: file, contentType: .json, defaultFilename: "HelpMeBe-Activity") { result in
            if case .failure(let error) = result { model.message = error.localizedDescription }
            file = nil
        }
        .alert("导入这条电脑活动？", isPresented: presented($preview), presenting: preview) { item in
            Button("导入") {
                do { try model.save(item); reveal(item.start) } catch { model.message = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { item in Text("\(item.title)\n\(item.start.formatted()) · \(item.categoryName) · \(reviewDuration(item.seconds))\n自发生时起保留 7 天。") }
        .alert("删除转写文字？", isPresented: presented($eraseText), presenting: eraseText) { item in
            Button("删除转写", role: .destructive) { model.clearTranscript(item.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("保留录音和标记，可以重新选择语言转写。") }
        .alert("删除这条记录？", isPresented: presented($removing), presenting: removing) { item in
            Button("删除", role: .destructive) { model.remove(item) }
            Button("取消", role: .cancel) {}
        } message: { entry in
            Text(entry.kind == .memory ? "这条记忆将从本机删除，原始记录不受影响。" :
                 "本机记录、原声、转写和备注将一并删除，无法恢复。独立保存的记忆、手表副本和外部文件不受影响。")
        }
        .alert("录音保留多久？", isPresented: $chooseRetention) {
            Button("保留到我删除") { begin("keep") }
            Button("7 天后清除") { begin("week") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选择后开始录音。只在本机保存，不上传。请先征得在场者同意。可在每段录音里单独修改。")
        }
        .alert("HelpMeBe.Me", isPresented: presented($model.message)) { Button("好") {} }
            message: { Text(model.message ?? "") }
    }

    private func reveal(_ start: Date) {
        browsingDate = Calendar.current.isDateInToday(start) ? nil : Calendar.current.startOfDay(for: start)
        query = ""
    }

    private func presented<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

}
