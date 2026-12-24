// What the user writes is never lost (ios/app/Outbox.swift, 2026-12-17): a draft outlives the app; a message sent while the Mac
// does not answer waits over the field, outlives the app too, and reaches the Mac once when it answers again; Edit takes it
// back. Run through ../test-real: ./test-real local DEVICE AmboUITests/OutboxTests.
import XCTest

@MainActor
final class OutboxTests: XCTestCase {
    private var app: XCUIApplication!
    private var field: XCUIElement { app.textViews["composer"].firstMatch }
    private var pending: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "pending") }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    /// A failure in between leaves no Mac frozen for the next test.
    override func tearDown() async throws { try ask("thaw") }

    private func ask(_ what: String) throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        let done = URL(fileURLWithPath: dir).appendingPathComponent(what + ".done")
        try? FileManager.default.removeItem(at: done)
        try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent(what + ".req"))
        wait(30, what) { FileManager.default.fileExists(atPath: done.path) }
    }

    private func wait(_ timeout: TimeInterval, _ what: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("timed out: \(what)")
    }

    private func bubbles(_ text: String) -> Int {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).allElementsBoundByIndex.filter { $0.identifier != "pending" }.count
    }

    func testSentIntoADeadLinkArrivesOnce() throws {
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Outbox first")
        wait(10, "Send on") { self.app.buttons["send"].isEnabled }
        app.buttons["send"].tap()
        wait(60, "the first turn ends") { self.app.buttons["send"].exists && !self.app.buttons["stop"].exists && self.pending.count == 0 }

        try ask("freeze")
        field.tap()
        field.typeText("Outbox second")
        app.buttons["send"].tap()
        wait(5, "it waits over the field") { self.pending.count > 0 }
        XCTAssertTrue((field.value as? String ?? "").contains("Outbox second") == false, "and has left it")
        XCTAssertFalse(app.buttons["Edit"].exists, "the Mac may have it: no Edit")
        // iOS ends the app before the Mac answers.
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.terminate()
        try ask("thaw")
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60))
        app.cells.firstMatch.tap()
        wait(60, "it arrives") { self.pending.count == 0 && self.bubbles("Outbox second") > 0 }
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Outbox second'")).count, 1, "once")
    }

    func testDraftOutlivesTheApp() throws {
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("A draft kept")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60))
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        wait(5, "the draft is back") { (self.field.value as? String ?? "") == "A draft kept" }
    }

    /// With the Mac away Send is off, and what is written stays a draft, in a chat and in New Chat, over a relaunch (his word 2026-12-20).
    func testDraftsWithTheMacAway() throws {
        app.cells.firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try ask("freeze")
        wait(60, "the link is seen dead") { self.app.staticTexts["Not Connected"].exists }
        field.tap()
        field.typeText("Written in a chat")
        XCTAssertFalse(app.buttons["send"].isEnabled, "nothing is sent")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Written in New Chat")
        XCTAssertFalse(app.buttons["send"].isEnabled, "nothing is sent")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "the chats as last seen")
        app.cells.firstMatch.tap()
        wait(10, "the chat's draft") { (self.field.value as? String ?? "") == "Written in a chat" }
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["newChat"].tap()
        // Contains: the test before this one leaves its own draft there.
        wait(10, "New Chat's draft") { (self.field.value as? String ?? "").contains("Written in New Chat") }
        try ask("thaw")
        wait(60, "Send is back") { self.app.buttons["send"].isEnabled }
        XCTAssertEqual(pending.count, 0, "and nothing went by itself")
    }

    /// A chat deleted into a link that has died unnoticed is deleted once the Mac is back.
    func testDeleteIntoADeadLink() throws {
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Deleted later")
        wait(10, "Send on") { self.app.buttons["send"].isEnabled }
        app.buttons["send"].tap()
        wait(60, "the turn ends") { self.app.buttons["send"].exists && !self.app.buttons["stop"].exists && self.pending.count == 0 }
        app.navigationBars.buttons.firstMatch.tap()
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'Deleted later'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        try ask("freeze")
        row.swipeLeft(velocity: .slow)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        wait(10, "gone from the list") { !row.exists }
        wait(60, "the link is seen dead") { self.app.staticTexts["Not Connected"].exists }
        try ask("thaw")
        wait(60, "connected again") { !self.app.staticTexts["Not Connected"].exists }
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertFalse(row.exists, "and it does not come back")
    }

    /// A chat deleted with messages on their way to it, one the Mac may have and one it cannot: neither brings it back.
    func testDeleteWithAMessageOnItsWay() throws {
        app.buttons["newChat"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Goes for good")
        wait(10, "Send on") { self.app.buttons["send"].isEnabled }
        app.buttons["send"].tap()
        wait(60, "the turn ends") { self.app.buttons["send"].exists && !self.app.buttons["stop"].exists && self.pending.count == 0 }
        try ask("freeze")
        for t in ["Late one", "Late two"] {
            field.tap()
            field.typeText(t)
            app.buttons["send"].tap()
        }
        wait(5, "both wait") { self.pending.count > 1 }
        app.navigationBars.buttons.firstMatch.tap()
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS 'Goes for good'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft(velocity: .slow)
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        wait(10, "gone from the list") { !row.exists }
        try ask("thaw")
        RunLoop.current.run(until: Date().addingTimeInterval(15))
        XCTAssertFalse(row.exists, "and it does not come back")
    }
}
