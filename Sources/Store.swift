// The chats on disk: one plain JSON per chat in ~/.local/share/ambo/chats/<uuid>.json, readable by agents. Every write is
// atomic (a temporary file renamed over the old one), so a crash mid-stream leaves the last whole save; while a model
// streams, saves are debounced to one a second, and a turn's end, a sent message and quitting save at once.
// A new chat lives only in memory until its first message or until something is typed in it: then it is kept, with
// what was typed, as a draft (the user dictates a task for later into a new chat and leaves it); left
// empty, it goes. Every chat keeps its unsent text and attachments (`draft`), across switching and relaunch.
// Deleted is two steps, as in Messages and Notes: Delete puts a chat into Recently Deleted (`deleted`, apart from `chats`, so nothing
// that runs, counts, searches or resumes chats ever meets one), where it sleeps for 30 days (KeepDeleted) and can be read and recovered; then, or on
// a second Delete there, it goes for good with its agent's session (Chats.erase, SessionFiles.swift).
import Foundation

private enum Text {
    static let attachment = "Attachment"
    static let attachments = "%d Attachments"
}

extension ChatMarkdown {
    /// Copy Chat: the whole chat with its title; models named as the picker names them.
    static func markdown(_ chat: Chat, work: Bool) -> String {
        markdown(title: chat.title, messages: chat.messages, work: work, name: { Catalog.info($0, provider: chat.provider).name })
    }
}

/// A message waiting for the running reply to end (Follow-up behavior: Queue), kept with its chat across a relaunch.
struct QueuedMessage: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var text: String
    var attachments: [String]
    var quote: String?
    /// Written on it (Message.device); nil: the Mac.
    var device: String? = nil
}

/// What the composer holds for a chat and was not sent yet.
struct ChatDraft: Codable, Sendable, Equatable {
    var text: String
    var attachments: [String]
    var quote: String?
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }
}

/// The mark of a running turn in its chat's file (Chat.turn). `continued`: the turn is the continue of one cut before
/// (Interrupted.swift), so a second cut waits for the user instead of continuing again: no loop of crashes.
struct TurnMark: Codable, Sendable, Equatable {
    var started: Date
    var continued: Bool?
}

