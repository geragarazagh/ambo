import Darwin
import Foundation

// Claude Code over `claude --print --input-format stream-json --output-format stream-json`, one process per open
// chat. Verified against Claude Code 2.1.332 (Tests/engine-harness/last-run.txt).
//
// What the CLI gives, and how it is used here:
// - stdin takes one JSON line per user message. A message written while a turn runs is taken into that turn
//   at the next tool boundary (steering); with no tool call left, it runs as the next turn right after.
// - `control_request` lines: `interrupt` stops the turn and keeps the session; `set_model` switches the model;
//   `apply_flag_settings {effortLevel}` switches the effort (all five levels, checked through $CLAUDE_EFFORT).
// - CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1 makes the CLI report `session_state_changed` running/idle, its own
//   authoritative turn-over signal (it covers steering, follow-up turns and background agents).
// - Usage comes on every assistant message; the context window per model comes in the result's `modelUsage`.
// - The «/» menu's list (Slash.swift): `initialize`, the control request the Agent SDK sends first, is written as the
//   process starts and answers `commands` (names, descriptions, argument hints); `commands_changed` repeats it on a
//   change; the init line names the skills and the terminal-only commands. A command the CLI runs by itself («/usage»,
//   «/context») answers as a `<synthetic>` assistant line marked `local_command_run`: passed on as `.commandOutput`.
// - The turn ends for the user at its `result` line: the state stays «running» while background tasks of the
//   session run (a `run_in_background` command, a monitor), which can be many minutes after the answer. A turn
//   the CLI starts by itself (a background task finished and woke the model) shows as `message_start` or a
//   «running» state while not busy. `background_tasks_changed` {tasks} reports, whole each time, what still runs in
//   the background; measured 2026-12-10 on haiku: each task {task_id, run_id, task_type (local_agent | local_bash),
//   subagent_type, description, parent_task_id for a command a subagent started}, no start time (the engine notes
//   when it first saw each); the list empties only when the last one ends, and the session state goes idle between
//   the turns the CLI starts by itself while tasks still run.
// - The work between the words (measured 2026-12-08 on 2.1.332): `--thinking-display summarized` (a hidden flag)
//   makes `stream_event` content_block_delta carry `thinking_delta` text; without it the CLI picks «updates»
//   (below). A tool call comes complete as an `assistant` line holding one `tool_use` block (id, name, input),
//   before that block's content_block_stop, so it stays in stream order; ids are deduplicated anyway. Its result
//   comes in a `user` line as a `tool_result` block (tool_use_id, content as a string or blocks, is_error; absent
//   is_error = false; a Bash command with a non-zero exit is is_error true).

@MainActor final class ClaudeEngine: Engine {
    var onEvent: ((EngineEvent) -> Void)?
    /// Raw stdout lines, for the harness and for debugging; nil in the app.
    var debugLog: ((String) -> Void)?

    /// Priority of a message sent mid-turn. nil (the CLI default, as in Claude Code's own terminal UI): the
    /// message joins the running turn after the current tool call. "now": the running turn is stopped at once
    /// (after the current tool call finishes) and the message starts a new turn.
    static let steeringPriority: String? = nil

    private(set) var model: String
    private(set) var effort: String
    private let cwd: String
    private(set) var sessionId: String?

    private var child: ChildProcess?
    private var generation = 0
    private var isShutDown = false
    private var busy = false
    private var stderr = StderrTail()
    private var errorShownForProcess = false
    /// The CLI's own notice this turn (a `<synthetic>` assistant message, e.g. the usage-limit text), already shown.
    private var noticeThisTurn: String?
    // A saved session that cannot be opened fails before system/init; the messages written to that process
    // are then sent again to a fresh session, with a note, as the Gemini engine does.
    private var resuming = false
    private var initSeen = false
    private var unconfirmed: [[String: Any]] = []
    /// What was written to this process and not yet read by the model, oldest first. `--replay-user-messages` gives each
    /// line back at the moment the model takes it: a message sent during a long command only when that command ends, and
    /// a process that ends before that leaves no trace of it in the session (measured 2026-12-20).
    private var awaited: [String] = []
    let acknowledges = true
    /// A turn's first message was written and the CLI has not answered with anything yet: an «idle» now is the last turn's.
    private var unstarted = false
    private var resumeFailure: String?

    /// `/compact` was sent and its `compact_boundary` has not come: a result without one says why it did not run.
    private var compactAsked = false
    private var controlCounter = 0
    private var pendingControls: [String: (String?) -> Void] = [:]

    private var pieces = TurnPieces()
    /// What the CLI last listed as running in the background, with when each was first seen.
    private var backgroundTasks: [BackgroundTask] = []
    /// The text of the thinking block streaming now: if its `assistant` line marks it as narration, it goes out again
    /// as `.narration` (below).
    private var thinkingBlock = ""

