// AMBO_SELFTEST=caret1216: a click on the composer's empty last line puts the caret there and leaves it there (macOS
// 27.2's gesture-driven selection put it one line up: ComposerText.swift, mouseDown). The click goes through the event
// queue, as a real one does: calling mouseDown(with:) by hand never showed the fault. A window beyond the screens is not
// key and gets no such click, so there (Tests/check-all) only the cause is checked; run it on a test machine's screen for the click.
import AppKit

@MainActor enum Caret1216 {
    static func run() async {
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window, let t = w.contentView.flatMap(find) else {
            SelfTest.log("FAIL no composer"); return
        }
        let sel = #selector(NSResponder.mouseDown(with:))
        let own = class_getInstanceMethod(ComposerTextView.self, sel) != class_getInstanceMethod(NSTextView.self, sel)
        SelfTest.log((own ? "ok   " : "FAIL ") + "the composer's clicks go through NSTextView's classic tracking")
        w.makeFirstResponder(t)
        try? await Task.sleep(for: .seconds(1))
        guard w.isKeyWindow else { SelfTest.log("the window is not key: no real clicks"); return }
        for (name, text) in [("a line and an empty one", "a\nb\n"), ("two empty ones", "a\nb\n\n"),
                             ("a long text, scrolled", (1...40).map(String.init).joined(separator: "\n") + "\n\n")] {
            t.selectAll(nil)
            t.insertText(text, replacementRange: t.selectedRange())
            t.scrollToEndOfDocument(nil)
            try? await Task.sleep(for: .milliseconds(700))      // past the double-click time
            guard let lm = t.layoutManager else { continue }
            let line = lm.extraLineFragmentRect, length = (t.string as NSString).length
            for (what, y, wanted) in [("the last line", line.midY, length), ("the line above it", line.midY - line.height, length - 1)] {
                t.setSelectedRange(NSRange(location: 0, length: 0))
                let p = t.convert(NSPoint(x: 60, y: y + t.textContainerOrigin.y), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(e, atStart: false)
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                }
                try? await Task.sleep(for: .milliseconds(600))
                let got = t.selectedRange()
                SelfTest.log((got == NSRange(location: wanted, length: 0) ? "ok   " : "FAIL ") + "\(name): a click on \(what): \(got), wanted \(wanted)")
            }
        }
        t.string = ""
    }
    private static func find(_ v: NSView) -> ComposerTextView? { (v as? ComposerTextView) ?? v.subviews.lazy.compactMap(find).first }
}