struct Chat: Codable, Identifiable, Sendable {
    var id: UUID
    var title: String           // empty until the first message
    /// The title the app itself last gave, and how many times it wrote one (ChatTitler): while `title` is still that one
    /// it follows the chat; another was given by a person or an agent and stays. nil in chats from before 2026-12-20.
    var autoTitle: String?
    var titlesWritten: Int?
    var provider: Provider
    var model: String
    var effort: String
    var sessionId: String?
    var pinned: Bool
    var created: Date
    var updated: Date
    var messages: [Message]
    /// The share of the model's context the chat used at its last turn, in percent (shown at once when it opens).
    var contextPercent: Int?
    /// The tokens of context the last turn used, exact (the window's subtitle); nil in chats from before it was kept.
    var contextTokens: Int?
    /// Where the chat's CLI compacts by itself, as it last reported it (Claude Code's get_context_usage); 0: never.
    var compactPoint: Int?
    /// The last turn's error, as the engine said it («You've hit your 5-hour limit…»), kept until the next message so a
    /// turn that ended in an error still shows why after a relaunch (two of the user's messages at 18:46 got only
    /// the CLI's limit notice, which lived in memory alone; after a restart the chat showed the user's messages and nothing).
    var lastError: String?
    /// The composer's unsent text and attachments; nil when there are none. Optional: older chat files decode unchanged.
    var draft: ChatDraft?
    /// When the app sends «continue» by itself after a usage limit (AutoResume.swift); nil when nothing is pending.
    var autoResume: Date?
    /// A turn ended while the chat was not on the user's screen, and the user has not opened it since (Unread.swift); nil when read,
    /// so a read chat's file carries no key. Optional: older chat files decode unchanged.
    var unread: Bool?
    /// Messages the user sent while a reply ran, with Settings ▸ Chats ▸ Follow-up behavior at Queue: each goes as the next
    /// turn when the running one ends (ChatController, FollowUp). nil when none wait. Optional: older files decode unchanged.
    var queued: [QueuedMessage]?
    /// The folder its turns run in, kept at its first turn (WorkingFolder); nil before that, and in chats from before
    /// the folder was kept, which ran in the default folder (`runFolder`). Optional: older files decode unchanged.
    var folder: String?
    /// A turn runs: written when it starts, gone when it ends as a turn ends (an answer, Stop, an error, a limit). A file
    /// that still says so at launch was cut by Ambo's end (a quit, an update, a crash, a power cut): Interrupted.swift.
    /// Optional, so older files decode unchanged and an older build reading a newer one ignores it.
    var turn: TurnMark?
    /// The last message reached no engine (the CLI could not be started): Try Again sends it, not the app's continue.
    /// nil otherwise; optional, older files decode unchanged.
    var undelivered: Bool?
    /// The user's messages the model has not read yet, as far as its CLI told (Engine.acknowledges): sent during a long
    /// command, they are lost when the CLI's process ends first, so the next message carries them. nil when none;
    /// optional, older files decode unchanged.
    var unseen: [UUID]?
    /// The last turn was cut by Ambo's end and nothing has gone on since: the foot says «Interrupted», with the automatic
    /// continue or a Continue (Interrupted.swift). nil otherwise; optional, older files decode unchanged.
    var interrupted: Bool?
    /// Begun with the messages of another provider's chat, and no session of its own has them yet: the first message takes them
    /// along (ChatController.hand). nil otherwise; optional, older files decode unchanged.
    var handover: Bool?
    /// Ambo's own mark on a chat whose `autoResume` is set (ChatSeal.swift). nil otherwise.
    var seal: String?
    /// When the chat went into Recently Deleted; nil for a chat in the list. Optional: older files decode unchanged.
    var deletedAt: Date?

    var isDeleted: Bool { deletedAt != nil }

    /// Where its engine starts: its own folder, else the working folder now.
    var runFolder: String { folder ?? WorkingFolder.current }

    var isUnread: Bool { unread == true }

    /// A chat with no message yet but something typed in it: the sidebar shows it as a draft.
    var isDraftWithText: Bool { messages.isEmpty && !(draft?.isEmpty ?? true) }

    /// A chat with no message yet is kept (written, listed, not discarded when left) while something is typed in it.
    var isKeptDraft: Bool { isDraftWithText }

    /// The name in the list and the bar: the title, or for a draft its text's first line, as a first message would give.
    var listTitle: String {
        if !title.isEmpty { return title }
        guard messages.isEmpty else { return "" }
        if let d = draft, !d.isEmpty { return Chat.autoTitle(text: d.text, attachments: d.attachments) }
        return ""
    }

