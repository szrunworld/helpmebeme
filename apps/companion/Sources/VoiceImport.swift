import AVFoundation
import CryptoKit

enum VoiceImportError: LocalizedError {
    case format, limit, duplicate
    var errorDescription: String? {
        switch self {
        case .format: return "文件不可读，请选择可播放的 M4A 录音。"
        case .limit: return "单次导入支持最长 2 小时、最大 64 MB 的录音。"
        case .duplicate: return "这段录音已经导入过了。"
        }
    }
}

struct PendingVoice: Identifiable {
    let id = UUID()
    let url: URL
}

// Import only from the system picker. The original file stays under user control.
// No automatic inference about the wearer, speaker, location or recording date.
struct VoiceImport {
    let bytes: Data
    let digest: String
    let seconds: Double

    init(url: URL) throws {
        guard url.pathExtension.lowercased() == "m4a" else { throw VoiceImportError.format }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let maxBytes = 64 * 1024 * 1024
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let props = try fresh.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard props.isRegularFile == true else { throw VoiceImportError.format }
        guard let size = props.fileSize, size <= maxBytes else { throw VoiceImportError.limit }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maxBytes + 1),
              data.count == size, data.count > 0, data.count <= maxBytes,
              let player = try? AVAudioPlayer(data: data), player.duration.isFinite,
              player.duration > 0 else { throw VoiceImportError.format }
        guard player.duration <= 7200 else { throw VoiceImportError.limit }
        bytes = data
        seconds = player.duration
        digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension Journal {
    func importVoice(_ recording: VoiceImport, title: String, start: Date, watch: Bool,
                     temporary: Bool, now: Date = Date(), excluding: UUID? = nil) throws -> Entry {
        let existing = try read(now: now, excluding: excluding)
        guard !existing.contains(where: { $0.importDigest == recording.digest }) else {
            throw VoiceImportError.duplicate
        }
        var entry = Entry(.voice, title: title, start: start)
        entry.importDigest = recording.digest
        entry.importedFromWatch = watch
        if temporary { entry.expires = now.addingTimeInterval(7 * 86400) }
        try create(entry)
        do {
            let target = audio(entry.id)
            try recording.bytes.write(to: target, options: .atomic)
            let saved = try Data(contentsOf: target, options: .mappedIfSafe)
            guard saved == recording.bytes else { throw JournalError.damaged }
            return try finalize(entry, interrupted: false)
        } catch {
            try? remove(entry.id)
            throw error
        }
    }
}
