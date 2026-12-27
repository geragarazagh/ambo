// Dictation (2026-12-22): the person speaks, STT (the author's dictation app, windowed or CLI edition) records and
// recognises, Ambo shows it. Nothing of recognition is built in: without STT on the Mac there is no microphone button.
// The two are one thing: STT's own key (⌥⌘Space) with Ambo in front starts the same dictation as the button; in any
// other app it gives plain text, as always. The connection and its messages: STT's mac/ambo.swift, the top.
//
// A recording follows the person: begun in one chat it runs on in whichever chat they open, and the words go to the chat
// where it is ended. Ended by the key in another app, STT pastes them there; begun there, it goes on here.
//
// The text comes twice: as said, for the person, and marked for the model (where the speech paused, what a second model
// heard in a doubtful place, where a file was added while they spoke). The chat shows the first; the second goes to the model with the message that holds the
// words (`heard`) in the same chat, through its draft or queue. The sound stays in STT's history.
import AppKit
import Security

@MainActor protocol DictationField: AnyObject {
    /// The state changed (`Dictation.shared.state`).
    func dictationChanged()
    /// The words, to be put after what is typed, and the files copied while they were said.
    func dictated(_ text: String, files: [String])
    /// Nothing will come: STT is recording for another app (`busy`), or it failed or ended. `kept`: STT said so itself of a
    /// recording it has.
    func dictationFailed(busy: Bool, kept: Bool)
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
    /// The words for a chat no longer in its composer, or whose window is gone: into its draft; or, with what Send took out of
    /// the field, sent as one message (ChatPane.dictated). The files copied while they were said go where the words go.
    var deliver: (UUID, String, [String], ComposerDraft?) -> Void = { _, _, _, _ in }
    /// No words will come, or the Send is taken back: what it took goes into the chat's field again.
    var putBack: (UUID, ComposerDraft) -> Void = { _, _ in }
    /// Every composer on the screen, to show or hide its button.
    private let fields = NSHashTable<AnyObject>.weakObjects()
    /// The composer that would take a dictation now: the front window's, while the keyboard is in no other text.
    var front: () -> DictationField? = { nil }
    /// The keyboard is in another text of Ambo's (the search field, a chat's name).
    var typingElsewhere: () -> Bool = { false }

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private let out = DispatchQueue(label: "ambo.stt.out")
    /// Send was pressed: what stood in the field then, taken out of it, goes with the words. The field is free for the next message.
    private var sending: ComposerDraft?
    var sendAfter: Bool { sending != nil }
    private var askedAt = Date.distantPast
    /// The files added while the recording runs, in the order STT was told of them.
    private var added: [String] = []
    private var addedAt: [Double] = []
    /// STT's number of the recording shown (nil: from an STT that says none).
    private var take: Int?
    /// The connection went under a recording: what STT forgets with it, should the same one be shown again.
    private var broken: (take: Int, since: Date, added: [String], at: [Double])?
    private var told = false
    private var retry: Timer?
    private var tokens: [any NSObjectProtocol] = []
    /// A dictation is over (an update waits for it: InstallGate).
    var rested: () -> Void = {}
    var active: Bool { since != nil || before.contains { !$0.givenUp } }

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
    /// The end of speaking: into the field, or, with what stood in it (`sending`), sent as soon as the words are here.
    func finish(sending d: ComposerDraft? = nil) {
        // Send pressed while the last words are read: the message waits for them.
        if state == .reading, let d, sending == nil { sending = d; tell(); return }
        guard case .recording = state else { return }
        sending = d
        ended()
        show(.reading)
        say(["do": "stop"])
    }
    /// Its window goes (⌘W): the recording ends, and the words go into the draft of the chat it showed.
    func closing(_ f: DictationField) { if field === f { finish() } }
    /// Esc while the last words are read: they come into the field, unsent.
    func unsend() {
        guard let d = sending else { return }
        sending = nil
        if let chat { putBack(chat, d) }
        tell()
    }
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

    /// Files put into the message while the person speaks: the model is told where in the words each came.
    func added(_ paths: [String]) {
        guard case .recording = state else { return }
        for p in paths {
            added.append(p)
            addedAt.append(Double(levels.count) * 0.05)   // by the sound itself
            sayAdded(addedAt.count - 1)
        }
    }
    private func sayAdded(_ i: Int) {
        var d: [String: Any] = ["do": "added", "at": addedAt[i]]
        if let take { d["take"] = take }
        say(d)
    }

