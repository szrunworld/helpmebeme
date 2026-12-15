import SwiftUI

struct FindView: View {
    @ObservedObject var model: AudioJournal
    @State private var asking = true

    var body: some View {
        VStack(spacing: 0) {
            Picker("查找方式", selection: $asking) {
                Text("问记忆").tag(true)
                Text("搜记录").tag(false)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 22)
            if asking { AskView(model: model) }
            else { RecallView(model: model) }
        }
        .onChange(of: asking) { _, _ in model.stopPlayer() }
    }
}

private struct AskView: View {
    @ObservedObject var model: AudioJournal
    @State private var draft = ""
    @State private var submitted = ""
    @State private var response: MemoryAnswer?
    @State private var scope = ""
    @State private var selection: Entry?
    @State private var shown = 6
    @State private var status = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var phase
    private let tint = Color(red: 0.23, green: 0.36, blue: 0.32)

    private struct Request: Equatable {
        let text: String
        let items: [Entry]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("想问过去的自己什么？")
                    .font(.system(size: 23, weight: .medium, design: .serif))
                HStack(spacing: 10) {
                    TextField("例如，为什么推迟「注册页」？", text: $draft)
                        .textFieldStyle(.plain).focused($focused)
                        .autocorrectionDisabled().onSubmit { ask(draft) }
                    if !draft.isEmpty {
                        Button { clear() } label: { Image(systemName: "xmark.circle") }
                            .accessibilityLabel("清空问题")
                    }
                    Button { ask(draft) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }.accessibilityLabel("提问")
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).background(.white, in: RoundedRectangle(cornerRadius: 14))
                if submitted.isEmpty {
                    examples
                } else if let response {
                    result(response)
                } else {
                    ProgressView("正在查找本机记录…")
                }
            }.padding(22)
        }
        .task(id: Request(text: submitted, items: model.items)) {
            response = nil
            guard !submitted.isEmpty else { return }
            let request = MemoryQuestion(submitted)
            let entries = model.items
            let answer = await Task.detached { MemoryAnswer.answer(request, items: entries) }.value
            guard !Task.isCancelled else { return }
            scope = request.scope
            response = answer
        }
        .sheet(item: $selection) { item in
            let existing = model.items.contains { $0.id == item.id }
            MemoryEditor(model: model, memory: item, existing: existing) {
                status = "已保存，可在「记忆」中查看和管理。"
            }
        }
        .onChange(of: draft) { _, value in
            if value != submitted {
                submitted = ""
                status = ""
                model.stopPlayer()
            }
        }
        .onChange(of: phase) { _, new in if new == .background { clear() } }
        .onDisappear { model.stopPlayer() }
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从自己的记录开始").font(.headline).foregroundStyle(tint)
            ForEach(Array(MemoryQuestion.examples.enumerated()), id: \.offset) { index, example in
                Button { ask(example) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: ["clock", "lightbulb", "leaf", "signpost.right"][index])
                            .foregroundStyle(tint).font(.title3).frame(width: 24)
                        Text(example).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.left").font(.callout).foregroundStyle(.secondary)
                    }.padding(15).background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Text("用「」圈出关键词，可以限定主题。问题只在本机按时间、关键词和你的标记查找，不保存提问历史。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.items.isEmpty {
                Text("现在还没有记录。可以先到「时间线」写一句，或去「记忆」保存一个决定。")
                    .font(.callout).foregroundStyle(tint)
            }
        }
    }

    @ViewBuilder private func result(_ answer: MemoryAnswer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(scope + " · 本机记录", systemImage: "books.vertical").font(.callout).foregroundStyle(tint)
                Spacer()
                Button("换个问题") { clear() }
            }
            Text(answer.headline).font(.system(size: 18, weight: .medium))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(answer.note).font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
        if !status.isEmpty { Text(status).font(.callout).foregroundStyle(tint) }
        ForEach(answer.groups.indices.prefix(shown), id: \.self) { index in
            let group = answer.groups[index]
            AnswerGroup(model: model, group: group, edit: { memory in
                model.stopPlayer()
                selection = memory
            }).id(submitted + String(index))
        }
        if answer.groups.count > shown { Button("显示更多分组") { shown += 6 } }
        if answer.groups.isEmpty {
            Button("返回常用问题") { clear() }
        }
    }

    private func clear() {
        submitted = ""
        draft = ""
        status = ""
        response = nil
        model.stopPlayer()
    }

    private func ask(_ input: String) {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        focused = false
        model.stopPlayer()
        draft = clean
        status = ""
        shown = 6
        model.reload()
        submitted = clean
    }
}

