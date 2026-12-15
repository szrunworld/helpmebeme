import SwiftUI
import AVFoundation
import Speech
#if os(iOS)
import WatchConnectivity
#endif

enum CenterPage: String, Identifiable, CaseIterable {
    case devices = "设备"
    case privacy = "隐私"
    var id: String { rawValue }
}

struct DeviceCenter: View {
    @ObservedObject var model: AudioJournal
    @State var page: CenterPage
    @State private var transfer = false
    @State private var unconfirmed = 0
    @State private var microphone = ""
    @State private var speech = ""
    @State private var watch = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("voiceRetention") private var retention = ""
    private let tint = CompanionStyle.forest

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("设备与隐私").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            Picker("设置", selection: $page) {
                ForEach(CenterPage.allCases) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if page == .devices { deviceList } else { settings }
                }
            }
        }
        .padding(20).background(CompanionStyle.paper)
        .foregroundStyle(CompanionStyle.ink).tint(tint).preferredColorScheme(.light)
        #if os(macOS)
        .frame(width: 445, height: 550)
        #endif
        .onAppear { refresh() }
        .onChange(of: phase) { _, next in if next == .active { refresh() } }
        .sheet(isPresented: $transfer, onDismiss: refresh) { TransferView(model: model) }
    }

    @ViewBuilder private var deviceList: some View {
        #if os(macOS)
        panel("本机 · Mac", icon: "laptopcomputer") {
            inventory
            Text("在时间线点「记录应用」，选择要记录的应用和时长。可从菜单栏随时停止。")
        }
        #else
        panel("本机 · iPhone", icon: "iphone") {
            inventory
            Text("手机原声只在前台录制，退出前台会尝试保存当前录音。")
        }
        #endif
        panel("Mac 与 iPhone", icon: "arrow.left.arrow.right") {
            Text("让两台设备连接同一局域网。先在接收端获取一次性配对码，再从发送端选择记录。")
            if unconfirmed > 0 {
                Label("上次发送有 \(unconfirmed) 条未确认，可重新配对核对。", systemImage: "arrow.clockwise.circle")
                    .foregroundStyle(tint)
            }
            Button("打开附近传输") { model.reload(); transfer = true }
                .buttonStyle(.borderedProminent).disabled(!model.ready || model.transcribing != nil)
            if model.transcribing != nil { Text("当前正在转写，结束后可以传输。") }
            Text("按次连接。复制后两边独立保存，修改和删除不会同步。").foregroundStyle(.secondary)
        }
        panel("Apple Watch", icon: "applewatch") {
            #if os(iOS)
            HStack {
                Text(watch).foregroundStyle(tint)
                Spacer()
                Button("刷新") { refresh() }
            }
            Text("在手表上点「录一段」，结束后选「送到配对 iPhone」。请以手表上的接收回执为准。")
            #else
            Text("手表录音先送到配对 iPhone，再用附近传输复制到 Mac。也可以从时间线导入 M4A 文件。")
            #endif
            if let last = model.items.first(where: { $0.pairedWatch == true }) {
                Text("最近的配对手表录音 · " + last.start.formatted()).foregroundStyle(.secondary)
            }
        }
    }

    private var inventory: some View {
        let audio = model.items.filter { $0.kind == .voice }.count
        let copies = model.items.filter { $0.receivedCopy == true }.count
        return Text("\(audio) 段录音 · \(copies) 条附近传输副本").foregroundStyle(tint)
    }

    @ViewBuilder private var settings: some View {
        panel("新录音的保留时间", icon: "waveform") {
            Picker("保留时间", selection: $retention) {
                Text("下次询问").tag("")
                Text("7 天").tag("week")
                Text("直到删除").tag("keep")
            }.pickerStyle(.segmented).labelsHidden()
            Text("只影响之后在本机录制的原声。现有录音在详情中单独修改。录制他人前请先征得同意。")
        }
        panel("权限", icon: "hand.raised") {
            HStack { Text("麦克风"); Spacer(); Text(microphone).foregroundStyle(tint) }
            HStack { Text("语音识别"); Spacer(); Text(speech).foregroundStyle(tint) }
            Text("开始录音或主动转写时才会申请相应权限。转写仅使用设备端识别。")
            #if os(iOS)
            Text("睡眠和心率需要单独授权。只能看到允许读取的样本，无法从空结果判断授权状态。读数不写入本应用。")
            #endif
            Text("系统设置的「隐私与安全性」中可管理权限。附近传输按需使用局域网。")
            Button("刷新权限状态") { refresh() }
        }
        panel("本机数据", icon: "lock") {
            let temporary = model.items.filter { $0.expires != nil }
            Text("有 \(temporary.count) 条限时记录。电脑活动保留 7 天，到期后刷新时清理。")
            if let next = temporary.compactMap(\.expires).min() {
                Text("最早到期 · " + next.formatted()).foregroundStyle(.secondary)
            }
            Text("随记和独立记忆保留到手动删除。删除原声不会删除已确认的记忆。导出的摘要是明文文件。")
            Text("附近传输只在本机暂存最近一次未确认的记录编号、批次编号和时间，24 小时后刷新清理。可在「附近传输」清除。")
            Text("无需账号。没有云端自动同步，记忆问答在本机匹配，生成式回顾只在支持的设备上按需运行。")
        }
    }

    private func panel<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: icon).foregroundStyle(tint).font(.headline)
            content().font(.callout)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).background(.white, in: RoundedRectangle(cornerRadius: CompanionStyle.radius))
    }

    private func refresh() {
        unconfirmed = (try? model.journal?.retrySelection()?.ids.count) ?? 0
        switch AVAudioApplication.shared.recordPermission {
        case .granted: microphone = "已允许"
        case .denied: microphone = "未允许"
        case .undetermined: microphone = "尚未请求"
        @unknown default: microphone = "未知"
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = "已允许"
        case .restricted: speech = "系统受限"
        case .denied: speech = "未允许"
        case .notDetermined: speech = "尚未请求"
        @unknown default: speech = "未知"
        }
        #if os(iOS)
        if !WCSession.isSupported() { watch = "此设备不支持手表连接" }
        else if WCSession.default.activationState != .activated { watch = "手表服务尚未就绪" }
        else if !WCSession.default.isPaired { watch = "尚未配对" }
        else if !WCSession.default.isWatchAppInstalled { watch = "已配对，尚未安装手表应用" }
        else { watch = WCSession.default.isReachable ? "已安装 · 当前可达" : "已安装 · 当前不可达" }
        #endif
    }
}
