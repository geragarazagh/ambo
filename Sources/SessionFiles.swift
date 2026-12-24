// Deleted for good means deleted (his word 2026-12-19): a chat that leaves Recently Deleted (by hand, or its 30 days over) takes the session its agent keeps on disk with it, so
// nothing lives on where nobody sees it.
// - Claude Code has no command for one session (`claude purge` takes a whole project), so the files named by the session's id in
//   its folder go: the transcript, its folder (helpers, tool results), file history and the rest of its documented places
//   (code.claude.com/docs/en/claude-directory, read 2026-12-19). Only a real session id (a UUID) is ever looked for.
// - Antigravity: `agy conversations clean --yes ID` (flags first: after the id they are read as ids). Codex: `thread/delete` of its app-server.
// Five seconds after: the chat's process is ended first (SIGTERM, SIGKILL after 2 s), or it would write its files again. (Nine until
// 2026-12-20, the time for an Undo; Recently Deleted is that now.) What was not done before a quit is done at the next launch. A chat in
// Recently Deleted keeps its session; one the agent itself cleared away meanwhile (Claude Code drops transcripts 30 days old) is given
// the conversation in a new session when it goes on (EngineConfig.conversation).
import Foundation

@MainActor enum SessionFiles {
    /// `chat`: a session the chat had before its current one (a fresh one replaced it), kept until that chat goes for good
    /// (due in the distant future until then).
    private struct Doomed: Codable { var provider: Provider; var session: String; var due: Date; var tries = 0; var chat: UUID? = nil }
    /// Being deleted now.
    private static var running: Set<String> = []
    /// A CLI that refuses (not signed in, offline) is asked again at every launch and delete for this long, then left
    /// with a line in the log. Three tries used to be the bound, and three deletes on a day without network were enough
    /// to leave the session on disk for good.
    private static let keepTrying: TimeInterval = 30 * 86_400
    // nosemgrep (the name of a settings key, not a secret)
    private static let key = "sessionsToDelete"
    private static let grace: TimeInterval = 5

