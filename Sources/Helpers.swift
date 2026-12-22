// The helpers a chat's turn starts: a click on «Waiting for N agents» lists them and the background commands, what each does
// now. A statement, nothing to open (his word 2026-12-19; until then a helper opened as a read-only chat).
//
// One source, the disk: Claude Code writes each helper's own transcript and a meta file beside the session's
// (ClaudeFiles.swift, measured), the same for a running chat and after a relaunch. The
// stream only says when to look (a turn runs, background tasks change).
//
// What costs what:
// - A chat's helpers are looked for only while it works and is shown (in a pane, on the phone):
//   every two seconds its folder's meta files are listed (cached between reads) and the tails of the running ones read
//   (the last 256 KB, re-read only when the file grew), all off the main thread. A chat with forty helpers over its life
//   costs nothing while idle, and nothing but a directory listing while it works.
//
// A helper runs while its session works (the chat's turn or its background tasks), its meta file says neither finished
// nor stopped, and its transcript's last answer has not ended the turn. One that finished in this stretch of work stays
// in its chat's list with a check mark until the stretch ends; one cut off with its session (the app quit) reads Stopped.
// Gemini and Codex report no helpers (agy over ACP, Codex's app-server): nothing here is theirs, and nothing is named
// for Claude but the file reader.
import AppKit
import CryptoKit

private enum Text {
    static let done = "Done"
    static let stopped = "Stopped"
    static let agent = "Agent"
    static let command = "Command"
    static let task = "Task"
}

@MainActor final class Helpers {
    static let shared = Helpers()
    /// A chat's helpers changed (their list, what one does now): userInfo["chat"] is the chat whose session they are.
    static let changed = Notification.Name("ambo.helpers.changed")

    /// One helper as the lists show it.
    struct Item: Equatable {
        var id: UUID
        var file: HelperFile
        var tail: HelperTail?
        var running: Bool
        /// 0 for a chat's own helper, 1 for a helper's helper, and so on.
        var depth: Int
    }

    /// A chat whose helpers are being looked at.
    private struct Watch {
        var folder: String
        var cwd: String
        var items: [Item] = []
        /// Agent ids seen running in this stretch: they stay listed once done.
        var seen: Set<String> = []
        var scanning = false
    }
    private var watches: [UUID: Watch] = [:]
    private var timer: Timer?
    private var token: NSObjectProtocol?
    /// How often a watched chat's folder is read: a new helper shows within this, and its «now» moves this often.
    static let interval: TimeInterval = 2

    private init() {
        token = NotificationCenter.default.addObserver(forName: ChatController.statusChanged, object: nil, queue: .main) { n in
            guard let id = n.userInfo?["id"] as? UUID else { return }
            MainActor.assumeIsolated { Helpers.shared.evaluate(id) }
        }
    }

    // MARK: whose and where

