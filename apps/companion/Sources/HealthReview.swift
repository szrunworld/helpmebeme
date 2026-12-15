import Foundation

struct HealthWindow {
    let recording: DateInterval
    let night: DateInterval
    let estimated: Bool

    init(_ item: Entry, calendar: Calendar = .current) {
        estimated = (item.endedAt ?? .distantPast) <= item.start
        recording = DateInterval(start: item.start, end: estimated
            ? item.start.addingTimeInterval(max(0, item.seconds)) : item.endedAt!)
        let day = calendar.startOfDay(for: item.start)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day)!
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: yesterday)!
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
        night = DateInterval(start: evening, end: min(noon, item.start))
    }

    func summarize(pulse: [(Date, Double)], sleep: [DateInterval]) -> HealthSnapshot {
        let values = pulse.compactMap { instant, bpm in
            instant >= recording.start && instant < recording.end && bpm.isFinite && bpm > 0 ? bpm : nil
        }
        return HealthSnapshot(count: values.count, mean: values.isEmpty ? nil : values.reduce(0,+) / Double(values.count),
                              night: coveredSeconds(sleep, in: night), overlap: coveredSeconds(sleep, in: recording))
    }
}

struct HealthSnapshot {
    let count: Int
    let mean: Double?
    let night: Double
    let overlap: Double
}

#if os(iOS) && canImport(HealthKit)
import SwiftUI
import HealthKit

private struct HealthReader {
    let store = HKHealthStore()
    let heart = HKQuantityType(.heartRate)
    let sleep = HKCategoryType(.sleepAnalysis)

    private func samples(_ type: HKSampleType, in window: DateInterval) async throws -> [HKSample] {
        try Task.checkCancellation()
        let filter = HKQuery.predicateForSamples(withStart: window.start, end: window.end)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: filter, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: nil) { _, result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result ?? []) }
            }
            store.execute(query)
        }
    }

    func read(_ window: HealthWindow) async throws -> HealthSnapshot {
        try await store.requestAuthorization(toShare: [], read: [heart, sleep])
        let unit = HKUnit.count().unitDivided(by: .minute())
        let pulse = try await samples(heart, in: window.recording).compactMap { sample -> (Date, Double)? in
            guard let value = sample as? HKQuantitySample else { return nil }
            return (value.startDate, value.quantity.doubleValue(for: unit))
        }
        let previous = try await intervals(window.night)
        let during = try await intervals(window.recording)
        return window.summarize(pulse: pulse, sleep: previous + during)
    }

    func readNights(_ windows: [DateInterval]) async throws -> [DateInterval] {
        try await store.requestAuthorization(toShare: [], read: [sleep])
        var nights = [DateInterval]()
        for window in windows { nights += try await intervals(window) }
        return nights
    }

    private func intervals(_ period: DateInterval) async throws -> [DateInterval] {
        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                                 HKCategoryValueSleepAnalysis.asleepREM.rawValue,
                                 HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                 HKCategoryValueSleepAnalysis.asleepDeep.rawValue]
        return try await samples(sleep, in: period).compactMap { sample in
            guard let sample = sample as? HKCategorySample, asleep.contains(sample.value) else { return nil }
            return DateInterval(start: sample.startDate, end: sample.endDate)
        }
    }
}

struct HealthButton: View {
    let item: Entry
    @State private var showing = false
    var body: some View {
        if HKHealthStore.isHealthDataAvailable() {
            Button { showing = true } label: { Label("回看心率和睡眠", systemImage: "heart.text.square") }
                .sheet(isPresented: $showing) { HealthSheet(window: HealthWindow(item)) }
        }
    }
}

private struct HealthSheet: View {
    let window: HealthWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: HealthSnapshot?
    @State private var loading = false
    @State private var failed = false

    private func duration(_ seconds: Double) -> String {
        if seconds == 0 { return "未见可用记录" }
        return seconds < 60 ? "不足 1 分钟" : "\(Int(seconds / 60)) 分钟"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("录音时段") {
                    Text(window.recording.start.formatted() + " – " + window.recording.end.formatted())
                    Text(window.estimated ? "按开始时间和音频长度估算，可能有偏差。" : "从开始到结束，包含暂停时间。")
                }
                Section {
                    Text("按时段查看 Apple 健康中已有的记录。仅读取心率和睡眠，不写入、不保存到本应用、不用于 AI 回顾。")
                    Text("样本可能缺失或延迟。没有读数不能判断当时是否清醒。")
                    if loading { ProgressView() }
                    else { Button("授权并查看") { loading = true } }
                    if failed { Text("暂时无法读取，请稍后重试。") }
                }
                if let snapshot {
                    Section("录音时段的健康记录") {
                        if let mean = snapshot.mean {
                            Text("平均心率 \(Int(mean.rounded())) 次/分 · \(snapshot.count) 个样本")
                        } else { Text("未见可用心率记录") }
                        Text("睡眠重叠 · " + duration(snapshot.overlap))
                    }
                    Section("前一晚的睡眠") {
                        Text(window.night.start.formatted() + " – " + window.night.end.formatted())
                        Text("睡眠合计 · " + duration(snapshot.night))
                    }
                }
            }
            .navigationTitle("健康回看")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id: loading) {
                guard loading else { return }
                failed = false
                snapshot = nil
                do {
                    let result = try await HealthReader().read(window)
                    try Task.checkCancellation()
                    snapshot = result
                } catch { if !Task.isCancelled { failed = true } }
                loading = false
            }
            .onChange(of: phase) { _, new in
                if new == .background { snapshot = nil; loading = false; dismiss() }
            }
        }
    }
}

