import SwiftUI

struct TodayView<Detail: View, Actions: View>: View {
    @ObservedObject var model: AudioJournal
    @Binding var date: Date?
    let record: () -> Void
    let note: (Date) -> Void
    let archive: () -> Void
    let devices: () -> Void
    let privacy: () -> Void
    let detail: (Entry) -> Detail
    let actions: () -> Actions
    @State private var lane: DayTrace.Lane?
    @State private var expanded: DayTrace.Event.ID?
    @State private var calendarOpen = false
    @State private var clock = Date()
    @Environment(\.scenePhase) private var phase
    private let tint = CompanionStyle.forest
    private var busy: Bool { model.pending || model.draft != nil }

    var body: some View {
        let now = max(clock, Date())
        let trace = DayTrace(items: model.items, date: date ?? now, now: now)
        let events = trace.rows(lane)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if !busy { header(trace) }
                #if os(iOS)
                DayBands(trace: trace, selected: $lane)
                #else
                if !trace.events.isEmpty { DayBands(trace: trace, selected: $lane) }
                #endif
                HStack(spacing: 12) {
                    if let lane {
                        Button { self.lane = nil } label: {
                            Label(lane.rawValue + " · \(events.count)", systemImage: "xmark.circle.fill")
                        }.foregroundStyle(lane.tint)
                    } else {
                        Text(trace.isToday ? "今天的记录" : "当天记录").font(.headline)
                    }
                    Spacer()
                    Button(action: archive) {
                        Image(systemName: "magnifyingglass").frame(width: 26, height: 28)
                    }.accessibilityLabel("全部记录与搜索")
                    actions()
                }.padding(.top, 3)
                if events.isEmpty {
                    empty(trace)
                } else {
                    ForEach(events) { event in
                        if expanded == event.id {
                            VStack(alignment: .leading, spacing: 8) {
                                Button { expanded = nil } label: {
                                    Label("收起详情", systemImage: "chevron.up").font(.callout)
                                }
                                if event.carried { Text("这条记录从前一天延续至此，以下显示完整记录。").font(.caption) }
                                detail(event.item)
                            }
                        } else { compact(event) }
                    }
                }
                Button(action: archive) {
                    Label("全部记录与搜索", systemImage: "text.magnifyingglass")
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                }
            }.padding(.horizontal, CompanionStyle.inset).padding(.bottom, 20)
        }
        .disabled(busy)
        .onChange(of: model.draft?.id) { _, id in if id != nil { lane = nil; expanded = nil } }
        .onChange(of: date) { _, _ in lane = nil; expanded = nil; model.stopPlayer() }
        .onChange(of: lane) { _, _ in expanded = nil; model.stopPlayer() }
        .onChange(of: trace.day.start) { _, _ in lane = nil; expanded = nil }
        .onChange(of: phase) { _, next in if next == .active { clock = Date() } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                clock = Date()
                if model.items.contains(where: { ($0.expires ?? .distantFuture) <= clock }) { model.reload() }
            }
        }
    }

    private func header(_ trace: DayTrace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Button { move(-1, trace) } label: { Image(systemName: "chevron.left").frame(width: 28, height: 30) }
                    .accessibilityLabel("前一天")
                Button { calendarOpen = true } label: {
                    HStack(spacing: 6) {
                        Text(CompanionStyle.date(trace.day.start)).font(.headline)
                        Image(systemName: "chevron.down").font(.caption)
                    }
                }.popover(isPresented: $calendarOpen) {
                    VStack {
                        DatePicker("查看日期", selection: Binding(get: { trace.day.start }, set: { select($0) }),
                                   in: ...Date(), displayedComponents: .date)
                            .datePickerStyle(.graphical).labelsHidden()
                        Button("回到今天") { select(Date()) }
                    }.padding().frame(minWidth: 290).environment(\.locale, CompanionStyle.chinese)
                }
                Button { move(1, trace) } label: { Image(systemName: "chevron.right").frame(width: 28, height: 30) }
                    .disabled(trace.isToday).opacity(trace.isToday ? 0.32 : 1).accessibilityLabel("后一天")
                Spacer()
            }.padding(.leading, -6)
            Text(trace.events.isEmpty ? (trace.isToday ? "此刻，想记下什么？" : "这一天，留了白。") :
                    (trace.isToday ? "今天" : "这一天") + "的 \(trace.events.count) 个片段")
                .font(.system(size: 23, weight: .medium, design: .serif))
                .minimumScaleFactor(0.78).lineLimit(1).padding(.bottom, 6)
            HStack(spacing: 12) {
                if trace.isToday {
                    Button(action: record) {
                        Label("开始录音", systemImage: "mic.fill").font(.headline)
                            .padding(.horizontal, 17).frame(minHeight: 43)
                            .foregroundStyle(tint).background(Color.white, in: Capsule())
                    }
                } else {
                    Button { select(Date()) } label: {
                        Label("回到今天", systemImage: "calendar").font(.headline)
                            .padding(.horizontal, 15).frame(minHeight: 43)
                            .foregroundStyle(tint).background(Color.white, in: Capsule())
                    }
                }
                Button { lane = nil; note(trace.isToday ? Date() : (trace.ticks.dropFirst().first ?? trace.day.start)) } label: {
                    Label(trace.isToday ? "写一句" : "补随记", systemImage: "square.and.pencil")
                        .padding(.horizontal, 13).frame(minHeight: 43)
                        .background(.black.opacity(0.15), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.32))).clipShape(Capsule())
                }
            }.disabled(!model.ready)
        }
        .buttonStyle(.plain).foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 17)
        .background(DuskLandscape()).clipShape(RoundedRectangle(cornerRadius: 22))
    }

    private func select(_ newDate: Date) {
        calendarOpen = false
        date = Calendar.current.isDateInToday(newDate) ? nil : Calendar.current.startOfDay(for: newDate)
    }

    private func move(_ step: Int, _ trace: DayTrace) {
        if let next = Calendar.current.date(byAdding: .day, value: step, to: trace.day.start) { select(next) }
    }

    @ViewBuilder private func empty(_ trace: DayTrace) -> some View {
        if lane != nil {
            Button("没有匹配片段，查看当天全部") { lane = nil }
        } else if model.items.isEmpty && trace.isToday {
            VStack(alignment: .leading, spacing: 14) {
                Text("从你愿意留下的片段开始").font(.headline)
                Label("写一句不需要任何权限。第一次录音前，先选原声保留多久。", systemImage: "mic")
                Divider()
                Button(action: devices) {
                    Label("连接手机、电脑或手表", systemImage: "laptopcomputer.and.iphone")
                }
                Button(action: privacy) {
                    Label("查看权限与保留时间", systemImage: "lock")
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                .padding(18).background(.white, in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
        } else {
            Text(trace.isToday ? "今天还没有记录。试试用声音或文字记下这一刻。" : "没有找到这一天的记录。可以补写一条随记。")
                .foregroundStyle(.secondary).padding(.vertical, 16)
        }
    }

    private func compact(_ event: DayTrace.Event) -> some View {
        let item = event.item
        let active = model.playing == item.id
        return HStack(alignment: .top, spacing: 9) {
            VStack(spacing: 5) {
                Text(CompanionStyle.time(event.start)).font(.callout.monospacedDigit())
                RoundedRectangle(cornerRadius: 2).fill(event.lane.tint.opacity(0.22)).frame(width: 2)
            }.frame(minWidth: 44).foregroundStyle(CompanionStyle.muted).padding(.top, 12)
            HStack(spacing: 8) {
                Button { expanded = event.id } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: event.lane.symbol)
                            Text(event.lane == .feeling ? (event.mark == nil ? "补记感受" : "感受标记") : item.categoryName)
                            if event.duration > 0 {
                                Text((event.estimated ? "约 " : "") + reviewDuration(event.duration))
                            }
                            if event.carried { Text("跨天") }
                            if item.interrupted { Text("中断") }
                        }.foregroundStyle(event.lane.tint).font(.caption.weight(.medium))
                        Text(event.title).lineLimit(2).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                        if event.lane == .feeling {
                            Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        } else if !item.feeling.isEmpty && !event.carried {
                            Text(item.feeling).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("展开完整记录")
                if let offset = event.offset {
                    Button {
                        if active { model.stopPlayer() } else { model.play(item, at: offset) }
                    } label: {
                        Image(systemName: active ? "stop.fill" : "play.fill").frame(width: 36, height: 36)
                            .foregroundStyle(event.lane.tint).background(event.lane.tint.opacity(0.09), in: Circle())
                    }.accessibilityLabel(active ? "停止回放" : event.mark == nil ? "从头回听" : "从标记回听")
                } else {
                    Button { expanded = event.id } label: {
                        Image(systemName: "chevron.right").font(.caption).frame(width: 25, height: 30)
                    }.accessibilityLabel("展开记录")
                }
            }.padding(14).background(.white, in: RoundedRectangle(cornerRadius: 15))
        }
    }
}

private struct DayBands: View {
    let trace: DayTrace
    @Binding var selected: DayTrace.Lane?
    #if os(iOS)
    private let lineHeight: CGFloat = 36
    #else
    private let lineHeight: CGFloat = 22
    #endif
    private let labelWidth: CGFloat = 58

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("一天的轨迹").font(.headline)
                Spacer()
                Text(selected == nil ? "点一行筛选" : "再点一次查看全部").font(.caption).foregroundStyle(.secondary)
            }.padding(.bottom, 5)
            ForEach(DayTrace.Lane.allCases, id: \.self) { kind in
                let rows = trace.rows(kind)
                Button {
                    selected = selected == kind ? nil : kind
                } label: {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: kind.symbol).frame(width: 16)
                            Text(kind.rawValue)
                        }.frame(width: labelWidth, alignment: .leading).font(.caption.weight(.medium))
                        TraceStrip(trace: trace, segments: rows.map { DateInterval(start: $0.start, end: $0.end) },
                                   color: kind.tint)
                        Text(kind == .desktop && !rows.isEmpty ? reviewDuration(trace.desktopSeconds) : "\(rows.count)")
                            .frame(width: 62, alignment: .trailing).font(.caption.monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }.frame(height: lineHeight).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(kind.tint)
                    .opacity(selected == nil || selected == kind ? 1 : 0.45)
                    .disabled(rows.isEmpty && selected != kind)
                    .accessibilityLabel(kind.rawValue + "，\(rows.count) 条记录")
            }
            #if os(iOS)
            SleepLane(trace: trace).id(trace.day.start)
            #endif
            GeometryReader { area in
                let hours = [trace.day.start] + trace.ticks + [trace.day.end]
                ForEach(hours.indices, id: \.self) { index in
                    let value = index == hours.count - 1 ? "24" : String(CompanionStyle.time(hours[index]).prefix(2))
                    Text(value).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize().position(x: trace.fraction(hours[index]) * area.size.width, y: 8)
                }
            }.frame(height: 16).padding(.leading, labelWidth + 8).padding(.trailing, 70)
        }.padding(15).background(.white, in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
    }
}

struct TraceStrip: View {
    let trace: DayTrace
    let segments: [DateInterval]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let width = size.width, y = size.height / 2
            context.fill(Path(roundedRect: CGRect(x: 0, y: y-3, width: width, height: 6), cornerRadius: 3),
                         with: .color(CompanionStyle.ink.opacity(0.06)))
            for tick in trace.ticks {
                let x = trace.fraction(tick) * width
                context.fill(Path(CGRect(x: x, y: y-5, width: 1, height: 10)), with: .color(.gray.opacity(0.3)))
            }
            for segment in segments {
                let x = trace.fraction(segment.start) * width
                let length = max(5, trace.fraction(segment.end) * width - x)
                let box = CGRect(x: min(x, width - length), y: y-4, width: length, height: 8)
                context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(color))
            }
        }.frame(height: 14)
    }
}