    /// The «/» list as the CLI last reported it, and what the init line said of it; reported once both are in.
    private var commandsRaw: [SlashRaw]?
    private var initSkills: [String]?
    private var initTerminal: [String]?
    private var reportedCommands: [SlashEntry]?

    private var lastModel: String?
    private var lastUsed: Int?
    private var windows: [String: Int] = [:]
    private var lastContext: (used: Int, window: Int)?
    /// Models whose window was asked for in the middle of a turn (askContext), each once.
    private var windowAsked: Set<String> = []

    init(config: EngineConfig) {
        model = config.model
        effort = config.effort
        cwd = config.cwd
        sessionId = config.resumeSessionId
        conversation = config.conversation
        title = config.title
    }
    private let title: (@MainActor @Sendable () -> String)?
    /// The name this process's session has from Ambo. A session named so gets no title of Claude Code's own (no `ai-title` in its
    /// file, 2.1.353): that one, seen by other sessions and in `/resume`, differed from the one in Ambo's list.
    private var named = ""
    private let conversation: (@MainActor @Sendable () -> String?)?

    private static func userLine(_ text: String) -> [String: Any] {
        ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
    }
    private static func text(of line: [String: Any]) -> String? {
        (((line["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String
    }
    var processID: pid_t? { child?.pid }

    // MARK: Engine

    /// The terminal's «Enter to send them now» and the Send now of Claude's own apps: the message goes to the CLI, then a request that
    /// it reach the model now. The CLI chooses how the turn makes way: it moves what the turn waits on (a long command) to the background
    /// and takes the message in, or ends the turn, and the message begins the next one (the request's own description in 2.1.357,
    /// `interrupt_send_now_v1` among the init line's capabilities). A CLI without it takes the older way to the same: priority «now».
    func sendNow(text: String, attachments: [String], quote: String?) {
        guard busy, child != nil else { send(text: text, attachments: attachments, quote: quote); return }
        guard sendsNow else { post(text, attachments, quote, extra: ["priority": "now"]); return }
        let id = UUID().uuidString.lowercased()
        post(text, attachments, quote, extra: ["uuid": id])
        control(["subtype": "interrupt", "send_now": true, "message_uuid": id]) { [weak self] error in
            if let error { self?.emit(.notice("Send Now failed: \(error)")) }
        }
    }
    private var sendsNow = false

    func send(text: String, attachments: [String], quote: String?) { post(text, attachments, quote, extra: [:]) }

    private func post(_ text: String, _ attachments: [String], _ quote: String?, extra: [String: Any]) {
        guard !isShutDown else { return }
        let content = PromptText.compose(text: text, attachments: attachments, quote: quote)
        guard !content.isEmpty else { return }
        // Not started: the reason is out (`notStarted`), and the turn the chat already shows ends, or it counted «Working»
        // for ever with a Stop that had nothing to stop (a chat's folder renamed, Claude Code not installed).
        if child == nil, !start() { post(.busy(false)); return }
        // «/compact» typed or taken from the «/» menu takes the road Compact takes (Compaction.swift): the line while it
        // runs, and the reason shown when it does not run.
        if !compactAsked, !busy, Compaction.isCommand(text), Compaction.command(.claude) != nil {
            compactAsked = true
            post(.compacting(true))
        }
        let steering = busy
        if steering {
            pieces.markBoundary()
        } else {
            beginTurn(deferred: true)
            unstarted = true
        }
        var message: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": content]]],
        ]
        if steering, let priority = Self.steeringPriority { message["priority"] = priority }
        message.merge(extra) { _, new in new }
        if !initSeen { unconfirmed.append(message) }
        awaited.append(content)
        write(message)
    }

    func interrupt() {
        guard busy, child != nil else { return }
        control(["subtype": "interrupt"]) { [weak self] error in
            if let error { self?.emit(.notice("Interrupt failed: \(error)")) }
        }
    }

    func update(model newModel: String, effort newEffort: String) {
        guard !isShutDown else { return }
        if newModel.lowercased().hasPrefix("gemini") {
            post(.notice("\(newModel) is not a Claude model; a chat keeps its provider."))
            return
        }
        let modelChanged = newModel != model
        let effortChanged = newEffort != effort
        let oldModel = model, oldEffort = effort
        model = newModel
        effort = newEffort
        // Without a process the next start passes --model and --effort.
        guard child != nil else { return }
        if modelChanged {
            control(["subtype": "set_model", "model": newModel]) { [weak self] error in
                guard let self, let error else { return }
                // The session goes on with the model it had: the picker must not name one it does not use.
                if self.model == newModel { self.model = oldModel }
                self.emit(.switchRefused)
                self.emit(.notice("Model switch to \(newModel) failed: \(error)"))
            }
        }
        if effortChanged, !newEffort.isEmpty {
            control(["subtype": "apply_flag_settings", "settings": ["effortLevel": newEffort]]) { [weak self] error in
                guard let self, let error else { return }
                if self.effort == newEffort { self.effort = oldEffort }
                self.emit(.switchRefused)
                self.emit(.notice("Effort switch to \(newEffort) failed: \(error)"))
            }
        }
    }

    /// The Agent SDK's `SDKControlRenameSessionRequest`, as a rename made in the hosting app. Takes effect at once, also in a turn.
    func rename(_ title: String) {
        guard !isShutDown, child != nil, !title.isEmpty, title != named else { return }
        named = title
        control(["subtype": "rename_session", "title": title, "source": "host"]) { _ in }   // refused (an older CLI): the next start gives it
    }

    /// `/compact` as the message itself (the Agent SDK's «Slash commands in the SDK»); only between turns, on a session
    /// that has a conversation to compact. «Compacting» shows from the moment it is sent: the CLI's own `status` line
    /// may come later or not at all.
    func compact() -> Bool {
        guard !isShutDown, !busy, sessionId != nil, let command = Compaction.command(.claude) else { return false }
        guard child != nil || start(quiet: true) else { return false }
        compactAsked = true
        send(text: command, attachments: [], quote: nil)
        post(.compacting(true))
        return true
    }

    var hasProcess: Bool { child != nil }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        generation += 1
        child?.terminate()
        child = nil
        pendingControls.removeAll()
        if busy { endTurn(deferred: true) }
        if !backgroundTasks.isEmpty {
            backgroundTasks = []
            post(.background([]))
        }
    }

    // MARK: Process

    /// `quiet`: a compaction's. The reason, said a moment later, stood against his last message, one already answered; the message
    /// that follows says it for itself.
    private func start(quiet: Bool = false) -> Bool {
        guard let binary = EngineBinary.claude() else {
            if !quiet { post(.notStarted("Claude Code is not installed. Install it in Settings > Accounts.")) }
            return false
        }
        var arguments = [
            "--print",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--dangerously-skip-permissions",
            "--model", model,
            "--replay-user-messages",
        ]
        flagged = Self.thinkingDisplay
        if flagged { arguments += ["--thinking-display", "summarized"] }
        // "": a model that takes no effort (Haiku 4.5, as the CLI's model list says).
        if !effort.isEmpty { arguments += ["--effort", effort] }
        if let sessionId { arguments += ["--resume", sessionId] }
        named = title?() ?? ""
        if !named.isEmpty { arguments.append("--name=\(named)") }   // one argument: a title may begin with a dash
        var environment = EngineEnvironment.claude
        // nosemgrep (the name or value of an environment variable of the CLI, not a secret)
        environment["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] = "1"
        if Compaction.LongMode.current == .never { environment["DISABLE_AUTO_COMPACT"] = "1" }

        generation += 1
        let gen = generation
        let wantsRaw = debugLog != nil
        stderr = StderrTail()
        errorShownForProcess = false
        resuming = sessionId != nil
        initSeen = false
        unconfirmed = []
        awaited = []
        unstarted = false
        resumeFailure = nil
        do {
            child = try ChildProcess(
                executable: binary,
                arguments: arguments,
                environment: environment,
                cwd: cwd,
                onStdoutLine: { [weak self, cwd] line in
                    let wire = ClaudeWire.parse(line, cwd: cwd)
                    let raw = wantsRaw ? String(decoding: line, as: UTF8.self) : nil
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.receive(wire, raw: raw, generation: gen) }
                    }
                },
                onStderr: { [weak self] chunk in
                    let text = String(decoding: chunk, as: UTF8.self)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, gen == self.generation else { return }
                            self.stderr.append(text)
                        }
                    }
                },
                onExit: { [weak self] code in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.exited(code: code, generation: gen) }
                    }
                }
            )
            // What the Agent SDK sends first; its answer carries the «/» list (Slash.swift). No turn, no tokens.
            write(["type": "control_request", "request_id": "ambo-initialize", "request": ["subtype": "initialize"]])
            return true
        } catch {
            if !quiet { post(.notStarted("Could not start Claude Code: \(error)")) }
            return false
        }
    }

    /// The flag stands in no help of Claude Code's: a version that no longer knows it is started without it, and only the thinking's
    /// words are missing. The CLI updates by itself, and every Claude chat would have failed that day.
    private static var thinkingDisplay = true
    /// This process was started with it: chats started together fail together, and each is started again.
    private var flagged = false

    private func exited(code: Int32, generation gen: Int) {
        guard gen == generation else { return }
        child = nil
        for callback in pendingControls.values { callback("Claude Code stopped") }
        pendingControls.removeAll()
        if !isShutDown, !initSeen, code != 0, flagged, stderr.lastLines.contains("--thinking-display") {
            Self.thinkingDisplay = false
            let messages = unconfirmed
            if start() {
                for message in messages {
                    unconfirmed.append(message)
                    if let text = Self.text(of: message) { awaited.append(text) }
                    write(message)
                }
                return
            }
        }
        // The CLI answered a resume with an error before starting the session: open a fresh one and resend.
        if !isShutDown, resuming, !initSeen, let reason = resumeFailure, !unconfirmed.isEmpty {
            let saved = sessionId ?? ""
            var messages = unconfirmed
            // The chat's own conversation goes in front of the first message (EngineConfig.conversation).
            if let block = conversation?(), let first = messages.first, let text = Self.text(of: first) {
                messages[0] = Self.userLine(block + "\n\n" + text)
            }
            sessionId = nil
            emit(.reopened("The saved Claude session \(saved) could not be opened (\(reason))."))
            if start() {
                for message in messages {
                    unconfirmed.append(message)
                    // Awaited anew (start() emptied the list): its replay is the word that the model has it.
                    if let text = Self.text(of: message) { awaited.append(text) }
                    write(message)
                }
                return
            }
        }
        // A `/compact` cut by the exit never answers: its line goes, and the next process's first result is not taken for
        // its reason (that result's text, the next answer, came out as an error line).
        if compactAsked {
            compactAsked = false
            emit(.compacting(false))
        }
        let wasBusy = busy
        if !backgroundTasks.isEmpty {
            backgroundTasks = []
            emit(.background([]))
        }
        // The reason first: the turn it ends is a failed one (the queue waits, the chat is unread).
        if !isShutDown, !errorShownForProcess, code != 0 || wasBusy {
            let how = code < 0 ? "signal \(-code)" : "exit code \(code)"
            let detail = resumeFailure ?? stderr.lastLines
            emit(.error("Claude Code stopped (\(how))" + (detail.isEmpty ? "." : ": \(detail)")))
        }
        // Its wake-up timer lived in it.
        emit(.wakeup(nil))
        if busy { endTurn(deferred: false) }
    }

    private func write(_ object: [String: Any]) {
        guard let data = JSONLine.encode(object) else { return }
        child?.write(data)
    }

    private func control(_ request: [String: Any], completion: @escaping (String?) -> Void) {
        controlCounter += 1
        let id = "ambo-\(controlCounter)"
        pendingControls[id] = completion
        write(["type": "control_request", "request_id": id, "request": request])
    }

    // MARK: Events

    private func emit(_ event: EngineEvent) { onEvent?(event) }

    /// The «/» list, once both the CLI's list and the init line (which says which are skills) are in, and when it changed.
    private func reportCommands() {
        guard let raw = commandsRaw, let skills = initSkills else { return }
        let list = SlashParse.claude(raw, skills: Set(skills), terminal: Set(initTerminal ?? []))
        guard list != reportedCommands else { return }
        reportedCommands = list
        emit(.commands(list, terminal: initTerminal))
    }

    /// The CLI repeats an assistant message once per content block; the readout gets each value once.
    private func emitContext(used: Int, window: Int) {
        guard lastContext?.used != used || lastContext?.window != window else { return }
        lastContext = (used, window)
        emit(.context(used: used, window: window))
    }

    /// How full the context is and where the CLI compacts by itself; the answer is the `.control` line with a usage.
    private func askContext() {
        control(["subtype": "get_context_usage", "detail": "summary"]) { _ in }
    }

    /// For events raised inside a call from the UI: delivered on the next main-queue turn, so the UI is never
    /// re-entered from its own call, and still before any later output of the process.
    private func post(_ event: EngineEvent) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onEvent?(event) }
        }
    }

    private func beginTurn(deferred: Bool) {
        busy = true
        noticeThisTurn = nil
        pieces.newTurn()
        if deferred { post(.busy(true)) } else { emit(.busy(true)) }
    }

    /// Steps the CLI left open (an interrupt, a crash) are finished as failed before the turn reports its end.
    private func endTurn(deferred: Bool) {
        busy = false
        var events: [EngineEvent] = pieces.drainOpen().map { .toolFinished(id: $0, failed: true, output: nil) }
        events.append(.busy(false))
        for event in events { if deferred { post(event) } else { emit(event) } }
    }

    private func receive(_ wire: ClaudeWire, raw: String?, generation gen: Int) {
        guard gen == generation else { return }
        if let raw { debugLog?(raw) }
        if let id = wire.sessionId, !id.isEmpty, id != sessionId {
            sessionId = id
            emit(.session(id: id))
        }
        switch wire.kind {
        case .ignore, .state, .control, .background, .title, .commandList, .initialized: break
        default: unstarted = false
        }
        switch wire.kind {
        case .ignore:
            break
        case .initialized(let skills, let terminal, let capabilities):
            initSeen = true
            sendsNow = capabilities.contains("interrupt_send_now_v1")
            unconfirmed = []
            if let skills { initSkills = skills }
            if let terminal { initTerminal = terminal }
            reportCommands()
        case .commandList(let raw):
            commandsRaw = raw
            reportCommands()
        case .commandOutput(let text):
            if !busy { beginTurn(deferred: false) }
            emit(.commandOutput(text))
        case .replayed(let text):
            if awaited.first == text {
                awaited.removeFirst()
                emit(.taken(all: false))
            }
        case .state(let state):
            // At rest the CLI's own queue is empty: whatever it took without giving it back (a command) is done too.
            if state == "running" { unstarted = false }
            if state == "idle", unstarted { break }
            if state == "idle" {
                awaited = []
                emit(.taken(all: true))
            }
            // «running» while not busy: a turn the CLI started by itself. «idle» while busy: a turn that ended
            // without a result line. The usual end is the result (below).
            if state == "running", !busy {
                beginTurn(deferred: false)
            } else if state == "idle", busy {
                endTurn(deferred: false)
            }
        case .background(let listed):
            let seen = Dictionary(backgroundTasks.map { ($0.id, $0.since) }, uniquingKeysWith: { a, _ in a })
            let now = Date()
            let tasks = listed.map {
                BackgroundTask(id: $0.id, kind: $0.kind, title: $0.title, parent: $0.parent, since: seen[$0.id] ?? now)
            }
            if tasks != backgroundTasks {
                backgroundTasks = tasks
                emit(.background(tasks))
            }
        case .messageStart(let model):
            if !busy { beginTurn(deferred: false) }
            lastModel = model
            pieces.markBoundary()
        case .blockStart(let type):
            // A block shown neither as prose, thinking nor a step (server tools, redacted thinking) still ends
            // the prose before it. Thinking in «updates» mode becomes prose; its start is no boundary either.
            if type != "text", type != "thinking", type != "tool_use" { pieces.markBoundary() }
            if type == "thinking" { thinkingBlock = "" }
        case .textDelta(let text):
            if pieces.prose() { emit(.assistantBreak) }
            emit(.assistantText(text))
        case .thinkingDelta(let text):
            pieces.thinking()
            thinkingBlock += text
            emit(.thinking(text))
        case .toolResults(let results):
            for result in results where pieces.finish(result.id) {
                emit(.toolFinished(id: result.id, failed: result.failed, output: result.output))
            }
        case .assistant(let model, let used, let tools, let narration, let wakeup):
            // A thinking block the CLI lists in `narration_block_indexes` was the model's words to the user between
            // tool calls (the server tags its signature block_kind «narration»); with `--thinking-display summarized`
            // it streams as thinking, and was folded into «Ran N commands».
            if narration, !thinkingBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emit(.narration(thinkingBlock))
                thinkingBlock = ""
            }
            for step in tools where pieces.start(step.id) { emit(.toolStarted(step)) }
            switch wakeup {
            case .after(let seconds): emit(.wakeup(Date().addingTimeInterval(seconds)))
            case .cancel: emit(.wakeup(nil))
            case nil: break
            }
            guard model != "<synthetic>", used > 0 else { break }
            lastModel = model
            lastUsed = used
            if let window = windows[model] {
                emitContext(used: used, window: window)
            } else if windowAsked.insert(model).inserted {
                // The window came only with the turn's result, so a chat's first turn, 18 minutes of it, showed no tokens
                // (his recording, 2026-12-17). Claude Code answers this at once in the middle of a turn too.
                askContext()
            }
        case .notice(let text):
            // Shown as the turn's error line: it is why the turn has no answer («You've hit your 5-hour
            // limit» was dropped, so two messages simply had no reply).
            if !busy { beginTurn(deferred: false) }
            noticeThisTurn = text
            emit(.error(text))
        case .result(let isError, let reason, let message, let resultWindows):
            windows.merge(resultWindows) { _, new in new }
            if let model = lastModel, let window = windows[model], let used = lastUsed {
                emitContext(used: used, window: window)
            }
            // An interrupted or superseded turn ends as aborted_*; that is not a failure.
            if isError, resuming, !initSeen {
                // The process exits next; `exited` opens a fresh session and the turn goes on there.
                resumeFailure = message
                return
            } else if isError, !(reason ?? "").hasPrefix("aborted"), message.map({ $0 != noticeThisTurn }) ?? (noticeThisTurn == nil) {   // a limit's notice is not covered by «reported an error»
                errorShownForProcess = true
                emit(.error(message ?? "Claude Code reported an error."))
            }
            // `/compact` that did not run: «The result text then carries the reason, for example `Not enough messages to
            // compact.`» (the Agent SDK's «Slash commands» page): shown as the turn's line, since nothing else says it.
            if compactAsked {
                compactAsked = false
                emit(.compacting(false))
                if !isError, let message { emit(.error(message)) }
            }
            // Where Claude Code compacts by itself depends on its version, the model, the person's /autocompact and
            // settings, and whether the session was resumed past 400K (code.claude.com/docs/en/model-config, «Sessions
            // that run past 400K by default»: before v2.1.334 it is 1M): Ambo asks it after each turn instead of
            // working it out (worked out as 367K, the line said «100% full» in a 501K chat on 2.1.332,
            // whose point was 967K). `detail: summary` answers from the last response and local estimates, with no
            // token-counting requests (the Agent SDK's getContextUsage).
            askContext()
            // The answer is complete: the turn ends here even while the state stays «running» for background work.
            if busy { endTurn(deferred: false) }
        case .control(let id, let error, let usage):
            pendingControls.removeValue(forKey: id)?(error)
            guard let usage else { break }
            emit(.compactPoint(usage.compactPoint))
            guard usage.window > 0 else { break }
            windows[usage.model] = usage.window
            if let used = lastUsed {
                if let model = lastModel, let window = windows[model] { emitContext(used: used, window: window) }
            } else if usage.used > 0 {
                // Right after a compaction no message has its own figure yet; this estimate was 76,282 where the next
                // turn read 76,329 (measured 2026-12-17). Without it a chat compacted while idle showed no tokens.
                emitContext(used: usage.used, window: usage.window)
            }
        case .title(let title):
            emit(.title(title))
        case .compacting(let on):
            emit(.compacting(on))
        case .compacted(let before):
            compactAsked = false
            // The figures before it are history: the readout takes the answer to the question its result asks.
            lastUsed = nil
            lastContext = nil
            emit(.compacting(false))
            emit(.compacted(before: before))
        case .retry(let attempt, let max, let delayMs, let status):
            emit(.retrying(RetryNote(attempt: attempt, max: max, next: Date().addingTimeInterval(Double(delayMs) / 1000),
                                     connection: status == nil)))
        }
    }
}

