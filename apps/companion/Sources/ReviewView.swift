import SwiftUI

struct ReviewView: View {
    @ObservedObject var model: AudioJournal
    @State private var day = Date()
    @State private var suggestion: String?
    @State private var running = false
    @State private var status: String?
    @State private var candidate: DayReview.Source?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @Environment(\.scenePhase) private var phase
    private let accent = Color(red: 0.23, green: 0.36, blue: 0.32)

    var body: some View {
        let review = DayReview(items: model.items, date: day)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DatePicker("每日回顾", selection: $day, in: ...Date(), displayedComponents: .date)
                    .font(.headline)
                if review.sources.isEmpty {
                    Text("这一天还没有可用的记录。")
                        .font(.title3).padding(.vertical, 30)
                    Text("录音、随记或电脑摘要会出现在这里。没有记录的时间保留空白。")
                        .foregroundStyle(.secondary)
                } else {
                    summary(review)
                    if DeviceReview.supported {
                        if running { ProgressView("正在本机生成…") }
                        else {
                            Button(suggestion == nil ? "在本机生成 AI 回顾" : "重新生成") {
                                generate(review.modelInput)
                            }.buttonStyle(.borderedProminent)
                        }
                        Text("只使用前 12 条来源各自的前 80 个字符。生成内容仅供核对，不会自动保存。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let suggestion { Text(suggestion).textSelection(.enabled) }
                    } else {
                        Text("本机的生成式模型不可用，以下内容直接摘自记录。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let status { Text(status).foregroundStyle(.secondary) }
                    ForEach(Array(review.sources.enumerated()), id: \.element.id) { i, source in
                        sourceCard(source, number: i + 1)
                    }
                }
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $candidate) { source in
            SaveMemory(source: source) { text in
                guard model.items.contains(where: { $0.id == source.id && ($0.expires ?? .distantFuture) > Date() })
                else { throw JournalError.unavailable }
                var memory = Entry(.memory, title: text, start: source.start)
                memory.sourceID = source.id
                memory.sourceOffset = source.offset
                try model.save(memory)
                status = "已留作记忆，可在「记忆」里查看和删除。"
            }
        }
        .onChange(of: review.sources) { _, _ in reset() }
        .onChange(of: day) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onDisappear { reset() }
    }

    private func summary(_ review: DayReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("这一天留下了 \(review.sources.count) 条记录。")
                .font(.system(size: 21, design: .serif))
            if review.desktopSeconds > 0 { Text("电脑活动  \(duration(review.desktopSeconds)) · 重叠时段只算一次") }
            if review.recordingSeconds > 0 { Text("当天开始的录音  \(duration(review.recordingSeconds))") }
            if review.notes > 0 { Text("随记  \(review.notes) 条") }
            Text("不同来源可能重叠，时长分开显示。").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private func duration(_ seconds: Double) -> String {
        let t = Int(seconds.rounded())
        return t < 60 ? "\(t) 秒" : t < 3600 ? "\(t / 60) 分钟" : "\(t / 3600) 小时 \(t / 60 % 60) 分钟"
    }

    private func sourceCard(_ source: DayReview.Source, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("[\(number)]  " + source.start.formatted(date: .omitted, time: .shortened))
                Text(source.type)
                if source.isTranscript { Text("· 机器转写") }
            }.font(.callout).foregroundStyle(accent)
            Text(source.excerpt).textSelection(.enabled).font(.body)
            HStack {
                if let offset = source.offset, let entry = model.items.first(where: { $0.id == source.id }) {
                    Button(model.playing == entry.id ? "停止" : "回听原声") {
                        if model.playing == entry.id { model.stopPlayer() } else { model.play(entry, at: offset) }
                    }
                }
                Spacer()
                Button("留作记忆") { candidate = source }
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

private struct SaveMemory: View {
    let source: DayReview.Source
    let save: (String) throws -> Void
    @State private var text = ""
    @State private var errorText = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("想留住哪一句？").font(.title2)
            TextEditor(text: $text).frame(height: 110).padding(8).background(Color.white)
            Text("保存文字和本机来源位置。删除原声后记忆仍保留，直到你主动删除。不会用于生成回顾。")
                .font(.callout).foregroundStyle(.secondary)
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("确认保存") {
                    do { try save(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                    catch { errorText = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(minWidth: 310, idealWidth: 405)
            .onAppear { text = source.excerpt }
    }
}
