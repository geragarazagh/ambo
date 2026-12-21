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

    /// The bridge to test-real (the host): `name.req` with `body`, waited on until the host has done it.
    private func bridge(_ name: String, _ body: String = "") throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        let done = URL(fileURLWithPath: dir).appendingPathComponent(name + ".done")
        try? FileManager.default.removeItem(at: done)
        try Data(body.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".req"))
        let end = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: done.path), Date() < end { pause(0.2) }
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

    /// A new chat's title menu gives what an open chat's gives, without the chat's actions: the model and effort as
    /// submenus (none clipped), the models grouped by provider, and Usage; its line shows the provider's limits.
    func testNewChatMenu() {
        let new = app.buttons["newChat"]
        XCTAssertTrue(new.waitForExistence(timeout: 15))
        new.tap()
        let title = titleButton("New Chat")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // The line under the title: the model, the effort, then the limits (test-real's stand-in /usage: week 12%).
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'week '")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "the limits under a new chat's title")
        title.tap()
        XCTAssertTrue(menuItem("Usage").waitForExistence(timeout: 5), "Usage in a new chat's menu")
        // A submenu with its value under the title is labelled «Model, Opus» (menuItem finds it either way).
        XCTAssertTrue(menuItem("Model").exists, "the model as a submenu")
        XCTAssertTrue(menuItem("Effort").exists, "the effort as a submenu")
        shot("new-menu")
        menuItem("Model").tap()
        pause(1)
        shot("new-menu-models")
        // Grouped by provider in the Mac's order, each group under its provider's name (Settings ▸ Models, 2026-12-14):
        // Antigravity's models above the first of Claude's. The old list mixed them (Fable, Gemini 4 Carbon, Sonnet, …).
        let names = app.buttons.allElementsBoundByIndex.filter { $0.frame.minY.isFinite }.sorted { $0.frame.minY < $1.frame.minY }.map(\.label)
        let firstClaude = names.firstIndex { ["Fable", "Opus", "Sonnet", "Haiku"].contains($0) } ?? -1
        let lastGemini = names.lastIndex { $0.hasPrefix("Gemini") } ?? -1
        XCTAssertTrue(lastGemini >= 0 && firstClaude > lastGemini, "Antigravity's models, then Claude's: \(names)")
        for p in ["Claude", "Antigravity"] {
            XCTAssertTrue(app.staticTexts[p].exists || app.otherElements[p].exists, "\(p)'s title over its models")
        }
        let sonnet = app.buttons["Sonnet"].firstMatch
        XCTAssertTrue(sonnet.waitForExistence(timeout: 5))
        sonnet.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sonnet · '")).firstMatch.waitForExistence(timeout: 5))
        title.tap()
        menuItem("Effort").tap()
        pause(1)
        shot("new-menu-efforts")
        for e in ["Low", "Medium", "High"] {
            XCTAssertTrue(wholeOnScreen(app.buttons[e].firstMatch), "\(e) whole")
        }
        app.buttons["Low"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sonnet · Low'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// The composer tapped and held over the feed: recorded by the host, its frames read by the caller. The lines beside
    /// the field must stay as bright as before the touch (they went dark under the finger).
    func testComposerPressRecorded() throws {
        openChat("Long chat")
        let field = app.textFields["composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the composer")
        field.tap()
        field.typeText("One\nTwo\nThree\nFour")   // tall, so lines of the feed stand beside it
        app.swipeDown(velocity: .slow)
        pause(1.5)
        try bridge("record", ProcessInfo.processInfo.environment["AMBO_VIDEO"] ?? "/tmp/ambo-press.mp4")
        pause(1)
        field.tap()
        pause(1.5)
        field.press(forDuration: 2.5)
        pause(1.5)
        try bridge("stoprec")
    }

    /// The jump button pressed: recorded by the host (simctl), its frames read by ReviewFrames in test-real's caller.
    func testJumpPressRecorded() throws {
        openChat("Long chat")
        // The lazy transcript replaces its rows: asked afresh until the last answer is there.
        let answers = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Answer 40.'"))
        let end = Date().addingTimeInterval(20)
        while answers.count == 0, Date() < end { pause(0.5) }
        XCTAssertTrue(answers.count > 0, "opens at the end")
        pause(2)
        let jump = app.buttons["jumpToBottom"]
        for _ in 0..<6 where !jump.exists { app.swipeDown(velocity: .fast); pause(0.5) }
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "the button once scrolled away")
        pause(1.5)
        let video = ProcessInfo.processInfo.environment["AMBO_VIDEO"] ?? "/tmp/ambo-jump.mp4"
        try bridge("record", video)
        pause(1)
        jump.tap()
        pause(4)
        try bridge("stoprec")
        XCTAssertFalse(jump.exists, "gone at the end")
    }

    /// The Usage sheet at full height, then its tokens part and a provider's models (pictures for the look; the checks:
    /// no model list under a pool, no subscription sentence, the models open as a page of their own).
    func testUsageSheet() {
        openChat("iPhone app plan")
        let title = titleButton("iPhone app plan")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        pause(1)
        title.tap()
        menuItem("Usage").tap()
        let sheet = app.otherElements["usageSheet"].firstMatch.exists ? app.otherElements["usageSheet"].firstMatch : app.collectionViews.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the sheet")
        // Pulled to its full height by the grabber, as a person does.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        pause(1.5)
        shot("usage-1")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Models within' OR label CONTAINS 'Gemini 3.5 Pro, ' OR label CONTAINS 'Claude Opus, GPT'")).count, 0,
                       "no list of models under a pool")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'currently using your subscription'")).count, 0, "no subscription sentence")
        let periods = app.buttons["7 Days"]
        let end = Date().addingTimeInterval(120)
        while !periods.exists && Date() < end { app.swipeUp(velocity: .slow); _ = periods.waitForExistence(timeout: 3) }
        XCTAssertTrue(periods.exists, "the periods")
        app.buttons["All Time"].tap()
        pause(1.5)
        shot("usage-2")
        let claude = app.buttons["spend-claude"].firstMatch
        if claude.waitForExistence(timeout: 20) {
            claude.tap()
            pause(1.5)
            shot("usage-3")
            XCTAssertTrue(app.navigationBars.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Claude · '")).firstMatch.exists
                          || app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH 'Claude · '")).firstMatch.exists,
                          "a provider's models on a page of their own")
        }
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
        XCTAssertTrue(app.textFields["composer"].firstMatch.waitForExistence(timeout: 10), "the chat's screen")
        pause(1)   // the push and the chat's frame (the copy is on this Mac)
        atEnd(title, last: text, "after it opened")
    }

    /// Watches three seconds: the chat's last answer is on screen just over the composer at every look.
    private func atEnd(_ title: String, last text: String, _ when: String) {
        let last = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", text))
        let composer = app.textFields["composer"].firstMatch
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

    /// Pictures of a chat opening (AMBO_EXPLORE names it; skipped without).
    func testExploreOpen() throws {
        guard let title = ProcessInfo.processInfo.environment["AMBO_EXPLORE"] else { throw XCTSkip("no AMBO_EXPLORE") }
        openChat(title)
        for t in [0.3, 0.7, 1.5, 3, 6, 10] { pause(t == 0.3 ? 0.3 : t / 2); shot("open-\(t)") }
        app.swipeDown(velocity: .slow)
        pause(1); shot("after-swipe")
    }

    /// Chats opened one after another, back to the list between them (AMBO_SEQ: titles joined by «|»; skipped
    /// without): pictures of each open, and where the feed's text stands against the composer.
    func testExploreSequence() throws {
        guard let seq = ProcessInfo.processInfo.environment["AMBO_SEQ"] else { throw XCTSkip("no AMBO_SEQ") }
        let composer = app.textFields["composer"].firstMatch
        for (n, title) in seq.components(separatedBy: "|").enumerated() {
            openChat(title)
            for t in [0.15, 0.5, 1.5, 3] {
                pause(t / 2)
                shot("seq-\(n)-\(t)")
                let texts = app.textViews
                let frames = texts.allElementsBoundByIndex.suffix(3).map { "\(Int($0.frame.minY))-\(Int($0.frame.maxY))" }
                print("SEQ \(n) \(title) t=\(t) composerTop=\(Int(composer.frame.minY)) texts=\(texts.count) last=\(frames)")
            }
            app.navigationBars.buttons.firstMatch.tap()
            pause(1)
        }
    }

    /// Scrolls up through a chat in even steps, a picture at each (for the gap scan).
    func testExploreScan() throws {
        guard let title = ProcessInfo.processInfo.environment["AMBO_EXPLORE"] else { throw XCTSkip("no AMBO_EXPLORE") }
        openChat(title)
        pause(2)
        let steps = Int(ProcessInfo.processInfo.environment["AMBO_STEPS"] ?? "40") ?? 40
        for i in 0..<steps {
            let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.6)
            shot(String(format: "scan-%03d", i))
        }
    }
}
