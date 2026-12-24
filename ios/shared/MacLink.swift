// The socket to Ambo on the Mac: WebSocket over TLS 1.3, the Mac's self-signed certificate trusted only when the
// SHA-256 of its DER equals the pin from pairing (RemoteWire.swift, top; prototype /tmp/ambo-mobile-proto/pin.swift).
//
// Finding the Mac: every way at once, the first to finish TLS with the right pin wins and the rest are cancelled:
// the address that worked last, the payload's addresses, and the Bonjour service of the payload's name (the Mac's
// addresses change with the network: home Wi-Fi, or the iPhone's hotspot in a power cut).
//
// Everything runs on the main queue, so the Network callbacks are main-actor work (MainActor.assumeIsolated), but the
// decoding of a text frame (a whole chat is a megabyte) and the big upload bytes, which Network writes off the main thread.
import CryptoKit
import Foundation
import Network

@MainActor
final class MacLink {
    enum Event {
        case ready(host: String?)
        case frame(Frame)
        case binary(Data)    // a chunk of the file the last `file` frame announced
        case closed
    }

    /// One handler for everything the link reports; set before `connect`.
    var onEvent: ((Event) -> Void)?

    private(set) var isReady = false
    private var connection: NWConnection?
    private var attempts: [NWConnection] = []
    private var browser: NWBrowser?
    private var generation = 0
    private var pongWaiting = false
    private var pingTimer: Timer?
    /// Binary frames handed to Network and not yet taken by it (an upload): a ping goes out behind them, so its pong
    /// cannot come before the last of them has left, and an upload longer than a ping's interval read as a lost Mac.
    private var binaryOut = 0
    /// When the oldest binary frame still being taken was handed over: past `uploadQuiet` the pings go again, so a Mac
    /// lost during an upload is still found. Moved on while bytes leave (watchUpload): a longer upload is not cut.
    private var binarySince: Date?
    private static let uploadQuiet: TimeInterval = 300
    /// The same for a file going in pieces: a megabyte nobody takes for so long means the Mac is gone.
    private static let pieceQuiet: TimeInterval = 40
    private var quiet = uploadQuiet

    /// How long all attempts together may take before the link says closed (the caller retries later).
    private static let attemptTimeout: TimeInterval = 8
    /// A ping every 15 s; no pong within the next ping means the Mac is gone (Wi-Fi off, Mac asleep), not just quiet.
    private static let pingInterval: TimeInterval = 15

