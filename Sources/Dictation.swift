// Dictation (2026-12-22): the person speaks, STT (the author's dictation app, windowed or CLI edition) records and
// recognises, Ambo shows it. Nothing of recognition is built in: without STT on the Mac there is no microphone button.
// The two are one thing: STT's own key (⌥⌘Space) with Ambo in front starts the same dictation as the button; in any
// other app it gives plain text, as always. The connection and its messages: STT's mac/ambo.swift, the top.
//
// A recording follows the person: begun in one chat it runs on in whichever chat they open, and the words go to the chat
// where it is ended. Ended by the key in another app, STT pastes them there; begun there, it goes on here.
//
// The text comes twice: as said, for the person, and marked for the model (where the speech paused, what a second model
// heard in a doubtful place). The chat shows the first; the second goes to the model with the message that holds the
// words (`heard`) in the same chat, through its draft or queue. The sound stays in STT's history.
import AppKit
import Security

@MainActor protocol DictationField: AnyObject {
    /// The state changed (`Dictation.shared.state`), or the level.
    func dictationChanged()
    /// The words, to be put where the person was typing; `send`: and sent at once.
    func dictated(_ text: String, send: Bool)
    /// Nothing will come: STT is recording for another app (`busy`), or it failed or ended.
    func dictationFailed(busy: Bool)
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
    /// How loud each 50 ms of the recording was.
    private(set) var levels: [Float] = []
    /// Of the recording being shown; `stopped` once its last words are being read.
    private(set) var since: Date?, stopped: Date?
    /// The composer this dictation is for.
    private(set) weak var field: DictationField?
    /// The chat it was ended in: the main window's composer is one for all chats, and another may stand in it by the time the
    /// words come.
    private var chat: UUID?
    /// The words for a chat no longer in its composer, or whose window is gone: into its draft, or (`send`) sent with it.
    var deliver: (UUID, String, Bool) -> Void = { _, _, _ in }
    /// Every composer on the screen, to show or hide its button.
    private let fields = NSHashTable<AnyObject>.weakObjects()
    /// The composer that would take a dictation now: the front window's, while the keyboard is in no other text.
    var front: () -> DictationField? = { nil }
    /// The keyboard is in another text of Ambo's (the search field, a chat's name).
    var typingElsewhere: () -> Bool = { false }

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()
    /// Send was pressed: the message goes with the words.
    private(set) var sendAfter = false
    private var askedAt = Date.distantPast
    private var told = false
    private var retry: Timer?
    private var tokens: [any NSObjectProtocol] = []

    func add(_ f: DictationField) { fields.add(f) }
    func isFor(_ f: DictationField) -> Bool { field === f && (stopped == nil || f.dictationChat == chat) }

    // MARK: the button

    func start(_ f: DictationField) {
        guard state == .ready else { return }
        // Until STT answers the button stands there, and a second «start» would be refused as busy.
        guard Date().timeIntervalSince(askedAt) > 1 else { return }
        askedAt = Date()
        field = f
        say(["do": "start"])
    }
    /// The end of speaking: into the field, or (`send`) sent as soon as the words are here.
    func finish(send: Bool) {
        // Send pressed while the last words are read: the message waits for them.
        if state == .reading, send { sendAfter = true; tell(); return }
        guard case .recording = state else { return }
        sendAfter = send
        ended()
        show(.reading)
        say(["do": "stop"])
    }
    /// Esc while the last words are read: they come into the field, unsent.
    func unsend() { sendAfter = false; tell() }
    /// From here the words belong to the chat in front.
    private func ended() {
        guard stopped == nil else { return }
        stopped = Date()
        chat = field?.dictationChat
    }
    /// The person has gone to another window of Ambo: the recording is shown there.
    private func follow() {
        guard case .recording = state, let f = front(), f !== field else { return }
        field = f
        tell()
    }
    /// Begun a moment ago: the second click of a double click on the microphone lands on «stop», which took its place.
    var justBegun: Bool { if case .recording(let since) = state { Date().timeIntervalSince(since) < 0.6 } else { false } }
    func cancel() {
        guard case .recording = state else { return }
        say(["do": "cancel"])
    }

    // MARK: what the model gets

    private struct Said { let text: String, marked: String, chat: UUID? }
    private var said: [Said] = []

