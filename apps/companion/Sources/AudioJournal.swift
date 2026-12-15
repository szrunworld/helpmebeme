import SwiftUI
import AVFoundation

@MainActor
final class AudioJournal: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var items: [Entry] = []
    @Published private(set) var draft: Entry?
    @Published private(set) var paused = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var pending = false
    @Published private(set) var playing: UUID?
    @Published private(set) var position: Double = 0
    @Published var message: String?
    @Published private(set) var savedParts = 0
    @Published private(set) var transcribing: UUID?
    private var speech: SpeechService?
    private var speechTask: Task<Void, Never>?
    private var recorder: Capture?
    private var playerPart = 0
    private var playerBase = 0.0
    private var player: AVAudioPlayer?
    private(set) var journal: Journal?
    #if os(iOS)
    private var inbox: WatchInbox?
    #endif
    private var ticker: Task<Void, Never>?
    private var authorization: UUID?
    var ready: Bool { journal != nil }

    init(store: Journal) {
        journal = store
        super.init()
        reload()
    }

    override init() {
        super.init()
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
            journal = try Journal(root: base.appendingPathComponent("HelpMeBeMe/Timeline", isDirectory: true))
            reload()
        } catch { message = error.localizedDescription }
        #if os(iOS)
        inbox = WatchInbox { [weak self] packet, bytes in
            guard let self, let journal = self.journal else { throw JournalError.unavailable }
            _ = try journal.receiveWatch(packet, bytes: bytes)
            self.reload()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interruption(_:)),
            name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance())
        #endif
    }

    func reload() {
        do {
            items = try journal?.read(excluding: draft?.id) {
                message = "有一条本机记录无法读取，原始文件已保留。"
            } ?? []
            if let transcribing, !items.contains(where: { $0.id == transcribing }) { cancelSpeech() }
            if let playing, !items.contains(where: { $0.id == playing }) { stopPlayer() }
        } catch { items = []; message = error.localizedDescription }
    }

    func save(_ entry: Entry, edit: Bool = false) throws {
        guard let journal else { throw JournalError.unavailable }
        if edit { try journal.update(entry) } else { try journal.create(entry) }
        reload()
    }

    func changeIdeaStatus(_ id: UUID) throws {
        guard var entry = items.first(where: { $0.id == id && $0.kind == .memory }),
              entry.memoryDetails?.category == .idea else { throw JournalError.unavailable }
        entry.memoryDetails?.completed.toggle()
        try save(entry, edit: true)
    }

    func importVoice(_ file: VoiceImport, title: String, start: Date, watch: Bool, temporary: Bool) throws {
        guard let journal, draft == nil, !pending else { throw JournalError.unavailable }
        _ = try journal.importVoice(file, title: title, start: start, watch: watch, temporary: temporary)
        reload()
    }

    func remove(_ item: Entry) {
        if transcribing == item.id { cancelSpeech() }
        if playing == item.id { stopPlayer() }
        do { try journal?.remove(item.id); reload() }
        catch { message = error.localizedDescription }
    }

    func sceneChanged(_ phase: ScenePhase) {
        if phase == .active { reload() }
        if phase == .background {
            cancelRequest()
            cancelSpeech()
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
        cancelSpeech()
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
            let audio = Capture(journal: journal, id: entry.id)
            try audio.start()
            savedParts = 0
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
            do { try recorder.resume() } catch { finish(interrupted: true); return }
        } else {
            recorder.pause()
            elapsed = recorder.writer.status.time
            savedParts = recorder.writer.status.parts
            if recorder.writer.status.failed { finish(interrupted: true); return }
        }
        paused.toggle()
    }

    func mark(feeling: String? = nil) {
        guard var entry = draft, let recorder, !paused else { return }
        if let feeling {
            entry.checkIns.append(.init(offset: recorder.writer.status.time, observedAt: Date(), feeling: feeling))
        } else {
            entry.markers.append(recorder.writer.status.time)
        }
        draft = entry
        do { try journal?.update(entry) } catch { message = error.localizedDescription }
    }

    func finish(interrupted: Bool = false) {
        guard var entry = draft, let journal else { return }
        entry.endedAt = Date()
        ticker?.cancel()
        recorder?.stop()
        let failed = recorder?.writer.status.failed ?? false
        recorder = nil
        draft = nil
        paused = false
        deactivate()
        do {
            let result = try journal.finalize(entry, interrupted: interrupted || failed)
            if result.interrupted {
                message = failed ? "音频写入失败。已保留可恢复的部分，请检查存储空间并回听。" : "录音已中断，可播放的部分已保留。请回听确认。"
            }
        } catch { message = error.localizedDescription }
        reload()
    }

    func play(_ item: Entry, at offset: Double = 0) {
        guard draft == nil, !pending else { return }
        stopPlayer()
        guard let point = PlaybackPoint.locate(offset, in: item.durations) else { return }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            try playPart(item, point: point)
            tick()
        } catch { stopPlayer(); deactivate(); message = error.localizedDescription }
    }

    private func playPart(_ item: Entry, point: PlaybackPoint) throws {
        guard let journal else { throw JournalError.unavailable }
        let audio = try AVAudioPlayer(contentsOf: journal.partURL(item.id, point.index))
        audio.delegate = self
        audio.currentTime = point.local
        guard audio.play() else { throw JournalError.damaged }
        playerPart = point.index
        playerBase = point.start
        player = audio
        position = point.start + point.local
        playing = item.id
    }

    private func advance(success: Bool) {
        guard success, let current = items.first(where: { $0.id == playing }) else {
            stopPlayer()
            if !success { message = "回放中断，请检查本机音频文件。" }
            return
        }
        let next = playerPart + 1
        guard next < current.durations.count else { stopPlayer(); return }
        do {
            try playPart(current, point: PlaybackPoint(index: next,
                start: playerBase + current.durations[playerPart], local: 0))
        } catch { stopPlayer(); message = error.localizedDescription }
    }

    func seek(_ time: Double) {
        guard let current = items.first(where: { $0.id == playing }),
              let point = PlaybackPoint.locate(time, in: current.durations) else {
            stopPlayer()
            return
        }
        if playerPart == point.index {
            player?.currentTime = point.local
            position = time
        } else {
            player?.stop()
            do { try playPart(current, point: point) }
            catch { stopPlayer(); message = error.localizedDescription }
        }
    }

    func stopPlayer() {
        guard player != nil else { return }
        player?.delegate = nil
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
                if let player { position = playerBase + player.currentTime }
                if let recorder, !paused {
                    let status = recorder.writer.status
                    if !recorder.running || status.failed { finish(interrupted: true); return }
                    elapsed = status.time
                    savedParts = status.parts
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

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == id { self.advance(success: flag) }
        }
    }
}