    /// The title a first message gives, at once and with no model: the beginning of its first sentence, cut at a word to the length
    /// every title has; a message with no words is named by its first file. A greeting («Hello.») is no subject, so a sentence that
    /// short goes on into the next.
    static func autoTitle(text: String, attachments: [String]) -> String {
        // The first line with words: a first line of spaces alone gave an empty title.
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        var said = line.isEmpty ? attachments.first.map { ($0 as NSString).lastPathComponent } ?? "" : line
        if !line.isEmpty, let end = line.indices.dropFirst(ChatTitler.minImmediateChars).first(where: { i in
            let next = line.index(after: i)
            return ".!?…".contains(line[i]) && next < line.endIndex && line[next] == " "
        }) { said = String(line[...end]) }
        if said.count > 1, said.hasSuffix("."), !said.hasSuffix("..") { said.removeLast() }
        let limit = ChatTitler.maxLength
        guard said.count > limit else { return said }
        let head = String(said.prefix(limit - 1))   // the «…» counts
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
            return String(head[..<space]).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
        }
        return head + "…"
    }

    /// The last message as one line for the sidebar's two-line preview: the text a reader sees, not its Markdown. An
    /// answer that ends with a question shows the question.
    var preview: String {
        if messages.isEmpty, let line = unsent { return line }
        guard let m = previewMessage else { return "" }
        if m.text.isEmpty {
            return m.attachments.count == 1 ? Text.attachment : String(format: Text.attachments, m.attachments.count)
        }
        let whole = PlainText.from(markdown: String(m.text.prefix(3000)), limit: 300)
        // An answer that fits the row shows whole, its question with it; of a longer one the question it waits on.
        // The text itself long, though what is left of its beginning without the code fits.
        return whole.count > AskedQuestion.fits || m.text.utf8.count > 600 ? question ?? whole : whole
    }

    /// What stands unsent in its composer, on one line.
    var unsent: String? {
        guard let d = draft, !d.isEmpty else { return nil }
        if d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return d.attachments.count == 1 ? Text.attachment : String(format: Text.attachments, d.attachments.count)
        }
        // The quotes stand in the text between marks of their own (QuoteText): the user's words first, a quote alone when there are none.
        let pieces = QuoteText.decode(d.text)
        let own = pieces.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
        let words = own.contains { !$0.isWhitespace } ? own : pieces.compactMap { if case .quote(let q) = $0 { q } else { nil } }.joined(separator: "\n")
        return PlainText.from(markdown: String(words.prefix(3000)), limit: 300)
    }

    /// The question the last answer ends with (AskedQuestion.swift), for the row and `ambo-cli list --json`; nil once the
    /// user has written after it, and while a turn runs: a question in an answer being written is not yet its end, and the
    /// row would change under the eye with every sentence.
    var question: String? {
        guard turn == nil, let m = previewMessage, m.role == .assistant, m.auto != true else { return nil }
        return AskedQuestion.text(in: m.text)
    }

    /// The message the preview is made from: the last one that says something.
    var previewMessage: Message? {
        messages.last { $0.kind == nil && !$0.isQuietReply && (!$0.text.isEmpty || !$0.attachments.isEmpty) }
    }

    /// Everything `preview` depends on, cheap to compare (a String's UTF-8 count is stored, not counted): the key under
    /// which Store keeps the preview made.
    var previewKey: PreviewKey {
        if messages.isEmpty, let d = draft, !d.isEmpty { return PreviewKey(draft: d.text, attachments: d.attachments.count) }
        guard let m = previewMessage else { return PreviewKey() }
        return PreviewKey(message: m.id, bytes: m.text.utf8.count, prefix: String(m.text.prefix(64)), attachments: m.attachments.count,
                          over: turn == nil)
    }

    struct PreviewKey: Hashable {
        var draft: String?
        var message: UUID?
        var bytes = 0
        /// A rewrite of the same length (a message replaced in place) still makes a new key in practice.
        var prefix = ""
        var attachments = 0
        /// The turn's end brings the question the answer ends with (`question`).
        var over = false
    }

    /// Where a search finds the chat (ChatSearch.swift); nil when it does not.
    func hit(_ query: String) -> ChatSearch.Hit? {
        ChatSearch.hit(SearchWords(query), title: title, draft: draft?.searched, messages: messages)
    }

    /// The found place for its row (Messages: «matching terms in a conversation are in bold»), cut around the words to
    /// one line, or the file's name; nil when only the title matched.
    func snippet(_ query: String) -> String? {
        guard let h = hit(query), let text = h.text else { return nil }
        return h.file ? text : Self.around(text, SearchWords(query))
    }

    /// The text from a little before the words, on one line, with «…» where it was cut.
    static func around(_ text: String, _ words: SearchWords) -> String {
        let plain = PlainText.from(markdown: text, limit: 100_000)
        var one = plain.components(separatedBy: .newlines).joined(separator: " ")
        // The plain text keeps the first lines of prose and leaves code out: a hit below them or in a code block is
        // shown from the message as written.
        if !words.missing(from: one).isEmpty {
            one = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        guard let r = words.best(in: one) else { return String(one.prefix(300)) }
        let before = one.distance(from: one.startIndex, to: r.lowerBound)
        let lead = 24
        if before <= lead { return String(one.prefix(300)) }
        var start = one.index(r.lowerBound, offsetBy: -lead)
        // From the start of a word.
        if let space = one[start..<r.lowerBound].firstIndex(of: " ") { start = one.index(after: space) }
        return "…" + String(one[start...].prefix(300))
    }

    func matches(_ query: String) -> Bool {
        ChatSearch.found(SearchWords(query), title: title, draft: draft?.searched, messages: messages[...])
    }
}

