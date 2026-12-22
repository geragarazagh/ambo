// A picture in a chat stays shown while the user reads (pictures vanished and came back late as
// the user scrolled). The transcript is a LazyVStack: a row scrolled far away is destroyed and made again on the way back, so
// a picture kept only in its view's state started again from the grey placeholder and reloaded, and while the Mac was
// not reached (the phone back from the background, Wi-Fi gone a moment) it stayed grey until the Mac answered. Each
// test reads the picture's own pixels the moment it is back on screen: the placeholder is grey, the picture (the
// system's generic application icon, test-real) has a yellow pencil and a red brush.
//
// Run by ../test-real (it seeds «Picture long chat»: the picture at the top, thirty exchanges below it; its bridge stops
// and starts the Mac's copy: `down`, `up`), e.g.
//   ./test-real local iphonefix-diag-15Pro AmboUITests/PictureTests
import XCTest

@MainActor
final class PictureTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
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

    // MARK: tests

    /// Read to the end and back: the picture is there the moment its row is made again. In the simulator the old reload
    /// (the preview on disk, decoded again) beat XCTest's read, so this passed before the fix too; the test below is
    /// the one that failed, and the phone's log shows the row made again (phone.picture.cached).
    func testPictureShownAtOnceAfterScrollingBack() {
        let pic = openAtPicture()
        leavePicture()
        nearPicture(pic)
        let (shown, ms) = backToPicture(pic)
        XCTAssertTrue(shown, "the picture, not the grey placeholder, \(ms) ms after its row came back")
    }

    /// The same while the Mac is not reached (its copy stopped; on a phone: back from the background, Wi-Fi gone a
    /// moment): what the phone already had is shown, not a grey box until the Mac answers.
    func testPictureShownWhileMacIsAway() throws {
        let pic = openAtPicture()
        leavePicture()
        try bridge("down")
        // The phone sees its socket close: the transcript stays, the live state goes.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let (shown, ms) = backToPicture(pic, fast: true)
        try bridge("up")
        XCTAssertTrue(shown, "the picture, not the grey placeholder, \(ms) ms after its row came back, the Mac away")
    }

    // MARK: helpers

    /// Opens the chat (at its end, as every chat opens), scrolls up to the picture and waits until it has loaded.
    private func openAtPicture() -> XCUIElement {
        app.showChatRow("Picture long chat").tap()   // ChatRows.swift
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Answer 30.")).firstMatch
            .waitForExistence(timeout: 15), "opens at the end")
        let pic = app.descendants(matching: .any)["picture-Wide.png"].firstMatch
        for _ in 0..<30 where !whole(pic) { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(whole(pic), "scrolled up to the picture")
        wait(30, "the picture loaded the first time") { colourful(pic) }
        return pic
    }

    /// To the end with the jump button: thirty long answers away, the picture's row is out of the lazy stack.
    private func leavePicture() {
        let jump = app.buttons["jumpToBottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "the jump button once away from the end")
        jump.tap()
        wait(10, "at the end") { !jump.exists }
        // iOS 27 takes the far rows out of the lazy stack at the next move of the feed, not at the jump's end (measured
        // 2026-12-17: 14 text views after the jump, 9 after a nudge; a chat of 310 messages never held more than 42).
        app.swipeDown(velocity: .slow)
        app.swipeUp(velocity: .slow)
        wait(10, "the picture's row left the transcript") { !app.descendants(matching: .any)["picture-Wide.png"].exists }
    }

    /// Fast swipes up to the sixth answer, a few screens below the picture, its row not yet made again.
    private func nearPicture(_ pic: XCUIElement) {
        let sixth = app.textViews.matching(NSPredicate(format: "value BEGINSWITH 'Answer 6.'")).firstMatch
        for _ in 0..<30 where !onScreen(sixth) { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(onScreen(sixth), "near the picture")
    }

    /// Scrolls up until the picture is wholly in sight (fast swipes, or drags of a third of the screen with no momentum) and
    /// reads it at once: whether it is drawn, and how long after the move that brought it the read came (XCTest's own
    /// query and screenshot take part of that).
    private func backToPicture(_ pic: XCUIElement, fast: Bool = false) -> (Bool, Int) {
        let w = app.windows.firstMatch
        for _ in 0..<40 {
            if fast {
                app.swipeDown(velocity: .fast)
            } else {
                let from = w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                from.press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68)))
            }
            let t = Date()
            if whole(pic) {
                let shown = colourful(pic)
                return (shown, Int(Date().timeIntervalSince(t) * 1000))
            }
        }
        XCTFail("the picture never came back on screen")
        return (false, 0)
    }

    /// Asks test-real (its bridge folder) for `name` and waits until it is done.
    private func bridge(_ name: String) throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        let req = URL(fileURLWithPath: dir).appendingPathComponent(name + ".req")
        let done = URL(fileURLWithPath: dir).appendingPathComponent(name + ".done")
        try? FileManager.default.removeItem(at: done)
        try Data().write(to: req)
        wait(60, "test-real did \(name)") { FileManager.default.fileExists(atPath: done.path) }
    }

    private func wait(_ timeout: TimeInterval, _ what: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("timed out: \(what)")
    }

    /// Wholly in sight, below the navigation bar (whose material greys what passes under it) and inside the window.
    private func whole(_ e: XCUIElement) -> Bool {
        guard onScreen(e) else { return false }
        let f = e.frame, bar = app.navigationBars.firstMatch.frame
        return f.minY >= bar.maxY && app.windows.firstMatch.frame.contains(f)
    }

    /// Laid out and inside the window.
    private func onScreen(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let f = e.frame
        guard f.minX.isFinite, f.minY.isFinite, !f.isEmpty else { return false }
        return app.windows.firstMatch.frame.contains(CGPoint(x: f.midX, y: f.midY))
    }
}

/// The picture is drawn, not its placeholder: more than 1 % of its pixels are strongly coloured (the placeholder is a
/// grey fill with a grey symbol, light or dark, so none of its pixels are).
@MainActor private func colourful(_ e: XCUIElement) -> Bool {
    guard e.exists, let cg = e.screenshot().image.cgImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = ctx.data else { return false }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    let p = data.bindMemory(to: UInt8.self, capacity: cg.width * cg.height * 4)
    var coloured = 0
    for i in stride(from: 0, to: cg.width * cg.height * 4, by: 4) {
        let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2])
        if max(r, g, b) - min(r, g, b) > 80 { coloured += 1 }
    }
    return coloured * 100 > cg.width * cg.height
}
