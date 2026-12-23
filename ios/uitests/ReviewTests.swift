// Faults found in a review of the iPhone app: each fault held by a check that
// failed on the build before its fix. Run through ../test-real like AmboUITests (AMBO_SHOTS=DIR keeps the pictures).
import XCTest

@MainActor
final class ReviewTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    /// A failed test leaves the screen as it was in /tmp/ambo-ios-fail, to look at.
    override func tearDown() async throws {
        if (testRun?.failureCount ?? 0) > 0 {
            let dir = URL(fileURLWithPath: "/tmp/ambo-ios-fail")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
        }
    }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] else { return }
        let tag = ProcessInfo.processInfo.environment["AMBO_SHOT_TAG"] ?? "shot"
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
    }

    private func openChat(_ title: String) { app.showChatRow(title).tap() }   // ChatRows.swift

    private func titleButton(_ title: String) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != 'newChat'", title)).firstMatch
    }

    /// A menu row by its title, or a submenu row whose value stands under it («Model, Opus»).
    private func menuItem(_ title: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: title)
        if all.count > 1, let shown = all.allElementsBoundByIndex.last(where: { $0.isHittable }) { return shown }
        let b = app.buttons[title].firstMatch
        if b.exists { return b }
        let m = app.menuItems[title].firstMatch
        if m.exists { return m }
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
    }

    /// Wholly inside the window, not under its bottom edge (a menu clipped there is scrolled to reach it).
    private func wholeOnScreen(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let f = e.frame, w = app.windows.firstMatch.frame
        return f.minY.isFinite && !f.isEmpty && f.minY >= w.minY && f.maxY <= w.maxY - 20
    }

    /// The title menu fits the screen whole: every item reached without scrolling inside the menu (Pin half
    /// visible, the rest only after a scroll that jittered).
    func testTitleMenuWhole() {
        openChat("Router schedule")
        let title = titleButton("Router schedule")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "title")
        pause(1)
        title.tap()
        XCTAssertTrue(menuItem("Usage").waitForExistence(timeout: 5), "the menu open")
        pause(1)
        shot("title-menu")
        for item in ["Model", "Effort", "Usage", "Rename", "Copy", "Mark as Unread", "Pin"] {
            XCTAssertTrue(wholeOnScreen(menuItem(item)), "\(item) whole on screen without scrolling the menu (\(menuItem(item).frame))")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
    }

    /// A chat whose frame comes after its screen is up (a phone on Wi-Fi; run with AMBO_COPY_ENV=AMBO_REMOTE_CHAT_DELAY=1)
    /// settles at its end: its last line just above the composer, never with the feed's blank past the end below it,
    /// sampled for three seconds after the chat came (an empty feed until a finger moved it).
    func testOpenSettlesAtEnd() { opensAtEnd("Varied chat", last: "End of varied answer 60.") }

    /// A chat of rows of very different heights opens at its end, drawn (a long chat opened black on an iPhone, and after a touch stood past its end with a blank band under the last line
    /// until it was pulled; «Uneven chat» in ../test-real is that chat's shape).
    func testOpenUnevenAtEnd() { opensAtEnd("Uneven chat", last: "End of uneven chat.") }

    /// The same shape five times over opens at its end, and the jump button brings the user back to it from far above:
    /// the end drawn, not a blank feed (a jump over rows the lazy stack has not measured lands where it guesses the
    /// end to be).
    func testUnevenLongEndAndJump() {
        let text = "End of uneven long chat."
        opensAtEnd("Uneven long chat", last: text)
        let jump = app.buttons["jumpToBottom"]
        for _ in 0..<5 { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "the button once scrolled away")
        jump.tap()
        pause(1.5)
        atEnd("Uneven long chat", last: text, "after the jump")
    }

    /// Opens the chat and watches three seconds: its last answer is on screen just over the composer from the first
    /// look on, neither missing (a feed scrolled past its end draws nothing) nor with a blank band under it.
    private func opensAtEnd(_ title: String, last text: String) {
        openChat(title)
        XCTAssertTrue(app.textViews["composer"].firstMatch.waitForExistence(timeout: 10), "the chat's screen")
        pause(1)   // the push and the chat's frame (the copy is on this Mac)
        atEnd(title, last: text, "after it opened")
    }

    /// Watches three seconds: the chat's last answer is on screen just over the composer at every look.
    private func atEnd(_ title: String, last text: String, _ when: String) {
        let last = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
        let composer = app.textViews["composer"].firstMatch
        var bad: [String] = []
        for i in 0..<15 {
            if let t = last.allElementsBoundByIndex.last, t.exists {
                // Its bottom against the composer's top: a feed scrolled past its end leaves a blank band between them.
                let gap = composer.frame.minY - t.frame.maxY
                if gap > 140 || gap < 0 { bad.append("\(i): \(Int(gap)) pt"); shot("blank-\(title)-\(i)") }
            } else {
                bad.append("\(i): not drawn"); shot("blank-\(title)-\(i)")
            }
            pause(0.2)
        }
        XCTAssertTrue(bad.isEmpty, "the end of \(title) not over the composer \(when): \(bad)")
    }
}
