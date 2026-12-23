// Stand-in for Sources/Engine.swift while the engines helper writes it: the contract's types, and a fake engine that
// streams canned Markdown with delays, breaks once as after a tool call, reports context and a title, and obeys
// interrupt and steering. Built only by `STUBS=1 ./build` or when Sources/Engine.swift is missing.
import Foundation

struct EngineConfig: Sendable {
    var provider: Provider
    var model: String
    var effort: String
    var cwd: String
    var resumeSessionId: String?
    var handover: HandoverText? = nil
    var conversation: (@MainActor @Sendable () -> String?)? = nil
    var title: (@MainActor @Sendable () -> String)? = nil
}
/// As Sources/Engine.swift's (a switch of provider's handover, put before the first message).
struct HandoverText: Sendable, Equatable {
    static func prefixed(_ content: String, with block: String) -> String { block + "\n\n" + content }
    var missed: String
    var whole: String
    func prefixed(_ content: String, fresh: Bool) -> String {
        let block = fresh ? whole : missed
        return block.isEmpty ? content : block + "\n\n" + content
    }
}
enum EngineEvent: Sendable {
    case session(id: String)
    case busy(Bool)
    case assistantText(String)
    case assistantBreak
    case thinking(String)
    case narration(String)
    case toolStarted(ToolStep)
    case toolFinished(id: String, failed: Bool, output: String?)
    case background([BackgroundTask])
    case wakeup(Date?)
    case context(used: Int, window: Int)
    case compactPoint(Int)
    case title(String)
    case error(String)
    case notice(String)
    case dropped(Int)
    case notStarted(String)
    case switchRefused                          // the session did not take the model or effort just chosen: the picker goes back
    case taken(all: Bool)
    case reopened(String)
    case retrying(RetryNote)
    case compacting(Bool)
    case compacted(before: Int?)
    case commands([SlashEntry], terminal: [String]?)
    case commandOutput(String)
}
struct RetryNote: Sendable, Equatable {
    var attempt: Int
    var max: Int
    var next: Date
    var connection: Bool
}
struct BackgroundTask: Sendable, Equatable {
    var id: String
    var kind: String
    var title: String
    var parent: String?
    var since: Date
}
@MainActor protocol Engine: AnyObject {
    var onEvent: ((EngineEvent) -> Void)? { get set }
    func send(text: String, attachments: [String], quote: String?)
    func interrupt()
    func update(model: String, effort: String)
    func shutdown()
    func rename(_ title: String)
    func compact() -> Bool
    var hasProcess: Bool { get }
    var acknowledges: Bool { get }
}
extension Engine {
    var hasProcess: Bool { false }
    var acknowledges: Bool { false }
    func rename(_ title: String) {}
}
@MainActor func makeEngine(_ config: EngineConfig) -> Engine { FakeEngine(config) }

@MainActor final class FakeEngine: Engine {
    var onEvent: ((EngineEvent) -> Void)?
    private var config: EngineConfig
    private var queue: [String] = []
    private var timer: Timer?
    private var turns = 0
    /// «FAIL-TURN…»: the turn ends on a connection error, as Claude Code reports one (Try Again, Night1212 «tryagain»).
    private var failTurn = false
    private var used = 18_000