extension AudioJournal {
    func cancelSpeech() {
        speechTask?.cancel()
        speech?.cancel()
        speechTask = nil
        transcribing = nil
        speech = nil
    }

    func clearTranscript(_ id: UUID) {
        if transcribing == id { cancelSpeech() }
        guard var entry = items.first(where: { $0.id == id }) else { return }
        entry.transcript = nil
        do { try save(entry, edit: true) } catch { message = error.localizedDescription }
    }

    @discardableResult
    func transcribe(_ item: Entry, locale: String, using service: SpeechService? = nil) -> Task<Void, Never>? {
        guard let journal, !pending, draft == nil, transcribing == nil, item.kind == .voice,
              item.seconds > 0, items.contains(where: { $0.id == item.id }) else { return nil }
        let engine = service ?? LocalSpeech()
        let slices = SpeechSlice.make(item.durations)
        var transcript = item.transcript ?? Transcript(locale: locale, total: slices.count)
        guard transcript.locale == locale, transcript.total == slices.count,
              (0..<slices.count).contains(transcript.completed) else { return nil }
        speech = engine
        transcribing = item.id
        let job = Task {
            defer {
                if speech === engine {
                    speech = nil
                    transcribing = nil
                    speechTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                try await engine.authorize(locale: locale)
                for slice in slices.dropFirst(transcript.completed) {
                    try Task.checkCancellation()
                    let lines = try await engine.recognize(slice, url: journal.partURL(item.id, slice.part),
                                                          legacyLongFile: item.durations[slice.part] > 50)
                    try Task.checkCancellation()
                    guard speech === engine, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                    var updated = items[index]
                    if let expiry = updated.expires, expiry <= Date() { reload(); return }
                    transcript.lines.append(contentsOf: lines)
                    transcript.completed += 1
                    updated.transcript = transcript
                    try journal.update(updated)
                    items[index] = updated
                }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
        speechTask = job
        return job
    }
}
