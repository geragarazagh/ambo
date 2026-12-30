// Ambo on the iPhone and iPad reaches the chats here, over the local network only (home Wi-Fi or the
// iPhone's own hotspot in a power cut; no VPN, no relay, no push). The phone is a window onto
// this app, not a second app: it reads the chats, the models in the user's order and the live line from the chat controllers
// and sends through them, exactly as the Mac's own window does, so the two can never disagree.
//
// Wire (RemoteWire.swift): WebSocket over TLS 1.3 on port 47631, advertised by Bonjour as `_ambo._tcp`. The certificate
// is self-signed, made once with the system's /usr/bin/openssl (RSA: an EC key in a LibreSSL .p12 crashes
// SecPKCS12Import, measured) and kept in Store.root/remote; the phone pins its SHA-256, given at pairing.
// TLS 1.3 with a pre-shared key instead was measured to fail on Apple's stack (-9858), TLS 1.2 with one has no forward
// secrecy: hence the pinned certificate.
// Pairing: `ambo-cli devices pair` asks the running app for a one-time secret (10 minutes) and prints the payload; the
// phone trades the secret for its own token, of which only the SHA-256 is kept (devices.json). `ambo-cli devices
// revoke` takes a device off; its open connections close at once.
import AppKit
import CryptoKit
import Network
import SystemConfiguration
import Security

private enum Text {
    static let notPaired = "This device is not paired with Ambo on this Mac."
    // nosemgrep (interface text, not a secret)
    static let badSecret = "This pairing code is not valid any more. Make a new one on the Mac."
    static let oldVersion = "This version of Ambo does not match Ambo on the Mac. Update both."
    static let noChat = "That chat is not on the Mac any more."
    static let noModel = "That model is not offered on the Mac any more."
    static let notWorking = "Nothing is running in that chat."
    static let nothingToSend = "Nothing to send."
    static let readOnly = "This session is not one of Ambo’s chats: it can only be read."
    static let folderGone = "That folder is not on the Mac any more. Choose another."
        static let filesLost = "The files did not reach the Mac. Attach them again."
    static let uploadFailed = "The file could not be saved on the Mac."
    static let tooBig = "The file is too big."
    static let newChat = "New Chat"
    static let draftOnly = "This chat has no message yet."
    static let emptyName = "A name can’t be empty."
    static let otherProvider = "%@ can be chosen only in a new chat."
    static let noEffort = "%@ takes no such effort."
}

// MARK: identity

/// The Mac's TLS identity, made once and kept: a self-signed certificate the phone pins.
enum RemoteIdentity {
    static let dir = Store.root.appendingPathComponent("remote", isDirectory: true)
    private static let p12 = dir.appendingPathComponent("identity.p12")
    private static let pass = dir.appendingPathComponent("identity.pass")

    struct Loaded: @unchecked Sendable { let identity: SecIdentity; let pin: String }

    /// The kept identity, or a new one only when none was ever made. One that is there but does not read is tried
    /// again before it is given up, and then kept aside, not overwritten: a new identity unpairs every phone (they pin
    /// this certificate), so a passing read failure must not make one.
    static func load() -> Loaded? {
        if let l = read() { return l }
        let fm = FileManager.default
        if fm.fileExists(atPath: p12.path) {
            for _ in 0..<3 {
                Thread.sleep(forTimeInterval: 0.5)
                if let l = read() { return l }
            }
            Diag.log("remote.error", ["what": "identity unreadable, kept aside as identity.p12.bad; phones pair again"])
            let bad = dir.appendingPathComponent("identity.p12.bad")
            try? fm.removeItem(at: bad)
            try? fm.moveItem(at: p12, to: bad)
        }
        guard make() else { return nil }
        return read()
    }

    private static func read() -> Loaded? {
        guard let data = try? Data(contentsOf: p12), let pw = try? String(contentsOf: pass, encoding: .utf8) else { return nil }
        var items: CFArray?
        let opts = [kSecImportExportPassphrase as String: pw, kSecImportToMemoryOnly as String: true] as CFDictionary
        guard SecPKCS12Import(data as CFData, opts, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first, let any = first[kSecImportItemIdentity as String] else { return nil }
        let identity = any as! SecIdentity   // swiftlint:disable:this force_cast (CF type: the cast cannot fail)
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else { return nil }
        let der = SecCertificateCopyData(cert) as Data
        return Loaded(identity: identity, pin: SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined())
    }

    /// RSA 2048, ten years, CN Ambo; the .p12's passphrase is random and kept beside it, both readable by the user alone.
    private static func make() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = fm.temporaryDirectory.appendingPathComponent("ambo-identity-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        let key = tmp.appendingPathComponent("k.pem").path, crt = tmp.appendingPathComponent("c.pem").path
        let out = tmp.appendingPathComponent("i.p12").path
        let pw = UUID().uuidString + UUID().uuidString
        guard run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", crt, "-days", "3650",
                   "-subj", "/CN=Ambo"]),
              run(["pkcs12", "-export", "-inkey", key, "-in", crt, "-out", out, "-passout", "pass:" + pw]),
              let data = fm.contents(atPath: out) else { return false }
        do {
            try Data(pw.utf8).write(to: pass, options: .atomic)
            try data.write(to: p12, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pass.path)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12.path)
        } catch { return false }
        return true
    }

    private static func run(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

// MARK: devices

/// The phones and tablets paired with this Mac: a name, when, and the SHA-256 of the token each holds.
struct RemoteDevice: Codable, Sendable {
    var id: UUID
    var name: String
    var token: String        // SHA-256 of the token, hex
    var paired: Date
    var seen: Date?
    var named: Bool? = nil           // its name was given by a person or an agent, not taken from the model
}

@MainActor final class RemoteDevices {
    static let shared = RemoteDevices()
    private let file = RemoteIdentity.dir.appendingPathComponent("devices.json")
    private(set) var all: [RemoteDevice] = []
    /// One-time secrets handed out by `ambo-cli devices pair`, with when they stop working; kept in memory only.
    private var secrets: [String: Date] = [:]
    static let secretLife: TimeInterval = 600

    init() { all = Self.read(file) }

    nonisolated static func read(_ file: URL) -> [RemoteDevice] {
        guard let d = try? Data(contentsOf: file) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let all = try? dec.decode([RemoteDevice].self, from: d) { return all }
        // Unreadable: set aside, or the next save would erase every pairing. Under a name of its own: one set aside before
        // made the move fail, and the file stayed for that save.
        try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
        return []
    }

    nonisolated static var fileURL: URL { RemoteIdentity.dir.appendingPathComponent("devices.json") }

    private var again = false
    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: RemoteIdentity.dir, withIntermediateDirectories: true)
        guard let d = try? enc.encode(all) else { return }
        do { try d.write(to: file, options: .atomic) } catch {
            // A full disk: a phone taken off the list was back on it at the next launch. Tried until it is written.
            Diag.log("remote.error", ["what": "devices not saved", "why": error.localizedDescription])
            if !again {
                again = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in MainActor.assumeIsolated { self?.again = false; self?.save() } }
            }
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func hash(_ token: String) -> String { SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined() }

    static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }

    func newSecret() -> (String, Date) {
        let now = Date()
        secrets = secrets.filter { $0.value > now }
        let s = Self.random(), until = now.addingTimeInterval(Self.secretLife)
        secrets[s] = until
        return (s, until)
    }

    /// The secret is spent: a new device with a fresh token, or nil when the secret is unknown or old.
    func pair(secret: String, name: String) -> String? {
        guard let until = secrets.removeValue(forKey: secret), until > Date() else { return nil }
        let token = Self.random()
        all.append(RemoteDevice(id: UUID(), name: name.isEmpty ? "Device" : String(name.prefix(80)), token: Self.hash(token), paired: Date()))
        save()
        return token
    }

    func device(token: String) -> RemoteDevice? {
        let h = Self.hash(token)
        return all.first { $0.token == h }
    }

    func seen(_ id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].seen = Date()
        save()
    }

    /// Changes one device's record and writes the file.
    func update(_ id: UUID, _ change: (inout RemoteDevice) -> Void) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[i])
        save()
    }

    /// Takes one device off by its id, a start of it (four characters at least) or its name; returns its name, or nothing
    /// when the selector is empty or names more than one device: two phones of one name, or a short start, took them all,
    /// and an empty one took the only device.
    func revoke(_ sel: String) -> [String] {
        let s = sel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return [] }
        let exact = all.filter { $0.id.uuidString.lowercased() == s }
        let gone = !exact.isEmpty ? exact : all.filter { (s.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(s)) || $0.name.lowercased() == s }
        guard gone.count == 1 else { return [] }
        let ids = Set(gone.map(\.id))
        all.removeAll { ids.contains($0.id) }
        save()
        RemoteServer.shared.drop(devices: ids)
        // The last one gone: nothing listens on the network until the next is paired.
        // A minute later: until then it is told that it is not paired any more, or it looked for this Mac for ever.
        if all.isEmpty, !TestBuild.on { stopLater(60) }
        return gone.map(\.name)
    }
    private func stopLater(_ seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated {
                guard self.all.isEmpty else { return }
                // Not while a code made meanwhile may still be scanned: after it.
                if let code = self.secrets.values.max(), code > Date() { self.stopLater(code.timeIntervalSinceNow + 1) } else { RemoteServer.shared.stop() }
            }
        }
    }
}

