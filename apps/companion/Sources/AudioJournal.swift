import SwiftUI
import AVFoundation

@MainActor
final class AudioJournal: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    @Published private(set) var items: [Entry] = []
    @Published private(set) var draft: Entry?
    @Published private(set) var paused = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var pending = false
    @Published private(set) var playing: UUID?
    @Published private(set) var position: Double = 0
    @Published var message: String?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var journal: Journal?
    private var ticker: Task<Void, Never>?
    private var authorization: UUID?
    var ready: Bool { journal != nil }

    override init() {
        super.init()
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
            journal = try Journal(root: base.appendingPathComponent("HelpMeBeMe/Timeline", isDirectory: true))
            reload()
        } catch { message = error.localizedDescription }
        #if os(iOS)
        NotificationCenter.default.addObserver(self, selector: #selector(interruption(_:)),
            name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance())
        #endif
    }

    func reload() {
        do {
            items = try journal?.read(excluding: draft?.id) {
                message = "有一条本机记录无法读取，原始文件已保留。"
            } ?? []
            if let playing, !items.contains(where: { $0.id == playing }) { stopPlayer() }
        } catch { items = []; message = error.localizedDescription }
    }

    func save(_ entry: Entry, edit: Bool = false) throws {
        guard let journal else { throw JournalError.unavailable }
        if edit { try journal.update(entry) } else { try journal.create(entry) }
        reload()
    }

    func remove(_ item: Entry) {
        if playing == item.id { stopPlayer() }
        do { try journal?.remove(item.id); reload() }
        catch { message = error.localizedDescription }
    }

    func sceneChanged(_ phase: ScenePhase) {
        if phase == .active { reload() }
        if phase == .background {
            cancelRequest()
            stopPlayer()
            #if os(iOS)
            // Foreground only until background capture is explicitly added and tested.
            finish(interrupted: true)
            #endif
        }
    }

    func cancelRequest() {
        authorization = nil
        pending = false
    }

    func start(temporary: Bool) async {
        guard let journal, draft == nil, !pending else { return }
        stopPlayer()
        let request = UUID()
        authorization = request
        pending = true
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard request == authorization else { return }
        cancelRequest()
        guard allowed else { message = "未获得麦克风权限。请在系统设置中允许访问，或改用文字随记。"; return }
        #if os(iOS)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        let entry = Entry(.voice, title: "一段录音", temporary: temporary)
        var created = false
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            #endif
            try journal.create(entry)
            created = true
            let audio = try AVAudioRecorder(url: journal.audio(entry.id), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
            ])
            audio.delegate = self
            guard audio.record() else { throw JournalError.damaged }
            recorder = audio
            draft = entry
            elapsed = 0
            paused = false
            tick()
        } catch {
            if created { try? journal.remove(entry.id) }
            deactivate()
            message = "未开始录音。请检查输入设备。"+error.localizedDescription
        }
    }

    func togglePause() {
        guard let recorder else { return }
        if paused {
            guard recorder.record() else { finish(interrupted: true); return }
        } else { recorder.pause() }
        paused.toggle()
    }

    func mark(feeling: String? = nil) {
        guard var entry = draft, let recorder, !paused else { return }
        if let feeling {
            entry.checkIns.append(.init(offset: recorder.currentTime, observedAt: Date(), feeling: feeling))
        } else {
            entry.markers.append(recorder.currentTime)
        }
        draft = entry
        do { try journal?.update(entry) } catch { message = error.localizedDescription }
    }

    func finish(interrupted: Bool = false) {
        guard let entry = draft, let journal else { return }
        ticker?.cancel()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        draft = nil
        paused = false
        deactivate()
        do {
            _ = try journal.finalize(entry, interrupted: interrupted)
            if interrupted { message = "录音已中断，可播放的部分已保留。请回听确认。" }
        } catch { message = error.localizedDescription }
        reload()
    }

    func play(_ item: Entry, at offset: Double = 0) {
        guard let journal, draft == nil, !pending else { return }
        stopPlayer()
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let audio = try AVAudioPlayer(contentsOf: journal.audio(item.id))
            audio.delegate = self
            audio.currentTime = offset
            guard audio.play() else { throw JournalError.damaged }
            player = audio
            position = offset
            playing = item.id
            tick()
        } catch { deactivate(); message = error.localizedDescription }
    }

    func seek(_ time: Double) {
        player?.currentTime = time
        position = time
    }

    func stopPlayer() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        playing = nil
        ticker?.cancel()
        deactivate()
    }

    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                if let player { position = player.currentTime }
                if let recorder, !paused {
                    if !recorder.isRecording { finish(interrupted: true); return }
                    elapsed = recorder.currentTime
                }
            }
        }
    }

    private func deactivate() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    #if os(iOS)
    @objc nonisolated private func interruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        Task { @MainActor in
            self.finish(interrupted: true)
            self.stopPlayer()
        }
    }
    #endif

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor in
            if let current = self.recorder, ObjectIdentifier(current) == id { self.finish(interrupted: true) }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        audioRecorderDidFinishRecording(recorder, successfully: false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == id { self.stopPlayer() }
        }
    }
}
