// Reads which models each provider offers now from its own CLI, for the composer's picker and
// Settings ▸ Models (ComposerCatalog.swift keeps and parses the lists). Both routes ask the CLI only, never an API of
// the app's own, and run no model turn (measured 2026-12-10):
// - Claude Code 2.1.332: the stream-json `initialize` control request, the one the Agent SDK sends for
//   supportedModels(): `claude -p --input-format stream-json --output-format stream-json --verbose
//   --no-session-persistence --setting-sources project` from /tmp with that one line on stdin answers a single
//   control_response (models with aliases, resolved ids, display names, effort levels) and exits when stdin closes,
//   ~1 s, no turn and no result line, so 0 tokens; no transcript is written and the user's hooks do not run (the same flags
//   as the /usage read in Usage.swift). `claude --help` has no list command; /model is the interactive form of this list.
// - Antigravity 1.5.25: `agy models` («List available models», ~1.6 s), one «id<TAB>name» line per model and effort,
//   the same ids ACP's session/new returns as availableModels.
// - Codex 0.177.0: `codex app-server`'s account/read and model/list in one short conversation (CodexCLI.swift), ~1 s,
//   no turn. model/list answers without a sign-in, but Codex is offered only with one: signed out, its list is empty,
//   so the picker and Settings have no Codex rows (measured 2026-12-13).
// Read at launch, once a day after, and when Settings opens (at most once a minute); off the main thread, so nothing
// waits for it. A failed read keeps the last list (diag models.fail). A test copy reads the real CLIs only with
// AMBO_LIVE_MODELS=1; AMBO_CLAUDE_MODELS / AMBO_AGY_MODELS point any copy at stand-in scripts (run with no arguments,
// Claude's with the request on stdin), AMBO_CODEX_BIN at a stand-in app-server.
import AppKit

