// AMBO_SELFTEST=basics1212: the basics in the real app (a TEST copy off every screen, the stand-in engine,
// a data folder made by a script): the jump-to-bottom button over the feed and ⌘↓, Edit ▸ Undo and Redo for every chat
// action (pin of several from the list's menu, rename in place, delete with its
// question), chat steps beside the composer's typing, and Go to Previous / Next Chat. Logs «ok» / «FAIL» lines and
// draws pictures with TestShot into AMBO_SELFTEST_DIR. Never activates the app: the menu's actions are sent the way
// the menu sends them, to the first responder and up the chain.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Basics1212 { static func run() async { SelfTest.log("basics1212 needs the real transcript") } }
#else
@MainActor enum Basics1212 {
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

    /// Edit ▸ Undo / Redo as the menu sends them: to the first responder, up the chain to whoever answers.
    private static func edit(_ w: NSWindow, _ action: String) {
        _ = w.firstResponder?.tryToPerform(Selector((action + ":")), with: nil)
    }
    /// The Edit menu's title for undo: / redo:, as the window sets it when the menu opens.
    private static func title(_ w: NSWindow, _ action: String) -> String {
        let it = NSMenuItem(title: "?", action: Selector((action + ":")), keyEquivalent: "")
        var r: NSResponder? = w.firstResponder
        while let x = r, !x.responds(to: it.action) { r = x.nextResponder }
        let enabled = (r as? NSMenuItemValidation)?.validateMenuItem(it) ?? false
        return enabled ? it.title : "(disabled) " + it.title
    }

    private static func key(_ w: NSWindow, _ chars: String, code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        w.sendEvent(e)
    }

    /// A wheel move by the reader. (A wheel NSEvent made from a CGEvent does not move an NSScrollView in a window off
    /// every screen, measured: so the transcript's hook does what TranscriptScrollView.scrollWheel does, then scrolls.)
    private static func wheel(_ t: TranscriptView, up points: Int32) { t.debugReadBack(CGFloat(points)) }

    /// AppKit closes the undo manager's automatic group when it has dispatched an event; these steps come from a task,
    /// not from events, so after each simulated action an application-defined event goes through NSApp's own loop, as
    /// the next real event would (without it typing and a chat step share one group). (Ending the group by hand,
    /// endUndoGrouping, crashed the copy a second later: not done.)
    private static func endEvent(_ w: NSWindow) {
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    static func run() async {
        guard let m = main, let w = m.window else { SelfTest.log("FAIL no main window"); return }
        w.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: true)
        guard let long = id("Long build chat"), let g = id("Groceries for Sunday"), let r = id("Router logs"),
              let ic = id("Icon ideas"), let trip = id("Old trip plan") else { SelfTest.log("FAIL test chats missing"); return }
        await jump(m, w, long)
        await undo(m, w, long: long, g: g, r: r, ic: ic, trip: trip)
        await neighbours(m, w)
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }

    // MARK: jump to the bottom

