import Darwin
import Foundation

// The codexlive suite: CodexEngine against the real `codex app-server`, a handful of turns on the cheapest model
// (spends cents of an API key). CODEX_REAL is the binary, CODEX_REAL_HOME a CODEX_HOME already signed in
// (`codex login --with-api-key`), both outside the person's own folders. First run 2026-12-17, Codex 0.178.0.

@MainActor func runCodexLive() async {
    let env = ProcessInfo.processInfo.environment
    guard let real = env["CODEX_REAL"], let home = env["CODEX_REAL_HOME"] else { print("set CODEX_REAL and CODEX_REAL_HOME"); exit(2) }
    let model = env["CODEX_MODEL"] ?? "gpt-6-luna"
    let wrapper = scratch + "/codex-real-wrapper"
    try? "#!/bin/sh\nCODEX_HOME='\(home)' exec '\(real)' \"$@\"\n".write(toFile: wrapper, atomically: true, encoding: .utf8)
    chmod(wrapper, 0o755)
    setenv("AMBO_CODEX_BIN", wrapper, 1)
    func config(_ resume: String?) -> EngineConfig {
        EngineConfig(provider: .codex, model: model, effort: "low", cwd: workdir, resumeSessionId: resume)
    }
    func clean(_ p: Probe, _ from: Int, _ name: String) {
        check("\(name): busy on then off once, no error", p.busyFlags(from) == [true, false] && p.errors(from).isEmpty,
              "\(p.busyFlags(from)) \(p.errors(from).joined(separator: " | "))")
    }

    section("plain turn")
    let a = Probe("A", config(nil))
    var from = await turn(a, "Remember the word kingfisher. Reply only PONG.", timeout: 90)
    check("plain: answered", a.text(from).contains("PONG"), a.text(from).debugDescription)
    clean(a, from, "plain")
    check("plain: a session id and the context figures", a.sessionId != nil && (a.lastContext(from).map { $0.0 > 0 && $0.1 > 0 } ?? false),
          "\(a.sessionId ?? "-") \(String(describing: a.lastContext(from)))")

    section("commands, one failing, and a file")
    from = await turn(a, "Make three separate tool calls, never joined in one command: run `echo alpha-7`; run `ls /no-such-folder-here`; create notes.txt holding the word beta. After all three reply only DONE.", timeout: 180)
    let steps = a.steps(from)
    check("tools: steps shown", steps.count >= 3, steps.map { "\($0.verb) \($0.detail)" }.joined(separator: " / "))
    check("tools: the output of echo is in its step", steps.contains { a.finished(from, id: $0.id)?.output?.contains("alpha-7") == true })
    check("tools: the failing command is a failed step", steps.contains { a.finished(from, id: $0.id)?.failed == true })
    check("tools: the file is there", FileManager.default.fileExists(atPath: workdir + "/notes.txt"))
    check("tools: the answer", a.text(from).contains("DONE"), a.text(from).debugDescription)
    clean(a, from, "tools")

    section("attachment")
    let files = makeAttachments()
    from = await turn(a, "What is the secret word in note.txt, and what is the main colour of the picture? One line.",
                      attachments: files.filter { !$0.hasSuffix(".mp4") }, timeout: 120)
    check("attachment: the text file is read", a.text(from).lowercased().contains("kumquat"), a.text(from).debugDescription)
    clean(a, from, "attachment")

    section("steer")
    from = a.mark
    a.engine.send(text: "Run `sleep 8`, then reply with one short sentence about rivers.", attachments: [], quote: nil)
    await pause(5)
    a.engine.send(text: "Also end your reply with the word MARMALADE.", attachments: [], quote: nil)
    _ = await wait(120) { a.busyFlags(from).last == false }
    check("steer: taken into the same turn", a.text(from).contains("MARMALADE"), a.text(from).debugDescription)
    clean(a, from, "steer")

    section("interrupt")
    from = a.mark
    a.engine.send(text: "Run `sleep 60`, then reply LATE.", attachments: [], quote: nil)
    _ = await wait(60) { !a.steps(from).isEmpty }
    let asked = Date()
    a.engine.interrupt()
    let stopped = await wait(10) { a.busyFlags(from).last == false }
    check("interrupt: ends within 3 s", stopped && Date().timeIntervalSince(asked) < 3, String(format: "%.2f s", Date().timeIntervalSince(asked)))
    check("interrupt: no error, no late answer", a.errors(from).isEmpty && !a.text(from).contains("LATE"), a.errors(from).joined(separator: " | "))

    section("resume in a new process")
    // As the app does it: the chat's old process is told to go and the next message starts a new one at once. Codex lets
    // one process write a thread, so an old one still closing would cost the session («already has an active writer»).
    let saved = a.sessionId
    a.notePID()
    a.engine.shutdown()
    let b = Probe("B", config(saved))
    from = await turn(b, "Which bird did I ask you to remember? Its name only.", timeout: 90)
    check("resume: the same session remembers", b.text(from).lowercased().contains("kingfisher") && b.sessionId == saved, b.text(from).debugDescription)
    clean(b, from, "resume")

    section("a model that does not exist")
    let c = Probe("C", EngineConfig(provider: .codex, model: "gpt-no-such-model", effort: "low", cwd: workdir, resumeSessionId: nil))
    from = await turn(c, "Reply only OK.", timeout: 90)
    check("bad model: one readable error, busy ends", c.errors(from).count == 1 && c.busyFlags(from).last == false, c.errors(from).joined(separator: " | "))

    section("whole-run invariants, shutdown")
    let probes = [a, b, c]
    for probe in probes {
        let problems = probe.invariants()
        check("invariants \(probe.name)", problems.isEmpty, problems.joined(separator: "; "))
        probe.notePID()
    }
    let pids = probes.flatMap(\.pids)
    for probe in probes { probe.engine.shutdown() }
    _ = await wait(6) { pids.allSatisfy { kill($0, 0) == -1 } }
    check("shutdown: every app-server process gone", pids.allSatisfy { kill($0, 0) == -1 }, "\(pids.sorted())")
    await pause(2.5)
    let leaked = Set(openFDs()).subtracting(baselineFDs)
    check("shutdown: no file descriptor left open", leaked.isEmpty, "new \(leaked.sorted())")

    let raw = probes.flatMap { p in p.raw.map { "\(p.name) \($0)" } }.joined(separator: "\n")
    try? raw.write(toFile: scratch + "/codexlive-raw.jsonl", atomically: true, encoding: .utf8)
    let failed = Results.all.filter { !$0.1 }
    print("\n\(stamp()) SUMMARY codexlive: \(Results.all.count - failed.count)/\(Results.all.count) passed\(failed.isEmpty ? "" : "; failed: " + failed.map(\.0).joined(separator: "; "))")
    exit(failed.isEmpty ? 0 : 1)
}
