// AMBO_SELFTEST=jump1215: the jump-to-bottom button on the Mac, clicked as a user clicks it
// (until now only the unanimated road was checked). A long chat (Tests/jump-harness/run seeds «Jump
// chat»), read back by a screen, by ten, and from the very top: the button shows, a click on it glides to the very end
// and the button goes; then new text follows the user there.
import AppKit

#if STUB_TRANSCRIPT
@MainActor enum Jump1215 { static func run() async { SelfTest.log("jump1215 needs the real transcript") } }
#else
@MainActor enum Jump1215 {
    private static var fails = 0
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func check(_ name: String, _ ok: Bool, _ got: String = "") {
        if !ok { fails += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + name + (ok ? "" : "  got: " + got))
    }

    static func run() async {
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window else { SelfTest.log("FAIL no main window"); return }
        w.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 760), display: true)
        guard let id = Store.shared.chats.values.first(where: { $0.title == "Jump chat" })?.id else { SelfTest.log("FAIL «Jump chat» missing"); return }
        m.open(id)
        await pause(1.5)
        let t = m.pane.transcript, b = m.pane.jump
        check("opened at the end: no button", !b.shown && t.distanceFromBottom < 2, "shown \(b.shown), \(Int(t.distanceFromBottom)) pt")
        for (name, back) in [("a screen", 1.0), ("ten screens", 10.0), ("the very top", 1e6)] {
            let screen = t.enclosingScrollView?.contentView.bounds.height ?? 600
            var left = back * screen
            while left > 0 { let step = min(left, 400); t.debugReadBack(step); left -= step; await pause(0.02); if t.debugAtTop { break } }
            await pause(0.8)
            check("\(name) back: the button shows", b.shown && !b.isHidden && b.alphaValue > 0.9, "shown \(b.shown) hidden \(b.isHidden) alpha \(b.alphaValue)")
            // What a click at the button's centre lands on: the window's own hit test, as a real mouse-down finds it.
            let centre = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
            let hit = w.contentView?.superview?.hitTest(w.contentView!.superview!.convert(centre, from: nil))
            var v = hit; while let x = v, x !== b { v = x.superview }
            check("\(name) back: a click at its centre reaches the button", v === b, hit.map { "\(type(of: $0))" } ?? "nothing")
            // And a real mouse-down and mouse-up there, through the window.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: centre, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    w.sendEvent(e)
                }
            }
            await pause(1.2)
            check("\(name) back: a click glides to the very end", t.distanceFromBottom < 2, "\(Int(t.distanceFromBottom)) pt from the end")
            check("\(name) back: the button goes", !b.shown, "shown \(b.shown)")
        }
        // Sent while reading back, as the user does while the model works (the message waits in the queue, not yet in the
        // transcript): to the end, and the answer followed as it comes.
        let screen = t.enclosingScrollView?.contentView.bounds.height ?? 600
        let ctl = Chats.shared.controller(id)
        ctl.send(text: "LIST-ANSWER working", attachments: [], quote: nil)
        await pause(1.5)
        for _ in 0..<5 { t.debugReadBack(screen); await pause(0.02) }
        await pause(0.6)
        check("read back before sending: the button shows", b.shown)
        m.pane.composer.onSend?("LIST-ANSWER follow me", [], nil)
        await pause(1.2)
        check("sent while it works and he reads back: at the end", t.distanceFromBottom < 2, "\(Int(t.distanceFromBottom)) pt")
        var waited = 0.0
        while ctl.busy, waited < 60 { await pause(0.5); waited += 0.5
            if t.distanceFromBottom > 2 { break } }
        check("the answer followed to its end", t.distanceFromBottom < 2 && !b.shown, "\(Int(t.distanceFromBottom)) pt, button \(b.shown)")
        // A click on the button while an answer streams: at the end, and following from there.
        ctl.send(text: "LIST-ANSWER while I read", attachments: [], quote: nil)
        await pause(2)
        for _ in 0..<3 { t.debugReadBack(screen); await pause(0.02) }
        await pause(0.6)
        check("reading back mid-answer: the button shows, the view stays", b.shown && t.distanceFromBottom > screen, "\(Int(t.distanceFromBottom)) pt")
        b.performClick(nil)
        await pause(1.0)
        waited = 0
        while ctl.busy, waited < 60 { await pause(0.5); waited += 0.5
            if t.distanceFromBottom > 2 { break } }
        check("clicked mid-answer: at the end and following it", t.distanceFromBottom < 2 && !b.shown, "\(Int(t.distanceFromBottom)) pt, button \(b.shown)")
        SelfTest.log(fails == 0 ? "ALL OK" : "\(fails) FAILED")
    }
}
#endif
