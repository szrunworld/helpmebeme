import Foundation
import AVFoundation

struct Entry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case voice, note, desktop, memory }
    let id: UUID
    let kind: Kind
    var start: Date
    var title: String
    var feeling = ""
    var seconds: Double = 0
    var partDurations: [Double]?
    var transcript: Transcript?
    var importDigest: String?
    var importedFromWatch: Bool?
    var endedAt: Date?
    var pairedWatch: Bool?
    var receivedCopy: Bool?
    var foregroundApp: Bool?
    var memoryDetails: MemoryDetails?
    var sourceID: UUID?
    var sourceOffset: Double?
    var interrupted = false
    var expires: Date?
    struct CheckIn: Codable, Equatable {
        let offset: Double
        let observedAt: Date
        let feeling: String
    }

    var markers: [Double] = []
    var checkIns: [CheckIn] = []

    init(_ kind: Kind, title: String, start: Date = Date(), id: UUID = UUID(), temporary: Bool = false) {
        self.kind = kind
        self.title = title
        self.start = start
        self.id = id
        expires = temporary ? start.addingTimeInterval(7 * 86400) : nil
    }
}

// An explicit, narrow transfer format. Never serialize audio, check-ins or window titles here.
struct DesktopSummary: Codable {
    let version: Int
    let id: UUID
    let start: Date
    let seconds: Double
    let title: String
    let foregroundApp: Bool?

    static func encode(_ item: Entry) throws -> Data {
        guard item.kind == .desktop else { throw JournalError.invalid }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Self(version: 1, id: item.id, start: item.start,
                                       seconds: item.seconds, title: item.title, foregroundApp: item.foregroundApp))
    }

    static func decode(_ data: Data, now: Date = Date()) throws -> Entry {
        guard data.count <= 16384 else { throw JournalError.invalid }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let summary = try? decoder.decode(Self.self, from: data),
              summary.version == 1, (1...86400).contains(summary.seconds),
              summary.start.addingTimeInterval(summary.seconds) <= now.addingTimeInterval(1),
              summary.start > now.addingTimeInterval(-7 * 86400),
              !summary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              summary.title.count <= 120 else { throw JournalError.invalid }
        var entry = Entry(.desktop, title: summary.title, start: summary.start, id: summary.id, temporary: true)
        entry.foregroundApp = summary.foregroundApp
        entry.seconds = summary.seconds
        return entry
    }
}

enum JournalError: LocalizedError {
    case invalid, duplicate, damaged, unavailable
    var errorDescription: String? {
        switch self {
        case .invalid: return "请选择最近七天内有效的 Mac 活动摘要。"
        case .duplicate: return "这条活动已在时间线中，无需重复导入。"
        case .damaged: return "录音没有可播放的内容。请检查麦克风与剩余空间。"
        case .unavailable: return "本机记录暂不可用，原有文件不会被覆盖。"
        }
    }
}

struct Journal {
    let root: URL
    private let fm = FileManager.default

    init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = root
        try directory.setResourceValues(values)
    }

    private func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func audio(_ id: UUID) -> URL { folder(id).appendingPathComponent("voice.m4a") }

    func create(_ entry: Entry) throws {
        let directory = folder(entry.id)
        guard !fm.fileExists(atPath: directory.path) else { throw JournalError.duplicate }
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        do { try update(entry) }
        catch { try? fm.removeItem(at: directory); throw error }
    }

    func update(_ entry: Entry) throws {
        let file = folder(entry.id).appendingPathComponent("entry.json")
        try JSONEncoder().encode(entry).write(to: file, options: .atomic)
    }

    func remove(_ id: UUID) throws {
        let file = folder(id).appendingPathComponent("entry.json")
        if let data = try? Data(contentsOf: file),
           let entry = try? JSONDecoder().decode(Entry.self, from: data),
           entry.pairedWatch == true {
            // The delivery window is fixed even if the owner changed local retention.
            let expiry = entry.start.addingTimeInterval(WatchPacket.lifetime)
            try JSONEncoder().encode(expiry).write(to: deletionMarker(id), options: .atomic)
        }
        try fm.removeItem(at: folder(id))
    }

    func finalize(_ draft: Entry, interrupted: Bool) throws -> Entry {
        var entry = draft
        let parts = availableParts(draft.id)
        guard !parts.seconds.isEmpty else { throw JournalError.damaged }
        entry.partDurations = parts.seconds
        entry.seconds = parts.seconds.reduce(0, +)
        entry.interrupted = interrupted || parts.damaged
        entry.markers.removeAll { $0 >= entry.seconds }
        entry.checkIns.removeAll { $0.offset >= entry.seconds }
        try update(entry)
        return entry
    }

    // Register a draft before requesting samples. On relaunch recover finalized containers
    // and expose incomplete ones for explicit deletion rather than hiding or erasing them.
    func read(now: Date = Date(), excluding: UUID? = nil,
              onUnreadable: () -> Void = {}) throws -> [Entry] {
        var items: [Entry] = []
        for directory in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let name = directory.lastPathComponent
            if name.hasPrefix(".removed-"), let data = try? Data(contentsOf: directory),
               let until = try? JSONDecoder().decode(Date.self, from: data), until <= now {
                try fm.removeItem(at: directory)
            }
            if name.hasPrefix(".incoming-"), UUID(uuidString: String(name.dropFirst(10))) != nil {
                try fm.removeItem(at: directory)
            }
            guard let id = UUID(uuidString: directory.lastPathComponent), id != excluding else { continue }
            let file = directory.appendingPathComponent("entry.json")
            guard var entry = try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: file)), entry.id == id else {
                onUnreadable()
                continue
            }
            if let until = entry.expires, until <= now {
                try fm.removeItem(at: directory)
                continue
            }
            if entry.kind == .voice && entry.seconds == 0 {
                do { entry = try finalize(entry, interrupted: true) }
                catch JournalError.damaged { entry.interrupted = true }
            }
            items.append(entry)
        }
        // A damaged retry hint must never make the journal unreadable.
        try? pruneRetry(keeping: Set(items.map(\.id)), now: now)
        return items.sorted { $0.start > $1.start }
    }
}
