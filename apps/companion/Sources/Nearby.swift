import SwiftUI
import Network
import Security
import CryptoKit

struct PairCode {
    private static let alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    private let raw: String
    init() { raw = String((0..<24).map { _ in Self.alphabet.randomElement()! }) }
    init?(_ value: String) {
        let input = value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard input.count == 24, input.allSatisfy(Self.alphabet.contains) else { return nil }
        raw = input
    }
    var formatted: String {
        stride(from: 0, to: raw.count, by: 4).map { String(raw.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }
    // Only a random discovery suffix is public. The remaining 20 characters stay off Bonjour.
    var service: String { "HMBM-" + raw.prefix(4) }
    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = Array(SHA256.hash(data: Data(raw.utf8))).withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Array("companion-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        // TLS_PSK_WITH_AES_128_GCM_SHA256. No unauthenticated or cleartext fallback.
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00a8)!)
        let parameters = NWParameters(tls: tls)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }
}

@MainActor
final class Nearby: ObservableObject {
    static let serviceType = "_hmbm-sync._tcp"
    enum Phase: Equatable { case idle, listening, finding, transferring, preview, finished }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var code = ""
    @Published private(set) var status = ""
    @Published private(set) var incoming: [TransferBatch.Preview] = []
    @Published private(set) var result: TransferResult?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var timer: Task<Void, Never>?
    private var token = UUID()
    private var sentCount = 0
    private let failure = "未收到保存确认。请核对配对码、局域网权限和两端连接，重试时会跳过已有记录。"

    var port: NWEndpoint.Port? { listener?.port }

    func reset() {
        token = UUID()
        timer?.cancel()
        timer = nil
        connection?.cancel()
        connection = nil
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        incoming = []
        code = ""
        status = ""
        result = nil
        phase = .idle
    }

    private func finish(_ message: String, _ summary: TransferResult? = nil) {
        reset()
        result = summary
        status = message
        phase = .finished
    }