/// One stdout line of Claude Code, reduced off the main thread to what the engine uses.
struct ClaudeWire: Sendable {
    /// get_context_usage's answer: the tokens now, the model and its window, and Claude Code's own compaction point
    /// (0 when automatic compaction is off).
    struct ContextUsage: Sendable {
        var used: Int
        var model: String
        var window: Int
        var compactPoint: Int
    }

    enum Kind: Sendable {
        case ignore
        case initialized(skills: [String]?, terminal: [String]?, capabilities: [String])
        /// The «/» list: the initialize answer's `commands`, or `commands_changed`.
        case commandList([SlashRaw])
        /// What a command the CLI ran by itself printed (`local_command_run`).
        case commandOutput(String)
        case state(String)
        case replayed(String)
        case messageStart(model: String)
        case blockStart(type: String)
        case textDelta(String)
        case thinkingDelta(String)
        case assistant(model: String, used: Int, tools: [ToolStep], narration: Bool, wakeup: Wakeup?)
        /// Text the CLI writes as the assistant without the model (`model: "<synthetic>"`, no stream deltas): the
        /// usage-limit notice and the like. It never streams, so it is passed on whole.
        case notice(String)
        case toolResults([ToolResult])
        case background([ListedTask])
        case result(isError: Bool, reason: String?, message: String?, windows: [String: Int])
        case control(id: String, error: String?, usage: ContextUsage?)
        case title(String)
        case retry(attempt: Int, max: Int, delayMs: Int, status: Int?)
        case compacting(Bool)
        case compacted(before: Int?)
    }

