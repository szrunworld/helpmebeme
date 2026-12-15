import SwiftUI
import AVFoundation
import WatchConnectivity

@main
struct WatchApp: App {
    @StateObject private var voice = WristRecorder()
    @Environment(\.scenePhase) private var phase
    @State private var removing: Clip?

    var body: some Scene {
        WindowGroup {
            List {
                if voice.active != nil {
                    Text("正在录音 · \(voice.seconds) 秒").monospacedDigit()
                    Button("停止并保存") { voice.stop() }.tint(.red)
                } else {
                    Button { Task { await voice.start() } } label: {
                        Label("录一段", systemImage: "mic.fill")
                    }.disabled(voice.waiting).tint(.green)
                    Text("最长 5 分钟，进入后台停止。录他人前请征得同意。").font(.caption2)
                }
                if !voice.message.isEmpty { Text(voice.message).font(.caption) }
                if voice.active == nil && !voice.clips.isEmpty {
                    Text("两端默认保留 7 天，从录制起算。到期后下次打开清理。").font(.caption2)
                    ForEach(voice.clips) { clip in
                        Section(clip.start.formatted(date: .abbreviated, time: .shortened)) {
                            if clip.interrupted { Text("录音曾中断").font(.caption2) }
                            Button(voice.playing == clip.id ? "停止回听" : "回听") { voice.play(clip) }
                            if clip.received { Text("iPhone 已确认接收").foregroundStyle(.green) }
                            else if voice.queued.contains(clip.id) { Text("等待传输") }
                            else {
                                Button(clip.sent ? "未确认 · 重试" : "送到配对 iPhone") { voice.send(clip) }
                            }
                            Button("删除手表副本", role: .destructive) { removing = clip }
                        }
                    }.disabled(voice.waiting)
                }
            }
            .navigationTitle("此刻")
            .alert(item: $removing) { clip in
                Alert(title: Text("删除手表副本？"), message: Text("已发出或送达的录音可能仍在手机上。"),
                      primaryButton: .destructive(Text("删除")) { voice.remove(clip) }, secondaryButton: .cancel())
            }
            .onChange(of: phase) { _, next in
                if next == .background { voice.background() }
                if next == .active { voice.refresh() }
            }
        }
    }
}

private struct Clip: Codable, Identifiable {
    let id: UUID
    let start: Date
    var interrupted = true
    var sent = false
    var received = false
    var packet: WatchPacket?
}

@MainActor
private final class WristRecorder: NSObject, ObservableObject, WCSessionDelegate {
    @Published var clips: [Clip] = []
    @Published var active: Clip?
    @Published var seconds = 0
    @Published var message = ""
    @Published var queued = Set<UUID>()
    @Published var playing: UUID?
    @Published var waiting = false
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Task<Void, Never>?
    private var request: UUID?
    private let fm = FileManager.default
    private let root = URL.applicationSupportDirectory.appendingPathComponent("Wrist", isDirectory: true)

