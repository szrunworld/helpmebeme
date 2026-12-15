import AVFoundation

extension Journal {
    func deletionMarker(_ id: UUID) -> URL {
        root.appendingPathComponent(".removed-" + id.uuidString)
    }

    // Called serially on the app's main actor. Only acknowledge a verified local copy.
    func receiveWatch(_ packet: WatchPacket, bytes: Data, now: Date = Date()) throws -> Entry {
        let fm = FileManager.default
        guard packet.accepts(bytes, now: now),
              !fm.fileExists(atPath: deletionMarker(packet.id).path),
              let player = try? AVAudioPlayer(data: bytes),
              (0...305).contains(player.duration), player.duration > 0,
              abs(player.duration - packet.end.timeIntervalSince(packet.start)) < 5 else {
            throw JournalError.damaged
        }
        let target = audio(packet.id).deletingLastPathComponent()
        if !fm.fileExists(atPath: target.path) {
            var entry = Entry(.voice, title: "手表录音", start: packet.start, id: packet.id, temporary: true)
            entry.pairedWatch = true
            entry.importedFromWatch = true
            entry.endedAt = packet.end
            entry.interrupted = packet.interrupted
            entry.importDigest = packet.digest
            entry.seconds = player.duration
            entry.partDurations = [player.duration]
            let stage = root.appendingPathComponent(".incoming-" + UUID().uuidString)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: stage) }
            try bytes.write(to: stage.appendingPathComponent("voice.m4a"))
            try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("entry.json"))
            try fm.moveItem(at: stage, to: target)
        }
        let data = try Data(contentsOf: target.appendingPathComponent("entry.json"))
        let saved = try JSONDecoder().decode(Entry.self, from: data)
        guard saved.id == packet.id, saved.kind == .voice, saved.pairedWatch == true,
              (saved.expires ?? .distantFuture) > now,
              saved.importDigest == packet.digest, saved.start == packet.start,
              saved.endedAt == packet.end, saved.interrupted == packet.interrupted,
              try WatchPacket.load(audio(saved.id)) == bytes else { throw JournalError.duplicate }
        return saved
    }
}

#if os(iOS)
import WatchConnectivity

final class WatchInbox: NSObject, WCSessionDelegate {
    private let deliver: @MainActor (WatchPacket, Data) throws -> Void

    init(deliver: @escaping @MainActor (WatchPacket, Data) throws -> Void) {
        self.deliver = deliver
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                 error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The system removes fileURL as soon as this callback returns.
        guard let raw = file.metadata?[WatchPacket.key] as? Data, raw.count < 2048,
              let packet = try? JSONDecoder().decode(WatchPacket.self, from: raw),
              let bytes = try? WatchPacket.load(file.fileURL) else { return }
        Task { @MainActor in
            do {
                try deliver(packet, bytes)
                if session.activationState == .activated {
                    session.transferUserInfo([WatchPacket.receipt: raw])
                }
            } catch { /* No receipt. The user can retry from the watch. */ }
        }
    }
}
#endif