    private static var doomed: [Doomed] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Doomed].self, from: $0) } ?? [] }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: key) }
    }

    /// Sessions a chat had, or that are on their way off the disk: no search shows them (PastSessions.swift).
    /// `outside`: asked by ambo-cli, whose own settings are not the app's.
    static func known(outside: Bool = false) -> [String] {
        guard outside else { return doomed.map(\.session) }
        return (Pref.value(key) as? Data).flatMap { try? JSONDecoder().decode([Doomed].self, from: $0) }?.map(\.session) ?? []
    }

    /// The chat is gone for good.
    static func erased(_ c: Chat) {
        let due = Date().addingTimeInterval(grace)
        var l = doomed
        // The sessions it had before the current one go with it.
        for i in l.indices where l[i].chat == c.id { l[i].due = due; l[i].chat = nil }
        if let s = c.sessionId, !s.isEmpty {
            l.removeAll { $0.session == s }
            l.append(Doomed(provider: c.provider, session: s, due: due))
        }
        guard l.contains(where: { $0.due == due }) else { return }
        doomed = l
        DispatchQueue.main.asyncAfter(deadline: .now() + grace + 0.1) { MainActor.assumeIsolated { sweep() } }
    }

    /// The chat went on in a fresh session (Choose Folder, its saved one gone): the old one is kept for it, and goes when the
    /// chat goes for good.
    static func replaced(provider: Provider, session: String, chat: UUID) {
        guard !session.isEmpty, !doomed.contains(where: { $0.session == session }) else { return }
        doomed.append(Doomed(provider: provider, session: session, due: .distantFuture, chat: chat))
    }

    /// A conversation the CLI kept for a request of the app's own (an Antigravity title) that its CLI did not clear at
    /// once: deleted as an erased chat's session is, tried again at the next launches.
    static func forgetLater(_ provider: Provider, session: String) {
        guard !session.isEmpty, !doomed.contains(where: { $0.session == session }) else { return }
        doomed.append(Doomed(provider: provider, session: session, due: Date()))
        sweep()
    }

    /// Deletes what is due; also at launch, for a quit that came first.
    static func sweep() {
        // An entry leaves the list once its files are gone, so a quit in the middle loses nothing.
        let now = Date(), due = doomed.filter { $0.due <= now && !running.contains($0.session) }
        let held = Set(Store.shared.all.compactMap(\.sessionId))
        for d in due {
            if held.contains(d.session) { doomed.removeAll { $0.session == d.session }; continue }   // another chat holds it
            running.insert(d.session)
            let knows = EngineEnvironment.answered || TestBuild.on
            let claude = claudeRoot, agy = TestBuild.on ? nil : EngineBinary.agy(), codex = TestBuild.on ? nil : EngineBinary.codex()
            Task.detached(priority: .utility) {
                // What it spent is counted first and filed right after: the figures outlive the session (his word 2026-12-19).
                // Codex's tokens are not in the history (UsageHistory.defaultSources), only its limits.
                _ = await UsageHistory.shared.summary(since: .distantFuture)
                let ok = switch d.provider {
                // Under the fallback environment a CLAUDE_CONFIG_DIR of the person's is not known: tried again until the shell answers.
                case .claude: (claude.map { deleteClaude(d.session, root: $0) } ?? false) && knows
                case .gemini: agy.map { deleteAntigravity(d.session, agy: $0) } ?? false
                case .codex: codex.flatMap { ACPOnce.run($0, arguments: ["app-server"], cwd: NSTemporaryDirectory(),
                                                         initialize: SlashCatalog.codexInitialize, initialized: true,
                                                         requests: [("thread/delete", ["threadId": d.session])]) }?.results.first.flatMap { $0 } != nil
                }
                _ = await UsageHistory.shared.summary(since: .distantFuture)
                Diag.log("session.delete", ["provider": d.provider.rawValue, "session": d.session, "ok": ok])
                await MainActor.run {
                    running.remove(d.session)
                    defer { Store.shared.lookAtSessions() }   // its words leave the search's file too
                    var l = doomed
                    if let i = l.firstIndex(where: { $0.session == d.session }) {
                        l[i].tries += 1
                        let late = Date().timeIntervalSince(l[i].due) > keepTrying
                        if late, !ok { Diag.log("session.delete.givenUp", ["provider": d.provider.rawValue, "session": d.session, "tries": l[i].tries]) }
                        // Given up, it stays named here for ever: its chat is gone for good, so no search may bring its words back.
                        if ok { l.remove(at: i) } else if late { l[i].due = .distantFuture }
                        doomed = l
                    }
                }
            }
        }
    }

    /// Claude Code's folder; a test copy only touches the one it was given.
    private static var claudeRoot: String? {
        if TestBuild.on, (ProcessInfo.processInfo.environment["AMBO_CLAUDE_DIR"] ?? "").isEmpty { return nil }
        return ClaudeRegistry.root
    }

    /// Every file and folder of one Claude Code session; false when the id is not one or its transcript stayed.
    nonisolated static func deleteClaude(_ session: String, root: String) -> Bool {
        guard let id = UUID(uuidString: session)?.uuidString.lowercased(), session.lowercased() == id else { return false }
        let fm = FileManager.default
        func clear(_ dir: String) {
            // «<id>-agent-<id>.json» in todos: the id is a whole UUID, so its prefix names no other session.
            for n in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where n == id || n.hasPrefix(id + ".") || n.hasPrefix(id + "-") {
                try? fm.removeItem(atPath: dir + "/" + n)
            }
        }
        let projects = root + "/projects"
        let found = try? fm.contentsOfDirectory(atPath: projects)
        let slugs = found ?? []
        for s in slugs { clear(projects + "/" + s) }
        for d in ["file-history", "session-env", "tasks", "todos", "debug", "dev-mods", "uploads", "image-cache"] { clear(root + "/" + d) }
        guard found != nil || !fm.fileExists(atPath: projects) else { return false }
        return !slugs.contains { fm.fileExists(atPath: projects + "/" + $0 + "/" + id + ".jsonl") }
    }

    /// agy's own command removes the conversation and leaves the folder its steps and files are in (measured 2026-12-19, 85 of 89).
    nonisolated private static func deleteAntigravity(_ session: String, agy: String) -> Bool {
        guard let id = UUID(uuidString: session)?.uuidString.lowercased(), session.lowercased() == id else { return false }
        // The folder goes whatever the command says: one that refuses (the conversation already gone) left it for good.
        removeBrain(id)
        return run(agy, ["conversations", "clean", "--yes", id])
    }

    /// The folder agy keeps a conversation's steps and files in, which its own clean leaves.
    nonisolated static func removeBrain(_ session: String) {
        guard let id = UUID(uuidString: session)?.uuidString.lowercased(), session.lowercased() == id else { return }
        try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/.gemini/antigravity-cli/brain/" + id)
    }

    nonisolated private static func run(_ binary: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = args
        p.environment = EngineEnvironment.base
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let pid = p.processIdentifier
        let killer = DispatchWorkItem { if p.isRunning { kill(pid, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: killer)
        p.waitUntilExit()
        killer.cancel()
        return p.terminationStatus == 0
    }
}
