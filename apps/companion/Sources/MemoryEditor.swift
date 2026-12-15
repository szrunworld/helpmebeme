import SwiftUI

struct MemoryEditor: View {
    @ObservedObject var model: AudioJournal
    @State private var memory: Entry
    @State private var details: MemoryDetails
    private let existing: Bool
    private let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var errorText = ""

    init(model: AudioJournal, memory: Entry, existing: Bool = false, saved: @escaping () -> Void = {}) {
        self.model = model
        self.existing = existing
        self.saved = saved
        _memory = State(initialValue: memory)
        _details = State(initialValue: memory.memoryDetails ?? MemoryDetails())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing ? "编辑记忆" : "想留住什么？").font(.title2)
            Picker("分类", selection: $details.category) {
                ForEach(MemoryDetails.Category.allCases, id: \.self) { type in
                    Text(type.title).tag(type)
                }
            }.pickerStyle(.segmented).labelsHidden()
            if memory.sourceID == nil {
                DatePicker("发生时间", selection: $memory.start, in: ...Date())
            } else { Text(memory.start.formatted()).font(.caption).foregroundStyle(.secondary) }
            TextEditor(text: $memory.title).frame(height: 92).padding(8).background(Color.white)
                .accessibilityLabel("记忆正文")
            if details.category == .decision {
                TextField("当时为什么这样决定？（选填）", text: $details.reason, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder)
            } else if details.category == .idea {
                Toggle("已完成", isOn: $details.completed)
                if !details.completed { Text("会列入待跟进的想法。").font(.caption) }
            }
            if let original = memory.memoryDetails, original.category != details.category,
               !original.reason.isEmpty || original.completed {
                Text("保存新分类会清除原来的理由或完成状态。").font(.callout).foregroundStyle(.orange)
            }
            Text("删除原声后，记忆仍保留。分类、进度和理由只留在本机。你可以在「找回」里提问。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("确认保存") { commit() }.buttonStyle(.borderedProminent)
                    .disabled(memory.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(minWidth: 310, idealWidth: 415)
    }

    private func commit() {
        if !existing, let source = memory.sourceID,
           !model.items.contains(where: { $0.id == source && ($0.expires ?? .distantFuture) > Date() }) {
            errorText = "来源已删除或到期，无法继续保存。"
            return
        }
        memory.title = memory.title.trimmingCharacters(in: .whitespacesAndNewlines)
        memory.memoryDetails = details.normalized
        do {
            try model.save(memory, edit: existing)
            saved()
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

enum MemoryListFilter: String, CaseIterable {
    case all = "全部", pending = "待跟进", done = "已完成", decisions = "决定"

    func matches(_ item: Entry) -> Bool {
        let details = item.memoryDetails
        switch self {
        case .all: return true
        case .pending: return details?.category == .idea && details?.completed == false
        case .done: return details?.category == .idea && details?.completed == true
        case .decisions: return details?.category == .decision
        }
    }
}

struct IdeaProgressButton: View {
    @ObservedObject var model: AudioJournal
    let item: Entry

    var body: some View {
        if let details = item.memoryDetails, details.category == .idea {
            Button {
                do { try model.changeIdeaStatus(item.id) }
                catch { model.message = error.localizedDescription }
            } label: {
                Label(details.completed ? "重新跟进" : "标为已完成",
                      systemImage: details.completed ? "arrow.uturn.backward" : "checkmark.circle")
            }
        }
    }
}