// MARK: the listener

@MainActor final class RemoteServer {
    static let shared = RemoteServer()
    private var listener: NWListener?
    private(set) var identity: RemoteIdentity.Loaded?
    private var sessions: [ObjectIdentifier: RemoteSession] = [:]
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "ambo.remote")

    /// The Bonjour name: the Mac's name, so a phone that knows more than one Mac tells them apart; a test copy adds a
    /// mark of its data folder, so side-by-side copies never answer for each other.
    let serviceName: String = {
        let mac = RemoteServer.computerName
        guard TestBuild.on else { return "Ambo on " + mac }
        let dir = ProcessInfo.processInfo.environment["AMBO_DATA_DIR"] ?? ""
        let h = dir.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return "Ambo Test " + String(h % 1_000_000, radix: 36)
    }()

    /// The Mac's name as Sharing shows it, from the system's configuration store: `Host.current()` resolves names on the
    /// network, and its first call made macOS ask for the local network at launch (seen on a clean test machine).
    nonisolated static var computerName: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac" }

    /// Whether to listen from launch: once a phone or tablet is paired (a test copy given AMBO_REMOTE_PORT too). Before
    /// that the first Pair starts it, so macOS asks for the local network where it makes sense, not over the welcome
    /// sheet of a first launch (seen on a clean test machine).
    var wantedAtLaunch: Bool {
        !RemoteDevices.shared.all.isEmpty || TestBuild.env("AMBO_REMOTE_PORT") != nil
    }

    var listening: Bool { listener != nil }

    func start() {
        guard listener == nil, let id = RemoteIdentity.load() else {
            if listener == nil { Diag.log("remote.error", ["what": "no identity"]) }
            return
        }
        identity = id
        RemoteParts.sweep()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(id.identity)!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        let params = NWParameters(tls: tls, tcp: tcp)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = RemoteWire.maxUpload + 4096
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.includePeerToPeer = false
        // His own copy on its fixed port; a test copy on AMBO_REMOTE_PORT, else any free one.
        let env = TestBuild.env("AMBO_REMOTE_PORT").flatMap(UInt16.init)
        let wanted: NWEndpoint.Port = env.flatMap(NWEndpoint.Port.init(rawValue:)) ?? (TestBuild.on ? .any : NWEndpoint.Port(rawValue: RemoteWire.defaultPort)!)
        guard let l = try? NWListener(using: params, on: wanted) else {
            Diag.log("remote.error", ["what": "listen", "port": Int(wanted.rawValue)])
            return
        }
        l.service = NWListener.Service(name: serviceName, type: RemoteWire.serviceType)
        let me = ObjectIdentifier(l)
        l.stateUpdateHandler = { [weak l] state in
            let p = l?.port?.rawValue ?? 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // A listener stopped meanwhile says nothing: its port set again offered a QR code for a closed one.
                    guard let now = RemoteServer.shared.listener, ObjectIdentifier(now) == me else { return }
                    switch state {
                    case .ready:
                        RemoteServer.shared.port = p
                        Diag.log("remote.ready", ["port": Int(p)])
                    case .failed(let e):
                        Diag.log("remote.error", ["what": "\(e)"])
                        RemoteServer.shared.restart()
                    default: break
                    }
                }
            }
        }
        l.newConnectionHandler = { c in
            DispatchQueue.main.async { MainActor.assumeIsolated { RemoteServer.shared.accept(c) } }
        }
        listener = l
        l.start(queue: queue)
    }

    /// A listener that failed (the network went away under it) is made again a little later.
    private func restart() {
        listener?.cancel()
        listener = nil
        port = 0
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            MainActor.assumeIsolated { if RemoteServer.shared.generation == gen { RemoteServer.shared.start() } }
        }
    }
    /// Counts stop(): a restart planned before it does not listen again after the last device was revoked.
    private var generation = 0

    /// The port goes with the listener: kept, Pair saw a port and showed a QR code (and `devices pair` a payload) for a Mac
    /// that no longer listened, until Ambo was started again.
    func stop() {
        generation += 1
        listener?.cancel()
        listener = nil
        port = 0
        for s in sessions.values { s.close() }
        sessions = [:]
    }

    /// Connections that have not said who they are yet, at most: the WebSocket takes a message of up to an upload's size
    /// (200 MB) before anyone is known, so a host on the network opening many would hold that much each for 15 s
    /// A phone needs one; a few leave room for a reconnect racing the old connection.
    static let maxStrangers = 4

    /// When the places are full the oldest stranger is closed, not the newcomer: a host that kept opening connections
    /// would otherwise hold every place and lock the user's phone out, while a phone says hello
    /// within a moment of connecting and is a stranger for no longer than that. The newcomer's own host's oldest goes
    /// first: one host opening connection after connection closed the user's phone before its hello landed.
    private func accept(_ c: NWConnection) {
        let strangers = sessions.values.filter { $0.device == nil }
        let peer = RemoteSession.peer(of: c.endpoint)
        let own = strangers.filter { $0.peer == peer }
        if strangers.count >= Self.maxStrangers, let oldest = (own.isEmpty ? strangers : own).min(by: { $0.since < $1.since }) {
            Diag.log("remote.refused", ["why": "too many unpaired connections, the oldest closed"])
            oldest.close()
            sessions[ObjectIdentifier(oldest)] = nil
        }
        let s = RemoteSession(connection: c, queue: queue)
        sessions[ObjectIdentifier(s)] = s
        s.start()
    }

    func ended(_ s: RemoteSession) { sessions[ObjectIdentifier(s)] = nil }

    func drop(devices ids: Set<UUID>) {
        for s in sessions.values where s.device.map({ ids.contains($0) }) == true { s.close() }
    }

    var connectedDevices: Set<UUID> { Set(sessions.values.compactMap(\.device)) }

    /// The agents' debugging commands on a paired phone (`ambo-cli tree --device`, `shot --device`; RemoteWire.swift):
    /// the device by its name or id (or its first characters), asked over its link, its answer or the reason in words.
    func debug(device sel: String, _ what: String, done: @escaping @MainActor (Result<Frame, CLIError>) -> Void) {
        let s = sel.lowercased()
        let found = RemoteDevices.shared.all.filter { $0.name.lowercased() == s || $0.id.uuidString.lowercased().hasPrefix(s) }
        guard found.count == 1, let d = found.first else {
            let names = RemoteDevices.shared.all.map(\.name).joined(separator: ", ")
            done(.failure(CLIError(found.isEmpty ? "No paired device \(sel)\(names.isEmpty ? "" : " (paired: \(names))")." : "\(sel) names more than one device.")))
            return
        }
        let live = sessions.values.filter { $0.device == d.id }.sorted { $0.since > $1.since }   // the newest: an old link may be dead and not know it
        guard !live.isEmpty else {
            done(.failure(CLIError("\(d.name) is not connected: Ambo there is not open in front, or not on this network.")))
            return
        }
        // The phone's app keeps one link; a share extension's short one says no «debug».
        guard let link = live.first(where: { $0.caps.contains("debug") }) else {
            done(.failure(CLIError("Ambo on \(d.name) is an older build: it does not answer this. Update it.")))
            return
        }
        link.askDebug(what, seconds: 15) { f in
            MainActor.assumeIsolated {
                guard let f else { done(.failure(CLIError("\(d.name) did not answer within 15 s."))); return }
                if f.t == .error { done(.failure(CLIError("\(d.name): \(f.text ?? "error")."))); return }
                done(.success(f))
            }
        }
    }

    /// The Mac's IPv4 addresses on its own networks (Wi-Fi, cable, its hotspot's bridge), for the phone to try when
    /// Bonjour does not answer; loopback and Tailscale's 100.64/10 left out (local network only).
    nonisolated static func localAddresses() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let s = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let parts = s.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) { continue }
            if parts.first == 169 { continue }
            // A public address on the LAN (some campus networks) is one the phone refuses in a link: left out, Bonjour finds it.
            guard PairingPayload.nearby(s) else { continue }
            if !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// `ambo-cli devices pair`: a payload with a fresh one-time secret.
    func pairingPayload() -> PairingPayload? {
        guard let id = identity, listener != nil, port != 0 else { return nil }
        let (secret, until) = RemoteDevices.shared.newSecret()
        var hosts = Self.localAddresses()
        if TestBuild.on { hosts.append("127.0.0.1") }   // a test copy on this Mac, for the simulator
        return PairingPayload(mac: RemoteServer.computerName, service: serviceName, port: port, hosts: hosts,
                              pin: id.pin, secret: secret, expires: until)
    }
}

