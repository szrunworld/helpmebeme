import AVFoundation
import Foundation

enum TransferError: LocalizedError {
    case invalid, limit, expired, missing, code
    var errorDescription: String? {
        switch self {
        case .invalid: return "记录格式不完整或音频无法验证。请检查后重试。"
        case .limit: return "每次最多 20 条，音频合计最多 12 MB。请减少选择。"
        case .expired: return "有记录已到期，请刷新后重新选择。"
        case .missing: return "记录发生了变化，请重新打开传输。"
        case .code: return "请核对接收端显示的完整配对码。"
        }
    }
}

extension Entry {
    var categoryName: String {
        switch kind {
        case .voice: return importedFromWatch == true ? "手表录音" : "录音"
        case .memory: return "记忆"
        case .desktop: return foregroundApp == true ? "前台应用" : "电脑摘要"
        case .note: return "随记"
        }
    }
}

// Explicit allowlist. Never encode the full local Entry or transmit storage paths,
// watch receipts, device identity, memory links, or health samples.
struct TransferBatch: Codable {
    static let maxBytes = 18 * 1024 * 1024
    static let audioLimit = 12 * 1024 * 1024
    static let countLimit = 20
    let version: Int
    let records: [Record]
    // Makes repeat attempts distinct, even when the selected content is unchanged.
    var attempt: UUID? = UUID()

    struct Record: Codable, Identifiable, Equatable {
        let id: UUID
        let kind: Entry.Kind
        let start: Date
        let title: String
        let expires: Date?
        let seconds: Double
        let interrupted: Bool
        let foregroundApp: Bool?
        let watch: Bool
        let endedAt: Date?
        let markers: [Double]
        let feeling: String
        let checkIns: [Entry.CheckIn]
        let transcript: Transcript?
        let audio: [Data]

        init(_ item: Entry, audio: [Data], includeText: Bool, includeFeelings: Bool) {
            id = item.id
            kind = item.kind
            start = item.start
            title = item.title
            expires = item.expires
            seconds = item.seconds
            interrupted = item.interrupted
            foregroundApp = item.kind == .desktop ? item.foregroundApp : nil
            watch = item.importedFromWatch == true
            endedAt = item.endedAt
            markers = item.markers
            feeling = includeFeelings ? item.feeling : ""
            checkIns = includeFeelings ? item.checkIns : []
            transcript = includeText && item.transcript?.done == true ? item.transcript : nil
            self.audio = audio
        }

        func entry(now: Date) throws -> Entry {
            if let expires, expires <= now { throw TransferError.expired }
            guard start <= now.addingTimeInterval(60), start >= Date.distantPast,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.utf8.count <= 65536, feeling.utf8.count <= 4096,
                  expires.map({ $0 <= Date.distantFuture }) ?? true else { throw TransferError.invalid }
            var item = Entry(kind, title: title, start: start, id: id)
            item.feeling = feeling
            item.expires = expires
            item.receivedCopy = true
            if kind != .voice {
                guard audio.isEmpty, markers.isEmpty, checkIns.isEmpty, transcript == nil,
                      !watch, endedAt == nil, !interrupted else { throw TransferError.invalid }
                if kind == .desktop {
                    guard (1...86400).contains(seconds), title.count <= 120,
                          start.addingTimeInterval(seconds) <= now.addingTimeInterval(60),
                          let expires, expires <= start.addingTimeInterval(7 * 86400) else { throw TransferError.invalid }
                    item.foregroundApp = foregroundApp
                    item.seconds = seconds
                } else if seconds != 0 { throw TransferError.invalid }
                return item
            }
            guard (1...256).contains(audio.count), seconds > 0, seconds <= 7201,
                  markers.count <= 10000, checkIns.count <= 10000,
                  markers.allSatisfy({ (0..<seconds).contains($0) }),
                  checkIns.allSatisfy({ (0..<seconds).contains($0.offset) && $0.feeling.utf8.count <= 4096 &&
                      $0.observedAt >= start && $0.observedAt <= now.addingTimeInterval(60) }) else {
                throw TransferError.invalid
            }
            if let endedAt {
                guard endedAt >= start, endedAt <= now.addingTimeInterval(60),
                      endedAt.timeIntervalSince(start) <= 86400 else { throw TransferError.invalid }
            }
            let durations = try audio.map { part -> Double in
                guard part.count >= 12, part[4..<8] == Data("ftyp".utf8),
                      let duration = try? AVAudioPlayer(data: part).duration, duration.isFinite,
                      duration > 0, duration <= 7201 else { throw TransferError.invalid }
                return duration
            }
            let actual = durations.reduce(0, +)
            guard abs(actual - seconds) < 0.25 else { throw TransferError.invalid }
            if let transcript {
                guard transcript.done, ["zh-CN", "en-US"].contains(transcript.locale),
                      transcript.total == SpeechSlice.make(durations).count,
                      transcript.lines.count <= 20000,
                      transcript.lines.allSatisfy({ (0..<actual).contains($0.offset) && $0.text.utf8.count <= 65536 })
                else { throw TransferError.invalid }
            }
            item.seconds = actual
            item.partDurations = durations
            item.importedFromWatch = watch ? true : nil
            item.endedAt = endedAt
            item.interrupted = interrupted
            item.markers = markers.filter { $0 < actual }
            item.checkIns = checkIns.filter { $0.offset < actual }
            item.transcript = transcript
            if audio.count == 1 { item.importDigest = WatchPacket.hash(audio[0]) }
            return item
        }
    }