private struct AnswerGroup: View {
    @ObservedObject var model: AudioJournal
    let group: MemoryAnswer.Group
    let edit: (Entry) -> Void
    @State private var count = 3
    private let tint = Color(red: 0.23, green: 0.36, blue: 0.32)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(group.title).font(.headline).foregroundStyle(tint)
            ForEach(group.sources.indices.prefix(count), id: \.self) { index in
                let source = group.sources[index]
                if let item = model.items.first(where: { $0.id == source.entryID }) {
                    card(source, item: item)
                }
            }
            if group.sources.count > count {
                Button("更多来源 · 还有 \(group.sources.count - count) 条") { count += 8 }
            }
        }
    }

    private func card(_ source: MemoryAnswer.Source, item: Entry) -> some View {
        let original = item.kind == .memory ? item.playableSource(in: model.items) : item.kind == .voice ? item : nil
        let offset = item.kind == .memory ? item.sourceOffset ?? 0 : source.offset ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text(source.date.formatted() + " · " + source.label).font(.caption).foregroundStyle(tint)
            Text(source.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if source.text != item.title { Text(item.title).font(.callout).foregroundStyle(.secondary) }
            if let reason = source.reason {
                Text(reason.isEmpty ? "没有填写理由" : "当时的理由 · " + reason).font(.callout).textSelection(.enabled)
            }
            if item.kind == .desktop {
                Text("原始时段 " + item.start.formatted() + " – " + item.start.addingTimeInterval(item.seconds).formatted())
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let audio = original, (0..<audio.seconds).contains(offset) {
                Button {
                    if model.playing == audio.id { model.stopPlayer() }
                    else { model.play(audio, at: offset) }
                } label: {
                    Label(model.playing == audio.id ? "停止回听" :
                        String(format: "回听原声  %02d:%02d", Int(offset) / 60, Int(offset) % 60),
                          systemImage: model.playing == audio.id ? "stop.fill" : "play.fill")
                }
                context(audio, at: offset)
            } else if item.sourceOffset != nil {
                Text("原声已删除或到期，记忆文字仍保留。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                IdeaProgressButton(model: model, item: item)
                Spacer()
                Button(item.kind == .memory ? "编辑记忆" : "留作记忆") {
                    if item.kind == .memory { edit(item); return }
                    var memory = Entry(.memory, title: source.text, start: source.date)
                    memory.sourceID = item.id
                    memory.sourceOffset = item.kind == .voice ? offset : nil
                    edit(memory)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).background(Color.white, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private func context(_ audio: Entry, at offset: Double) -> some View {
        if let lines = audio.transcript?.lines, !lines.isEmpty {
            let index = lines.lastIndex(where: { $0.offset <= offset }) ?? 0
            DisclosureGroup("查看前后原话") {
                ForEach(max(0, index - 1)..<min(lines.count, index + 2), id: \.self) { position in
                    let line = lines[position]
                    Button { model.play(audio, at: line.offset) } label: {
                        Text(line.text).multilineTextAlignment(.leading)
                            .foregroundStyle(position == index ? tint : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                    }.buttonStyle(.plain)
                }
            }.font(.callout)
        }
    }
}
