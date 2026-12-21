// AMBO_SELFTEST=feat1212: unread chats, the Dock bounce and Follow-up behavior in the real app (a TEST copy off every
// screen, the stand-in engine, the data made by mkdata.py of basics1212). The copy is never made active (that would
// take the user's focus): Unread's test seams say whether the app counts as active and which window is key. The Dock is never
// touched: a test copy only counts the requests it would have made (Unread.bounceAsked). Logs «ok» / «FAIL» lines and
// draws pictures with TestShot into AMBO_SELFTEST_DIR.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Feat1212 { static func run() async { SelfTest.log("feat1212 needs the real transcript") } }
#else
@MainActor enum Feat1212 {
    private static var fails = 0
    private static let env = ProcessInfo.processInfo.environment
    private static var dir: String { env["AMBO_SELFTEST_DIR"] ?? NSTemporaryDirectory() }
    private static var main: MainWindowController? { (NSApp.delegate as? AppDelegate)?.main }

    private static func check(_ name: String, _ got: some Equatable, _ want: some Equatable) {
        let ok = "\(got)" == "\(want)"
        if !ok { fails += 1 }
        SelfTest.log(ok ? "ok   \(name)" : "FAIL \(name)  got: \(got)  want: \(want)")
    }
    private static func note(_ s: String) { SelfTest.log("     " + s) }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func shot(_ name: String) {
        let path = "\(dir)/\(name).png"
        if let e = TestShot.shot(to: path) { note("shot \(name) failed: \(e)") } else { note("shot \(path)") }
    }
    private static func id(_ title: String) -> UUID? { Store.shared.chats.values.first { $0.title == title }?.id }
    private static func unread(_ id: UUID) -> Bool { Store.shared.chat(id)?.isUnread ?? false }

    /// Polls until the condition holds (the Mac is loaded tonight: a generous limit, never a fixed sleep).
    private static func wait(_ seconds: Double = 30, until: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if until() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return until()
    }

    /// Sends and waits for the turn to start and end.
    private static func turn(_ id: UUID, _ text: String) async -> Bool {
        Chats.shared.controller(id).send(text: text, attachments: [], quote: nil)
        return await wait { !Chats.shared.isBusy(id) }
    }

