import Darwin
import Foundation

// The codex suite: CodexEngine against Tests/engine-harness/codex-fake, a stand-in `codex app-server` whose frames copy
// codex-cli 0.177.0's own answers and its generated schema (no sign-in and no model turn: no API key is spent).
// The stand-in is reached through a wrapper in the scratch folder, since the engine runs its CLI in the login shell's
// environment, not the harness's.

@MainActor func runCodex() async {
    let repo = FileManager.default.currentDirectoryPath
    let fake = ProcessInfo.processInfo.environment["CODEX_FAKE"] ?? repo + "/Tests/engine-harness/codex-fake"
    let state = scratch + "/codex-state"
    try? FileManager.default.removeItem(atPath: state)
    try? FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
    let wrapper = scratch + "/codex-wrapper"
    try? "#!/bin/sh\nFAKE_CODEX_STATE='\(state)' exec '\(fake)' \"$@\"\n".write(toFile: wrapper, atomically: true, encoding: .utf8)
    chmod(wrapper, 0o755)
    setenv("AMBO_CODEX_BIN", wrapper, 1)
    print("\(stamp()) codex stand-in: \(fake)")

    func requests() -> [[String: Any]] {
        let text = (try? String(contentsOfFile: state + "/requests.jsonl", encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    func last(_ method: String) -> [String: Any]? {
        requests().last { $0["method"] as? String == method }?["params"] as? [String: Any]
    }
    func retries(_ p: Probe, _ from: Int) -> [RetryNote] {
        p.slice(from).compactMap { if case .retrying(let r) = $0 { return r } else { return nil } }
    }
    func titles(_ p: Probe, _ from: Int) -> [String] {
        p.slice(from).compactMap { if case .title(let t) = $0 { return t } else { return nil } }
    }
    func sessions(_ p: Probe, _ from: Int) -> [String] {
        p.slice(from).compactMap { if case .session(let id) = $0 { return id } else { return nil } }
    }
    var probes: [Probe] = []

    // 1. A plain turn: thread opened with no approvals and full access, reasoning summary as thinking, prose, context.
    section("PING: thread, thinking, prose, context, session")
    let a = Probe("A", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "low", cwd: workdir, resumeSessionId: nil))
    probes.append(a)
    var from = await turn(a, "PING", timeout: 20)
    let start = last("thread/start") ?? [:]
    check("thread/start: approvalPolicy never, sandbox danger-full-access, the chat's cwd and model",
          start["approvalPolicy"] as? String == "never" && start["sandbox"] as? String == "danger-full-access"
              && start["cwd"] as? String == workdir && start["model"] as? String == "gpt-6.2-sol", "\(start)")
    let turnStart = last("turn/start") ?? [:]
    check("turn/start: model, effort and reasoning summary sent",
          turnStart["model"] as? String == "gpt-6.2-sol" && turnStart["effort"] as? String == "low" && turnStart["summary"] as? String == "auto",
          "\(turnStart)")
    check("ping: busy on then off once", a.busyFlags(from) == [true, false], "\(a.busyFlags(from))")
    check("ping: the reasoning summary arrives as thinking", a.thinkingText(from).contains("The user wants PONG."), a.thinkingText(from).debugDescription)
    check("ping: the answer streams as prose", a.text(from) == "PONG", a.text(from).debugDescription)
    check("ping: context used / window from thread/tokenUsage/updated", a.lastContext(from).map { $0 == (12000, 272000) } ?? false,
          "\(String(describing: a.lastContext(from)))")
    check("ping: the session id is reported once, after the turn started", sessions(a, 0).count == 1 && a.sessionId == sessions(a, 0).first,
          "\(sessions(a, 0))")
    check("ping: no error", a.errors(from).isEmpty, a.errors(from).joined(separator: " | "))

    // 2. Work steps: commands (ok and failing), a file change, an MCP call, a web search; commentary prose between.
    section("TOOLS: steps as WorkSteps shows them")
    from = await turn(a, "TOOLS", timeout: 20)
    let steps = a.steps(from)
    let lines = steps.map { "\($0.verb) \($0.detail)" }
    check("tools: five steps in order", lines == ["Ran ls -la", "Ran false", "Edited notes.txt", "Telegram: get me {\"account\":\"main\"}",
                                                  "Searched the web codex app-server"], "\(lines)")
    if steps.count == 5 {
        check("tools: ls ok with its output", a.finished(from, id: steps[0].id).map { !$0.failed && $0.output == "total 0\n" } ?? false)
        check("tools: a non-zero exit is a failed step", a.finished(from, id: steps[1].id)?.failed == true)
        check("tools: the file change carries its diff", steps[2].input.contains("+new") && steps[2].symbol == "pencil", steps[2].input.debugDescription)
        check("tools: the MCP result is the step's output", a.finished(from, id: steps[3].id)?.output == "id 1")
        check("tools: the web search (reported only completed) starts and ends", a.finished(from, id: steps[4].id).map { !$0.failed } ?? false)
    }
    check("tools: two reasoning parts kept apart", a.thinkingText(from).contains("folder.\n\n**Then editing**"), a.thinkingText(from).debugDescription)
    check("tools: commentary and the final answer both shown", a.text(from) == "Let me look.Done: listed, edited, asked, searched.",
          a.text(from).debugDescription)

    // 3. Steering: a message sent while the turn runs goes into it (turn/steer), one turn in all.
    section("SLOW + steer")
    from = a.mark
    a.engine.send(text: "SLOW", attachments: [], quote: nil)
    await pause(1.0)
    a.engine.send(text: "more please", attachments: [], quote: nil)
    _ = await wait(20) { a.busyFlags(from).last == false }
    let steer = last("turn/steer") ?? [:]
    check("steer: turn/steer with the running turn's id", (steer["expectedTurnId"] as? String)?.isEmpty == false, "\(steer)")
    check("steer: the model answers it within the same turn", a.text(from).contains("STEERED: more please"), String(a.text(from).suffix(80)).debugDescription)
    check("steer: one busy(true), one busy(false)", a.busyFlags(from) == [true, false], "\(a.busyFlags(from))")
    // The steer ends the prose piece running when it was sent (ChatController shows the user's message there), as Claude's does.
    check("steer: the answer to it is a piece of its own", a.slice(from).enumerated().contains { i, e in
        if case .assistantText(let t) = e, t.hasPrefix("STEE"), i > 0, case .assistantBreak = a.slice(from)[i - 1] { return true }
        return false
    })

    // 3b. A turn that takes no message: it starts the next one (it was gone, with a line on the screen).
    section("SLOW + refused steer")
    from = a.mark
    a.engine.send(text: "SLOW", attachments: [], quote: nil)
    await pause(1.0)
    a.engine.send(text: "REFUSE-STEER", attachments: [], quote: nil)
    _ = await wait(20) { a.busyFlags(from).last == false }
    check("refused steer: a turn of its own answers it", a.text(from).hasSuffix("OK") && a.errors(from).isEmpty && a.busyFlags(from) == [true, false],
          "\(a.text(from).suffix(30)) \(a.busyFlags(from))")

    // 4. Interrupt.
    section("SLOW + interrupt")
    from = a.mark
    a.engine.send(text: "SLOW", attachments: [], quote: nil)
    await pause(0.8)
    let asked = Date()
    a.engine.interrupt()
    let stopped = await wait(5) { a.busyFlags(from).last == false }
    check("interrupt: the turn ends within 2 s", stopped && Date().timeIntervalSince(asked) < 2, String(format: "%.2f s", Date().timeIntervalSince(asked)))
    check("interrupt: cut short", !a.text(from).contains("word39"), String(a.text(from).suffix(40)).debugDescription)
    check("interrupt: no error", a.errors(from).isEmpty, a.errors(from).joined(separator: " | "))
    check("interrupt: turn/interrupt names the thread and turn", (last("turn/interrupt")?["turnId"] as? String)?.isEmpty == false)

    // 5. Model and effort change: applied by the next turn/start.
    section("model and effort change")
    a.engine.update(model: "gpt-6.2-astra", effort: "high")
    from = await turn(a, "PING", timeout: 20)
    let changed = last("turn/start") ?? [:]
    check("update: the next turn runs the new model and effort",
          changed["model"] as? String == "gpt-6.2-astra" && changed["effort"] as? String == "high", "\(changed)")
    check("update: answered", a.text(from) == "PONG")

    // 6. Resume the saved thread in a new process.
    section("resume")
    let saved = a.sessionId
    let b = Probe("B", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "medium", cwd: workdir, resumeSessionId: saved))
    probes.append(b)
    from = await turn(b, "PING", timeout: 20)
    let resume = last("thread/resume") ?? [:]
    check("resume: thread/resume with the saved id, no approvals, full access",
          resume["threadId"] as? String == saved && resume["approvalPolicy"] as? String == "never"
              && resume["sandbox"] as? String == "danger-full-access" && resume["excludeTurns"] as? Bool == true, "\(resume)")
    check("resume: answered in the same session, no note, no new session id",
          b.text(from) == "PONG" && b.errors(from).isEmpty && b.sessionId == saved && sessions(b, 0).isEmpty,
          "\(b.text(from)) \(b.errors(from)) \(b.sessionId ?? "-")")

    // 7. A saved id Codex does not know.
    section("lost session")
    let lostId = "00000000-0000-4000-8000-000000000000"
    let c = Probe("C", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "low", cwd: workdir, resumeSessionId: lostId))
    probes.append(c)
    from = await turn(c, "PING", timeout: 20)
    check("lost: told to the log, not as an error", c.errors(from).isEmpty && c.slice(from).contains { if case .reopened(let t) = $0 { return t.contains("could not be opened") } else { return false } },
          c.errors(from).joined(separator: " | "))
    check("lost: answered in a new session", c.text(from) == "PONG" && c.sessionId != nil && c.sessionId != lostId,
          "\(c.text(from)) \(c.sessionId ?? "-")")

    // 7b. A turn/start that Codex refuses: the message reached nobody, and is told so (Try Again sends it again).
    section("REFUSE-START")
    from = await turn(c, "REFUSE-START", timeout: 10)
    check("refused start: told as not delivered, once", c.slice(from).filter { if case .notStarted = $0 { return true } else { return false } }.count == 1
          && c.slice(from).contains { if case .dropped(1) = $0 { return true } else { return false } } && c.errors(from) == ["Codex: server overloaded"], "\(c.errors(from))")
    check("refused start: the turn ends", c.busyFlags(from) == [true, false], "\(c.busyFlags(from))")
    from = await turn(c, "PING", timeout: 20)
    check("refused start: the next turn answers", c.text(from) == "PONG" && c.errors(from).isEmpty, c.text(from))

    // 8. Codex retrying a connection by itself, then going on.
    section("RETRY")
    from = await turn(c, "RETRY", timeout: 20)
    let r = retries(c, from)
    check("retry: two retry notes, attempt/max parsed, a connection failure (no HTTP status)",
          r.map(\.attempt) == [1, 2] && r.allSatisfy { $0.max == 5 && $0.connection }, "\(r)")
    check("retry: then the answer, no error", c.text(from) == "Back online." && c.errors(from).isEmpty)

    // 9. Not signed in: the real 401 frames.
    section("FAIL401 (the real frames of a turn without a sign-in)")
    from = await turn(c, "FAIL401", timeout: 20)
    let r401 = retries(c, from)
    check("401: retries are not connection failures (the API answered)", !r401.isEmpty && r401.allSatisfy { !$0.connection }, "\(r401)")
    check("401: exactly one error, saying Codex is not signed in",
          c.errors(from).count == 1 && c.errors(from)[0].hasPrefix("Codex is not signed in"), c.errors(from).joined(separator: " | "))
    check("401: busy ends", c.busyFlags(from).last == false)

    // 10. An approval asked although approvalPolicy is never: allowed for the session, the turn goes on.
    section("APPROVAL")
    from = await turn(c, "APPROVAL", timeout: 20)
    check("approval: answered acceptForSession", c.text(from).contains("\"decision\":\"acceptForSession\""), c.text(from).debugDescription)

    // 11. Codex's own thread name.
    section("NAME")
    from = await turn(c, "NAME", timeout: 20)
    check("name: thread/name/updated becomes the title", titles(c, from) == ["Fake thread title"], "\(titles(c, from))")

    // 12. Steer racing the end of a turn: the message starts the next turn instead of being lost.
    section("steer after the turn ended")
    from = c.mark
    c.engine.send(text: "PING", attachments: [], quote: nil)
    _ = await wait(10) { c.text(from) == "PONG" }
    c.engine.send(text: "late one", attachments: [], quote: nil)
    _ = await wait(10) { c.busyFlags(from).last == false && c.text(from).count > 4 }
    await pause(0.5)
    check("late: answered (as a steer or a new turn), never dropped", c.text(from).hasPrefix("PONG") && c.text(from).count > 4,
          c.text(from).debugDescription)
    check("late: no error", c.errors(from).isEmpty, c.errors(from).joined(separator: " | "))

    // 13. Codex not installed: one quiet error, no crash, busy ends.
    section("not installed")
    setenv("AMBO_CODEX_BIN", scratch + "/no-such-codex", 1)
    let d = Probe("D", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "low", cwd: workdir, resumeSessionId: nil))
    probes.append(d)
    from = await turn(d, "PING", timeout: 5)
    check("missing: one error saying it is not installed", d.errors(from).count == 1 && d.errors(from)[0].contains("not installed"),
          d.errors(from).joined(separator: " | "))
    check("missing: busy on then off", d.busyFlags(from) == [true, false], "\(d.busyFlags(from))")
    setenv("AMBO_CODEX_BIN", wrapper, 1)

    // 13b. A CLI that hangs at its start: Stop lets it go, and the next message starts another.
    section("hung at the start")
    try? Data().write(to: URL(fileURLWithPath: state + "/hang"))
    let h = Probe("H", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "low", cwd: workdir, resumeSessionId: nil))
    probes.append(h)
    h.engine.send(text: "PING", attachments: [], quote: nil)
    await pause(1.5)
    h.notePID()
    h.engine.interrupt()
    _ = await wait(5) { h.busyFlags(0) == [true, false] }
    try? FileManager.default.removeItem(atPath: state + "/hang")
    from = await turn(h, "PING", timeout: 15)
    check("hung: after Stop the next message is answered", h.text(from) == "PONG", h.text(from).debugDescription)

    // 14. A CLI that dies by itself: the command it started in a group of its own goes with it (it was left to launchd).
    section("crash")
    let e = Probe("E", EngineConfig(provider: .codex, model: "gpt-6.2-sol", effort: "low", cwd: workdir, resumeSessionId: nil))
    from = await turn(e, "CRASH", timeout: 15)
    let crashPid = (try? String(contentsOfFile: state + "/crash.pid", encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    let gone = await wait(5) { crashPid.map { kill($0, 0) == -1 } ?? false }
    check("crash: its command in a group of its own is ended", crashPid != nil && gone, "pid \(crashPid.map(String.init) ?? "none")")
    if let crashPid, !gone { kill(crashPid, SIGKILL) }
    e.engine.shutdown()

    section("whole-run invariants")
    for probe in probes {
        let problems = probe.invariants()
        check("invariants \(probe.name): steps closed before idle, no duplicate step, no break after non-prose", problems.isEmpty, problems.joined(separator: "; "))
    }

    section("shutdown and leaks")
    for probe in probes { probe.notePID() }
    let pids = probes.flatMap(\.pids)
    for probe in probes { probe.engine.shutdown() }
    _ = await wait(6) { pids.allSatisfy { kill($0, 0) == -1 } }
    await pause(2.5)
    let alive = pids.filter { kill($0, 0) == 0 }
    check("shutdown: every app-server process gone", alive.isEmpty, "pids \(pids.sorted()), alive \(alive)")
    let leaked = Set(openFDs()).subtracting(baselineFDs)
    check("shutdown: no file descriptor left open", leaked.isEmpty, "new \(leaked.sorted())")

    let failed = Results.all.filter { !$0.1 }
    print("\n\(stamp()) SUMMARY codex: \(Results.all.count - failed.count)/\(Results.all.count) passed\(failed.isEmpty ? "" : "; failed: " + failed.map(\.0).joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}