    override init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        refresh()
    }

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    private func audio(_ id: UUID) -> URL { folder(id).appendingPathComponent("voice.m4a") }
    private func save(_ clip: Clip) throws {
        try JSONEncoder().encode(clip).write(to: folder(clip.id).appendingPathComponent("clip.json"), options: .atomic)
    }

    private func transfers(_ id: UUID) -> [WCSessionFileTransfer] {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return [] }
        return WCSession.default.outstandingFileTransfers.filter {
            guard let raw = $0.file.metadata?[WatchPacket.key] as? Data else { return false }
            return (try? JSONDecoder().decode(WatchPacket.self, from: raw))?.id == id
        }
    }

    func refresh() {
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var directory = root
            try directory.setResourceValues(values)
            var items = [Clip]()
            for dir in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                guard let id = UUID(uuidString: dir.lastPathComponent), id != active?.id else { continue }
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("clip.json")),
                      let clip = try? JSONDecoder().decode(Clip.self, from: data), clip.id == id else {
                    message = "部分文件无法读取。"
                    continue
                }
                if Date().timeIntervalSince(clip.start) >= WatchPacket.lifetime {
                    transfers(id).forEach { $0.cancel() }
                    try fm.removeItem(at: dir)
                } else { items.append(clip) }
            }
            clips = items.sorted { $0.start > $1.start }
            queued = Set(items.filter { !transfers($0.id).isEmpty }.map(\.id))
        } catch { message = "请检查手表存储空间。" }
    }

    func start() async {
        guard !waiting, active == nil else { return }
        stopPlaying()
        message = ""
        waiting = true
        let token = UUID()
        request = token
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard token == request else { return }
        waiting = false
        guard allowed else { message = "请先允许使用麦克风。"; return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record)
            try session.setActive(true)
            let clip = Clip(id: UUID(), start: Date())
            let directory = folder(clip.id)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            do { try save(clip) }
            catch { try? fm.removeItem(at: directory); throw error }
            let mic = try AVAudioRecorder(url: audio(clip.id), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000
            ])
            guard mic.record(forDuration: 300) else { throw CocoaError(.fileWriteUnknown) }
            recorder = mic
            active = clip
            seconds = 0
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, let mic = self.recorder else { return }
                    if !mic.isRecording { self.stop(interrupted: self.seconds < 299); return }
                    self.seconds = Int(mic.currentTime)
                }
            }
        } catch {
            try? session.setActive(false)
            message = "录音未能启动。"
            refresh()
        }
    }

    func stop(interrupted: Bool = false) {
        guard var clip = active else { return }
        timer?.cancel()
        recorder?.stop()
        recorder = nil
        active = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        do {
            let bytes = try WatchPacket.load(audio(clip.id))
            let duration = try AVAudioPlayer(data: bytes).duration
            guard duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            clip.interrupted = interrupted
            clip.packet = WatchPacket(id: clip.id, start: clip.start, end: clip.start.addingTimeInterval(duration),
                                      interrupted: interrupted, bytes: bytes)
            try save(clip)
            message = "已在手表保存"
        } catch { message = "录音可能不完整，请回听。" }
        refresh()
    }

    func background() {
        request = nil
        waiting = false
        stop(interrupted: true)
        stopPlaying()
    }

    private func stopPlaying() {
        if playing != nil {
            timer?.cancel()
            player?.stop()
            playing = nil
            player = nil
            try? AVAudioSession.sharedInstance().setActive(false)
        }
    }

    func play(_ clip: Clip) {
        let wasPlaying = playing == clip.id
        stopPlaying()
        guard !wasPlaying else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord)
            try session.setActive(true)
            let output = try AVAudioPlayer(contentsOf: audio(clip.id))
            guard output.play() else { throw CocoaError(.fileReadUnknown) }
            player = output
            playing = clip.id
            timer = Task { [weak self] in
                while !Task.isCancelled && output.isPlaying { try? await Task.sleep(for: .milliseconds(250)) }
                if !Task.isCancelled { self?.stopPlaying() }
            }
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false)
            message = "无法回听，请检查音频。"
        }
    }

    func send(_ original: Clip) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else {
            message = "连接尚未就绪，请稍后再试。"
            return
        }
        guard transfers(original.id).isEmpty else { refresh(); return }
        do {
            var clip = original
            let bytes = try WatchPacket.load(audio(clip.id))
            if clip.packet == nil {
                let duration = try AVAudioPlayer(data: bytes).duration
                clip.packet = WatchPacket(id: clip.id, start: clip.start, end: clip.start.addingTimeInterval(duration),
                                          interrupted: true, bytes: bytes)
            }
            guard let packet = clip.packet, packet.accepts(bytes, now: Date()) else { throw CocoaError(.fileReadCorruptFile) }
            clip.sent = true
            try save(clip)
            WCSession.default.transferFile(audio(clip.id), metadata: [WatchPacket.key: try JSONEncoder().encode(packet)])
            message = "已提交，等待手机确认。"
            refresh()
        } catch { message = "录音已到期或无法读取。" }
    }

    func remove(_ clip: Clip) {
        stopPlaying()
        transfers(clip.id).forEach { $0.cancel() }
        do { try fm.removeItem(at: folder(clip.id)); refresh() }
        catch { message = "删除失败，请重试。" }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) { Task { @MainActor in self.refresh() } }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        Task { @MainActor in
            if error != nil { self.message = "传输未完成，可重试。" }
            self.refresh()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let raw = userInfo[WatchPacket.receipt] as? Data,
              let packet = try? JSONDecoder().decode(WatchPacket.self, from: raw) else { return }
        Task { @MainActor in
            guard var clip = self.clips.first(where: { $0.packet == packet && $0.sent }) else { return }
            clip.received = true
            do { try self.save(clip); self.message = ""; self.refresh() }
            catch { self.message = "未能保存确认状态。" }
        }
    }
}
