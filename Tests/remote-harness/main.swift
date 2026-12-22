// The phone's side of RemoteWire against a running Ambo (a TEST copy with the stand-in engine, in a test machine):
// pairing, the pin, tokens, the list, a new chat with a file, streaming that adds up to the stored answer, steering,
// Stop, two phones on one chat, reconnecting, revoking, a big chat's snapshot. Usage (Tests/remote-harness/run does it):
//   remote-harness PAYLOAD.json [BIG_CHAT_ID]   reads the pairing payload; prints PASS/FAIL lines, exit 1 on any FAIL.
// After the line «REVOKE NOW» it waits for a file named revoked beside the payload (the run script revokes then).
import CryptoKit
import Foundation
import ImageIO
import Network
import Security

final class Client: @unchecked Sendable {
    let conn: NWConnection
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var binaries: [Data] = []
    private var closed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var tlsFailed = false

    init(host: String, port: UInt16, pin: String) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, done in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { done(false); return }
            let got = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
            done(got == pin)
        }, DispatchQueue(label: "verify"))
        let p = NWParameters(tls: tls)
        let ws = NWProtocolWebSocket.Options()
        ws.maximumMessageSize = 300 * 1024 * 1024
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        conn = NWConnection(to: .url(URL(string: "wss://\(host):\(port)/ambo")!), using: p)
    }

    func connect() async -> Bool {
        await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            let once = Once()
            conn.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: once.run { k.resume(returning: true) }
                case .failed, .waiting, .cancelled:
                    self?.tlsFailed = true
                    once.run { k.resume(returning: false) }
                    self?.markClosed()
                default: break
                }
            }
            conn.start(queue: DispatchQueue(label: "c"))
            receive()
        }
    }

    private func markClosed() {
        lock.lock(); closed = true; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    private func receive() {
        conn.receiveMessage { [weak self] data, ctx, _, err in
            guard let self else { return }
            let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if err != nil || meta?.opcode == .close { self.markClosed(); return }
            if let data, meta?.opcode == .binary {
                self.lock.withLock { self.binaries.append(data) }
            } else if let data, let f = Frame.from(data) {
                self.lock.lock(); self.frames.append(f); let w = self.waiters; self.waiters = []; self.lock.unlock()
                w.forEach { $0.resume() }
            }
            self.receive()
        }
    }

    func send(_ f: Frame) {
        let m = NWProtocolWebSocket.Metadata(opcode: .text)
        conn.send(content: f.data(), contentContext: .init(identifier: "f", metadata: [m]), completion: .idempotent)
    }

    func sendBinary(_ d: Data) {
        let m = NWProtocolWebSocket.Metadata(opcode: .binary)
        conn.send(content: d, contentContext: .init(identifier: "b", metadata: [m]), completion: .idempotent)
    }

    /// The next frame that matches, taken off the queue with everything before it; nil after `timeout` or on close.
    func next(timeout: TimeInterval = 10, _ match: (Frame) -> Bool) async -> Frame? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            let (f, gone) = take(match)
            if let f { return f }
            if gone { return nil }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private func take(_ match: (Frame) -> Bool) -> (Frame?, Bool) {
        lock.withLock {
            if let i = frames.firstIndex(where: match) {
                let f = frames.remove(at: i); return (f, false)
            }
            return (nil, closed)
        }
    }

    /// Binary frames that came, taken off their queue, until `bytes` are in; nil after `timeout`. Also the sizes of the
    /// frames taken (each at most RemoteWire.fileChunk).
    func bytes(_ count: Int, timeout: TimeInterval = 30) async -> (Data, [Int])? {
        var out = Data(), sizes: [Int] = []
        let end = Date().addingTimeInterval(timeout)
        while out.count < count, Date() < end {
            // Only this file's frames: the next file's may already be queued behind them.
            let d: Data? = lock.withLock { binaries.isEmpty ? nil : binaries.removeFirst() }
            if let d { out.append(d); sizes.append(d.count) } else { try? await Task.sleep(for: .milliseconds(20)) }
        }
        return out.count == count ? (out, sizes) : nil
    }

    /// Asks for a chat's file as the phone does: the header (or the error), then its bytes.
    func fetch(chat: UUID, path: String, px: Int? = nil) async -> (Frame?, Data?, [Int]) {
        let req = UUID()
        var f = Frame(.fetch); f.chat = chat; f.path = path; f.px = px; f.req = req
        send(f)
        guard let h = await next(timeout: 30, { ($0.t == .file || $0.t == .error) && $0.req == req }) else { return (nil, nil, []) }
        guard h.t == .file, let size = h.size else { return (h, nil, []) }
        let got = await bytes(size)
        return (h, got?.0, got?.1 ?? [])
    }

    /// Every frame so far, taken off the queue.
    func drain() -> [Frame] { lock.withLock { let f = frames; frames = []; return f } }
    func close() { conn.cancel() }
}

final class Once: @unchecked Sendable {
    private let l = NSLock(); private var done = false
    func run(_ f: () -> Void) { l.lock(); let first = !done; done = true; l.unlock(); if first { f() } }
}

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0
let began = Date()
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    let t = String(format: "%5.1fs", Date().timeIntervalSince(began))
    if ok { passes += 1; print("PASS \(t) \(what) \(detail)") } else { failures += 1; print("FAIL \(t) \(what) \(detail)") }
    fflush(stdout)
}

/// Follows one chat's frames from the phone's side, as the app does: the last chat frame, plus deltas onto its
/// streaming text; returns when a chat or line frame says the turn is over (busy false) after it had run.
struct Follower {
    var messages: [RemoteMessage] = []
    var streaming: String?
    var sawBusy = false
    var lines: [String] = []
    var limits: String?
    var runs: [RemoteRun] = []
    var runFrames: [[RemoteRun]] = []
    mutating func apply(_ f: Frame) {
        switch f.t {
        case .chat:
            messages = f.messages ?? []; streaming = f.streaming
            runs = f.runs ?? []
            runFrames.append(runs)
            if f.busy == true { sawBusy = true }
            if let l = f.line { lines.append(l) }
            limits = f.limits
        case .delta: streaming = (streaming ?? "") + (f.text ?? "")
        case .line:
            if f.busy == true { sawBusy = true }
            if let l = f.line { lines.append(l) }
            limits = f.limits ?? limits
        default: break
        }
    }
}

/// `wasBusy`: the turn is known to be running already (Stop): its end is the first frame that says not busy, even with
/// no busy frame after the call (the frames after a Stop may say only that; the check waited 5 s for one).
func follow(_ c: Client, chat: UUID, timeout: TimeInterval = 60, wasBusy: Bool = false, stopAfter: ((Follower) -> Bool)? = nil) async -> (Follower, Bool) {
    var fw = Follower()
    fw.sawBusy = wasBusy
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        guard let f = await c.next(timeout: max(0.1, end.timeIntervalSinceNow), { [.chat, .delta, .line].contains($0.t) && $0.chat == chat }) else { break }
        fw.apply(f)
        if let s = stopAfter, s(fw) { return (fw, true) }
        if fw.sawBusy, f.busy == false, f.t != .delta { return (fw, true) }
    }
    return (fw, false)
}

