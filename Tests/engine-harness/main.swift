import Darwin
import Foundation

// Live scenarios against the real CLIs. Usage: engine-harness <scratch-dir> claude|gemini|codex
// codex runs against Tests/engine-harness/codex-fake, a stand-in app-server (no sign-in, no model turn: Codex.swift).
// Prints every engine event with a timestamp and a PASS/FAIL line per named expectation.
// Cheap models only: Claude Haiku 5.5 at low effort; for Gemini the cheapest model that has quota.

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count == 3, ["claude", "gemini", "codex"].contains(arguments[2]) else {
    print("usage: engine-harness <scratch-dir> claude|gemini|codex")
    exit(2)
}
let scratch = arguments[1]
let suite = arguments[2]
let workdir = scratch + "/cwd-" + suite
try? FileManager.default.createDirectory(atPath: workdir, withIntermediateDirectories: true)
let started = Date()
func stamp() -> String { String(format: "%7.2f", Date().timeIntervalSince(started)) }

func openFDs() -> [Int32] { (0..<4096).filter { fcntl($0, F_GETFD) != -1 } }
let baselineFDs = openFDs()

@MainActor final class Probe {
    let name: String
    let engine: Engine
    var events: [(time: Double, event: EngineEvent)] = []
    var raw: [String] = []
    var pids: Set<pid_t> = []

    init(_ name: String, _ config: EngineConfig) {
        self.name = name
        engine = makeEngine(config)
        engine.onEvent = { [weak self] event in
            guard let self else { return }
            self.events.append((Date().timeIntervalSince(started), event))
            print("\(stamp()) \(self.name) \(Probe.describe(event))")
            self.notePID()
        }
        let log: (String) -> Void = { [weak self] line in self?.raw.append(line) }
        (engine as? ClaudeEngine)?.debugLog = log
        (engine as? GeminiEngine)?.debugLog = log
        (engine as? CodexEngine)?.debugLog = log
    }

    var pid: pid_t? { (engine as? ClaudeEngine)?.processID ?? (engine as? GeminiEngine)?.processID ?? (engine as? CodexEngine)?.processID }
    var sessionId: String? { (engine as? ClaudeEngine)?.sessionId ?? (engine as? GeminiEngine)?.sessionId ?? (engine as? CodexEngine)?.sessionId }
    func notePID() { if let pid { pids.insert(pid) } }

    static func describe(_ event: EngineEvent) -> String {
        switch event {
        case .session(let id): return "session(\(id))"
        case .busy(let value): return "busy(\(value))"
        case .assistantText(let text): return "text \(text.debugDescription)"
        case .assistantBreak: return "assistantBreak"
        case .thinking(let text): return "thinking \(text.debugDescription)"
        case .narration(let text): return "narration \(text.debugDescription)"
        case .toolStarted(let step):
            return "toolStarted(\(step.id) \(step.verb.debugDescription) \(step.detail.debugDescription) [\(step.symbol)] input \(String(step.input.prefix(120)).debugDescription))"
        case .toolFinished(let id, let failed, let output):
            return "toolFinished(\(id) failed: \(failed) output \((output.map { String($0.prefix(120)) } ?? "nil").debugDescription))"
        case .background(let tasks): return "background(\(tasks.map { "\($0.kind) \($0.title.debugDescription)" }))"
        case .wakeup(let at): return "wakeup(\(at.map { String(format: "in %.0f s", $0.timeIntervalSinceNow) } ?? "off"))"
        case .context(let used, let window): return "context(used: \(used), window: \(window))"
        case .title(let title): return "title(\(title.debugDescription))"
        case .error(let message): return "error(\(message.debugDescription))"
        case .notStarted(let message): return "notStarted(\(message.debugDescription))"
        case .notice(let message): return "notice(\(message.debugDescription))"
        case .dropped(let n): return "dropped(\(n))"
        case .switchRefused: return "switchRefused"
        case .taken(let all): return "taken(all: \(all))"
        case .reopened(let message): return "reopened(\(message.debugDescription))"
        case .retrying(let r): return "retrying(\(r.attempt)/\(r.max) connection: \(r.connection))"
        case .compacting(let on): return "compacting(\(on))"
        case .compacted(let before): return "compacted(before: \(before.map(String.init) ?? "nil"))"
        case .commands(let list, _): return "commands(\(list.count))"
        case .commandOutput(let text): return "commandOutput(\(text.prefix(40).debugDescription))"
        case .compactPoint(let n): return "compactPoint(\(n))"
        }
    }

