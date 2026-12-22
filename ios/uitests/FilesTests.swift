// Files of every kind in an answer, on the phone («Files chat», test-real): a sound plays in the text and the next one
// stops it, the speed is one for both; a film shows its frame and opens in Quick Look; a PDF and a document are chips
// that open there; a private key is only a word.
//   ./test-real local monkey-Max AmboUITests/FilesTests
import XCTest

@MainActor
final class FilesTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30), "connected, chats listed")
        app.showChatRow("Files chat").tap()
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "End of files chat")).firstMatch.waitForExistence(timeout: 15))
    }

    private func shot(_ name: String) {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AMBO_SHOTS"] ?? "/tmp/ambo-ios-files")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private func up(to e: XCUIElement) {
        for _ in 0..<12 where !(e.exists && e.isHittable) { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(e.exists && e.isHittable, "in sight")
    }

    /// A link to a file of the Mac opens it here; one to a key says why not.
    func testLinkToAFile() {
        let link = app.links["the notes"].firstMatch
        up(to: link)
        link.tap()
        let ql = app.descendants(matching: .any)["QLPreviewControllerView"]
        XCTAssertTrue(ql.waitForExistence(timeout: 15), "the linked text opens in Quick Look")
        shot("7-link")
        let close = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        for _ in 0..<4 where !close.waitForExistence(timeout: 4) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        close.tap()
        XCTAssertTrue(ql.waitForNonExistence(timeout: 5))
        app.links["its file"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["That file is not in this chat."].waitForExistence(timeout: 5), "the key is refused, and it is said")
    }

    func testFilesInAnAnswer() {
        shot("1-end")
        XCTAssertFalse(app.descendants(matching: .any)["file-server.key"].exists, "the key is not offered")
        let pdf = app.descendants(matching: .any)["file-pages.pdf"].firstMatch
        up(to: pdf)
        pdf.tap()
        let ql = app.descendants(matching: .any)["QLPreviewControllerView"]
        XCTAssertTrue(ql.waitForExistence(timeout: 15), "the PDF opens in Quick Look")
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        shot("2-pdf")
        let close = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        for _ in 0..<4 where !close.waitForExistence(timeout: 4) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        close.tap()
        XCTAssertTrue(ql.waitForNonExistence(timeout: 5))

        let film = app.descendants(matching: .any)["picture-tall.mov"].firstMatch
        up(to: film)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("3-film")

        let one = app.buttons["audio-play-clip1.mp3"].firstMatch, two = app.buttons["audio-play-clip2.mp3"].firstMatch
        up(to: one)
        shot("4-sounds")
        one.tap()
        XCTAssertTrue(wait { one.label == "Pause" }, "the first sound plays")
        let times = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' / 0:40'")).firstMatch
        XCTAssertTrue(wait { times.exists && !times.label.hasPrefix("0:00") }, "its time goes")
        two.tap()
        XCTAssertTrue(wait { two.label == "Pause" && one.label == "Play" }, "the second takes over")
        two.tap()
        XCTAssertTrue(wait { two.label == "Play" }, "paused")
        // Paused first: XCTest waits for the app to be still, and a playing row never is.
        let speeds = app.buttons.matching(NSPredicate(format: "label == 'Speed'"))
        speeds.firstMatch.tap()
        let fast = app.buttons["2×"].firstMatch
        XCTAssertTrue(fast.waitForExistence(timeout: 5), "the speeds")
        shot("5-speeds")
        fast.tap()
        XCTAssertTrue(wait { speeds.element(boundBy: 0).value as? String == "2×" && speeds.element(boundBy: 1).value as? String == "2×" }, "2× for both")
        shot("6-fast")
    }

    private func wait(_ done: () -> Bool) -> Bool {
        for _ in 0..<60 { if done() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        return false
    }
}