    struct Preview: Identifiable {
        var id: UUID { item.id }
        let item: Entry
        let audio: [Data]
        fileprivate init(_ item: Entry, _ audio: [Data]) { self.item = item; self.audio = audio }
    }

    static func preview(_ data: Data, now: Date = Date()) throws -> [Preview] {
        guard data.count <= maxBytes else { throw TransferError.limit }
        guard let batch = try? JSONDecoder().decode(Self.self, from: data),
              batch.version == 1, (1...countLimit).contains(batch.records.count),
              Set(batch.records.map(\.id)).count == batch.records.count else { throw TransferError.invalid }
        var remaining = audioLimit
        return try batch.records.map { record in
            remaining -= record.audio.reduce(0) { $0 + $1.count }
            guard remaining >= 0 else { throw TransferError.limit }
            return try Preview(record.entry(now: now), record.audio)
        }
    }
}

struct TransferResult: Codable, Equatable {
    var saved = 0
    var skipped = 0
    var failed = 0
    var message: String { "新增 \(saved) 条，跳过 \(skipped) 条，失败 \(failed) 条。" }
}

extension Journal {
    func package(_ entries: [Entry], includeText: Bool = false, includeFeelings: Bool = false,
                 now: Date = Date()) throws -> Data {
        guard (1...TransferBatch.countLimit).contains(entries.count) else { throw TransferError.limit }
        var remaining = TransferBatch.audioLimit
        let records = try entries.map { entry -> TransferBatch.Record in
            let path = audio(entry.id).deletingLastPathComponent().appendingPathComponent("entry.json")
            guard let data = try? Data(contentsOf: path),
                  (try? JSONDecoder().decode(Entry.self, from: data)) == entry else { throw TransferError.missing }
            guard entry.kind == .voice ? (1...256).contains(entry.durations.count) : true else { throw TransferError.invalid }
            let parts: [Data] = try (entry.kind == .voice ? Array(entry.durations.indices) : []).map { index in
                let handle = try FileHandle(forReadingFrom: partURL(entry.id, index))
                defer { try? handle.close() }
                guard let bytes = try handle.read(upToCount: remaining + 1), bytes.count <= remaining else {
                    throw TransferError.limit
                }
                remaining -= bytes.count
                return bytes
            }
            let record = TransferBatch.Record(entry, audio: parts, includeText: includeText, includeFeelings: includeFeelings)
            _ = try record.entry(now: now)
            return record
        }
        let payload = try JSONEncoder().encode(TransferBatch(version: 1, records: records))
        guard payload.count <= TransferBatch.maxBytes else { throw TransferError.limit }
        return payload
    }

    func occupied(_ id: UUID) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: audio(id).deletingLastPathComponent().path)
            || fm.fileExists(atPath: deletionMarker(id).path)
    }

    // Compare only the fields the sender provided, plus every byte of every audio part.
    // Device-local annotations, pairing flags and links never participate.
    private func matches(_ record: TransferBatch.Preview) throws -> Bool {
        let data = try Data(contentsOf: audio(record.id).deletingLastPathComponent().appendingPathComponent("entry.json"))
        let local = try JSONDecoder().decode(Entry.self, from: data)
        let incoming = record.item
        let withText = incoming.transcript != nil
        let withFeelings = !incoming.feeling.isEmpty || !incoming.checkIns.isEmpty
        func comparable(_ item: Entry) -> TransferBatch.Record {
            TransferBatch.Record(item, audio: [], includeText: withText, includeFeelings: withFeelings)
        }
        guard comparable(local) == comparable(incoming) else { return false }
        if local.kind == .voice {
            guard local.durations == incoming.durations else { return false }
            for (index, expected) in record.audio.enumerated() {
                let handle = try FileHandle(forReadingFrom: partURL(record.id, index))
                defer { try? handle.close() }
                guard try handle.read(upToCount: expected.count + 1) == expected else { return false }
            }
        }
        return true
    }

    // One staged directory per record. Never overwrite local edits or a watch deletion marker.
    func receiveRecords(_ batch: [TransferBatch.Preview], selected: Set<UUID>,
                        now: Date = Date()) -> [Delivery] {
        let fm = FileManager.default
        return batch.map { record in
            guard selected.contains(record.id) else { return .declined }
            guard (record.item.expires ?? .distantFuture) > now else { return .expired }
            if fm.fileExists(atPath: deletionMarker(record.id).path) { return .conflict }
            if occupied(record.id) {
                return (try? matches(record)) == true ? .matched : .conflict
            }
            do {
                let stage = root.appendingPathComponent(".incoming-" + UUID().uuidString)
                try fm.createDirectory(at: stage, withIntermediateDirectories: false)
                defer { try? fm.removeItem(at: stage) }
                for (index, bytes) in record.audio.enumerated() {
                    let file = stage.appendingPathComponent(partURL(record.id, index).lastPathComponent)
                    try bytes.write(to: file)
                    guard try Data(contentsOf: file) == bytes else { throw TransferError.invalid }
                }
                let json = stage.appendingPathComponent("entry.json")
                try JSONEncoder().encode(record.item).write(to: json)
                guard try JSONDecoder().decode(Entry.self, from: Data(contentsOf: json)) == record.item else {
                    throw TransferError.invalid
                }
                try fm.moveItem(at: stage, to: audio(record.id).deletingLastPathComponent())
                return try matches(record) ? .saved : .failed
            } catch { return .failed }
        }
    }
}
