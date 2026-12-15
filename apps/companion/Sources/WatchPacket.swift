import Foundation
import CryptoKit

struct WatchPacket: Codable, Equatable {
    static let key = "voice-v1"
    static let receipt = "saved-v1"
    static let limit = 8 * 1024 * 1024
    static let lifetime: Double = 7 * 86400

    let id: UUID
    let start: Date
    let end: Date
    let interrupted: Bool
    let digest: String

    init(id: UUID, start: Date, end: Date, interrupted: Bool, bytes: Data) {
        self.id = id
        self.start = start
        self.end = end
        self.interrupted = interrupted
        self.digest = Self.hash(bytes)
    }

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func accepts(_ bytes: Data, now: Date) -> Bool {
        start > now.addingTimeInterval(-Self.lifetime) && end > start &&
        end <= now.addingTimeInterval(30) && end.timeIntervalSince(start) <= 310 &&
        (1...Self.limit).contains(bytes.count) && digest == Self.hash(bytes)
    }

    static func load(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1),
              (1...limit).contains(data.count) else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}