    /// `text` with every dictation in it in its marked form; nil when it holds none that has marks. One the person has
    /// edited is no longer what was heard and goes as it stands.
    /// Each goes with one message: kept after it, a short «Да.» marked every later message that held it, typed ones too.
    func heard(_ text: String, in chat: UUID?) -> String? {
        guard !text.hasPrefix("/") else { return nil }   // a command's argument is read by a program
        var places: [(Range<String.Index>, String)] = [], used = IndexSet()
        // The latest first, at its last place: the same words dictated twice are two places in the text.
        for (i, s) in said.enumerated().reversed() where s.chat == chat {
            var end = text.endIndex
            while let r = text.range(of: s.text, options: .backwards, range: text.startIndex..<end) {
                if Self.whole(r, in: text), !places.contains(where: { $0.0.overlaps(r) }) { places.append((r, s.marked)); used.insert(i); break }
                end = text.index(before: r.upperBound)
            }
        }
        let marked = places.contains { text[$0.0] != $0.1 }
        said = said.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        guard marked else { return nil }
        var out = text
        for (r, m) in places.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { out.replaceSubrange(r, with: m) }
        return out + "\n\n" + Self.legend
    }
    private static func whole(_ r: Range<String.Index>, in t: String) -> Bool {
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        let before = r.lowerBound > t.startIndex && word(t[t.index(before: r.lowerBound)]) && word(t[r.lowerBound])
        let after = r.upperBound < t.endIndex && word(t[r.upperBound]) && word(t[t.index(before: r.upperBound)])
        return !before && !after
    }
    /// What the marks mean, for a model that has never seen them.
    static let legend = "(Dictated. [1:47]: went on at this second after a silence. {word}: a second speech model heard this here; {–}: it heard nothing here, so the word before may not have been said.)"

    /// The words went into another chat (theirs is gone): their marks with them.
    func moved(from: UUID, to: UUID) { said = said.map { $0.chat == from ? Said(text: $0.text, marked: $0.marked, chat: to) : $0 } }

    /// Kept while the words may still be waiting in a draft or a queue.
    func keep(text: String, marked: String, chat: UUID?) {
        guard !text.isEmpty else { return }
        said.append(Said(text: text, marked: marked, chat: chat))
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
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Dictation.shared.tellTakes() }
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
        follow()
        guard fd >= 0 else { return }
        // Quick Look, a menu or the Open panel over the chat while a recording runs: it is still this chat's.
        let takes = front() != nil || (stopped == nil && since != nil && field != nil && NSApp.isActive && !typingElsewhere())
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
        let f = field, open = state != .off && state != .ready
        defer { if open { Diag.log("dictation.lost", [:]); f?.dictationFailed(busy: false) } }
        source?.cancel()
        source = nil
        fd = -1
        told = false
        show(.off)
        field = nil
        chat = nil
        since = nil; stopped = nil; levels = []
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
            if field == nil { field = front() }
            levels = []
            sendAfter = false
            stopped = nil
            askedAt = .distantPast
            // Begun before it came to Ambo: its first minutes are counted too.
            let begun = Date().addingTimeInterval(-(d["seconds"] as? Double ?? 0))
            since = begun
            show(.recording(since: begun))
        case "level":
            guard stopped == nil else { return }
            if let new = d["levels"] as? [Double], let at = d["at"] as? Int, at >= 0, at <= 4 * 3600 * 20 {
                if at > levels.count { levels += Array(repeating: 0, count: at - levels.count) }
                levels += new.dropFirst(levels.count - at).map(Float.init)
            } else {
                // stt-cli 0.3 says one level for a tenth of a second.
                let l = Float(d["level"] as? Double ?? 0)
                levels += [l, l]
            }
            field?.dictationChanged()
        case "reading":
            ended()
            show(.reading)
        case "text":
            let text = d["text"] as? String ?? "", f = field, chat = self.chat, send = sendAfter
            keep(text: text, marked: d["marked"] as? String ?? text, chat: chat)
            over()
            if let f, f.dictationChat == chat {
                // Nothing heard, Send pressed: what was typed goes.
                if !text.isEmpty || send { f.dictated(text, send: send) }
            } else if let chat, !text.isEmpty || send { deliver(chat, text, send) }
            else if !text.isEmpty { (f ?? front())?.dictated(text, send: false) }
        case "cancelled": over()   // or ended in another app, and pasted there
        case "failed":
            Diag.log("dictation.failed", ["why": d["why"] as? String ?? ""])
            let busy = d["why"] as? String == "busy", f = field ?? front()
            // Busy with a dictation already running here is the answer to a second «start».
            if since != nil, busy { return }
            over()
            f?.dictationFailed(busy: busy)
        default: break
        }
    }

    private func over() {
        askedAt = .distantPast
        since = nil; stopped = nil; levels = []
        show(.ready)
        field = nil
        chat = nil
        sendAfter = false
    }

    private func show(_ s: State) {
        guard s != state else { return }
        state = s
        tell()
    }
    private func tell() {
        for f in fields.allObjects { (f as? DictationField)?.dictationChanged() }
    }
}
