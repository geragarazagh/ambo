import AppKit

// Checks for the fixes of the feed: the feed
// does not pull a reader who scrolls up back to the bottom, code blocks copy from everywhere, selection is the
// system's (word, paragraph, drag), quotes in the user's pill.
extension Harness {
    func pump(_ window: NSWindow, _ view: TranscriptView, _ seconds: Double = 0.05) {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutSubtreeIfNeeded()
    }

    func wheel(_ view: TranscriptView, up: Bool, points: Int32) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: up ? points : -points,
                               wheel2: 0, wheel3: 0), let event = NSEvent(cgEvent: cg) else { return }
        view.debugScrollView.scrollWheel(with: event)
        // The wheel's scroll may be animated: wait until the clip stands still.
        let clip = view.debugScrollView.contentView
        var last = CGFloat.nan
        for _ in 0..<60 where last != clip.bounds.minY {
            last = clip.bounds.minY
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    /// Item 4: during a turn, a move up of a few points stays where the reader put it while text streams in; a move
    /// back down to the bottom follows again.
    func checkReaderScrollUp() {
        func expect(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        let (window, view) = makeWindow(width: 900, height: 600, dark: false)
        view.load([msg(.user, "привет"), msg(.assistant, longAnswer)])
        settle(window, view)
        view.append(user: msg(.user, "Ещё"))
        view.setStatus("Working 0:01", running: true)
        view.beginAssistant()
        view.appendAssistant("Первая строка ответа.\n\n")
        pump(window, view)
        let clip = view.debugScrollView.contentView
        let bottom = clip.bounds.minY
        for (label, points) in [("6 pt", Int32(6)), ("40 pt", Int32(40))] {
            wheel(view, up: true, points: points)
            // Offscreen the wheel may not move the clip itself: the reader's move is made by hand, as a gesture would.
            if clip.bounds.minY > bottom - CGFloat(points) + 1 { scroll(view, to: bottom - CGFloat(points)) }
            let readerY = clip.bounds.minY
            for i in 1...8 { view.appendAssistant("Строка \(i) \(label): ещё немного текста, чтобы лента росла.\n\n"); pump(window, view) }
            print(String(format: "reader scroll up %@: stayed at %.0f → %.0f (document %.0f)", label, readerY,
                         clip.bounds.minY, view.debugTextView.frame.height))
            expect(abs(clip.bounds.minY - readerY) < 1, "feed pulled the reader back down after a \(label) move up during a turn")
        }
        // Down to the end without the wheel (the knob, Page Down, Space): the feed follows again too.
        let end = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.height
        scroll(view, to: end)
        for i in 1...4 { view.appendAssistant("Кноб \(i).\n\n"); pump(window, view) }
        let knobGap = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.maxY
        print(String(format: "reader back at bottom by the knob: gap %.0f, pinned %@", knobGap, view.debugPinned ? "yes" : "no"))
        expect(knobGap < 13 && view.debugPinned, "back at the bottom by the knob, the feed does not follow new text (gap \(knobGap))")
        wheel(view, up: true, points: 40)
        scroll(view, to: clip.bounds.minY - 40)
        // Back down to the bottom: the feed follows again.
        wheel(view, up: false, points: 4000)
        let maxY = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.height
        scroll(view, to: maxY)
        for i in 1...4 { view.appendAssistant("Хвост \(i).\n\n"); pump(window, view) }
        let gap = view.debugTextView.frame.height + view.debugScrollView.contentInsets.bottom - clip.bounds.maxY
        print(String(format: "reader back at bottom: gap %.0f, pinned %@", gap, view.debugPinned ? "yes" : "no"))
        expect(gap < 13 && view.debugPinned, "back at the bottom, the feed does not follow new text (gap \(gap))")
        view.endAssistant()
        view.endTurn(worked: 2)
        view.setStatus(nil, running: false)
        window.close()
    }

    /// Clicks in the text view at a point of the text container, as a real click (down, then up from the queue).
    func click(_ window: NSWindow, _ view: TranscriptView, at point: NSPoint, count: Int = 1, dragTo: NSPoint? = nil) {
        let tv = view.debugTextView
        let o = tv.textContainerOrigin
        let p = tv.convert(NSPoint(x: o.x + point.x, y: o.y + point.y), to: nil)
        let q = dragTo.map { tv.convert(NSPoint(x: o.x + $0.x, y: o.y + $0.y), to: nil) } ?? p
        func ev(_ t: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        if dragTo != nil { NSApp.postEvent(ev(.leftMouseDragged, q), atStart: false) }
        NSApp.postEvent(ev(.leftMouseUp, q), atStart: false)
        tv.mouseDown(with: ev(.leftMouseDown, p))
    }
}