    // MARK: what the model gets

    /// `added`: the files of its marks [+1], [+2]…: paths, or a phone's names.
    private struct Said {
        let text: String, marked: String, added: [String]
        var chat: UUID?

        /// The marked text with its files named as the message names them. One taken off again, or gone with another chat, leaves no
        /// mark. `files`: those of the message no mark has yet.
        func marked(with files: inout [String]) -> String {
            var out = marked
            // From the end: a file taken off and added again came the last time.
            for (n, name) in added.enumerated().reversed() {
                let i = files.lastIndex(of: name) ?? files.lastIndex { Said.same(name, $0) }
                let file = i.map { (files.remove(at: $0) as NSString).lastPathComponent }
                if let file { out = out.replacingOccurrences(of: "[+\(n + 1)]", with: "[+" + file + "]") }
                else { for m in [" [+\(n + 1)]", "[+\(n + 1)] "] { out = out.replacingOccurrences(of: m, with: "") } }
            }
            return out
        }
        /// A phone's file as it lies here: a name already taken has a number after it (RemoteSession.write).
        private static func same(_ name: String, _ path: String) -> Bool {
            guard !name.hasPrefix("/") else { return false }
            let safe = name.replacingOccurrences(of: ":", with: "-") as NSString, here = (path as NSString).lastPathComponent as NSString
            guard safe.pathExtension == here.pathExtension else { return false }
            let a = safe.deletingPathExtension, b = here.deletingPathExtension
            return a == b || b.hasPrefix(a + " ") && Int(b.dropFirst(a.count + 1)) != nil
        }
    }
    private var said: [Said] = []

    /// `text` with every dictation in it in its marked form; nil when it holds none that has marks. One the person has
    /// edited is no longer what was heard and goes as it stands.
    /// Each goes with one message: kept after it, a short «Да.» marked every later message that held it, typed ones too.
    func heard(_ text: String, in chat: UUID?, files: [String] = []) -> String? {
        guard !text.hasPrefix("/") else { return nil }   // a command's argument is read by a program
        var places: [(Range<String.Index>, String)] = [], used = IndexSet(), files = files, named = false
        // The latest first, at its last place: the same words dictated twice are two places in the text.
        for (i, s) in said.enumerated().reversed() where s.chat == chat {
            var end = text.endIndex
            while let r = text.range(of: s.text, options: .backwards, range: text.startIndex..<end) {
                if Self.whole(r, in: text), !places.contains(where: { $0.0.overlaps(r) }) {
                    let before = files.count
                    places.append((r, s.marked(with: &files)))
                    if files.count < before { named = true }
                    used.insert(i)
                    break
                }
                end = text.index(before: r.upperBound)
            }
        }
        // By words: a mark taken out again leaves the spaces as STT joined them.
        let marked = places.contains { text[$0.0].split(whereSeparator: \.isWhitespace) != $0.1.split(whereSeparator: \.isWhitespace) }
        said = said.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        guard marked else { return nil }
        var out = text
        for (r, m) in places.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { out.replaceSubrange(r, with: m) }
        let copied = places.contains { $0.1.contains("<copied>") }
        return out + "\n\n" + Self.legend.dropLast() + (named ? Self.fileLegend : "") + (copied ? Self.copiedLegend : "") + ")"
    }
    private static func whole(_ r: Range<String.Index>, in t: String) -> Bool {
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        let before = r.lowerBound > t.startIndex && word(t[t.index(before: r.lowerBound)]) && word(t[r.lowerBound])
        let after = r.upperBound < t.endIndex && word(t[r.upperBound]) && word(t[t.index(before: r.upperBound)])
        return !before && !after
    }
    /// What the marks mean, for a model that has never seen them.
    static let legend = "(Dictated. [1:47]: went on at this second after a silence. {word}: a second speech model heard this here; {–}: it heard nothing here, so the word before may not have been said.)"

    static let fileLegend = " [+name]: this attached file was added at that moment."
    static let copiedLegend = " <copied>: the user copied this at that moment; it is not their words."

    /// The words went into another chat (theirs is gone): their marks with them.
    func moved(from: UUID, to: UUID) { for i in said.indices where said[i].chat == from { said[i].chat = to } }