/// Said on the main actor, read by the queue that streams a file.
private final class StopFlag: @unchecked Sendable {   // the lock guards `value`
    private let lock = NSLock()
    private var value = false
    var on: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

// MARK: one connection

@MainActor final class RemoteSession: ChatObserver {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private(set) var device: UUID?
    /// When the connection came: the oldest stranger gives its place to a new one (RemoteServer.accept).
    let since = Date()
    /// The paired device's name, for the lines of its diagnostics this Mac keeps (`diag`).
    private var deviceName = ""
    /// What it is, for the model (WrittenOn).
    private var kind = "iPhone"
    private var open: ChatController?
    private var uploads: [UUID: String] = [:]
    private var pendingUpload: (id: UUID, name: String, size: Int)?
    private var tokens: [NSObjectProtocol] = []
    private var listScheduled = false
    /// The phone asked for the open chat's helpers (an older phone never does): they go with every change,
    /// and every two seconds while one runs.
    private var wantsHelpers = false
    private var helpersTimer: Timer?
    private var lastHelpers: (chat: UUID, list: [RemoteAgent])?
    private var chatScheduled = false
    private var lastLine: (String?, Bool, String?, [String], Bool, Int)?
    /// The open chat's messages marked «Not Delivered» in the frame sent last: a change sends the chat again.
    private var sentNotDelivered: Set<UUID> = []
    private var closed = false
    /// Files the phone asked for, sent one after another (their binary frames must not interleave).
    private var fetches: [Frame] = []
    private var fetching = false
    private var streaming: (req: UUID, flag: StopFlag)?
    /// A chat frame for a step's change waits a little longer than one for prose: a run of fast tool calls is one frame.
    private var workScheduled = false
    /// What the phone said in `hello` it answers beyond the version («debug»: the agents' commands, RemoteWire.swift).
    private(set) var caps: Set<String> = []
    /// The agents' requests sent to the phone, waiting for its `debugged` or `error`; nil to the waiter when the link ends.
    private var debugWaiters: [UUID: (Frame?) -> Void] = [:]

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
        peer = Self.peer(of: connection.endpoint)
    }

