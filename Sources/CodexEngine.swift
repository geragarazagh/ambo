import Darwin
import Foundation

// Codex over OpenAI's official Codex CLI, `codex app-server` (JSON-RPC over stdio, the protocol the Codex IDE
// extension and the Codex app drive; its schema is printed by the CLI itself: `codex app-server generate-ts` /
// `generate-json-schema`). One process per open chat. Measured against codex-cli 0.177.0 without a
// sign-in (the frames: Tests/engine-harness/codex-fake, built from those real answers):
// - initialize {clientInfo, capabilities}, then the `initialized` notification; thread/start {cwd, model,
//   approvalPolicy "never", sandbox "danger-full-access"} (no approvals, full access: every chat runs as Claude's does
//   here, with --dangerously-skip-permissions) answers the thread at once, but the thread is written to disk only when
//   its first turn starts: thread/resume of a thread that never had a turn fails «no rollout found». So the session id
//   is reported on the first turn/started, and a saved id always names a thread that can be resumed.
// - thread/resume {threadId, the same settings, excludeTurns} reopens a saved thread with no history replay; if it
//   fails, a new thread starts and a note says so.
// - turn/start {threadId, input [text], model, effort, summary "auto"} answers the turn's id; model and effort apply to
//   that turn and the ones after it, so a model or effort change waits for the next turn/start. turn/steer
//   {expectedTurnId, input} adds a message to the running turn (it answers «no active turn to steer» once the turn
//   ended: then the message starts a new turn); turn/interrupt {threadId, turnId} ends it with status "interrupted".
// - Notifications: turn/started, turn/completed (status completed | interrupted | failed with turn.error),
//   item/started and item/completed (agentMessage, reasoning, commandExecution, fileChange, mcpToolCall, webSearch, …),
//   item/agentMessage/delta (prose), item/reasoning/summaryTextDelta (the reasoning summary: thinking),
//   thread/tokenUsage/updated (context), thread/name/updated (title), error {willRetry} (a request Codex retries by
//   itself, «Reconnecting... 2/5», or the turn's last error), warning.
// - Server requests (approvals) should not come with approvalPolicy "never"; any that do are accepted for the session,
//   anything else asked is refused, never left hanging.
// What could not be measured without a sign-in (no ChatGPT plan; the user's API key is the user's money): real streamed prose,
// reasoning summaries, tool items and token usage. Their shapes come from the generated schema.

@MainActor final class CodexEngine: Engine {

    var onEvent: ((EngineEvent) -> Void)?
    /// Raw stdout lines, for the harness and for debugging; nil in the app.
    var debugLog: ((String) -> Void)?

    private(set) var model: String
    private(set) var effort: String
    private let cwd: String
    private(set) var sessionId: String?

    private enum Phase { case stopped, starting, ready }
    private var phase = Phase.stopped
    private var child: ChildProcess?
    private var generation = 0
    private var isShutDown = false
    private var stderr = StderrTail()

    private var nextId = 1
    private var pending: [Int: (CodexWire.Response) -> Void] = [:]
    private var waiting: [String] = []          // messages sent before the thread was open
    private var threadId: String?
    private var announced = false               // the thread's id reported as the session (after its first turn started)

    private var turnId: String?                 // the running turn, once Codex named it
    private var turnStarting = false            // turn/start sent, not answered yet
    private var cut = false                     // stopped, or its turn failed: what is still unread waits for his next message
    private var starting = 0                    // how many messages the unanswered turn/start carries
    private var queued: [String] = []           // steers sent while turn/start was unanswered, or refused by the running turn
    private var steering = 0                    // turn/steer requests not answered yet
    private var interruptWanted = false
    private var errorShown = false              // this turn's error already reported (by an `error` notification)

    private var busy = false
    private var pieces = TurnPieces()
    private var streamed: Set<String> = []      // agentMessage / reasoning items whose text came as deltas
    private var summaryPart: [String: Int] = [:]

    init(config: EngineConfig) {
        model = config.model
        effort = config.effort
        cwd = config.cwd
        sessionId = config.resumeSessionId
        conversation = config.conversation
    }
    private let conversation: (@MainActor @Sendable () -> String?)?
    /// The conversation to put before the first message after a switch of provider, and whether the thread opened is a
    /// new one (none was saved, or the saved one could not be resumed): then all of it goes, not only what it missed.
    private var handover: String?