    /// A ScheduleWakeup call (Claude Code's own timer: the session starts a turn by itself after `delaySeconds`, or
    /// `stop` calls it off). The timer lives in the CLI's process and the stream says nothing more of it until the turn
    /// it starts, so the call itself is the only signal that the chat waits for it.
    enum Wakeup: Sendable {
        case after(TimeInterval)
        case cancel
    }

    struct ListedTask: Sendable {
        var id: String
        var kind: String
        var title: String
        var parent: String?
    }

    struct ToolResult: Sendable {
        var id: String
        var failed: Bool
        var output: String?
    }

    var sessionId: String?
    var kind: Kind

    /// `cwd` is the chat's working directory: paths in tool steps are shown relative to it.
    static func parse(_ line: Data, cwd: String = ToolSummary.cwd) -> ClaudeWire {
        guard let object = JSONLine.decode(line), let type = object["type"] as? String else {
            return ClaudeWire(sessionId: nil, kind: .ignore)
        }
        let sessionId = object["session_id"] as? String
        // Lines of subagents carry the id of the tool call that started them; only the main thread is shown.
        if let parent = object["parent_tool_use_id"], !(parent is NSNull) {
            return ClaudeWire(sessionId: sessionId, kind: .ignore)
        }
        return ClaudeWire(sessionId: sessionId, kind: kind(type: type, object: object, cwd: cwd))
    }

