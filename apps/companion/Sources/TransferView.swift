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
    @State private var preparation: Task<Void, Never>?
    private var preparing: Bool { preparation != nil }
    private var choices: [Entry] {
        model.items.filter { $0.kind != .voice || $0.seconds > 0 }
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
                Text("把选中的记录复制到自己的另一台设备。请连接同一局域网，两端保持前台。")
                Text("先在一台设备上选「接收」，再在另一台选「发送」。")
                Button { do { try link.receive() } catch { issue = "无法启动接收，请检查网络权限。" } }
                    label: { Label("接收记录", systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button { issue = ""; sending = true }
                    label: { Label("发送记录", systemImage: "arrow.up.circle").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).disabled(choices.isEmpty)
                Text("两端分别保管副本，编辑和删除不会同步。关闭窗口或进入后台会结束传输。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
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
                    Button(selected.isEmpty ? "全部跳过" : "确认保存 \(selected.count) 条") {
                        link.confirm(selected, store: store)
                        model.reload()
                    }.buttonStyle(.borderedProminent)
                } else if link.phase == .finished {
                    Button("返回") { stop() }
                } else {
                    ProgressView()
                    Button("取消传输") { stop() }
                }
                Spacer(minLength: 0)
            }
            if !issue.isEmpty { Text(issue).font(.callout).foregroundStyle(.red) }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 455, height: 570)
        #endif
        .onChange(of: link.phase) { _, new in
            if new == .preview { selected = [] }
        }
        .onChange(of: phase) { _, new in if new == .background { stop(); dismiss() } }
        .onDisappear { stop() }
    }

    private var sendForm: some View {
        Group {
            Text("录音包含原声和标记。感受和完整转写可选，健康读数、记忆分类、进度和理由不传输。每次最多 20 条，音频合计 12 MB。")
                .font(.callout).foregroundStyle(.secondary)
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
                    if duplicate { Text("已有记录或已删除，跳过").font(.caption) }
                    else if receiving {
                        if item.transcript != nil { Text("含转写").font(.caption) }
                        if !item.feeling.isEmpty || !item.checkIns.isEmpty { Text("含感受").font(.caption) }
                        Text(item.expires.map { $0.formatted() + " 到期" } ?? "保留至手动删除").font(.caption)
                    }
                }.multilineTextAlignment(.leading)
                Spacer()
            }.padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(duplicate || (!checked && selected.count >= TransferBatch.countLimit))
    }

    private func send() {
        guard let store = model.journal else { return }
        guard PairCode(code) != nil else { issue = TransferError.code.localizedDescription; return }
        let entries = choices.filter { selected.contains($0.id) }
        let text = includeText, feelings = includeFeelings
        issue = ""
        preparation = Task {
            defer { preparation = nil }
            do {
                let payload = try await Task.detached {
                    try store.package(entries, includeText: text, includeFeelings: feelings)
                }.value
                guard !Task.isCancelled else { return }
                try link.send(payload, count: entries.count, code: code)
                code = ""
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func stop() {
        preparation?.cancel()
        preparation = nil
        code = ""
        link.reset()
        sending = false
        selected = []
        issue = ""
        includeText = false
        includeFeelings = false
    }
}
