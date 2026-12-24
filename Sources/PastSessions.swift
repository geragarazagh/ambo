// Every past session a CLI keeps on this Mac, for the search over chats (ChatSearch.swift): the ones no chat of Ambo's holds,
// a terminal's, `claude -p`, an app's. What was said is taken out of them, the person's words and the answers, and kept in one
// small file, so a search never opens the transcripts: measured 2026-12-24 on a developer's Mac, 277 transcripts of Claude Code are
// 1.86 GB and what was said in them is 3.6 MB (the rest is what the tools printed, pictures and the CLI's own records). So no
// database: the words are held in memory and searched as the chats are, by the same rules, and only a file that changed is read again.
// - The file: sessions.json beside the chats, readable by the person alone, as they are. It mirrors the disk: a session whose
//   transcript is gone (deleted with its chat, cleared away by its CLI) leaves it at the next look, which follows every deletion.
// - One source per CLI (SessionSource.all): the next CLI is one more of them.
// - A helper's transcript is not a session, as in the CLIs' own lists.
// Read only: nothing is written into a CLI's folder. Foundation only and isolated to no actor: it runs off the main thread, in the
// app and in ambo-cli when Ambo does not run.
import Foundation

/// One session's transcript on the disk.
struct SessionFile: Sendable {
    var id: String
    var path: String
}

/// What was said in a session, as its CLI's files tell it.
struct SaidInSession {
    var title: String?
    var folder: String?
    var model: String?
    var said: [(role: Role, text: String, date: Date)] = []

    mutating func add(_ role: Role, _ text: String, _ date: Date?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        said.append((role, t, date ?? said.last?.date ?? .distantPast))
    }
}

struct SessionSource: Sendable {
    var provider: Provider
    /// Every session's transcript there is, unread.
    var files: @Sendable () -> [SessionFile]
    /// One transcript read; nil when it is no session (a helper's, a broken file).
    var read: @Sendable (_ path: String) -> SaidInSession?

    /// One per CLI Ambo knows; another CLI's is added here.
    static let all: [SessionSource] = [claude, antigravity, codex]

