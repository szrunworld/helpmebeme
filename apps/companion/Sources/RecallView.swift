import SwiftUI

struct RecallView: View {
    @ObservedObject var model: AudioJournal
    @State private var query = ""
    @State private var feeling: String?
    @State private var limit = 24
    @State private var hits: [RecallQuery.Hit] = []
    @State private var summary: StateWeek?
    @State private var searching = false
    private let accent = Color(red: 0.23, green: 0.36, blue: 0.32)

    var body: some View {
        let request = RecallQuery(query)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("想找回哪一刻？").font(.system(size: 23, weight: .medium, design: .serif))
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("试试「昨天晚上 邮箱」", text: $query)
                        .textFieldStyle(.plain).autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = ""; feeling = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空")
                    }
                }.padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 10) {
                    ForEach(["今天", "昨晚", "上周", "最近七天"], id: \.self) { term in
                        Button(term) {
                            feeling = nil
                            query = term + (request.terms.isEmpty ? "" : " " + request.terms.joined(separator: " "))
                        }.buttonStyle(.bordered)
                    }
                }
                if let summary, query.isEmpty || feeling != nil { weekCard(summary) }
                let label = request.scope.isEmpty ? "全部时间" : request.scope
                Text(label + " · " + (feeling.map { $0 + " · " } ?? "") + "\(hits.count) 条记录")
                    .foregroundStyle(accent).font(.callout)
                if searching { ProgressView() } else if hits.isEmpty {
                    Text("暂时没有匹配的记录。可以缩短关键词，或换一个时间段。")
                        .foregroundStyle(.secondary)
                }
                ForEach(hits.prefix(limit)) { hit in card(hit) }
                if hits.count > limit { Button("更多记录") { limit += 24 } }
                Text("按标题、原话、感受和记忆匹配。录音按开始时间查找，感受标记按发生时间查找。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }
        .task(id: Filter(text: query, feeling: feeling, items: model.items)) {
            searching = true
            hits = []
            let items = model.items
            let filter = feeling
            let current = Date()
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached {
                (StateWeek(items, now: current), request.search(items, now: current, feeling: filter))
            }.value
            guard !Task.isCancelled else { return }
            summary = result.0
            hits = result.1
            searching = false
        }
        .onChange(of: query) { _, new in
            if new != "最近七天" { feeling = nil }
            model.stopPlayer()
            limit = 24
        }
        .onChange(of: feeling) { _, _ in model.stopPlayer(); limit = 24 }
        .onDisappear { model.stopPlayer() }
    }

    private struct Filter: Equatable {
        let text: String
        let feeling: String?
        let items: [Entry]
    }

    private func weekCard(_ week: StateWeek) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("近七天 · \(week.total) 次感受记录").font(.headline)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(week.dates.indices, id: \.self) { i in
                    let value = week.counts[i]
                    VStack(spacing: 5) {
                        Text(value > 0 ? "\(value)" : "–").font(.caption)
                        Capsule().fill(accent.opacity(value > 0 ? 0.8 : 0.12))
                            .frame(width: 14, height: max(3, 36 * CGFloat(value) / CGFloat(max(1, week.counts.max() ?? 0))))
                        Text(week.dates[i].formatted(.dateTime.weekday().locale(Locale(identifier: "zh_CN"))))
                            .font(.caption)
                    }.frame(maxWidth: .infinity)
                }
            }
            if week.total == 0 {
                Text("录音时记下感受，之后可以从这里回听。").font(.callout)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(week.feelings, id: \.name) { tag in
                            Button(tag.name + "  \(tag.count)") {
                                if feeling == tag.name { feeling = nil; query = "" }
                                else { query = "最近七天"; feeling = tag.name }
                            }.buttonStyle(.bordered).tint(feeling == tag.name ? .orange : accent)
                        }
                    }
                }
                Text("点感受找回当时的记录。图中只统计你主动记下的次数。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private func card(_ hit: RecallQuery.Hit) -> some View {
        let item = hit.entry
        let source = item.playableSource(in: model.items)
        return VStack(alignment: .leading, spacing: 10) {
            Text(hit.instant.formatted() + " · " + hit.label).font(.caption).foregroundStyle(accent)
            Text(hit.excerpt).textSelection(.enabled)
            if hit.excerpt != item.title { Text(item.title).font(.callout).foregroundStyle(.secondary) }
            let activities = hit.desktopContext(in: model.items)
            if !activities.isEmpty {
                let label = hit.label == "感受标记" ? "标记时的电脑摘要" : item.endedAt == nil ? "估算录音时段内的电脑摘要" : "录音时段内的电脑摘要"
                DisclosureGroup(label) {
                    ForEach(activities) { activity in
                        Text(activity.start.formatted(date: .omitted, time: .shortened) + "  " + activity.title)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }.font(.callout)
            }
            if let audio = source ?? (hit.offset != nil ? item : nil) {
                let offset = item.kind == .memory ? item.sourceOffset ?? 0 : hit.offset ?? 0
                Button {
                    if model.playing == audio.id { model.stopPlayer() }
                    else { model.play(audio, at: offset) }
                } label: {
                    Label(model.playing == audio.id ? "停止" :
                            String(format: "回听原声  %02d:%02d", Int(offset) / 60, Int(offset) % 60),
                          systemImage: model.playing == audio.id ? "stop.fill" : "play.fill")
                }
                #if os(iOS)
                HealthButton(item: audio)
                #endif
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
    }
}