    private static func edit(_ w: NSWindow, _ action: String) {
        _ = w.firstResponder?.tryToPerform(Selector((action + ":")), with: nil)
    }
    private static func title(_ w: NSWindow, _ action: String) -> String {
        let it = NSMenuItem(title: "?", action: Selector((action + ":")), keyEquivalent: "")
        var r: NSResponder? = w.firstResponder
        while let x = r, !x.responds(to: it.action) { r = x.nextResponder }
        let enabled = (r as? NSMenuItemValidation)?.validateMenuItem(it) ?? false
        return enabled ? it.title : "(disabled) " + it.title
    }
    /// See Basics1212.endEvent: closes the undo group as the next real event would.
    private static func endEvent() {
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    /// The file as it lies on disk, after every pending save.
    private static func onDisk(_ id: UUID) -> [String: Any] {
        Store.shared.flushAll()
        let url = Store.root.appendingPathComponent("chats/\(id.uuidString.lowercased()).json")
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    static func run() async {
        guard let m = main, let w = m.window else { SelfTest.log("FAIL no main window"); return }
        w.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: true)
        guard let g = id("Groceries for Sunday"), let r = id("Router logs"), let ic = id("Icon ideas"),
              let trip = id("Old trip plan") else { SelfTest.log("FAIL test chats missing"); return }
        let mode = env["AMBO_FEAT"] ?? "all"
        if mode == "queue2" { await relaunchCheck(); return }
        if mode == "all" || mode == "unread" { await unreadChecks(m, w, g: g, r: r, ic: ic, trip: trip) }
        if mode == "all" || mode == "queue" { await queueChecks(m, w, g: g, r: r) }
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    // MARK: unread and the Dock

    private static func unreadChecks(_ m: MainWindowController, _ w: NSWindow, g: UUID, r: UUID, ic: UUID, trip: UUID) async {
        let u = Unread.shared
        u.testActive = true
        u.testKey = w
        Unread.bounces = false
        m.open(g)
        await pause(0.5)
        check("start: nothing unread", Store.shared.chats.values.filter(\.isUnread).count, 0)

        // A turn ends in a chat not on screen: unread, kept in its file.
        check("other chat: turn ran", await turn(r, "check the WAN"), true)
        check("other chat: unread", unread(r), true)
        check("other chat: in its file", onDisk(r)["unread"] as? Bool, Optional(true))
        check("read chat: no key in its file", onDisk(g)["unread"] == nil, true)

        // A turn ends in the chat the user looks at: stays read.
        check("open chat: turn ran", await turn(g, "eggs too"), true)
        check("open chat: read", unread(g), false)

        // The app in the background: the open chat's answer is unseen too. The setting off: no bounce.
        u.testActive = false
        check("background: turn ran", await turn(g, "and bread"), true)
        check("background: open chat unread", unread(g), true)
        check("background, setting off: no bounce", u.bounceAsked, 0)

        // The setting on: one request, standing; another answer asks nothing more.
        Unread.bounces = true
        check("bounce: turn ran", await turn(ic, "a third pane?"), true)
        check("bounce: asked once", u.bounceAsked, 1)
        check("bounce: standing", u.bouncing, true)
        check("bounce: second turn ran", await turn(trip, "and June?"), true)
        check("bounce: still one request", u.bounceAsked, 1)

        // Brought forward: the bounce ends and the chat on screen is read; the rest stay unread.
        u.testActive = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await pause(0.2)
        check("active: bounce over", u.bouncing, false)
        check("active: chat on screen read", unread(g), false)
        check("active: others still unread", [r, ic, trip].map(unread), [true, true, true])

        // The row: the dot shown on an unread row only, level with the title.
        m.sidebar.reload()
        await pause(0.6)
        let rows = rowViews(m)
        if let rr = rows[r], let gr = rows[g] {
            check("row: dot on the unread row", rr.dot.isHidden, false)
            check("row: no dot on the read row", gr.dot.isHidden, true)
            check("row: dot 9 pt", rr.dot.frame.size, NSSize(width: 9, height: 9))
            check("row: dot level with the title", abs(rr.dot.frame.midY - rr.title.frame.midY) < 0.5, true)
            check("row: VoiceOver says unread", rr.accessibilityValue() as? String, Optional("Unread"))
            note("dot frame \(rr.dot.frame) in cell \(rr.frame) of row \(rr.superview?.frame ?? .zero); title at x \(rr.title.frame.minX)")
        } else { check("row views found", false, true) }
        // Selected and unread at once (marked by hand below): the picture shows both looks.
        shot("unread-1-rows")

        // Opening it reads it.
        m.open(r)
        await pause(0.4)
        check("open: read", unread(r), false)
        check("open: file has no key", onDisk(r)["unread"] == nil, true)

        // Mark as Unread on the open chat, from the Chat menu: stays unread while the user is there, also when the app comes
        // back to the front; one undo step named as Mail names it.
        w.undoManager?.removeAllActions()
        w.makeFirstResponder(m.pane.composer.textView)
        let menuTitle: String = {
            let it = NSMenuItem(title: "?", action: #selector(ChatPane.toggleReadChat(_:)), keyEquivalent: "")
            _ = m.pane.validateMenuItem(it)
            return it.title
        }()
        check("Chat menu: title on a read chat", menuTitle, "Mark as Unread")
        m.pane.toggleReadChat(nil)
        endEvent()
        await pause(0.3)
        check("mark unread: done", unread(r), true)
        u.readShown()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await pause(0.2)
        check("mark unread: kept while open", unread(r), true)
        shot("unread-2-selected-unread")
        check("mark unread: Edit menu", title(w, "undo"), "Undo Mark As Unread")
        edit(w, "undo")
        await pause(0.3)
        check("mark unread: undone", unread(r), false)
        check("mark unread: Redo named", title(w, "redo"), "Redo Mark As Unread")
        edit(w, "redo")
        await pause(0.3)
        check("mark unread: redone", unread(r), true)
        // Leaving it and coming back reads it.
        m.open(g)
        await pause(0.3)
        check("left: still unread", unread(r), true)
        m.open(r)
        await pause(0.3)
        check("back: read", unread(r), false)

        // The list's menu on several: Mark as Read for all, one step.
        let sidebar = m.sidebar
        let item = NSMenuItem()
        item.representedObject = [ic, trip]
        w.makeFirstResponder(sidebar.table)
        sidebar.perform(NSSelectorFromString("readClicked:"), with: item)
        endEvent()
        await pause(0.3)
        check("list: two marked read", [ic, trip].map(unread), [false, false])
        check("list: Edit menu", title(w, "undo"), "Undo Mark As Read")
        edit(w, "undo")
        await pause(0.3)
        check("list: undone together", [ic, trip].map(unread), [true, true])

        // Read elsewhere (the phone) with a bounce standing: when nothing is unread any more the Dock rests.
        u.testActive = false
        check("rest: turn ran", await turn(g, "butter"), true)
        check("rest: bouncing again", u.bouncing, true)
        check("rest: asked again", u.bounceAsked, 2)
        for id in [g, ic, trip] { u.readRemotely(id) }
        await pause(0.2)
        check("rest: nothing unread, bounce over", u.bouncing, false)
        // The setting turned off ends a standing request.
        check("off: turn ran", await turn(ic, "one more"), true)
        check("off: bouncing", u.bouncing, true)
        Unread.bounces = false
        check("off: bounce over", u.bouncing, false)
        u.testActive = true
        u.readRemotely(ic)
    }

    private static func rowViews(_ m: MainWindowController) -> [UUID: ChatRowView] {
        var out: [UUID: ChatRowView] = [:]
        let t = m.sidebar.table
        for i in 0..<t.numberOfRows {
            if let v = t.view(atColumn: 0, row: i, makeIfNecessary: false) as? ChatRowView, let id = v.chatID { out[id] = v }
        }
        return out
    }

    // MARK: follow-up behavior

    /// The user messages of a chat, in order.
    private static func said(_ id: UUID) -> [String] {
        Store.shared.chat(id)?.messages.filter { $0.role == .user }.map(\.text) ?? []
    }
    private static func queuedTexts(_ id: UUID) -> [String] { Store.shared.chat(id)?.queued?.map(\.text) ?? [] }

    /// As the composer sends: its text through the pane's own send path.
    private static func compose(_ m: MainWindowController, _ text: String) {
        let tv = m.pane.composer.textView
        tv.string = text
        tv.didChangeText()
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    private static func queueChecks(_ m: MainWindowController, _ w: NSWindow, g: UUID, r: UUID) async {
        // Needs AMBO_STUB_DELAY (the stand-in model silent for a moment, as a real one thinks), so a turn runs long
        // enough to send into it.
        Unread.shared.testActive = true
        Unread.shared.testKey = w
        FollowUp.current = .queue
        m.open(g)
        await pause(0.5)
        let base = said(g).count
        compose(m, "first")
        check("queue: first turn runs", await wait(10) { Chats.shared.isBusy(g) }, true)
        compose(m, "second\nwith a second line")
        compose(m, "third")
        await pause(0.2)
        check("queue: two waiting, in order", queuedTexts(g), ["second\nwith a second line", "third"])
        check("queue: not sent into the turn", Array(said(g).dropFirst(base)), ["first"])
        check("queue: composer emptied", m.pane.composer.textView.string, "")
        check("queue: kept in the file", (onDisk(g)["queued"] as? [[String: Any]])?.count, Optional(2))
        let strip = m.pane.queue
        check("queue: two pills shown", strip.isHidden ? 0 : strip.pills.count, 2)
        check("queue: a pill shows the first line", strip.pills.first?.label.stringValue, Optional("second"))
        check("queue: pills right above the composer", abs(strip.frame.minY - m.pane.composer.frame.maxY) < 0.5, true)
        check("queue: the jump button above the pills", m.pane.jump.frame.minY >= strip.frame.maxY, true)
        shot("queue-1-two-waiting")

        // Each goes as its own turn when the one before it ends.
        check("queue: second sent after the first turn",
              await wait(40) { Array(said(g).dropFirst(base)) == ["first", "second\nwith a second line"] }, true)
        check("queue: one left", queuedTexts(g), ["third"])
        check("queue: third sent after the second turn",
              await wait(40) { Array(said(g).dropFirst(base)) == ["first", "second\nwith a second line", "third"] }, true)
        check("queue: drained", await wait(40) { !Chats.shared.isBusy(g) }, true)
        check("queue: no queue key left in the file", onDisk(g)["queued"] == nil, true)
        check("queue: strip hidden", strip.isHidden, true)

        // Stop sends nothing from the queue; the user's next message goes at once, the queue after its turn.
        let b2 = said(g).count
        compose(m, "A")
        _ = await wait(10) { Chats.shared.isBusy(g) }
        compose(m, "B")
        m.pane.stopChat(nil)
        check("stop: turn ended", await wait(20) { !Chats.shared.isBusy(g) }, true)
        await pause(1.5)
        check("stop: queue kept, nothing sent", (Array(said(g).dropFirst(b2)), queuedTexts(g)) == (["A"], ["B"]), true)
        check("stop: still idle", Chats.shared.isBusy(g), false)
        compose(m, "C")
        check("after stop: his message at once", await wait(5) { Array(said(g).dropFirst(b2)) == ["A", "C"] }, true)
        check("after stop: the queue after that turn", await wait(40) { Array(said(g).dropFirst(b2)) == ["A", "C", "B"] }, true)
        _ = await wait(40) { !Chats.shared.isBusy(g) }

        // × takes a pill off; a click puts it back into the composer.
        compose(m, "D")
        _ = await wait(10) { Chats.shared.isBusy(g) }
        compose(m, "remove me")
        compose(m, "edit me")
        check("pills: two", strip.pills.count, 2)
        strip.pills.first?.remove.performClick(nil)
        check("×: removed", queuedTexts(g), ["edit me"])
        m.pane.composer.textView.string = "typed meanwhile"
        m.pane.composer.textView.didChangeText()
        _ = strip.pills.first?.accessibilityPerformPress()
        check("click: off the queue", queuedTexts(g), [String]())
        check("click: into the composer after his text", m.pane.composer.textView.string, "typed meanwhile\n\nedit me")
        check("click: strip hidden", strip.isHidden, true)
        m.pane.composer.textView.string = ""
        m.pane.composer.textView.didChangeText()
        _ = await wait(40) { !Chats.shared.isBusy(g) }

        // Steer: into the running turn at once, nothing queued.
        FollowUp.current = .steer
        let b3 = said(g).count
        compose(m, "E")
        _ = await wait(10) { Chats.shared.isBusy(g) }
        compose(m, "steer it")
        check("steer: sent at once", Array(said(g).dropFirst(b3)), ["E", "steer it"])
        check("steer: nothing queued", queuedTexts(g), [String]())
        _ = await wait(40) { !Chats.shared.isBusy(g) }

        // ambo-cli's and the phone's sends go through the same path: a send from outside the window queues too.
        FollowUp.current = .queue
        compose(m, "F")
        _ = await wait(10) { Chats.shared.isBusy(g) }
        Chats.shared.controller(g).send(text: "from the phone", attachments: [], quote: nil)
        check("outside send: queued", queuedTexts(g), ["from the phone"])
        // Left waiting for the relaunch check: stopped, so it stays.
        m.pane.stopChat(nil)
        _ = await wait(20) { !Chats.shared.isBusy(g) }
        await pause(1.0)
        check("left for relaunch", queuedTexts(g), ["from the phone"])
        shot("queue-2-left-waiting")
        Store.shared.flushAll()
    }

    /// AMBO_FEAT=queue2, launched after `queue` on the same data: the waiting message came back with the chat.
    static func relaunchCheck() async {
        guard let m = main, let g = id("Groceries for Sunday") else { SelfTest.log("FAIL no chat"); return }
        m.open(g)
        await pause(0.8)
        check("relaunch: queue read back", queuedTexts(g), ["from the phone"])
        check("relaunch: pill shown", m.pane.queue.isHidden ? 0 : m.pane.queue.pills.count, 1)
        check("relaunch: nothing sent by itself", Chats.shared.isBusy(g), false)
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }
}
#endif