    /// A helper's chat id, the same for the same helper in every run of the app (the lists' key).
    nonisolated static func id(folder: String, agentId: String) -> UUID {
        let d = Array(SHA256.hash(data: Data((folder + "/" + agentId).utf8)))
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], (d[6] & 0x0F) | 0x50, d[7], (d[8] & 0x3F) | 0x80, d[9], d[10],
                           d[11], d[12], d[13], d[14], d[15]))
    }

    /// The session's helpers folder and working folder, for a chat on Claude that has a session.
    private var places: [String: String] = [:]
    func place(_ chat: UUID) -> (folder: String, cwd: String)? {
        guard let c = Store.shared.chat(chat), c.provider == .claude, let sid = c.sessionId else { return nil }
        let cwd = c.runFolder
        if let f = places[sid] { return (f, cwd) }
        guard let f = ClaudeSubagents.folder(sessionId: sid, cwd: cwd) else { return nil }
        // The transcript's place is settled once it exists (before that, ClaudeRegistry gives the expected one).
        if FileManager.default.fileExists(atPath: (f as NSString).deletingLastPathComponent + ".jsonl") { places[sid] = f }
        return (f, cwd)
    }

    // MARK: the lists

    /// What runs under a chat now, and what finished in this stretch of work: its helpers in the order they started, each
    /// helper's own right after it.
    func items(of chat: UUID) -> [Item] { watches[chat]?.items ?? [] }

    /// The live line opens a list: helpers ran in this stretch, or background tasks run.
    func hasList(_ chat: UUID) -> Bool { !items(of: chat).isEmpty }

    /// What a running helper does now  («Running · swift build»); a finished one
    /// «Done» and its last words; nil when nothing is known.
    static func now(_ i: Item) -> String {
        let t = i.tail
        if i.running {
            if let s = t?.step { return ChatStatus.Words.running + " · " + (s.detail.isEmpty ? s.verb : s.detail) }
            if t?.thinking == true { return ChatStatus.Words.thinking }
            if let said = t?.said { return ChatStatus.Words.working + " · " + PlainText.from(markdown: said, limit: 200) }
            return ChatStatus.Words.working
        }
        let word = i.file.finished || t?.ended == true ? Text.done : Text.stopped
        return t?.said.map { word + " · " + PlainText.from(markdown: $0, limit: 200) } ?? word
    }

    /// The step's row while its helper runs: what it does now; nil otherwise (the row stays as it is).
    func stepNow(_ step: String, in chat: UUID) -> String? {
        guard let i = items(of: chat).first(where: { $0.file.toolUseId == step }), i.running else { return nil }
        return Self.now(i)
    }

    /// The model it runs on, as the lists name one: its transcript's model, else the alias it was asked for.
    static func modelName(_ i: Item) -> String {
        if let m = i.tail?.model {
            var c = Chat(id: i.id, title: "", provider: .claude, model: Catalog.canonical(m), effort: "", sessionId: nil, pinned: false,
                         created: i.file.created, updated: i.file.created, messages: [], contextPercent: nil)
            if Catalog.model(c.model) == nil { c.model = m }
            return ModelNames.shown(c.model)
        }
        return i.file.model.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
    }

    /// A background task's kind in a word: a subagent, a background command; anything newer by its own name.
    static func kindWord(_ kind: String) -> String {
        switch kind {
        case "local_agent", "remote_agent": return Text.agent
        case "local_bash": return Text.command
        default:
            let w = kind.replacingOccurrences(of: "local_", with: "").replacingOccurrences(of: "_", with: " ")
            return w.isEmpty ? Text.task : w.prefix(1).uppercased() + w.dropFirst()
        }
    }

    // MARK: watching

    /// A chat was shown or left (a pane, the phone): its helpers are looked at while it shows.
    func shownChanged(_ id: UUID) { evaluate(id) }

    /// The chat's session got its id (ChatController, `.session`): its helpers' folder is known from now.
    func sessionChanged(_ id: UUID) { evaluate(id) }

    /// Its session's helpers are being looked at (the self-test says so when none is listed).
    func isWatched(_ chat: UUID) -> Bool { watches[chat] != nil }

    /// Whether a session's chat is watched: it works and is shown.
    private func evaluate(_ r: UUID) {
        let ctl = Chats.shared.existing(r)
        if ctl?.working == true, ctl?.isShown == true, let p = place(r) {
            // The session was lost and begun anew: its helpers are in another folder.
            if watches[r] == nil || watches[r]?.folder != p.folder {
                watches[r] = Watch(folder: p.folder, cwd: p.cwd)
                startTimer()
            }
            scan(r)
        } else if let w = watches.removeValue(forKey: r) {
            // The stretch of work is over, or nothing shows it: its list empties (a list open on it closes).
            if !w.items.isEmpty { post(r) }
            if watches.isEmpty { timer?.invalidate(); timer = nil }
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { for r in Helpers.shared.watches.keys { Helpers.shared.scan(r) } }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The folder read off the main thread: every helper's meta, the tails of those not finished, and of the finished
    /// ones once (the index keeps them until the file changes).
    private func scan(_ r: UUID) {
        guard var w = watches[r], !w.scanning else { return }
        w.scanning = true
        watches[r] = w
        let folder = w.folder, cwd = w.cwd
        Task.detached(priority: .utility) {
            let files = HelperIndex.shared.files(folder, fresh: 0)
            var tails: [String: HelperTail] = [:]
            for f in files { if let t = HelperIndex.shared.tail(f.transcript, cwd: cwd) { tails[f.agentId] = t } }
            let found = files, read = tails
            await MainActor.run { Helpers.shared.scanned(r, files: found, tails: read) }
        }
    }

    private func scanned(_ r: UUID, files: [HelperFile], tails: [String: HelperTail]) {
        guard var w = watches[r] else { return }
        w.scanning = false
        let ctl = Chats.shared.existing(r)
        let working = ctl?.working ?? false
        let since = ctl?.stretchStart ?? .distantFuture
        var kept: [HelperFile] = []
        for f in files {
            let t = tails[f.agentId]
            let running = working && !f.finished && !f.stopped && !(t?.ended ?? false)
            if running { w.seen.insert(f.agentId) }
            // Started in this stretch (a second's slack: the meta file's birth and the stretch's start are two clocks).
            if running || w.seen.contains(f.agentId) || f.created >= since.addingTimeInterval(-1) { kept.append(f) }
        }
        // Each helper's own right after it, in the order they started.
        let byParent = Dictionary(grouping: kept) { $0.parentAgentId ?? "" }
        let ids = Set(kept.map(\.agentId))
        var items: [Item] = []
        func add(_ f: HelperFile, depth: Int) {
            let id = Self.id(folder: w.folder, agentId: f.agentId)
            let t = tails[f.agentId]
            items.append(Item(id: id, file: f, tail: t, running: working && !f.finished && !f.stopped && !(t?.ended ?? false), depth: depth))
            for c in byParent[f.agentId] ?? [] { add(c, depth: depth + 1) }
        }
        for f in kept where f.parentAgentId.map({ !ids.contains($0) }) ?? true { add(f, depth: f.parentAgentId == nil ? 0 : 1) }
        let changed = items != w.items
        w.items = items
        watches[r] = w
        if changed { post(r) }
    }

    private func post(_ r: UUID) {
        Chats.shared.existing(r)?.helpersChanged()
        NotificationCenter.default.post(name: Self.changed, object: self, userInfo: ["chat": r])
    }

}

// MARK: - The list behind a chat's live line

/// What runs under a chat (AgentList.swift): its helpers, live, a check mark on those
/// finished in this stretch; then its background commands as plain rows (Claude Code's background tasks that are not a
/// helper with a transcript). No Clear: the list empties itself when the stretch of work ends.
@MainActor final class HelperList: AgentListSource {
    let chat: UUID
    init(chat: UUID) { self.chat = chat }

    private var helpers: [Helpers.Item] { Helpers.shared.items(of: chat) }
    /// Background tasks of the chat that are not helpers listed above (commands, a helper whose transcript is gone).
    private var commands: [BackgroundTask] {
        let known = Set(Helpers.shared.items(of: chat).map(\.file.agentId))
        return (Chats.shared.existing(chat)?.backgroundTasks ?? []).filter { !known.contains($0.id) }
    }

    var ids: [String] { helpers.map { "h:" + $0.id.uuidString } + commands.map { "c:" + $0.id } }
    var changed: [Notification.Name] { [Helpers.changed, ChatController.statusChanged] }

    func row(_ key: String) -> AgentRowData? {
        if key.hasPrefix("h:"), let i = helpers.first(where: { "h:" + $0.id.uuidString == key }) {
            let time = i.running ? AgentRowView.elapsed(Date().timeIntervalSince(i.file.created))
                                 : ChatRowView.when(i.tail?.modified ?? i.file.created)
            let kind = [i.file.agentType, Helpers.modelName(i)].filter { !$0.isEmpty }.joined(separator: " · ")
            return AgentRowData(running: i.running, title: i.file.title, time: time, now: Helpers.now(i), kind: kind, indent: i.depth)
        }
        if key.hasPrefix("c:"), let t = commands.first(where: { "c:" + $0.id == key }) {
            let parent = t.parent.flatMap { p in helpers.first { $0.file.agentId == p } }
            return AgentRowData(running: true, title: t.title, time: AgentRowView.elapsed(Date().timeIntervalSince(t.since)),
                                now: Helpers.kindWord(t.kind), kind: "", indent: parent.map { $0.depth + 1 } ?? 0, plain: true)
        }
        return nil
    }

    /// Nothing left to list: the popover closes itself.
    var isEmpty: Bool { ids.isEmpty }
}
