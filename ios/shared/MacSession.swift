// One conversation with the Mac over a MacLink: pairing once (`pair` → `paired`, the token kept), `hello` on every
// connection (→ `welcome`, `chats`), and uploads (`upload`, the bytes, → `uploaded`). The app and the Share extension
// both talk through it; what to do with the chats is theirs.
import Foundation
import UIKit

@MainActor
final class MacSession {
    enum Phase: Equatable {
        case idle          // not connected (never a guessed cause)
        case connecting
        case live          // `welcome` came
    }

    struct Failure: LocalizedError {
        var text: String
        var errorDescription: String? { text }
    }

    private enum Text {
        static let notConnected = "Not Connected"
        static let tooBig = "The file is larger than 200 MB."
        static let noFile = "The Mac did not send the file."
        static let unreadable = "The file can’t be read."
        static let notKept = "The pairing could not be saved on this device. Make a new code in Ambo on your Mac and pair again."
    }

    var onFrame: ((Frame) -> Void)?
    /// What this side answers beyond the version, said in `hello` (RemoteWire.swift, `caps`): the app sets «debug»; the
    /// share extension, which answers nothing, leaves it empty.
    var caps: [String]?
    var onPhase: ((Phase) -> Void)?

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onPhase?(phase) } }
    }
    private let link = MacLink()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    /// Files asked for (`fetch`), by request; the Mac sends them one after another.
    private var fetches: [UUID: CheckedContinuation<Fetched, Error>] = [:]
    /// The file coming in now: its header said how many bytes follow; they are written to `url` as they arrive.
    private var incoming: (req: UUID, url: URL, handle: FileHandle, left: Int, stamp: String?)?

    /// A file from the Mac, written to a file of its own here.
    struct Fetched: Sendable {
        var url: URL
        var name: String
        var stamp: String?
    }
    private var liveWaiters: [CheckedContinuation<Bool, Never>] = []
    /// The secret of a pairing whose token could not be kept (Text.notKept).
    private var spentSecret: String?
    /// Counts connect(): a wait's deadline ends only the attempt it was set for.
    private var attempt = 0

    init() {
        link.onEvent = { [weak self] e in self?.handle(e) }
    }

    /// Connects (again) with the stored pairing; nothing when the phone is not paired.
    func connect() {
        guard let p = Vault.payload else { phase = .idle; return }
        // A code whose secret the Mac spent on a token the Keychain then refused: asked again, the Mac could only say the
        // code is not valid, over the true reason, which stands until a new code is paired.
        guard Vault.token != nil || p.secret != spentSecret else { phase = .idle; return }
        phase = .connecting
        attempt += 1
        link.connect(p, preferred: Vault.lastHost)
        // A Mac that took the connection and never says `welcome` (its app hung) kept «Connecting…» for ever: begun anew.
        let mine = attempt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.attempt == mine, self.phase == .connecting else { return }
            self.disconnect()
        }
    }

    func disconnect() {
        link.close()
        lost()
    }

    func send(_ f: Frame) {
        guard phase == .live else { return }
        link.send(f)
    }

    /// `done` once the Mac has received everything sent so far (MacLink.confirm).
    func confirm(_ done: @escaping @MainActor () -> Void) {
        guard phase == .live else { return }
        link.confirm(done)
    }

    /// Waits until `welcome`, or until the attempt fails; true when live.
    func waitLive() async -> Bool {
        if phase == .live { return true }
        if phase == .idle { connect() }
        if phase == .idle { return false }
        // MacLink's 8 s bound ends only the attempts before a connection: a link that connected and never got
        // `welcome` (the Mac answers a pairing code that expired or another phone used with an error, and keeps the
        // link) waited for ever, and the Share sheet with it.
        let mine = attempt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.attempt == mine, self.phase == .connecting else { return }
            self.disconnect()
        }
        return await withCheckedContinuation { liveWaiters.append($0) }
    }

    /// Sends a file and waits for the Mac's `uploaded`; the id goes into `send` or `new`.
    func upload(_ url: URL, name: String) async throws -> UUID {
        guard phase == .live else { throw Failure(text: Text.notConnected) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure(text: Text.unreadable) }
        guard data.count <= RemoteWire.maxUpload else { throw Failure(text: Text.tooBig) }
        let id = UUID()
        var f = Frame(.upload)
        f.upload = id
        f.name = name
        f.size = data.count
        link.send(f)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            waiters[id] = c
            link.sendBinary(data) { [weak self] e in
                if e != nil, let w = self?.waiters.removeValue(forKey: id) { w.resume(throwing: Failure(text: Text.notConnected)) }
            }
        }
        return id
    }

    /// Asks the Mac for one of a chat's files (a picture's preview of at most `px` pixels, or the file itself) and waits
    /// until all of it is here, in a new folder of `dir` under the name the Mac gave.
    func fetch(chat: UUID, path: String, px: Int?, into dir: URL) async throws -> Fetched {
        guard phase == .live else { throw Failure(text: Text.notConnected) }
        let req = UUID()
        var f = Frame(.fetch)
        f.chat = chat
        f.path = path
        f.px = px
        f.req = req
        fetchDirs[req] = dir
        link.send(f)
        fileHeard = Date()
        watchFetches()
        return try await withCheckedThrowingContinuation { fetches[req] = $0 }
    }

    private var fetchDirs: [UUID: URL] = [:]

    /// When a file was last asked for or a piece of one came. A Mac whose app hangs still answers the pings, and «Opening…» stood for
    /// ever: a minute without a byte ends what is asked for.
    private var fileHeard = Date(), watching = false
    private func watchFetches() {
        guard !watching else { return }
        watching = true
        Task { [weak self] in
            while let self, !self.fetches.isEmpty {
                if Date().timeIntervalSince(self.fileHeard) > 60 { for r in Array(self.fetches.keys) { self.finishFetch(r, error: Failure(text: Text.noFile)) } }
                try? await Task.sleep(for: .seconds(5))
            }
            self?.watching = false
        }
    }

    /// A `file` header: a new file in its own folder, then the bytes; an empty file is done at once.
    private func began(_ f: Frame) {
        fileHeard = Date()
        guard let req = f.req, fetches[req] != nil, let dir = fetchDirs[req] else { return }
        if let old = incoming { finishFetch(old.req, error: Failure(text: Text.notConnected)) }
        let name = (f.name ?? "File").replacingOccurrences(of: "/", with: "-")
        let folder = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name.isEmpty ? "File" : name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let h = try? FileHandle(forWritingTo: url) else {
            finishFetch(req, error: Failure(text: Text.unreadable))
            return
        }
        incoming = (req, url, h, max(0, f.size ?? 0), f.stamp)
        if incoming?.left == 0 { completeIncoming() }
    }

    private func chunk(_ d: Data) {
        fileHeard = Date()
        guard var i = incoming else { return }
        do { try i.handle.write(contentsOf: d) } catch {
            // finishFetch closes it and removes the part written with its folder; set to nil first, it left both behind.
            finishFetch(i.req, error: Failure(text: Text.unreadable))
            return
        }
        i.left -= d.count
        incoming = i
        if i.left <= 0 { completeIncoming() }
    }

    private func completeIncoming() {
        guard let i = incoming else { return }
        incoming = nil
        try? i.handle.close()
        fetchDirs[i.req] = nil
        fetches.removeValue(forKey: i.req)?.resume(returning: Fetched(url: i.url, name: i.url.lastPathComponent, stamp: i.stamp))
    }

    private func finishFetch(_ req: UUID, error: Error) {
        if let i = incoming, i.req == req {
            incoming = nil
            try? i.handle.close()
            try? FileManager.default.removeItem(at: i.url.deletingLastPathComponent())
        }
        fetchDirs[req] = nil
        fetches.removeValue(forKey: req)?.resume(throwing: error)
    }

    // MARK: -

    private func handle(_ e: MacLink.Event) {
        switch e {
        case .ready(let host):
            if let host { Vault.lastHost = host }
            if let token = Vault.token {
                var f = Frame(.hello)
                f.token = token
                f.device = UIDevice.current.name
                f.v = RemoteWire.version
                f.caps = caps
                link.send(f)
            } else if let p = Vault.payload {
                var f = Frame(.pair)
                f.secret = p.secret
                f.device = UIDevice.current.name
                f.v = RemoteWire.version
                link.send(f)
            }
        case .frame(let f):
            switch f.t {
            case .paired:
                guard let token = f.token else { return }
                Vault.token = token
                // The Keychain refused it (read back, as the extension reads it): live on a token held only in memory, the
                // pairing before it was let go and the next launch had neither. Told as the Mac's refusals are: the
                // pairing before comes back, or the reason stands on the first screen.
                guard Vault.token == token else {
                    spentSecret = Vault.payload?.secret
                    link.close()
                    lost()
                    var e = Frame(.error)
                    e.text = Text.notKept
                    onFrame?(e)
                    return
                }
                var h = Frame(.hello)
                h.token = token
                h.device = UIDevice.current.name
                h.v = RemoteWire.version
                h.caps = caps
                link.send(h)
                return
            case .welcome:
                phase = .live
                let w = liveWaiters
                liveWaiters = []
                for c in w { c.resume(returning: true) }
            case .uploaded:
                if let id = f.upload, let w = waiters.removeValue(forKey: id) { w.resume() }
                return
            case .file:
                began(f)
                return
            case .error:
                // The Mac could not take a file (too big, not written): the upload waiting for it fails with the Mac's
                // words, so the composer stops waiting and keeps the draft.
                if let id = f.upload, let w = waiters.removeValue(forKey: id) {
                    w.resume(throwing: Failure(text: f.text ?? Text.notConnected))
                }
                // A file the Mac could not send (not in the chat, gone, too big, cut off): its request fails with the
                // Mac's words, and it is not shown as a notice of the chat.
                // Only a file's request: a refused message names its request too, and taken here it was never told (the draft
                // gone, the Share sheet reporting success).
                if let req = f.req, fetches[req] != nil {
                    finishFetch(req, error: Failure(text: f.text ?? Text.unreadable))
                    return
                }
            default:
                break
            }
            onFrame?(f)
        case .binary(let d):
            chunk(d)
        case .closed:
            lost()
        }
    }

    private func lost() {
        phase = .idle
        let w = waiters
        waiters = [:]
        for (_, c) in w { c.resume(throwing: Failure(text: Text.notConnected)) }
        if let i = incoming { finishFetch(i.req, error: Failure(text: Text.notConnected)) }
        for req in Array(fetches.keys) { finishFetch(req, error: Failure(text: Text.notConnected)) }
        let l = liveWaiters
        liveWaiters = []
        for c in l { c.resume(returning: false) }
    }
}
