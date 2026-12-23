// A long paste (ComposerField.swift): a file at once, one, however often it is pressed, and the app never stands still.
//   ./test-real local DEVICE AmboUITests/PasteTests [AMBO_SHOTS=DIR]
import XCTest

@MainActor
final class PasteTests: XCTestCase {
    private var app: XCUIApplication!
    private var field: XCUIElement { app.textViews["composer"].firstMatch }
    private var chips: XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-Pasted Text'")) }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
    }

    /// Paste from the field's own menu; the seconds from the tap to the chip.
    private func paste() -> TimeInterval {
        if !app.menuItems["Paste"].exists { field.tap(); if !app.menuItems["Paste"].waitForExistence(timeout: 1) { field.press(forDuration: 1.1) } }
        let item = app.menuItems["Paste"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Paste")
        let start = Date()
        item.tap()
        XCTAssertTrue(chips.firstMatch.waitForExistence(timeout: 60), "a file")
        return Date().timeIntervalSince(start)
    }

    func testMillions() {
        let line = "Рассуждение о том, как устроен длинный разговор, и ответ на него.\n"
        for n in [1_000_000, 10_000_000] {
            UIPasteboard.general.string = String(repeating: line, count: n / line.count)
            let s = paste()
            print("PASTE \(n): \(s) s")
            _ = paste()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(chips.count, 1, "the same text again adds nothing")
            XCTAssertLessThan(s, 5)
            if let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("paste-\(n).png"))
            }
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Pasted Text'")).firstMatch.tap()
            XCTAssertTrue(chips.firstMatch.waitForNonExistence(timeout: 5))
        }
    }

    /// Ten million characters sent, then opened from the chat.
    func testHugeSentAndOpened() {
        let line = "Рассуждение о том, как устроен длинный разговор, и ответ на него.\n"
        UIPasteboard.general.string = "НАЧАЛО\n" + String(repeating: line, count: 10_000_000 / line.count)
        _ = paste()
        app.buttons["send"].tap()
        let sent = Date()
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'file-Pasted Text'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 60), "in the chat")
        print("SENT \(Date().timeIntervalSince(sent)) s")
        let tapped = Date()
        file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let text = app.textViews["textFile"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "opened")
        print("OPENED \(Date().timeIntervalSince(tapped)) s")
        for i in 1...3 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            if let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] {
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "own-%02d-%.1fs.png", i, Date().timeIntervalSince(tapped))))
            }
        }
    }

    /// Short text goes into the field at the caret; a picture becomes a chip.
    func testShortAndPicture() {
        UIPasteboard.general.string = "middle "
        field.tap(); field.typeText("Start ")
        field.press(forDuration: 1.1)
        app.menuItems["Paste"].firstMatch.tap()
        field.typeText("end")
        XCTAssertTrue((field.value as? String)?.contains("Start middle end") == true, "at the caret, beside what another test left")
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) }
        field.press(forDuration: 1.1)
        app.menuItems["Paste"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-'")).firstMatch.waitForExistence(timeout: 10), "the picture")
        XCTAssertTrue((field.value as? String)?.contains("Start middle end") == true, "at the caret, beside what another test left")
    }
}
