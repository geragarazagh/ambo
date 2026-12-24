import Darwin
import Foundation

// Gemini over the official Antigravity CLI, `agy acp --dangerously-skip-permissions` (Agent Client Protocol,
// JSON-RPC 2.0 over stdio), one process per open chat. Verified against antigravity-cli 1.5.25
// (Tests/engine-harness/last-run.txt).
//
// What agy gives, and how it is used here:
// - initialize (protocolVersion 1), then session/new, or session/resume of a saved session (no history replay;
//   session/load replays it and is only the fallback, its replay muted). Either result lists availableModels
//   as `<model>-<effort>` ids and resets the model to agy's default, so the model is always set afterwards.
// - session/set_model with `<model>-<effort>` sets both (agy confirms in config_option_update model and
//   thought_level). Unknown ids fail with a JSON-RPC error.
// - session/prompt runs a turn; its response (stopReason) ends it. A second session/prompt while one runs makes
//   agy end the running one at once (its response arrives with end_turn) and start the new one: that is the
//   steering here. session/cancel ends the turn with stopReason cancelled; the session goes on.
// - session/update notifications: agent_message_chunk (prose), agent_thought_chunk (thinking), tool_call and
//   tool_call_update (steps), usage_update (used/size), session_info_update (title). Plans are not shown.
//   Measured on 1.5.25, 2026-12-08: tool_call carries toolCallId, title, kind, status "in_progress", locations
//   [{path}], rawInput and agy's own `name` (run_command, read_file, write_file); the update repeats them with
//   status "completed" or "failed" and a rawOutput. A shell command that exits non-zero is "completed" with
//   rawOutput.exit_code != 0, shown as failed like Claude's. Thoughts stream for the Claude models agy serves;
//   Gemini 4 Hydrogen at low effort sent none.
// - available_commands_update (measured 1.5.25, 2026-12-14): right after session/new or resume, its commands and skills
//   in one list of {name, description}; passed on as the «/» menu's list (Slash.swift). A prompt that begins «/name»
//   runs one (ACP, «Slash Commands»).

@MainActor final class GeminiEngine: Engine {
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
    private var pending: [Int: (GeminiWire.Response) -> Void] = [:]
    private var waiting: [String] = []          // prompts sent before the session was ready
    private var prompts: Set<Int> = []          // session/prompt requests not yet answered
    private var availableModels: [String] = []
    private var currentWire: String?
    private var replaying = false               // session/load replays history as updates: muted

    private var busy = false
    private var pieces = TurnPieces()

    init(config: EngineConfig) {
        model = config.model
        effort = config.effort
        cwd = config.cwd
        sessionId = config.resumeSessionId
        conversation = config.conversation
    }
    private let conversation: (@MainActor @Sendable () -> String?)?
    /// The chosen model was not taken (Antigravity has none of that name, or refused it): nothing is sent until it is, or
    /// the next message went to agy's default model under the chosen one's name.
    private var modelRefused = false
    /// The conversation to put before the first prompt after a switch of provider, and whether the session opened is a
    /// new one (none was saved, or the saved one could not be opened): then all of it goes, not only what it missed.
    private var handover: String?

    var processID: pid_t? { child?.pid }

    // MARK: Engine

    func send(text: String, attachments: [String], quote: String?) {
        guard !isShutDown else { return }
        let content = PromptText.compose(text: text, attachments: attachments, quote: quote)
        guard !content.isEmpty else { return }
        if busy {
            pieces.markBoundary()
        } else {
            busy = true
            pieces.newTurn()
            post(.busy(true))
        }
        switch phase {
        case .ready:
            guard modelRefused else { prompt(content); break }
            applyModel(lost: true) { [weak self] ok in
                guard let self else { return }
                if ok { self.prompt(content) } else { self.lost(1); self.finishIfIdle() }
            }
        case .starting:
            waiting.append(content)
        case .stopped:
            waiting.append(content)
            start()
        }
    }

    func interrupt() {
        guard busy else { return }
        // A stopped compaction did not happen: no «Conversation compacted» mark for it.
        if compactAsked { compactAsked = false; post(.compacting(false)) }
        if !waiting.isEmpty {
            emit(.dropped(waiting.count))
            waiting.removeAll()
            finishIfIdle()
        }
        if phase == .starting { letGo() }
        guard phase == .ready, let sessionId, !prompts.isEmpty else { return }
        notify("session/cancel", ["sessionId": sessionId])
    }