    private func timeout(_ seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.finish("连接已超时，配对码失效。请检查两端记录后重新配对。")
        }
    }

    // Loopback is used only by the integration test. It never advertises a service.
    func receive(loopback: Bool = false) throws {
        reset()
        let pin = PairCode()
        let settings = pin.parameters()
        if loopback { settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        let server = try NWListener(using: settings)
        listener = server
        if !loopback { server.service = .init(name: pin.service, type: Self.serviceType) }
        phase = .listening
        status = "正在准备接收…"
        let session = token
        server.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.token == session, self.phase == .listening else { return }
                switch state {
                case .ready:
                    self.status = "在发送端输入此配对码，3 分钟内有效。"
                    self.code = pin.formatted
                case .failed: self.finish("无法接收，请检查局域网权限并重试。")
                case .waiting: self.status = "正在等待局域网权限和网络连接。"
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] peer in
            MainActor.assumeIsolated {
                guard let self, self.token == session, self.phase == .listening else { peer.cancel(); return }
                self.listener?.cancel()
                self.listener = nil
                self.attach(peer, sending: nil)
            }
        }
        timeout(180)
        server.start(queue: .main)
    }

    func send(_ data: Data, count: Int, code: String, loopbackPort: NWEndpoint.Port? = nil) throws {
        guard let pin = PairCode(code) else { throw TransferError.code }
        guard (1...TransferBatch.maxBytes).contains(data.count) else { throw TransferError.limit }
        reset()
        sentCount = count
        if let port = loopbackPort {
            attach(NWConnection(host: "127.0.0.1", port: port, using: pin.parameters()), sending: data)
            return
        }
        phase = .finding
        status = "正在同一局域网内寻找接收端…"
        let search = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        browser = search
        let session = token
        search.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.token == session, self.phase == .finding else { return }
                if case .failed = state { self.finish("无法发现设备，请检查局域网权限。") }
                if case .waiting = state { self.status = "正在等待网络，请检查局域网权限。" }
            }
        }
        search.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.token == session, self.phase == .finding else { return }
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint, name == pin.service {
                        self.browser?.cancel()
                        self.browser = nil
                        self.attach(NWConnection(to: result.endpoint, using: pin.parameters()), sending: data)
                        return
                    }
                }
            }
        }
        timeout(30)
        search.start(queue: .main)
    }

    private func attach(_ peer: NWConnection, sending: Data?) {
        phase = .transferring
        code = ""
        status = "正在核对配对码…"
        connection = peer
        timeout(60)
        let session = token
        peer.stateUpdateHandler = { [weak self, weak peer] state in
            MainActor.assumeIsolated {
                guard let self, self.token == session, let peer else { return }
                switch state {
                case .ready:
                    if let sending {
                        self.status = "正在传输所选记录…"
                        self.frame(sending) { [weak self] in
                            guard let self else { return }
                            self.status = "等待接收端确认保存…"
                            self.timeout(210)
                            self.readFrame(peer, receipt: true)
                        }
                    } else {
                        self.status = "正在接收记录…"
                        self.readFrame(peer, receipt: false)
                    }
                case .failed, .cancelled, .waiting(.tls):
                    if let result = self.result { self.finish("本机" + result.message + "回执未送达。", result) }
                    else { self.finish(self.failure) }
                default: break
                }
            }
        }
        peer.start(queue: .main)
    }

    private func frame(_ body: Data, then: @escaping @MainActor () -> Void) {
        let session = token
        var size = UInt32(body.count).bigEndian
        let message = withUnsafeBytes(of: &size) { Data($0) } + body
        connection?.send(content: message, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.token == session else { return }
                if error != nil {
                    if let result = self.result { self.finish("本机" + result.message + "回执未送达。", result) }
                    else { self.finish(self.failure) }
                } else { then() }
            }
        })
    }

    private func readFrame(_ peer: NWConnection, receipt: Bool) {
        let session = token
        peer.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self, weak peer] header, _, _, error in
            MainActor.assumeIsolated {
                guard let self, self.token == session, let peer else { return }
                guard error == nil, let header, header.count == 4 else { self.finish(self.failure); return }
                let size = header.reduce(0) { $0 * 256 + Int($1) }
                guard (1...(receipt ? 1024 : TransferBatch.maxBytes)).contains(size) else {
                    self.finish("收到的内容超出限制。"); return
                }
                peer.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, error in
                    MainActor.assumeIsolated {
                        guard let self, self.token == session else { return }
                        guard error == nil, let data, data.count == size else { self.finish(self.failure); return }
                        if receipt {
                            guard let report = try? JSONDecoder().decode(TransferResult.self, from: data),
                                  [report.saved, report.skipped, report.failed].allSatisfy({ (0...self.sentCount).contains($0) }),
                                  report.saved + report.skipped + report.failed == self.sentCount
                            else { self.finish(self.failure); return }
                            self.finish("接收端" + report.message, report)
                        } else {
                            self.status = "正在检查录音…"
                            Task {
                                let decoded = await Task.detached { try TransferBatch.preview(data) }.result
                                guard self.token == session else { return }
                                switch decoded {
                                case .failure(let error): self.finish(error.localizedDescription)
                                case .success(let records):
                                    self.incoming = records
                                    self.phase = .preview
                                    self.status = "确认后才写入本机，已有记录不会被覆盖。"
                                    self.timeout(180)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func confirm(_ selected: Set<UUID>, store: Journal) {
        guard phase == .preview else { return }
        let records = incoming.filter { selected.contains($0.id) }
        var report = store.accept(records)
        report.skipped += incoming.count - records.count
        result = report
        phase = .transferring
        status = "已处理，正在返回回执…"
        incoming = []
        guard let bytes = try? JSONEncoder().encode(report) else { finish(report.message, report); return }
        let summary = report
        frame(bytes) { [weak self] in self?.finish("本机" + summary.message, summary) }
    }
}