    func connect(_ payload: PairingPayload, preferred: String?) {
        close()
        generation += 1
        let gen = generation
        var hosts: [String] = []
        if let p = preferred { hosts.append(p) }
        hosts += payload.hosts.filter { !hosts.contains($0) }
        // Only places on the person's own networks (PairingPayload.nearby): a pairing kept from before the check, or an
        // address that Bonjour resolved to a global one, is not dialled; Bonjour below still finds the Mac.
        for h in hosts where PairingPayload.nearby(h) {
            guard let url = Self.url(host: h, port: payload.port) else { continue }
            attempt(.url(url), pin: payload.pin, gen: gen)
        }
        let b = NWBrowser(for: .bonjour(type: RemoteWire.serviceType, domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connection == nil else { return }
                // The paired name first; when no service has it (the Mac renamed, or Bonjour renamed the service on a
                // conflict), every Ambo service: the pin decides which is this Mac, and the others fail at TLS.
                let named = results.contains { if case .service(let n, _, _, _) = $0.endpoint { n == payload.service } else { false } }
                for r in results {
                    if case .service(let name, _, _, _) = r.endpoint, name == payload.service || !named {
                        self.attempt(r.endpoint, pin: payload.pin, gen: gen)
                    }
                }
            }
        }
        b.start(queue: .main)
        browser = b
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.attemptTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connection == nil else { return }
                self.close()
                self.onEvent?(.closed)
            }
        }
    }

    func close() {
        generation += 1
        browser?.cancel()
        browser = nil
        for a in attempts { a.cancel() }
        attempts = []
        connection?.cancel()
        connection = nil
        isReady = false
        pingTimer?.invalidate()
        pingTimer = nil
        binaryOut = 0
        binarySince = nil
    }

    func send(_ frame: Frame) {
        guard let c = connection else { return }
        let md = NWProtocolWebSocket.Metadata(opcode: .text)
        c.send(content: frame.data(), contentContext: .init(identifier: "t", metadata: [md]), completion: .idempotent)
    }

    /// A binary frame: the bytes of the file the `upload` frame just before announced. `done` gets nil once Network has
    /// taken all of it.
    func sendBinary(_ data: Data, done: @escaping @MainActor (NWError?) -> Void) {
        guard let c = connection else { done(.posix(.ENOTCONN)); return }
        let md = NWProtocolWebSocket.Metadata(opcode: .binary)
        if binaryOut == 0 { binarySince = Date() }
        quiet = data.count > RemoteWire.fileChunk ? Self.uploadQuiet : Self.pieceQuiet
        binaryOut += 1
        c.send(content: data, contentContext: .init(identifier: "b", metadata: [md]), completion: .contentProcessed { [weak self] e in
            MainActor.assumeIsolated {
                // Only this connection's count: close() set it to 0 for the next one.
                if let self, self.connection === c {
                    self.binaryOut -= 1
                    if self.binaryOut == 0 { self.binarySince = nil }
                }
                done(e)
            }
        })
    }

    /// A ping behind everything sent so far; `done` once its pong came, so the Mac has received all of that. Never called
    /// when the link ends first.
    func confirm(_ done: @escaping @MainActor () -> Void) {
        guard let c = connection else { return }
        let md = NWProtocolWebSocket.Metadata(opcode: .ping)
        md.setPongHandler(.main) { [weak self] e in
            MainActor.assumeIsolated { if e == nil, let self, self.connection === c { done() } }
        }
        c.send(content: Data(), contentContext: .init(identifier: "c", metadata: [md]), completion: .idempotent)
    }

    // MARK: - Attempts

    private func attempt(_ endpoint: NWEndpoint, pin: String, gen: Int) {
        let c = NWConnection(to: endpoint, using: Self.parameters(pin: pin))
        attempts.append(c)
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { c.cancel(); return }
                switch state {
                case .ready:
                    guard self.generation == gen, self.connection == nil else { c.cancel(); return }
                    self.won(c)
                case .failed, .waiting:
                    // Refused, unreachable, the wrong pin: this way is out; the others go on.
                    if self.connection === c { self.dropped() } else { c.cancel(); self.attempts.removeAll { $0 === c } }
                case .cancelled:
                    if self.connection === c { self.dropped() }
                default: break
                }
            }
        }
        c.start(queue: .main)
    }

    private func won(_ c: NWConnection) {
        for a in attempts where a !== c { a.cancel() }
        attempts = []
        browser?.cancel()
        browser = nil
        connection = c
        isReady = true
        var host: String?
        if case .hostPort(let h, _)? = c.currentPath?.remoteEndpoint {
            switch h {
            case .ipv4(let a): host = "\(a)"
            case .ipv6(let a): host = "\(a)"
            case .name(let n, _): host = n
            @unknown default: host = nil
            }
            // A scoped IPv6 address («fe80::1%en0») is only good on this interface; keep it anyway, it is tried first
            // and simply fails elsewhere.
        }
        receive(c)
        startPings(c)
        onEvent?(.ready(host: host))
    }

    private func dropped() {
        guard connection != nil else { return }
        close()
        onEvent?(.closed)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, self.connection === c else { return }
                if error != nil { self.dropped(); return }
                let md = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                switch md?.opcode {
                case .text?:
                    // A whole chat is a megabyte of JSON, up to three times a second while the model works: decoded off the main
                    // thread, the next frame read only after it, so their order holds.
                    if let d = data {
                        Self.decoder.async {
                            let f = Frame.from(d)
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    guard self.connection === c else { return }
                                    if let f { self.onEvent?(.frame(f)) }
                                    if self.connection === c { self.receive(c) }
                                }
                            }
                        }
                        return
                    }
                case .binary?:
                    if let d = data { self.onEvent?(.binary(d)) }
                case .close?:
                    self.dropped()
                    return
                default:
                    break
                }
                // The handler above may have closed the link (an error before welcome).
                if self.connection === c { self.receive(c) }
            }
        }
    }

    private nonisolated static let decoder = DispatchQueue(label: "ambo.link.decode", qos: .userInitiated)

    /// An upload past `uploadQuiet` whose bytes still leave is no lost Mac: a long film went again from its beginning, without end.
    private var report: NWConnection.PendingDataTransferReport?
    private func watchUpload(_ c: NWConnection) {
        let last = report
        report = c.startDataTransferReport()
        last?.collect(queue: .main) { [weak self] r in
            MainActor.assumeIsolated {
                let path = r.aggregatePathReport
                guard let self, self.connection === c, self.binaryOut > 0, path.sentTransportByteCount > path.retransmittedTransportByteCount else { return }
                self.binarySince = Date()
            }
        }
    }

    private func startPings(_ c: NWConnection) {
        pongWaiting = false
        report = nil
        pingTimer = Timer.scheduledTimer(withTimeInterval: Self.pingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.connection === c else { return }
                if self.binaryOut > 0 { self.watchUpload(c) } else { self.report = nil }
                // An upload on its way: no ping now (it would wait behind the upload's bytes); the next tick after it.
                if self.binaryOut > 0, let since = self.binarySince, Date().timeIntervalSince(since) < self.quiet {
                    self.pongWaiting = false; return
                }
                if self.pongWaiting { self.dropped(); return }
                self.pongWaiting = true
                let md = NWProtocolWebSocket.Metadata(opcode: .ping)
                // Only this link's answer: a late pong of an old one cleared the wait of the next.
                md.setPongHandler(.main) { [weak self] e in
                    MainActor.assumeIsolated { if e == nil, let self, self.connection === c { self.pongWaiting = false } }
                }
                c.send(content: Data(), contentContext: .init(identifier: "p", metadata: [md]), completion: .idempotent)
            }
        }
    }

    // MARK: - Parameters

    private nonisolated static func url(host: String, port: UInt16) -> URL? {
        let h = host.contains(":") ? "[\(host)]" : host
        return URL(string: "wss://\(h):\(port)/ambo")
    }

    // nonisolated: the verify block runs on a Network queue, and a closure made inside a main-actor method traps there.
    private nonisolated static func parameters(pin: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_verify_block(sec, { _, trust, done in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(t) as? [SecCertificate], let leaf = chain.first else {
                done(false)
                return
            }
            let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            done(hash.map { String(format: "%02x", $0) }.joined() == pin)
        }, DispatchQueue.global(qos: .userInitiated))
        let p = NWParameters(tls: tls)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = RemoteWire.maxUpload + 1024 * 1024
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        // A Mac on the same Wi-Fi or hotspot only: never out over cellular to a stale address.
        p.prohibitedInterfaceTypes = [.cellular]
        return p
    }
}