    /// The host at the other end, without its port.
    let peer: String
    nonisolated static func peer(of e: NWEndpoint) -> String {
        if case .hostPort(let h, _) = e { return "\(h)" }
        return "\(e)"
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.close() } }
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        // A connection that has not said who it is within 15 s is dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            MainActor.assumeIsolated { if let self, self.device == nil { self.close() } }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        open?.detach(self)
        open = nil
        FileWatch.shared.unwatch(self)
        fetches = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        helpersTimer?.invalidate()
        helpersTimer = nil
        let waiters = debugWaiters.values
        debugWaiters = [:]
        waiters.forEach { $0(nil) }
        discard(Array(uploads.keys))
        out.async { [connection] in connection.cancel() }   // after what was already said
        RemoteServer.shared.ended(self)
    }

    // MARK: in

    private func receive() {
        connection.receiveMessage { [weak self] data, context, _, error in
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            let opcode = meta?.opcode
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.closed else { return }
                    if error != nil || opcode == .close { self.close(); return }
                    // Before it has said who it is, a connection sends only `pair` or `hello`, well under a kilobyte; a
                    // larger frame is no phone of the user's, and decoding it here (up to an upload's 200 MB) held the main
                    // thread for seconds, again for each of maxStrangers connections.
                    if self.device == nil, let data, data.count > RemoteSession.maxStrangerFrame { self.close(); return }
                    if let data {
                        if opcode == .binary { self.received(file: data) } else if let f = Frame.from(data) { self.handle(f) }
                    } else if opcode == .binary { self.received(file: Data()) }   // an empty file: without its answer the phone's queue stood
                    self.receive()
                }
            }
        }
    }

    private func handle(_ f: Frame) {
        if device == nil {
            switch f.t {
            case .pair:
                guard let s = f.secret, let token = RemoteDevices.shared.pair(secret: s, name: f.device ?? "") else {
                    send(.error(Text.badSecret)); return
                }
                var r = Frame(.paired)
                r.token = token
                send(r)
            case .hello:
                guard f.v == RemoteWire.version else {
                    var e = Frame.error(Text.oldVersion)
                    e.v = RemoteWire.version   // says which refusal it is: the phone then names the update, not the pairing
                    send(e); closeSoon(); return
                }
                guard let t = f.token, let d = RemoteDevices.shared.device(token: t) else { send(.error(Text.notPaired)); closeSoon(); return }
                device = d.id
                deviceName = d.name
                // iOS gives an app the model for the name.
                kind = f.device?.contains("iPad") == true ? "iPad" : "iPhone"
                caps = Set(f.caps ?? [])
                RemoteDevices.shared.seen(d.id)
                RemoteParts.purge()
                Diag.log("remote.hello", ["device": d.name])
                welcome()
            default:
                send(.error(Text.notPaired))
                closeSoon()
            }
            return
        }
        // A session a search found is read and copied on the phone as on the Mac.
        if let id = f.chat, Store.shared.isSession(id), ![.open, .copy, .helpers, .fetch, .unread].contains(f.t) {
            send(.error(Text.readOnly, req: f.req))
            return
        }
        switch f.t {
        case .open:
            guard let id = f.chat else { send(.error(Text.noChat)); return }
            // Named, so the phone leaves the screen that waits for it.
            guard Store.shared.chat(id) != nil else {
                // A session open there while Ambo was started anew here: known again after the first look.
                guard !Store.shared.lookedAtSessions else { send(.error(Text.noChat, chat: id)); return }
                Task { @MainActor [weak self] in await Store.shared.freshSessions(); self?.handle(f) }
                return
            }
            show(id)
        case .helpers:
            wantsHelpers = true
            lastHelpers = nil   // the phone forgot them when it left the chat
            sendHelpers()
        case .send:
            if again(f) { return }
            guard let id = f.chat, Store.shared.chat(id) != nil else { send(.error(Text.noChat, chat: f.chat, req: f.req)); return }
            guard let files = arrived(f) else { return }
            let text = f.text ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { send(.error(Text.nothingToSend, req: f.req)); return }
            used(f.uploads)
            let at = beforeTaking()
            let dictated = device.map { Dictation.shared.moved(from: $0, to: id, in: text) } ?? false
            Chats.shared.controller(id).send(text: text, attachments: files, quote: f.quote?.isEmpty == true ? nil : f.quote, elsewhere: true, dictated: dictated, device: kind)
            took(f, chat: id, at: at)
            // Only when nothing is open: a message that waited goes out while the user reads another chat, and showing its chat
            // here stopped that one's live frames.
            showSent(id)
        case .new:
            if again(f) { return }
            guard let m = f.model.flatMap(Catalog.model) else { send(.error(Text.noModel, req: f.req)); return }
            guard let files = arrived(f) else { return }
            let text = f.text ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty else { send(.error(Text.nothingToSend, req: f.req)); return }
            let effort = Catalog.effort(f.effort ?? Catalog.lastUsed.effort, for: m)
            // Only a folder this Mac offered: the phone names no place of its own.
            if let p = f.folder, !WorkingFolder.choices().contains(where: { $0.path == p }) { send(.error(Text.folderGone, req: f.req)); return }
            let at = beforeTaking()
            let c = Store.shared.newDraft(model: m, effort: effort)
            if let p = f.folder, p != WorkingFolder.current { Chats.shared.controller(c.id).moveTo(folder: p) }
            used(f.uploads)
            Catalog.remember(model: m.id, effort: effort)
            if let device { _ = Dictation.shared.moved(from: device, to: c.id, in: text) }
            Chats.shared.controller(c.id).send(text: text, attachments: files, quote: f.quote?.isEmpty == true ? nil : f.quote, device: kind)
            // Before `sent`: the phone sends what was written after this message into the chat named here.
            var r = Frame(.created)
            r.chat = c.id
            r.req = f.req
            send(r)
            took(f, chat: c.id, at: at)
            showSent(c.id)
        case .stop:
            if let r = f.req {
                if Self.stops.contains(r) { return }
                Self.stops = Self.stops.suffix(50) + [r]
            }
            guard let id = f.chat, let ctl = Chats.shared.existing(id), ctl.busy else { send(.error(Text.notWorking)); return }
            ctl.stop()
        case .upload:
            guard let id = f.upload, let name = f.name, let size = f.size else { return }
            if f.index != nil, let device {
                guard (0...RemoteWire.maxInParts).contains(size) else { send(.error(Text.tooBig, upload: id)); return }
                coming = id
                RemoteParts.begin(id, name: name, size: size, device: device, by: self) { [weak self] in self?.tell(id, $0) }
                return
            }
            coming = nil
            guard size <= RemoteWire.maxUpload else { send(.error(Text.tooBig, upload: id)); return }
            pendingUpload = (id, name, size)
        case .uploadDrop:
            guard let id = f.upload else { return }
            if coming == id { coming = nil }
            RemoteParts.drop(id)
        case .fetchStop:
            guard let r = f.req else { return }
            fetches.removeAll { $0.req == r }
            if let s = streaming, s.req == r { s.flag.set() }
        case .takeBack:
            guard let r = f.req else { return }
            if let t = Self.taken.last(where: { $0.req == r }) {
                var c = Frame(.created)
                c.chat = t.chat
                c.req = r
                send(c)
                confirm(r)
            } else {
                Self.refused = Self.refused.suffix(200) + [r]
                takenBack(r)
            }
        case .rename:
            guard let c = saved(f) else { return }
            let name = (f.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { send(.error(Text.emptyName, chat: c.id)); return }
            Store.shared.update(c.id) { $0.title = name; $0.autoTitle = "" }
            if open?.id == c.id { scheduleChat() }
        case .pin:
            guard let c = saved(f) else { return }
            ChatOps.setPinned([c.id], f.on ?? true, in: nil)
            if open?.id == c.id { scheduleChat() }
        case .unread:
            guard let c = saved(f) else { return }
            Unread.shared.set([c.id], unread: f.on ?? true, in: nil)
        case .delete:
            // The phone's own question came first, if any; no second one here. Told twice (an older phone, a change not seen yet),
            // a chat in Recently Deleted stays there: only `erase` is for good.
            // The phone repeats what it cannot tell was received: a chat gone by now is what it asked for.
            guard let id = f.chat, Store.shared.chat(id) != nil else { return }
            Chats.shared.delete(id)
        case .recover:
            guard let id = f.chat, Store.shared.chat(id) != nil else { send(.error(Text.noChat)); return }
            Chats.shared.recover(id)
        case .erase:
            // Brought back on the Mac meanwhile, it is not the phone's to erase any more.
            guard let id = f.chat, Store.shared.chat(id) != nil else { return }
            guard Store.shared.deleted[id] != nil else { send(.error(Text.noChat)); return }
            Chats.shared.erase(id)
        case .setModel:
            guard let id = f.chat, let c = Store.shared.chat(id) else { send(.error(Text.noChat)); return }
            let ctl = Chats.shared.controller(id)
            // The phone shows its choice at once: refused, it is told what stands.
            defer { if open?.id == id { scheduleChat() } }
            if let mid = f.model, mid != c.model {
                guard let m = Catalog.model(mid) else { send(.error(Text.noModel, chat: id)); return }
                guard m.provider == c.provider || ctl.canSwitchProvider else {
                    send(.error(String(format: Text.otherProvider, m.name), chat: id)); return
                }
                ctl.setModel(m.id)
            }
            if let e = f.effort, let now = Store.shared.chat(id), e != now.effort {
                guard let m = Catalog.model(now.model, provider: now.provider), m.efforts.contains(e) else {
                    send(.error(String(format: Text.noEffort, Catalog.info(now.model, provider: now.provider).name), chat: id)); return
                }
                ctl.setEffort(e)
            }
        case .statusAction:
            guard let id = f.chat, Store.shared.chat(id) != nil else { send(.error(Text.noChat)); return }
            // By its words when the phone names them: the line may have changed between the user's look and tap (a
            // continue armed, a limit reset), and a place alone then pressed another action.
            let ctl = Chats.shared.controller(id)
            if let words = f.text {
                guard let i = ctl.statusActions.firstIndex(where: { $0.title == words && !$0.macOnly }) else { return }
                ctl.statusAction(i)
            } else {
                // Counted among those the phone was offered (line(_:)): Choose Folder… opens a panel on the Mac and is not one.
                let offered = ctl.statusActions.indices.filter { !ctl.statusActions[$0].macOnly }
                let i = f.index ?? 0
                if offered.indices.contains(i) { ctl.statusAction(offered[i]) }
            }
        case .sendNow:
            // Gone from the queue meanwhile, it is on its way already.
            if let id = f.chat, let q = f.req { Chats.shared.existing(id)?.sendQueuedNow(q) }
        case .restart:
            // The phone asked first when background tasks run (its own alert, as the Mac's sheet); the Mac restarts.
            guard let id = f.chat, let ctl = Chats.shared.existing(id), ctl.canRestart else { send(.error(Text.notWorking)); return }
            ctl.restartSession()
        case .copy:
            guard let id = f.chat, var c = Store.shared.chat(id) else { send(.error(Text.noChat)); return }
            if c.title.isEmpty { c.title = c.listTitle.isEmpty ? Text.newChat : c.listTitle }
            let work = f.work ?? true
            // Off the main thread: a long chat with its work is megabytes of Markdown.
            Task.detached(priority: .userInitiated) { [weak self] in
                let text = ChatMarkdown.markdown(c, work: work)
                await MainActor.run {
                    var r = Frame(.copied)
                    r.chat = id
                    r.work = work
                    r.text = text
                    self?.send(r)
                }
            }
        case .usage:
            sendUsage()
            // «limits»: the limits alone (a new chat's line), not the periods read from the CLIs' logs.
            // Asked for by New Chat: what it chooses from comes with them.
            if f.text != "limits" { sendSpend() } else { sendModels() }
        case .search:
            search(f.text ?? "")
        case .commands:
            wantsCommands = f.model.map { ($0, f.folder) }
            sendCommands()
        case .fetch:
            guard let req = f.req else { return }
            guard let id = f.chat, let c = Store.shared.chat(id) else { send(.error(Text.noChat, chat: f.chat, req: req)); return }
            // A link's target comes as the answer wrote it: «~/…», with a line after it.
            var f = f
            f.path = f.path.map { TranscriptPaths.file($0) }
            guard let path = f.path, RemoteFiles.allowed(c).contains(path) else {
                Diag.log("remote.fetch.refused", ["path": f.path ?? ""])
                send(.error(RemoteFiles.Text.notInChat, chat: id, req: req)); return
            }
            fetches.append(f)
            nextFetch()
        case .debugged, .error:
            // The phone's answer to an agent's request (`debug`); a phone sends no other error.
            if let r = f.req, let w = debugWaiters.removeValue(forKey: r) { w(f) }
        case .sound:
            guard let id = f.upload, let from = f.index, let d = f.bytes, let device else { return }
            Dictation.shared.farSound(id, from: from, d, scope: device) { [weak self] in self?.heard(id, $0) }
        case .soundEnd:
            guard let id = f.upload, let count = f.size, let device else { return }
            Dictation.shared.farEnd(id, count: count, added: f.added ?? [], scope: device) { [weak self] in self?.heard(id, $0) }
        case .soundDrop:
            if let id = f.upload { Dictation.shared.farDrop(id) }
        case .diag:
            // The phone's own log, kept here where agents read (Diag.swift, top); answered only once it is buffered for
            // the file, so a line is never forgotten by the phone before the Mac has it. At most `maxDiagLines` a frame:
            // the phone sends ~192 KB at a time, so more is not its uplink.
            guard let req = f.req else { return }
            // Off the main thread: every line is parsed and written out again, and a backlog's frame of a few thousand
            // held the Mac's window. The phone sends its next batch only after this answer, so the order holds.
            let lines = Array((f.lines ?? []).prefix(Self.maxDiagLines)), device = deviceName
            Task.detached(priority: .utility) { [weak self] in
                Diag.relay(lines, prefix: "phone.", device: device)
                await MainActor.run {
                    var r = Frame(.diagged)
                    r.req = req
                    self?.send(r)
                }
            }
        default:
            break
        }
    }

    /// The chat a list action names, with a message (a draft has none of these actions, as on the Mac); nil after an
    /// error is sent.
    /// An upload goes into one message: once sent, its id names nothing more (the map would grow with every file of a
    /// long connection).
    /// Messages taken lately, by the phone's id for each, with the chat they went to. Shared by every connection: a phone whose
    /// link died before the answer asks again on the next one, and the message must not go to the model twice. On disk once its
    /// chat is, since the phone may ask after Ambo was started again.
    /// `at`: when it was taken, before its chat changed (beforeTaking); nil in a file of a build before 2026-12-20.
    private struct Taken: Codable { var req: UUID; var chat: UUID; var saved = false; var at: Date? = nil }
    private static let takenFile = Store.root.appendingPathComponent("remote/taken.json")
    private static var taken: [Taken] = (try? Data(contentsOf: takenFile)).flatMap { try? JSONDecoder().decode([Taken].self, from: $0) } ?? []

    /// The phone's presses of Stop heard already: one repeated on a new link counted as the second press.
    private static var stops: [UUID] = []

    /// Messages the phone took back before they came: one still on its way over a dying link is not taken after that.
    private static var refused: [UUID] = []
    private func takenBack(_ r: UUID) {
        var f = Frame(.takenBack)
        f.req = r
        send(f)
    }

    /// The file coming in parts now: the binary frames are its.
    private var coming: UUID?
    private func tell(_ id: UUID, _ r: RemoteParts.Reply) {
        var f = Frame(.uploaded)
        f.upload = id
        switch r {
        case .whole: if coming == id { coming = nil }
        case .more(let from): f = Frame(.uploadMore); f.upload = id; f.index = from
        case .failed: if coming == id { coming = nil }; f = .error(Text.uploadFailed, upload: id)
        }
        send(f)
    }

    private func took(_ f: Frame, chat: UUID, at: Date) {
        guard let req = f.req else { return }
        Self.taken.append(Taken(req: req, chat: chat, at: at))
        if Self.taken.count > 500 { Self.taken.removeFirst(100) }
        confirm(req)
    }

    /// `sent`, once the message is in its chat's file: the phone lets its copy go at that word. A save that failed is told
    /// nothing; the phone asks again after 20 s, and the Store tries again by itself meanwhile.
    private func confirm(_ req: UUID) {
        Store.shared.flushAll()
        // The Store hears a save's outcome on the main queue, put there before flushAll returned: this comes after it.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard Store.shared.saveError == nil || Self.savedSince(req) else { Diag.log("remote.sent.held", ["req": req.uuidString]); return }
                if let i = Self.taken.firstIndex(where: { $0.req == req }), !Self.taken[i].saved {
                    Self.taken[i].saved = true
                    // Only what is saved: one taken but not in its file must be taken again after a restart.
                    if let d = try? JSONEncoder().encode(Self.taken.filter(\.saved)) { try? d.write(to: Self.takenFile, options: .atomic) }
                }
                var r = Frame(.sent)
                r.req = req
                self?.send(r)
            }
        }
    }

    /// The writes already on their way are done before a message goes into its chat, so any write of its chat's file that
    /// ends after the time returned holds the message (savedSince).
    private func beforeTaking() -> Date {
        Store.shared.flushAll()
        return Date()
    }

    /// The Store's save trouble is one for all chats: another chat's failed save held back `sent` for every message from the
    /// phone, which then asked again every 20 s with its files. Its own chat's file written since it was taken is enough.
    private static func savedSince(_ req: UUID) -> Bool {
        guard let t = taken.last(where: { $0.req == req }) else { return false }
        if t.saved { return true }
        guard let at = t.at else { return false }
        // Store.file(_:) names a chat's file so; it is private there.
        let url = Store.shared.dir.appendingPathComponent(t.chat.uuidString.lowercased() + ".json")
        guard let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return false }
        return m >= at
    }

    /// Put out of sight of the phone: the files of a request asked again (it had them already), or of a link that ended
    /// before its message came. Each was a copy in the pasted folder that nothing would ever name.
    private func discard(_ ids: [UUID]?) {
        let paths = (ids ?? []).compactMap { uploads.removeValue(forKey: $0) }
        guard !paths.isEmpty else { return }
        Self.writer.async { for p in paths { try? FileManager.default.removeItem(atPath: p) } }
    }

    /// The chat of a message just taken, pushed to a link that has none open (the app at its list, or the Share sheet),
    /// after `sent` and without reading it there: the Share sheet waited behind the whole chat for its `sent`, and the
    /// chat's unseen answer lost its unread mark though nobody had seen it.
    private func showSent(_ id: UUID) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if let self, !self.closed, self.open == nil { self.show(id, read: false) } }
        }
    }

    /// A request already taken: answered as the first time, nothing done.
    private func again(_ f: Frame) -> Bool {
        if let req = f.req, Self.refused.contains(req) { takenBack(req); return true }
        guard let req = f.req, let t = Self.taken.last(where: { $0.req == req }) else { return false }
        discard(f.uploads)
        for id in f.uploads ?? [] { RemoteParts.drop(id) }
        if f.t == .new {
            var c = Frame(.created)
            c.chat = t.chat
            c.req = req
            send(c)
        }
        confirm(req)
        return true
    }

    /// The message's files, all of them: an upload lives as long as its connection, so one made before a reconnect is gone, and
    /// the message went to the model without its photo. nil after an error is sent.
    private func arrived(_ f: Frame) -> [String]? {
        let ids = f.uploads ?? []
        // Those that came in parts get their place now, all or none: one missing, and the phone brings it.
        let inParts = ids.filter { uploads[$0] == nil }
        guard inParts.allSatisfy({ RemoteParts.has($0, of: device) }) else { send(.error(Text.filesLost, req: f.req)); return nil }
        for id in inParts { uploads[id] = RemoteParts.settle(id) }
        let files = ids.compactMap { uploads[$0] }
        guard files.count == ids.count else { send(.error(Text.filesLost, req: f.req)); return nil }
        return files
    }

    private func used(_ ids: [UUID]?) { for id in ids ?? [] { uploads[id] = nil } }

    private func saved(_ f: Frame) -> Chat? {
        guard let id = f.chat, let c = Store.shared.chat(id) else { send(.error(Text.noChat)); return nil }
        guard !c.messages.isEmpty else { send(.error(Text.draftOnly, chat: id)); return nil }
        return c
    }

    private static let maxDiagLines = 5_000
    /// The largest frame taken before `hello` (receive()): a `pair` or `hello` is a few hundred bytes.
    private static let maxStrangerFrame = 64 * 1024

    private func closeSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in MainActor.assumeIsolated { self?.close() } }
    }

    private func received(file data: Data) {
        if let id = coming { RemoteParts.take(data, for: id, from: self) { [weak self] in self?.tell(id, $0) }; return }
        guard let up = pendingUpload else { return }
        pendingUpload = nil
        guard data.count == up.size else { send(.error(Text.uploadFailed, upload: up.id)); return }
        // Written off the main thread (a 200 MB video would hold the Mac's window); names are taken one at a time on
        // the writer's serial queue, so two files of one name never meet.
        RemoteSession.writer.async { [weak self] in
            let path = RemoteSession.write(data, name: up.name)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let path else { self.send(.error(Text.uploadFailed, upload: up.id)); return }
                    self.uploads[up.id] = path
                    var r = Frame(.uploaded)
                    r.upload = up.id
                    r.name = (path as NSString).lastPathComponent
                    self.send(r)
                }
            }
        }
    }

    private nonisolated static let writer = DispatchQueue(label: "ambo.remote.uploads", qos: .userInitiated)
    /// Files read for the phone, a chunk at a time.
    private nonisolated static let reader = DispatchQueue(label: "ambo.remote.files", qos: .userInitiated)

    /// The next file asked for: its header frame (`file`: size, name, version), then its bytes; an `error` instead
    /// when it is gone, unreadable or too big, or when it was cut off on the way.
    private func nextFetch() {
        guard !fetching, !closed, !fetches.isEmpty else { return }
        let f = fetches.removeFirst()
        guard let req = f.req, let path = f.path else { nextFetch(); return }
        fetching = true
        let flag = StopFlag()
        streaming = (req, flag)
        let px = f.px, conn = connection, most = caps.contains("long") ? RemoteFiles.maxFile : min(RemoteFiles.maxFile, RemoteWire.maxUpload)
        RemoteSession.reader.async { [weak self] in
            let stamp = FileStamp.of(path)?.description
            let body = RemoteFiles.body(path: path, px: px, most: most)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.closed else { return }
                    let size: Int, name: String
                    switch body {
                    case .failed(let why):
                        self.send(.error(why, chat: f.chat, req: req))
                        self.fetching = false
                        self.nextFetch()
                        return
                    case .data(let d, let n): size = d.count; name = n
                    case .file(_, let s, let n): size = s; name = n
                    }
                    var h = Frame(.file)
                    h.req = req
                    h.chat = f.chat
                    h.path = path
                    h.name = name
                    h.size = size
                    h.stamp = stamp
                    self.send(h)
                    Diag.log("remote.fetch", ["path": path, "bytes": size, "px": px ?? 0])
                    // After its header, which leaves through the same queue.
                    self.out.async { [weak self] in
                        RemoteFiles.stream(body, on: conn, queue: RemoteSession.reader, stopped: { flag.on }) { [weak self] ok in
                            MainActor.assumeIsolated {
                                guard let self, !self.closed else { return }
                                if !ok, !flag.on { self.send(.error(RemoteFiles.Text.unreadable, chat: f.chat, req: req)) }
                                self.fetching = false
                                self.nextFetch()
                            }
                        }
                    }
                }
            }
        }
    }
    /// Phone searches, one at a time in arrival order (search(_:)).
    private nonisolated static let searcher = DispatchQueue(label: "ambo.remote.search", qos: .userInitiated)

    /// Into the composer's own folder for pasted files (~/.local/share/ambo/pasted), under the phone's name for the file;
    /// « 2», « 3» when taken. In a test copy a name starting «FAIL-» fails, for the phone's error path.
    nonisolated static func write(_ data: Data, name: String) -> String? {
        if TestBuild.on, name.hasPrefix("FAIL-") { return nil }
        // nosemgrep (a Mac has no iOS data protection classes; FileVault guards the disk)
        return place(name: name) { try data.write(to: $0, options: [.atomic]) }
    }
    nonisolated static func place(name: String, _ put: (URL) throws -> Void) -> String? {
        let dir = Store.root.appendingPathComponent("pasted", isDirectory: true)   // Intake.dir, read off the main actor
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var safe = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        if safe.isEmpty || safe.hasPrefix(".") { safe = "File" + safe }
        let stem = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        var url = dir.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        do { try put(url) } catch { return nil }
        return url.path
    }

    // MARK: out

    /// Asks the phone for an agent's debugging answer (`debug`, RemoteWire.swift); `done` gets its frame, or nil when it
    /// does not answer within `seconds` or the link ends.
    func askDebug(_ what: String, seconds: Double, done: @escaping (Frame?) -> Void) {
        let req = UUID()
        debugWaiters[req] = done
        var f = Frame(.debug)
        f.req = req
        f.text = what
        send(f)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated { self?.debugWaiters.removeValue(forKey: req)?(nil) }
        }
    }


    /// Frames are finished, encoded and handed over here, one after another, so they leave in the order they were sent. Off
    /// the main thread: a long chat's frame took it one to three and a half seconds (his log, 2026-12-23).
    private let out = DispatchQueue(label: "ambo.remote.out", qos: .userInitiated)

    /// `finish`: what of the frame is long to make, made on the way out.
    private func send(_ f: Frame, finish: (@Sendable (inout Frame) -> Void)? = nil, gone: (@MainActor @Sendable () -> Void)? = nil) {
        guard !closed else { return }
        let connection = connection
        out.async {
            var f = f
            finish?(&f)
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
            connection.send(content: f.data(), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in
                if let gone { DispatchQueue.main.async { MainActor.assumeIsolated { gone() } } }
            })
        }
    }

    private func heard(_ id: UUID, _ r: Dictation.FarReply) {
        var f = Frame(.heard)
        f.upload = id
        switch r {
        case .text(let t): f.text = t; f.on = true
        case .failed: f.text = ""; f.on = false
        case .more(let from): f = Frame(.soundMore); f.upload = id; f.index = from
        }
        send(f)
    }
    private func sendDictates() {
        guard caps.contains("dictation") else { return }
        var f = Frame(.dictates)
        f.on = Dictation.shared.isThere
        send(f)
    }

    /// What this Mac takes beyond the version (RemoteWire.swift, `caps`).
    private static let takes = ["parts", "takeBack"]

    private func welcome() {
        var w = Frame(.welcome)
        w.v = RemoteWire.version
        w.caps = Self.takes
        w.mac = RemoteServer.computerName
        w.models = models()
        w.pickerLayout = Catalog.prefs.layout.rawValue
        w.folders = WorkingFolder.choices().map { RemoteFolder(path: $0.path, name: $0.name) }
        let last = Catalog.lastUsed
        w.model = last.model.id
        w.effort = last.effort
        send(w)
        sendList()
        sendDictates()
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: Dictation.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendDictates() }
        })
        tokens.append(nc.addObserver(forName: Helpers.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendHelpers() }
        })
        let later: @Sendable (Notification) -> Void = { [weak self] n in
            MainActor.assumeIsolated { self?.scheduleList() }
        }
        tokens.append(nc.addObserver(forName: Store.didChange, object: nil, queue: .main, using: later))
        tokens.append(nc.addObserver(forName: ChatController.statusChanged, object: nil, queue: .main, using: later))
        // The days left in Recently Deleted.
        tokens.append(nc.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main, using: later))
        tokens.append(nc.addObserver(forName: KeepDeleted.changed, object: nil, queue: .main, using: later))
        tokens.append(nc.addObserver(forName: Catalog.lineupChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendModels() }
        })
        // A provider's «/» list changed: the open chat goes again with it.
        tokens.append(nc.addObserver(forName: SlashCatalog.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleChat(); self?.sendCommands() }
        })
        tokens.append(nc.addObserver(forName: UsageLimits.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sendLine()
                if self?.wantsUsage == true { self?.sendUsage() }
            }
        })
    }

    // MARK: usage, search

    /// Set once the phone asked for the usage detail: from then on its limits follow every change.
    private var wantsUsage = false

    /// Both providers' limits as the Mac's usage detail shows them (UsagePopover), and a fresh read asked for (each
    /// provider asks its CLI at most once a minute; the answer comes as another `limits`).
    private func sendUsage() {
        wantsUsage = true
        var f = Frame(.limits)
        f.usage = ProviderColors.shown.map { p in
            let l = UsageLimits.of(p).shown()
            func w(_ x: LimitWindow?) -> RemoteLimitWindow? {
                x.map { RemoteLimitWindow(used: $0.used, resets: $0.resets, length: $0.length, note: $0.note) }
            }
            return RemoteLimits(provider: p.rawValue, name: ProviderColors.name(p),
                                pools: (l?.pools ?? []).map {
                                    RemoteLimitPool(name: $0.name, models: $0.models, fiveHour: w($0.fiveHour), week: w($0.week),
                                                    fiveHourOff: $0.fiveHourOff, offNote: $0.offNote)
                                },
                                plan: l?.plan, notes: l?.notes)
        }
        send(f)
        for p in ProviderColors.shown { UsageLimits.of(p).refresh(ifOlderThan: 60) }
    }

    /// Tokens and dollars of each period and provider, from the CLIs' local logs (UsageHistory): seconds on a first
    /// read, so in a frame of its own after the limits.
    /// The periods at once with the prices known now, then again once the day's prices are read: the price pages are
    /// fetched from the network when a day old, and the phone waited for them (a fresh test machine, or the Mac
    /// without internet in a power cut: over 90 s with nothing shown; UI test testUsageSheet).
    private func sendSpend() {
        Task { [weak self] in
            await self?.sendSpendNow()
            await Prices.shared.refreshIfOld()
            await self?.sendSpendNow()
        }
    }

    private func sendSpendNow() async {
        let now = Date()
        do {
            let all = await UsageHistory.shared.summary(since: .distantPast, now: now)
            var periods: [RemotePeriod] = []
            for p in UsagePeriod.allCases {
                let since = p.start(now: now, first: all.first)
                let s = p == .all ? all : await UsageHistory.shared.summary(since: since, now: now)
                func tally(_ t: Tally) -> RemoteTally {
                    RemoteTally(tokens: t.total, cost: t.cost, priced: !(t.requests > 0 && t.requests == t.unpriced))
                }
                periods.append(RemotePeriod(title: p.title, since: since, providers: ProviderColors.counted.map { pr in
                    let slice = s.slice(pr)
                    return RemoteSpend(provider: pr.rawValue, name: ProviderColors.name(pr), total: tally(slice.total),
                                       models: slice.byModel.map { UsageModels.name($0.model) },
                                       byModel: slice.byModel.map { tally($0.tally) })
                }))
            }
            var f = Frame(.spend)
            f.periods = periods
            send(f)
        }
    }

    /// The whole text of every chat, as the Mac's sidebar searches it (Chat.matches: the title, a
    /// draft, every message's text, the model's thinking included, so both find the same chats); run off the main
    /// thread. The snippet comes from what the phone shows (the user's messages and the answers) when the words are there,
    /// else from the thinking.
    private func search(_ query: String, again: Bool = true) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Every past chat, from either list, as the Mac's own search (ChatPool).
        // What is known goes at once, and once more when the look at the sessions brought others. Before the first look an empty
        // answer waits for it: they may hold the words.
        let looked = Store.shared.lookedAtSessions, read = Store.shared.sessionsRead
        if again, !q.isEmpty {
            Task { @MainActor [weak self] in
                await Store.shared.freshSessions()
                if !looked || Store.shared.sessionsRead != read { self?.search(query, again: false) }
            }
        }
        let pool = Store.shared.pool
        // One serial queue, so answers leave in the order the queries came (two detached tasks raced: a phone typing
        // «zebra» then «ZEBRAFINCH» got the second answer first).
        RemoteSession.searcher.async { [weak self] in
            // Each kind by itself, or many chats would leave no room for the sessions.
            let parts: [(String?, [Chat])] = [(nil, pool.chats.filter { !$0.messages.isEmpty || $0.isKeptDraft }), ("deleted", pool.deleted), ("session", pool.sessions)]
            let hits: [RemoteHit] = q.isEmpty ? [] : parts.flatMap { place, chats in
                RemoteSearch.hits(q, in: chats).map { h in
                    var h = h
                    h.place = place
                    return h
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if hits.isEmpty, !q.isEmpty, again, !looked { return }
                    var f = Frame(.found)
                    f.text = query
                    f.hits = hits
                    self?.send(f)
                }
            }
        }
    }

    /// The picker's models in the picker's order (grouped: provider by provider, as the Mac's menu shows them).
    private func models() -> [RemoteModel] {
        let prefs = Catalog.prefs
        return Catalog.picker.map { RemoteModel(id: $0.id, name: $0.name, provider: $0.provider.rawValue, efforts: $0.efforts,
                                                fresh: prefs.isFresh($0.id) ? true : nil) }
    }

    private func sendModels() {
        var w = Frame(.welcome)
        w.v = RemoteWire.version
        w.caps = Self.takes
        w.mac = RemoteServer.computerName
        w.models = models()
        w.pickerLayout = Catalog.prefs.layout.rawValue
        w.folders = WorkingFolder.choices().map { RemoteFolder(path: $0.path, name: $0.name) }
        let last = Catalog.lastUsed
        w.model = last.model.id
        w.effort = last.effort
        send(w)
    }

    private func scheduleList() {
        guard !listScheduled else { return }
        listScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                self?.listScheduled = false
                self?.sendList()
            }
        }
    }

    private func sendList() {
        let s = CLIState.live
        var f = Frame(.chats)
        let keep = KeepDeleted.current
        let all = s.chats.filter { !$0.messages.isEmpty || $0.isKeptDraft }.map { c in
            RemoteChat(id: c.id, title: Commands.title(c), provider: c.provider.rawValue, model: c.model,
                       modelName: Catalog.info(c.model, provider: c.provider).name, effort: c.effort, updated: c.updated,
                       preview: Store.shared.preview(c), status: s.status[c.id], pinned: c.pinned, draft: c.isDraftWithText,
                       archived: false, deleted: c.isDeleted ? keep.left(c) ?? "" : nil, unread: c.isUnread)
        }
        let list = all.filter { $0.deleted == nil }, gone = all.filter { $0.deleted != nil }
        // The same list again is not sent: a change of the store that moved nothing the phone shows (a saved draft, a
        // context figure) would send it every chat once more.
        guard all != lastList || keep.note != lastKeep else { return }
        lastList = all
        lastKeep = keep.note
        f.chats = list
        f.deleted = gone
        f.keepNote = keep.note
        send(f)
    }
    private var lastList: [RemoteChat]?
    private var lastKeep = ""

    /// New Chat's «/» list on the phone: its model and folder, asked for by it.
    private var wantsCommands: (model: String, folder: String?)?
    private func sendCommands() {
        guard let w = wantsCommands, let m = Catalog.model(w.model), w.folder == nil || WorkingFolder.choices().contains(where: { $0.path == w.folder }) else { return }
        let folder = w.folder ?? WorkingFolder.current
        SlashCatalog.shared.ensure(m.provider, folder: folder)
        var f = Frame(.commands)
        f.model = w.model
        f.folder = w.folder
        f.commands = SlashCatalog.shared.entries(m.provider, folder: folder)
        send(f)
    }

    /// The open chat's helpers and background commands, as the Mac's list behind its live line shows them (HelperList).
    private func sendHelpers() {
        guard wantsHelpers, let ctl = open else { return }
        let id = ctl.id
        let items = Helpers.shared.items(of: id)
        let known = Set(items.map(\.file.agentId))
        var list = items.map { i in
            RemoteAgent(id: i.id, title: i.file.title,
                        via: [i.file.agentType, Helpers.modelName(i)].filter { !$0.isEmpty }.joined(separator: " · "),
                        modelName: "", running: i.running, now: Helpers.now(i), started: i.file.created,
                        ended: i.running ? nil : i.tail?.modified ?? i.file.created, plain: nil, indent: i.depth > 0 ? i.depth : nil)
        }
        for t in ctl.backgroundTasks where !known.contains(t.id) {
            let parent = t.parent.flatMap { p in items.first { $0.file.agentId == p } }
            list.append(RemoteAgent(id: Helpers.id(folder: "task", agentId: t.id), title: t.title, via: "", modelName: "",
                                    running: true, now: Helpers.kindWord(t.kind), started: t.since, ended: nil, plain: true,
                                    indent: parent.map { $0.depth + 1 }))
        }
        let running = list.contains(where: \.running)
        if running, helpersTimer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sendHelpers() } }
            RunLoop.main.add(t, forMode: .common)
            helpersTimer = t
        } else if !running {
            helpersTimer?.invalidate()
            helpersTimer = nil
        }
        if let last = lastHelpers, last.chat == id, last.list == list { return }
        lastHelpers = (id, list)
        var f = Frame(.helpers)
        f.chat = id
        f.agents = list
        send(f)
    }

    private func show(_ id: UUID, read: Bool = true) {
        if open?.id != id {
            open?.detach(self)
            open = Chats.shared.controller(id)
            open?.attach(self)
        }
        lastLine = nil
        // Scripted checks only (a test copy): AMBO_REMOTE_CHAT_DELAY holds the opened chat back that many seconds, as a
        // phone on Wi-Fi gets a large chat well after its screen is up (an empty feed).
        if TestBuild.on, let d = ProcessInfo.processInfo.environment["AMBO_REMOTE_CHAT_DELAY"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in MainActor.assumeIsolated { self?.sendChat() } }
        } else {
            sendChat()
        }
        sendHelpers()
        // Opened on the phone: the user reads it there, so it is read on the Mac too (Unread.swift). A turn that ends while
        // the phone shows the chat still marks it unread: the Mac cannot tell whether the phone's screen is on.
        if read { Unread.shared.readRemotely(id) }
    }

    private func scheduleChat() {
        guard !chatScheduled else { return }
        chatScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.chatScheduled = false
                self?.sendChat()
            }
        }
    }

    /// A chat frame is the whole chat, a megabyte for a long one, wanted up to three times a second: the next waits until the
    /// last has left, and then carries the newest state. On a slow link they piled up in memory, with no end for a phone
    /// gone without closing.
    private var chatInFlight = false, chatOwed = false

    private func chatGone() {
        chatInFlight = false
        if chatOwed { chatOwed = false; sendChat() }
    }

    private func sendChat() {
        guard !chatInFlight else { chatOwed = true; return }
        guard let ctl = open, let c = ctl.chat else { return }
        let snap = ctl.snapshot()
        var f = Frame(.chat)
        f.chat = c.id
        f.title = c.title.isEmpty ? Text.newChat : c.title
        f.model = c.model
        f.modelName = Catalog.info(c.model, provider: c.provider).name
        f.provider = c.provider.rawValue
        f.effort = c.effort
        f.pinned = c.pinned
        f.reads = Store.shared.isSession(c.id) ? true : nil
        let changes = ModelLine.changes(snap.closed)
        var shown: [RemoteMessage] = []
        let notDelivered = ctl.notDelivered
        sentNotDelivered = notDelivered
        for m in snap.closed {
            // The compaction mark rides on the message before it (an older phone, which ignores the field, shows nothing).
            if m.compacted != nil { if !shown.isEmpty { shown[shown.count - 1].compacted = true }; continue }
            guard var r = Self.message(m) else { continue }
            if let model = changes[m.id] { r.modelLine = Catalog.info(model, provider: c.provider).name }
            if m.role == .user, notDelivered.contains(m.id) { r.notDelivered = true }
            shown.append(r)
        }
        f.messages = shown
        f.commands = SlashCatalog.shared.entries(c.provider, folder: c.runFolder)
        // A file the chat shows that changes on disk is shown changed on the phone too: the frame goes again with its
        // new version, and the phone fetches it anew.
        let paths = Array(Set(snap.closed.filter { $0.kind == nil }.flatMap { RemoteFiles.references($0).map(\.path) }))
        FileWatch.shared.watch(paths, by: self) { [weak self] _ in self?.scheduleChat() }
        let waiting = ctl.queued.map { q in
            q.text.isEmpty ? q.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") : q.text
        }
        f.queued = waiting.isEmpty ? nil : waiting
        f.queuedIDs = waiting.isEmpty || !ctl.canSendNow ? nil : ctl.queued.map(\.id)
        f.streaming = snap.streaming
        let l = line(ctl)
        f.line = l.0
        f.busy = l.1
        f.limits = l.2
        f.actions = l.3.isEmpty ? nil : l.3
        f.switchable = l.4
        f.restartable = l.5 >= 0 ? true : nil
        f.tasks = l.5 > 0 ? l.5 : nil
        lastLine = l
        chatInFlight = true
        let closed = snap.closed, live = ctl.busy
        send(f, finish: { $0.runs = Self.runs(c, closed: closed, live: live) }, gone: { [weak self] in self?.chatGone() })
    }

    /// The phone shows it as a message.
    nonisolated static func isMessage(_ m: Message) -> Bool {
        guard m.kind == nil, !m.isQuietReply else { return false }
        return m.role != .assistant || m.text.contains { !$0.isWhitespace }
    }

    static func message(_ m: Message) -> RemoteMessage? {
        guard isMessage(m) else { return nil }
        return RemoteMessage(id: m.id, role: m.role.rawValue, text: m.text, files: m.attachments.map { ($0 as NSString).lastPathComponent },
                             quote: m.quote, date: m.date, auto: m.auto ?? false, media: RemoteFiles.media(m), worked: m.worked)
    }

    /// The chat's work, run by run, as the Mac's transcript draws it (TranscriptView.renderRun, WorkText.summary): each
    /// run of consecutive thinking and tool steps, after the shown message it follows.
    nonisolated static func runs(_ c: Chat, closed: [Message], live: Bool) -> [RemoteRun]? {
        var out: [RemoteRun] = []
        var after: UUID?
        var i = 0
        let all = c.messages
        func cut(_ t: String?) -> String? {
            guard let t, t.contains(where: { !$0.isWhitespace }) else { return nil }
            // Counted in bytes first: characters of every step of a long chat, each time one changed, took seconds.
            guard t.utf8.count > RemoteWire.stepText, let end = t.index(t.startIndex, offsetBy: RemoteWire.stepText, limitedBy: t.endIndex),
                  end < t.endIndex else { return t }
            return String(t[..<end]) + "\n… (\(t[end...].utf16.count) more characters)"
        }
        while i < closed.count {
            guard closed[i].kind != nil else {
                if isMessage(closed[i]) { after = closed[i].id }
                i += 1
                continue
            }
            var j = i
            while j < closed.count, closed[j].kind != nil { j += 1; if closed[j - 1].worked != nil { break } }   // a turn's end closes its run
            let items = Array(closed[i..<j])
            var seconds: [UUID: Double] = [:]
            for k in i..<j where all[k].kind == .thinking && k + 1 < all.count && all[k + 1].role != .user {
                seconds[all[k].id] = all[k + 1].date.timeIntervalSince(all[k].date)
            }
            let isLive = live && j == closed.count
            let run = WorkRun(items: items, thinkingSeconds: seconds, live: isLive, expanded: false, open: [])
            let steps = items.map { m -> RemoteStep in
                if m.kind == .tool, let t = m.tool {
                    return RemoteStep(id: m.id, thinking: false, symbol: t.symbol, verb: t.verb, detail: t.detail,
                                      failed: t.failed, input: cut(t.input), output: cut(t.output))
                }
                var verb = WorkText.thought, detail = ""
                if let s = seconds[m.id] { detail = "for " + WorkText.duration(s) }
                else if isLive, m.id == items.last?.id { verb = WorkText.thinking }
                let head = ToolSummary.oneLine(m.text.replacingOccurrences(of: "**", with: ""))
                if !head.isEmpty { detail = detail.isEmpty ? head : detail + "  " + head }
                return RemoteStep(id: m.id, thinking: true, symbol: "brain", verb: verb, detail: detail, failed: false,
                                  input: cut(m.text), output: nil)
            }
            out.append(RemoteRun(id: items[0].id, after: after, summary: WorkText.summary(run), live: isLive, steps: steps,
                                 worked: items.last?.worked))
            i = j
        }
        return out.isEmpty ? nil : out
    }

    /// A step began or changed: the chat goes again a moment later, once for a burst of steps.
    private func scheduleWork() {
        guard !workScheduled else { return }
        workScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                self?.workScheduled = false
                self?.scheduleChat()
            }
        }
    }

    /// The live line as the transcript's foot shows it, without its markers for a click or an action word.
    private func line(_ ctl: ChatController) -> (String?, Bool, String?, [String], Bool, Int) {
        var text = ctl.statusLine
        if var t = text {
            if t.hasPrefix("\u{2}") { t.removeFirst() }
            text = t.components(separatedBy: "\u{1}")[0]
        }
        let c = ctl.chat
        let provider = c?.provider ?? .claude
        let name = c.map { Catalog.info($0.model, provider: $0.provider).name }
        let limits = [ctl.tokensLine, UsageLimits.of(provider).line(model: name)].filter { !$0.isEmpty }.joined(separator: " · ")
        return (text, ctl.busy, limits.isEmpty ? nil : limits, ctl.statusActions.filter { !$0.macOnly }.map(\.title), ctl.canSwitchProvider,
                // Restart Session: -1 when it does not apply, else the background tasks it would end.
                ctl.canRestart ? ctl.backgroundTasks.count : -1)
    }

    private func sendLine() {
        guard let ctl = open, !chatScheduled, !chatOwed else { return }
        let l = line(ctl)
        if let last = lastLine, last == l { return }
        lastLine = l
        var f = Frame(.line)
        f.chat = ctl.id
        f.line = l.0
        f.busy = l.1
        f.limits = l.2
        f.actions = l.3.isEmpty ? nil : l.3
        f.switchable = l.4
        f.restartable = l.5 >= 0 ? true : nil
        f.tasks = l.5 > 0 ? l.5 : nil
        send(f)
    }

    // MARK: ChatObserver

    func chatAppendedUser(_ m: Message) { scheduleChat() }
    func chatBeganAssistant(_ m: Message) { scheduleChat() }
    func chatAppendedAssistant(_ delta: String) {
        guard !chatScheduled, !chatOwed, let ctl = open else { return }   // a whole chat on its way carries this delta too
        var f = Frame(.delta)
        f.chat = ctl.id
        f.text = delta
        send(f)
    }
    func chatEndedAssistant() { scheduleChat() }
    func chatAppendedWork(_ m: Message) { scheduleWork() }
    func chatUpdatedWork(_ m: Message) { scheduleWork() }
    func chatRemovedWork(_ id: UUID) { scheduleChat() }
    func chatEndedTurn(worked: Double?) { scheduleChat() }
    func chatStatusChanged() {
        sendLine()
        sendHelpers()
        // The mark under a message the agent has not had comes and goes with the turn, not with a message of its own.
        if let ctl = open, ctl.notDelivered != sentNotDelivered { scheduleChat() }
    }
    func chatModelChanged() { scheduleChat() }
    func chatQueueChanged() { scheduleChat() }
}