    private static func jump(_ m: MainWindowController, _ w: NSWindow, _ long: UUID) async {
        m.open(long)
        await pause(1.2)
        let t = m.pane.transcript, b = m.pane.jump
        let clip = t.debugScrollView.contentView
        check("jump: opens at the end", t.distanceFromBottom < 1, true)
        check("jump: hidden at the end", b.isHidden, true)
        shot("jump-1-at-end")

        for _ in 0..<4 { wheel(t, up: 400); await pause(0.05) }
        await pause(0.5)
        note("read back: \(Int(t.distanceFromBottom)) pt above the end")
        check("jump: shown after reading back", b.shown && !b.isHidden, true)
        check("jump: faded in", b.alphaValue, 1.0)
        check("jump: centred over the composer", abs(b.frame.midX - m.pane.composer.frame.midX) < 1, true)
        check("jump: above the composer", b.frame.minY >= m.pane.composer.frame.maxY, true)
        check("jump: accessibility label", b.accessibilityLabel() ?? "", "Scroll to Bottom")
        shot("jump-2-read-back")

        // An answer streams while the user reads back: the view stays where it is, the button stays. (The user's own message takes
        // the view to the end, as in Messages; so the user sends first and scrolls up while the answer comes.)
        t.scrollToEnd(animated: false)
        m.pane.composer.textView.string = "One more question"
        m.pane.composer.textView.didChangeText()
        m.pane.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await pause(0.3)
        for _ in 0..<4 { wheel(t, up: 400); await pause(0.05) }
        await pause(0.2)
        let y0 = clip.bounds.minY, d0 = t.distanceFromBottom
        await pause(1.5)
        check("jump: the answer's text does not move him", abs(clip.bounds.minY - y0) < 1, true)
        check("jump: still shown while text comes", b.shown, true)
        note("end was \(Int(d0)) pt below, now \(Int(t.distanceFromBottom)) pt")
        shot("jump-3-text-came-below")

        b.performClick(nil)
        await pause(0.12)
        shot("jump-4-gliding")
        note("mid-glide: \(Int(t.distanceFromBottom)) pt from the end")
        await pause(0.7)
        check("jump: click reaches the end", t.distanceFromBottom < 1, true)
        check("jump: following again", t.debugPinned, true)
        check("jump: hidden at the end again", b.shown, false)
        await pause(1.5)
        check("jump: new text followed after the jump", t.distanceFromBottom < 1, true)
        shot("jump-5-back-at-end")

        // ⌘↓ with the focus in the transcript.
        for _ in 0..<4 { wheel(t, up: 400); await pause(0.05) }
        await pause(0.4)
        check("⌘↓: away first", b.shown, true)
        w.makeFirstResponder(t.debugTextView)
        key(w, String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, [.command, .numericPad, .function])
        await pause(0.8)
        check("⌘↓: at the end", t.distanceFromBottom < 1, true)
        check("⌘↓: button hidden", b.shown, false)
        // In the composer ⌘↓ stays the text's own.
        w.makeFirstResponder(m.pane.composer.textView)
        m.pane.composer.textView.string = "line one\nline two"
        m.pane.composer.textView.setSelectedRange(NSRange(location: 0, length: 0))
        for _ in 0..<2 { wheel(t, up: 400) }
        await pause(0.4)
        let yUp = clip.bounds.minY
        key(w, String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, [.command, .numericPad, .function])
        await pause(0.5)
        check("⌘↓ in the composer: caret to the text's end", m.pane.composer.textView.selectedRange().location, 17)
        check("⌘↓ in the composer: the feed stays", abs(clip.bounds.minY - yUp) < 1, true)
        m.pane.composer.textView.string = ""
        m.pane.composer.textView.didChangeText()
        await pause(3)  // the stand-in's answer ends

        // Right-click on a message with nothing selected: Quote and Copy act on that message.
        let tv = t.debugTextView
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        for (needle, want) in [("Question 30:", "Question 30: how does step 30 of the build work?"),
                               ("Step 30 runs", "Step 30 runs the compiler over the sources.")] {
            let r = (tv.string as NSString).range(of: needle)
            guard r.location != NSNotFound, let ttv = tv as? TranscriptTextView else { note("message «\(needle)» not found"); continue }
            t.scrollToEnd(animated: false)
            tv.scrollRangeToVisible(r)
            var actual = NSRange()
            let onScreen = tv.firstRect(forCharacterRange: NSRange(location: r.location + 2, length: 1), actualRange: &actual)
            let inWindow = w.convertFromScreen(onScreen)
            let p = tv.convert(NSPoint(x: inWindow.midX, y: inWindow.midY), from: nil)
            let menu = ttv.debugMenu(at: p)
            check("message menu on «\(needle)»: items", menu.titles, ["Quote", "Copy", "Select All"])
            check("message menu on «\(needle)»: the message", menu.message.map { String($0.prefix(want.count)) }, Optional(want))
        }
        tv.setSelectedRange((tv.string as NSString).range(of: "Step 30 runs"))
        if let ttv = tv as? TranscriptTextView {
            let sel = ttv.debugMenu(at: .zero)
            check("with a selection: the selection's own menu", sel.titles == ["Quote", "Copy", "Select All"] && sel.message == nil, true)
        }
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        t.scrollToEnd(animated: false)
    }

    // MARK: undo