struct WeeklySleepButton: View {
    let week: WeeklyReview
    @State private var showing = false

    var body: some View {
        if HKHealthStore.isHealthDataAvailable() {
            Button { showing = true } label: { Label("回看这七晚的睡眠", systemImage: "bed.double") }
                .sheet(isPresented: $showing) { WeeklySleepSheet(week: week) }
        }
    }
}

private struct WeeklySleepSheet: View {
    let week: WeeklyReview
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var samples: [DateInterval]?
    @State private var reading = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("从 Apple 健康读取这些日期前一晚的睡眠记录，按前日 18 点至当日中午统计，今天最多统计到当前时间。")
                    Text("本次只读睡眠。读数仅在这里显示，不加入记忆、传输或生成式回顾。缺少记录不能用来判断清醒或失眠。")
                    if reading { ProgressView() }
                    else { Button("授权并查看睡眠") { reading = true } }
                    if failed { Text("睡眠记录暂时不可用，请稍后重试。") }
                }
                if let samples {
                    Section("按醒来日归类的睡眠记录") {
                        ForEach(week.days.reversed()) { day in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(day.id.formatted(.dateTime.month().day().weekday().locale(Locale(identifier: "zh_CN"))))
                                    Spacer()
                                    Text(day.sleepDuration(samples).map(reviewDuration) ?? "未见可用记录")
                                }
                                Text(day.night.start.formatted() + " – " + day.night.end.formatted())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("七晚睡眠")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id: reading) {
                guard reading else { return }
                samples = nil
                failed = false
                do {
                    let intervals = try await HealthReader().readNights(week.days.map(\.night))
                    try Task.checkCancellation()
                    samples = intervals
                } catch { if !Task.isCancelled { failed = true } }
                reading = false
            }
            .onChange(of: phase) { _, new in
                if new == .background { reading = false; samples = nil; dismiss() }
            }
            .onDisappear { samples = nil }
        }
    }
}

struct SleepLane: View {
    let trace: DayTrace
    @State private var confirming = false
    @State private var loading = false
    @State private var samples: [DateInterval]?
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if HKHealthStore.isHealthDataAvailable() {
            VStack(alignment: .leading, spacing: 0) {
                if loading {
                    ProgressView("正在读取当天睡眠…").controlSize(.small)
                } else if let samples {
                    let segments = trace.sleepSegments(samples)
                    let duration = segments.reduce(0.0) { $0 + $1.duration }
                    Button { clear() } label: {
                        HStack(spacing: 8) {
                            Label("睡眠", systemImage: "moon.fill").frame(width: 58, alignment: .leading)
                            TraceStrip(trace: trace, segments: segments, color: CompanionStyle.lavender)
                            Text(segments.isEmpty ? "无样本" : reviewDuration(duration))
                                .frame(width: 62, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.7)
                        }.font(.caption).foregroundStyle(CompanionStyle.lavender)
                    }.accessibilityHint("轻点隐藏")
                } else {
                    Button { confirming = true } label: {
                        Label(failed ? "暂时无法读取，重试" : "查看当天睡眠", systemImage: "moon")
                    }.font(.caption)
                }
            }
            .alert("在健康回看中对照当天睡眠？", isPresented: $confirming) {
                Button("授权并查看") { loading = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只读 Apple 健康中当天已有的睡眠样本。无样本不能判断是否清醒。轻点睡眠行隐藏，离开页面后清除。不保存、传输或用于 AI 回顾。")
            }
            .task(id: loading) {
                guard loading else { return }
                do {
                    let window = DateInterval(start: trace.day.start, end: min(trace.day.end, trace.now))
                    let ranges = try await HealthReader().readNights([window])
                    try Task.checkCancellation()
                    samples = ranges
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
                loading = false
            }
            .onChange(of: phase) { _, new in if new == .background { clear() } }
            .onDisappear { clear() }
        }
    }

    private func clear() {
        loading = false
        failed = false
        samples = nil
    }
}
#endif