/// Search for the phone: which chats hold the words and a line around them.
enum RemoteSearch {
    static let limit = 300

    static func hits(_ q: String, in chats: [Chat]) -> [RemoteHit] {
        var out: [RemoteHit] = []
        for c in chats {
            guard let h = c.hit(q) else { continue }
            out.append(RemoteHit(id: c.id, title: c.listTitle.isEmpty ? "New Chat" : c.listTitle, snippet: snippet(q, h) ?? c.preview, archived: false,
                                 updated: c.updated, message: h.message))
            if out.count >= limit { break }
        }
        return out
    }

    static func snippet(_ q: String, _ h: ChatSearch.Hit) -> String? {
        guard let text = h.text else { return nil }
        guard !h.file, let r = SearchWords(q).best(in: text) else { return text }
        return around(r, in: text)
    }

    /// About 40 characters before the match and 120 after, on one line, cut at words, «…» where cut; the Markdown's marks
    /// taken off as the list's previews take them (PlainText), unless that loses the match (words inside code).
    static func around(_ r: Range<String.Index>, in text: String) -> String {
        var start = text.index(r.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(r.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
        if start > text.startIndex, let sp = text[start..<r.lowerBound].firstIndex(where: \.isWhitespace) { start = text.index(after: sp) }
        if end < text.endIndex, let sp = text[r.upperBound..<end].lastIndex(where: \.isWhitespace) { end = sp }
        let raw = String(text[start..<end])
        let plain = PlainText.from(markdown: raw, limit: 400)
        let q = String(text[r])
        let body = plain.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil ? plain
            : raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
    }
}
