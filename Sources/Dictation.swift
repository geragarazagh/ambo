// Dictation (2026-12-22): the person speaks, STT (the author's dictation app, windowed or CLI edition) records and
// recognises, Ambo shows it. Nothing of recognition is built in: without STT on the Mac there is no microphone button.
// The two are one thing: STT's own key (⌥⌘Space) with Ambo in front starts the same dictation as the button; in any
// other app it gives plain text, as always. The connection and its messages: STT's mac/ambo.swift, the top.
//
// The text comes twice: as said, for the person, and marked for the model (where the speech paused, what a second model
// heard in a doubtful place). The chat shows the first; the second goes to the model with the message that holds the
// words (`heard`), whichever chat, draft or queue they went through meanwhile. The sound stays in STT's history.
import AppKit
import Security

@MainActor protocol DictationField: AnyObject {
    /// The state changed (`Dictation.shared.state`), or the level.
    func dictationChanged()
    /// The words, to be put where the person was typing; `send`: and sent at once.
    func dictated(_ text: String, send: Bool)
    /// The chat in the composer now.
    var dictationChat: UUID? { get }
}

@MainActor final class Dictation {
    static let shared = Dictation()

    enum State: Equatable {
        case off                     // no STT, or it has no model: no button
        case ready
        case recording(since: Date)
        case reading                 // stopped, the last words are being recognised
    }
    private(set) var state = State.off
    /// How loud, ten a second, the newest last.
    private(set) var levels: [Double] = []
    /// The composer this dictation is for.
    private(set) weak var field: DictationField?
    /// The chat it was begun in: the main window's composer is one for all chats, and the words went to whichever stood in it
    /// when they came, sent too if Send had been pressed.
    private var chat: UUID?
    /// The words for a chat no longer in its composer, or whose window is gone: into its draft, or (`send`) sent with it.
    var deliver: (UUID, String, Bool) -> Void = { _, _, _ in }
    /// Every composer on the screen, to show or hide its button.
    private let fields = NSHashTable<AnyObject>.weakObjects()
    /// The composer that would take a dictation now: the front window's, while the keyboard is in no other text.
    var front: () -> DictationField? = { nil }

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var sendAfter = false
    private var told = false
    private var retry: Timer?
    private var tokens: [any NSObjectProtocol] = []

    func add(_ f: DictationField) { fields.add(f) }
    func isFor(_ f: DictationField) -> Bool { field === f }

    // MARK: the button

    func start(_ f: DictationField) {
        guard state == .ready else { return }
        field = f
        chat = f.dictationChat
        say(["do": "start"])
    }
    /// The end of speaking: into the field, or (`send`) sent as soon as the words are here.
    func finish(send: Bool) {
        // Send pressed while the last words are read: the message waits for them.
        if state == .reading, send { sendAfter = true; return }
        guard case .recording = state else { return }
        sendAfter = send
        say(["do": "stop"])
    }
    func cancel() {
        guard case .recording = state else { return }
        say(["do": "cancel"])
    }

    // MARK: what the model gets

    private struct Said { let text: String, marked: String }
    private var said: [Said] = []

    /// `text` with every dictation in it in its marked form; nil when it holds none that has marks. One the person has
    /// edited is no longer what was heard and goes as it stands.
    func heard(_ text: String) -> String? {
        var out = text, any = false
        // The latest first, and each once: the same words dictated twice are two places in the text.
        for s in said.reversed() where s.marked != s.text {
            guard let r = out.range(of: s.text) else { continue }
            out.replaceSubrange(r, with: s.marked)
            any = true
        }
        return any ? out + "\n\n" + Self.legend : nil
    }
    /// What the marks mean, for a model that has never seen them.
    static let legend = "(Dictated. [1:47]: went on at this second after a silence. {word}: a second speech model heard this here; {–}: it heard nothing here, so the word before may not have been said.)"

    /// Kept while the words may still be waiting in a draft or a queue.
    func keep(text: String, marked: String) {
        guard !text.isEmpty else { return }
        said.append(Said(text: text, marked: marked))
        if said.count > 50 { said.removeFirst() }
    }

    // MARK: the connection

    private nonisolated static let sttID = TestBuild.on ? "com.geragaraza.stt.test" : "com.geragaraza.stt"
    /// STT as its author signed it: the person's voice is taken from nobody else's socket. A test copy talks to the test STT,
    /// which is built ad hoc.
    private nonisolated static let requirement = TestBuild.on ? nil
        : #"anchor apple generic and certificate leaf[subject.OU] = "4PWXU4KC48" and identifier "com.geragaraza.stt""#

