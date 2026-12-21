// AMBO_SELFTEST=restart1214: a chat cut by Ambo's end waits for the user's Continue after the launch, and Restart Session (
// Sources/Interrupted.swift, ChatController.restartSession). In this copy, on the stand-in engine with
// a process of its own (AMBO_STUB_PROCESS): the turn's mark is in the chat's file while a turn runs and gone after an
// answer, Stop or an error; the launch's pass over the files arms the continue at launch + AutoResume.delay with the line
// «Interrupted · Auto-continue at …» and Turn Off, never «Paused»; Turn Off leaves Continue; the user's own message first
// cancels it; the continue's turn is marked continued and a second cut does not continue again; a cut before any saved
// session sends the user's last message again with no second copy; queued messages go after the continued turn; a file of an
// older build opens unchanged; Restart Session ends the stand-in's process (its pid, also one that ignores SIGTERM), ends
// the turn as stopped, and the next message resumes the session; the Chat menu's item and its state; `ambo-cli restart`
// and `continue`, `list --json`; the quit question's words. Then for real: copies of this app on a scratch folder are
// killed with SIGKILL mid-turn and launched again (the continue fires once, a second kill does not continue again, a
// stopped chat does not continue, the queue goes after). AMBO_RESUME_DELAY is the clock's seam: no waiting for 9 s.
// Run offscreen on a scratch AMBO_DATA_DIR with AMBO_STUB_PROCESS=1 and AMBO_RESUME_DELAY=1.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Restart1214 { static func run() async { SelfTest.log("restart1214 needs the real transcript") } }
#else
@MainActor enum Restart1214 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let env = ProcessInfo.processInfo.environment

    private static func until(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; await pause(0.1) }
        return cond()
    }

    /// The chat's file as written on disk (the writer's queue has caught up when it says what is asked).
    private static func file(_ id: UUID, root: URL = Store.root) -> [String: Any]? {
        let url = root.appendingPathComponent("chats/" + id.uuidString.lowercased() + ".json")
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// ambo-cli of this binary; `data` points it at another copy's folder.
    private static func cli(_ args: [String], data: String? = nil, extra: [String: String] = [:]) async -> (status: Int32, out: String, err: String) {
        let exe = Bundle.main.executableURL?.path ?? ""
        var e = env.filter { !$0.key.hasPrefix("AMBO_SELFTEST") }
        if let data { e["AMBO_DATA_DIR"] = data }
        e.merge(extra) { $1 }
        return await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = e
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try? p.run()
            let d = out.fileHandleForReading.readDataToEndOfFile()
            let de = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self), String(decoding: de, as: UTF8.self))
        }.value
    }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no window"); return }
        if let dir = env["RESTART1214_SHOTS"] { await shots(dir, m, w); return }
        guard env["AMBO_STUB_PROCESS"] != nil else { SelfTest.log("FAIL AMBO_STUB_PROCESS not set"); return }
        let model = Catalog.models(of: .claude).first ?? Catalog.models[0]
        func newChat() -> (Chat, ChatController) {
            let c = Store.shared.newDraft(model: model, effort: Catalog.effort("low", for: model))
            return (c, Chats.shared.controller(c.id))
        }
        func idle(_ ctl: ChatController) async { _ = await until(20) { !ctl.working }; await pause(0.2) }
        func autos(_ id: UUID) -> Int { Store.shared.chat(id)?.messages.filter { $0.auto == true && $0.text == AutoResumeText.message }.count ?? 0 }

        // 1. The mark: in the file while a turn runs, gone after an answer, Stop or an error.
        let (a, actl) = newChat()
        m.show(a.id); m.sidebar.select(a.id)
        w.displayIfNeeded()
        actl.send(text: "LONG-TURN first", attachments: [], quote: nil)
        check(await until(3) { file(a.id)?["turn"] != nil }, "the mark is in the chat's file while the turn runs", "\(String(describing: file(a.id)?["turn"]))")
        actl.stop()
        await idle(actl)
        check(await until(3) { file(a.id)?["turn"] == nil } && actl.chat?.interrupted == nil, "Stop takes the mark off: a stopped turn is not cut")
        actl.send(text: "a quick one", attachments: [], quote: nil)
        await idle(actl)
        check(await until(3) { file(a.id)?["turn"] == nil } && actl.chat?.turn == nil, "an answer takes the mark off")
        actl.send(text: "FAIL-TURN once", attachments: [], quote: nil)
        await idle(actl)
        check(actl.chat?.turn == nil && actl.lastError != nil, "an error takes the mark off", "\(String(describing: actl.chat?.turn))")

        // 1b. Work that outlives its turn: with a background task still running the answer leaves the mark (the chat
        // waits for the task, which would die with Ambo), the quit question counts the chat among those that go on,
        // and the mark goes with the last task.
        let (t, tctl) = newChat()
        tctl.send(text: "LONG-TURN with a task", attachments: [], quote: nil)
        _ = await until(3) { tctl.busy }
        let tfake = FakeEngine.all.last
        tfake?.emit(.background([BackgroundTask(id: "t9", kind: "local_bash", title: "sleep", parent: nil, since: Date())]))
        tfake?.emit(.busy(false))
        await pause(0.3)
        check(!tctl.busy && tctl.working && file(t.id)?["turn"] != nil, "a turn that left a background task running keeps the mark",
              "busy \(tctl.busy) working \(tctl.working) \(String(describing: file(t.id)?["turn"]))")
        check(Chats.shared.workingNow.turns == Chats.shared.workingNow.chats && Chats.shared.workingNow.chats >= 1,
              "a chat that waits for its tasks is among those that go on", "\(Chats.shared.workingNow)")
        tfake?.emit(.background([]))
        await idle(tctl)
        check(await until(8) { file(t.id)?["turn"] == nil }, "the mark goes with the last task", "\(String(describing: file(t.id)?["turn"]))")
        tctl.shutdown()

        // 2. The launch's pass: interrupted, nothing armed, the line with Continue, the continued mark.
        let (b, bctl) = newChat()
        bctl.send(text: "a question", attachments: [], quote: nil)
        await idle(bctl)
        let sessionB = bctl.chat?.sessionId
        // As after a relaunch: no engine, the mark left in the file.
        bctl.shutdown()
        Store.shared.update(b.id) { $0.turn = TurnMark(started: Date(), continued: nil) }
        let launch = Date()
        Interrupted.atLaunch(now: launch)
        var bc = Store.shared.chat(b.id)
        check(bc?.turn == nil && bc?.interrupted == true && bc?.autoResume == nil,
              "at launch a cut chat is interrupted and not armed", "\(String(describing: bc?.autoResume)) \(String(describing: bc?.interrupted)) \(launch)")
        check((bctl.statusLine ?? "").contains(InterruptedText.interrupted) && !(bctl.statusLine ?? "").contains("Auto-continue"),
              "the line: Interrupted, no Auto-continue", bctl.statusLine ?? "nil")
        check(Chats.shared.status(b.id) == nil, "no «Paused» word for a cut turn", "\(String(describing: Chats.shared.status(b.id)))")
        let listed = await cli(["list", "--json"])
        check(listed.out.contains("\"interrupted\" : true") || listed.out.contains("\"interrupted\":true"), "ambo-cli list --json says interrupted", String(listed.out.prefix(300)))
        check(bctl.statusActions == [.continueCut], "the line offers Continue", "\(bctl.statusActions)")
        AutoResume.shared.fireDue()
        check(autos(b.id) == 0, "nothing fires by itself")
        let c0 = await cli(["continue", b.id.uuidString])
        check(c0.status == 0, "ambo-cli continue takes it", c0.err)
        check(await until(3) { autos(b.id) == 1 }, "Continue sends the app's own message once")
        check(sessionB != nil && FakeEngine.received.last?.resume == sessionB && FakeEngine.received.last?.prompt == AutoResumeText.message,
              "the continue resumes the saved session", "\(String(describing: FakeEngine.received.last)) \(sessionB ?? "nil")")
        check(Store.shared.chat(b.id)?.turn?.continued == true, "the continue's turn is marked continued")
        // A second cut before it ends: no second automatic continue.
        bctl.shutdown()
        Interrupted.atLaunch(now: Date())
        bc = Store.shared.chat(b.id)
        check(bc?.interrupted == true && bc?.autoResume == nil, "cut again before its end: not armed again (no loop)", "\(String(describing: bc?.autoResume))")
        check(bctl.statusActions == [.continueCut], "it waits with Continue")

        // 3. The user's own message first cancels the continue.
        let (c, cctl) = newChat()
        cctl.send(text: "hello", attachments: [], quote: nil)
        await idle(cctl)
        Store.shared.update(c.id) { $0.turn = TurnMark(started: Date()) }
        Interrupted.atLaunch(now: Date().addingTimeInterval(60))
        cctl.send(text: "my own words first", attachments: [], quote: nil)
        await idle(cctl)
        AutoResume.shared.fireDue()
        check(Store.shared.chat(c.id)?.autoResume == nil && Store.shared.chat(c.id)?.interrupted == nil && autos(c.id) == 0,
              "his message first cancels the continue and the line")

        // 4. Fired by the timer's own road (fireDue), with a queued message after it.
        let (d, dctl) = newChat()
        dctl.send(text: "hello", attachments: [], quote: nil)
        await idle(dctl)
        Store.shared.update(d.id) {
            $0.turn = TurnMark(started: Date())
            $0.queued = [QueuedMessage(id: UUID(), text: "queued behind the cut", attachments: [], quote: nil)]
        }
        Interrupted.atLaunch(now: Date().addingTimeInterval(-AutoResume.delay - 1))
        AutoResume.shared.fireDue()
        check(autos(d.id) == 0, "long after launch still nothing by itself")
        dctl.statusAction(0)   // Continue
        check(await until(3) { autos(d.id) == 1 }, "his Continue sends it once")
        await idle(dctl)
        check(await until(10) { Store.shared.chat(d.id)?.messages.contains { $0.role == .user && $0.text == "queued behind the cut" } == true }
              && (Store.shared.chat(d.id)?.queued ?? []).isEmpty, "the queued message goes after the continued turn")
        let dm = Store.shared.chat(d.id)?.messages ?? []
        let ai = dm.firstIndex { $0.auto == true }, qi = dm.firstIndex { $0.text == "queued behind the cut" }
        check(ai != nil && qi != nil && ai! < qi!, "in that order")
        // The queued message's own turn ends before the next part counts marks.
        _ = await until(10) { !Chats.shared.isWorking(d.id) && Store.shared.chat(d.id)?.turn == nil }

        // 5. Cut before any saved session: the user's message again, no second copy.
        let (e, ectl) = newChat()
        Store.shared.update(e.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "the very first words", attachments: [], quote: nil, date: Date()))
            $0.title = "first"
            $0.turn = TurnMark(started: Date())
        }
        let marked = Store.shared.chats.values.filter { $0.turn != nil && $0.id != e.id }
        check(marked.isEmpty, "no other chat still carries a mark here", marked.map { ($0.messages.first?.text ?? "?") + " working \(Chats.shared.isWorking($0.id))" }.joined(separator: "; "))
        Interrupted.atLaunch(now: Date().addingTimeInterval(-AutoResume.delay - 1))
        ectl.statusAction(0)   // Continue
        await idle(ectl)
        let em = Store.shared.chat(e.id)?.messages ?? []
        check(em.filter { $0.role == .user }.count == 1 && autos(e.id) == 0, "no session yet: his message is not copied, no «Continue» message", "\(em.map(\.text))")
        check(FakeEngine.received.last?.prompt == "the very first words" && FakeEngine.received.last?.resume == nil,
              "the engine got his message again as the turn's prompt", "\(String(describing: FakeEngine.received.last))")
        check(em.contains { $0.role == .assistant && !$0.text.isEmpty }, "and answered it")

        // 6. A file of an older build: no mark keys, decodes, and writes none back.
        if var o = file(a.id) {
            o["turn"] = nil; o["interrupted"] = nil
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            let old = try? dec.decode(Chat.self, from: JSONSerialization.data(withJSONObject: o))
            check(old != nil && old?.turn == nil && old?.interrupted == nil, "a chat file of an older build opens unchanged")
        } else { check(false, "chat file readable") }
        check(file(a.id).map { $0["turn"] == nil && $0["interrupted"] == nil } == true, "an idle chat's file carries no mark keys")

        // 7. A hung CLI: Stop ends it harder (the composer's Stop, no Restart Session in the menus), and
        // `ambo-cli restart` for the agents.
        let chatMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Chat" }?.submenu
        check(chatMenu != nil && !(chatMenu!.items.contains { $0.title.contains("Restart") }), "no Restart Session in the Chat menu",
              "\(chatMenu?.items.map(\.title) ?? [])")
        let (r, rctl) = newChat()
        m.show(r.id); m.sidebar.select(r.id)
        w.displayIfNeeded()
        await pause(0.3)
        let refused = await cli(["restart", r.id.uuidString])
        check(refused.status != 0 && refused.err.contains("has no session running"), "ambo-cli restart refuses without a process", refused.err)
        // One Stop on a hung turn: the interrupt, then after ChatController.hardStopAfter the process ends by itself.
        rctl.send(text: "IGNORE-STOP hang here", attachments: [], quote: nil)
        await pause(0.4)
        let pid = FakeEngine.all.last?.pid
        let sessionR = rctl.chat?.sessionId
        check(pid.map(alive) == true && rctl.canRestart, "a live process", "\(String(describing: pid))")
        rctl.stop()
        await pause(0.5)
        check(rctl.busy, "the hung turn ignores the first Stop's interrupt")
        check(await until(ChatController.hardStopAfter + 4) { !rctl.busy && (pid.map { !alive($0) } ?? false) },
              "one Stop: the hung process ends by itself after \(ChatController.hardStopAfter) s", "\(rctl.busy)")
        check(rctl.chat?.turn == nil && rctl.chat?.interrupted == nil, "the turn ends as stopped: no mark, no continue")
        rctl.send(text: "after the restart", attachments: [], quote: nil)
        await idle(rctl)
        check(FakeEngine.received.last?.resume == sessionR && sessionR != nil && FakeEngine.received.last?.prompt == "after the restart",
              "the next message resumes the saved session", "\(String(describing: FakeEngine.received.last)) \(sessionR ?? "nil")")
        // A second Stop on the same hung turn ends it at once.
        rctl.send(text: "IGNORE-STOP again", attachments: [], quote: nil)
        await pause(0.4)
        let pid2 = FakeEngine.all.last?.pid
        rctl.stop()
        await pause(ChatController.secondStopAfter + 0.2)   // sooner is the same Stop: a held Esc, a double click
        rctl.stop()
        check(await until(3) { !rctl.busy && (pid2.map { !alive($0) } ?? false) }, "a second Stop ends the hung process at once")
        // A turn that obeys Stop keeps its process: no hard stop after the wait.
        rctl.send(text: "LONG-TURN plain", attachments: [], quote: nil)
        await pause(0.4)
        let pid3 = FakeEngine.all.last?.pid
        rctl.stop()
        check(await until(3) { !rctl.busy }, "a plain turn stops on the interrupt")
        await pause(ChatController.hardStopAfter + 1)
        check(pid3.map(alive) == true, "and its process stays: no hard stop for a turn that ended")
        // ambo-cli restart, the agents' way: refuses with background tasks unless forced.
        rctl.send(text: "IGNORE-STOP for the CLI", attachments: [], quote: nil)
        await pause(0.4)
        FakeEngine.all.last?.emit(.background([BackgroundTask(id: "t1", kind: "local_bash", title: "sleep", parent: nil, since: Date())]))
        let withTasks = await cli(["restart", r.id.uuidString])
        check(withTasks.status != 0 && withTasks.err.contains("1 background task is running"), "with a background task ambo-cli restart refuses", withTasks.err)
        let forced = await cli(["restart", "--force", r.id.uuidString])
        check(forced.status == 0 && !rctl.busy, "--force restarts", forced.err)

        // 8. The quit question's words.
        let qa = QuitQuestion.alert(chats: 2, turns: 2, tasks: 3)
        check(qa.messageText == "2 chats are working (3 background tasks). Quit?" && qa.informativeText == "They stop; Continue in each chat picks it up later. Background tasks stop.",
              "quit question, two turns: \(qa.messageText) / \(qa.informativeText)")
        let q1 = QuitQuestion.alert(chats: 1, turns: 1, tasks: 0)
        check(q1.informativeText == "It stops; Continue in the chat picks it up later.", "one turn: \(q1.informativeText)")
        let q2 = QuitQuestion.alert(chats: 2, turns: 1, tasks: 1)
        check(q2.informativeText == "1 chat stops; Continue in it picks it up later. The background task stops.", "mixed: \(q2.informativeText)")
        let help = await cli(["--help"])
        check(help.out.contains("restart CHAT [--force]") && help.out.contains("continue CHAT"), "--help lists restart and continue")

        // 9. For real: copies of this app killed with SIGKILL mid-turn and launched again.
        if env["RESTART1214_KILL"] != "0" { await killed() }

        SelfTest.log("restart1214: \(pass)/\(pass + fail)")
    }

    // MARK: shots (RESTART1214_SHOTS=folder)

    private static func shot(_ dir: String, _ name: String) async {
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await pause(0.8)
            let path = dir + "/mac-" + name + (dark ? "-dark" : "-light") + ".png"
            if let e = TestShot.shot(to: path) { SelfTest.log("shot failed: " + e) } else { SelfTest.log("shot " + path) }
        }
        NSApp.appearance = nil
    }

    /// The looks: the line after a launch (armed, then off), the quit question in its new words and in the draft wording,
    /// the update's sentence.
    private static func shots(_ dir: String, _ m: MainWindowController, _ w: NSWindow) async {
        let model = Catalog.models(of: .claude).first ?? Catalog.models[0]
        let c = Store.shared.newDraft(model: model, effort: Catalog.effort("low", for: model))
        let ctl = Chats.shared.controller(c.id)
        m.show(c.id); m.sidebar.select(c.id)
        ctl.send(text: "Rebuild the release notes from the merged branches.", attachments: [], quote: nil)
        _ = await until(20) { !ctl.working }
        ctl.shutdown()
        Store.shared.update(c.id) { $0.turn = TurnMark(started: Date()) }
        Interrupted.atLaunch(now: Date().addingTimeInterval(600))
        m.show(c.id)
        w.displayIfNeeded()
        await shot(dir, "interrupted")
        for (name, alert) in [("quit-new", QuitQuestion.alert(chats: 2, turns: 2, tasks: 3)),
                              ("quit-draft", draftAlert()), ("update-waiting", InstallGate.waitingAlert(2))] {
            alert.beginSheetModal(for: w) { _ in }
            await pause(0.5)
            await shot(dir, name)
            if let s = w.attachedSheet { w.endSheet(s) }
            await pause(0.5)
        }
        SelfTest.log("restart1214 shots done")
    }

    /// The lead's draft of the quit question, for the comparison (brief, part B).
    private static func draftAlert() -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "2 chats are working (3 background tasks). Quit? They stop; Continue in each chat picks it up later."
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Quit").hasDestructiveAction = true
        return a
    }

    // MARK: kill and launch again

    private static func launch(_ data: String, delay: String) async -> Process? {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--background"]
        var e = env.filter { !$0.key.hasPrefix("AMBO_SELFTEST") && $0.key != "AMBO_STUB_PROCESS" }
        e["AMBO_DATA_DIR"] = data
        e["AMBO_STUB_DELAY"] = delay
        e["AMBO_RESUME_DELAY"] = "1"
        e["AMBO_OFFSCREEN"] = "1"
        p.environment = e
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        launched.append(p)
        // Answering: its socket takes a connection. Probed here, not with a command: any command but stop and hide
        // starts a copy of its own when none answers (CLI.swift, startApp), which would be a second app on the folder.
        for _ in 0..<150 {
            if answers(data) { return p }
            await pause(0.2)
        }
        return nil
    }

    /// The copy on `data` takes a connection on its socket (the path as CLI.swift's portName and CommandSocket make it).
    private static func answers(_ data: String) -> Bool {
        func fnv(_ s: String) -> String { String(s.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }, radix: 36) }
        let port = (Bundle.main.bundleIdentifier ?? "") + ".cli." + fnv(data)
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        let dir = n > 0 ? String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : NSTemporaryDirectory()
        let path = (dir.hasSuffix("/") ? dir : dir + "/") + "ambo-" + fnv(port) + ".sock"
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return false }
        withUnsafeMutableBytes(of: &a.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
    }

    private static func chatFile(_ data: String, _ id: String) -> Chat? {
        let url = URL(fileURLWithPath: data).appendingPathComponent("chats/" + id + ".json")
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Chat.self, from: d)
    }

    /// Every copy started here, ended at the end whatever happened (none may outlive the test).
    private static var launched: [Process] = []

    private static func killed() async {
        defer { for p in launched where p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        let data = NSTemporaryDirectory() + "restart1214-kill-" + UUID().uuidString.prefix(6)
        try? FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: data) }
        let followUp = FollowUp.current
        guard let first = await launch(data, delay: "60") else { check(false, "a copy starts"); return }
        // New Chat gives the window's empty chat until it has a message: each is sent to before the next is made.
        let na = await cli(["new"], data: data)
        let a = na.out.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = await cli(["send", a, "a long question"], data: data)
        let nb = await cli(["new"], data: data)
        let b = nb.out.trimmingCharacters(in: .whitespacesAndNewlines)
        check(a.count == 36 && b.count == 36 && a != b, "two chats made in the copy", "\(na) \(nb)")
        _ = await cli(["send", b, "one I stop"], data: data)
        await pause(0.5)
        _ = await cli(["interrupt", b], data: data)
        // A message queued behind the running turn.
        _ = await cli(["follow-up", "queue"], data: data)
        _ = await cli(["send", a, "queued while it ran"], data: data)
        _ = await cli(["follow-up", followUp.rawValue], data: data)
        check(await until(5) { chatFile(data, a)?.turn != nil && chatFile(data, a)?.queued?.count == 1 }, "the copy's file: the mark and the queued message")
        check(chatFile(data, b)?.turn == nil, "the stopped chat has no mark")
        kill(first.processIdentifier, SIGKILL)
        first.waitUntilExit()

        // Launched again: nothing goes by itself; the cut chat waits with Continue.
        guard let second = await launch(data, delay: "0") else { check(false, "the copy starts again"); return }
        // `list` reads the files in its own process: asked until the copy's launch pass has written them (one run in
        // four read them a moment before it).
        var l = await cli(["list", "--json"], data: data)
        for _ in 0..<20 where !l.out.contains("\"interrupted\" : true") { await pause(0.25); l = await cli(["list", "--json"], data: data) }
        check(l.out.contains("\"interrupted\" : true"), "after the kill, list says interrupted", String(l.out.prefix(400)))
        func autos(_ id: String) -> Int { chatFile(data, id)?.messages.filter { $0.auto == true && $0.text == AutoResumeText.message }.count ?? 0 }
        await pause(4)
        let ac = chatFile(data, a)
        check(autos(a) == 0 && ac?.interrupted == true && ac?.autoResume == nil, "the cut chat does not continue by itself", "\(autos(a)) \(String(describing: ac?.autoResume))")
        check(autos(b) == 0 && chatFile(data, b)?.interrupted == nil, "the chat stopped before the kill is not interrupted")
        check(chatFile(data, a)?.queued?.count == 1, "the queue waits")
        let third = second
        let go = await cli(["continue", a], data: data)
        let sent = await until(10) { autos(a) == 1 }
        check(go.status == 0 && sent, "Continue by hand sends it", go.err)
        check(await until(15) { chatFile(data, a)?.messages.contains { $0.text == "queued while it ran" && $0.role == .user } == true && chatFile(data, a)?.queued == nil },
              "the queued message goes after the continued turn")
        check(await until(5) { chatFile(data, a)?.turn == nil }, "and the mark goes when it ends")
        _ = await cli(["stop", "--force"], data: data)
        for _ in 0..<50 where third.isRunning { await pause(0.2) }
        check(!third.isRunning, "the copy quits")
    }
}
#endif