let args = CommandLine.arguments
let payloadURL = URL(fileURLWithPath: args[1])
let dec = JSONDecoder(); dec.dateDecodingStrategy = .millisecondsSince1970
let payload = try! dec.decode(PairingPayload.self, from: Data(contentsOf: payloadURL))
let host = ProcessInfo.processInfo.environment["HOST_OVERRIDE"] ?? payload.hosts.first!
let bigChat = args.count > 2 ? UUID(uuidString: args[2]) : nil

func hello(_ c: Client, _ token: String) { var h = Frame(.hello); h.token = token; h.device = "harness"; h.v = RemoteWire.version; c.send(h) }

let start = Task {
    // 0. Where a pairing may point: the person's own networks only (PairingPayload.nearby); a link naming a server on the
    // internet is refused whole, and the Mac's own payload names no other place.
    let nearbyHosts = ["192.168.1.20", "10.0.0.5", "172.20.1.1", "169.254.3.4", "100.101.102.103", "fe80::1%en0",
                       "fd7a:115c:a1e0::1", "Janes-MacBook-Pro.local", "mac.tail1234.ts.net."]
    let farHosts = ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:4860::8888", "example.com", "evil.local.example.com", "127.0.0.1", ""]
    check(nearbyHosts.allSatisfy(PairingPayload.nearby), "pairing: private, link-local, Tailscale and .local or .ts.net hosts are nearby",
          "\(nearbyHosts.filter { !PairingPayload.nearby($0) })")
    check(!farHosts.contains(where: PairingPayload.nearby), "pairing: any other host is refused", "\(farHosts.filter(PairingPayload.nearby))")
    var far = payload
    far.hosts = ["192.168.1.20", "203.0.113.9"]
    check(far.link.flatMap(PairingPayload.init(link:)) == nil, "pairing: a link naming a server outside the network is refused")
    var near = payload
    near.hosts = ["192.168.1.20", "Mac.local"]
    check(near.link.flatMap(PairingPayload.init(link:)) == near, "pairing: a link naming only nearby hosts is read")
    check(payload.hosts.allSatisfy { PairingPayload.nearby($0) || $0 == "127.0.0.1" }, "pairing: the Mac's payload names only nearby hosts", "\(payload.hosts)")
    // A test copy's payload names 127.0.0.1 for the simulator: a real phone passes it over and still pairs (2026-12-21).
    var test = payload
    test.hosts = ["192.168.1.20", "127.0.0.1"]
    check(test.nearby && test.link.flatMap(PairingPayload.init(link:)) == test, "pairing: a test copy's payload with loopback is read")
    check(PairingPayload.loopback("127.0.0.1") && PairingPayload.loopback("::1") && !PairingPayload.loopback("192.168.1.20"),
          "pairing: loopback is told apart")

    // 1. A wrong pin: no TLS.
    let bad = Client(host: host, port: payload.port, pin: String(repeating: "0", count: 64))
    check(!(await bad.connect()), "a wrong certificate pin is refused")

    // 2. Unknown token, bad secret.
    let a = Client(host: host, port: payload.port, pin: payload.pin)
    check(await a.connect(), "TLS 1.3 with the pinned certificate")
    hello(a, "nonsense")
    let e1 = await a.next { $0.t == .error }
    check(e1 != nil, "an unknown token gets an error", "\(String(describing: e1))")
    try? await Task.sleep(for: .seconds(1))
    check(a.isClosed, "and the connection is closed")

    let b = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await b.connect()
    // nosemgrep (a deliberately wrong pairing secret, to test the refusal)
    var p = Frame(.pair); p.secret = "wrong"; p.device = "harness"; b.send(p)
    let e2 = await b.next { $0.t == .error }
    check(e2 != nil, "a wrong pairing secret gets an error")
    p.secret = payload.secret; b.send(p)
    guard let paired = await b.next({ $0.t == .paired }), let token = paired.token else { check(false, "pairing"); exit(1) }
    check(token.count == 64, "pairing gives a 32-byte token")
    b.send(p)
    let e3 = await b.next { $0.t == .error }
    check(e3 != nil, "a pairing secret works once")

    // 3. Hello: models and the list.
    hello(b, token)
    let w = await b.next { $0.t == .welcome }
    check((w?.models?.count ?? 0) > 0 && w?.model != nil, "welcome lists the Mac's models and its default", "\(String(describing: w?.models?.count))")
    // The picker's layout (Settings ▸ Models) and its models provider by provider, as the Mac's grouped picker has them.
    let order = (w?.models ?? []).map(\.provider)
    let runs = zip(order, order.dropFirst()).filter { $0 != $1 }.count + (order.isEmpty ? 0 : 1)
    check(w?.pickerLayout == "provider" && runs == Set(order).count, "welcome: picker layout and models grouped by provider",
          "\(w?.pickerLayout ?? "nil") \(order)")
    let list = await b.next { $0.t == .chats }
    check(list?.chats != nil, "the chat list comes after hello", "\(list?.chats?.count ?? -1)")
    // An older peer either way: a frame without the new fields decodes with them absent; a new frame decodes in a phone
    // that knows none of them (unknown keys are ignored), the message the mark rides on whole.
    let oldJSON = #"{"t":"chat","chat":"0F0F0F0F-1111-4222-8333-444455556666","messages":[{"id":"0F0F0F0F-1111-4222-8333-444455556667","role":"user","text":"hi","files":[],"date":0,"auto":false}]}"#
    let fromOld = Frame.from(Data(oldJSON.utf8))
    check(fromOld != nil && fromOld?.commands == nil && fromOld?.messages?.first?.compacted == nil,
          "an older Mac's chat frame decodes: no commands or mark")
    struct OldMessage: Codable { var id: UUID; var role: String; var text: String; var files: [String]; var date: Date; var auto: Bool }
    struct OldFrame: Codable { var t: String; var chat: UUID?; var messages: [OldMessage]? }
    var newer = Frame(.chat)
    newer.chat = UUID()
    newer.commands = [SlashEntry(kind: .command, name: "compact", detail: "Free up context", hint: "<instructions>")]
    newer.messages = [RemoteMessage(id: UUID(), role: "user", text: "/compact", files: [], quote: nil, date: Date(), auto: true, compacted: true)]
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .millisecondsSince1970
    let old = try? dec.decode(OldFrame.self, from: newer.data())
    check(old?.messages?.first?.text == "/compact", "a new chat frame decodes in an older phone, the mark's message whole")
    // «Not Delivered» under a message the agent has not had: optional, absent from an older Mac's frame, ignored by an older phone.
    check(fromOld?.messages?.first?.notDelivered == nil, "an older Mac's message has no «Not Delivered» mark")
    var marked = Frame(.chat)
    marked.chat = UUID()
    var undelivered = RemoteMessage(id: UUID(), role: "user", text: "stopped before it was read", files: [], quote: nil, date: Date(), auto: false)
    undelivered.notDelivered = true
    marked.messages = [undelivered]
    check(Frame.from(marked.data())?.messages?.first?.notDelivered == true, "the «Not Delivered» mark crosses the link")
    check((try? dec.decode(OldFrame.self, from: marked.data()))?.messages?.first?.text == "stopped before it was read",
          "a marked message decodes in an older phone, whole")

    // 4. A file, then a new chat with it.
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
    let upID = UUID()
    var u = Frame(.upload); u.upload = upID; u.name = "Photo.png"; u.size = png.count
    b.send(u); b.sendBinary(png)
    let up = await b.next { $0.t == .uploaded }
    check(up?.upload == upID && up?.name?.hasSuffix(".png") == true, "a file uploads", "\(String(describing: up))")
    let model = w?.models?.first { $0.provider == "claude" } ?? w!.models![0]
    var n = Frame(.new); n.model = model.id; n.effort = model.efforts.last; n.text = "Hello from the harness"; n.uploads = [upID]
    b.send(n)
    guard let created = await b.next({ $0.t == .created }), let chat = created.chat else { check(false, "new chat"); exit(1) }
    check(true, "a new chat is created")
    let (fw, ended) = await follow(b, chat: chat)
    check(ended && fw.sawBusy, "its turn runs and ends", "busy seen \(fw.sawBusy)")
    let user = fw.messages.first { $0.role == "user" }
    check(user?.text == "Hello from the harness" && user?.files.first?.hasSuffix(".png") == true, "his message carries the text and the file")
    let answer = fw.messages.last { $0.role == "assistant" }
    check(!(answer?.text ?? "").isEmpty, "an answer comes")
    check(fw.lines.contains { $0.hasPrefix("Working") || $0.hasPrefix("Writing") || $0.hasPrefix("Thinking") || $0.hasPrefix("Running") }, "the live line says what runs", "\(fw.lines.prefix(5))")
    check(fw.limits != nil, "the limits line comes", "\(String(describing: fw.limits))")

    // Streaming adds up: a fresh open gives the stored chat; what streamed equals it.
    var o = Frame(.open); o.chat = chat; b.send(o)
    let snap = await b.next { $0.t == .chat && $0.chat == chat }
    check(snap?.messages == fw.messages, "streamed text adds up to the stored chat", "\(snap?.messages?.count ?? -1) vs \(fw.messages.count)")
    let inList = await b.next { $0.t == .chats && ($0.chats ?? []).contains { $0.id == chat } }
    check(inList != nil, "the list gains the new chat")

    // 5. Steering: a second message while the first runs.
    var s1 = Frame(.send); s1.chat = chat; s1.text = "First of two"; b.send(s1)
    _ = await follow(b, chat: chat, timeout: 10) { $0.sawBusy }
    var s2 = Frame(.send); s2.chat = chat; s2.text = "Second, steering"; b.send(s2)
    let (fw2, ended2) = await follow(b, chat: chat)
    let texts = fw2.messages.filter { $0.role == "user" }.map(\.text)
    check(ended2 && texts.contains("First of two") && texts.contains("Second, steering"), "a message sent while it runs steers it", "\(texts.suffix(3))")

    // 6. Stop.
    var s3 = Frame(.send); s3.chat = chat; s3.text = "Run long"; b.send(s3)
    _ = await follow(b, chat: chat, timeout: 10) { $0.sawBusy }
    let t0 = Date()
    var st = Frame(.stop); st.chat = chat; b.send(st)
    let (_, stopped) = await follow(b, chat: chat, timeout: 5, wasBusy: true) { _ in false }
    check(stopped, "Stop ends the turn", String(format: "%.2fs", Date().timeIntervalSince(t0)))

    // 6b. A turn that answers a background notice with only «No response requested.» never shows.
    var q = Frame(.send); q.chat = chat; q.text = "QUIET-BG"; b.send(q)
    let (fq, endedQ) = await follow(b, chat: chat)
    try? await Task.sleep(for: .seconds(7))
    var oq = Frame(.open); oq.chat = chat; b.send(oq)
    let snapQ = await b.next { $0.t == .chat && $0.chat == chat }
    let quietShown = (snapQ?.messages ?? []).contains { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == "No response requested." }
    check(endedQ && snapQ != nil && !quietShown && snapQ?.messages == fq.messages, "a quiet reply to a background notice never shows",
          "\(snapQ?.messages?.count ?? -1) vs \(fq.messages.count)")
    let listQ = await b.next { $0.t == .chats && ($0.chats ?? []).contains { $0.id == chat } }
    let previewQ = listQ?.chats?.first { $0.id == chat }?.preview ?? ""
    check(!previewQ.contains("No response requested"), "nor becomes the chat's preview", previewQ)

    // 6c. Version 2: rename, pin, model and effort, both copies, search, usage, a failed upload, a quote on new.
    func listed(_ id: UUID, _ ok: @escaping (RemoteChat) -> Bool) async -> RemoteChat? {
        await b.next { $0.t == .chats && ($0.chats ?? []).contains { $0.id == id && ok($0) } }?.chats?.first { $0.id == id }
    }
    _ = b.drain()
    var rn = Frame(.rename); rn.chat = chat; rn.title = "Renamed by the harness"; b.send(rn)
    check(await listed(chat, { $0.title == "Renamed by the harness" }) != nil, "rename: the list has the new title")
    let titled = await b.next { $0.t == .chat && $0.chat == chat && $0.title == "Renamed by the harness" }
    check(titled?.title == "Renamed by the harness", "rename: the open chat's frame too", titled?.title ?? "nil")
    rn.title = "   "; b.send(rn)
    let eName = await b.next { $0.t == .error }
    check(eName?.chat == chat, "rename: an empty name is refused, naming the chat", eName?.text ?? "nil")
    var pn = Frame(.pin); pn.chat = chat; pn.on = true; b.send(pn)
    check(await listed(chat, { $0.pinned }) != nil, "pin: pinned in the list")
    let pinnedFrame = await b.next { $0.t == .chat && $0.chat == chat && $0.pinned == true }
    check(pinnedFrame != nil, "pin: the open chat's frame says pinned")
    var miss = Frame(.pin); miss.chat = UUID(); miss.on = true; b.send(miss)
    check(await b.next { $0.t == .error } != nil, "pin: an unknown chat gets an error")
    // A refused send names its request, so the phone puts the draft back.
    let sreq = UUID()
    var lost = Frame(.send); lost.chat = UUID(); lost.text = "into a chat that is gone"; lost.req = sreq; b.send(lost)
    check(await b.next { $0.t == .error && $0.req == sreq } != nil, "send: a refusal names the send's request")
    // Opening a chat that is gone says which, so the phone leaves its screen.
    let goneID = UUID(); var og = Frame(.open); og.chat = goneID; b.send(og)
    check(await b.next { $0.t == .error && $0.chat == goneID } != nil, "open: a chat that is gone is named")
    // A message asked for twice is answered twice and taken once; its id is on disk for the next start.
    let twice = UUID()
    var tw = Frame(.new); tw.model = model.id; tw.text = "Asked twice"; tw.req = twice
    b.send(tw)
    let first = await b.next { $0.t == .created && $0.req == twice }
    check(await b.next { $0.t == .sent && $0.req == twice } != nil, "new: confirmed, after `created`")
    b.send(tw)
    let second = await b.next { $0.t == .created && $0.req == twice }
    check(first?.chat != nil && first?.chat == second?.chat, "new: repeated, it names the same chat")
    check(await b.next { $0.t == .sent && $0.req == twice } != nil, "new: repeated, confirmed again")
    // Asked again with its file uploaded again (a phone that heard no `sent`): the Mac had it, and the second copy is not kept.
    let againID = UUID()
    var ua = Frame(.upload); ua.upload = againID; ua.name = "Again.png"; ua.size = png.count
    b.send(ua); b.sendBinary(png)
    let upAgain = await b.next { $0.t == .uploaded && $0.upload == againID }
    var tw2 = tw; tw2.uploads = [againID]
    b.send(tw2)
    check(await b.next { $0.t == .sent && $0.req == twice } != nil, "new: repeated with its file, confirmed")
    if let d = ProcessInfo.processInfo.environment["DIAG_DIR"], let name = upAgain?.name {
        let copy = (d as NSString).deletingLastPathComponent + "/pasted/" + name
        var gone = false
        for _ in 0..<20 where !gone { try? await Task.sleep(for: .milliseconds(100)); gone = !FileManager.default.fileExists(atPath: copy) }
        check(gone, "new: the file uploaded again for a message already taken is not kept", name)
    }
    if let d = ProcessInfo.processInfo.environment["DIAG_DIR"] {
        let kept = (try? String(contentsOfFile: (d as NSString).deletingLastPathComponent + "/remote/taken.json", encoding: .utf8)) ?? ""
        check(kept.contains(twice.uuidString), "the taken message's id is on disk")
    }
    let nreq = UUID()
    var nomodel = Frame(.new); nomodel.model = "no-such-model"; nomodel.text = "hi"; nomodel.req = nreq; b.send(nomodel)
    check(await b.next { $0.t == .error && $0.req == nreq } != nil, "new: a refusal names its request")
    pn.on = false; b.send(pn)
    check(await listed(chat, { !$0.pinned }) != nil, "unpin")

    let same = (w?.models ?? []).filter { $0.provider == model.provider && $0.id != model.id }
    if let other = same.first {
        _ = b.drain()
        var sm = Frame(.setModel); sm.chat = chat; sm.model = other.id; sm.effort = other.efforts.first; b.send(sm)
        let changed = await b.next { $0.t == .chat && $0.chat == chat && $0.model == other.id }
        check(changed != nil && changed?.modelName == other.name && changed?.provider == model.provider,
              "model: switched within the provider, its name and provider in the chat frame", "\(changed?.modelName ?? "nil") \(changed?.effort ?? "")")
        // The chat's provider's own «/» list rides on its frame (the stand-in reports Claude Code's shape), without what
        // Ambo leaves out.
        if model.provider == "claude" {
            let names = (changed?.commands ?? []).map(\.name)
            check(names.contains("compact") && names.contains("research") && !names.contains("model") && !names.contains("clear") && !names.contains("doctor"),
                  "chat frame: the provider's skills and commands for the «/» list", names.joined(separator: " "))
        }
        sm.model = model.id; sm.effort = model.efforts.last; b.send(sm)
        _ = await b.next { $0.t == .chat && $0.chat == chat && $0.model == model.id }
    } else {
        check(false, "model: the Mac offers a second model of the provider")
    }
    // Another provider in a chat with messages (the user's) is refused, idle or at work: a chat stays with the one it began with.
    if let foreign = (w?.models ?? []).first(where: { $0.provider != model.provider }) {
        var sm = Frame(.setModel); sm.chat = chat; sm.model = foreign.id; b.send(sm)
        let no = await b.next { $0.t == .error }
        check(no?.chat == chat, "model: another provider is refused in a chat that has begun", no?.text ?? "nil")
        var slow = Frame(.send); slow.chat = chat; slow.text = "LONG-TURN switch while busy"; b.send(slow)
        let busyLine = await b.next { ($0.t == .line || $0.t == .chat) && $0.chat == chat && $0.busy == true }
        check(busyLine?.switchable == false, "model: a running turn sends switchable false", "\(String(describing: busyLine?.switchable))")
        sm.model = foreign.id; b.send(sm)
        let e = await b.next { $0.t == .error }
        check(e?.chat == chat, "model: another provider is refused while a turn runs", e?.text ?? "nil")
        var st = Frame(.stop); st.chat = chat; b.send(st)
        _ = await b.next { ($0.t == .line || $0.t == .chat) && $0.chat == chat && $0.busy == false }
        // The stopped turn's last frames go before the next turn is followed.
        try? await Task.sleep(for: .seconds(1))
        _ = b.drain()
    }
    var badEffort = Frame(.setModel); badEffort.chat = chat; badEffort.effort = "turbo"; b.send(badEffort)
    check(await b.next { $0.t == .error }?.chat == chat, "effort: one the model lacks is refused")

    var ws = Frame(.send); ws.chat = chat; ws.text = "WORK-STEPS please"; b.send(ws)
    let (fws, endedWS) = await follow(b, chat: chat)
    check(endedWS && !fws.messages.contains { $0.text.contains("zebrafinch") }, "the messages never carry the thinking")
    // The work comes apart, as runs: the Mac's summary line and its steps, after the message they follow.
    let wsUser = fws.messages.last { $0.role == "user" && $0.text == "WORK-STEPS please" }
    let thought = fws.runs.first { $0.steps.contains { $0.thinking } }
    let ran = fws.runs.first { $0.steps.contains { $0.verb == "Ran" } }
    let interim = fws.messages.first { $0.id == ran?.after }
    check(thought?.after == wsUser?.id && thought?.summary.hasPrefix("Thought") == true && thought?.steps.first?.verb == "Thought"
          && thought?.steps.first?.input?.contains("zebrafinch") == true,
          "work: the thinking as a run after his message, the Mac's summary line", "\(String(describing: thought))")
    check(ran?.summary == "Ran 1 command" && ran?.steps.count == 1 && ran?.steps[0].detail == "ls zebrafinch"
          && ran?.steps[0].input == "ls zebrafinch" && ran?.steps[0].output == "zebrafinch.txt" && ran?.live == false
          && interim?.text.contains("Interim") == true,
          "work: the step as a run after the narration, with its input and output", "\(String(describing: ran))")
    check(fws.runFrames.contains { $0.contains { $0.live } }, "work: the run shows live while the turn runs",
          "\(fws.runFrames.count) chat frames")
    // An old phone ignores `runs`: a frame decodes without it, and its messages are what they were.
    if let snapRaw = try? JSONSerialization.jsonObject(with: Frame(.chat).data()) as? [String: Any] {
        check(snapRaw["runs"] == nil, "a frame without runs carries no runs key (optional on the wire)")
    }

    // 6d. Files: the user's attachment and the answer's picture are named on the message with size, version and proportions;
    // the phone fetches a preview or the file itself, in chunks; a path the chat does not show is refused; a file over
    // the limit is refused; a file changed on disk comes again with a new version.
    let wide: Data = {
        let w = 2400, h = 1200
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<40 {   // stripes, so the PNG is a few hundred KB and not a single colour
            ctx.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 5) / 5, blue: CGFloat(i % 3) / 3, alpha: 1))
            ctx.fill(CGRect(x: i * 60, y: 0, width: 60, height: h))
        }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }()
    let pid = UUID()
    var up2 = Frame(.upload); up2.upload = pid; up2.name = "Wide.png"; up2.size = wide.count
    b.send(up2); b.sendBinary(wide)
    _ = await b.next { $0.t == .uploaded && $0.upload == pid }
    var sp = Frame(.send); sp.chat = chat; sp.text = "SHOW-PICTURE"; sp.uploads = [pid]; b.send(sp)
    let (fp, endedP) = await follow(b, chat: chat)
    let mine = fp.messages.last { $0.role == "user" && $0.text == "SHOW-PICTURE" }
    let shown = fp.messages.last { $0.role == "assistant" && $0.text.contains("![") }
    let att = mine?.media?.first
    check(endedP && att != nil && att?.name.hasPrefix("Wide") == true && att?.size == wide.count && att?.stamp != nil
          && att?.width == 2400 && att?.height == 1200, "files: his attachment is named with size, version, proportions",
          "\(String(describing: att))")
    let pic = shown?.media?.first { $0.src != nil }
    check(pic?.path == att?.path && pic.map { shown!.text.contains($0.src!) } == true,
          "files: the answer's picture is named with its link as written", "\(String(describing: pic))")
    if let path = att?.path {
        let t0 = Date()
        let (h, d, sizes) = await b.fetch(chat: chat, path: path)
        check(h?.t == .file && d == wide && h?.size == wide.count && h?.stamp == att?.stamp
              && sizes.allSatisfy { $0 <= RemoteWire.fileChunk } && sizes.count == (wide.count + RemoteWire.fileChunk - 1) / RemoteWire.fileChunk,
              "files: the original comes whole, in chunks", String(format: "%d bytes in %d frames, %.0f ms", d?.count ?? -1, sizes.count, Date().timeIntervalSince(t0) * 1000))
        let (ph, pd, _) = await b.fetch(chat: chat, path: path, px: 640)
        var pw = 0, phh = 0
        if let pd, let src = CGImageSourceCreateWithData(pd as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            pw = props[kCGImagePropertyPixelWidth] as? Int ?? 0; phh = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        check(ph?.t == .file && pw == 640 && phh == 320 && (pd?.count ?? 0) < wide.count, "files: a preview at its proportions, smaller",
              "\(pw)×\(phh), \(pd?.count ?? -1) bytes")
        // Two at once: each comes whole, in the order asked.
        let req1 = UUID(), req2 = UUID()
        var f1 = Frame(.fetch); f1.chat = chat; f1.path = path; f1.req = req1; b.send(f1)
        var f2 = Frame(.fetch); f2.chat = chat; f2.path = path; f2.px = 320; f2.req = req2; b.send(f2)
        let h1 = await b.next { $0.t == .file && $0.req == req1 }
        let d1 = await b.bytes(h1?.size ?? -1)
        let h2 = await b.next { $0.t == .file && $0.req == req2 }
        let d2 = await b.bytes(h2?.size ?? -1)
        check(d1?.0 == wide && d2 != nil && (d2?.0.count ?? 0) < wide.count, "files: two requests do not interleave")
        // Changed on disk: the chat frame comes again with a new version (the run script appends to the file).
        _ = b.drain()
        print("TOUCH NOW \(path)"); fflush(stdout)
        // The run script reaches the machine over ssh, which under load takes seconds.
        let changed = await b.next(timeout: 60) { f in
            f.t == .chat && f.chat == chat && (f.messages ?? []).contains { $0.media?.first?.path == path && $0.media?.first?.stamp != att?.stamp }
        }
        check(changed != nil, "files: a file changed on disk comes again with a new version")
    } else { check(false, "files: no attachment to fetch") }
    for bad in ["/etc/hosts", "/private/etc/hosts", "\(NSHomeDirectory())/.ssh/id_ed25519", "../../etc/hosts", ""] {
        let (h, _, _) = await b.fetch(chat: chat, path: bad)
        check(h?.t == .error && h?.chat == chat, "files: a path the chat does not show is refused: \(bad)", h?.text ?? "nil")
    }
    // What an answer shows beyond pictures: a sound is named as one and comes; a file the Mac only names in a chip (no type
    // the system shows, as a key has none) is neither named to the phone nor served, though the answer's text holds its path.
    for (p, want) in [("/System/Library/Sounds/Ping.aiff", true), ("/etc/hosts", false)] {
        var sf = Frame(.send); sf.chat = chat; sf.text = "SHOW-PATH \(p)"; b.send(sf)
        let (ff, _) = await follow(b, chat: chat)
        let m = ff.messages.last { $0.role == "assistant" && $0.text.contains("](\(p))") }
        let named = m?.media?.first { $0.path == p }
        check(m != nil && (want ? named?.kind == "audio" && named?.src == p : named == nil), "files: \(p) in an answer is \(want ? "named as a sound" : "not offered")",
              "\(String(describing: named))")
        let (h, d, _) = await b.fetch(chat: chat, path: p)
        check(want ? h?.t == .file && d?.count == named?.size : h?.t == .error, "files: \(p) in an answer is \(want ? "served" : "refused")", h?.text ?? "")
    }
    let (other, _, _) = await b.fetch(chat: UUID(), path: att?.path ?? "/x")
    check(other?.t == .error, "files: an unknown chat is refused")
    // Over the limit (the test copy's AMBO_REMOTE_MAX_FILE, set by the run script to 3 MB).
    let bigFile = Data(count: 3_500_000)
    let bid = UUID()
    var ub2 = Frame(.upload); ub2.upload = bid; ub2.name = "Big.bin"; ub2.size = bigFile.count
    b.send(ub2); b.sendBinary(bigFile)
    _ = await b.next(timeout: 30) { $0.t == .uploaded && $0.upload == bid }
    var sb = Frame(.send); sb.chat = chat; sb.text = "a big file"; sb.uploads = [bid]; b.send(sb)
    let (fb2, _) = await follow(b, chat: chat)
    if let bp = fb2.messages.last(where: { $0.text == "a big file" })?.media?.first?.path {
        let (h, _, _) = await b.fetch(chat: chat, path: bp)
        check(h?.t == .error && h?.text?.contains("200 MB") == true, "files: over the limit is refused with a clear error", h?.text ?? "nil")
    } else { check(false, "files: the big file is named") }
    var cp = Frame(.copy); cp.chat = chat; cp.work = true; b.send(cp)
    let all = await b.next { $0.t == .copied && $0.work == true }?.text ?? ""
    check(all.hasPrefix("# Renamed by the harness") && all.contains("**Thinking**") && all.contains("zebrafinch")
          && all.contains("Interim: let me look") && all.contains("**Ran**") && all.contains("Done."),
          "Copy Chat with Steps: thinking, narration, steps and answers", "\(all.count) chars")
    cp.work = false; b.send(cp)
    let said = await b.next { $0.t == .copied && $0.work == false }?.text ?? ""
    check(said.contains("WORK-STEPS please") && said.contains("Done.") && said.contains("Hello from the harness")
          && !said.contains("zebrafinch") && !said.contains("Interim:") && !said.contains("**Ran**"),
          "Copy Chat: his messages and the final answers only", "\(said.count) chars")
    var cpBad = Frame(.copy); cpBad.chat = UUID(); b.send(cpBad)
    check(await b.next { $0.t == .error } != nil, "copy: an unknown chat gets an error")

    var sr = Frame(.search); sr.text = "zebra"; b.send(sr)
    sr.text = "ZEBRAFINCH"; b.send(sr)
    let f1 = await b.next { $0.t == .found }
    let f2 = await b.next { $0.t == .found }
    check(f1?.text == "zebra" && f2?.text == "ZEBRAFINCH", "search: each answer echoes its query, in order", "\(f1?.text ?? "nil"), \(f2?.text ?? "nil")")
    let hit = f2?.hits?.first { $0.id == chat }
    check(hit != nil && hit!.snippet.lowercased().contains("zebrafinch"), "search: the thinking found (as the Mac's sidebar), with a snippet", hit?.snippet ?? "nil")
    var srSaid = Frame(.search); srSaid.text = "another point"; b.send(srSaid)
    let f3 = await b.next { $0.t == .found && $0.text == "another point" }
    check(f3?.hits?.first { $0.id == chat }?.snippet.contains("another point") == true, "search: an answer's words, snippet around them",
          f3?.hits?.first?.snippet ?? "nil")
    var srNone = Frame(.search); srNone.text = "no such words anywhere 7781"; b.send(srNone)
    check(await b.next { $0.t == .found && $0.text == "no such words anywhere 7781" }?.hits == [], "search: nothing found is an empty list")

    let tu = Date()
    b.send(Frame(.usage))
    let lim = await b.next { $0.t == .limits }
    // EXPECT_CODEX=1: the copy runs with Codex signed in (AMBO_CODEX_BIN at the stand-in app-server): Codex comes third,
    // its pool as Codex names it, with the stand-in's 12 % / 41 %. Without it Codex is not shown at all.
    let codex = ProcessInfo.processInfo.environment["EXPECT_CODEX"] == "1"
    let providers = codex ? ["gemini", "claude", "codex"] : ["gemini", "claude"]
    check(lim?.usage?.map(\.provider) == providers && Date().timeIntervalSince(tu) < 2,
          "usage: every shown provider's limits at once", String(format: "%.2fs, %@, pools %@", Date().timeIntervalSince(tu),
                                                         "\(lim?.usage?.map(\.provider) ?? [])", "\(lim?.usage?.map(\.pools.count) ?? [])"))
    if codex {
        let first = lim?.usage?.last
        let cx = first?.pools.isEmpty == false ? first
            : await b.next(timeout: 10) { $0.t == .limits && $0.usage?.last?.pools.isEmpty == false }?.usage?.last
        check(cx?.name == "Codex" && cx?.pools.first?.name == "Codex" && cx?.pools.first?.fiveHour?.used == 12
              && cx?.pools.first?.week?.used == 41, "usage: Codex's limits as Codex reports them", "\(String(describing: cx))")
    }
    let spend = await b.next(timeout: 60) { $0.t == .spend }
    check(spend?.periods?.map(\.title) == ["24 Hours", "7 Days", "30 Days", "All Time"]
          && spend?.periods?.allSatisfy { $0.providers.map(\.provider) == ["gemini", "claude"] } == true,
          "usage: tokens and dollars per period and provider in a second frame", String(format: "%.1fs", Date().timeIntervalSince(tu)))

    let failID = UUID()
    var uf = Frame(.upload); uf.upload = failID; uf.name = "FAIL-photo.png"; uf.size = png.count
    b.send(uf); b.sendBinary(png)
    let ef = await b.next { $0.t == .error || ($0.t == .uploaded && $0.upload == failID) }
    check(ef?.t == .error && ef?.upload == failID, "a failed upload's error names the upload", ef?.text ?? "nil")
    let bigID = UUID()
    var ub = Frame(.upload); ub.upload = bigID; ub.name = "Huge.mov"; ub.size = RemoteWire.maxUpload + 1; b.send(ub)
    check(await b.next { $0.t == .error }?.upload == bigID, "too big: the error names the upload")

    var nq = Frame(.new); nq.model = model.id; nq.effort = model.efforts.last; nq.text = "About that"; nq.quote = "a quoted line"
    b.send(nq)
    if let cq = await b.next({ $0.t == .created })?.chat {
        var oq2 = Frame(.open); oq2.chat = cq; b.send(oq2)   // as the app does
        let (fq2, _) = await follow(b, chat: cq)
        check(fq2.messages.first { $0.role == "user" }?.quote == "a quoted line"
              && fq2.messages.contains { $0.role == "assistant" && $0.text.contains("You quoted: «a quoted line»") },
              "new: the quote goes with the first message")
    } else { check(false, "new with a quote") }
    // A Codex chat started from the phone (EXPECT_CODEX=1: the copy has Codex's stand-in signed in): the family id the
    // Mac lists, run on the model it resolves to.
    if ProcessInfo.processInfo.environment["EXPECT_CODEX"] == "1" {
        var nc = Frame(.new); nc.model = "gpt-sol"; nc.effort = "ultra"; nc.text = "Hello Codex from the phone"
        b.send(nc)
        if let cc = await b.next({ $0.t == .created })?.chat {
            var oc0 = Frame(.open); oc0.chat = cc; b.send(oc0)   // as the app does
            let (fcx, endedCX) = await follow(b, chat: cc)
            var oc = Frame(.open); oc.chat = cc; b.send(oc)
            let snapCX = await b.next { $0.t == .chat && $0.chat == cc }
            check(endedCX && snapCX?.provider == "codex" && snapCX?.model == "gpt-sol" && snapCX?.effort == "ultra",
                  "codex: a Codex chat started from the phone", "\(snapCX?.provider ?? "nil") \(snapCX?.model ?? "") \(snapCX?.effort ?? "")")
            check(fcx.messages.contains { $0.role == "assistant" && $0.text.contains("gpt-6.2-sol") }, "codex: its turn runs on the resolved model",
                  fcx.messages.last?.text ?? "nil")
        } else { check(false, "codex: new chat") }
    }
    var oBack = Frame(.open); oBack.chat = chat; b.send(oBack)
    _ = await b.next { $0.t == .chat && $0.chat == chat }

    // 7. Two phones on one chat.
    let c2 = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await c2.connect(); hello(c2, token)
    _ = await c2.next { $0.t == .chats }
    c2.send(o)
    _ = await c2.next { $0.t == .chat && $0.chat == chat }
    _ = b.drain()   // frames left from the quiet turn above
    var s4 = Frame(.send); s4.chat = chat; s4.text = "Both see this"; b.send(s4)
    async let x = follow(b, chat: chat)
    async let y = follow(c2, chat: chat)
    let (fb, fc) = await (x, y)
    check(fb.1 && fc.1 && fb.0.messages == fc.0.messages, "two phones on one chat see the same", "\(fb.0.messages.count) vs \(fc.0.messages.count)")
    c2.close()

    // 7b. Strangers that never say hello do not lock a phone out: the oldest gives its place.
    var silent: [Client] = []
    for _ in 0..<6 {
        let x = Client(host: host, port: payload.port, pin: payload.pin)
        _ = await x.connect()
        silent.append(x)
    }
    let late = Client(host: host, port: payload.port, pin: payload.pin)
    let lateUp = await late.connect()
    hello(late, token)
    let lateIn = await late.next { $0.t == .welcome } != nil
    check(lateUp && lateIn, "a phone gets in past six silent connections")
    late.close()
    for x in silent { x.close() }

    // 8. Reconnect with the token.
    b.close()
    let r = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await r.connect(); hello(r, token)
    let wb = await r.next { $0.t == .welcome }
    check(wb != nil, "a phone that comes back is let in with its token")

    // 8b. The phone's diagnostics: a `diag` frame is answered `diagged` (the phone forgets the lines only then), and with
    // DIAG_DIR (run-local: the copy's data/diag) the line is in the Mac's log as phone.<event>, naming the device.
    let mark = "harness-\(UUID().uuidString.prefix(8))"
    let ts = Date().formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .current))
    var dg = Frame(.diag); dg.req = UUID()
    dg.lines = ["{\"ts\":\"\(ts)\",\"event\":\"picture.loaded\",\"name\":\"\(mark)\",\"ms\":7}"]
    r.send(dg)
    let ack = await r.next { $0.t == .diagged }
    check(ack?.req == dg.req, "the phone's diagnostics are answered diagged", "\(String(describing: ack?.req))")
    if let dir = ProcessInfo.processInfo.environment["DIAG_DIR"] {
        var found = ""
        for _ in 0..<40 where found.isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            for n in names where n.hasSuffix(".jsonl") {
                let text = (try? String(contentsOfFile: dir + "/" + n, encoding: .utf8)) ?? ""
                if let l = text.split(separator: "\n").last(where: { $0.contains(mark) }) { found = String(l) }
            }
        }
        check(found.contains("\"event\":\"phone.picture.loaded\"") && found.contains("\"device\":\"harness\""),
              "and land in the Mac's log as phone.<event> with the device", found)
    }

    // 8c. A backlog's frame of the phone's diagnostics, as many lines as a frame may carry (5,000, stalls with their
    // stacks), is parsed off the Mac's main thread: a chat opened right after it is answered before the lines are written
    // and `diagged` goes; on the main thread the chat waited for all of them.
    let frameLine = "\"0x0000000100001234 Ambo + 1234\""
    let stack = Array(repeating: frameLine, count: 40).joined(separator: ",")
    var dgb = Frame(.diag); dgb.req = UUID()
    dgb.lines = (0..<5_000).map { "{\"ts\":\"\(ts)\",\"event\":\"stall\",\"i\":\($0),\"ms\":300,\"stack\":[\(stack)]}" }
    _ = r.drain()
    r.send(dgb)
    var od = Frame(.open); od.chat = chat
    let td = Date()
    r.send(od)
    var arrived: [Frame] = []
    var chatMs = -1.0
    let dEnd = Date().addingTimeInterval(60)
    while Date() < dEnd {
        let got = r.drain()
        if chatMs < 0, got.contains(where: { $0.t == .chat && $0.chat == chat }) { chatMs = Date().timeIntervalSince(td) * 1000 }
        arrived += got
        if arrived.contains(where: { $0.t == .diagged && $0.req == dgb.req }), chatMs >= 0 { break }
        try? await Task.sleep(for: .milliseconds(5))
    }
    let chatAt = arrived.firstIndex { $0.t == .chat && $0.chat == chat }
    let ackAt = arrived.firstIndex { $0.t == .diagged && $0.req == dgb.req }
    let ackMs = Date().timeIntervalSince(td) * 1000
    let chatFirst = (chatAt ?? Int.max) < (ackAt ?? Int.min)
    check(chatFirst, "a 5,000-line diagnostics frame does not hold the Mac's main thread",
          String(format: "chat after %.0f ms, diagged after %.0f ms, chat %@ diagged", chatMs, ackMs, chatFirst ? "before" : "not before"))

    // 9. A big chat's snapshot.
    if let big = bigChat {
        _ = r.drain()
        var ob = Frame(.open); ob.chat = big
        let t1 = Date()
        r.send(ob)
        let g = await r.next(timeout: 20) { $0.t == .chat && $0.chat == big }
        let ms = Date().timeIntervalSince(t1) * 1000
        let bytes = g.map { $0.data().count } ?? 0
        check(g != nil && ms < 1500, "a big chat opens", String(format: "%.0f ms, %d KB, %d messages", ms, bytes / 1024, g?.messages?.count ?? 0))
    }

    // 9c. The agents' debugging commands (RemoteWire.swift, `debug`). This connection said no `caps`, as a
    // phone of an older build: `ambo-cli tree --device` refuses cleanly and nothing is sent to it. A second connection of
    // the same device that says «debug» is asked instead, and its answers become the command's output and picture.
    func debugOut(_ name: String) async -> String {
        let f = payloadURL.deletingLastPathComponent().appendingPathComponent(name)
        let end = Date().addingTimeInterval(40)
        while !FileManager.default.fileExists(atPath: f.path), Date() < end { try? await Task.sleep(for: .milliseconds(200)) }
        return (try? String(contentsOf: f, encoding: .utf8)) ?? ""
    }
    _ = r.drain()
    print("DEBUG OLD NOW"); fflush(stdout)
    let oldPeer = await debugOut("debug-old")
    check(oldPeer.contains("older build") && !oldPeer.hasPrefix("0\n"), "an older phone is refused cleanly", oldPeer)
    check(r.drain().allSatisfy { $0.t != .debug }, "and is sent nothing it cannot read")
    let dc = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await dc.connect()
    var dh = Frame(.hello); dh.token = token; dh.device = "harness"; dh.v = RemoteWire.version; dh.caps = ["debug"]; dc.send(dh)
    _ = await dc.next { $0.t == .welcome }
    print("DEBUG NEW NOW"); fflush(stdout)
    let phonePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    for _ in 0..<2 {
        guard let q = await dc.next(timeout: 30, { $0.t == .debug }) else { check(false, "the Mac asks the phone that can answer"); break }
        var a = Frame(.debugged); a.req = q.req
        if q.text == "shot" { a.bytes = phonePng } else { a.text = "window 1: \"\" 375×667 key active\n  Heading \"Harness chat\" [0,0 375×44]\n" }
        dc.send(a)
    }
    let tree = await debugOut("debug-tree")
    check(tree.hasPrefix("0\n") && tree.contains("Heading \"Harness chat\""), "tree --device prints the phone's tree", tree)
    let shot = await debugOut("debug-shot")
    let shotFile = (try? Data(contentsOf: payloadURL.deletingLastPathComponent().appendingPathComponent("debug-shot.png"))) ?? Data()
    check(shot.hasPrefix("0\n") && shotFile == phonePng, "shot --device writes the phone's picture", shot)
    dc.close()

    // 9d. A message from a link with no chat open (the Share sheet): `sent` comes before its chat is pushed, the sheet
    // waited behind the whole chat for it.
    let sh = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await sh.connect(); hello(sh, token)
    _ = await sh.next { $0.t == .welcome }
    let shReq = UUID()
    var sm = Frame(.send); sm.chat = chat; sm.text = "From the Share sheet"; sm.req = shReq; sh.send(sm)
    let shFirst = await sh.next { ($0.t == .sent && $0.req == shReq) || ($0.t == .chat && $0.chat == chat) }
    check(shFirst?.t == .sent, "share: `sent` comes before the chat", "\(String(describing: shFirst?.t))")
    _ = await follow(sh, chat: chat)
    sh.close()

    // 9e. A message waiting in the Mac's queue, taken off from the phone; asked again (its link died before the answer) the words come again.
    print("QUEUE NOW"); fflush(stdout)
    let queueFlag = payloadURL.deletingLastPathComponent().appendingPathComponent("queue-on")
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: queueFlag.path) { try? await Task.sleep(for: .milliseconds(200)) }
    let qc = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await qc.connect(); hello(qc, token)
    _ = await qc.next { $0.t == .welcome }
    var qo = Frame(.open); qo.chat = chat; qc.send(qo)
    _ = await qc.next { $0.t == .chat && $0.chat == chat }
    var q1 = Frame(.send); q1.chat = chat; q1.text = "Runs first"; q1.req = UUID(); qc.send(q1)
    _ = await qc.next { $0.chat == chat && $0.busy == true }
    var q2 = Frame(.send); q2.chat = chat; q2.text = "Waits behind"; q2.req = UUID(); qc.send(q2)
    let held = await qc.next { $0.t == .chat && $0.chat == chat && $0.queued?.contains("Waits behind") == true }
    check(held?.queuedIds?.count == 1 && held?.queuedFiles == [0], "queue: a waiting message comes with its id", "\(String(describing: held?.queuedIds))")
    if let id = held?.queuedIds?.first {
        var u = Frame(.unqueue); u.chat = chat; u.req = id
        qc.send(u)
        check(await qc.next { $0.t == .unqueue && $0.req == id }?.text == "Waits behind", "queue: taken off, its words come back")
        qc.close()
        let qd = Client(host: host, port: payload.port, pin: payload.pin)
        _ = await qd.connect(); hello(qd, token)
        _ = await qd.next { $0.t == .welcome }
        qd.send(u)
        check(await qd.next { $0.t == .unqueue && $0.req == id }?.text == "Waits behind", "queue: asked again on another link, they come again")
        var never = Frame(.unqueue); never.chat = chat; never.req = UUID(); qd.send(never)
        let none = await qd.next { $0.t == .unqueue && $0.req == never.req }
        check(none != nil && none?.text == nil, "queue: one that is not there is answered without words")
        // One press of Stop said twice is one press.
        var st = Frame(.stop); st.chat = chat; st.req = UUID(); qd.send(st); qd.send(st)
        check(await qd.next(timeout: 2) { $0.t == .error } == nil, "a Stop said twice is heard once")
        qd.close()
    }
    print("QUEUE DONE"); fflush(stdout)

    // 10. Revoked. First an empty selector, which took the only device (the run script tries it and writes its exit code).
    print("REVOKE NOW \(token.prefix(8))"); fflush(stdout)
    let flag = payloadURL.deletingLastPathComponent().appendingPathComponent("revoked")
    while !FileManager.default.fileExists(atPath: flag.path) { try? await Task.sleep(for: .milliseconds(200)) }
    let emptyRevoke = (try? String(contentsOf: payloadURL.deletingLastPathComponent().appendingPathComponent("revoke-empty"), encoding: .utf8)) ?? ""
    check(!emptyRevoke.isEmpty && !emptyRevoke.hasPrefix("0"), "revoke: an empty selector takes no device off", emptyRevoke)
    try? await Task.sleep(for: .seconds(1))
    check(r.isClosed, "a revoked device is disconnected at once")
    let z = Client(host: host, port: payload.port, pin: payload.pin)
    _ = await z.connect(); hello(z, token)
    let ez = await z.next { $0.t == .error }
    check(ez != nil, "and its token no longer works")

    print("\(passes) passed, \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 900) { print("FAIL timeout"); exit(1) }
dispatchMain()