    var mark: Int { events.count }
    func steps(_ from: Int) -> [ToolStep] {
        slice(from).compactMap { if case .toolStarted(let step) = $0 { return step } else { return nil } }
    }
    func finished(_ from: Int, id: String) -> (index: Int, failed: Bool, output: String?)? {
        for (index, event) in slice(from).enumerated() {
            if case .toolFinished(let done, let failed, let output) = event, done == id { return (index, failed, output) }
        }
        return nil
    }
    func thinkingText(_ from: Int) -> String {
        slice(from).compactMap { if case .thinking(let text) = $0 { return text } else { return nil } }.joined()
    }
    func firstIndex(_ from: Int, _ match: (EngineEvent) -> Bool) -> Int? { slice(from).firstIndex(where: match) }
    /// Whole-run invariants: every step finished before its turn's busy(false), each id started once, and an
    /// assistantBreak only ever right after prose (context, title and session events between do not count).
    func invariants() -> [String] {
        var problems: [String] = []
        var open: [String] = []
        var started: Set<String> = []
        var lastPiece = "none"
        for event in events.map(\.event) {
            switch event {
            case .toolStarted(let step):
                if !started.insert(step.id).inserted { problems.append("step \(step.id) started twice") }
                open.append(step.id)
                lastPiece = "work"
            case .toolFinished(let id, _, _):
                if let index = open.firstIndex(of: id) { open.remove(at: index) } else { problems.append("finish of unknown \(id)") }
            case .busy(false):
                if !open.isEmpty { problems.append("busy(false) with open steps \(open)") }
                lastPiece = "none"
            case .thinking: lastPiece = "work"
            case .assistantText: lastPiece = "prose"
            case .assistantBreak: if lastPiece != "prose" { problems.append("assistantBreak after \(lastPiece)") }
            default: break
            }
        }
        return problems
    }
    func slice(_ from: Int) -> [EngineEvent] { events[from...].map(\.event) }
    func text(_ from: Int) -> String {
        slice(from).compactMap { if case .assistantText(let text) = $0 { return text } else { return nil } }.joined()
    }
    func errors(_ from: Int) -> [String] {
        slice(from).compactMap { switch $0 { case .error(let m), .notStarted(let m): return m; default: return nil } }
    }
    func busyFlags(_ from: Int) -> [Bool] {
        slice(from).compactMap { if case .busy(let value) = $0 { return value } else { return nil } }
    }
    func lastContext(_ from: Int) -> (Int, Int)? {
        for event in slice(from).reversed() { if case .context(let used, let window) = event { return (used, window) } }
        return nil
    }
    var isBusy: Bool { busyFlags(0).last ?? false }
    func time(ofTextContaining needle: String, from: Int) -> Double? {
        var joined = ""
        for (time, event) in events[from...] {
            if case .assistantText(let text) = event {
                joined += text
                if joined.contains(needle) { return time }
            }
        }
        return nil
    }
}

@MainActor enum Results { static var all: [(String, Bool)] = [] }
@MainActor func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    Results.all.append((name, ok))
    print("\(stamp()) CHECK \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
}

/// Scenario timing (a steer sent 6 s into a turn) and the poll step of `wait`; waits on state go through `wait`.
@MainActor func pause(_ seconds: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) // codecheck:ok timing is the scenario itself
}

@MainActor func wait(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        await pause(0.1)
    }
    return condition()
}

