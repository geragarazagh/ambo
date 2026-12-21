// The «/» list on the phone (only what the providers' CLIs offer, no phrases;
// ios/app/Composer.swift, the Mac's Slash.swift): «/» at the start of the field shows the chat's provider's skills and
// commands as the Mac lists them (the stand-in engine reports Claude Code's shape), typing narrows it, a tap takes
// «/name ». AMBO_SHOTS takes the list. Run through ../test-real: ./test-real local DEVICE AmboUITests/SlashTests.
import XCTest

@MainActor
final class SlashTests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    private func launch(_ more: [String: String] = [:]) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment.merge(more) { _, new in new }
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    /// A new chat with one stand-in turn, so its provider's list is known on the Mac.
    private func chatWithATurn() -> XCUIElement {
        let compose = app.buttons["newChat"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        wait(20, "compose on") { compose.isEnabled }
        compose.tap()
        let field = app.textFields["composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Slash test")
        let send = app.buttons["send"]
        wait(10, "Send enabled") { send.isEnabled }
        send.tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS 'fake answer'")).firstMatch.waitForExistence(timeout: 60), "the turn ended")
        return field
    }

    func testSlashList() throws {
        launch()
        let field = chatWithATurn()
        field.tap()
        field.typeText("/")
        let list = app.otherElements["slashList"].firstMatch
        let rows = app.buttons.matching(identifier: "slashRow")
        wait(10, "the list opens on «/»") { rows.count > 0 }
        XCTAssertFalse(app.staticTexts["Phrases"].exists, "nothing of Ambo's own")
        XCTAssertTrue(app.staticTexts["Skills"].exists && app.staticTexts["Commands"].exists, "its sections")
        XCTAssertFalse(row("/model").exists || row("/clear").exists || row("/doctor").exists, "not the picker's, New Chat's or the terminal's")
        XCTAssertTrue(row("/research").exists && row("/usage").exists, "skills, commands")
        shot("slash-list")
        field.typeText("co")
        wait(10, "typing narrows it") { row("/compact").exists && !row("/research").exists }
        shot("slash-filtered")
        row("/compact").tap()
        wait(10, "the row taken") { (field.value as? String) == "/compact " }
        XCTAssertFalse(list.exists, "the list closes")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == '/compact'")).count, 0, "nothing sent")
    }

    /// A row of the list by the start of its label (the row reads its name, then its description).
    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'slashRow' AND (label == %@ OR label BEGINSWITH %@)", title, title + ",")).firstMatch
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
