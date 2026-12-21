// AMBO_SELFTEST=roast1220: what was left of the second blind roast of the window and the core (2026-12-20), each with a
// check that failed before its fix: the × on a queued message is a step of Edit ▸ Undo; a message with an attachment
// whose file is gone is not sent; a model switch the session refused does not stay in the picker; a passing 429 in an
// Antigravity chat keeps Try Again, the plan's own notice does not; a title two chats share names neither for ambo-cli;
// the Dock brings back the main window while a chat's own window is open; a notice beside a turn hides no error, Try
// Again or a limit's actions; a held message sent again reaches the model once; a message the agent has not had says
// «Not Delivered» under it until the next message carries it. Run offscreen on a scratch AMBO_DATA_DIR with
// AMBO_STUB_PROCESS=1 (the stand-in engine has a process, as a living session).
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Roast1220 { static func run() async { SelfTest.log("roast1220 needs the real transcript") } }
#else
@MainActor enum Roast1220 {
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func idle(_ ctl: ChatController) async {
        for _ in 0..<300 where ctl.busy { await pause(0.05) }
        await pause(0.2)
    }
    private static func type(_ m: MainWindowController, _ text: String) {
        let tv = m.pane.composer.textView
        tv.string = text
        tv.didChangeText()
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Every label under a view.
    private static func labels(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(labels)
    }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, Catalog.models(of: .claude).count > 1,
              let gemini = Catalog.models(of: .gemini).first else { SelfTest.log("FAIL no window or models"); return }
        let claude = Catalog.models(of: .claude)[0], other = Catalog.models(of: .claude)[1]
        let low = Catalog.effort("low", for: claude)

        // 1. The × on a queued message, and Undo.
        let was = FollowUp.current
        FollowUp.current = .queue
        let q = Store.shared.newDraft(model: claude, effort: low)
        m.show(q.id)
        let qc = Chats.shared.controller(q.id)
        await pause(0.3)
        type(m, "LONG-TURN one")
        for _ in 0..<100 where !qc.busy { await pause(0.05) }
        type(m, "two")
        type(m, "three")
        let texts = { qc.queued.map(\.text) }
        check(qc.busy && texts() == ["two", "three"], "two messages wait in the queue", "\(qc.busy) \(texts())")
        if let first = qc.queued.first { m.pane.queue.onRemove?(first.id) }
        check(texts() == ["three"], "the × takes one off", "\(texts())")
        let um = m.window?.undoManager
        check(um?.canUndo == true && um?.undoActionName == "Remove Message", "as a step of Edit ▸ Undo", um?.undoActionName ?? "-")
        um?.undo()
        check(texts() == ["two", "three"], "Undo puts it back in its place", "\(texts())")
        um?.redo()
        check(texts() == ["three"], "Redo takes it off again", "\(texts())")
        um?.undo()
        qc.clearQueue()
        qc.stop()
        await idle(qc)
        FollowUp.current = was

        // 2. An attachment whose file is gone.
        let gone = NSTemporaryDirectory() + "roast1220-\(UUID().uuidString).txt"
        try? "here".write(toFile: gone, atomically: true, encoding: .utf8)
        let a = Store.shared.newDraft(model: claude, effort: low)
        m.show(a.id)
        let ac = Chats.shared.controller(a.id)
        await pause(0.3)
        m.pane.composer.draft = ComposerDraft(text: "Read this file.", attachments: [gone], quote: nil)
        try? FileManager.default.removeItem(atPath: gone)
        m.pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await pause(0.3)
        check(ac.chat?.messages.isEmpty == true && !ac.busy, "a message whose file is gone is not sent", "\(ac.chat?.messages.count ?? -1)")
        check(m.pane.composer.draft.text == "Read this file." && m.pane.composer.draft.attachments == [gone], "and stays in the composer",
              "\(m.pane.composer.draft.text) \(m.pane.composer.draft.attachments)")
        let sheet = m.window?.attachedSheet
        let words = sheet?.contentView.map(labels)?.joined(separator: " | ") ?? ""
        check(words.contains((gone as NSString).lastPathComponent), "and a sheet says which file is gone", words)
        if let sheet { m.window?.endSheet(sheet) }
        await pause(0.3)
        try? "here".write(toFile: gone, atomically: true, encoding: .utf8)
        m.pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await pause(0.3)
        check(ac.chat?.messages.first?.attachments == [gone], "with the file back it goes", "\(ac.chat?.messages.first?.attachments ?? [])")
        await idle(ac)
        try? FileManager.default.removeItem(atPath: gone)

        // 3. A refused model switch. The session lives after the turn above.
        check(ac.chat?.model == claude.id, "the chat's model before the switch", ac.chat?.model ?? "-")
        FakeEngine.refusesSwitch = true
        ac.setModel(other.id)
        await pause(0.2)
        check(ac.chat?.model == claude.id && ac.chat?.effort == low, "a refused switch does not stay in the picker", "\(ac.chat?.model ?? "-") \(ac.chat?.effort ?? "-")")
        check(ac.notice?.contains("failed") == true && ac.statusLine?.contains("failed") == true, "and is told",
              "\(ac.notice ?? "-") \(ac.statusLine ?? "-")")
        // A notice beside the turn: no failed turn, so no Try Again that would send «Continue» for nothing.
        check(ac.statusActions.isEmpty, "a refused switch offers no Try Again", "\(ac.statusActions.map(\.title))")
        FakeEngine.refusesSwitch = false
        ac.setModel(other.id)
        await pause(0.2)
        check(ac.chat?.model == other.id, "a switch that is taken stays", ac.chat?.model ?? "-")

        // 4. A passing 429 in an Antigravity chat keeps Try Again; the plan's own notice has none.
        let g = Store.shared.newDraft(model: gemini, effort: "")
        m.show(g.id)
        let gc = Chats.shared.controller(g.id)
        // The test copy reads the real plan: with its 5-hour window spent a 429 is a pause, and the check failed (2026-12-20).
        UsageLimits.of(.gemini).clear()
        FakeEngine.failText = "429 RESOURCE_EXHAUSTED: rate limit exceeded, try again"
        gc.send(text: "FAIL-TURN please", attachments: [], quote: nil)
        await idle(gc)
        check(gc.statusActions.map(\.title) == ["Try Again"], "a passing 429 keeps Try Again", "\(gc.statusActions.map(\.title)) \(gc.lastError ?? "-")")
        // A notice beside it (a switch refused) leaves the error and its Try Again (or, with the plan spent, its pause
        // and Turn Off) where they were (2026-12-21).
        let failedLine = gc.statusLine, failedActions = gc.statusActions.map(\.title)
        FakeEngine.refusesSwitch = true
        gc.setEffort(gemini.efforts.first ?? "")
        await pause(0.2)
        FakeEngine.refusesSwitch = false
        check(gc.notice != nil && !failedActions.isEmpty && gc.statusActions.map(\.title) == failedActions
              && gc.statusLine == failedLine && failedLine?.contains("429") == true,
              "a notice after a failed turn hides neither its error nor its actions",
              "\(gc.notice ?? "-") \(gc.statusActions.map(\.title)) \(gc.statusLine ?? "-")")
        FakeEngine.failText = "You've hit your weekly limit"
        ac.send(text: "FAIL-TURN please", attachments: [], quote: nil)
        await idle(ac)
        check(!ac.statusActions.map(\.title).contains("Try Again"), "the plan's own notice has no Try Again", "\(ac.statusActions.map(\.title))")
        FakeEngine.failText = nil
        let limitLine = ac.statusLine, limitActions = ac.statusActions.map(\.title)
        FakeEngine.refusesSwitch = true
        ac.setEffort(claude.efforts.last ?? low)
        await pause(0.2)
        FakeEngine.refusesSwitch = false
        check(ac.statusLine == limitLine && ac.statusActions.map(\.title) == limitActions, "a notice leaves a limit's line and its actions",
              "\(ac.statusLine ?? "-") \(ac.statusActions.map(\.title))")

        // 4b. A held message sent again alone (Try Again after a Stop while its CLI was being replaced) reaches the model
        // once: on an engine that says nothing back it stayed unseen and went again in front of the next message.
        let h = Store.shared.newDraft(model: claude, effort: low)
        let held = Message(id: UUID(), role: .user, text: "HELD-ONCE please", attachments: [], quote: nil, date: Date())
        Store.shared.update(h.id) {
            $0.messages.append(held)
            $0.title = "Held"
            $0.undelivered = true
            $0.unseen = [held.id]
            $0.lastError = "Stopped."
        }
        let hc = Chats.shared.controller(h.id)
        check(hc.statusActions.map(\.title) == ["Try Again"], "a held message stopped offers Try Again", "\(hc.statusActions.map(\.title))")
        hc.statusAction(0)
        await idle(hc)
        hc.send(text: "AFTER-HELD please", attachments: [], quote: nil)
        await idle(hc)
        let heldSent = FakeEngine.received.filter { $0.prompt.contains("HELD-ONCE") }.count
        check(heldSent == 1 && hc.chat?.unseen == nil, "a held message sent again reaches the model once",
              "\(heldSent) times, unseen \(hc.chat?.unseen?.count ?? 0)")

        // 4c. A message the agent has not had says «Not Delivered» under it once nothing could still take it, and the next
        // message, which carries it, takes the mark away (2026-12-22). A steer the CLI lets go at a Stop, as Codex and
        // Antigravity say (EngineEvent.dropped).
        let wasFollow = FollowUp.current
        FollowUp.current = .steer
        let nd = Store.shared.newDraft(model: claude, effort: low)
        m.show(nd.id)
        let ndc = Chats.shared.controller(nd.id)
        await pause(0.3)
        let shown = { m.pane.transcript.debugTextView.string }
        let marks = { shown().components(separatedBy: MarkdownRenderer.notDeliveredWords).count - 1 }
        type(m, "LONG-TURN first")
        for _ in 0..<100 where !ndc.busy { await pause(0.05) }
        type(m, "NOT-READ second")
        await pause(0.3)
        check(ndc.busy && marks() == 0 && ndc.notDelivered.isEmpty, "no «Not Delivered» while a message is on its way",
              "\(ndc.busy) \(marks())")
        FakeEngine.all.last?.emit(.dropped(1))
        await pause(0.2)
        check(marks() == 0, "nor while the turn that could take it runs", "\(marks())")
        ndc.stop()
        await idle(ndc)
        let second = ndc.chat?.messages.last { $0.role == .user }
        let at = (shown() as NSString).range(of: "NOT-READ second"), mark = (shown() as NSString).range(of: MarkdownRenderer.notDeliveredWords)
        check(marks() == 1 && second.map { ndc.notDelivered == [$0.id] } == true && mark.location > at.location,
              "after the Stop the message the agent did not have says «Not Delivered» under it", "\(marks()) \(ndc.notDelivered.count)")
        let copied = m.pane.transcript.copyText(in: [NSRange(location: 0, length: (shown() as NSString).length)])
        check(!copied.contains(MarkdownRenderer.notDeliveredWords), "Copy leaves the mark out", copied)
        // The chat opened again draws it from the chat itself.
        m.show(h.id)
        await pause(0.3)
        m.show(nd.id)
        await pause(0.3)
        check(marks() == 1, "the chat opened again still says it", "\(marks())")
        type(m, "third")
        await pause(0.1)
        check(marks() == 0, "the next message takes the mark away at once", "\(marks())")
        await idle(ndc)
        let carried = FakeEngine.received.last?.prompt ?? ""
        check(marks() == 0 && ndc.chat?.unseen == nil && carried.contains("NOT-READ second") && carried.contains("third"),
              "and carries the message to the agent; no mark comes back", "\(marks()) \(carried)")
        FollowUp.current = wasFollow

        // 5. A title two chats share names neither for the command line (2026-12-21).
        let t1 = Store.shared.newDraft(model: claude, effort: low), t2 = Store.shared.newDraft(model: claude, effort: low)
        for id in [t1.id, t2.id] { Store.shared.update(id) { $0.title = "Twin title" } }
        var twin = "found"
        if case .failure(let e) = CLIState.live.find("twin title") { twin = e.message }
        check(twin.contains("2 chats"), "a title two chats share is refused, not taken for the first", twin)
        Store.shared.update(t2.id) { $0.title = "Twin title, the other" }
        if case .success(let c) = CLIState.live.find("Twin title") { twin = c.id == t1.id ? "one" : "wrong" } else { twin = "none" }
        check(twin == "one", "a title one chat has still finds it", twin)

        // 6. The main window closed while a chat's own window stays: a Dock click brings it back.
        if let app = NSApp.delegate as? AppDelegate, let mw = m.window {
            mw.performClose(nil)
            app.openStandalone(t1.id)
            app.openStandalone(t1.id)
            await pause(0.3)
            check(app.standaloneChats == [t1.id], "a chat asked for its own window twice has one", "\(app.standaloneChats.count)")
            _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
            await pause(0.3)
            check(mw.isVisible, "a Dock click brings the closed main window back beside a chat's own window")
        }
    }
}
#endif