    private static func undo(_ m: MainWindowController, _ w: NSWindow, long: UUID, g: UUID, r: UUID, ic: UUID, trip: UUID) async {
        let sidebar = m.sidebar
        w.undoManager?.removeAllActions()
        m.open(long)
        await pause(0.5)
        w.makeFirstResponder(sidebar.table)
        check("undo: nothing to undo at first", title(w, "undo"), "(disabled) Undo")

        // Pin of several from the list's menu: one step.
        let two = NSMenuItem()
        two.representedObject = [g, ic]
        sidebar.perform(NSSelectorFromString("pinClicked:"), with: two)
        await pause(0.4)
        check("pin 2: both pinned", [g, ic].map { Store.shared.chat($0)?.pinned ?? false }, [true, true])
        check("pin 2: Edit menu", title(w, "undo"), "Undo Pin Chats")
        shot("undo-3-pinned-two")
        edit(w, "undo")
        await pause(0.4)
        check("pin 2: one undo unpins both", [g, ic].map { Store.shared.chat($0)?.pinned ?? true }, [false, false])

        // Rename in place, typed as keys and ended with Return: the rename is one step, and the field's own typing
        // leaves nothing behind it on the stack (AppKit drops a field editor's steps when its editing ends).
        sidebar.beginRename(ic)
        await pause(0.3)
        if let fe = w.firstResponder as? NSTextView {
            fe.selectAll(nil)
            for c in "Icon sketches" { key(w, String(c), code: 0); endEvent(w); await pause(0.005) }
            note("rename field: «\(fe.string)», Edit menu while typing: \(title(w, "undo"))")
        } else { note("rename: no field editor") }
        key(w, "\r", code: 36)
        endEvent(w); await pause(0.05)
        await pause(0.4)
        check("rename: done", Store.shared.chat(ic)?.title, Optional("Icon sketches"))
        check("rename: Edit menu", title(w, "undo"), "Undo Rename Chat")
        edit(w, "undo")
        endEvent(w); await pause(0.05)
        await pause(0.3)
        check("rename: undone", Store.shared.chat(ic)?.title, Optional("Icon ideas"))
        check("rename: no stale typing of the field below it", title(w, "undo").contains("Typing"), false)
        edit(w, "redo")
        endEvent(w); await pause(0.05)
        await pause(0.3)
        check("rename: redone", Store.shared.chat(ic)?.title, Optional("Icon sketches"))

        // Delete, the chat open: into Recently Deleted with no question, its file kept; undo brings it back whole and open.
        m.open(trip)
        await pause(0.4)
        let file = Store.shared.dir.appendingPathComponent(trip.uuidString.lowercased() + ".json").path
        let count = Store.shared.chat(trip)?.messages.count ?? -1
        ChatOps.delete(trip, in: w)
        await pause(0.6)
        check("delete: no question", w.attachedSheet == nil, true)
        check("delete: in Recently Deleted", Store.shared.chats[trip] == nil && Store.shared.deleted[trip] != nil, true)
        check("delete: file kept", FileManager.default.fileExists(atPath: file), true)
        check("delete: Edit menu", title(w, "undo"), "Undo Delete Chat")
        edit(w, "undo")
        await pause(0.6)
        check("delete: undo brings it back", Store.shared.chats[trip]?.messages.count, Optional(count))
        check("delete: open again", m.pane.chatID, Optional(trip))
        shot("undo-5-delete-undone")
        edit(w, "redo")
        await pause(0.6)
        check("delete: redo deletes with no question", Store.shared.chats[trip] == nil && w.attachedSheet == nil, true)
        edit(w, "undo")
        await pause(0.6)
        check("delete: undo after redo", Store.shared.chats[trip] != nil, true)

        // Beside the composer: the last thing done is undone first, wherever it was done.
        m.open(long)
        await pause(0.4)
        let tv = m.pane.composer.textView
        w.makeFirstResponder(tv)
        // Typed by insertText, each key its own event's worth: synthetic key events sent from this task into the composer
        // crashed the copy a second later in the draft timer's MainActor.assumeIsolated (twice, the Swift runtime's
        // executor check on a bad pointer), a test-only path; real keys are covered by Tests/composer-harness.
        func typeIn(_ s: String) { for c in s { tv.insertText(String(c), replacementRange: tv.selectedRange()) } }
        typeIn("draft words")
        await pause(0.2)
        note("after typing from a task: undo grouping level \(w.undoManager?.groupingLevel ?? -1)")
        endEvent(w); await pause(0.05)
        note("after an event through NSApp: undo grouping level \(w.undoManager?.groupingLevel ?? -1)")
        let pinItem = NSMenuItem()
        pinItem.representedObject = [g]
        sidebar.perform(NSSelectorFromString("pinClicked:"), with: pinItem)
        endEvent(w); await pause(0.05)
        await pause(0.4)
        check("composer: focus still in the composer", w.firstResponder === tv, true)
        check("composer: newest step is the pin", title(w, "undo"), "Undo Pin Chat")
        edit(w, "undo")
        await pause(0.3)
        check("composer: ⌘Z took the pin", Store.shared.chat(g)?.pinned, Optional(false))
        check("composer: the text untouched", tv.string, "draft words")
        check("composer: next is the typing", title(w, "undo"), "Undo Typing")
        edit(w, "undo")
        await pause(0.3)
        check("composer: then the typing", tv.string, "")
        // Typing after a chat step starts a step of its own.
        typeIn("abc")
        endEvent(w); await pause(0.05)
        sidebar.perform(NSSelectorFromString("pinClicked:"), with: pinItem)
        endEvent(w); await pause(0.05)
        await pause(0.3)
        typeIn("def")
        endEvent(w); await pause(0.05)
        await pause(0.2)
        edit(w, "undo")
        await pause(0.3)
        check("composer: typing after a pin is its own step", tv.string, "abc")
        check("composer: the pin next", title(w, "undo"), "Undo Pin Chat")
        edit(w, "undo")
        await pause(0.3)
        check("composer: pin undone, text kept", Store.shared.chat(g)?.pinned == false && tv.string == "abc", true)
        // Another chat's draft: the text's steps go, the chat steps stay.
        sidebar.perform(NSSelectorFromString("pinClicked:"), with: pinItem)
        await pause(0.3)
        m.open(r)
        await pause(0.4)
        check("draft switch: chat step kept", title(w, "undo"), "Undo Pin Chat")
        edit(w, "undo")
        await pause(0.3)
        check("draft switch: pin undone", Store.shared.chat(g)?.pinned, Optional(false))
        m.open(long)
        await pause(0.3)
        tv.string = ""
        tv.didChangeText()
    }

