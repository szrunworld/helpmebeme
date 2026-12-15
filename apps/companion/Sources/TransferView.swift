import SwiftUI

struct TransferView: View {
    @ObservedObject var model: AudioJournal
    @StateObject private var link = Nearby()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var sending = false
    @State private var selected = Set<UUID>()
    @State private var includeText = false
    @State private var includeFeelings = false
    @State private var code = ""
    @State private var issue = ""
    @State private var pending: RetrySelection?
    @State private var retrying = Set<UUID>()
    @State private var manifest: [DeliverySummary.LabelInfo] = []
    @State private var preparation: Task<Void, Never>?
    private var preparing: Bool { preparation != nil }
    private var choices: [Entry] {
        let items = model.items.filter { $0.kind != .voice || $0.seconds > 0 }
        guard !retrying.isEmpty else { return items }
        return items.filter { retrying.contains($0.id) } + items.filter { !retrying.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("附近传输").font(.title2.bold())
                Spacer()
                Button("关闭") { stop(); dismiss() }
            }
            if link.phase == .idle && sending {
                sendForm
            } else if link.phase == .idle {
                landing
            } else {
                Text(link.status).fixedSize(horizontal: false, vertical: true)
                if link.phase == .listening && !link.code.isEmpty {
                    Text(link.code).font(.system(size: 23, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.55).textSelection(.enabled)
                        .padding(14).frame(maxWidth: .infinity)
                        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    Text("配对码只用于本次连接。只在自己的设备上输入。").font(.callout)
                } else if link.phase == .preview, let store = model.journal {
                    ScrollView {
                        LazyVStack {
                            ForEach(link.incoming) { record in
                                let duplicate = store.occupied(record.id)
                                choice(record.item, duplicate: duplicate, receiving: true)
                            }
                        }
                    }
                    Button(selected.isEmpty ? "全部跳过" : "保存或核对 \(selected.count) 条") {
                        manifest = link.incoming.map { DeliverySummary.LabelInfo($0.item) }
                        link.confirm(selected, store: store)
                        model.reload()
                    }.buttonStyle(.borderedProminent)
                } else if link.phase == .finished {
                    if let outcomes = link.receipt?.outcomes {
                        DeliverySummary(labels: manifest, outcomes: outcomes)
                    }
                    HStack {
                        Button("返回") { stop(); refreshPending() }
                        Spacer()
                        if sending, let pending {
                            Button("重新配对 · \(pending.ids.count) 条") { resume() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ProgressView()
                    Button("取消传输") { stop() }
                }
                Spacer(minLength: 0)
            }
            if !issue.isEmpty { Text(issue).font(.callout).foregroundStyle(.red) }
        }
        .padding(22)
        .foregroundStyle(CompanionStyle.ink).tint(CompanionStyle.forest).preferredColorScheme(.light)
        .background(CompanionStyle.paper)
        #if os(macOS)
        .frame(width: 455, height: 570)
        #endif
        .onAppear { refreshPending() }
        .onChange(of: link.phase) { _, new in
            if new == .preview { selected = [] }
            if new == .finished { refreshPending() }
        }
        .onChange(of: phase) { _, new in if new == .background { stop(); dismiss() } }
        .onDisappear { stop() }
    }

    private var landing: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Text("将记录复制到自己的另一台设备。两端连接同一局域网，并保持应用在前台。")
                if let pending {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("还有 \(pending.ids.count) 条未确认保存", systemImage: "arrow.clockwise.circle")
                            .font(.headline).foregroundStyle(CompanionStyle.forest)
                        Text("对方可能已经收到。重新配对后可以核对副本。清单将在 \(pending.until.formatted()) 到期。")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button("检查并重试") { resume() }
                            Spacer()
                            Button("清除清单") {
                                do { try model.journal?.forgetRetry(); self.pending = nil; issue = "" }
                                catch { issue = "无法清除清单，请稍后重试。" }
                            }
                        }
                    }.padding(15).background(CompanionStyle.forest.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                }
                Text("先在一台设备选「接收记录」，再在另一台选「发送记录」。")
                Button {
                    issue = ""
                    do { try link.receive() } catch { issue = "无法启动接收，请检查网络权限。" }
                } label: { Label("接收记录", systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button { issue = ""; sending = true }
                    label: { Label("发送记录", systemImage: "arrow.up.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).disabled(choices.isEmpty)
                Text("两端分别保管副本，编辑和删除不会同步。关闭面板或进入后台会结束连接。清除清单不会删除记录。")
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func refreshPending() {
        do {
            let now = Date()
            let active = choices.filter { ($0.expires ?? .distantFuture) > now }
            try model.journal?.pruneRetry(keeping: Set(active.map(\.id)), now: now)
            pending = try model.journal?.retrySelection(now: now)
        }
        catch { pending = nil; issue = "上次清单无法读取，可重新选择记录发送。" }
    }

    private func resume() {
        stop()
        model.reload()
        refreshPending()
        guard let pending else { issue = "这批记录已到期或不再可用。"; return }
        selected = Set(choices.map(\.id)).intersection(pending.ids)
        guard !selected.isEmpty else { issue = "这批记录当前不可用。"; return }
        retrying = selected
        sending = true
    }

    private var sendForm: some View {
        Group {
            Text("录音包含原声和标记。感受和完整转写可选，健康读数、记忆分类、进度和理由不传输。每次最多 20 条，音频合计 12 MB。")
                .font(.callout).foregroundStyle(.secondary)
            Text(pending == nil ? "未确认时在本机保留编号清单 24 小时，不保存配对码。" :
                 "发送会替换上次清单。请核对当前版本，重新选择附带内容并输入新的配对码。")
                .font(.caption).foregroundStyle(.secondary)
            SecureField("输入接收端的 24 位配对码", text: $code).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            Toggle("附带已完成的转写", isOn: $includeText)
            Toggle("附带感受和感受标记", isOn: $includeFeelings)
            ScrollView {
                LazyVStack {
                    ForEach(choices) { item in choice(item, duplicate: false, receiving: false) }
                }
            }
            HStack {
                Button("返回") { stop() }
                Spacer()
                if preparing { ProgressView().controlSize(.small) }
                Button("配对并发送 \(selected.count) 条") { send() }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || code.isEmpty)
            }
        }.disabled(preparing)
    }

    private func choice(_ item: Entry, duplicate: Bool, receiving: Bool) -> some View {
        let checked = selected.contains(item.id)
        return Button {
            if checked { selected.remove(item.id) } else { selected.insert(item.id) }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.categoryName + " · " + item.start.formatted()).font(.caption)
                    Text(item.title).lineLimit(2)
                    if duplicate { Text("本机已有记录或删除标记。勾选只核对，不覆盖。").font(.caption) }
                    if receiving {
                        if item.transcript != nil { Text("含转写").font(.caption) }
                        if !item.feeling.isEmpty || !item.checkIns.isEmpty { Text("含感受").font(.caption) }
                        Text(item.expires.map { $0.formatted() + " 到期" } ?? "保留至手动删除").font(.caption)
                    }
                }.multilineTextAlignment(.leading)
                Spacer()
            }.padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(!checked && selected.count >= TransferBatch.countLimit)
    }

    private func send() {
        guard let store = model.journal else { return }
        guard PairCode(code) != nil else { issue = TransferError.code.localizedDescription; return }
        let entries = choices.filter { selected.contains($0.id) }
        guard entries.count == selected.count else { issue = TransferError.missing.localizedDescription; return }
        let text = includeText, feelings = includeFeelings
        issue = ""
        preparation = Task {
            defer { preparation = nil }
            do {
                let payload = try await Task.detached {
                    try store.package(entries, includeText: text, includeFeelings: feelings)
                }.value
                guard !Task.isCancelled else { return }
                let current = choices
                guard entries.allSatisfy({ ($0.expires ?? .distantFuture) > Date() && current.contains($0) })
                else { throw TransferError.missing }
                let retry = try RetrySelection(ids: entries.map(\.id))
                try store.rememberRetry(retry)
                pending = retry
                manifest = entries.map(DeliverySummary.LabelInfo.init)
                try link.send(payload, count: entries.count, code: code,
                              validUntil: entries.compactMap(\.expires).min()) { report in
                    do { try store.settleRetry(retry, receipt: report) }
                    catch { issue = "收到回执，但本机重试清单更新失败，请按回执核对。" }
                }
                code = ""
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func stop() {
        preparation?.cancel()
        preparation = nil
        code = ""
        link.reset()
        manifest = []
        retrying = []
        sending = false
        selected = []
        issue = ""
        includeText = false
        includeFeelings = false
    }
}

struct DeliverySummary: View {
    struct LabelInfo {
        let title: String
        let subtitle: String
        init(_ item: Entry) {
            title = item.title
            subtitle = item.categoryName + " · " + item.start.formatted()
        }
    }
    let labels: [LabelInfo]
    let outcomes: [Delivery]
    private let tint = CompanionStyle.forest

    var body: some View {
        let added = outcomes.filter { $0 == .saved }.count
        let same = outcomes.filter { $0 == .matched }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已核对 \(added + same) / \(outcomes.count) 条").font(.title2).foregroundStyle(tint)
                    Text("新增 \(added) 条 · 已有一致副本 \(same) 条").font(.callout)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(15).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                if outcomes.contains(.conflict) {
                    Text("有记录无法核对或版本不同，已保留接收端原有内容。请在两台设备上分别查看。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(0..<min(labels.count, outcomes.count), id: \.self) { i in
                    let status = outcomes[i]
                    let verified = status == .saved || status == .matched
                    VStack(alignment: .leading, spacing: 5) {
                        Text(labels[i].subtitle).font(.caption).foregroundStyle(.secondary)
                        Text(labels[i].title).font(.headline).lineLimit(2)
                        Label(status.title, systemImage: verified ? "checkmark.circle.fill" :
                                (status == .declined ? "minus.circle" : "exclamationmark.circle"))
                            .font(.callout).foregroundStyle(verified ? tint :
                                (status == .declined ? CompanionStyle.muted : DayTrace.Lane.voice.tint))
                    }
                    Divider()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