    var processID: pid_t? { child?.pid }

    // MARK: Engine

    func send(text: String, attachments: [String], quote: String?) {
        guard !isShutDown else { return }
        let content = PromptText.compose(text: text, attachments: attachments, quote: quote)
        guard !content.isEmpty else { return }
        cut = false   // typed after a Stop, he goes on
        if busy {
            pieces.markBoundary()
        } else {
            busy = true
            pieces.newTurn()
            post(.busy(true))
        }
        switch phase {
        case .ready:
            submit(content)
        case .starting:
            waiting.append(content)
        case .stopped:
            waiting.append(content)
            start()
        }
    }

    func interrupt() {
        guard busy else { return }
        cut = true
        // Sent and not yet in a turn: Stop lets them go here, and the chat hands them again with its next message.
        if waiting.count + queued.count > 0 { emit(.dropped(waiting.count + queued.count)) }
        waiting.removeAll()
        queued.removeAll()
        if let turnId, let threadId {
            request("turn/interrupt", ["threadId": threadId, "turnId": turnId]) { _ in }
        } else if turnStarting {
            interruptWanted = true
        } else {
            finishIfIdle()
        }
        // Stopped while it was still starting: a CLI that hangs there took every later message and answered none (GeminiEngine.letGo).
        if phase == .starting {
            generation += 1
            child?.terminate()
            child = nil
            phase = .stopped
            pending.removeAll()
        }
    }

    /// Codex takes the model and effort with each turn/start; a change made now applies from the next turn.
    func update(model newModel: String, effort newEffort: String) {
        guard !isShutDown else { return }
        model = newModel
        effort = newEffort
    }

    /// No compaction Ambo can ask for is documented for this CLI (Compaction.swift).
    func compact() -> Bool { false }