    // MARK: Go to Previous / Next Chat

    private static func neighbours(_ m: MainWindowController, _ w: NSWindow) async {
        let items = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        let next = items.first { $0.action == #selector(ChatActions.selectNextChat(_:)) }
        let prev = items.first { $0.action == #selector(ChatActions.selectPreviousChat(_:)) }
        check("next chat: in the Window menu", next?.title, Optional("Go to Next Chat"))
        check("previous chat: in the Window menu", prev?.title, Optional("Go to Previous Chat"))
        let chats = m.sidebar.rows.compactMap { r -> UUID? in if case .chat(let id) = r { return id }; return nil }
        guard chats.count >= 3 else { note("too few chats"); return }
        note("list: " + chats.map { Store.shared.chat($0)?.listTitle ?? "?" }.joined(separator: " | "))
        m.open(chats[1])
        await pause(0.4)
        check("open: the chat chosen", m.sidebar.selectedID, Optional(chats[1]))
        w.makeFirstResponder(m.pane.composer.textView)
        // The keys as the menu bar matches them (⌃⇥, ⌃⇧⇥), aimed at the window's controller since the copy is never active.
        func press(_ chars: String, _ mods: NSEvent.ModifierFlags, _ item: NSMenuItem?) -> Bool {
            item?.target = m
            defer { item?.target = nil }
            // A real ⌃⇥ / ⌃⇧⇥ from the keyboard's own key (48), so the characters are the system's (⇧⇥ gives U+0019).
            guard let cg = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true) else { return false }
            cg.flags = mods.contains(.shift) ? [.maskControl, .maskShift] : .maskControl
            guard let e = NSEvent(cgEvent: cg) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
        }
        check("⌃⇥ matched", press("\t", .control, next), true)
        await pause(0.4)
        check("⌃⇥ opens the next chat", m.pane.chatID, Optional(chats[2]))
        check("⌃⇥ keeps the focus in the composer", w.firstResponder === m.pane.composer.textView, true)
        check("⌃⇧⇥ matched", press("\u{19}", [.control, .shift], prev), true)
        await pause(0.4)
        check("⌃⇧⇥ opens the previous chat", m.pane.chatID, Optional(chats[1]))
        m.open(chats[0])
        await pause(0.3)
        w.makeFirstResponder(m.sidebar.table)
        m.selectPreviousChat(nil)
        await pause(0.3)
        check("previous at the top: stays", m.pane.chatID, Optional(chats[0]))
        m.selectNextChat(nil)
        await pause(0.3)
        check("next from the list: opens it", m.pane.chatID, Optional(chats[1]))
        check("next from the list: focus stays in the list", w.firstResponder === m.sidebar.table, true)
    }
}
#endif
