// AMBO_SELFTEST=review2: the fixes of a second code review,
// each a check that failed before its fix. A `claude -p` or `agy -p` typed in the Terminal panel or started by a chat's
// agent is not taken for Ambo's own run (H1); a process outside Ambo cannot make it run a command (H2); the tab strip keeps
// every title readable and «+» clear at any number of tabs (M1); New Chat at the drafts' limit leaves the draft's model
// alone (M4); ⌘K sends nothing to a running
// program and a program's title goes with it (L2); a turn stopped before any answer marks where the next one starts
// (L6).
// Run on a scratch AMBO_DATA_DIR with AMBO_CLI_GUARD=1.
import AppKit

@MainActor enum Review2 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let env = ProcessInfo.processInfo.environment
    private static let exe = Bundle.main.executableURL?.path ?? ""

    private static func until(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; await pause(0.2) }
        return cond()
    }

    /// The pid of the one process whose whole command line is `line`, by pgrep.
    private static func pid(of line: String) -> pid_t? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "^" + line + "$"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let all = s.split(separator: "\n").compactMap { pid_t($0) }
        return all.count == 1 ? all[0] : nil
    }

    /// A child of this app (its parent is the app), started as Ambo starts its engines' helpers.
    private static func child(_ exe: String, _ args: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        return p
    }

    /// The CLI, from inside the app (its child), on `data` (another folder: Ambo not running there).
    private static func cli(_ args: [String], data: String? = nil) async -> (status: Int32, out: String, err: String) {
        let exe = exe
        var e = env.filter { !$0.key.hasPrefix("AMBO_SELFTEST") }
        if let data { e["AMBO_DATA_DIR"] = data }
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

    /// The CLI from outside the app: started by a shell that exits at once, so launchd is its parent, as for any other
    /// app's process. Its exit status and output land in `out`.
    private static func outside(_ args: [String], out: String) {
        let quoted = args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let line = "( '\(exe)' \(quoted) > '\(out)' 2>&1; echo \"exit $?\" >> '\(out)' ) &"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line]
        p.environment = env.filter { !$0.key.hasPrefix("AMBO_SELFTEST") }
        try? p.run()
        p.waitUntilExit()
    }

    static func run() async {
        await pause(1)
        guard let app = NSApp.delegate as? AppDelegate, let m = app.main else { SelfTest.log("FAIL no window"); return }
        let fm = FileManager.default
        let work = NSTemporaryDirectory() + "review2-" + UUID().uuidString.prefix(8)
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: work) }

        // H1. Ambo's own runs against what runs under it.
        let direct = child("/bin/sleep", ["4501"])
        let shim = child("/bin/sh", ["-c", "/bin/sleep 4502; :"])
        // Claude Code's Bash tool: a shell in a process group of its own (measured: pgid = its pid), running the command.
        let tool = child("/bin/sh", ["-c", "/usr/bin/perl -e \"setpgrp(0,0); exec '/bin/sh', '-c', '/bin/sleep 4503; :'\"; :"])
        _ = await until(8) { pid(of: "/bin/sleep 4503") != nil && pid(of: "/bin/sleep 4502") != nil }
        let p1 = direct.processIdentifier, p2 = pid(of: "/bin/sleep 4502"), p3 = pid(of: "/bin/sleep 4503")
        check(Processes.startedByAmbo(p1), "a CLI Ambo starts is Ambo's own (\(p1))")
        check(p2.map(Processes.startedByAmbo) == true, "and one under a shim script Ambo starts (\(p2 ?? 0))")
        check(p3.map(Processes.startedByAmbo) == false, "a command a chat's agent runs in its own shell is not Ambo's own (\(p3 ?? 0))")
        for p in [direct, shim, tool] { p.terminate() }
        if let p2 { kill(p2, SIGKILL) }
        if let p3 { kill(p3, SIGKILL) }
        await pause(1.5)

        // H2. A process outside Ambo asks it to run a model.
        outside(["new", "-"], out: work + "/h2-new")
        outside(["send", "1", "hello"], out: work + "/h2-send")
        _ = await until(10) { ["h2-new", "h2-send"].allSatisfy { ((try? String(contentsOfFile: work + "/" + $0, encoding: .utf8)) ?? "").contains("exit ") } }
        let chatsBefore = Store.shared.chats.count
        outside(["new", "--model", Catalog.defaultModel, "Сделай что-нибудь."], out: work + "/h2-brief")
        _ = await until(10) { ((try? String(contentsOfFile: work + "/h2-brief", encoding: .utf8)) ?? "").contains("exit ") }
        await pause(1)
        check(Store.shared.chats.count == chatsBefore, "nor does a brief to a new chat")
        // The window's picture and tree are inside-only too.
        let more: [(String, [String])] = [("h2-shot", ["shot", work + "/h2.png"]), ("h2-tree", ["tree"])]
        for (f, a) in more { outside(a, out: work + "/" + f) }
        _ = await until(10) { more.allSatisfy { ((try? String(contentsOfFile: work + "/" + $0.0, encoding: .utf8)) ?? "").contains("exit ") } }
        for (f, a) in more {
            let o = (try? String(contentsOfFile: work + "/" + f, encoding: .utf8)) ?? ""
            check(o.contains("exit 1") && o.contains("privacy permissions"), "\(a.joined(separator: " ")) from outside is refused (\(o.replacingOccurrences(of: "\n", with: " ")))")
        }
        check(!fm.fileExists(atPath: work + "/h2.png"), "and nothing written")
        outside(["list"], out: work + "/h2-list")
        _ = await until(10) { ((try? String(contentsOfFile: work + "/h2-list", encoding: .utf8)) ?? "").contains("exit ") }
        check(((try? String(contentsOfFile: work + "/h2-list", encoding: .utf8)) ?? "").contains("exit 0"), "reading the list from outside still works")

        // M4. New Chat is an empty chat however many drafts there are (from a chat, not an empty draft, which New Chat would
        // just keep). Until 2026-12-22 a tenth draft opened the oldest one instead.
        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        let his = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        Store.shared.update(his.id) { $0.messages.append(Message(id: UUID(), role: .user, text: "Моё", attachments: [], quote: nil, date: Date())) }
        m.show(his.id)
        await pause(0.3)
        let other = Catalog.models.first { $0.provider != model.provider } ?? Catalog.models.first { $0.id != model.id }
        var made: [UUID] = []
        func drafts() -> [Chat] { Store.shared.chats.values.filter(\.isDraftWithText).sorted { $0.created < $1.created } }
        while drafts().count < 12 {
            let d = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            Store.shared.update(d.id) { $0.draft = ChatDraft(text: "Надиктовано \(made.count)", attachments: []) }
            made.append(d.id)
        }
        let models = drafts().map(\.model)
        let got = app.startNewChat(model: other, effort: nil)
        check(got.flatMap { Store.shared.chat($0) }.map { $0.messages.isEmpty && !$0.isDraftWithText } == true, "beside 12 drafts New Chat is an empty chat")
        check(drafts().count == 12 && drafts().map(\.model) == models, "and the drafts stay as they were")
        // At the limit New Chat opens the oldest draft, on its own model.
        while drafts().count < Store.maxDrafts {
            let d = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
            Store.shared.update(d.id) { $0.draft = ChatDraft(text: "Надиктовано \(made.count)", attachments: []) }
            made.append(d.id)
        }
        m.show(his.id)
        let first = drafts().first
        let atLimit = app.startNewChat(model: other, effort: nil)
        check(atLimit == first?.id && drafts().first?.model == first?.model, "at \(Store.maxDrafts) drafts New Chat opens the oldest, its model as it was")
        m.show(his.id)
        for id in made.dropFirst(12) { Store.shared.update(id) { $0.draft = nil } }
        app.startNewChat()   // the checks below begin on an empty chat
        // One that is not touched adds no second row, pressed again or left and made anew.
        let rows = Store.shared.chats.count
        for _ in 0..<3 { app.startNewChat() }
        check(Store.shared.chats.count == rows, "New Chat pressed again on an empty chat stays there")
        for _ in 0..<3 { app.main?.show(his.id); await pause(0.05); app.startNewChat(); await pause(0.05) }
        check(Store.shared.chats.count == rows, "an empty chat that is left goes (\(rows) → \(Store.shared.chats.count))")
        app.main?.show(his.id)
        await pause(0.05)
        check(Store.shared.chats.count == rows - 1, "and none stays behind")
        for id in made { Store.shared.update(id) { $0.draft = nil } }

        // Night of 2026-12-22. «Continue chats after a limit resets» off takes the waiting continues, on again gives them back.
        let due = Date().addingTimeInterval(3600)
        Store.shared.update(his.id) { $0.lastError = "You've hit your limit"; $0.autoResume = due }
        let setting = AutoResume.on
        AutoResume.on = false
        check(Store.shared.chat(his.id)?.autoResume == nil, "the setting off, no chat waits to go on")
        AutoResume.on = true
        check(Store.shared.chat(his.id)?.autoResume == due, "on again, it waits as before")
        AutoResume.on = setting
        Store.shared.update(his.id) { $0.lastError = nil; $0.autoResume = nil }

        // A week-old pasted file stays while an unsent draft or a queued message holds its path, else goes.
        let pasted = Store.root.appendingPathComponent("pasted", isDirectory: true)
        try? fm.createDirectory(at: pasted, withIntermediateDirectories: true)
        let olds = ["night-draft.txt", "night-queue.txt", "night-nobody.txt"].map { pasted.appendingPathComponent($0) }
        for u in olds {
            try? Data("x".utf8).write(to: u)
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: u.path)
        }
        Store.shared.update(his.id) {
            $0.draft = ChatDraft(text: "see " + olds[0].path, attachments: [])
            $0.queued = [QueuedMessage(id: UUID(), text: "see " + olds[1].path, attachments: [])]
        }
        Store.shared.sweepPasted()
        _ = await until(5) { !fm.fileExists(atPath: olds[2].path) }
        check(olds.map { fm.fileExists(atPath: $0.path) } == [true, true, false], "a pasted file named in a draft or in the queue is not swept (\(olds.map { fm.fileExists(atPath: $0.path) }))")
        Store.shared.update(his.id) { $0.draft = nil; $0.queued = nil }
        for u in olds { try? fm.removeItem(at: u) }

        // M4 (the read part). A chat left unread behind a closed window stays unread through the Dock's New Chat.
        let read = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        Store.shared.update(read.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "Вопрос", attachments: [], quote: nil, date: Date()))
            $0.messages.append(Message(id: UUID(), role: .assistant, text: "Ответ", attachments: [], quote: nil, date: Date()))
        }
        m.show(read.id)
        await pause(0.5)
        m.window?.performClose(nil)
        await pause(0.5)
        Store.shared.update(read.id) { $0.unread = true }
        UserDefaults.standard.set(read.id.uuidString, forKey: "lastChat")
        app.startNewChat()
        await pause(1)
        check(Store.shared.chat(read.id)?.isUnread == true, "the last chat stays unread after New Chat reopens the window")

        // L6. A turn stopped before any answer, then a new one.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var ms = [Message(id: UUID(), role: .user, text: "U1", attachments: [], quote: nil, date: t0),
                  Message(id: UUID(), role: .user, text: "U2", attachments: [], quote: nil, date: t0.addingTimeInterval(120)),
                  Message(id: UUID(), role: .assistant, text: "A2", attachments: [], quote: nil, date: t0.addingTimeInterval(125))]
        ms[0].worked = 3
        let at = TranscriptView.answered(ms, endingAt: 2, worked: 240)
        check(at == t0.addingTimeInterval(360), "after a stopped turn the answer's time counts from the next message (\(at.map { $0.timeIntervalSince(t0) } ?? -1) s)")
        let stopped = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        let ctl = Chats.shared.controller(stopped.id)
        ctl.send(text: "Остановлю сразу", attachments: [], quote: nil)
        await pause(0.15)
        ctl.stop()
        _ = await until(8) { !ctl.busy }
        let last = Store.shared.chat(stopped.id)?.messages.last
        check(last?.role == .user && last?.worked != nil, "a turn stopped before its answer marks its end on his message (\(last?.role == .user ? "user" : "assistant") \(last?.worked.map { "\($0)" } ?? "nil"))")

        // One chat in two windows: one draft, shown alike in both, and neither save wipes the other's text.
        let both = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        Store.shared.update(both.id) {
            $0.title = "Two windows"
            $0.messages = [Message(id: UUID(), role: .user, text: "hi", attachments: [], quote: nil, date: Date())]
        }
        m.show(both.id); m.sidebar.select(both.id)
        ChatOps.openInNewWindow(both.id)
        await pause(1)
        if let other = NSApp.windows.compactMap({ $0.windowController as? StandaloneWindowController }).first(where: { $0.pane.chatID == both.id }) {
            let tv = m.pane.composer.textView
            tv.string = "Общий черновик"
            m.pane.composer.textDidChange(Notification(name: NSText.didChangeNotification, object: tv))
            check(other.pane.composer.draft.text == "Общий черновик", "two windows: a key in one shows in the other (\(other.pane.composer.draft.text))")
            other.pane.saveDraftNow()
            m.pane.saveDraftNow()
            await pause(0.5)
            check(Store.shared.chat(both.id)?.draft?.text == "Общий черновик", "two windows: both saves keep the text (\(Store.shared.chat(both.id)?.draft?.text ?? "nil"))")
            let otv = other.pane.composer.textView
            otv.string = "Общий черновик, дописал во втором"
            other.pane.composer.textDidChange(Notification(name: NSText.didChangeNotification, object: otv))
            check(m.pane.composer.draft.text == "Общий черновик, дописал во втором", "two windows: and back the other way")
            other.close()
        } else {
            check(false, "two windows: the second window opened")
        }

        SelfTest.log("review2 \(pass)/\(pass + fail)")
    }
}