    var hasProcess: Bool { child != nil }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        // Sent and never handed to the CLI (it was still starting): they stay in the chat as unseen, as Stop leaves them.
        // Cleared without a word, a quit in those seconds left a message the model never got and nothing said so.
        if unread > 0 { emit(.dropped(unread)) }
        generation += 1
        child?.terminate()
        child = nil
        phase = .stopped
        pending.removeAll()
        waiting.removeAll()
        queued.removeAll()
        turnId = nil
        turnStarting = false
        steering = 0
        if busy { endTurn(deferred: true) }
    }

    /// The messages sent that no turn has taken: waiting for the thread, in a turn/start or turn/steer not answered, or
    /// refused. When the process goes, the chat keeps them as unseen and its next message brings them.
    private var unread: Int { waiting.count + queued.count + steering + (turnStarting ? starting : 0) }

    // MARK: Thread

    private func start() {
        guard let binary = EngineBinary.codex() else {
            failStart("Codex is not installed. Install it in Settings > Accounts.")
            return
        }
        generation += 1
        let gen = generation
        let wantsRaw = debugLog != nil
        stderr = StderrTail()
        threadId = nil
        do {
            child = try ChildProcess(
                executable: binary,
                arguments: ["app-server"],
                environment: EngineEnvironment.base,
                cwd: cwd,
                onStdoutLine: { [weak self, cwd] line in
                    let wire = CodexWire.parse(line, cwd: cwd)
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
        } catch {
            failStart("Could not start the Codex CLI: \(error)")
            return
        }
        phase = .starting
        request("initialize", CodexWire.initializeParams) { [weak self] response in
            guard let self else { return }
            if let error = response.error {
                self.failStart("Codex did not start: \(error)")
                return
            }
            self.notify("initialized", [:])
            self.openThread()
        }
    }

    /// No approvals and full access, as every chat runs.
    private var threadSettings: [String: Any] {
        ["cwd": cwd, "approvalPolicy": "never", "sandbox": "danger-full-access"]
    }

    private func openThread() {
        var fresh = threadSettings
        fresh["model"] = model
        guard let saved = sessionId else {
            request("thread/start", fresh) { [weak self] response in self?.threadOpened(response, resumed: false, note: nil) }
            return
        }
        var params = threadSettings
        params["threadId"] = saved
        params["excludeTurns"] = true
        request("thread/resume", params) { [weak self] resumed in
            guard let self else { return }
            if resumed.error == nil {
                self.threadOpened(resumed, resumed: true, note: nil)
                return
            }
            let reason = resumed.error ?? "unknown error"
            self.request("thread/start", fresh) { [weak self] response in
                self?.threadOpened(response, resumed: false,
                                   note: "The saved Codex session could not be opened (\(reason)).")
            }
        }
    }

    private func threadOpened(_ response: CodexWire.Response, resumed: Bool, note: String?) {
        guard let thread = response.threadId else {
            failStart("Codex did not open a session: \(response.error ?? "no thread id")")
            return
        }
        if let note {
            emit(.reopened(note))
            if handover == nil, let block = conversation?() { handover = block }
        }
        threadId = thread
        // A resumed thread is the saved one; a new one is reported once its first turn has started (written to disk).
        announced = resumed && thread == sessionId
        phase = .ready
        let queuedNow = waiting
        waiting.removeAll()
        for content in queuedNow { submit(content) }
        finishIfIdle()
    }

    // MARK: Turns

    /// A message: into the running turn when there is one, else a new turn.
    private func submit(_ text: String) {
        var content = text
        if let h = handover {
            content = HandoverText.prefixed(text, with: h)
            handover = nil
        }
        if turnId != nil {
            steer(content)
        } else if turnStarting {
            queued.append(content)
        } else {
            startTurn([content])
        }
    }

    private func startTurn(_ contents: [String]) {
        guard let threadId else { return }
        let content = contents.joined(separator: "\n\n")
        var params: [String: Any] = ["threadId": threadId, "input": CodexWire.input(content, skills: CodexSkills.paths(cwd)), "model": model, "summary": "auto"]
        if !effort.isEmpty { params["effort"] = effort }
        turnStarting = true
        cut = false
        starting = contents.count
        errorShown = false
        request("turn/start", params) { [weak self] response in
            guard let self else { return }
            self.turnStarting = false
            if let error = response.error {
                // The turn never began, so the model has not read the message. With others sent meanwhile it goes once
                // more together with them (they went alone before, and it was lost); alone, it is told as not delivered:
                // Try Again sends it again, not «Continue» to a thread that never saw it.
                let rest = self.queued
                self.queued.removeAll()
                self.interruptWanted = false
                if rest.isEmpty {
                    self.emit(.dropped(contents.count))
                    self.emit(.notStarted("Codex: \(error)"))
                    self.finishIfIdle()
                } else {
                    self.startTurn(contents + rest)
                }
                return
            }
            if self.turnId == nil, let id = response.turnId { self.turnId = id }
            let rest = self.queued
            self.queued.removeAll()
            for content in rest { self.submit(content) }
            if self.interruptWanted {
                self.interruptWanted = false
                self.interrupt()
            }
        }
    }

    private func steer(_ content: String) {
        guard let threadId, let expected = turnId else { return }
        steering += 1
        request("turn/steer", ["threadId": threadId, "expectedTurnId": expected, "input": CodexWire.input(content, skills: CodexSkills.paths(cwd))]) { [weak self] response in
            guard let self else { return }
            self.steering -= 1
            if response.error != nil {
                // The turn ended before the message reached it: the message starts the next turn (or joins it).
                if self.turnId != expected, !self.cut {
                    self.submit(content)
                    return
                }
                // This turn takes no message (a review, a compaction): it starts the next one, as it would from the queue.
                if self.cut { self.emit(.dropped(1)) } else { self.queued.append(content) }
            }
            self.finishIfIdle()
        }
    }

    private func finishIfIdle() {
        guard busy, phase != .starting, turnId == nil, !turnStarting, steering == 0, waiting.isEmpty, queued.isEmpty else { return }
        endTurn(deferred: false)
    }

    /// Steps Codex left open (an interrupt, a crash) are finished as failed before idle.
    private func endTurn(deferred: Bool) {
        busy = false
        var events: [EngineEvent] = pieces.drainOpen().map { .toolFinished(id: $0, failed: true, output: nil) }
        events.append(.busy(false))
        for event in events { if deferred { post(event) } else { emit(event) } }
    }

    private func failStart(_ message: String) {
        if unread > 0 { post(.dropped(unread)) }
        waiting.removeAll()
        queued.removeAll()
        if let child {
            child.terminate()
            self.child = nil
            generation += 1
        }
        phase = .stopped
        pending.removeAll()
        turnId = nil
        turnStarting = false
        interruptWanted = false             // its turn/start will never answer; a Stop kept here would end the next turn
        steering = 0
        post(.notStarted(message))
        if busy { endTurn(deferred: true) }
    }

    private func exited(code: Int32, generation gen: Int) {
        guard gen == generation else { return }
        child = nil
        let wasRunning = turnId != nil || turnStarting || phase == .starting
        // Ended before a turn began: the message waiting for it reached nobody.
        let reachedNobody = turnId == nil && unread > 0
        if unread > 0 { emit(.dropped(unread)) }
        phase = .stopped
        threadId = nil
        pending.removeAll()
        waiting.removeAll()
        queued.removeAll()
        turnId = nil
        turnStarting = false
        interruptWanted = false             // its turn/start will never answer; a Stop kept here would end the next turn
        steering = 0
        // The reason first: the turn it ends is a failed one (the queue waits, the chat is unread).
        if !isShutDown, code != 0 || wasRunning {
            let how = code < 0 ? "signal \(-code)" : "exit code \(code)"
            let detail = stderr.lastLines
            let text = "Codex stopped (\(how))" + (detail.isEmpty ? "." : ": \(detail)")
            emit(reachedNobody ? .notStarted(text) : .error(text))
        }
        if busy { endTurn(deferred: false) }
    }

    // MARK: JSON-RPC

    @discardableResult
    private func request(_ method: String, _ params: [String: Any], completion: @escaping (CodexWire.Response) -> Void) -> Int {
        let id = nextId
        nextId += 1
        pending[id] = completion
        write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func write(_ object: [String: Any]) {
        guard let data = JSONLine.encode(object) else { return }
        child?.write(data)
    }

    private func emit(_ event: EngineEvent) { onEvent?(event) }

    /// For events raised inside a call from the UI: delivered on the next main-queue turn (see ClaudeEngine).
    private func post(_ event: EngineEvent) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onEvent?(event) }
        }
    }

    private func receive(_ wire: CodexWire, raw: String?, generation gen: Int) {
        guard gen == generation else { return }
        if let raw { debugLog?(raw) }
        switch wire {
        case .ignore:
            break
        case .response(let response):
            pending.removeValue(forKey: response.id)?(response)
        case .request(let id, let method):
            if let answer = CodexWire.approval(method) {
                write(["jsonrpc": "2.0", "id": id.json, "result": answer])
            } else {
                write(["jsonrpc": "2.0", "id": id.json, "error": ["code": -32601, "message": "Method not supported: \(method)"]])
            }
        case .note(let thread, let note):
            if let thread, let threadId, thread != threadId { break }
            handle(note)
        }
    }

    private func handle(_ note: CodexWire.Note) {
        switch note {
        case .turnStarted(let turn):
            if turnId == nil { turnId = turn }
            if !announced, let threadId {
                announced = true
                sessionId = threadId
                emit(.session(id: threadId))
            }
        case .turnCompleted(let turn, let status, let error):
            guard turnId == nil || turn == turnId else { break }
            turnId = nil
            if status == "failed" { cut = true }
            if status == "failed", !errorShown { emit(.error(error ?? "The Codex turn failed.")) }
            errorShown = false
            if !queued.isEmpty, !turnStarting, phase == .ready {
                let rest = queued
                queued.removeAll()
                if cut { emit(.dropped(rest.count)) } else { startTurn(rest) }
            }
            finishIfIdle()
        case .itemStarted(let item):
            guard busy else { break }
            if case .tool(let step, let ended) = item, pieces.start(step.id) {
                emit(.toolStarted(step))
                if let ended, pieces.finish(step.id) { emit(.toolFinished(id: step.id, failed: ended.failed, output: ended.output)) }
            }
        case .itemCompleted(let item):
            guard busy else { break }
            switch item {
            case .message(let id, let text):
                if !streamed.contains(id), !text.isEmpty {
                    if pieces.prose() { emit(.assistantBreak) }
                    emit(.assistantText(text))
                }
                streamed.remove(id)
                pieces.markBoundary()
            case .reasoning(let id, let summary):
                let text = summary.joined(separator: "\n\n")
                if !streamed.contains(id), !text.isEmpty {
                    pieces.thinking()
                    emit(.thinking(text))
                }
                streamed.remove(id)
                summaryPart.removeValue(forKey: id)
            case .tool(let step, let ended):
                // Items without a running state (a web search) arrive whole here.
                if pieces.start(step.id) { emit(.toolStarted(step)) }
                if pieces.finish(step.id) {
                    emit(.toolFinished(id: step.id, failed: ended?.failed ?? false, output: ended?.output))
                }
            case .other:
                break
            }
        case .messageDelta(let item, let text):
            guard busy, !text.isEmpty else { break }
            streamed.insert(item)
            if pieces.prose() { emit(.assistantBreak) }
            emit(.assistantText(text))
        case .summaryDelta(let item, let index, let text):
            guard busy, !text.isEmpty else { break }
            streamed.insert(item)
            pieces.thinking()
            if let last = summaryPart[item], index > last { emit(.thinking("\n\n")) }
            summaryPart[item] = index
            emit(.thinking(text))
        case .tokens(let used, let window):
            emit(.context(used: used, window: window))
        case .name(let name):
            emit(.title(name))
        case .error(let message, let retry):
            if let retry {
                emit(.retrying(RetryNote(attempt: retry.attempt, max: retry.max, next: Date(), connection: retry.connection)))
            } else {
                errorShown = turnId != nil || turnStarting
                emit(.error(message))
            }
        case .other:
            break
        }
    }
}