/// Sends and waits for the turn to end (a busy(false) after the send). Returns the event index of the send.
@MainActor @discardableResult
func turn(_ probe: Probe, _ text: String, attachments: [String] = [], timeout: Double = 120) async -> Int {
    let from = probe.mark
    print("\(stamp()) \(probe.name) >>> \(text.debugDescription)\(attachments.isEmpty ? "" : " + \(attachments.count) attachments")")
    probe.engine.send(text: text, attachments: attachments, quote: nil)
    let ended = await wait(timeout) { probe.busyFlags(from).last == false }
    if !ended { print("\(stamp()) \(probe.name) TIMEOUT waiting for the turn") }
    await pause(0.3)
    return from
}

func section(_ title: String) { print("\n\(stamp()) ===== \(title)") }

@MainActor func run() async {
    let isClaude = suite == "claude"
    // Antigravity's own model: the protocol is the same for every model it serves.
    let config = isClaude
        ? EngineConfig(provider: .claude, model: "haiku", effort: "low", cwd: workdir, resumeSessionId: nil)
        : EngineConfig(provider: .gemini, model: "claude-sonnet-5-5", effort: "low", cwd: workdir, resumeSessionId: nil)
    var probes: [Probe] = []
    print("\(stamp()) suite \(suite), cwd \(workdir), model \(config.model) \(config.effort)")
    let env = EngineEnvironment.base
    check("environment: login-shell PATH with Homebrew, no host variables (harness runs inside Claude Code)",
          (env["PATH"] ?? "").contains("/opt/homebrew/bin") && env["CLAUDECODE"] == nil && env["CLAUDE_CODE_ENTRYPOINT"] == nil
              && env["CLAUDE_CODE_SESSION_ID"] == nil && env["HOME"] == NSHomeDirectory(),
          "\(env.count) variables; PATH \(env["PATH"] ?? "-")")
    check("environment: PATH has ~/.local/bin from ~/.zshrc (the shell is read as Terminal starts it, interactive)",
          (env["PATH"] ?? "").split(separator: ":").contains { $0 == NSHomeDirectory() + "/.local/bin" })

    if isClaude {
        // Recorded shapes of Claude Code 2.1.332 stdout lines, checked without a process.
        section("wire: thinking display «updates», giant lines")
        func line(_ object: [String: Any]) -> Data { JSONLine.encode(object) ?? Data() }
        func thinking(_ text: String, display: String?) -> Data {
            var object: [String: Any] = ["type": "stream_event", "session_id": "s", "parent_tool_use_id": NSNull(),
                                         "event": ["type": "content_block_delta", "index": 0,
                                                   "delta": ["type": "thinking_delta", "thinking": text]]]
            if let display { object["thinking_display"] = display }
            return line(object)
        }
        func text(of wire: ClaudeWire) -> String? { if case .textDelta(let t) = wire.kind { return t } else { return nil } }
        let update = "Запись экрана идёт. Нашёл первый баг.\n\n"
        check("wire: a progress note in an «updates» thinking block is shown as prose",
              text(of: ClaudeWire.parse(thinking(update, display: "updates"))) == update)
        check("wire: an empty «updates» thinking delta is ignored", text(of: ClaudeWire.parse(thinking("", display: "updates"))) == nil)
        check("wire: summarized reasoning is not mixed into the prose", text(of: ClaudeWire.parse(thinking("I am weighing…", display: "summarized"))) == nil)
        let summarized: Bool = { if case .thinkingDelta("I am weighing…") = ClaudeWire.parse(thinking("I am weighing…", display: "summarized")).kind { return true } else { return false } }()
        check("wire: summarized reasoning becomes a thinking delta", summarized)
        check("wire: thinking without a display mark is not mixed into the prose", text(of: ClaudeWire.parse(thinking("x", display: nil))) == nil)
        let image = String(repeating: "A", count: 3_000_000)
        let giant = line(["type": "user", "session_id": "s", "parent_tool_use_id": NSNull(),
                          "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t",
                                       "content": [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": image]]]]]]])
        let clock = Date()
        let giantWire = ClaudeWire.parse(giant)
        let ms = Date().timeIntervalSince(clock) * 1000
        let imageResult: Bool = { if case .toolResults(let r) = giantWire.kind { return r.count == 1 && r[0].output == "[image]" } else { return false } }()
        check("wire: a 3 MB image tool result parses fast into one result shown as [image]", imageResult && ms < 500, String(format: "%.0f ms", ms))
        let sub = line(["type": "assistant", "session_id": "s", "parent_tool_use_id": "toolu_parent",
                        "message": ["model": "m", "content": [["type": "tool_use", "id": "x", "name": "Bash", "input": ["command": "ls"]]]]])
        let subIgnored: Bool = { if case .ignore = ClaudeWire.parse(sub).kind { return true } else { return false } }()
        check("wire: a subagent's tool call (parent_tool_use_id set) is not shown", subIgnored)
        // RecordedZ in the user's chat: the limit notice comes as a `<synthetic>` assistant message, no deltas.
        let limit = "You've hit your 5-hour limit · resets 9pm (Europe/Kiev)"
        let synthetic = line(["type": "assistant", "session_id": "s", "parent_tool_use_id": NSNull(),
                              "message": ["model": "<synthetic>", "role": "assistant", "content": [["type": "text", "text": limit]],
                                          "usage": ["input_tokens": 0, "output_tokens": 0]]])
        let noticeOK: Bool = { if case .notice(let t) = ClaudeWire.parse(synthetic).kind { return t == limit } else { return false } }()
        check("wire: the CLI's own notice (usage limit, a <synthetic> message) is passed on, not dropped", noticeOK)
        let edit = ToolSummary.claude(id: "e", name: "Edit", input: ["file_path": workdir + "/tasks.md", "old_string": "a\nb", "new_string": "c"], cwd: workdir)
        check("summary: Edit shows the relative path and a diff as input",
              edit.verb == "Edited" && edit.detail == "tasks.md" && edit.input.hasSuffix("@@\n-a\n-b\n+c"), "\(edit.detail) \(edit.input.debugDescription)")
        let mcp = ToolSummary.claude(id: "m", name: "mcp__plugin_cloudflare_cloudflare__search", input: ["query": "workers"])
        check("summary: a plugin MCP tool reads «Cloudflare: search»", mcp.verb == "Cloudflare: search", mcp.verb)
        // Narration (Claude Code 2.1.332, measured in a stored session: a thinking block whose signature
        // carries block_kind «narration»; the stream-json `assistant` line lists it in `narration_block_indexes`).
        func thinkingLine(_ indexes: [Int]?) -> Data {
            var object: [String: Any] = ["type": "assistant", "session_id": "s", "parent_tool_use_id": NSNull(),
                                         "message": ["model": "claude-opus-5-5", "role": "assistant",
                                                     "content": [["type": "thinking", "thinking": "Ватага переоткрыта; проверь шесть пунктов.", "signature": "x"]],
                                                     "usage": ["input_tokens": 1, "output_tokens": 1]]]
            if let indexes { object["narration_block_indexes"] = indexes }
            return line(object)
        }
        func narration(_ wire: ClaudeWire) -> Bool? { if case .assistant(_, _, _, let n, _) = wire.kind { return n } else { return nil } }
        check("wire: a thinking block listed in narration_block_indexes is narration", narration(ClaudeWire.parse(thinkingLine([0]))) == true)
        check("wire: a thinking block not listed is thinking", narration(ClaudeWire.parse(thinkingLine(nil))) == false
              && narration(ClaudeWire.parse(thinkingLine([]))) == false)
        check("wire: an index past the content or onto another block is ignored", narration(ClaudeWire.parse(thinkingLine([3]))) == false)
        // ScheduleWakeup (Claude Code 2.1.332's own timer; input from its schema: delaySeconds, reason, prompt, stop): the
        // call is the only sign in the stream that the session will start a turn by itself later (the chat's «Waiting»).
        func wakeupLine(_ input: [String: Any]) -> Data {
            line(["type": "assistant", "session_id": "s", "parent_tool_use_id": NSNull(),
                  "message": ["model": "claude-opus-5-5", "role": "assistant",
                              "content": [["type": "tool_use", "id": "w", "name": "ScheduleWakeup", "input": input]],
                              "usage": ["input_tokens": 1, "output_tokens": 1]]])
        }
        func wakeup(_ wire: ClaudeWire) -> String {
            guard case .assistant(_, _, let tools, _, let w) = wire.kind else { return "not assistant" }
            switch w {
            case .after(let s)?: return "after \(Int(s)) tools \(tools.count)"
            case .cancel?: return "cancel"
            case nil: return "none"
            }
        }
        check("wire: ScheduleWakeup with delaySeconds is a wake-up, and still a step",
              wakeup(ClaudeWire.parse(wakeupLine(["delaySeconds": 270, "reason": "check the build", "prompt": "go on"]))) == "after 270 tools 1")
        check("wire: ScheduleWakeup with stop calls it off", wakeup(ClaudeWire.parse(wakeupLine(["stop": true]))) == "cancel")
        check("wire: another tool is no wake-up", wakeup(ClaudeWire.parse(line(["type": "assistant", "session_id": "s", "parent_tool_use_id": NSNull(),
              "message": ["model": "m", "content": [["type": "tool_use", "id": "b", "name": "Bash", "input": ["command": "ls"]]]]]))) == "none")
        if ProcessInfo.processInfo.environment["WIRE_ONLY"] != nil {
            let failed = Results.all.filter { !$0.1 }
            print("WIRE_ONLY: \(Results.all.count - failed.count)/\(Results.all.count) passed")
            exit(failed.isEmpty ? 0 : 1)
        }
    }

    // 1. Basic reply
    section("basic reply")
    let main = Probe("A", config)
    probes.append(main)
    var from = await turn(main, "Reply with exactly: PONG")
    check("basic: busy(true) first, busy(false) last", main.busyFlags(from) == [true, false], "\(main.busyFlags(from))")
    check("basic: reply contains PONG", main.text(from).contains("PONG"), main.text(from).debugDescription)
    check("basic: session id reported", main.sessionId != nil, main.sessionId ?? "none")
    check("basic: no error", main.errors(from).isEmpty, main.errors(from).joined(separator: " | "))
    if let (used, window) = main.lastContext(from) {
        check("context: used > 10 000 and window >= 200 000", used > 10_000 && window >= 200_000, "used \(used), window \(window)")
    } else {
        check("context: reported after the first turn", false)
    }
    if isClaude {
        // 2026-12-17: a chat's first turn showed no tokens until it ended (18 minutes of it on his recording).
        let first = main.events.firstIndex { if case .context = $0.event { return true } else { return false } }
        let end = main.events.firstIndex { if case .busy(false) = $0.event { return true } else { return false } }
        check("context: the first turn reports it before it ends", (first ?? .max) < (end ?? 0), "context \(first ?? -1), end \(end ?? -1)")
    }

    // 3. Resume after killing the process
    section("resume after kill -9")
    _ = await turn(main, "Remember: my number is 41. Reply only OK.")
    let sessionBefore = main.sessionId
    if let pid = main.pid {
        main.pids.insert(pid)
        print("\(stamp()) A kill -9 \(pid)")
        kill(pid, SIGKILL)
        _ = await wait(10) { main.pid == nil }
        await pause(0.5)
        from = await turn(main, "What was my original number? Reply only the number.")
        check("resume: recalls 41 in a new process", main.text(from).contains("41"), main.text(from).debugDescription)
        check("resume: same session id", main.sessionId == sessionBefore, "\(sessionBefore ?? "-") -> \(main.sessionId ?? "-")")
        check("resume: a new process", main.pid != nil && main.pid != pid, "\(pid) -> \(main.pid.map(String.init) ?? "-")")
        main.notePID()
    } else {
        check("resume: process to kill", false)
    }

    // 5. Interrupt, then continue
    section("interrupt then continue")
    from = main.mark
    let longPrompt = "Run `sleep 4` in the shell five times, one call after another (not in parallel), then say DONE."
    print("\(stamp()) A >>> \(longPrompt.debugDescription)")
    main.engine.send(text: longPrompt, attachments: [], quote: nil)
    await pause(7)
    let interruptAt = Date()
    print("\(stamp()) A interrupt()")
    main.engine.interrupt()
    let stopped = await wait(15) { main.busyFlags(from).last == false }
    let latency = Date().timeIntervalSince(interruptAt)
    check("interrupt: turn ends within 15 s", stopped, String(format: "%.2f s", latency))
    check("interrupt: no error event", main.errors(from).isEmpty, main.errors(from).joined(separator: " | "))
    check("interrupt: DONE never said", !main.text(from).contains("DONE"), main.text(from).debugDescription)
    from = await turn(main, "In one sentence: what did I ask you in my previous message?")
    check("continue: same conversation (mentions sleep)", main.text(from).lowercased().contains("sleep"), main.text(from).debugDescription)

    // 7b. A message of attachments only: two screenshot-sized PNGs (such a turn showed no text)
    section("attachments only, two big images")
    try? FileManager.default.createDirectory(atPath: workdir + "/attachments", withIntermediateDirectories: true)
    let shots = [workdir + "/attachments/shot one.png", workdir + "/attachments/shot two.png"]
    for (i, path) in shots.enumerated() {
        let make = Process()
        make.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/magick")
        make.arguments = ["-size", "864x558", "-seed", "\(i + 1)", "plasma:fractal", "-resize", "3456x2234!", "-depth", "8",
                          "-font", "/System/Library/Fonts/Supplemental/Arial.ttf", "-fill", "black", "-pointsize", "300",
                          "-annotate", "+300+700", i == 0 ? "ALPHA" : "BETA", path]
        try? make.run()
        make.waitUntilExit()
    }
    let shotBytes = shots.map { ((try? FileManager.default.attributesOfItem(atPath: $0))?[.size] as? Int) ?? 0 }
    from = await turn(main, "", attachments: shots, timeout: 180)
    let shotText = main.text(from)
    let shotRaw = main.raw.suffix(400).filter { $0.contains("\"tool_result\"") }.map(\.utf8.count).max() ?? 0
    check("attachments only: both images exist and are large", shotBytes.allSatisfy { $0 > 500_000 }, "\(shotBytes) bytes")
    check("attachments only: the reply text arrives", !shotText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && main.errors(from).isEmpty,
          "\(shotText.prefix(120).debugDescription); largest tool result line \(shotRaw) bytes")
    check("attachments only: busy ends", main.busyFlags(from).last == false, "\(main.busyFlags(from))")

    if isClaude {
        // The CLI keeps its state «running» while a background task runs; the answer must still end the turn.
        section("background task: the turn ends at the answer")
        from = main.mark
        let sentAt = Date().timeIntervalSince(started)
        from = await turn(main, "Run `sleep 20` in Bash with run_in_background set to true. Do not wait for it and do not check on it. Reply only: started", timeout: 60)
        let endedAt = main.events[from...].last { if case .busy(false) = $0.event { return true } else { return false } }?.time ?? .infinity
        let listed = main.slice(from).compactMap { if case .background(let t) = $0 { return t } else { return nil } }.first { !$0.isEmpty }
        check("background: busy(false) right after the answer, not after the 20 s task", endedAt - sentAt < 15 && main.text(from).lowercased().contains("started"),
              String(format: "%.1f s after the send; %@", endedAt - sentAt, main.text(from).debugDescription))
        check("background: the task listed (kind local_bash, a description, a start time)",
              listed?.count == 1 && listed?.first?.kind == "local_bash" && !(listed?.first?.title ?? "").isEmpty
                  && abs(listed?.first?.since.timeIntervalSinceNow ?? 99) < 60, "\(listed ?? [])")
        from = await turn(main, "Reply only: again")
        check("background: a follow-up turn toggles busy true → false", main.busyFlags(from).prefix(2) == [true, false] && main.text(from).contains("again"),
              "\(main.busyFlags(from)) \(main.text(from).debugDescription)")
        let quiet = await wait(40) { main.slice(from).contains { if case .background(let t) = $0 { return t.isEmpty } else { return false } } }
        _ = await wait(30) { !main.isBusy }
        await pause(1)
        check("background: an empty list when the task ends; any turn the CLI starts by itself is a full busy cycle",
              quiet && main.busyFlags(from).count % 2 == 0 && main.busyFlags(from).last == false, "\(main.busyFlags(from))")
    }

    if isClaude {
        section("7b. Tokens after a compaction")
        let from = await turn(main, "/compact", timeout: 240)
        _ = await wait(10) { main.lastContext(from) != nil }
        let estimate = main.lastContext(from)?.0 ?? 0
        let next = await turn(main, "Reply with: ok")
        let real = main.lastContext(next)?.0 ?? 0
        check("context: reported right after a compaction, near the next turn's own", estimate > 0 && abs(estimate - real) < max(5_000, real / 10), "\(estimate), then \(real)")
    }

    section("folder that is gone")
    let nowhere = Probe("N", EngineConfig(provider: config.provider, model: config.model, effort: "low", cwd: workdir + "/gone", resumeSessionId: nil))
    probes.append(nowhere)
    from = await turn(nowhere, "Reply only OK.", timeout: 20)
    check("gone folder: said, and the turn ends", nowhere.busyFlags(from).last == false
          && nowhere.slice(from).contains { if case .notStarted(let t) = $0 { return t.contains("does not exist") } else { return false } }, "\(nowhere.busyFlags(from))")

    // 8b. A saved session id that the CLI does not know
    section("saved session that cannot be opened")
    let lostId = "00000000-0000-4000-8000-000000000000"
    let lost = Probe("C", EngineConfig(provider: config.provider, model: config.model, effort: "low", cwd: workdir, resumeSessionId: lostId,
                                             conversation: { "<conversation_so_far>\nUser: My favourite bird is the kingfisher.\n</conversation_so_far>" }))
    probes.append(lost)
    from = await turn(lost, "Reply only OK.", timeout: 90)
    check("lost session: told to the log, not as an error", lost.errors(from).isEmpty && lost.slice(from).contains { if case .reopened(let t) = $0 { return t.contains("could not be opened") } else { return false } },
          lost.errors(from).joined(separator: " | "))
    let knows = await turn(lost, "Which bird was named before this? Reply with its name only.", timeout: 90)
    check("lost session: the new one has the conversation", lost.text(knows).lowercased().contains("kingfisher"), lost.text(knows))
    check("lost session: the message is answered in the new session", lost.text(from).contains("OK") && lost.sessionId != nil && lost.sessionId != lostId,
          "\(lost.text(from).debugDescription), session \(lost.sessionId ?? "-")")
    check("lost session: busy stays on until the answer", lost.busyFlags(from).last == false && lost.busyFlags(from).first == true, "\(lost.busyFlags(from))")

    section("whole-run invariants")
    for probe in probes {
        let problems = probe.invariants()
        check("invariants \(probe.name): steps closed before idle, no duplicate step, no break after non-prose", problems.isEmpty, problems.joined(separator: "; "))
    }

    // 9. Shutdown: no process, zombie or pipe left
    section("shutdown and leaks")
    for probe in probes { probe.notePID() }
    let pids = probes.flatMap(\.pids)
    for probe in probes { probe.engine.shutdown() }
    _ = await wait(6) { pids.allSatisfy { kill($0, 0) == -1 } }
    await pause(2.5)
    let alive = pids.filter { kill($0, 0) == 0 }
    let groups = pids.filter { kill(-$0, 0) == 0 }
    check("shutdown: every CLI process gone (no zombies)", alive.isEmpty, "pids \(pids.sorted()), alive \(alive)")
    check("shutdown: every process group empty (tools, MCP servers)", groups.isEmpty, "groups left \(groups)")
    let leaked = Set(openFDs()).subtracting(baselineFDs)
    check("shutdown: no file descriptor left open", leaked.isEmpty, "baseline \(baselineFDs.count), now \(openFDs().count), new \(leaked.sorted())")

    let failed = Results.all.filter { !$0.1 }
    print("\n\(stamp()) SUMMARY \(suite): \(Results.all.count - failed.count)/\(Results.all.count) passed\(failed.isEmpty ? "" : "; failed: " + failed.map(\.0).joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}

if suite == "codex" { await runCodex() } else { await run() }
