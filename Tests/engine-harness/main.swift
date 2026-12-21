import Darwin
import Foundation

// Live scenarios against the real CLIs. Usage: engine-harness <scratch-dir> claude|gemini|codex|codexlive|slash
// slash reads the «/» lists from recorded lines only, no process (Slash.swift).
// codex runs against Tests/engine-harness/codex-fake, a stand-in app-server (no sign-in, no model turn: Codex.swift).
// Prints every engine event with a timestamp and a PASS/FAIL line per named expectation.
// Cheap models only: Claude Haiku 5.5 at low effort; for Gemini the cheapest model that has quota.

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count == 3, ["claude", "gemini", "codex", "codexlive", "slash"].contains(arguments[2]) else {
    print("usage: engine-harness <scratch-dir> claude|gemini|codex|codexlive|slash")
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
    func breaks(_ from: Int) -> Int {
        slice(from).filter { if case .assistantBreak = $0 { return true } else { return false } }.count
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

func makeAttachments() -> [String] {
    let dir = workdir + "/attachments"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let txt = dir + "/note.txt"
    try? "The secret word is KUMQUAT.\n".write(toFile: txt, atomically: true, encoding: .utf8)
    let png = dir + "/picture.png"
    let mp4 = dir + "/clip.mp4"
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
    shell.arguments = ["-c", """
        /opt/homebrew/bin/magick -size 64x48 xc:orange "\(png)" && \
        /opt/homebrew/bin/ffmpeg -loglevel error -y -f lavfi -i testsrc=duration=3:size=320x240:rate=25 -pix_fmt yuv420p "\(mp4)"
        """]
    try? shell.run()
    shell.waitUntilExit()
    return [txt, png, mp4]
}

struct Plan {
    let config: EngineConfig
    let altModel: String
    let effortCheck: String
    let badModel: String
}

@MainActor func run() async {
    let isClaude = suite == "claude"
    let plan = isClaude
        ? Plan(config: EngineConfig(provider: .claude, model: "haiku", effort: "low", cwd: workdir, resumeSessionId: nil),
               altModel: "sonnet", effortCheck: "medium", badModel: "haiku-9-9")
        // The Gemini pool of this account is spent (agy usage: 0 %); the protocol is exercised
        // through the Claude models that Antigravity serves from the same agy acp, and Gemini is shown separately.
        : Plan(config: EngineConfig(provider: .gemini, model: "claude-sonnet-5-5", effort: "low", cwd: workdir, resumeSessionId: nil),
               altModel: "claude-opus-5-5", effortCheck: "medium", badModel: "gemini-9-bogus")
    var probes: [Probe] = []
    print("\(stamp()) suite \(suite), cwd \(workdir), model \(plan.config.model) \(plan.config.effort)")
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
        let long = String(repeating: "x", count: 25_000)
        let longWire = ClaudeWire.parse(line(["type": "user", "session_id": "s", "parent_tool_use_id": NSNull(),
                                              "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": long]]]]))
        let cappedOK: Bool = { if case .toolResults(let r) = longWire.kind { return r.first?.output?.hasSuffix("\n… (5000 more characters)") == true } else { return false } }()
        check("wire: a tool output over 20 000 characters is cut with a line saying how much", cappedOK)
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
    let main = Probe("A", plan.config)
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

    // 2. Three-turn conversation
    section("three-turn conversation")
    from = await turn(main, "Remember: my number is 41. Reply only OK.")
    from = await turn(main, "Add 1 to my number. Reply only the result.")
    check("three turns: 41 + 1 = 42", main.text(from).contains("42"), main.text(from).debugDescription)
    from = await turn(main, "What was my original number? Reply only the number.")
    check("three turns: recalls 41", main.text(from).contains("41"), main.text(from).debugDescription)

    // 3. Resume after killing the process
    section("resume after kill -9")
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

    // 4. Steering mid-turn
    section("steering")
    from = main.mark
    let steerPrompt = "Run these three shell commands one after another, each as a separate tool call, not in parallel: `sleep 4`, `sleep 4`, `sleep 4`. After all three, write a short sentence saying you finished."
    print("\(stamp()) A >>> \(steerPrompt.debugDescription)")
    main.engine.send(text: steerPrompt, attachments: [], quote: nil)
    let rawFrom = main.raw.count
    await pause(6)
    let steerTime = Date().timeIntervalSince(started)
    print("\(stamp()) A >>> (mid-turn) \"stop, reply only BANANA\"")
    main.engine.send(text: "stop, reply only BANANA", attachments: [], quote: nil)
    _ = await wait(120) { main.busyFlags(from).last == false }
    await pause(0.3)
    let bananaAt = main.time(ofTextContaining: "BANANA", from: from)
    check("steering: BANANA in the reply", bananaAt != nil, main.text(from).debugDescription)
    check("steering: one busy cycle (no idle between)", main.busyFlags(from) == [true, false], "\(main.busyFlags(from))")
    let sleeps = main.raw[rawFrom...].filter { $0.contains("sleep 4") && ($0.contains("\"tool_use\"") || $0.contains("\"tool_call\"")) }.count
    print("\(stamp()) steering: BANANA \(bananaAt.map { String(format: "%.1f s", $0 - steerTime) } ?? "never") after the steer; raw lines naming a sleep tool call: \(sleeps)")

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

    // 6. Model and effort switch inside the chat
    section("model switch within the family")
    var rawMark = main.raw.count
    print("\(stamp()) A update(model: \(plan.altModel), effort: \(plan.config.effort))")
    main.engine.update(model: plan.altModel, effort: plan.config.effort)
    from = await turn(main, "Reply only OK.")
    let afterSwitch = main.raw[rawMark...]
    if isClaude {
        let served = afterSwitch.first { $0.contains("\"message_start\"") }.flatMap { line in
            line.range(of: "\"model\":\"[^\"]+\"", options: .regularExpression).map { String(line[$0]) }
        }
        check("model switch: the turn is served by claude-sonnet-5-5", served == "\"model\":\"claude-sonnet-5-5\"", served ?? "no message_start")
    } else {
        let confirmed = afterSwitch.contains { $0.contains("config_option_update") && $0.contains("\"currentValue\":\"\(plan.altModel)\"") }
        check("model switch: agy confirms model \(plan.altModel)", confirmed)
    }
    check("model switch: reply OK", main.text(from).contains("OK"), main.text(from).debugDescription)

    section("effort switch")
    rawMark = main.raw.count
    print("\(stamp()) A update(model: \(plan.config.model), effort: \(plan.effortCheck))")
    main.engine.update(model: plan.config.model, effort: plan.effortCheck)
    if isClaude {
        from = await turn(main, "Run `echo $CLAUDE_EFFORT` in Bash and reply with only its output.")
        check("effort switch: $CLAUDE_EFFORT is medium", main.text(from).contains("medium"), main.text(from).debugDescription)
        let served = main.raw[rawMark...].first { $0.contains("\"message_start\"") }.flatMap { line in
            line.range(of: "\"model\":\"[^\"]+\"", options: .regularExpression).map { String(line[$0]) }
        }
        check("effort switch: back on claude-haiku-5-5", served == "\"model\":\"claude-haiku-5-5\"", served ?? "-")
    } else {
        _ = await wait(10) { main.raw[rawMark...].contains { $0.contains("config_option_update") } }
        let line = main.raw[rawMark...].last { $0.contains("config_option_update") } ?? ""
        check("effort switch: agy confirms thought_level medium", line.contains("\"currentValue\":\"medium\""))
        check("effort switch: agy confirms model \(plan.config.model)", line.contains("\"currentValue\":\"\(plan.config.model)\""))
    }

    // 7. Attachments
    section("attachments")
    let files = makeAttachments()
    let fifty = (1...50).map { "/Users/someone/Movies/clip \($0).mp4" }
    let clock = Date()
    let composed = PromptText.compose(text: "Look", attachments: fifty, quote: "a quoted line\nand another")
    let composeMs = Date().timeIntervalSince(clock) * 1000
    check("attachments: 50 paths composed instantly, one per line, quote first",
          composeMs < 5 && composed.hasPrefix("> a quoted line\n> and another\n\nLook\n\n") && fifty.allSatisfy { composed.contains("\n\($0)") || composed.hasSuffix($0) },
          String(format: "%.3f ms", composeMs))
    from = await turn(main, "Open each attached file with your tools and report: the secret word in the text file, the pixel size of the image, and the duration in seconds of the video. One short line each.", attachments: files, timeout: 180)
    let report = main.text(from)
    check("attachments: text file read (KUMQUAT)", report.contains("KUMQUAT"), "")
    check("attachments: image size 64x48", report.contains("64") && report.contains("48"), "")
    check("attachments: video duration 3 s", report.contains("3"), report.debugDescription)

    // 7b. A message of attachments only: two screenshot-sized PNGs (such a turn showed no text)
    section("attachments only, two big images")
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

    // 8a. Prose, a tool step, prose: the step separates the two prose pieces, so no assistantBreak is sent
    section("prose around a tool step")
    from = await turn(main, "First write exactly the sentence: Starting now. Then run `echo hi` in the shell. After the command, write exactly: Finished.")
    let events8a = main.slice(from)
    let stepIndex = events8a.firstIndex { if case .toolStarted = $0 { return true } else { return false } }
    let proseBefore = stepIndex.map { events8a[..<$0].compactMap { if case .assistantText(let t) = $0 { return t } else { return nil } }.joined() } ?? ""
    let proseAfter = stepIndex.map { events8a[$0...].compactMap { if case .assistantText(let t) = $0 { return t } else { return nil } }.joined() } ?? ""
    check("prose / step / prose: «Starting» before the step, «Finished» after it, no assistantBreak",
          main.breaks(from) == 0 && proseBefore.contains("Starting") && proseAfter.contains("Finished") && !proseAfter.contains("Starting"),
          "\(main.breaks(from)) breaks; before \(proseBefore.debugDescription); after \(proseAfter.debugDescription)")

    // 8b. Show the work: thinking, tool steps with input and output, stream order
    section("show the work")
    // A fresh chat: deep in a conversation a model may skip thinking on a small sum. Claude: Haiku at medium
    // streams summarized thinking (Sonnet at low often skips it). agy: Gemini 4 Hydrogen low sends no thoughts
    // (measured), the Claude models it serves do, so thinking is proven on Sonnet medium through agy.
    let thinker = Probe("T", isClaude
        ? EngineConfig(provider: .claude, model: "haiku", effort: "medium", cwd: workdir, resumeSessionId: nil)
        : EngineConfig(provider: .gemini, model: "claude-sonnet-5-5", effort: "medium", cwd: workdir, resumeSessionId: nil))
    probes.append(thinker)
    from = await turn(thinker, "Think it through first: which is larger, 17*23 or 19*21? Reply with only the larger product.")
    let firstThought = thinker.firstIndex(from) { if case .thinking = $0 { return true } else { return false } }
    let firstProse = thinker.firstIndex(from) { if case .assistantText = $0 { return true } else { return false } }
    check("thinking: non-empty thinking text arrives", !thinker.thinkingText(from).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          "\(thinker.thinkingText(from).count) characters")
    check("thinking: before the prose", (firstThought ?? Int.max) < (firstProse ?? Int.min),
          "thinking at \(firstThought.map(String.init) ?? "-"), prose at \(firstProse.map(String.init) ?? "-")")
    check("thinking: the answer 399", thinker.text(from).contains("399"), thinker.text(from).debugDescription)

    // The steps run on the main chat; for agy that is a Claude model it serves (its Gemini pool is spent this
    // week; the ACP tool_call wire is the same, measured on Gemini 4 Hydrogen too).
    let worker = main
    from = await turn(worker, "Run the shell command `echo hi`, then reply only: done")
    let echo = worker.steps(from).first { $0.detail == "echo hi" }
    check("step: `echo hi` starts as «Ran» «echo hi» with the command as input",
          echo?.verb == "Ran" && echo?.symbol == "terminal" && (echo?.input.contains("echo hi") ?? false),
          worker.steps(from).map { "\($0.verb) \($0.detail)" }.joined(separator: " | "))
    if let echo, let done = worker.finished(from, id: echo.id) {
        let startIndex = worker.firstIndex(from) { if case .toolStarted(let s) = $0 { return s.id == echo.id } else { return false } } ?? Int.max
        let proseAfter = worker.slice(from)[(done.index + 1)...].contains { if case .assistantText = $0 { return true } else { return false } }
        check("step: finished, not failed, output has «hi»", !done.failed && (done.output ?? "").contains("hi"), (done.output ?? "nil").debugDescription)
        check("step: stream order start → finish → prose", startIndex < done.index && proseAfter)
    } else {
        check("step: `echo hi` finished", false)
    }

    from = await turn(worker, "Run the shell command `ls /nonexistent`, then reply only: done")
    let lsStep = worker.steps(from).first { $0.detail.contains("ls /nonexistent") }
    let lsDone = lsStep.flatMap { worker.finished(from, id: $0.id) }
    check("step: a failing command finishes failed, with its error as output",
          lsDone?.failed == true && ((lsDone?.output ?? "").contains("No such file") || (lsDone?.output ?? "").contains("nonexistent")),
          "\(lsStep.map { "\($0.verb) \($0.detail)" } ?? "no step"); \(lsDone.map { "failed \($0.failed), \(($0.output ?? "nil").debugDescription)" } ?? "not finished")")

    let readFile = workdir + "/read-probe.txt"
    try? "The word is QUINCE.\n".write(toFile: readFile, atomically: true, encoding: .utf8)
    from = await turn(worker, "Read the file \(readFile) with your file-reading tool (not the shell), then reply only the word in it.")
    let read = worker.steps(from).first { $0.verb == "Read" }
    let readDone = read.flatMap { worker.finished(from, id: $0.id) }
    check("step: a file read is «Read» with the path relative to the chat's folder", read?.detail.hasPrefix("read-probe.txt") == true && read?.symbol == "doc.text",
          worker.steps(from).map { "\($0.verb) \($0.detail)" }.joined(separator: " | "))
    check("step: the read has the path as input and the content as output",
          (read?.input.contains("read-probe.txt") ?? false) && (readDone?.output ?? "").contains("QUINCE") && readDone?.failed == false,
          "input \((read?.input ?? "-").debugDescription), output \((readDone?.output ?? "nil").debugDescription)")
    let homeFile = NSHomeDirectory() + "/.ambo-read-probe.txt"
    try? "one\ntwo\nthree\n".write(toFile: homeFile, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: homeFile) }
    from = await turn(worker, "Read the first 3 lines of \(homeFile) with your file-reading tool (not the shell), then reply only: read")
    let homeRead = worker.steps(from).first { $0.verb == "Read" }
    check("step: a read outside the chat's folder shows the path with «~»", homeRead?.detail.hasPrefix("~/.ambo-read-probe.txt") == true,
          worker.steps(from).map { "\($0.verb) \($0.detail)" }.joined(separator: " | "))

    from = await turn(worker, "Run the shell command `command -v ambo-cli` and reply only with its output.")
    let which = worker.steps(from).first { $0.detail.contains("command -v ambo-cli") }
    let whichDone = which.flatMap { worker.finished(from, id: $0.id) }
    check("PATH: `command -v ambo-cli` succeeds inside the CLI's shell tool (~/.local/bin)",
          whichDone?.failed == false && (whichDone?.output ?? "").contains("/.local/bin/ambo-cli"),
          (whichDone?.output ?? "not finished").debugDescription)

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

    // 8. Bad model id
    section("bad model id")
    let bad = Probe("B", EngineConfig(provider: plan.config.provider, model: plan.badModel, effort: "low", cwd: workdir, resumeSessionId: nil))
    probes.append(bad)
    from = await turn(bad, "Reply only OK.", timeout: 60)
    check("bad model: one error event", bad.errors(from).count == 1, bad.errors(from).joined(separator: " | "))
    check("bad model: no reply text", bad.text(from).isEmpty, bad.text(from).debugDescription)
    check("bad model: busy ends", bad.busyFlags(from).last == false, "\(bad.busyFlags(from))")

    section("folder that is gone")
    let nowhere = Probe("N", EngineConfig(provider: plan.config.provider, model: plan.config.model, effort: "low", cwd: workdir + "/gone", resumeSessionId: nil))
    probes.append(nowhere)
    from = await turn(nowhere, "Reply only OK.", timeout: 20)
    check("gone folder: said, and the turn ends", nowhere.busyFlags(from).last == false
          && nowhere.slice(from).contains { if case .notStarted(let t) = $0 { return t.contains("does not exist") } else { return false } }, "\(nowhere.busyFlags(from))")

    // 8b. A saved session id that the CLI does not know
    section("saved session that cannot be opened")
    let lostId = "00000000-0000-4000-8000-000000000000"
    let lost = Probe("C", EngineConfig(provider: plan.config.provider, model: plan.config.model, effort: "low", cwd: workdir, resumeSessionId: lostId,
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

    if !isClaude {
        section("Gemini model (quota state shown as agy reports it)")
        let gem = Probe("G", EngineConfig(provider: .gemini, model: "gemini-4-hydrogen", effort: "low", cwd: workdir, resumeSessionId: nil))
        probes.append(gem)
        from = await turn(gem, "Reply only PONG.", timeout: 60)
        let served = gem.raw.last { $0.contains("config_option_update") } ?? ""
        check("gemini: hydrogen-low set", served.contains("\"currentValue\":\"gemini-4-hydrogen\"") && served.contains("\"currentValue\":\"low\""))
        check("gemini: a reply or agy's quota notice arrives", !gem.text(from).isEmpty, gem.text(from).debugDescription)
    }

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

if suite == "codex" { await runCodex() } else if suite == "codexlive" { await runCodexLive() } else if suite == "slash" { await runSlash() } else { await run() }