/// One stdout line of `codex app-server`, reduced off the main thread to what the engine uses.
enum CodexWire: Sendable {
    enum RPCId: Sendable {
        case int(Int)
        case string(String)
        var json: Any {
            switch self {
            case .int(let value): return value
            case .string(let value): return value
            }
        }
    }

    struct Response: Sendable {
        var id: Int
        var error: String?
        var threadId: String?
        var turnId: String?
    }

    struct Ending: Sendable {
        var failed: Bool
        var output: String?
    }

    struct Retry: Sendable {
        var attempt: Int
        var max: Int
        var connection: Bool
    }

    enum Item: Sendable {
        case message(id: String, text: String)
        case reasoning(id: String, summary: [String])
        case tool(ToolStep, ended: Ending?)     // ended: nil while it runs
        case other
    }

    enum Note: Sendable {
        case turnStarted(turn: String)
        case turnCompleted(turn: String, status: String, error: String?)
        case itemStarted(Item)
        case itemCompleted(Item)
        case messageDelta(item: String, String)
        case summaryDelta(item: String, index: Int, String)
        case tokens(used: Int, window: Int)
        case name(String)
        case error(String, retry: Retry?)
        case other
    }

    case ignore
    case response(Response)
    case request(id: RPCId, method: String)
    case note(thread: String?, Note)

