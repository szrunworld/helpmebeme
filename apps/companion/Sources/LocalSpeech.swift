import Speech
import AVFoundation

enum SpeechFailure: LocalizedError {
    case denied, unsupported, unavailable, timeout, recognition

    var errorDescription: String? {
        switch self {
        case .denied: return "未获语音识别授权。可以在系统隐私设置中修改。"
        case .unsupported: return "本机暂不支持所选语言的离线识别。请检查语言资源。不会切换到云端。"
        case .unavailable: return "系统的设备端识别暂不可用，稍后可重试。"
        case .timeout: return "本段识别等待超时，已完成的文字仍可查看。"
        case .recognition: return "这一段未能完成转写。原声仍保留，可以稍后重试。"
        }
    }
}

@MainActor
protocol SpeechService: AnyObject {
    func authorize(locale: String) async throws
    func recognize(_ slice: SpeechSlice, url: URL, legacyLongFile: Bool) async throws -> [Transcript.Line]
    func cancel()
}

@MainActor
final class LocalSpeech: SpeechService {
    private var recognizer: SFSpeechRecognizer?
    private var job: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var pending: CheckedContinuation<[Transcript.Line], Error>?
    private var token: UUID?

    func authorize(locale: String) async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard status == .authorized else { throw SpeechFailure.denied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) else {
            throw SpeechFailure.unsupported
        }
        self.recognizer = recognizer
    }

    func recognize(_ slice: SpeechSlice, url: URL, legacyLongFile: Bool) async throws -> [Transcript.Line] {
        try Task.checkCancellation()
        guard let recognizer, recognizer.supportsOnDeviceRecognition else { throw SpeechFailure.unsupported }
        guard recognizer.isAvailable else { throw SpeechFailure.unavailable }
        let request: SFSpeechRecognitionRequest
        if legacyLongFile {
            // Only decode one interval into memory. Do not create untracked temp audio.
            let buffer = try await Task.detached(priority: .utility) {
                let reader = try AVAudioFile(forReading: url)
                let rate = reader.processingFormat.sampleRate
                let from = AVAudioFramePosition((rate * slice.localStart).rounded())
                let end = AVAudioFramePosition((rate * (slice.localStart + slice.duration)).rounded())
                guard end > from, let samples = AVAudioPCMBuffer(pcmFormat: reader.processingFormat,
                        frameCapacity: AVAudioFrameCount(end - from)) else { throw JournalError.damaged }
                reader.framePosition = from
                try reader.read(into: samples)
                return samples
            }.value
            try Task.checkCancellation()
            let buffered = SFSpeechAudioBufferRecognitionRequest()
            buffered.requiresOnDeviceRecognition = true
            buffered.append(buffer)
            buffered.endAudio()
            request = buffered
        } else {
            request = SFSpeechURLRecognitionRequest(url: url)
        }
        guard recognizer.supportsOnDeviceRecognition else { throw SpeechFailure.unsupported }
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            token = id
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(100)) } catch { return }
                self?.resolve(id, .failure(SpeechFailure.timeout))
            }
            job = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let outcome: Result<[Transcript.Line], Error>
                if let result, result.isFinal {
                    let source = result.bestTranscription
                    let words = source.segments.map {
                        Transcript.Word(start: $0.timestamp, duration: $0.duration, range: $0.substringRange)
                    }
                    outcome = .success(Transcript.group(source.formattedString, words: words, slice: slice))
                } else if let failure = error as NSError? {
                    if failure.domain == "kAFAssistantErrorDomain" && failure.code == 1110 {
                        outcome = .success([])
                    } else { outcome = .failure(SpeechFailure.recognition) }
                } else { return }
                Task { @MainActor in self?.resolve(id, outcome) }
            }
        }
    }

    func cancel() {
        if let token { resolve(token, .failure(CancellationError())) }
        recognizer = nil
    }

    private func resolve(_ id: UUID, _ value: Result<[Transcript.Line], Error>) {
        guard token == id, let continuation = pending else { return }
        pending = nil
        token = nil
        timeout?.cancel()
        timeout = nil
        if case .failure = value { job?.cancel() }
        job = nil
        continuation.resume(with: value)
    }
}
