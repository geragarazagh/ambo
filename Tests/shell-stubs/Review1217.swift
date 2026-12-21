// AMBO_SELFTEST=review1217: the faults three blind reviews found on 2026-12-17, each with a check that failed before its fix:
// a chat whose engine cannot start ends its turn, says why, offers Choose Folder and Try Again, and Try Again sends the
// message itself; a saved session found gone gets the whole conversation; other limits are not the plan's; a reset already
// past arms nothing; titles stay with their maker; a missing working folder is not replaced by the home folder; Stop ends
// what a chat waits for; an unreadable chat file is told and kept. Run offscreen on a scratch AMBO_DATA_DIR.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Review1217 { static func run() async { SelfTest.log("review1217 needs the real transcript") } }
#else
@MainActor enum Review1217 {
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func idle(_ ctl: ChatController) async {
        for _ in 0..<300 where ctl.busy { await pause(0.05) }
        await pause(0.2)
    }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let claude = Catalog.models(of: .claude).first,
              let gemini = Catalog.models(of: .gemini).first else { SelfTest.log("FAIL no window or models"); return }
        let fm = FileManager.default
        let old = NSTemporaryDirectory() + "review1217-\(UUID().uuidString)", new = old + "-moved"
        try? fm.createDirectory(atPath: old, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: old); try? fm.removeItem(atPath: new) }

        // 1. The chat's folder is renamed.
        // For this run only (the registration domain): a run cut half-way left the test copy with a folder that was gone.
        UserDefaults.standard.register(defaults: [WorkingFolder.defaultsKey: old])
        defer { UserDefaults.standard.register(defaults: [WorkingFolder.defaultsKey: NSHomeDirectory()]) }
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c.id)
        let ctl = Chats.shared.controller(c.id)
        ctl.send(text: "The first question about zebrafinches.", attachments: [], quote: nil)
        await idle(ctl)
        check(ctl.chat?.folder == old && ctl.lastError == nil, "a turn in the chosen folder", "\(ctl.chat?.folder ?? "-") \(ctl.lastError ?? "-")")
        try? fm.moveItem(atPath: old, toPath: new)
        check(WorkingFolder.current == old, "a chosen folder that is gone is not replaced by the home folder", WorkingFolder.current)
        ctl.restartSession(); ctl.endIdleEngine()
        ctl.send(text: "The second question.", attachments: [], quote: nil)
        await pause(1)
        check(!ctl.busy && !ctl.working, "an engine that cannot start ends the turn", "busy \(ctl.busy)")
        check(ctl.lastError?.contains("does not exist") == true, "and says why", ctl.lastError ?? "-")
        check(ctl.statusActions.map(\.title) == ["Choose Folder…", "Try Again"], "Choose Folder… and Try Again", "\(ctl.statusActions.map(\.title))")
        check(ctl.chat?.turn == nil, "no mark of a running turn stays in the file")
        let before = FakeEngine.received.count
        check(ctl.moveTo(folder: new), "the chat moves to another folder")
        if let sid = ctl.chat?.sessionId { FakeEngine.unresumable.insert(sid) }
        ctl.statusAction(0)
        await idle(ctl)
        let got = FakeEngine.received.dropFirst(before).last
        check(FakeEngine.received.count == before + 1 && got?.prompt.hasSuffix("The second question.") == true, "Try Again sends the message itself", got?.prompt ?? "-")
        check(got?.cwd == new, "in the new folder", got?.cwd ?? "-")
        check(got?.prompt.contains("zebrafinches") == true && got?.fresh == true, "a session found gone gets the conversation before it", got?.prompt ?? "-")
        check(got.map { $0.prompt.components(separatedBy: "The second question.").count == 2 } == true, "and the message once", got?.prompt ?? "-")
        check(ctl.lastError == nil && ctl.chat?.undelivered == nil, "with nothing left of the failure", ctl.lastError ?? "-")
        check(ctl.chat?.messages.filter { $0.role == .user }.count == 2, "no second copy of the message in the chat")

        // 2. A chat that has begun stays with its provider.
        try? fm.moveItem(atPath: new, toPath: old)
        check(!ctl.setModel(gemini.id) && ctl.chat?.provider == .claude, "another provider's model is not taken once the chat has begun")
        ctl.moveTo(folder: old)
        UserDefaults.standard.register(defaults: [WorkingFolder.defaultsKey: NSHomeDirectory()])

        // 2b. Folder in the composer's + menu: the working folder and the recent ones, the chat's own checked; another by a choice.
        let menu = m.pane.composer.plusMenu()
        let folders = menu.items.first { $0.title == "Folder" }
        let titles = folders?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        check(folders?.isEnabled == true && titles.last == "Other…" && folders?.submenu?.items.first { $0.state == .on }?.representedObject as? String == old,
              "the + menu's Folder", "\(titles)")
        check(WorkingFolder.recent.first == old, "a folder given to a chat is remembered", "\(WorkingFolder.recent)")
        UserDefaults.standard.removeObject(forKey: WorkingFolder.recentKey)

        // 3. Limits.
        check(AutoResume.isLimit("You've hit your 5-hour limit · resets 6am (Europe/Kiev)") && AutoResume.isLimit("Weekly limit reached")
              && AutoResume.isLimit("Usage limit reached: too many requests"), "the plan's limits are told")
        for e in ["Context limit reached · /compact or /clear to continue", "API Error: 429 rate limit reached", "Output token limit hit",
                  "You've hit your org's monthly spend limit"] {
            check(!AutoResume.isLimit(e), "not the plan's: \(e)")
        }
        let now = Date()
        let stale = PlanLimits(fiveHour: LimitWindow(used: 100, resets: now.addingTimeInterval(-3600), length: 5 * 3600), week: nil)
        check(AutoResume.time(for: "You've hit your 5-hour limit", limits: stale, now: now) == nil, "a reset already past arms nothing")
        check(AutoResume.time(for: "429 RESOURCE_EXHAUSTED", provider: .gemini,
                              limits: PlanLimits(fiveHour: LimitWindow(used: 12, resets: now.addingTimeInterval(9000), length: 5 * 3600), week: nil), now: now) == nil,
              "Antigravity's passing 429 does not pause a chat for hours")
        check(AutoResume.time(for: "429 RESOURCE_EXHAUSTED", provider: .gemini,
                              limits: PlanLimits(fiveHour: LimitWindow(used: 100, resets: now.addingTimeInterval(9000), length: 5 * 3600), week: nil), now: now) != nil,
              "its used-up window does")

        // 4. Titles.
        let g = Store.shared.newDraft(model: gemini, effort: "")
        check(!ChatTitler.taken(except: g.id).contains { t in Store.shared.chats.values.contains { $0.title == t && $0.provider != .gemini } },
              "a new chat's title request names no other maker's chats")

        // 5. Stop while the chat only waits.
        let w = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        let wait = Chats.shared.controller(w.id)
        wait.send(text: "Wait for it.", attachments: [], quote: nil)
        await idle(wait)
        FakeEngine.all.last?.emit(.background([BackgroundTask(id: "b1", kind: "local_bash", title: "sleep 900", parent: nil, since: Date())]))
        check(wait.working && !wait.busy, "a background command holds the chat")
        wait.stop()
        await pause(0.3)
        check(!wait.working, "Stop ends what the chat waits for, with its process", "restart \(wait.canRestart) status \(String(describing: wait.status)) tasks \(wait.backgroundTasks.count) pid \(FakeEngine.all.last?.pid ?? -1)")
        FakeEngine.all.last?.emit(.background([]))

        // 5b. The menu bar's commands on several chats selected in the list; the «…» menu's stay the open chat's.
        let many = ["First of three", "Second of three", "Third of three"].map { t -> UUID in
            let n = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
            Store.shared.update(n.id) { $0.title = t; $0.messages = [Message(id: UUID(), role: .user, text: t, attachments: [], quote: nil, date: Date())] }
            return n.id
        }
        m.show(many[0]); m.sidebar.select(many[0]); m.sidebar.reload()
        m.sidebar.table.selectRowIndexes(IndexSet(many.compactMap { id in m.sidebar.rows.firstIndex(of: .chat(id)) }), byExtendingSelection: false)
        let bar = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Chat" }?.items.first { $0.action == #selector(ChatPane.togglePinChat(_:)) }
        check(m.sidebar.selectedChats.count == 3 && bar.map { m.pane.validateMenuItem($0) } == true && bar?.title == "Pin", "Pin in the menu bar with three selected")
        m.pane.togglePinChat(bar)
        check(many.allSatisfy { Store.shared.chat($0)?.pinned == true }, "pins the three")
        m.pane.togglePinChat(nil)
        check(many.filter { Store.shared.chat($0)?.pinned == true }.count != 0, "elsewhere it means the open chat alone")

        // 5c. What an answer links to is served to the phone by the rule of what it shows; the model's question is told.
        let dir = NSTemporaryDirectory() + "review1217-links"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? "let a = 1\n".write(toFile: dir + "/App.swift", atomically: true, encoding: .utf8)
        try? Data([0x50, 0x4b, 3, 4]).write(to: URL(fileURLWithPath: dir + "/all.zip"))
        Store.shared.update(many[1]) {
            $0.messages.append(Message(id: UUID(), role: .assistant, text: "See [App](\(dir)/App.swift:42), [again](file://\(dir)/App.swift#L3) and [all](\(dir)/all.zip), not `\(dir)/other.txt`.",
                                       attachments: [], quote: nil, date: Date()))
        }
        check(Store.shared.chat(many[1]).map { RemoteFiles.allowed($0) } == [dir + "/App.swift"], "a linked text is served, an archive is not",
              "\(Store.shared.chat(many[1]).map { RemoteFiles.allowed($0) } ?? [])")
        check(Store.shared.chat(many[1]).flatMap { $0.messages.last }.map { RemoteFiles.references($0).isEmpty } == true, "and no chip is drawn for it")
        let asked = ToolSummary.claude(id: "q", name: "AskUserQuestion", input: ["questions": [["question": "Which one?", "options": []], ["question": "And when?"]]], cwd: "/")
        check(asked.detail == "Which one? And when?", "the agent's questions are in its step", asked.detail)

        // 5d. A quote waiting in the composer is kept on disk with the text.
        Chats.shared.controller(many[2]).saveDraft(ComposerDraft(text: "and this?", attachments: [], quote: "the passage"))
        check(Store.shared.chat(many[2])?.draft?.quote == "the passage", "an unsent quote is kept")

        // 6. An unreadable file (made before launch by the runner) is kept and known.
        if ProcessInfo.processInfo.environment["REVIEW1217_BROKEN"] != nil {
            check(Store.shared.unreadable.map(\.lastPathComponent) == ["broken.json"], "an unreadable chat file is known", "\(Store.shared.unreadable)")
            check(fm.fileExists(atPath: Store.root.appendingPathComponent("chats/broken.json").path), "and kept")
        }
        let mode = (try? fm.attributesOfItem(atPath: Store.root.path))?[.posixPermissions] as? Int
        check(mode == 0o700, "the data folder is the person's alone", String(mode ?? 0, radix: 8))
    }
}
#endif