extension ChatDraft {
    /// What a search reads of it: the text and the names of its files.
    var searched: String { ([text] + attachments.map { ($0 as NSString).lastPathComponent }).joined(separator: "\n") }
}

@MainActor final class Store {
    static let shared = Store()
    /// Posted on every change; userInfo["id"] is the chat's UUID, absent when chats came or went.
    static let didChange = Notification.Name("ambo.store.didChange")

    /// ~/.local/share/ambo; a test copy or a harness takes AMBO_DATA_DIR. The real app never does: `open --env` with a folder
    /// holding a chat due to send would run an agent with Ambo's privacy grants for any local process.
    nonisolated static let root: URL = {
        if EngineBinary.readsStandIns, let d = ProcessInfo.processInfo.environment["AMBO_DATA_DIR"], !d.isEmpty { return URL(fileURLWithPath: d, isDirectory: true) }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share/ambo", isDirectory: true)
    }()
    let dir: URL = Store.root.appendingPathComponent("chats", isDirectory: true)
    private(set) var chats: [UUID: Chat] = [:]
    /// Recently Deleted.
    private(set) var deleted: [UUID: Chat] = [:]
    /// The sessions on the disk that no chat holds (PastSessions.swift), by their own ids: found by a search, read and copied,
    /// never changed and in no list. Every change below goes by them (`update`).
    private(set) var sessions: [UUID: Chat] = [:]
    /// The same, the newest first.
    private(set) var sessionOrder: [UUID] = []
    /// Another number: the sessions are not those of the last look.
    private(set) var sessionsRead = 0
    var looking = false, lookAgain = false, looked = Date.distantPast
    /// Every chat there is, deleted ones too: what still holds a session or a file.
    var all: [Chat] { Array(chats.values) + Array(deleted.values) }
    /// New chats with no message yet: shown; written only once something is typed in them.
    private(set) var drafts: Set<UUID> = []
    private var dirty: Set<UUID> = []
    private var flushScheduled = false
    private let writer = DispatchQueue(label: "ambo.store.writer", qos: .utility)
    /// Chat files found at launch that could not be read (damaged, or written by a newer Ambo): left where they are and told
    /// once (StoreTrouble.swift); before, such a chat was simply missing from the list.
    private(set) var unreadable: [URL] = []
    /// A save failed (a full disk, a lost permission): its reason, until a save works again. Posted as `trouble`.
    private(set) var saveError: String?
    /// The chats folder could be listed at launch. When not (a link to a disk that is away) no chat is known, and no pasted
    /// file may be taken for one that no chat names (sweepPasted).
    private(set) var listed = false
    private var retrying: Set<UUID> = [], failing: Set<UUID> = []
    /// Files of a chat under other names than its own, as found at launch (`load`).
    private var copies: [UUID: [URL]] = [:]
    static let trouble = Notification.Name("AmboStoreTrouble")