    /// Kept while the words may still be waiting in a draft or a queue.
    func keep(text: String, marked: String, added: [String] = [], chat: UUID?) {
        guard !text.isEmpty else { return }
        said.append(Said(text: text, marked: marked, added: added, chat: chat))
        if said.count > 50 { said.removeFirst() }
    }

    // MARK: the connection

    private nonisolated static let sttID = TestBuild.on ? "com.geragaraza.stt.test" : "com.geragaraza.stt"
    /// STT as its author signed it: the person's voice is taken from nobody else's socket. A test copy talks to the test STT,
    /// which is built ad hoc.
    private nonisolated static let requirement = TestBuild.on ? nil
        : #"anchor apple generic and certificate leaf[subject.OU] = "4PWXU4KC48" and identifier "com.geragaraza.stt""#

    /// Once, at launch. STT may be started, updated or installed at any time, and macOS tells nobody of a background app's
    /// start: while there is no connection it is tried when Ambo comes to the front and every 5 s (a connect to a socket that
    /// is not there costs microseconds).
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
            MainActor.assumeIsolated { Dictation.shared.connect() }   // behind other apps too: a phone may be dictating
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
        say(["do": "takes", "on": takes, "copies": Intake.longText])
    }

    private func connect() {
        guard fd < 0 else { return }
        var dir = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &dir, dir.count) > 0 else { return }
        // A test copy may be given a stand-in's (ios/uitests/DictationTests).
        let path = TestBuild.env("AMBO_STT_SOCKET") ?? String(decoding: dir.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) + Self.sttID + ".sock"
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
        var most = timeval(tv_sec: 10, tv_usec: 0)   // an STT that hangs is gone, and connected to again
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &most, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)   // not handed to the CLIs Ambo starts
        fd = s
        buffer = Data()
        told = false
        let r = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        r.setEventHandler { MainActor.assumeIsolated { Dictation.shared.readable() } }
        let o = out
        r.setCancelHandler { o.async { Darwin.close(s) } }   // after what is still being written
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
        let f = field ?? front(), open = state != .off && state != .ready || before.contains { !$0.givenUp }
        defer { if open { Diag.log("dictation.lost", [:]); f?.dictationFailed(busy: false, kept: false) } }
        source?.cancel()
        source = nil
        fd = -1
        told = false
        if case .recording = state, let take, let since { broken = (take, since, added, addedAt) }
        take = nil
        show(.off)
        field = nil
        since = nil; stopped = nil; levels = []
        unsend()
        chat = nil
        let went = before
        before = []
        rested()
        for t in went { giveBack(t) }
        for id in far.keys { far[id]?.ended = false }   // STT forgot them: the phone is asked for them again
    }

    // MARK: a phone's dictation (RemoteWire.swift, `sound`)

    enum FarReply { case text(String), more(Int), failed }
    /// `scope`: the phone, for the marks until its message comes. `ended`: STT has all of it and is reading.
    private struct Far { var scope: UUID, ended = false, added: [String] = [], reply: (FarReply) -> Void }
    private var far: [UUID: Far] = [:]
    /// Read already: the phone may ask again on a new link, and nothing is recognised twice.
    private var farRead: [(id: UUID, text: String)] = []
    static let changed = Notification.Name("AmboDictationChanged")
    var isThere: Bool { state != .off }

    func farSound(_ id: UUID, from: Int, _ data: Data, scope: UUID, reply: @escaping (FarReply) -> Void) {
        guard fd >= 0, isThere, from >= 0, data.count.isMultiple(of: 2), !farRead.contains(where: { $0.id == id }), far[id]?.ended != true else { return }
        far[id] = Far(scope: scope, reply: reply)
        say(["do": "sound", "id": id.uuidString, "from": from, "data": data.base64EncodedString()])
    }
    func farEnd(_ id: UUID, count: Int, added: [AddedFile] = [], scope: UUID, reply: @escaping (FarReply) -> Void) {
        if let r = farRead.last(where: { $0.id == id }) { reply(.text(r.text)); return }
        guard fd >= 0, isThere else { return }   // asked again when STT is back (`dictates`)
        let reading = far[id]?.ended == true
        far[id] = Far(scope: scope, ended: true, added: added.map(\.name), reply: reply)
        if !reading { say(["do": "end", "id": id.uuidString, "count": count, "added": added.map(\.at)]) }
    }
    func farDrop(_ id: UUID) {
        guard far.removeValue(forKey: id) != nil else { return }
        say(["do": "drop", "id": id.uuidString])
    }
    private func takeFar(_ id: UUID, _ d: [String: Any]) {
        guard let f = far[id] else { return }
        switch d["is"] as? String {
        case "more":
            far[id]?.ended = false
            f.reply(.more(d["from"] as? Int ?? 0))
        case "text":
            let text = d["text"] as? String ?? ""
            far[id] = nil
            farRead = farRead.suffix(20) + [(id, text)]
            keep(text: text, marked: d["marked"] as? String ?? text, added: f.added, chat: f.scope)
            f.reply(.text(text))
        case "failed":
            far[id] = nil
            Diag.log("dictation.failed", ["why": d["why"] as? String ?? "", "from": "phone"])
            f.reply(.failed)
        default: break
        }
    }
    /// A phone's message is on its way into `chat`: the marks of what was dictated for it go with it. False: nothing of it was.
    func moved(from scope: UUID, to chat: UUID, in text: String) -> Bool {
        let mine = said.indices.filter { said[$0].chat == scope && text.contains(said[$0].text) }
        for i in mine { said[i].chat = chat }
        return !mine.isEmpty
    }

    private func say(_ d: [String: Any]) {
        guard fd >= 0, var line = try? JSONSerialization.data(withJSONObject: d) else { return }
        line.append(10)
        // In order and off the main thread: a phone's sound is tens of kilobytes at a time, more than the socket holds while STT is busy.
        let s = fd, bytes = line
        out.async { [weak self] in
            var at = 0
            while at < bytes.count {
                let n = bytes.withUnsafeBytes { write(s, $0.baseAddress! + at, bytes.count - at) }
                if n > 0 { at += n; continue }
                if n < 0, errno == EINTR { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.fd == s { self.lost() } } }
                return
            }
        }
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
        if let id = (d["id"] as? String).flatMap(UUID.init(uuidString:)) { takeFar(id, d); return }
        switch d["is"] as? String {
        case "ready":
            let model = d["model"] as? Bool ?? false
            if state == .off || state == .ready { show(model ? .ready : .off) }
        case "recording":
            // Begun by STT's key while the words of the one before are read: that one keeps its chat, its files and its Send.
            if state == .reading {
                before.append(Take(number: take, chat: chat, added: added, sending: sending))
                chat = nil
                field = front() ?? field
            }
            // By STT's key: the composer in front takes it.
            if field == nil { field = front() }
            levels = []
            // Begun before it came to Ambo: its first minutes are counted too.
            let begun = Date().addingTimeInterval(-(d["seconds"] as? Double ?? 0)), number = d["take"] as? Int
            // Said again of the one shown (the words of the one before came under it): its files count still. An STT that says no number
            // forgets them.
            if number == nil || number != take {
                added = []; addedAt = []
                take = number
                // The same one on a new connection, by its beginning too: an STT started again counts from 1. It is told of the files anew.
                if let b = broken, b.take == number, abs(b.since.timeIntervalSince(begun)) < 3 {
                    added = b.added; addedAt = b.at
                    for i in addedAt.indices { sayAdded(i) }
                }
                broken = nil
            }
            sending = nil
            stopped = nil
            askedAt = .distantPast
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
        case "reading":
            ended()
            show(.reading)
        case "text":
            let text = d["text"] as? String ?? "", brought = copied(d)
            // Of one that ended before: they end nothing of the one that runs now.
            if let t = earlier(d) {
                keep(text: text, marked: d["marked"] as? String ?? text, added: names(t.added, brought, d), chat: t.chat)
                if let c = t.chat { deliver(c, text, brought.compactMap(\.self), t.sending) } else { hand(text, brought, to: nil, nil) }
                rested()
                return
            }
            let f = field, chat = self.chat, sending = self.sending
            self.sending = nil
            keep(text: text, marked: d["marked"] as? String ?? text, added: names(added, brought, d), chat: chat)
            over()
            // Nothing heard, Send pressed: what was typed goes.
            if let chat, sending != nil || f?.dictationChat != chat { deliver(chat, text, brought.compactMap(\.self), sending) }
            else { hand(text, brought, to: f, chat) }
        case "cancelled":   // or ended in another app, and pasted there; or the microphone gave nothing, and what was copied is here
            let f = field, c = self.chat ?? f?.dictationChat
            over()
            hand("", copied(d), to: f, c)
        case "failed":
            Diag.log("dictation.failed", ["why": d["why"] as? String ?? ""])
            let busy = d["why"] as? String == "busy", f = field ?? front()
            // Said of a recording, not of a start STT refused: the oldest one's, as its words would be.
            if !["busy", "no model", "no microphone", "not recording"].contains(d["why"] as? String), let t = earlier(d) {
                giveBack(t)
                hand("", copied(d), to: nil, t.chat)
                if !t.givenUp { f?.dictationFailed(busy: false, kept: true) }
                rested()
                return
            }
            // Busy with a dictation already running here is the answer to a second «start».
            if since != nil, busy { return }
            let kept = !busy && since != nil, c = self.chat ?? f?.dictationChat
            over()
            hand("", copied(d), to: f, c)
            f?.dictationFailed(busy: busy, kept: kept)
        default: break
        }
    }

    /// The files copied while the person spoke, as STT hands them over with the words; nil for one gone meanwhile, which has its mark.
    private func copied(_ d: [String: Any]) -> [String?] { (d["copied"] as? [[String: Any]] ?? []).map(Intake.handed) }
    /// The files of the marks [+1], [+2]…: those Ambo named itself, as many as STT counted (one put on at the very end it did not), then
    /// the copied ones.
    private func names(_ added: [String], _ copied: [String?], _ d: [String: Any]) -> [String] {
        guard !copied.isEmpty else { return added }
        let n = max(0, min(d["marks"] as? Int ?? added.count, 1000))
        return added.prefix(n) + Array(repeating: "", count: max(0, n - added.count)) + copied.map { $0 ?? "" }
    }
    /// Into the field, or into the draft of the chat they are for when another stands there or its window is gone.
    private func hand(_ text: String, _ copied: [String?], to f: DictationField?, _ chat: UUID?) {
        let files = copied.compactMap(\.self)
        guard !text.isEmpty || !files.isEmpty else { return }
        if let chat, f?.dictationChat != chat { deliver(chat, text, files, nil) } else { (f ?? front())?.dictated(text, files: files) }
    }
    /// The clipboard's content was put into the field by hand, or cut or copied out of it, while the person speaks: STT, which puts what is
    /// copied into the words, leaves this one out.
    func pasted() {
        guard case .recording = state else { return }
        say(["do": "pasted", "count": NSPasteboard.general.changeCount])
    }

    /// An STT that hangs while it reads held the field for good. It has a minute, or as long as was spoken; the words that
    /// come later all the same go into the draft of the chat they were said in.
    private func waitForWords() {
        let turn = stopped, spoken = Double(levels.count) * 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + max(60, spoken)) { [weak self] in
            guard let self, self.state == .reading, self.stopped == turn else { return }
            Diag.log("dictation.failed", ["why": "no answer"])
            let f = self.field, t = Take(number: self.take, chat: self.chat, added: self.added, givenUp: true)
            self.over()
            self.before.append(t)
            f?.dictationFailed(busy: false, kept: false)
        }
    }

    /// Dictations whose words are still to come though another runs, or could: the oldest first.
    private struct Take { let number: Int?, chat: UUID?, added: [String]; var sending: ComposerDraft?, givenUp = false }
    /// The one a `text` or `failed` is of, taken out: by its number; by an STT that says none they are read one after another, so the
    /// oldest. nil: it is of the one shown.
    private func earlier(_ d: [String: Any]) -> Take? {
        guard let n = d["take"] as? Int else { return before.isEmpty ? nil : before.removeFirst() }
        if n == take { return nil }
        return before.firstIndex { $0.number == n }.map { before.remove(at: $0) }
    }
    private func giveBack(_ t: Take) { if let c = t.chat, let d = t.sending { putBack(c, d) } }
    private var before: [Take] = []

    /// Ambo quits: what Send took and no words have come for is kept as a draft.
    func quitting() {
        unsend()
        for t in before { giveBack(t) }
        before = []
    }

    private func over() {
        unsend()
        take = nil
        askedAt = .distantPast
        since = nil; stopped = nil; levels = []
        show(.ready)
        field = nil
        chat = nil
        rested()
    }

    private func show(_ s: State) {
        guard s != state else { return }
        let there = isThere
        state = s
        if s == .reading { waitForWords() }
        tell()
        if there != isThere { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
    private func tell() {
        for f in fields.allObjects { (f as? DictationField)?.dictationChanged() }
    }
}
