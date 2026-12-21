// The «compact» offer on the phone (the Mac's ChatController.compact
// and Compaction.swift): a Claude chat whose turn ends near the automatic compaction shows the Mac's live line with
// Compact as a button; pressed on the phone, it chooses compaction for the next message, which then sends
// «/compact» as the app's own message before it, and the Mac's quiet «Conversation compacted» mark under it.
// The stand-in engine ends a turn whose message holds «FULL-CONTEXT» at 176,000 of 200,000 tokens. Run through
// ../test-real: ./test-real local DEVICE AmboUITests/CompactTests.
import XCTest

@MainActor
final class CompactTests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    func testCompactOffer() throws {
        let compose = app.buttons["newChat"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        wait(20, "compose on") { compose.isEnabled }
        compose.tap()
        let field = app.textFields["composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Compact test FULL-CONTEXT")
        let send = app.buttons["send"]
        wait(10, "Send enabled") { send.isEnabled }
        send.tap()
        let offer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Context ' AND label CONTAINS '% full'")).firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 60), "the offer's line after the turn")
        let action = app.buttons.matching(NSPredicate(format: "identifier == 'lineAction' AND label == 'Compact'")).firstMatch
        XCTAssertTrue(action.exists, "Compact as the line's button")
        shot("compact-offer")
        // Compact chooses compaction for the next message; Cancel takes it back.
        action.tap()
        let armed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Compacts before your next message'")).firstMatch
        XCTAssertTrue(armed.waitForExistence(timeout: 15), "the line says the next message compacts first")
        let cancel = app.buttons.matching(NSPredicate(format: "identifier == 'lineAction' AND label == 'Cancel'")).firstMatch
        XCTAssertTrue(cancel.exists, "Cancel as the line's button")
        shot("compact-armed")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/compact'")).firstMatch.exists, "nothing sent yet")
        field.tap()
        field.typeText("After compaction")
        wait(10, "Send enabled") { send.isEnabled }
        send.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/compact'")).firstMatch.waitForExistence(timeout: 15),
                      "the app's own «/compact» went first")
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS 'fake answer'")).element(boundBy: 1).waitForExistence(timeout: 40),
                      "then his message was answered")
        wait(15, "the offer is gone") { !offer.exists && !armed.exists }
        // The Mac's quiet mark where the conversation was compacted, carried to the phone (RemoteMessage.compacted).
        XCTAssertTrue(app.staticTexts["compactedLine"].waitForExistence(timeout: 15), "«Conversation compacted» under the request")
        XCTAssertEqual(app.staticTexts["compactedLine"].label, "Conversation compacted")
        shot("compact-done")
    }

    private func shot(_ name: String) {
        guard let dir = env["AMBO_SHOTS"] else { return }
        let tag = env["AMBO_SHOT_TAG"] ?? "iphone"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
    }

    private func pause(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func wait(_ timeout: TimeInterval, _ what: @autoclosure () -> String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            pause(0.25)
        }
        XCTFail("timed out: \(what())")
    }
}