    nonisolated static func encode(_ c: Chat) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(c)
    }

    private init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The chats are the person's alone: other accounts of the Mac read nothing here.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Store.root.path)
        load()
    }

    private func load() {
        let found = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        listed = found != nil
        let files = (found ?? []).filter { $0.pathExtension == "json" }
        // Parsed in parallel: a few hundred long chats would hold the launch otherwise.
        let box = Loaded(count: files.count)
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let d = JSONDecoder()
            d.dateDecodingStrategy = .iso8601
            if let data = try? Data(contentsOf: files[i]), let c = try? d.decode(Chat.self, from: data) { box.set(i, c) }
        }
        // A copy of a chat's file under another name in this folder (a Finder duplicate «<id> copy.json», a script's
        // «<id>.bak.json») decodes to the same id. Only the file named by the id is the chat: a stale copy must not
        // stand in for it, be saved over it, or (empty) delete it.
        let names = Set(files.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        let read = Set(box.all.map(\.0))
        unreadable = files.indices.filter { !read.contains($0) }.map { files[$0] }
        for u in unreadable { Diag.log("store.unreadable", ["file": u.lastPathComponent]) }
        for (i, read) in box.all {
            var c = read
            if c.autoResume != nil, !ChatSeal.holds(c) {
                Diag.log("store.unsealed", ["chat": c.id.uuidString])
                c.autoResume = nil
            }
            c.seal = nil
            let name = c.id.uuidString.lowercased()
            if files[i].deletingPathExtension().lastPathComponent.lowercased() != name {
                // A copy under another name («<id> copy.json»): erased with the chat, or it brought the chat back next launch.
                copies[c.id, default: []].append(files[i])
                if names.contains(name) { continue }
            }
            if c.messages.isEmpty {
                // A draft whose text was cleared before a quit: nothing to keep.
                guard c.isKeptDraft else { try? FileManager.default.removeItem(at: files[i]); continue }
                if !c.isDeleted { drafts.insert(c.id) }
            }
            if c.isDeleted { deleted[c.id] = c } else { chats[c.id] = c }
        }
    }

    /// Pasted and uploaded files no chat names any more (its chat was deleted, the chip taken off) go a week after they were
    /// written: nothing removed them. Run once a launch; not while a chat file cannot be read, since it may name some.
    func sweepPasted() {
        guard listed, unreadable.isEmpty else { return }
        let all = self.all
        let dir = Store.root.appendingPathComponent("pasted", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            var named = Set<String>()
            func add(_ paths: [String]) { for p in paths where p.hasPrefix(dir.path) { named.insert((p as NSString).lastPathComponent) } }
            var words = "", encoded = false
            func read(_ t: String?) {
                guard let t, t.contains("/pasted/") else { return }
                words += t + "\n" + (t.contains("%") ? t.replacingOccurrences(of: "%20", with: " ") + "\n" : "")
                if t.contains("%") { encoded = true }
            }
            for c in all {
                add(c.draft?.attachments ?? [])
                read(c.draft?.text)
                for q in c.queued ?? [] { add(q.attachments); read(q.text) }
                for m in c.messages {
                    add(m.attachments)
                    // A picture an answer shows by its path (spaces as %20 in a link), a file a step worked on.
                    read(m.text); read(m.tool?.input); read(m.tool?.output)
                }
            }
            let old = Date().addingTimeInterval(-7 * 86_400)
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let name = f.lastPathComponent
                guard !named.contains(name), !words.contains(name),
                      !encoded || !words.contains(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name),
                      let at = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, at < old else { continue }
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    /// A chat by its id, in the list or in Recently Deleted, or a session a search found.
    func chat(_ id: UUID) -> Chat? { chats[id] ?? deleted[id] ?? sessions[id] }
    func isSession(_ id: UUID) -> Bool { chats[id] == nil && deleted[id] == nil && sessions[id] != nil }

    /// What the last look at the disk found; `held`: taken by a chat while it looked.
    func take(sessions found: [Chat], held: Set<String>) {
        let now = found.filter { !held.contains($0.id.uuidString.lowercased()) }
        let same = now.count == sessionOrder.count && zip(now, sessionOrder).allSatisfy {
            $0.id == $1 && $0.updated == sessions[$1]?.updated && $0.messages.count == sessions[$1]?.messages.count && $0.title == sessions[$1]?.title
        }
        guard !same else { return }
        sessionsRead += 1
        sessions = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        sessionOrder = now.map(\.id)
        post(nil)
    }

    /// Chat.preview, made once for each state of the message it comes from. The phone's list frame and the sidebar take
    /// the preview of every chat on every change, and PlainText runs nine expressions over up to 3000 characters a chat:
    /// seconds of the main thread on a loaded Mac (RemoteSession.sendList, up to 3.9 s in the diag log).
    func preview(_ c: Chat) -> String {
        let key = c.previewKey
        if let p = previews[c.id], p.key == key { return p.text }
        let text = c.preview
        previews[c.id] = (key, text)
        return text
    }
    private var previews: [UUID: (key: Chat.PreviewKey, text: String)] = [:]

    /// A new chat, in memory only until `commit`.
    func newDraft(model: ModelInfo, effort: String) -> Chat {
        let now = Date()
        let c = Chat(id: UUID(), title: "", provider: model.provider, model: model.id, effort: effort, sessionId: nil,
                     pinned: false, created: now, updated: now, messages: [], contextPercent: nil)
        chats[c.id] = c
        drafts.insert(c.id)
        post(nil)
        return c
    }

    func isDraft(_ id: UUID) -> Bool { drafts.contains(id) }
    /// At most this many new chats with text (his word 2026-12-23: 98, a bound nobody meets): New Chat then opens the
    /// oldest of them (MainWindowController.beginNewChat), so nothing typed is thrown away.
    static let maxDrafts = 98

    /// A new chat left with no message and nothing typed goes (its file too, if text once kept it); one with
    /// messages or typed text stays.
    func discardIfDraft(_ id: UUID) {
        guard drafts.contains(id), let c = chats[id], c.messages.isEmpty, !c.isKeptDraft else { return }
        drafts.remove(id)
        chats[id] = nil
        dirty.remove(id)
        owed.remove(id)
        failing.remove(id)
        if failing.isEmpty { saveError = nil }
        let url = file(id)
        writer.async { try? FileManager.default.removeItem(at: url) }
        post(nil)
    }

    /// The composer's unsent text and attachments for a chat, kept with it. A new chat with text is written from now
    /// on and sorts by when it was last typed in.
    func setDraft(_ id: UUID, _ d: ChatDraft) {
        guard let c = chat(id), c.draft ?? ChatDraft(text: "", attachments: []) != d else { return }
        let kept: ChatDraft? = d.isEmpty ? nil : d
        if c.draft == kept { return }
        update(id, save: .soon) {
            $0.draft = kept
            if $0.messages.isEmpty { $0.updated = Date() }
        }
        // A new chat whose text was all erased: its file goes now, the chat itself when it is left.
        if drafts.contains(id), kept == nil, chats[id]?.isKeptDraft != true {
            dirty.remove(id)   // typed and erased within a second: the save still waiting wrote the empty file again
            owed.remove(id)
            let url = file(id)
            writer.async { try? FileManager.default.removeItem(at: url) }
        }
    }

    enum Save { case now, soon, never }

    func update(_ id: UUID, save: Save = .now, notify: Bool = true, _ body: (inout Chat) -> Void) {
        guard !isSession(id), var c = chat(id) else { return }
        let wasDeleted = c.isDeleted
        body(&c)
        c.deletedAt = wasDeleted ? c.deletedAt ?? Date() : nil   // only trash and recover move a chat between the two
        if wasDeleted { deleted[id] = c } else { chats[id] = c }
        if drafts.contains(id), !c.messages.isEmpty { drafts.remove(id) }
        if !drafts.contains(id) || c.isKeptDraft {
            switch save {
            case .now: write(id)
            case .soon: dirty.insert(id); scheduleFlush()
            case .never: break
            }
        }
        if notify { post(id) }
    }

    /// Into Recently Deleted. The chat sleeps there: no unread mark, no continue armed. A turn cut by it says «Interrupted» with
    /// Continue, as one cut by a quit, so a chat brought back goes on from where it stopped.
    func trash(_ id: UUID, now: Date = Date()) {
        guard var c = chats[id] else { return }
        c.deletedAt = now
        c.unread = nil
        c.autoResume = nil
        if c.turn != nil { c.turn = nil; c.interrupted = true }
        chats[id] = nil
        drafts.remove(id)
        deleted[id] = c
        write(id)
        post(nil)
    }

    /// Back in the list, pinned if it was, where its last activity puts it.
    func recover(_ id: UUID) {
        guard var c = deleted[id] else { return }
        c.deletedAt = nil
        deleted[id] = nil
        chats[id] = c
        if c.messages.isEmpty { drafts.insert(id) }
        write(id)
        post(nil)
    }

    /// Gone for good, its file too.
    func erase(_ id: UUID) {
        chats[id] = nil
        deleted[id] = nil
        previews[id] = nil
        drafts.remove(id)
        dirty.remove(id)
        owed.remove(id)
        // A chat that could not be saved and is gone no longer holds the trouble open (the next one would not be told).
        failing.remove(id)
        if failing.isEmpty { saveError = nil }
        let urls = [file(id)] + (copies.removeValue(forKey: id) ?? [])
        writer.async { for url in urls { try? FileManager.default.removeItem(at: url) } }
        post(nil)
    }

    /// Every pending save written before returning (quit).
    func flushAll() {
        // Those whose last save failed too: they wait for their next try, and quitting in those 10 s lost them.
        for id in dirty.union(failing).union(owed) { enqueue(id) }
        dirty.removeAll()
        writer.sync {}
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                let ids = self.dirty
                self.dirty.removeAll()
                for id in ids { self.write(id) }
            }
        }
    }

    /// Chats whose save is on the writer's queue now, and those changed since: one save more follows it, with the newest
    /// state. Each change queued a full copy of its own, and a chat that takes over a second to encode grew that queue
    /// without end; quitting and every message from the phone waited for all of it.
    private var writing: Set<UUID> = [], owed: Set<UUID> = []

    private func write(_ id: UUID) {
        dirty.remove(id)
        if writing.contains(id) { owed.insert(id) } else { enqueue(id) }
    }

    private func enqueue(_ id: UUID) {
        owed.remove(id)
        guard let c = chat(id) else { return }
        writing.insert(id)
        let url = file(id)
        // Encoded on the writer's queue: a long chat's JSON is megabytes, made once a second while it streams.
        writer.async {
            do {
                try Self.encode(ChatSeal.sealed(c)).write(to: url, options: .atomic)
                DispatchQueue.main.async { MainActor.assumeIsolated { Store.shared.saved(id, nil) } }
            } catch {
                let why = error.localizedDescription
                DispatchQueue.main.async { MainActor.assumeIsolated { Store.shared.saved(id, why) } }
            }
        }
    }

    /// A save's outcome: a failed one is tried again every 10 s, and the first failure is told.
    private func saved(_ id: UUID, _ error: String?) {
        writing.remove(id)
        if owed.contains(id) { enqueue(id) }
        guard let error else {
            // Told again only after every chat that failed is saved: one good save of another made the alert come back every 10 s.
            failing.remove(id)
            if failing.isEmpty, saveError != nil { saveError = nil }
            return
        }
        // Erased or discarded before its failure came back: nothing of it is left to save, and kept in `failing` it held
        // the trouble open for good (the next real failure was never told).
        guard chat(id) != nil else { return }
        failing.insert(id)
        let first = saveError == nil
        saveError = error
        // One try waiting for each chat: every failed save of a chat being written started a chain of its own.
        if chat(id) != nil, retrying.insert(id).inserted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                MainActor.assumeIsolated {
                    Store.shared.retrying.remove(id)
                    if Store.shared.chat(id) != nil { Store.shared.write(id) } else { Store.shared.saved(id, nil) }
                }
            }
        }
        guard first else { return }
        Diag.log("store.saveFailed", ["chat": id.uuidString, "error": error])
        NotificationCenter.default.post(name: Self.trouble, object: nil)
    }

    private func file(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString.lowercased() + ".json") }

    private func post(_ id: UUID?) {
        var info: [String: Any] = [:]
        if let id {
            info["id"] = id
        }
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: info.isEmpty ? nil : info)
    }
}