    /// The engines alive, for the self-test to send events as if from a provider.
    static var all: [FakeEngine] = []
    /// What each engine received, in order (Switch1213, Sessions1213): the config it was made with (its folder too: a
    /// resumed session runs in its own) and every prompt exactly as a CLI would get it (the quote, the text, the
    /// attachments' paths, after any handover).
    struct Received { var provider: Provider; var model: String; var effort: String; var resume: String?; var cwd: String; var prompt: String; var fresh: Bool }
    static var received: [Received] = []
    /// Session ids whose resume fails, as a CLI that cannot open a saved session: the engine starts a fresh one.
    static var unresumable: Set<String> = []
    private let initialResume: String?
    private var handover: HandoverText?
    init(_ config: EngineConfig) {
        self.config = config
        initialResume = config.resumeSessionId
        handover = config.handover
        Self.all.append(self)
    }
    var provider: Provider { config.provider }
    /// AMBO_STUB_PROCESS: the engine holds a process of its own, as a CLI is one (Restart1214: Restart Session ends it), in
    /// a process group of its own as the real engines start theirs (ChildProcess); its pid, while it lives.
    private(set) var pid: pid_t?
    var hasProcess: Bool { pid != nil }
    /// «IGNORE-STOP»: the turn ignores Stop and its process ignores SIGTERM, as a hung CLI: only the hard stop's SIGKILL
    /// after its bound ends it (ChatController.stop, restartSession).
    private var ignoresStop = false
    private func startProcess(hung: Bool) {
        guard pid == nil, ProcessInfo.processInfo.environment["AMBO_STUB_PROCESS"] != nil else { return }
        // A shell that waits on its standard input (it ends when the app's end closes the pipe, as a CLI's would), or,
        // hung, one that ignores SIGTERM and keeps a sleep running.
        // Hung, it also leaves a command in a process group of its own, as Claude Code's Bash tool runs one (quit-orphan
        // checks that it goes too).
        let script = hung ? "/usr/bin/perl -e 'setpgrp(0,0); exec \"/bin/sleep\", \"4511\"' & trap '' TERM; while :; do sleep 1; done" : "read x"
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)
        var fds: [Int32] = [0, 0]
        pipe(&fds)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, fds[0], 0)
        posix_spawn_file_actions_addclose(&actions, fds[1])
        var child: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(script), nil]
        let ok = posix_spawn(&child, "/bin/sh", &actions, &attr, argv, environ) == 0
        argv.forEach { free($0) }
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attr)
        close(fds[0])
        stdinFD = fds[1]
        guard ok else { return }
        pid = child
        let reaped = child
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(reaped, &status, 0) == -1 && errno == EINTR {}
        }
    }
    private var stdinFD: Int32 = -1
    /// As ChildProcess.terminate: SIGTERM to the group now, SIGKILL to what is left after 2 s.
    private func endProcess() {
        if let p = pid {
            ProcessGroups.end(p)   // as ChildProcess ends a CLI's group, so quitting waits for it
        }
        if stdinFD >= 0 { close(stdinFD); stdinFD = -1 }
        pid = nil
    }
    var model: String { config.model }
    func emit(_ e: EngineEvent) { onEvent?(e) }

    func send(text: String, attachments: [String], quote: String?) {
        var fresh = false
        // As the real engines: nothing starts in a folder that is not there (ChildProcess), and the turn ends.
        guard WorkingFolder.isFolder(config.cwd) else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.onEvent?(.notStarted("Could not start the stand-in: the folder does not exist"))
                    self?.onEvent?(.busy(false))
                }
            }
            return
        }
        if let saved = config.resumeSessionId, Self.unresumable.contains(saved) {
            // As the real engines: a fresh session, with the chat's whole conversation in front of the message.
            onEvent?(.reopened("The saved session \(saved) could not be opened (stand-in)."))
            if handover == nil, let block = config.conversation?() { handover = HandoverText(missed: "", whole: block) }
            config.resumeSessionId = nil
        }
        if config.resumeSessionId == nil {
            fresh = true
            config.resumeSessionId = "fake-\(config.provider.rawValue)-\(UUID().uuidString.prefix(8))"
            onEvent?(.session(id: config.resumeSessionId ?? ""))
            // The session's «/» list, as each CLI reports it on starting (Slash.swift), in the makers' own shapes.
            if let list = Self.slashList(config.provider) { onEvent?(.commands(list.entries, terminal: list.terminal)) }
        }
        var parts: [String] = []
        if let quote, !quote.isEmpty { parts.append(quote.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")) }
        if !text.isEmpty { parts.append(text) }
        if !attachments.isEmpty { parts.append(attachments.joined(separator: "\n")) }
        var prompt = parts.joined(separator: "\n\n")
        if let h = handover { prompt = h.prefixed(prompt, fresh: fresh); handover = nil }
        Self.received.append(Received(provider: config.provider, model: config.model, effort: config.effort,
                                      resume: initialResume, cwd: config.cwd, prompt: prompt, fresh: fresh))
        let reply = Self.reply(for: text, attachments: attachments, quote: quote, model: config.model, effort: config.effort)
        if timer != nil {
            // Steering: the running turn takes the new message in.
            queue = [" \n\n", "Noted — folding that in. "] + Self.chunks(reply)
            return
        }
        turns += 1
        ignoresStop = text.hasPrefix("IGNORE-STOP")
        startProcess(hung: ignoresStop)
        onEvent?(.busy(true))
        queue = Self.chunks(reply)
        // «QUIET-BG»: after this turn, a turn of its own 3 s later, as Claude Code answers a background notice (a helper
        // finished) with only «No response requested.» (Message.quietReply; RemoteHarness checks it never shows).
        if text == "QUIET-BG" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.timer == nil else { return }
                    self.onEvent?(.busy(true))
                    for c in Self.chunks("No response requested.") { self.onEvent?(.assistantText(c)) }
                    self.onEvent?(.busy(false))
                }
            }
        }
        // «WORK-STEPS…»: the turn opens with thinking, a line of narration and one finished step before its answer, as a
        // real Claude turn does (RemoteHarness: Copy Chat with Steps keeps them, Copy Chat only the final answer).
        failTurn = text.hasPrefix("FAIL-TURN")
        // «FULL-CONTEXT» anywhere: the turn ends with Claude's context near its automatic compaction (Compaction.swift),
        // so the line offers Compact (CompactTests on the iPhone).
        if text.contains("FULL-CONTEXT") { used = 176_000 }
        if text.hasPrefix("WORK-STEPS") {
            onEvent?(.thinking("I should check the zebrafinch file first."))
            onEvent?(.assistantText("Interim: let me look at the file first."))
            let step = ToolStep(id: "stub-\(turns)", verb: "Ran", detail: "ls zebrafinch", symbol: "terminal",
                                input: "ls zebrafinch", output: "zebrafinch.txt")
            onEvent?(.toolStarted(step))
            onEvent?(.toolFinished(id: step.id, failed: false, output: step.output))
        }
        // «HELPERS…»: a turn that starts helpers as Claude Code does (Helpers1213.swift, HelperScenario): their files on
        // disk under AMBO_CLAUDE_DIR, growing; a foreground helper's step stays open, a background one's closes at once and
        // it is listed with a background command; the turn runs until stopped.
        if text.hasPrefix("HELPERS"), let sid = config.resumeSessionId {
            let sc = HelperScenario(sessionId: sid, cwd: config.cwd)
            HelperScenario.current = sc
            sc.start()
            func agent(_ id: String, _ title: String, _ bg: Bool) -> ToolStep {
                ToolSummary.claude(id: id, name: "Agent", input: ["description": title, "prompt": title + ": the brief.",
                                                                  "subagent_type": "general-purpose", "run_in_background": bg], cwd: config.cwd)
            }
            onEvent?(.toolStarted(agent(HelperScenario.bigStep, "Measure the long transcript", false)))
            onEvent?(.toolFinished(id: HelperScenario.bigStep, failed: false, output: "The long transcript loads in 180 ms."))
            onEvent?(.toolStarted(agent(HelperScenario.goneStep, "Old helper", false)))
            onEvent?(.toolFinished(id: HelperScenario.goneStep, failed: false, output: "Done."))
            onEvent?(.toolStarted(agent(HelperScenario.bgStep, "Build the iPhone sheet", true)))
            onEvent?(.toolFinished(id: HelperScenario.bgStep, failed: false, output: "Async agent launched successfully."))
            onEvent?(.toolStarted(agent(HelperScenario.fgStep, "Read the screen recordings", false)))
            let now = Date()
            onEvent?(.background([
                BackgroundTask(id: HelperScenario.bg, kind: "local_agent", title: "Build the iPhone sheet", parent: nil, since: now),
                BackgroundTask(id: HelperScenario.nested, kind: "local_agent", title: "Check the wire file", parent: HelperScenario.bg, since: now),
                BackgroundTask(id: HelperScenario.command, kind: "local_bash", title: "swift test --parallel", parent: nil, since: now),
            ]))
        }
        var sent = 0
        // AMBO_STUB_DELAY: seconds before the first word, as a real model thinks before it writes.
        var silent = Int((Double(ProcessInfo.processInfo.environment["AMBO_STUB_DELAY"] ?? "0") ?? 0) / 0.03)
        // «LONG-TURN» anywhere in the message: ten minutes of thinking, so a test decides when the turn ends (`interrupt`):
        if text.contains("LONG-TURN") || text.hasPrefix("HELPERS") || ignoresStop { silent = Int(600 / 0.03) }
        // AMBO_STUB_RETRY: the turn opens with Claude Code's retry of a failed connection (api_retry, no HTTP status).
        if ProcessInfo.processInfo.environment["AMBO_STUB_RETRY"] != nil {
            onEvent?(.retrying(RetryNote(attempt: 3, max: 10, next: Date().addingTimeInterval(Double(silent) * 0.03), connection: true)))
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if silent > 0 { silent -= 1; return }
                guard !self.queue.isEmpty else { self.finish(); return }
                let c = self.queue.removeFirst()
                if c == "\u{1}" { self.onEvent?(.assistantBreak) } else { self.onEvent?(.assistantText(c)) }
                sent += 1
                self.used += 40
            }
        }
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        // AMBO_STUB_LIMIT: a Claude engine's first message ends on Claude's limit notice, the reset at the next whole minute (AutoResume).
        if ProcessInfo.processInfo.environment["AMBO_STUB_LIMIT"] != nil, turns == 1, config.provider == .claude {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "Europe/Kiev")
            f.dateFormat = "h:mma"
            let next = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.up) * 60)
            onEvent?(.error("You've hit your 5-hour limit · resets \(f.string(from: next).lowercased()) (Europe/Kiev)"))
        }
        if failTurn { onEvent?(.error(FakeEngine.failText ?? "API Error: Connection error.")) }
        onEvent?(.context(used: used, window: 200_000))
        // As Claude Code answers get_context_usage after each turn: its own point, here the documented 367/400 of the
        // 200K window (AMBO_STUB_COMPACT_POINT names another; 0 = never).
        if config.provider == .claude {
            onEvent?(.compactPoint(ProcessInfo.processInfo.environment["AMBO_STUB_COMPACT_POINT"].flatMap { Int($0) } ?? 183_500))
        }
        // AMBO_STUB_NO_TITLE: as Claude, no title of the engine's own (the app asks Haiku for one; SelfTest «title»).
        if turns == 1, ProcessInfo.processInfo.environment["AMBO_STUB_NO_TITLE"] == nil { onEvent?(.title("Fake chat about testing")) }
        onEvent?(.busy(false))
    }

    func interrupt() {
        guard timer != nil, !ignoresStop else { return }
        queue.removeAll()
        finish()
    }

    /// As Claude Code's `/compact` (Compaction.swift): a turn that reports `status` compacting, then `compact_boundary`
    /// with the tokens before, and no new figures until the next turn. The prompt is recorded as any other.
    func compact() -> Bool {
        guard timer == nil, config.resumeSessionId != nil, let command = Compaction.command(config.provider) else { return false }
        Self.received.append(Received(provider: config.provider, model: config.model, effort: config.effort,
                                      resume: initialResume, cwd: config.cwd, prompt: command, fresh: false))
        onEvent?(.busy(true))
        onEvent?(.compacting(true))
        let before = used
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onEvent?(.compacting(false))
                if FakeEngine.compactFails {
                    self.onEvent?(.error("Not enough messages to compact."))
                } else {
                    self.used = 21_000
                    self.onEvent?(.compacted(before: before))
                }
                self.onEvent?(.busy(false))
            }
        }
        return true
    }
    /// What a session of each provider lists for «/»: Claude Code's initialize answer and init line, Antigravity's
    /// available_commands_update (trimmed from real ones, 2026-12-14), read as the real engines read them.
    static func slashList(_ p: Provider) -> (entries: [SlashEntry], terminal: [String]?)? {
        func object(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) }
        switch p {
        case .claude:
            let commands = object(#"[{"name":"research","description":"Researches any topic as widely as the open world allows. (user)","argumentHint":"<topic>"},{"name":"code-review","description":"Review the current diff for correctness bugs","argumentHint":"[low|medium|high]","builtin":true,"aliases":["review"]},{"name":"clear","description":"Clear conversation history","argumentHint":"[name]","builtin":true},{"name":"compact","description":"Free up context by summarizing the conversation so far","argumentHint":"<optional custom summarization instructions>","builtin":true},{"name":"context","description":"Show current context usage","argumentHint":"","builtin":true},{"name":"model","description":"Set the AI model for Claude Code","argumentHint":"<model>","builtin":true},{"name":"doctor","description":"Diagnose and verify your Claude Code installation","argumentHint":"","builtin":true},{"name":"usage","description":"Show session cost, plan usage, and what's contributing to your limits","argumentHint":"","builtin":true,"aliases":["cost","stats"]}]"#)
            let terminal = ["doctor", "color", "focus", "reload-plugins"]
            guard let raw = SlashParse.claudeRaw(commands) else { return nil }
            return (SlashParse.claude(raw, skills: ["research", "code-review"], terminal: Set(terminal)), terminal)
        case .gemini:
            let commands = object(#"[{"name":"goal","description":"Run until the specified goal is completely finished."},{"name":"compact","description":"Compact the conversation now (summarize history to free up the context window)."},{"name":"plan","description":"Plan carefully before executing a task."},{"name":"research","description":"Researches any topic as widely as the open world allows."}]"#)
            return SlashParse.acp(commands).map { ($0, nil) }
        case .codex:
            return nil
        }
    }

    /// The figure the next turn reports (Compact1213 makes a turn end at a chosen fill).
    func setUsed(_ n: Int) { used = n }

    func update(model: String, effort: String) {
        // As Claude Code answering set_model with an error: the session keeps what it had.
        if FakeEngine.refusesSwitch { onEvent?(.switchRefused); onEvent?(.notice("Model switch to \(model) failed: refused")); return }
        config.model = model; config.effort = effort
    }
    /// For the self-tests: what a «FAIL-TURN» says, and whether the next model or effort switch is refused.
    static var failText: String?
    static var refusesSwitch = false
    /// The next compactions end as Claude Code's that had nothing to do: the reason, no compact_boundary.
    static var compactFails = false
    func shutdown() { timer?.invalidate(); timer = nil; queue.removeAll(); endProcess() }

    private static func chunks(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in s {
            if ch == "\u{1}" { if !cur.isEmpty { out.append(cur); cur = "" }; out.append("\u{1}"); continue }
            cur.append(ch)
            if cur.count >= 6 { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func reply(for text: String, attachments: [String], quote: String?, model: String, effort: String) -> String {
        // «LIST-ANSWER»: the answer is the text of the file AMBO_STUB_REPLY names, streamed as any answer (a long numbered
        // list with inline code in an item: the phone's feed while it streams and after, 2026-12-13).
        if text.hasPrefix("LIST-ANSWER"), let p = ProcessInfo.processInfo.environment["AMBO_STUB_REPLY"],
           let t = try? String(contentsOfFile: p, encoding: .utf8) { return t }
        var s = "Here is a **fake** answer from `\(model)` at \(effort) effort.\n\n"
        // The phone's and the Mac's quotes come inside the text, as «> » lines.
        let quote = quote ?? QuoteText.split(text).lazy.compactMap { if case .quote(let q) = $0 { q } else { nil } }.first
        if let quote { s += "You quoted: «\(quote.prefix(80))».\n\n" }
        if !attachments.isEmpty { s += "I see \(attachments.count) attached file(s), the first is `\(attachments[0])`.\n\n" }
        // «SHOW-PICTURE»: the answer shows the attached picture in its Markdown, as a model shows one it made.
        if text.hasPrefix("SHOW-PICTURE"), let p = attachments.first {
            s += "Here it is:\n\n![the picture](\(p.replacingOccurrences(of: " ", with: "%20")))\n\n"
        }
        // «SHOW-PATH /file»: the same for a file of the Mac's that was never attached.
        if text.hasPrefix("SHOW-PATH ") { s += "Here it is:\n\n![the file](\(text.dropFirst(10)))\n\n" }
        s += "- one point\n- another point\n\n\u{1}After a tool call, the second part of the answer:\n\n```swift\nprint(\"hello\")\n```\n\nDone."
        return s
    }
}

/// As Sources/Engine.swift's.
enum PromptText {
    static func compose(text: String, attachments: [String], quote: String?) -> String {
        var parts: [String] = []
        if let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = quote.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
            parts.append(lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n"))
        }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(text) }
        if !attachments.isEmpty { parts.append(attachments.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }
}
