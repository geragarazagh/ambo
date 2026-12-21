import XCTest

/// Scrolls one chat up and down for a while, for a profile of the app taken meanwhile (the simulator's app is a process of this
/// Mac: `sample Ambo 8`) and a count of its hitches. His recording of 2026-12-20: one long chat came to the screen
/// at every second frame, two others at each.
///   AMBO_EXTRA_CHATS=/folder /path/ios/test-real local DEVICE AmboUITests/FeedSpeedTests AMBO_CHAT="its title"
final class FeedSpeedTests: XCTestCase {
    func testScroll() throws {
        guard let title = ProcessInfo.processInfo.environment["AMBO_CHAT"] else { throw XCTSkip("no AMBO_CHAT") }
        let app = XCUIApplication()
        app.launch()
        let row = app.cells.containing(.any, identifier: "chat-" + title).firstMatch
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30))
        // Clear of the search field over the list's end.
        for _ in 0..<8 where !row.exists || row.frame.maxY > app.frame.height - 130 { app.swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(app.buttons["BackButton"].firstMatch.waitForExistence(timeout: 10), "the chat opened")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let w = app.windows.firstMatch
        let top = w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), low = w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let o = XCTMeasureOptions()
        o.iterationCount = 7
        measure(metrics: [XCTCPUMetric(application: app), XCTClockMetric()], options: o) {
            for _ in 0..<5 { top.press(forDuration: 0.02, thenDragTo: low, withVelocity: .fast, thenHoldForDuration: 0) }
            for _ in 0..<5 { low.press(forDuration: 0.02, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0) }
        }
    }
}