    private static func names(_ dir: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] }
    /// A CLI's folder; a test copy looks only where it is told, never at the person's own sessions.
    private static func root(_ test: String, _ real: @autoclosure () -> String) -> String? {
        if let d = ProcessInfo.processInfo.environment[test], !d.isEmpty { return d }
        return TestBuild.on ? nil : real()
    }

    /// The whole lines of a file that hold one of `marks`, as JSON. Most of a transcript is what tools printed, so a line is
    /// parsed only when its bytes can matter.
    private static func lines(_ path: String, _ marks: [String], _ take: ([String: Any]) -> Bool) {
        // Read in pieces, not mapped: the CLI may be writing the file, and one cut short under a mapping ends the app.
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        let marks = marks.map { Array($0.utf8) }
        var rest = Data(), go = true
        while go {
            let piece = autoreleasepool { (try? h.read(upToCount: 4 << 20)) ?? Data() }
            // The last line may still be being written: it is read whole at the next look, or is no JSON now.
            if piece.isEmpty, rest.isEmpty { return }
            let from = rest.count
            rest.append(piece)
            var used = 0
            rest.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
                guard let base = all.baseAddress else { return }
                var look = from   // no line ends in what was left over
                while go, used < all.count {
                    let found = memchr(base + look, 0x0A, all.count - look).map { base.distance(to: UnsafeRawPointer($0)) }
                    guard let end = found ?? (piece.isEmpty ? all.count : nil) else { return }
                    let line = base + used, n = end - used
                    used = min(end + 1, all.count)
                    look = used
                    guard n > 1, marks.contains(where: { memmem(line, n, $0, $0.count) != nil }) else { continue }
                    go = autoreleasepool {
                        let d = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: line), count: n, deallocator: .none)
                        return ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]).map(take) ?? true
                    }
                }
            }
            if piece.isEmpty { return }
            rest = used < rest.count ? Data(rest[used...]) : Data()
        }
    }

    // MARK: Claude Code: <projects>/<folder>/<session>.jsonl; a helper's is deeper, in <session>/subagents

    static let claude = SessionSource(provider: .claude, files: {
        guard let projects = root("AMBO_CLAUDE_DIR", ClaudeRegistry.root).map({ $0 + "/projects" }) else { return [] }
        return names(projects).flatMap { d in
            names(projects + "/" + d).compactMap { n in
                guard n.hasSuffix(".jsonl"), UUID(uuidString: String(n.dropLast(6))) != nil else { return nil }
                return SessionFile(id: String(n.dropLast(6)), path: projects + "/" + d + "/" + n)
            }
        }
    }, read: { path in
        var s = SaidInSession()
        // A title is a record of its own, written again and again; the last one holds, and the person's own over the CLI's.
        var own: String?
        // `cwd` stands in nearly every line, the first of them included.
        lines(path, ["\"type\":\"user\"", "\"type\":\"assistant\"", "\"queued_command\"", "\"customTitle\"", "\"aiTitle\""]) { o in
            if let t = o["customTitle"] as? String, !t.isEmpty { own = t; return true }
            if let t = o["aiTitle"] as? String, !t.isEmpty { s.title = t; return true }
            if s.folder == nil { s.folder = o["cwd"] as? String }
            for p in ClaudeTranscript.pieces(o, cwd: "", sidechain: false) {
                switch p {
                case .prompt(let t, let d): s.add(.user, t, d)
                case .text(let t, let d): s.add(.assistant, t, d)
                case .model(let m): s.model = m
                default: break
                }
            }
            return true
        }
        s.title = own ?? s.title
        return s
    })

    // MARK: Antigravity: brain/<conversation>/.system_generated/logs/transcript_full.jsonl, one step a line. Its conversations
    // themselves are SQLite files of protocol buffers in a form it does not document; this log beside them is plain text. A
    // conversation with no USER_INPUT is a helper's. transcript.jsonl is the same with long texts cut, for older versions.

    static let antigravity = SessionSource(provider: .gemini, files: {
        guard let brain = root("AMBO_AGY_DIR", NSHomeDirectory() + "/.gemini/antigravity-cli").map({ $0 + "/brain" }) else { return [] }
        return names(brain).compactMap { d in
            guard UUID(uuidString: d) != nil else { return nil }
            let logs = brain + "/" + d + "/.system_generated/logs/"
            return ["transcript_full.jsonl", "transcript.jsonl"].map { logs + $0 }.first(where: FileManager.default.fileExists(atPath:))
                .map { SessionFile(id: d, path: $0) }
        }
    }, read: { path in
        var s = SaidInSession()
        lines(path, ["\"USER_INPUT\"", "\"PLANNER_RESPONSE\""]) { o in
            guard let text = o["content"] as? String else { return true }
            let date = (o["created_at"] as? String).flatMap(PastSessions.date)
            if o["type"] as? String == "USER_INPUT" {
                // The person's words stand in a tag of their own, before what the CLI adds for the model.
                var t = text[...]
                if let a = t.range(of: "<USER_REQUEST>"), let b = t.range(of: "</USER_REQUEST>", range: a.upperBound..<t.endIndex) {
                    t = t[a.upperBound..<b.lowerBound]
                }
                s.add(.user, String(t), date)
            } else if o["type"] as? String == "PLANNER_RESPONSE" {
                if let m = o["model"] as? String { s.model = m }
                s.add(.assistant, text, date)
            }
            return true
        }
        return s
    })

    // MARK: Codex: sessions/YYYY/MM/DD/rollout-<time>-<thread>.jsonl and archived_sessions/. The lines from its source,
    // 0.180: `event_msg` with a user_message or an agent_message; in its newer paginated history the finished items instead.
    // Its thread names are in session_index.jsonl. A file it has packed (.zst, off by default there) is not read. No Codex
    // session was at hand to try this on: built from the source.

    static let codex = SessionSource(provider: .codex, files: {
        guard let home = root("AMBO_CODEX_DIR", ProcessInfo.processInfo.environment["CODEX_HOME"] ?? EngineEnvironment.ready?["CODEX_HOME"]
                                ?? NSHomeDirectory() + "/.codex") else { return [] }
        return ["sessions", "archived_sessions"].flatMap { d in
            (FileManager.default.enumerator(atPath: home + "/" + d)?.compactMap { $0 as? String } ?? []).compactMap { p in
                let n = (p as NSString).lastPathComponent
                guard n.hasPrefix("rollout-"), n.hasSuffix(".jsonl") else { return nil }
                let id = String(n.dropLast(6).suffix(36))
                return UUID(uuidString: id) == nil ? nil : SessionFile(id: id, path: home + "/" + d + "/" + p)
            }
        }
    }, read: { path in
        var s = SaidInSession(), items = SaidInSession(), helper = false
        lines(path, ["\"session_meta\"", "\"turn_context\"", "\"user_message\"", "\"agent_message\"", "\"item_completed\""]) { o in
            guard let p = o["payload"] as? [String: Any] else { return true }
            let date = (o["timestamp"] as? String).flatMap(PastSessions.date)
            switch o["type"] as? String {
            case "session_meta":
                if let from = p["source"] as? [String: Any], from["subagent"] != nil { helper = true; return false }
                if s.folder == nil { s.folder = p["cwd"] as? String }
            case "turn_context":
                if let m = p["model"] as? String { s.model = m }
            case "event_msg":
                switch p["type"] as? String {
                case "user_message": s.add(.user, p["message"] as? String ?? "", date)
                case "agent_message": s.add(.assistant, p["message"] as? String ?? "", date)
                case "item_completed":
                    guard let i = p["item"] as? [String: Any], let kind = i["type"] as? String, ["UserMessage", "AgentMessage"].contains(kind) else { break }
                    let text = (i["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                    items.add(kind == "UserMessage" ? .user : .assistant, text, date)
                default: break
                }
            default: break
            }
            return true
        }
        guard !helper else { return nil }
        if s.said.isEmpty { s.said = items.said }
        // The name the person gave the thread; the last line about it holds.
        if let r = path.range(of: "/sessions/") ?? path.range(of: "/archived_sessions/") {
            let id = String((path as NSString).deletingPathExtension.suffix(36))
            lines(path[..<r.lowerBound] + "/session_index.jsonl", [id]) { o in
                if o["id"] as? String == id, let n = o["thread_name"] as? String, !n.isEmpty { s.title = n }
                return true
            }
        }
        return s
    })
}

/// The words of every past session, kept as chats, so a chat and a session are searched, shown and copied by the same code.
/// Unchecked Sendable: every access holds `lock`.
final class PastSessions: @unchecked Sendable { // safe: every access holds `lock`
    static let shared = PastSessions(file: Store.root.appendingPathComponent("sessions.json"))

    /// A transcript as it was when it was read: read again when its size or its time is another. `chat` nil: no session.
    private struct Entry: Codable, Sendable { var size: UInt64, modified: Date, chat: Chat? }
    /// Another number: everything is read anew (the way of reading changed).
    private struct Kept: Codable { var version: Int, entries: [String: Entry] }
    private static let version = 1

    private let file: URL
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var loaded = false

    init(file: URL) { self.file = file }

    /// Every past session there is now, the newest first, but for those `held` by a chat: their words are in the chat. Seconds
    /// the first time, then the time of asking each file for its size.
    func look(held: Set<String>) -> [Chat] {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            loaded = true
            if let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode(Kept.self, from: d), k.version == Self.version { entries = k.entries }
        }
        let old = entries
        let all = SessionSource.all.flatMap { s in s.files().filter { !held.contains($0.id.lowercased()) }.map { (s, $0) } }
        let box = Box(count: all.count)
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            let (source, f) = all[i]
            guard let a = try? FileManager.default.attributesOfItem(atPath: f.path), a[.type] as? FileAttributeType == .typeRegular else { return }
            let size = (a[.size] as? NSNumber)?.uint64Value ?? 0, modified = a[.modificationDate] as? Date ?? .distantPast
            if let e = old[f.path], e.size == size, e.modified == modified { box.set(i, f.path, e, fresh: false); return }
            let chat = autoreleasepool { source.read(f.path).flatMap { Self.chat($0, id: f.id, provider: source.provider) } }
            box.set(i, f.path, Entry(size: size, modified: modified, chat: chat), fresh: true)
        }
        entries = box.all
        if box.read > 0 || entries.count != old.count { save() }
        // A session moved to another folder may have two files for a while: the newer one is it.
        var seen = Set<UUID>()
        return entries.values.compactMap(\.chat).sorted { $0.updated > $1.updated }.filter { seen.insert($0.id).inserted }
    }

    private func save() {
        guard let d = try? JSONEncoder().encode(Kept(version: Self.version, entries: entries)) else { return }
        // Made for the person alone before a word is in it, then put in place in one move.
        let new = file.path + ".new"
        guard FileManager.default.createFile(atPath: new, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(new, file.path) != 0 { unlink(new) }
    }

    /// nil for a transcript in which the person said nothing: a helper's, one begun and left, Ambo's own question.
    private static func chat(_ s: SaidInSession, id: String, provider: Provider) -> Chat? {
        guard let uuid = UUID(uuidString: id), let first = s.said.first(where: { $0.role == .user }), !first.text.hasPrefix(ownRequest) else { return nil }
        // The same message has the same id at every reading: the place a search found is asked for later.
        let messages = s.said.enumerated().map { i, m in
            Message(id: place(uuid, i), role: m.role, text: m.text, attachments: [], quote: nil, date: m.date)
        }
        var c = Chat(id: uuid, title: s.title ?? Chat.autoTitle(text: first.text, attachments: []), provider: provider, model: s.model ?? "", effort: "",
                     sessionId: id, pinned: false, created: messages[0].date, updated: messages[messages.count - 1].date, messages: messages, contextPercent: nil)
        c.folder = s.folder
        return c
    }

    /// Ambo's own questions for a chat's name (ChatTitler.instructions, every wording of it so far): Antigravity keeps one now and
    /// then after it was told to forget it (39 of 39 on a developer's Mac, 2026-12-24). Nobody's session.
    private static let ownRequest = "You name chats in a "

    private static func place(_ id: UUID, _ i: Int) -> UUID {
        var u = id.uuid
        let n = UInt32(truncatingIfNeeded: i + 1)
        u.12 ^= UInt8(n >> 24); u.13 ^= UInt8(n >> 16 & 0xFF); u.14 ^= UInt8(n >> 8 & 0xFF); u.15 ^= UInt8(n & 0xFF)
        return UUID(uuid: u)
    }

    static func date(_ s: String) -> Date? { (try? fractions.parse(s)) ?? (try? plain.parse(s)) }
    private static let fractions = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    private final class Box: @unchecked Sendable { // safe: every access holds `lock`
        private let lock = NSLock()
        private var items: [String: Entry] = [:]
        private(set) var read = 0
        init(count: Int) { items.reserveCapacity(count) }
        func set(_ i: Int, _ path: String, _ e: Entry, fresh: Bool) { lock.withLock { items[path] = e; if fresh { read += 1 } } }
        var all: [String: Entry] { lock.withLock { items } }
    }
}

extension Store {
    /// The sessions held by a chat, or on their way off the disk with one that is gone.
    private var heldSessions: Set<String> { Set((all.compactMap(\.sessionId) + SessionFiles.known()).map { $0.lowercased() }) }

    /// The sessions as they are now, waited for.
    func freshSessions() async {
        lookAtSessions()
        await sessionsLooked()
    }
    /// The look under way over.
    func sessionsLooked() async { while looking { try? await Task.sleep(for: .milliseconds(20)) } }
    var lookedAtSessions: Bool { looked != .distantPast }

    /// Looks at the disk aside and takes what is there now. `after`: not when the last look is younger.
    func lookAtSessions(after: TimeInterval = 0) {
        guard !looking else { lookAgain = lookAgain || after == 0; return }
        guard Date().timeIntervalSince(looked) >= after else { return }
        looking = true
        let held = heldSessions
        Task.detached(priority: .utility) {
            let found = PastSessions.shared.look(held: held)
            await MainActor.run {
                self.looking = false
                self.looked = Date()
                self.take(sessions: found, held: self.heldSessions)
                if self.lookAgain { self.lookAgain = false; self.lookAtSessions() }
            }
        }
    }
}