    static var initializeParams: [String: Any] { [
        "clientInfo": ["name": "ambo", "title": "Ambo", "version": "1.0"],
        "capabilities": ["experimentalApi": false, "requestAttestation": false],
    ] }

    static func text(_ content: String) -> [String: Any] { ["type": "text", "text": content, "text_elements": [Any]()] }

    /// The message's text, and a `skill` item for each Codex skill it names as «/name» or «$name» (the «/» menu puts
    /// the first; Codex's own terminal uses the second): the item is how the app-server takes a skill, the text stays.
    static func input(_ content: String, skills: [String: String]) -> [[String: Any]] {
        var items = [text(content)]
        guard !skills.isEmpty else { return items }
        var named = Set<String>()
        for m in content.matches(of: /(?:^|\s)[\/$]([A-Za-z0-9_.:\-]+)/) {
            let name = String(m.1)
            if let path = skills[name], named.insert(name).inserted { items.append(["type": "skill", "name": name, "path": path]) }
        }
        return items
    }

    /// The answer to an approval Codex asks for although the thread runs with approvalPolicy "never": allowed for the
    /// session (v2 requests take "acceptForSession", the older ones "approved_for_session"). nil: not an approval.
    static func approval(_ method: String) -> [String: Any]? {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval": return ["decision": "acceptForSession"]
        case "applyPatchApproval", "execCommandApproval": return ["decision": "approved_for_session"]
        // An MCP server asking the user for input: nobody is asked in a chat that runs without prompts.
        case "mcpServer/elicitation/request": return ["action": "decline", "content": NSNull(), "_meta": NSNull()]
        default: return nil
        }
    }

    /// `cwd` is the chat's working directory: paths in tool steps are shown relative to it.
    static func parse(_ line: Data, cwd: String = ToolSummary.cwd) -> CodexWire {
        guard let object = JSONLine.decode(line) else { return .ignore }
        let method = object["method"] as? String
        let rawId = object["id"]
        if let method {
            let params = object["params"] as? [String: Any] ?? [:]
            guard let rawId else { return .note(thread: params["threadId"] as? String, parseNote(method, params, cwd: cwd)) }
            let id: RPCId
            if let number = rawId as? Int { id = .int(number) } else { id = .string("\(rawId)") }
            return .request(id: id, method: method)
        }
        guard let id = rawId as? Int else { return .ignore }
        var response = Response(id: id)
        if let error = object["error"] as? [String: Any] {
            response.error = error["message"] as? String ?? "error \(error["code"] ?? "")"
        }
        if let result = object["result"] as? [String: Any] {
            response.threadId = (result["thread"] as? [String: Any])?["id"] as? String
            response.turnId = (result["turn"] as? [String: Any])?["id"] as? String
        }
        return .response(response)
    }

    private static func parseNote(_ method: String, _ p: [String: Any], cwd: String) -> Note {
        switch method {
        case "turn/started":
            guard let id = (p["turn"] as? [String: Any])?["id"] as? String else { return .other }
            return .turnStarted(turn: id)
        case "turn/completed":
            guard let turn = p["turn"] as? [String: Any], let id = turn["id"] as? String else { return .other }
            let error = (turn["error"] as? [String: Any]).map(errorText)
            return .turnCompleted(turn: id, status: turn["status"] as? String ?? "completed", error: error)
        case "item/started", "item/completed":
            guard let item = p["item"] as? [String: Any] else { return .other }
            let parsed = parseItem(item, cwd: cwd)
            return method == "item/started" ? .itemStarted(parsed) : .itemCompleted(parsed)
        case "item/agentMessage/delta":
            guard let item = p["itemId"] as? String, let delta = p["delta"] as? String else { return .other }
            return .messageDelta(item: item, delta)
        case "item/reasoning/summaryTextDelta":
            guard let item = p["itemId"] as? String, let delta = p["delta"] as? String else { return .other }
            return .summaryDelta(item: item, index: p["summaryIndex"] as? Int ?? 0, delta)
        case "thread/tokenUsage/updated":
            guard let usage = p["tokenUsage"] as? [String: Any], let window = usage["modelContextWindow"] as? Int, window > 0,
                  let used = (usage["last"] as? [String: Any])?["totalTokens"] as? Int else { return .other }
            return .tokens(used: used, window: window)
        case "thread/name/updated":
            guard let name = p["threadName"] as? String, !name.isEmpty else { return .other }
            return .name(name)
        case "error":
            guard let error = p["error"] as? [String: Any] else { return .other }
            let text = errorText(error)
            guard p["willRetry"] as? Bool == true else { return .error(text, retry: nil) }
            return .error(text, retry: retry(error))
        default:
            return .other
        }
    }

    /// The error as Codex words it, with its details when they add something; a 401 says that Codex has no sign-in.
    static func errorText(_ error: [String: Any]) -> String {
        var text = error["message"] as? String ?? "Codex error"
        if let more = error["additionalDetails"] as? String, !more.isEmpty, !text.contains(more) { text += " (\(more))" }
        if httpStatus(error["codexErrorInfo"]) == 401 || error["codexErrorInfo"] as? String == "unauthorized" {
            text = "Codex is not signed in (codex login): " + text
        }
        // The plan's limit (CodexErrorInfo «usageLimitExceeded», app-server schema): said in the words the app
        // tells a limit by («limit» with «reached»: AutoResume.isLimit), whatever Codex's own message says, so «Continue on …» is offered.
        if error["codexErrorInfo"] as? String == "usageLimitExceeded", !{ let t = text.lowercased(); return t.contains("limit") && (t.contains("hit") || t.contains("reached")) }() {
            text = "Usage limit reached: " + text
        }
        return text
    }

    /// «Reconnecting... 2/5»: which try of how many; a connection failure when no HTTP status came back.
    private static func retry(_ error: [String: Any]) -> Retry {
        let message = error["message"] as? String ?? ""
        var attempt = 0, max = 0
        if let r = message.range(of: #"[0-9]+/[0-9]+"#, options: .regularExpression) {
            let parts = message[r].split(separator: "/").compactMap { Int($0) }
            if parts.count == 2 { attempt = parts[0]; max = parts[1] }
        }
        return Retry(attempt: attempt, max: max, connection: httpStatus(error["codexErrorInfo"]) == nil)
    }

    /// The HTTP status inside codexErrorInfo's variant ({"responseStreamDisconnected": {"httpStatusCode": 401}}).
    private static func httpStatus(_ info: Any?) -> Int? {
        guard let info = info as? [String: Any] else { return nil }
        for value in info.values {
            if let status = (value as? [String: Any])?["httpStatusCode"] as? Int { return status }
        }
        return nil
    }

    private static func parseItem(_ item: [String: Any], cwd: String) -> Item {
        guard let type = item["type"] as? String, let id = item["id"] as? String else { return .other }
        switch type {
        case "agentMessage":
            return .message(id: id, text: item["text"] as? String ?? "")
        case "reasoning":
            return .reasoning(id: id, summary: item["summary"] as? [String] ?? [])
        default:
            guard let step = ToolSummary.codex(id: id, type: type, item: item, cwd: cwd) else { return .other }
            return .tool(step, ended: ending(type, item))
        }
    }

    /// nil while the item runs; once it ends, whether it failed and what came back.
    private static func ending(_ type: String, _ item: [String: Any]) -> Ending? {
        let status = item["status"] as? String
        if status == "inProgress" { return nil }
        // Items with no status (a web search, a picture viewed) are over when they are reported completed.
        let failed = ["failed", "declined", "interrupted"].contains(status ?? "")
        switch type {
        case "commandExecution":
            guard status != nil else { return nil }
            let code = item["exitCode"] as? Int
            return Ending(failed: failed || (code ?? 0) != 0, output: (item["aggregatedOutput"] as? String).map(ToolSummary.capped))
        case "fileChange":
            guard status != nil else { return nil }
            return Ending(failed: failed, output: nil)
        case "mcpToolCall":
            guard status != nil else { return nil }
            if let message = (item["error"] as? [String: Any])?["message"] as? String { return Ending(failed: true, output: message) }
            let content = (item["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let text = content.map { ($0["text"] as? String) ?? ($0["type"] as? String).map { "[\($0)]" } ?? "" }.joined(separator: "\n")
            return Ending(failed: failed, output: text.isEmpty ? nil : ToolSummary.capped(text))
        case "dynamicToolCall":
            guard status != nil else { return nil }
            let content = item["contentItems"] as? [[String: Any]] ?? []
            let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return Ending(failed: failed || item["success"] as? Bool == false, output: text.isEmpty ? nil : ToolSummary.capped(text))
        case "collabAgentToolCall":
            guard status != nil else { return nil }
            return Ending(failed: failed, output: nil)
        case "imageGeneration":
            return Ending(failed: item["failure"] is [String: Any] || failed, output: item["savedPath"] as? String)
        default:
            return status == nil ? nil : Ending(failed: failed, output: nil)
        }
    }
}

private extension CodexWire.Response {
    init(id: Int) {
        self.init(id: id, error: nil, threadId: nil, turnId: nil)
    }
}

extension ToolSummary {
    /// A Codex thread item that is work (not prose, reasoning or the user's message) as a step; nil for the rest
    /// (plans, sub-agent activity, review markers).
    static func codex(id: String, type: String, item: [String: Any], cwd: String = ToolSummary.cwd) -> ToolStep? {
        func s(_ key: String) -> String { (item[key] as? String) ?? "" }
        func step(_ verb: String, _ detail: String, _ symbol: String, input: String = "") -> ToolStep {
            ToolStep(id: id, verb: verb, detail: oneLine(detail), symbol: symbol, input: capped(input))
        }
        switch type {
        case "commandExecution":
            let command = shellBody(s("command"))
            let actions = item["commandActions"] as? [[String: Any]] ?? []
            // One parsed action that reads, lists or searches: said as Claude's Read / Listed / Searched lines are.
            if actions.count == 1, let a = actions.first {
                switch a["type"] as? String {
                case "read":
                    if let p = a["path"] as? String { return step("Read", path(p, cwd: cwd), "doc.text", input: command) }
                case "listFiles":
                    return step("Listed", (a["path"] as? String).map { path($0, cwd: cwd) } ?? command, "folder", input: command)
                case "search":
                    if let q = a["query"] as? String {
                        let p = (a["path"] as? String).map { " in " + path($0, cwd: cwd) } ?? ""
                        return step("Searched", "\"\(q)\"" + p, "magnifyingglass", input: command)
                    }
                default: break
                }
            }
            return step("Ran", command, "terminal", input: command)
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]] ?? []
            let paths = changes.compactMap { $0["path"] as? String }.map { path($0, cwd: cwd) }
            let kinds = Set(changes.compactMap { ($0["kind"] as? [String: Any])?["type"] as? String })
            let verb = kinds == ["add"] ? "Wrote" : kinds == ["delete"] ? "Deleted" : "Edited"
            let diff = changes.map { c -> String in
                let p = (c["path"] as? String).map { path($0, cwd: cwd) } ?? ""
                return "\(p)\n\(c["diff"] as? String ?? "")"
            }.joined(separator: "\n\n")
            return step(verb, paths.joined(separator: ", "), verb == "Deleted" ? "trash" : verb == "Wrote" ? "square.and.pencil" : "pencil",
                        input: diff)
        case "mcpToolCall":
            let server = s("server").replacingOccurrences(of: "-", with: " ").capitalized
            let tool = s("tool").replacingOccurrences(of: "_", with: " ")
            let args = item["arguments"].map { pretty($0) } ?? ""
            return step(server + ": " + tool, compactJSON(item["arguments"]), "puzzlepiece", input: args)
        case "dynamicToolCall":
            let args = item["arguments"].map { pretty($0) } ?? ""
            return step(s("tool"), compactJSON(item["arguments"]), "wrench.and.screwdriver", input: args)
        case "webSearch":
            let action = item["action"] as? [String: Any]
            switch action?["type"] as? String {
            case "openPage": return step("Opened", action?["url"] as? String ?? s("query"), "globe")
            case "findInPage": return step("Searched the page", action?["pattern"] as? String ?? s("query"), "globe")
            default: return step("Searched the web", s("query"), "globe")
            }
        case "imageView":
            return step("Viewed", path(s("path"), cwd: cwd), "photo")
        case "imageGeneration":
            return step("Generated an image", s("revisedPrompt"), "photo")
        case "collabAgentToolCall":
            let prompt = s("prompt")
            switch s("tool") {
            case "spawnAgent": return step("Started a helper", prompt, "person.2", input: prompt)
            case "wait": return step("Waited for helpers", "", "person.2")
            default: return step("Helpers: " + s("tool"), prompt, "person.2", input: prompt)
            }
        case "sleep":
            let ms = item["durationMs"] as? Int ?? 0
            return step("Waited", ms > 0 ? "\(ms / 1000) s" : "", "clock")
        case "contextCompaction":
            return step("Compacted the context", "", "archivebox")
        default:
            return nil
        }
    }

    /// Arguments on one line, as Claude's MCP steps show them.
    private static func compactJSON(_ value: Any?) -> String {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let d = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// The command Codex runs inside its shell («/bin/zsh -lc 'ls -la'» → «ls -la»); any other command as it is.
    static func shellBody(_ command: String) -> String {
        guard let r = command.range(of: #"^(/bin/|/usr/bin/)?(ba|z)?sh -l?c "#, options: .regularExpression) else { return command }
        var body = String(command[r.upperBound...])
        if body.count >= 2, let f = body.first, f == body.last, f == "'" || f == "\"" {
            body = String(body.dropFirst().dropLast())
            if f == "'" { body = body.replacingOccurrences(of: #"'\''"#, with: "'") }
        }
        return body
    }
}
