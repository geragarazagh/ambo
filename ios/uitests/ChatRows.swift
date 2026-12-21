// A chat's row in the list, for every test class: found wherever it stands and brought where a finger reaches it.
//
// Why one place (2026-12-15): the list is lazy, a row is in the tree only near the screen, and a row at the foot stands
// under the bottom bar, where a tap lands on the search field. A test that looked a row up without scrolling passed
// only while the row stood among the first six: the chats a run makes itself («Helpers chat», «Fake chat about
// testing») push the seeded ones («Long chat», «Scratch chat») down, and nine tests of AmboUITests failed on an
// unchanged main, differently on each screen height. The scroll had been patched into ReviewTests, Review2Tests and
// one test here, each a copy; this is the one helper they all call.
import XCTest

extension XCUIApplication {
    /// The row as the list holds it now: there only while it stands near the screen. For «is not listed» checks and
    /// for a row just acted on; anything a finger does to a row goes through `showChatRow`.
    func chatRow(_ title: String) -> XCUIElement { cells.containing(.any, identifier: "chat-" + title).firstMatch }

    /// The row found and brought into reach: waited for (it may come from the Mac a moment later), scrolled to if it
    /// stands under a bar, and looked for from the list's top down if the list has not made it. Fails the test if the
    /// list has no such row by `timeout`.
    @discardableResult
    func showChatRow(_ title: String, timeout: TimeInterval = 15,
                     file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        showInChatList(chatRow(title), "row \(title)", timeout: timeout, file: file, line: line)
    }

    /// The same for anything that stands in a row (Edit Pins' pin button: entering that mode puts the list back at
    /// its top, so the row scrolled to a moment ago is out of the tree again).
    @discardableResult
    func showInChatList(_ e: XCUIElement, _ what: String, timeout: TimeInterval = 15,
                        file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let end = Date().addingTimeInterval(timeout)
        var first = true
        while true {
            // 3 s for a row on its way from the Mac before the list is searched for it.
            if e.waitForExistence(timeout: first ? 3 : 1), bringIntoReach(e) { return e }
            first = false
            if !e.exists {
                chatListTop()
                var mark = listMark()
                for _ in 0..<40 where !e.exists {
                    dragList(by: pageStep)
                    let now = listMark()
                    if now == mark { break }   // the list's end
                    mark = now
                }
                if e.exists, bringIntoReach(e) { return e }
                if !e.exists { chatListTop() }
            }
            if Date() > end {
                XCTFail(what, file: file, line: line)
                return e
            }
        }
    }

    /// The list at its very top (the «Pinned» header stands there: a row pinned from lower down jumps up to it).
    func chatListTop() {
        var mark = listMark()
        for _ in 0..<40 {
            dragList(by: -pageStep)
            let now = listMark()
            if now == mark { return }
            mark = now
        }
    }

    // MARK: the moves

    private var pageStep: CGFloat { windows.firstMatch.frame.height * 0.4 }

    /// The part of the list's height a finger reaches: under the navigation bar, over the bottom bar (search and
    /// compose; the bulk actions in Select Chats).
    private var reach: ClosedRange<CGFloat> {
        let w = windows.firstMatch.frame
        return (w.minY + 110)...(w.maxY - 120)
    }

    /// A row (or a button in one) that is in the tree, moved until all of it stands in reach and takes a touch.
    private func bringIntoReach(_ row: XCUIElement) -> Bool {
        var dragged: CGRect?
        for _ in 0..<10 {
            guard row.exists else { return false }
            let f = row.frame, r = reach
            if f.isEmpty || !f.minY.isFinite { return false }
            let low = f.maxY > r.upperBound, high = f.minY < r.lowerBound
            if low || high {
                // A drag that moved nothing: the list is at its end (its last row rests on the bar, lower than the
                // reach asks; «Pill chat», the oldest, 2026-12-15) or at its top. Where it rests is where a finger
                // finds it.
                if let d = dragged, abs(d.minY - f.minY) < 1 { return row.isHittable }
                dragged = f
                dragList(by: low ? f.maxY - r.upperBound + 30 : f.minY - r.lowerBound - 30)
            }
            else if row.isHittable { return true }
            else { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }   // a menu or a sheet still leaving
        }
        return false
    }

    /// The list moved by `dy` points (positive: the rows below come up). The finger holds at the end, so nothing
    /// glides after it and the next tap lands on the row it was aimed at (a swipe's glide once opened the chat below).
    private func dragList(by dy: CGFloat) {
        let w = windows.firstMatch.frame
        // Never shorter than 60 points: a shorter drag is a tap, and a tap opens a chat.
        let d = dy > 0 ? min(max(dy, 60), pageStep) : max(min(dy, -60), -pageStep)
        // On the list itself: on an iPad the window's middle is the open chat.
        let x = cells.firstMatch.exists ? cells.firstMatch.frame.midX : w.midX
        let from = coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x, dy: w.minY + w.height * (d > 0 ? 0.7 : 0.3)))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -d)),
                   withVelocity: .default, thenHoldForDuration: 0.3)
    }

    /// What the list shows now, to tell a drag that moved it from one at its end: the rows in the tree and where the
    /// first one stands.
    private func listMark() -> String {
        let rows = descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'chat-'"))
            .allElementsBoundByIndex
        return rows.map(\.identifier).joined(separator: "|") + "@\(Int(rows.first?.frame.minY ?? 0))"
    }
}