/// Chats decoded on several threads at launch. Unchecked: every access holds `lock`, and `all` is read only after
/// concurrentPerform has returned.
private final class Loaded: @unchecked Sendable { // safe: every access holds `lock`
    private let lock = NSLock()
    private var items: [Chat?]
    init(count: Int) { items = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ c: Chat) { lock.withLock { items[i] = c } }
    /// Each decoded chat with the index of its file.
    var all: [(Int, Chat)] { lock.withLock { items.enumerated().compactMap { e in e.element.map { (e.offset, $0) } } } }
}

/// Markdown as the reader sees it, on one line: no fences or language tags, list and quote marks, headings, emphasis
/// marks, backticks or link addresses. Code is left out when there is prose beside it.
enum PlainText {
    private static let inline: [(NSRegularExpression, String)] = [
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),          // images: alt text
        (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),           // links: their text
        (#"\[([^\]]+)\]\[[^\]]*\]"#, "$1"),          // reference links
        (#"<(https?://[^>]+)>"#, "$1"),                   // autolinks
        (#"</?[A-Za-z][^>]*>"#, " "),                     // inline HTML
        (#"(\*\*|__|~~)(.+?)\1"#, "$2"),               // strong, strike
        (#"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])"#, "$1"), // emphasis
        (#"`+"#, ""),                                     // code spans
    ].compactMap { p in (try? NSRegularExpression(pattern: p.0)).map { ($0, p.1) } }
    private static let lead = try? NSRegularExpression(
        pattern: #"^\s*(?:>\s*)*(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|\d{1,3}[.)]\s+)?"#)

    static func from(markdown: String, limit: Int) -> String {
        var prose: [String] = [], code: [String] = []
        var fence: String?
        // At most 3000 characters of a line: the expressions below take seconds on one of 100 KB (JSON on one line).
        for raw in (markdown.utf8.contains(13) ? markdown.replacingOccurrences(of: "\r\n", with: "\n") : markdown).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw.prefix(3000))
            let t = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if t.hasPrefix(f) { fence = nil } else { code.append(t) }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence = String(t.prefix(3)); continue }
            if t.isEmpty { continue }
            // Rules and table separators carry no words.
            if t.allSatisfy({ "-*_= ".contains($0) }) && t.count >= 3 { continue }
            if t.hasPrefix("|") && t.allSatisfy({ "|-: ".contains($0) }) { continue }
            var l = line as NSString
            if let lead, let m = lead.firstMatch(in: line, range: NSRange(location: 0, length: l.length)) {
                l = l.replacingCharacters(in: m.range, with: "") as NSString
            }
            var s = l as String
            if s.hasPrefix("|") { s = s.replacingOccurrences(of: "|", with: " ") }
            for (re, tpl) in inline {
                s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: tpl)
            }
            prose.append(s)
            if prose.count > 12 { break }
        }
        let words = (prose.isEmpty ? code : prose).joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return words.count > limit ? String(words.prefix(limit)) : words
    }
}
