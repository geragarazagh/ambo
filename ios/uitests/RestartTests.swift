// A chat cut by the Mac's quit goes on by itself, and Stop on a hung turn, on the phone (the
// Mac's Interrupted.swift and ChatController.restartSession). The phone adds nothing for the first: the Mac's live line
// «Interrupted · Auto-continue at …» with Turn Off comes through `actions`, and Continue after it; the second is the
// composer's Stop, which ends a hung CLI's process on the Mac (ChatController.stop). Run through
// ../test-real with the stand-in's process and a long continue delay, so the line stays until the test presses it:
//   AMBO_COPY_ENV="AMBO_STUB_PROCESS=1 AMBO_RESUME_DELAY=120" ./test-real local DEVICE AmboUITests/RestartTests
import XCTest

@MainActor
final class RestartTests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    /// A turn running when the Mac's Ambo quits (the bridge's `restart`: ambo-cli stop --force, then start) comes back
    /// with the line and Turn Off; off, Continue; Continue sends the app's own message, which is answered.
    func testCutTurnContinues() throws {
        openChat("Router schedule")
        type("LONG-TURN cut by a quit")
        tapSend()
        let working = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Working'")).firstMatch
        XCTAssertTrue(working.waitForExistence(timeout: 20), "the turn runs")
        try restartServer()
        if !app.navigationBars["Router schedule"].exists { openChat("Router schedule") }
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Interrupted · Auto-continue at '")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 60), "the line after the relaunch")
        let turnOff = lineAction("Turn Off")
        XCTAssertTrue(turnOff.waitForExistence(timeout: 5), "Turn Off on the line")
        shot("interrupted")
        turnOff.tap()
        let cont = lineAction("Continue")
        XCTAssertTrue(cont.waitForExistence(timeout: 15), "turned off: Continue")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Interrupted' AND NOT (label CONTAINS 'Auto-continue')")).firstMatch.exists, "the line says Interrupted")
        shot("interrupted-off")
        cont.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Continue from where you left off.'")).firstMatch
            .waitForExistence(timeout: 20), "the app's own continue was sent")
        wait(40, "the continue answered and the line gone") { !self.lineAction("Continue").exists && !working.exists }
    }

    /// A hung CLI on the phone: the composer's Stop ends it harder on the Mac
    /// (no Restart Session in the menus): one tap waits ChatController.hardStopAfter, a second ends it at once; the next message is answered.
    func testStopEndsHungTurn() throws {
        openChat("iPhone app plan")
        let title = titleButton("iPhone app plan")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "title")
        title.tap()
        XCTAssertTrue(menuItem("Usage").waitForExistence(timeout: 5), "the menu opened")
        XCTAssertFalse(menuItem("Restart Session").exists, "no Restart Session in the title menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        let working = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Working'")).firstMatch
        let stop = app.buttons["stop"]
        // One tap: the interrupt is ignored, the Mac ends the process after its wait.
        type("IGNORE-STOP hung here")
        tapSend()
        XCTAssertTrue(working.waitForExistence(timeout: 20), "the turn runs")
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Stop")
        stop.tap()
        sleep(2)
        XCTAssertTrue(working.exists, "the hung turn outlives the interrupt")
        wait(15, "one Stop ended the hung turn") { !working.exists }
        // Two taps: at once.
        type("IGNORE-STOP again")
        tapSend()
        XCTAssertTrue(working.waitForExistence(timeout: 20), "the turn runs again")
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Stop")
        stop.tap()
        sleep(1)
        if stop.exists { stop.tap() }
        wait(4, "a second Stop ended it at once") { !working.exists }
        type("After the restart")
        tapSend()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS 'fake answer'")).firstMatch.waitForExistence(timeout: 30),
                      "the next message is answered")
    }

    // MARK: helpers (as AmboUITests')

    private func openChat(_ title: String) {
        if app.navigationBars.buttons["BackButton"].exists { app.navigationBars.buttons["BackButton"].tap() }
        app.showChatRow(title).tap()   // ChatRows.swift
    }

    private func type(_ text: String) {
        let field = app.textFields["composer"].firstMatch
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

    private func lineAction(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'lineAction' AND label == %@", label)).firstMatch
    }

    private func titleButton(_ title: String) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func menuItem(_ title: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: title)
        if all.count > 1, let shown = all.allElementsBoundByIndex.last(where: { $0.isHittable }) { return shown }
        let b = app.buttons[title].firstMatch
        if b.exists { return b }
        return app.menuItems[title].firstMatch
    }

    private func restartServer() throws {
        let dir = try XCTUnwrap(env["AMBO_BRIDGE"], "run through test-real")
        let req = URL(fileURLWithPath: dir).appendingPathComponent("restart.req")
        let done = URL(fileURLWithPath: dir).appendingPathComponent("restart.done")
        try? FileManager.default.removeItem(at: done)
        try Data().write(to: req)
        wait(60, "server restarted") { FileManager.default.fileExists(atPath: done.path) }
    }

    private func shot(_ name: String) {
        guard let dir = env["AMBO_SHOTS"] else { return }
        let tag = env["AMBO_SHOT_TAG"] ?? "iphone"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
    }

    private func wait(_ timeout: TimeInterval, _ what: @autoclosure () -> String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("timed out: \(what())")
    }
}