    /// Once, at launch. STT may be started, updated or installed at any time, and macOS tells nobody of a background app's
    /// start: while there is no connection it is tried when Ambo comes to the front and every 5 s while it stays there (a
    /// connect to a socket that is not there costs microseconds).
    func begin() {
        let nc = NotificationCenter.default
        tokens = [
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Dictation.shared.connect(); Dictation.shared.tellTakes() }
            },
            // Posted after every event a window handled: where the keyboard is may have changed. Said only on a change.
            nc.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Dictation.shared.tellTakes() }
            },
        ]
        retry = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { if NSApp.isActive { Dictation.shared.connect() } }
        }
        retry?.tolerance = 2
        connect()
    }

    private func tellTakes() {
        guard fd >= 0 else { return }
        let takes = front() != nil
        guard takes != told else { return }
        told = takes
        say(["do": "takes", "on": takes])
    }

    private func connect() {
        guard fd < 0 else { return }
        var dir = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &dir, dir.count) > 0 else { return }
        let path = String(decoding: dir.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) + Self.sttID + ".sock"
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { return }
        withUnsafeMutableBytes(of: &a.sun_path) { d in for (i, b) in path.utf8.enumerated() { d[i] = b } }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
        guard ok, Self.trusted(s) else { Darwin.close(s); return }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)   // not handed to the CLIs Ambo starts
        fd = s
        buffer = Data()
        told = false
        let r = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        r.setEventHandler { MainActor.assumeIsolated { Dictation.shared.readable() } }
        r.setCancelHandler { Darwin.close(s) }
        r.resume()
        source = r
        tellTakes()
    }

    private nonisolated static func trusted(_ s: Int32) -> Bool {
        guard let requirement else { return true }
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(s, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?, req: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    private func lost() {
        source?.cancel()
        source = nil
        fd = -1
        told = false
        show(.off)
        field = nil
        chat = nil
    }

    private func say(_ d: [String: Any]) {
        guard fd >= 0, var line = try? JSONSerialization.data(withJSONObject: d) else { return }
        line.append(10)
        // A command is a hundred bytes: it goes whole or the other end is gone.
        let n = line.withUnsafeBytes { write(fd, $0.baseAddress!, line.count) }
        if n != line.count { lost() }
    }

    private func readable() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &chunk, chunk.count)
        // An older STT answers «Refused» and closes: no dictation until it is updated.
        guard n > 0 else { lost(); return }
        buffer.append(contentsOf: chunk[0..<n])
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[(end + 1)...])
            if let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { take(d) }
        }
    }

    func take(_ d: [String: Any]) {
        guard d["id"] == nil else { return }   // a phone's (RemoteServer)
        switch d["is"] as? String {
        case "ready":
            let model = d["model"] as? Bool ?? false
            if state == .off || state == .ready { show(model ? .ready : .off) }
        case "recording":
            // By STT's key: the composer in front takes it.
            if field == nil { field = front(); chat = field?.dictationChat }
            levels = []
            sendAfter = false
            show(.recording(since: Date()))
        case "level":
            levels.append(d["level"] as? Double ?? 0)
            if levels.count > 400 { levels.removeFirst(100) }
            field?.dictationChanged()
        case "reading": show(.reading)
        case "text":
            let text = d["text"] as? String ?? "", f = field, chat = self.chat, send = sendAfter
            keep(text: text, marked: d["marked"] as? String ?? text)
            over()
            if let f, f.dictationChat == chat {
                // Nothing heard, Send pressed: what was typed goes.
                if !text.isEmpty || send { f.dictated(text, send: send) }
            } else if let chat, !text.isEmpty || send { deliver(chat, text, send) }
            else if !text.isEmpty { (f ?? front())?.dictated(text, send: false) }
        case "cancelled": over()
        case "failed":
            Diag.log("dictation.failed", ["why": d["why"] as? String ?? ""])
            over()
            if d["why"] as? String != "busy" { NSSound.beep() }
        default: break
        }
    }

    private func over() {
        show(.ready)
        field = nil
        chat = nil
        sendAfter = false
        levels = []
    }

    private func show(_ s: State) {
        guard s != state else { return }
        state = s
        for f in fields.allObjects { (f as? DictationField)?.dictationChanged() }
    }
}
