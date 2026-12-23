// The app end to end against the real server: a TEST copy of Ambo with its stand-in engine on this Mac, run by
// ../test-real (which seeds «Router schedule» and «iPhone app plan», pairs the simulator, and restarts the server on
// request). Every check reads what the app shows: the server's chat frames echo the user's messages back as pills, and the
// stand-in's answer names what it got («fake answer from `sonnet` at low effort», «You quoted», «attached file»).
//
//   AMBO_BRIDGE (TEST_RUNNER_AMBO_BRIDGE): the folder through which a test asks the host to restart the server.
import notify
import XCTest

@MainActor
final class AmboUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        // The iPad in landscape, where the split view shows the list beside the chat.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30), "connected, chats listed")
    }

    /// A failed test leaves the screen as it was in /tmp/ambo-ios-fail, to look at.
    override func tearDown() async throws {
        if (testRun?.failureCount ?? 0) + (testRun?.unexpectedExceptionCount ?? 0) > 0 {
            let dir = URL(fileURLWithPath: "/tmp/ambo-ios-fail")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
        }
    }

    // MARK: helpers

    /// A row is tapped, pressed or swiped only through `shown` (ChatRows.swift): the list is lazy and grows during a
    /// run, so a seeded row may stand below the screen or under the bottom bar.
    private func openChat(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        shown(title, file: file, line: line).tap()
    }

    /// The chat's row in the list, found wherever it stands and brought where a finger reaches it.
    @discardableResult
    private func shown(_ title: String, _ timeout: TimeInterval = 15,
                       file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        app.showChatRow(title, timeout: timeout, file: file, line: line)
    }

    private var field: XCUIElement { app.textViews["composer"].firstMatch }

    private func type(_ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
    }

    private func tapSend() {
        let send = app.buttons["send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        wait(10, "Send enabled") { send.isEnabled }
        send.tap()
    }

    private func wait(_ timeout: TimeInterval, _ what: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("timed out: \(what)")
    }

    private func pill(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    /// The last such answer on screen (the transcript draws only what is near the screen).
    private func answer(containing s: String) -> XCUIElement {
        let all = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", s))
        return all.allElementsBoundByIndex.last(where: onScreen) ?? all.firstMatch
    }

    /// Waits for an answer holding `s` on screen, asking afresh each time (the lazy transcript replaces its rows).
    /// `below`: only an answer under that message of the user's counts (the chat holds older answers saying the same).
    private func waitAnswer(_ s: String, _ timeout: TimeInterval, below: String? = nil) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        let all = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", s))
        while Date() < end {
            let floor = below.map { b -> CGFloat in
                let p = app.staticTexts.matching(NSPredicate(format: "label == %@", b)).allElementsBoundByIndex.last
                return p.map { $0.exists ? $0.frame.maxY : .infinity } ?? .infinity
            } ?? -.infinity
            if all.allElementsBoundByIndex.contains(where: { onScreen($0) && $0.frame.minY > floor }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return false
    }

    /// Laid out and inside the window (isHittable throws for a row the lazy transcript has not placed).
    private func onScreen(_ e: XCUIElement) -> Bool {
        let f = e.frame
        guard f.minX.isFinite, f.minY.isFinite, !f.isEmpty else { return false }
        return app.windows.firstMatch.frame.contains(CGPoint(x: f.midX, y: f.midY))
    }

    // MARK: the title menu, the list's menu and swipes, search, usage, undo, jump to bottom

    /// The on-screen keyboard up for the text in edit. The iPad simulator may run as with a hardware keyboard attached,
    /// as an iPad in a keyboard case does: editing then brings up only the shortcut bar, whose Keyboard button offers
    /// Show Keyboard (2026-12-20, monkey-iPadA16; which of the two it shows changes between runs). The iPhone's comes by itself.
    private func onScreenKeyboard() {
        if app.keyboards.firstMatch.waitForExistence(timeout: 3) { return }
        let bar = app.buttons["Keyboard"].firstMatch
        guard bar.exists else { return }
        bar.tap()
        let show = app.buttons["Show Keyboard"].firstMatch
        if show.waitForExistence(timeout: 3) { show.tap() }
    }

    /// The simulator's own shake (Device ▸ Shake): UIKit's shake-to-undo.
    /// «+» opens its menu. In a long chat just opened, the first tap landed while the feed was still settling at its
    /// end and no menu came (monkey-Max, iOS 27.2); a second tap opens it. The count is printed, so a «+»
    /// that needs two taps stays visible in the log rather than hidden by the retry.
    private func openAttachMenu(_ item: String) {
        let plus = app.buttons["attach"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "the + button")
        for n in 1...3 {
            plus.tap()
            if app.buttons[item].firstMatch.waitForExistence(timeout: 3) { print("ATTACH-MENU taps: \(n)"); return }
        }
        XCTFail("the + menu did not open in 3 taps")
    }

    /// The screen as a picture for the eye, when the run asks for pictures (AMBO_SHOTS=DIR).
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))   // the button's 0.2 s arrival done
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// A fast swipe on the open chat's feed itself, in the room between the title bar and whatever stands lowest over the
    /// feed (the jump button, the composer). `app.swipeUp()` starts at the screen's middle, and with the keyboard up on
    /// an iPhone 15 Pro that point is the jump button: a swipe begun on a button moves nothing, the feed stayed at
    /// «Answer 27» after ten of them and the test blamed the button.
    private func swipeFeed(up: Bool) {
        let w = app.windows.firstMatch.frame
        let jump = app.buttons["jumpToBottom"]
        var floor = field.exists ? field.frame.minY : w.maxY - 120
        if jump.exists { floor = min(floor, jump.frame.minY) }
        let top = w.minY + 130, bottom = max(floor - 16, top + 80)
        let x = field.exists ? field.frame.midX : w.midX
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: x, dy: up ? bottom : top))
        let to = origin.withOffset(CGVector(dx: x, dy: up ? top : bottom))
        from.press(forDuration: 0.03, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// Back at the very end by the user's own scroll (not the button), the button must go, with the
    /// keyboard down and up, while a turn's live line runs, and after the answer arrives.
    func testJumpGoneAtBottomByHand() {
        openChat("Long chat")
        XCTAssertTrue(waitAnswer("Answer 40.", 10), "opens at the end")
        let jump = app.buttons["jumpToBottom"]
        func away() {
            for _ in 0..<4 { swipeFeed(up: false) }
            XCTAssertTrue(jump.waitForExistence(timeout: 5), "the button once scrolled away")
        }
        // The feed's end in sight: «Answer 40.» until this test sends its own message, then the turn's live line.
        var atEnd: (TimeInterval) -> Bool = { self.waitAnswer("Answer 40.", $0) }
        func backByHand(_ what: String) {
            // Swiped until the end shows, as a person does: on the SE with the keyboard up the feed is a strip of about
            // 250 pt, and ten swipes took it only from Answer 9 to Answer 17 of 40; a fixed count of swipes
            // measured the screen, not the button.
            for _ in 0..<30 {
                swipeFeed(up: true)
                // The end in sight is not the end reached: a person flicks on until the feed stops against it.
                if atEnd(0.3) { swipeFeed(up: true); swipeFeed(up: true); break }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            // At the end, seen: a button that has gone while the feed stands far from its end passed here until
            // (a picture showed «Answer 26» and no button).
            XCTAssertTrue(atEnd(3), "back at the feed's end, \(what)")
            wait(6, "no button at the end, \(what)") { !jump.exists }
        }
        away()
        shot("jump-keyboard-down")
        backByHand("keyboard down")
        away()
        field.tap()
        onScreenKeyboard()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard up")
        shot("jump-keyboard-up")
        backByHand("keyboard up")
        shot("jump-gone-at-the-end")
        // A turn running: its live line at the end.
        type("Keep the line running")
        tapSend()
        XCTAssertTrue(app.staticTexts["liveLine"].waitForExistence(timeout: 10), "the live line")
        // (The turn may end while the user scrolls, on a slow simulator: then the end is its answer.)
        atEnd = { t in
            let line = self.app.staticTexts["liveLine"].firstMatch
            return (line.exists && self.onScreen(line)) || self.waitAnswer("Done.", min(t, 2), below: "Keep the line running")
        }
        away()
        backByHand("with the live line")
        wait(40, "the turn finished") { !app.staticTexts["liveLine"].exists }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(jump.exists, "no button after the new answer came")
    }

    func testNewAnswerDoesNotYankWhenAway() {
        // A chat long enough to be a third of a screen from its end after two swipes, whatever ran before: «Router
        // schedule», seeded with one exchange, is that long only once other tests have written into it.
        openChat("Long chat")
        type("One more for the feed")
        tapSend()
        XCTAssertTrue(pill("One more for the feed").waitForExistence(timeout: 10))
        // Scrolled up while the stand-in still thinks (5 s): the answer arrives below and the view stays.
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        let jump = app.buttons["jumpToBottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "away from the end")
        // The feed's own first visible line: the bar's subtitle (tokens) changes when the answer ends.
        let feed = app.scrollViews.firstMatch
        let topBefore = feed.staticTexts.allElementsBoundByIndex.first(where: onScreen)?.label
        wait(30, "the turn finished") { !app.staticTexts["liveLine"].exists }
        XCTAssertTrue(jump.exists, "still away: not pulled down")
        XCTAssertEqual(feed.staticTexts.allElementsBoundByIndex.first(where: onScreen)?.label, topBefore, "the same place")
        jump.tap()
        XCTAssertTrue(waitAnswer("Done.", 5, below: "One more for the feed"), "then the new answer")
    }

    func testFailedUploadReleasesComposer() {
        openChat("Router schedule")
        openAttachMenu("Files")
        app.buttons["Files"].firstMatch.tap()
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'FAIL-sample'")).firstMatch
        if !file.waitForExistence(timeout: 8) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists { browse.tap() }
            let local = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch
            XCTAssertTrue(local.waitForExistence(timeout: 8), "On My iPhone")
            local.tap()
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10), "the failing sample")
        let open = app.buttons.matching(NSPredicate(format: "label IN {'Open', 'Done'} AND isEnabled == true")).firstMatch
        for _ in 0..<3 where !open.exists {
            file.tap()
            _ = open.waitForExistence(timeout: 3)
        }
        if open.exists { open.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["attachment-FAIL-sample.txt"].waitForExistence(timeout: 15), "attached")
        type("This will fail")
        tapSend()
        XCTAssertTrue(app.descendants(matching: .any)["notice"].waitForExistence(timeout: 15), "the Mac's error shown")
        XCTAssertTrue(app.buttons["send"].waitForExistence(timeout: 5), "Send back, no spinner left")
        XCTAssertTrue(app.descendants(matching: .any)["attachment-FAIL-sample.txt"].exists, "the draft kept")
        app.descendants(matching: .any)["attachment-FAIL-sample.txt"].buttons["Remove FAIL-sample.txt"].firstMatch.tap()
        field.clearText()
    }

    func testBottomBarSurvivesRotation() {
        let new = app.buttons["newChat"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        let ipad = UIDevice.current.userInterfaceIdiom == .pad
        for o in (ipad ? [UIDeviceOrientation.portrait, .landscapeRight, .portrait, .landscapeLeft]
                       : [UIDeviceOrientation.portrait, .landscapeLeft, .portrait]) {
            XCUIDevice.shared.orientation = o
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            if !ipad && o.isLandscape { continue }   // the iPhone app turns with the phone too; checked upright
            XCTAssertTrue(new.exists && new.isHittable, "compose after turning to \(o.rawValue)")
            XCTAssertTrue(app.searchFields.firstMatch.exists || app.buttons["Search"].exists, "search after turning to \(o.rawValue)")
        }
        XCUIDevice.shared.orientation = ipad ? .landscapeLeft : .portrait
    }

    // MARK: a long numbered list (an iPhone showed one stopped at «14.», the item with inline code)

    /// The text view that holds the fixture's list, when it holds all of it: item 14 with its inline code, the items
    /// after it and the last one.
    private func wholeList() -> Bool {
        // The query finds the view by its first words: a predicate over `value` sees only the start of a long value
        // (words 1 100 characters in were not found, though the element's own `value` holds all 1 600).
        let all = app.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", "Ideas for the app."))
        return all.allElementsBoundByIndex.contains { e in
            let v = (e.value as? String) ?? ""
            return v.contains("14.\tThe app's own ambo mark") && v.contains("15.\tChats named")
                && v.contains("20.\tFor debugging: ambo-cli tree and a record of the last minute of frames.")
        }
    }

    func testNumberedListWithInlineCodeIsWhole() {
        openChat("List chat")
        wait(10, "List chat opened") {
            app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "List chat")).firstMatch.exists
        }
        wait(15, "the list drawn whole: item 14 with its code, 15 to 20 after it") { wholeList() }
    }

    func testNumberedListStreamsWhole() {
        // In a chat of its own: twenty items in «Scratch chat» would push its work run out of the lazy feed, which
        // testWorkStepsCollapsedAndOpening looks for.
        app.buttons["newChat"].tap()
        type("LIST-ANSWER")
        tapSend()
        // The stand-in waits 5 s, then streams about 200 characters a second: the list's first items show while the
        // rest is still to come, and the whole of it stands once the turn ends.
        wait(20, "the list began") { !app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "1.\tShow every session")).allElementsBoundByIndex.isEmpty }
        wait(40, "the turn ended") { app.buttons["send"].exists && !app.staticTexts["liveLine"].exists }
        wait(15, "with the list whole") { wholeList() }
    }

    /// The Mac goes away while an answer streams: what came so far is marked as cut, not shown as the answer; with the
    /// Mac back the chat is the Mac's again.
    func testAnswerCutWhenTheMacIsLost() throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        func ask(_ what: String) {
            let done = URL(fileURLWithPath: dir).appendingPathComponent(what + ".done")
            try? FileManager.default.removeItem(at: done)
            try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent(what + ".req"))
            wait(60, what) { FileManager.default.fileExists(atPath: done.path) }
        }
        app.buttons["newChat"].tap()
        type("LIST-ANSWER")
        tapSend()
        wait(20, "the answer streams") { app.descendants(matching: .any)["streamingAnswer"].firstMatch.exists }
        ask("down")
        wait(30, "Not Connected") { app.staticTexts["Not Connected"].exists }
        XCTAssertTrue(app.descendants(matching: .any)["cutAnswer"].firstMatch.exists, "the part that came is marked as cut")
        XCTAssertFalse(wholeList(), "and is not the whole list")
        ask("up")
        wait(40, "connected again, nothing marked as cut") {
            !app.staticTexts["Not Connected"].exists && !app.descendants(matching: .any)["cutAnswer"].firstMatch.exists
        }
    }
}

extension XCUIElement {
    /// Empties a text field: select all and delete, or as many backspaces as it holds.
    func clearText() {
        guard let v = value as? String, !v.isEmpty, v != placeholderValue else { return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count + 2))
    }
}