    private static func kind(type: String, object: [String: Any], cwd: String) -> Kind {
        switch type {
        case "stream_event":
            guard let event = object["event"] as? [String: Any], let eventType = event["type"] as? String else {
                return .ignore
            }
            switch eventType {
            case "message_start":
                let message = event["message"] as? [String: Any]
                return .messageStart(model: message?["model"] as? String ?? "")
            case "content_block_start":
                let block = event["content_block"] as? [String: Any]
                return .blockStart(type: block?["type"] as? String ?? "")
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any] else { return .ignore }
                switch delta["type"] as? String {
                case "text_delta":
                    guard let text = delta["text"] as? String, !text.isEmpty else { return .ignore }
                    return .textDelta(text)
                case "thinking_delta":
                    // With thinking display «updates» (the CLI's default since 2.1.3xx, marked on each line as
                    // `thinking_display`) the thinking block carries no reasoning, only the short progress notes
                    // the model writes for the user between tool calls; Claude Code's own UI shows them as
                    // prose. Reasoning summaries («summarized», «highlights»; the engine asks for
                    // «summarized») are not prose: they go to the thinking view as `.thinking`.
                    guard let text = delta["thinking"] as? String, !text.isEmpty else { return .ignore }
                    return object["thinking_display"] as? String == "updates" ? .textDelta(text) : .thinkingDelta(text)
                default:
                    return .ignore
                }
            default:
                return .ignore
            }
        case "assistant":
            guard let message = object["message"] as? [String: Any] else { return .ignore }
            let usage = message["usage"] as? [String: Any] ?? [:]
            let used = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                .reduce(0) { $0 + ((usage[$1] as? Int) ?? 0) }
            let blocks = message["content"] as? [[String: Any]] ?? []
            if message["model"] as? String == "<synthetic>" {
                let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                // A command's own answer (measured 2026-12-14: «/usage», «/cost», «/context», 0 tokens), sometimes in
                // the `<local-command-stdout>` wrapper the transcript files use.
                if object["local_command_run"] != nil {
                    let bare = text.replacingOccurrences(of: "<local-command-stdout>", with: "")
                        .replacingOccurrences(of: "</local-command-stdout>", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return bare.isEmpty ? .ignore : .commandOutput(bare)
                }
                if !text.isEmpty { return .notice(text) }
            }
            let tools = blocks.compactMap { block -> ToolStep? in
                guard block["type"] as? String == "tool_use", let id = block["id"] as? String, !id.isEmpty else { return nil }
                return ToolSummary.claude(id: id, name: block["name"] as? String ?? "",
                                          input: block["input"] as? [String: Any] ?? [:], cwd: cwd)
            }
            // Indexes into this line's content of the thinking blocks that are narration (Claude Code 2.1.3xx, a
            // wrapper-level sibling of `message`; absent from older CLIs, so nothing is narration there).
            let narrationIndexes = object["narration_block_indexes"] as? [Int] ?? []
            let narration = narrationIndexes.contains { $0 >= 0 && $0 < blocks.count && blocks[$0]["type"] as? String == "thinking" }
            let wakeup = blocks.last { $0["type"] as? String == "tool_use" && $0["name"] as? String == "ScheduleWakeup" }
                .map { $0["input"] as? [String: Any] ?? [:] }
                .flatMap { input -> Wakeup? in
                    if input["stop"] as? Bool == true { return .cancel }
                    return (input["delaySeconds"] as? NSNumber).map { .after(max(0, $0.doubleValue)) }
                }
            return .assistant(model: message["model"] as? String ?? "", used: used, tools: tools, narration: narration,
                              wakeup: wakeup)
        case "user":
            // Tool results come back as the user's turn; a plain-text user line (a replayed prompt) has none.
            guard let message = object["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { return .ignore }
            let results = blocks.compactMap { block -> ToolResult? in
                guard block["type"] as? String == "tool_result", let id = block["tool_use_id"] as? String else { return nil }
                return ToolResult(id: id, failed: block["is_error"] as? Bool ?? false,
                                  output: ToolSummary.claudeOutput(block["content"]))
            }
            if object["isReplay"] as? Bool == true, let text = blocks.first?["text"] as? String { return .replayed(text) }
            return results.isEmpty ? .ignore : .toolResults(results)
        case "result":
            var windows: [String: Int] = [:]
            for (model, value) in object["modelUsage"] as? [String: Any] ?? [:] {
                if let window = (value as? [String: Any])?["contextWindow"] as? Int, window > 0 { windows[model] = window }
            }
            let errors = (object["errors"] as? [String] ?? []).filter { !$0.isEmpty }
            let result = (object["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return .result(
                isError: object["is_error"] as? Bool ?? false,
                reason: object["terminal_reason"] as? String,
                message: result ?? (errors.isEmpty ? nil : errors.joined(separator: " ")),
                windows: windows
            )
        case "system":
            switch object["subtype"] as? String {
            case "init":
                return .initialized(skills: object["skills"] as? [String], terminal: object["terminal_slash_commands"] as? [String],
                                    capabilities: object["capabilities"] as? [String] ?? [])
            case "commands_changed":
                return SlashParse.claudeRaw(object["commands"]).map { .commandList($0) } ?? .ignore
            case "session_state_changed":
                return .state(object["state"] as? String ?? "")
            case "background_tasks_changed":
                guard let tasks = object["tasks"] as? [Any] else { return .ignore }
                return .background(tasks.enumerated().map { i, task in
                    let t = task as? [String: Any] ?? [:]
                    let kind = t["task_type"] as? String ?? ""
                    let title = (t["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (t["subagent_type"] as? String) ?? kind
                    return ListedTask(id: t["task_id"] as? String ?? "task-\(i)", kind: kind, title: title,
                                      parent: t["parent_task_id"] as? String)
                })
            // Claude Code retrying a failed request (measured 2026-12-11, 2.1.332, network cut by sandbox-exec: ten
            // lines {attempt 1…10, max_retries 10, retry_delay_ms 512…38 000, error_status null, error "unknown"},
            // two minutes of them before the turn fails; its own terminal shows «API error · retrying in 4s ·
            // attempt 3/10»). error_status is null when no HTTP answer came: the connection itself failed.
            case "api_retry":
                return .retry(attempt: (object["attempt"] as? NSNumber)?.intValue ?? 0,
                              max: (object["max_retries"] as? NSNumber)?.intValue ?? 0,
                              delayMs: (object["retry_delay_ms"] as? NSNumber)?.intValue ?? 0,
                              status: (object["error_status"] as? NSNumber)?.intValue)
            // Compaction (Compaction.swift; the Agent SDK's «Slash commands» page). Measured 2026-12-14 on haiku, `/compact`
            // sent as a message after a 66K turn: `status` {status: "compacting"}, 50 s later `status` {status: null,
            // compact_result: "success"}, a second `init`, `compact_boundary` {compact_metadata: {trigger: "manual",
            // pre_tokens: 66078, post_tokens: 10601, duration_ms: 50036}}, two `user` lines (the summary, and
            // «<local-command-stdout>Compacted </local-command-stdout>»), then a `result` {result: "", usage all 0}. The next
            // turn read 59,804 tokens: post_tokens leaves out the system prompt and tools, so the readout takes
            // get_context_usage's answer instead. `status` also says «requesting» during any turn: only «compacting» counts.
            case "compact_boundary":
                let meta = object["compact_metadata"] as? [String: Any]
                return .compacted(before: (meta?["pre_tokens"] as? NSNumber)?.intValue)
            case "status":
                return .compacting(object["status"] as? String == "compacting")
            case "session_title_changed":
                guard let title = object["title"] as? String, !title.isEmpty else { return .ignore }
                return .title(title)
            default:
                return .ignore
            }
        case "control_response":
            guard let response = object["response"] as? [String: Any],
                  let id = response["request_id"] as? String else { return .ignore }
            if let answer = response["response"] as? [String: Any], let list = SlashParse.claudeRaw(answer["commands"]) {
                return .commandList(list)
            }
            let failed = response["subtype"] as? String == "error"
            var usage: ContextUsage?
            if let a = response["response"] as? [String: Any], let on = a["isAutoCompactEnabled"] as? Bool {
                func int(_ key: String) -> Int { (a[key] as? NSNumber)?.intValue ?? 0 }
                usage = ContextUsage(used: int("totalTokens"), model: a["model"] as? String ?? "",
                                     window: int("rawMaxTokens"), compactPoint: on ? int("autoCompactThreshold") : 0)
            }
            return .control(id: id, error: failed ? (response["error"] as? String ?? "error") : nil, usage: usage)
        default:
            return .ignore
        }
    }
}