@MainActor final class ModelDiscovery {
    static let shared = ModelDiscovery()
    static let maxAge: TimeInterval = 24 * 3600
    private static let request = Data((#"{"type":"control_request","request_id":"ambo-models","request":{"subtype":"initialize"}}"# + "\n").utf8)

    private var running: Set<Provider> = []
    private var attempted: [Provider: Date] = [:]
    private var timer: Timer?
    private var activeToken: NSObjectProtocol?

    /// Reads both lists now, then once a day (checked hourly and when the app comes forward: a sleeping Mac skips timers).
    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(ifOlderThan: Self.maxAge) } }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        timer = t
        activeToken = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(ifOlderThan: Self.maxAge) }
        }
        refresh()
    }

    func refresh(ifOlderThan age: TimeInterval = 0) {
        for p in Provider.allCases { refresh(p, ifOlderThan: age) }
    }

    private func command(_ p: Provider) -> (path: String, args: [String], stdin: Data?)? {
        let env = EngineBinary.readsStandIns ? ProcessInfo.processInfo.environment : [:]
        if let s = env[p == .claude ? "AMBO_CLAUDE_MODELS" : "AMBO_AGY_MODELS"], !s.isEmpty { return (s, [], p == .claude ? Self.request : nil) }
        if TestBuild.on, env["AMBO_LIVE_MODELS"] != "1" { return nil }
        switch p {
        case .claude:
            return EngineBinary.claude().map {
                ($0, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                      "--no-session-persistence", "--setting-sources", "project"], Self.request)
            }
        case .gemini:
            return EngineBinary.agy().map { ($0, ["models"], nil) }
        case .codex:
            return nil  // refreshCodex: a conversation, not a command
        }
    }

    /// The provider was just installed or signed in: its list, empty until now, is asked for again.
    func connected(_ p: Provider) {
        attempted[p] = nil
        refresh(p, ifOlderThan: 0)
    }

    private func refresh(_ p: Provider, ifOlderThan age: TimeInterval) {
        let now = Date()
        // A date ahead of now was written while the clock was wrong.
        if let f = ModelList.shared.fetched(p), (0..<max(age, .ulpOfOne)).contains(now.timeIntervalSince(f)) { return }
        // Settings opened twice in a row asks once.
        if let a = attempted[p], now.timeIntervalSince(a) < 60 { return }
        if p == .codex { refreshCodex(at: now); return }
        guard !running.contains(p), let cmd = command(p) else { return }
        running.insert(p)
        attempted[p] = now
        Task.detached(priority: .utility) { [weak self] in
            // agy treats its working folder as a workspace; /tmp needs none, and Claude Code finds no project settings there.
            let out = OneShot.run(cmd.path, cmd.args, stdin: cmd.stdin, environment: p == .claude ? EngineEnvironment.claude : EngineEnvironment.base,
                                  // Not /tmp for Claude Code: it takes a project's settings from the folder, hooks too, and /tmp is every account's.
                                  cwd: p == .claude ? NSTemporaryDirectory() : "/tmp", timeout: 30)
            let list = out.flatMap { $0.status == 0 ? (p == .claude ? ModelParse.claude($0.stdout) : ModelParse.antigravity($0.stdout)) : nil }
            await MainActor.run {
                guard let self else { return }
                self.running.remove(p)
                guard let list else {
                    Diag.log("models.fail", ["provider": p.rawValue,
                                             "answer": out.map { "status \($0.status): " + String(decoding: $0.stdout.prefix(200), as: UTF8.self) }
                                                 ?? "no answer (did not start or timed out)"])
                    return
                }
                Self.apply(p, list)
            }
        }
    }

    /// A provider's fresh list kept, and the pickers told. A provider connected for the first time (no models before,
    /// some now: installed and signed in on this Mac from Settings ▸ Accounts) gets its first model shown, so it is in
    /// the picker at once; later new models of a provider come as the Newer models rule says (Settings ▸ Models,
    /// ComposerPicker.swift: replace, add as new, or add unchecked).
    static func apply(_ p: Provider, _ list: [ModelInfo]) {
        let before = Catalog.models(of: p)
        guard ModelList.shared.set(p, list) else { return }
        var prefs = Catalog.prefs
        // «Add as New» and «Add Unchecked» leave the person on the older version, and so new chats too: their row's name now
        // means the newer one, and unchecked, it left them on the first model of the picker.
        let last = Catalog.canonical(UserDefaults.standard.string(forKey: "lastModel") ?? Catalog.defaultModel)
        if prefs.rule != .replace, let was = before.first(where: { $0.id == last && $0.latest }), let old = was.resolved ?? was.wire,
           let now = list.first(where: { $0.id == last && $0.latest }), now.resolved != old, let kept = list.first(where: { $0.id == old || $0.wire == old }) {
            UserDefaults.standard.set(kept.id, forKey: "lastModel")
        }
        let (absorbed, fresh) = Catalog.lineup.absorbing(old: before, new: list, rule: prefs.rule)
        if absorbed != Catalog.lineup { Catalog.lineup = absorbed }
        if !fresh.isEmpty {
            for id in fresh { prefs.fresh[id] = Date() }
            Catalog.prefs = prefs
        }
        if before.isEmpty, !list.isEmpty {
            var l = Catalog.lineup
            if !list.contains(where: { l.isShown($0.id) }), let first = Catalog.arranged.first(where: { $0.provider == p }) {
                l.setShown(first.id, true, in: Catalog.models)
                Catalog.lineup = l
            }
        }
        NotificationCenter.default.post(name: Catalog.lineupChanged, object: nil)
    }

    /// Codex: account/read and model/list in one app-server run. Not installed or not signed in, its list is empty (no
    /// Codex rows anywhere, never an error); a run that fails keeps the last list.
    private func refreshCodex(at now: Date) {
        let env = ProcessInfo.processInfo.environment
        if TestBuild.on, env["AMBO_LIVE_MODELS"] != "1", (env["AMBO_CODEX_BIN"] ?? "").isEmpty { return }
        guard !running.contains(.codex) else { return }
        guard let binary = EngineBinary.codex() else {
            CodexCLI.signedIn = false
            CodexCLI.account = nil
            UsageLimits.codex.clear()
            Self.apply(.codex, [])
            return
        }
        running.insert(.codex)
        attempted[.codex] = now
        Task.detached(priority: .utility) { [weak self] in
            let answers = CodexAsk.run(binary, [("account/read", Data("{}".utf8)), ("model/list", CodexAsk.params(["includeHidden": true, "limit": 200]))],
                                       timeout: 30)
            let account = CodexAccount((answers?[0]).flatMap(CodexAsk.result))
            let list = (answers?[1]).flatMap(CodexAsk.result).flatMap(ModelParse.codex)
            let failure = answers == nil ? "no answer (did not start or timed out)"
                : (answers?[1]).flatMap(CodexAsk.error) ?? (answers?[0]).flatMap(CodexAsk.error)
            await MainActor.run {
                guard let self else { return }
                self.running.remove(.codex)
                guard let account, let models = account.signedIn ? list : [] else {
                    Diag.log("models.fail", ["provider": "codex", "answer": failure ?? "no list"])
                    return
                }
                CodexCLI.signedIn = account.signedIn
                CodexCLI.account = account.signedIn ? account.description : nil
                // Signed in: its limits can be read now (UsageLimits asks Codex only with a sign-in).
                if account.signedIn { UsageLimits.codex.refresh(ifOlderThan: 60) } else { UsageLimits.codex.clear() }
                Self.apply(.codex, models)
            }
        }
    }
}