    /// Stopped while it was still starting: a CLI that hangs there took every later message and answered none, and no turn ran for a
    /// second Stop to end. The next message starts another.
    private func letGo() {
        generation += 1
        child?.terminate()
        child = nil
        phase = .stopped
        currentWire = nil
        replaying = false
        pending.removeAll()
    }

    func update(model newModel: String, effort newEffort: String) {
        guard !isShutDown else { return }
        model = newModel
        effort = newEffort
        guard phase == .ready else { return }
        applyModel { _ in }
    }

    /// `/compact` as the prompt itself: agy lists `compact` among its available commands over ACP (asked live
    /// 2026-12-15) and documents bare `/compact` as «compact and stop» (antigravity.google/docs/commands/compact).
    /// Only between turns, on a session that has a conversation. «Compacting» shows until the turn ends.
    func compact() -> Bool {
        guard !isShutDown, !busy, sessionId != nil, let command = Compaction.command(.gemini) else { return false }
        compactAsked = true
        send(text: command, attachments: [], quote: nil)
        post(.compacting(true))
        return true
    }
    private var compactAsked = false

    var hasProcess: Bool { child != nil }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        // Sent and never handed to the CLI (it was still starting): they stay in the chat as unseen, as Stop leaves them.
        // Cleared without a word, a quit in those seconds left a message the model never got and nothing said so.
        if waiting.count > 0 { emit(.dropped(waiting.count)) }
        generation += 1
        compactAsked = false
        child?.terminate()
        child = nil
        phase = .stopped
        pending.removeAll()
        prompts.removeAll()
        waiting.removeAll()
        if busy { endTurn(deferred: true) }
    }

    // MARK: Session

    private func start() {
        guard let binary = EngineBinary.agy() else {
            failStart("Antigravity is not installed. Install it in Settings > Accounts.")
            return
        }
        generation += 1
        let gen = generation
        let wantsRaw = debugLog != nil
        stderr = StderrTail()
        currentWire = nil
        do {
            child = try ChildProcess(
                executable: binary,
                arguments: ["acp", "--dangerously-skip-permissions"],
                environment: EngineEnvironment.base,
                cwd: cwd,
                onStdoutLine: { [weak self, cwd] line in
                    let wire = GeminiWire.parse(line, cwd: cwd)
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
            failStart("Could not start the Antigravity CLI: \(error)")
            return
        }
        phase = .starting
        let initialize: [String: Any] = [
            "protocolVersion": 1,
            "clientCapabilities": [String: Any](),
            "clientInfo": ["name": "Ambo", "version": "1.0"],
        ]
        request("initialize", initialize) { [weak self] response in
            guard let self else { return }
            if let error = response.error {
                self.failStart("Antigravity did not start: \(error)")
                return
            }
            self.openSession()
        }
    }

    private func openSession() {
        let base: [String: Any] = ["cwd": cwd, "mcpServers": [Any]()]
        guard let saved = sessionId else {
            request("session/new", base) { [weak self] response in self?.sessionOpened(response, note: nil) }
            return
        }
        var params = base
        params["sessionId"] = saved
        request("session/resume", params) { [weak self] resumed in
            guard let self else { return }
            if resumed.error == nil {
                self.sessionOpened(resumed, note: nil)
                return
            }
            self.replaying = true
            self.request("session/load", params) { [weak self] loaded in
                guard let self else { return }
                self.replaying = false
                if loaded.error == nil {
                    self.sessionOpened(loaded, note: nil)
                    return
                }
                let reason = resumed.error ?? loaded.error ?? "unknown error"
                self.request("session/new", base) { [weak self] fresh in
                    self?.sessionOpened(fresh, note: "The saved Gemini session could not be opened (\(reason)).")
                }
            }
        }
    }

    private func sessionOpened(_ response: GeminiWire.Response, note: String?) {
        guard let session = response.session else {
            failStart("Antigravity did not open a session: \(response.error ?? "no session id")")
            return
        }
        if let note {
            emit(.reopened(note))
            if handover == nil, let block = conversation?() { handover = block }
        }
        if session.sessionId != sessionId {
            sessionId = session.sessionId
            emit(.session(id: session.sessionId))
        }
        availableModels = session.models
        currentWire = session.currentModel
        applyModel(lost: !waiting.isEmpty) { [weak self] ok in
            guard let self else { return }
            self.phase = .ready
            let queued = self.waiting
            self.waiting.removeAll()
            if ok {
                for content in queued { self.prompt(content) }
            } else {
                self.lost(queued.count)
                self.finishIfIdle()
            }
        }
    }

    /// The last `n` messages reached nobody: the chat keeps them as unseen and its next message brings them. Without it a
    /// message the CLI never had was gone from the talk as soon as another one was sent.
    private func lost(_ n: Int) {
        // One was Ambo's own `/compact`: nothing was compacted, and no message of his is lost by it.
        let own = compactAsked ? 1 : 0
        if compactAsked { compactAsked = false; emit(.compacting(false)) }
        if n > own { emit(.dropped(n - own)) }
    }

    /// The wire id for the chosen model and effort. An effort the model lacks falls to the nearest lower one
    /// it has (Carbon has no xhigh, no Gemini has max), else to its lowest; a model with no effort variants is
    /// used as is.
    private func wireModel() -> String? {
        let exact = "\(model)-\(effort)"
        if availableModels.isEmpty || availableModels.contains(exact) { return exact }
        let levels = EffortLevel.ordered
        let supported = levels.filter { availableModels.contains("\(model)-\($0)") }
        if let lowest = supported.first {
            let wanted = levels.firstIndex(of: effort) ?? levels.count - 1
            let fit = supported.last { (levels.firstIndex(of: $0) ?? 0) <= wanted } ?? lowest
            return "\(model)-\(fit)"
        }
        return availableModels.contains(model) ? model : nil
    }

    /// `lost`: a message waits for the model and is dropped if it is refused, so the refusal says the message reached
    /// nobody (`notStarted`: Try Again sends it again, not «Continue» to a session that never saw it).
    private func applyModel(lost: Bool = false, then: @escaping (Bool) -> Void) {
        guard let sessionId else {
            then(false)
            return
        }
        guard let wire = wireModel() else {
            modelRefused = true
            emit(lost ? .notStarted("Antigravity has no model \(model).") : .notice("Antigravity has no model \(model)."))
            then(false)
            return
        }
        if wire == currentWire {
            modelRefused = false
            then(true)
            return
        }
        request("session/set_model", ["sessionId": sessionId, "modelId": wire]) { [weak self] response in
            guard let self else { return }
            if let error = response.error {
                self.modelRefused = true
                self.emit(lost ? .notStarted("Model \(wire): \(error)") : .notice("Model \(wire): \(error)"))
                then(false)
            } else {
                self.modelRefused = false
                self.currentWire = wire
                // Another model was chosen while this one was being set.
                if self.wireModel() != wire { self.applyModel(lost: lost, then: then) } else { then(true) }
            }
        }
    }

    private func prompt(_ text: String) {
        guard let sessionId else { return }
        var content = text
        if let h = handover {
            content = HandoverText.prefixed(text, with: h)
            handover = nil
        }
        let block: [String: Any] = ["type": "text", "text": content]
        let id = request("session/prompt", ["sessionId": sessionId, "prompt": [block]]) { [weak self] response in
            self?.promptEnded(response)
        }
        prompts.insert(id)
    }

    private func promptEnded(_ response: GeminiWire.Response) {
        prompts.remove(response.id)
        if let error = response.error {
            // A compaction that failed did not happen: no «Conversation compacted» mark for it (as after Stop).
            if compactAsked { compactAsked = false; emit(.compacting(false)) }
            emit(.error(error))
        } else if response.stopReason == "refusal" {
            if compactAsked { compactAsked = false; emit(.compacting(false)) }
            emit(.error("The model refused to answer."))
        }
        finishIfIdle()
    }

    private func finishIfIdle() {
        guard busy, prompts.isEmpty, waiting.isEmpty else { return }
        endTurn(deferred: false)
    }

    /// Steps agy left open (a cancel, a superseded prompt, a crash) are finished as failed before idle.
    private func endTurn(deferred: Bool) {
        busy = false
        var events: [EngineEvent] = pieces.drainOpen().map { .toolFinished(id: $0, failed: true, output: nil) }
        if compactAsked {
            compactAsked = false
            events += [.compacting(false), .compacted(before: nil)]
        }
        events.append(.busy(false))
        for event in events { if deferred { post(event) } else { emit(event) } }
    }

    private func failStart(_ message: String) {
        let his = waiting.count - (compactAsked ? 1 : 0)
        if his > 0 { post(.dropped(his)) }
        waiting.removeAll()
        if let child {
            child.terminate()
            self.child = nil
            generation += 1
        }
        phase = .stopped
        if compactAsked { compactAsked = false; post(.compacting(false)) }
        post(.notStarted(message))
        if busy, prompts.isEmpty { endTurn(deferred: true) }
    }

    private func exited(code: Int32, generation gen: Int) {
        guard gen == generation else { return }
        child = nil
        let wasRunning = !prompts.isEmpty || phase == .starting
        // Ended before any prompt went out: the message waiting for the session reached nobody.
        let unread = prompts.isEmpty && !waiting.isEmpty
        let his = waiting.count - (compactAsked ? 1 : 0)
        if his > 0 { emit(.dropped(his)) }
        phase = .stopped
        currentWire = nil
        pending.removeAll()
        prompts.removeAll()
        waiting.removeAll()
        // The process ended under a compaction: it did not happen.
        if compactAsked { compactAsked = false; emit(.compacting(false)) }
        // The reason first: the turn it ends is a failed one (the queue waits, the chat is unread).
        if !isShutDown, code != 0 || wasRunning {
            let how = code < 0 ? "signal \(-code)" : "exit code \(code)"
            let detail = stderr.lastLines
            let text = "Antigravity stopped (\(how))" + (detail.isEmpty ? "." : ": \(detail)")
            emit(unread ? .notStarted(text) : .error(text))
        }
        if busy { endTurn(deferred: false) }
    }

    // MARK: JSON-RPC

    @discardableResult
    private func request(_ method: String, _ params: [String: Any], completion: @escaping (GeminiWire.Response) -> Void) -> Int {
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

    private func receive(_ wire: GeminiWire, raw: String?, generation gen: Int) {
        guard gen == generation else { return }
        if let raw { debugLog?(raw) }
        switch wire {
        case .ignore:
            break
        case .response(let response):
            pending.removeValue(forKey: response.id)?(response)
        case .request(let id, let method, let allowOption):
            if method == "session/request_permission", let allowOption {
                write(["jsonrpc": "2.0", "id": id.json, "result": ["outcome": ["outcome": "selected", "optionId": allowOption]]])
            } else {
                // Declared no client capabilities (files, terminals); anything else asked is refused, not left hanging.
                write(["jsonrpc": "2.0", "id": id.json, "error": ["code": -32601, "message": "Method not supported: \(method)"]])
            }
        case .update(let session, let update):
            if let session, let sessionId, session != sessionId { break }
            handle(update)
        }
    }

    private func handle(_ update: GeminiWire.Update) {
        switch update {
        case .text(let text):
            guard !replaying, busy else { return }
            if pieces.prose() { emit(.assistantBreak) }
            emit(.assistantText(text))
        case .thought(let text):
            guard !replaying, busy else { return }
            pieces.thinking()
            emit(.thinking(text))
        case .toolCall(let step, let ended):
            guard !replaying, busy, pieces.start(step.id) else { return }
            emit(.toolStarted(step))
            if let ended, pieces.finish(step.id) { emit(.toolFinished(id: step.id, failed: ended.failed, output: ended.output)) }
        case .toolUpdate(let id, let ended):
            guard !replaying, pieces.finish(id) else { return }
            emit(.toolFinished(id: id, failed: ended.failed, output: ended.output))
        case .usage(let used, let size):
            emit(.context(used: used, window: size))
        case .title(let title):
            emit(.title(title))
        case .commands(let list):
            emit(.commands(list, terminal: nil))
        case .other:
            break
        }
    }
}

/// One stdout line of `agy acp`, reduced off the main thread to what the engine uses.
enum GeminiWire: Sendable {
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

    struct Session: Sendable {
        var sessionId: String
        var models: [String]
        var currentModel: String?
    }

    struct Response: Sendable {
        var id: Int
        var error: String?
        var session: Session?
        var stopReason: String?
    }

    struct Ending: Sendable {
        var failed: Bool
        var output: String?
    }

    enum Update: Sendable {
        case text(String)
        case thought(String)
        case toolCall(ToolStep, ended: Ending?)     // ended: nil while the call runs
        case toolUpdate(id: String, Ending)         // only updates that end the call
        case usage(used: Int, size: Int)
        case title(String)
        case commands([SlashEntry])
        case other
    }

    case ignore
    case response(Response)
    case request(id: RPCId, method: String, allowOption: String?)
    case update(session: String?, Update)

    /// `cwd` is the chat's working directory: paths in tool steps are shown relative to it.
    static func parse(_ line: Data, cwd: String = ToolSummary.cwd) -> GeminiWire {
        guard let object = JSONLine.decode(line) else { return .ignore }
        let method = object["method"] as? String
        let rawId = object["id"]
        if let method {
            guard let rawId else {
                guard method == "session/update", let params = object["params"] as? [String: Any],
                      let update = params["update"] as? [String: Any] else { return .ignore }
                return .update(session: params["sessionId"] as? String, parseUpdate(update, cwd: cwd))
            }
            let id: RPCId
            if let number = rawId as? Int { id = .int(number) } else { id = .string("\(rawId)") }
            return .request(id: id, method: method, allowOption: allowOption(object["params"] as? [String: Any]))
        }
        guard let id = rawId as? Int else { return .ignore }
        var response = Response(id: id)
        if let error = object["error"] as? [String: Any] {
            response.error = error["message"] as? String ?? "error \(error["code"] ?? "")"
        }
        if let result = object["result"] as? [String: Any] {
            response.stopReason = result["stopReason"] as? String
            if let sessionId = result["sessionId"] as? String {
                let models = result["models"] as? [String: Any]
                let available = (models?["availableModels"] as? [[String: Any]] ?? []).compactMap { $0["modelId"] as? String }
                response.session = Session(sessionId: sessionId, models: available, currentModel: models?["currentModelId"] as? String)
            }
        }
        return .response(response)
    }

    private static func parseUpdate(_ update: [String: Any], cwd: String) -> Update {
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk", "agent_thought_chunk":
            guard let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                  let text = content["text"] as? String, !text.isEmpty else { return .other }
            return update["sessionUpdate"] as? String == "agent_thought_chunk" ? .thought(text) : .text(text)
        case "tool_call":
            guard let id = update["toolCallId"] as? String, !id.isEmpty else { return .other }
            let input = update["rawInput"] as? [String: Any]
            let paths = (update["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            let step = ToolSummary.acp(id: id, title: update["title"] as? String ?? "", kind: update["kind"] as? String,
                                       name: update["name"] as? String, command: input?["CommandLine"] as? String,
                                       paths: paths, rawInput: update["rawInput"], cwd: cwd)
            return .toolCall(step, ended: endState(update))
        case "tool_call_update":
            guard let id = update["toolCallId"] as? String, let ended = endState(update) else { return .other }
            return .toolUpdate(id: id, ended)
        case "usage_update":
            guard let used = update["used"] as? Int, let size = update["size"] as? Int, size > 0 else { return .other }
            return .usage(used: used, size: size)
        case "session_info_update":
            guard let title = update["title"] as? String, !title.isEmpty else { return .other }
            return .title(title)
        case "available_commands_update":
            return SlashParse.acp(update["availableCommands"]).map { .commands($0) } ?? .other
        default:
            return .other
        }
    }

    /// nil while a call runs; once it ends, whether it failed (status "failed", or a shell exit code other than 0).
    private static func endState(_ update: [String: Any]) -> Ending? {
        let failed: Bool
        switch update["status"] as? String {
        case "failed":
            failed = true
        case "completed":
            let exitCode = (update["rawOutput"] as? [String: Any])?["exit_code"] as? Int
            failed = (exitCode ?? 0) != 0
        default:
            return nil
        }
        return Ending(failed: failed, output: ToolSummary.acpOutput(content: update["content"], rawOutput: update["rawOutput"]))
    }

    /// The option that allows: allow_always first, then allow_once (the client runs with full access).
    private static func allowOption(_ params: [String: Any]?) -> String? {
        let options = params?["options"] as? [[String: Any]] ?? []
        for kind in ["allow_always", "allow_once"] {
            if let option = options.first(where: { $0["kind"] as? String == kind }), let id = option["optionId"] as? String {
                return id
            }
        }
        return nil
    }
}

private extension GeminiWire.Response {
    init(id: Int) {
        self.init(id: id, error: nil, session: nil, stopReason: nil)
    }
}
