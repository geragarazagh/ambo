// The iPhone findings of the second code review (2026-12-13, review2) and two of the first round's iPhone fixes, each
// held by a check that failed on the build before its fix (the first round's M3 and M9 were only built then). Run
// through ../test-real like AmboUITests; it seeds «Timed chat» and «Pill chat» for these. testAgentStaysReadOnlyOffline
// needs the copy's chat frame held back and says so to the test:
//   ./test-real local DEVICE AmboUITests/Review2Tests/testAgentStaysReadOnlyOffline AMBO_CHAT_DELAY=3
// with AMBO_COPY_ENV="AMBO_REMOTE_CHAT_DELAY=3"; it skips itself otherwise.
import XCTest

@MainActor
final class Review2Tests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    /// What a test changed on the host and must put back however it ended («up» after «down», «chats-back»), so a
    /// failure leaves the next test a working copy.
    private var putBack: [String] = []

    /// A failed test leaves the screen as it was in /tmp/ambo-ios-fail, to look at.
    override func tearDown() async throws {
        if (testRun?.failureCount ?? 0) + (testRun?.unexpectedExceptionCount ?? 0) > 0 {
            let dir = URL(fileURLWithPath: "/tmp/ambo-ios-fail")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
        }
        for b in putBack.reversed() { _ = try? bridge(b) }
    }

    // MARK: review2 H3

    /// The phone's copies of the Mac's files gone (iOS purges Caches while the app lives) and the pictures in memory
    /// dropped (a memory warning): a picture scrolled back to is fetched again, not shown broken for the rest of the run.
    func testPictureAfterCachePurge() throws {
        app.showChatRow("Picture long chat").tap()   // ChatRows.swift
        XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Answer 30.")).firstMatch
            .waitForExistence(timeout: 15), "opens at the end")
        let pic = app.descendants(matching: .any)["picture-Wide.png"].firstMatch
        for _ in 0..<30 where !whole(pic) { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(whole(pic), "scrolled up to the picture")
        wait(30, "the picture loaded the first time") { colourful(pic) }
        let jump = app.buttons["jumpToBottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "the jump button once away from the end")
        jump.tap()
        // iOS 27 takes far rows out at the feed's next move, not at the jump's end (PictureTests).
        app.swipeDown(velocity: .slow)
        app.swipeUp(velocity: .slow)
        wait(10, "the picture's row left the transcript") { !app.descendants(matching: .any)["picture-Wide.png"].exists }
        try bridge("purge-files")
        try bridge("memwarn")
        pause(1)
        for _ in 0..<40 where !whole(pic) { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(whole(pic), "back at the picture")
        let end = Date().addingTimeInterval(20)
        while !colourful(pic), Date() < end { pause(0.5) }
        XCTAssertTrue(colourful(pic), "the picture fetched again, not its broken placeholder")
    }

    // MARK: review2 M2, M3

    /// New Chat from the home screen over an open New Antigravity Chat puts it back on the user's default model.
    func testQuickActionNewChatResetsModel() {
        let compose = app.buttons["newChat"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        wait(20, "compose on") { compose.isEnabled }
        compose.tap()
        let def = modelInSubtitle(20)
        XCTAssertFalse(def.isEmpty, "a new chat's model")
        // The other provider's first model (the copy's default follows the last chat started on it).
        let other = def.hasPrefix("Gemini") ? "New Claude Chat" : "New Antigravity Chat"
        quickAction(other)
        wait(10, "on the other provider's first model") { self.modelInSubtitle(1).hasPrefix("Gemini") != def.hasPrefix("Gemini") }
        quickAction("New Chat")
        wait(10, "New Chat on his default model again (it reads \(modelInSubtitle(1)))") { self.modelInSubtitle(1) == def }
    }

    /// A Quick Action at a cold launch, the Mac not reached: New Chat's limits come under its title once it is (they
    /// were asked while the phone was offline and never again).
    func testNewChatLimitsAfterColdLaunch() throws {
        try bridge("down")
        app.terminate()
        quickAction("New Chat")
        XCTAssertTrue(titleButton("New Chat").waitForExistence(timeout: 15), "on a new chat")
        try bridge("up")
        XCTAssertFalse(modelInSubtitle(90).isEmpty, "the Mac's models came")
        let limits = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'week '")).firstMatch
        XCTAssertTrue(limits.waitForExistence(timeout: 15), "the limits under the title")
    }

    /// New Antigravity Chat (or Claude's, the default being Antigravity's) at a cold launch, left before the Mac answered:
    /// Compose later opens a plain New Chat on the user's default model, not on that provider.
    func testQuickActionAskNotKeptAfterLeaving() throws {
        let compose = app.buttons["newChat"]
        wait(20, "compose on") { compose.isEnabled }
        compose.tap()
        let def = modelInSubtitle(20)
        XCTAssertFalse(def.isEmpty, "a new chat's model")
        let other = def.hasPrefix("Gemini") ? "New Claude Chat" : "New Antigravity Chat"
        try bridge("down")
        app.terminate()
        quickAction(other)
        XCTAssertTrue(titleButton("New Chat").waitForExistence(timeout: 15), "on a new chat")
        backToList()
        try bridge("up")
        wait(90, "connected again") { compose.isEnabled }
        compose.tap()
        wait(20, "Compose's New Chat on his default (it reads \(modelInSubtitle(1)))") { self.modelInSubtitle(1) == def }
    }

    // MARK: review2 M8

    /// Compose in Edit Pins opens New Chat (the list there is not bound to the selection), and the mode ends.
    func testComposeFromEditPins() {
        app.buttons["edit"].tap()
        menuItem("Edit Pins").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pinToggle-'")).firstMatch.waitForExistence(timeout: 5), "in Edit Pins")
        let compose = app.buttons["newChat"]
        wait(10, "compose on") { compose.isEnabled }
        compose.tap()
        XCTAssertTrue(titleButton("New Chat").waitForExistence(timeout: 10), "New Chat opened")
        backToList()
        XCTAssertTrue(app.buttons["edit"].waitForExistence(timeout: 5), "the list back out of Edit Pins")
    }

    /// A Quick Action while Select Chats is on opens New Chat.
    func testQuickActionFromSelectChats() {
        app.buttons["edit"].tap()
        menuItem("Select Chats").tap()
        XCTAssertTrue(app.buttons["readBulk"].waitForExistence(timeout: 5), "in Select Chats")
        quickAction("New Chat")
        XCTAssertTrue(titleButton("New Chat").waitForExistence(timeout: 10), "New Chat opened")
    }

    // MARK: review M1, L2 (iPhone parts)

    /// «Worked for» and the answer's time as the Mac counts it: after a 25-minute wait on helpers the answer's own time
    /// (:26), not the send's (:00); with a steer at :05, the first send plus the turn (:06), not the steer plus it (:11); a
    /// turn that ends on work has its time too. Test-real seeds the chat (minutes in UTC; whole-hour zones keep them).
    func testWorkedTimesAsTheMac() {
        openChat("Timed chat")
        let lines = app.staticTexts.matching(identifier: "workedFor")
        func label(_ prefix: String) -> String {
            for _ in 0..<8 {
                // The system's time format puts a narrow no-break space (U+202F) before AM/PM: read as a space.
                if let l = lines.allElementsBoundByIndex.first(where: { $0.label.hasPrefix(prefix) }) {
                    return l.label.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
                }
                app.swipeDown(velocity: .slow)
            }
            return ""
        }
        let wait = label("Worked for 45s"), steer = label("Worked for 6m"), work = label("Worked for 12s")
        XCTAssertTrue(wait.hasSuffix(":26 AM") || wait.hasSuffix(":26 PM") || wait.hasSuffix(":26"), "after a wait, the answer's time: \(wait)")
        XCTAssertTrue(steer.range(of: #":06( [AP]M)?$"#, options: .regularExpression) != nil, "with a steer, the first send plus the turn: \(steer)")
        XCTAssertTrue(work.range(of: #"^Worked for 12s · \d{1,2}:00"#, options: .regularExpression) != nil, "a turn ending on work, with its time: \(work)")
    }

    /// The user's send time on a message of files alone (under them) and of a quote alone; under a quote wider than the user's reply,
    /// in the bubble's corner, not after the user's short words.
    func testSendTimesOnFilesAndQuotes() {
        openChat("Pill chat")
        let times = app.staticTexts.matching(identifier: "messageTime")
        func nearest(_ e: XCUIElement) -> XCUIElement? {
            times.allElementsBoundByIndex.filter { $0.frame.minY >= e.frame.minY - 2 }.min { $0.frame.minY < $1.frame.minY }
        }
        let chip = app.descendants(matching: .any)["file-notes.txt"].firstMatch
        for _ in 0..<6 where !chip.exists { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "the message of a file alone")
        let underChip = nearest(chip)
        XCTAssertNotNil(underChip, "a time on the message of a file alone")
        if let t = underChip { XCTAssertLessThan(t.frame.minY - chip.frame.maxY, 30, "right under the file: \(t.frame) vs \(chip.frame)") }

        let alone = app.staticTexts["Quote: A quoted line on its own, nothing typed under it"].firstMatch
        XCTAssertTrue(alone.waitForExistence(timeout: 10), "the message of a quote alone")
        let underQuote = nearest(alone)
        XCTAssertNotNil(underQuote, "a time on the message of a quote alone")
        if let t = underQuote {
            XCTAssertLessThan(t.frame.minY - alone.frame.maxY, 30, "under the quote: \(t.frame) vs \(alone.frame)")
            XCTAssertGreaterThanOrEqual(t.frame.minY, alone.frame.maxY - 1, "not over the quote's words")
        }

        let wide = app.staticTexts["Quote: This quote is much wider than the two letters of the reply under it"].firstMatch
        let ok = app.staticTexts.matching(NSPredicate(format: "label == 'ok'")).firstMatch
        XCTAssertTrue(wide.waitForExistence(timeout: 10) && ok.exists, "the short reply under a wide quote")
        let t = nearest(ok)
        XCTAssertNotNil(t, "its time")
        if let t {
            XCTAssertGreaterThanOrEqual(t.frame.maxX, wide.frame.maxX - 1, "at the bubble's right, under the quote's end: time \(t.frame), quote \(wide.frame)")
            XCTAssertLessThanOrEqual(abs(t.frame.maxY - ok.frame.maxY), 3, "on the reply's line")
        }
    }

    // MARK: review M7 (iPhone part)

    // MARK: review M3, M9 (first round, iPhone)

    /// Copy under an answer answers a tap anywhere in a 44-point band (well above its 15-point glyph), and a second
    /// Copy keeps the check mark its full time from the second tap.
    func testCopyUnderAnswerTapRoomAndTimer() {
        openChat("iPhone app plan")
        let copy = app.buttons["copyAnswer"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), "Copy under the answer")
        pause(2.5)
        let rest = copy.screenshot().image
        // 16 points above the glyph's centre: outside its own ~15-point box, inside the 44-point band.
        copy.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: -16)).tap()
        pause(0.6)
        XCTAssertGreaterThan(difference(copy.screenshot().image, rest), 0.02, "a tap 16 points above the glyph copies (the check mark shows)")
        pause(2.5)
        XCTAssertLessThan(difference(copy.screenshot().image, rest), 0.02, "and the glyph comes back")
        copy.tap()
        pause(1.0)
        copy.tap()
        pause(1.0)
        // 2.0 s after the first tap (its 1.6 s are over), 1.0 s after the second: still the check mark.
        XCTAssertGreaterThan(difference(copy.screenshot().image, rest), 0.02, "the second Copy keeps the check mark")
        pause(1.5)
        XCTAssertLessThan(difference(copy.screenshot().image, rest), 0.02, "then the glyph")
    }

    // MARK: helpers

    private var field: XCUIElement { app.textFields["composer"].firstMatch }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func wait(_ timeout: TimeInterval, _ what: @autoclosure () -> String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            pause(0.25)
        }
        XCTFail("timed out: \(what())")
    }

    private func openChat(_ title: String) { app.showChatRow(title).tap() }   // ChatRows.swift

    private func titleButton(_ title: String) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != 'newChat'", title)).firstMatch
    }

    private func menuItem(_ title: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: title)
        if all.count > 1, let shown = all.allElementsBoundByIndex.last(where: { $0.isHittable }) { return shown }
        let b = app.buttons[title].firstMatch
        if b.exists { return b }
        let m = app.menuItems[title].firstMatch
        if m.exists { return m }
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
    }

    private func backToList() {
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        if back.exists { back.tap() }
        _ = app.buttons["newChat"].waitForExistence(timeout: 5)
    }

    /// The model's name at the head of a new chat's line under its title («Sonnet · Low · …»); "" while there is none.
    private func modelInSubtitle(_ timeout: TimeInterval) -> String {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            for t in app.navigationBars.staticTexts.allElementsBoundByIndex where t.exists {
                let l = t.label
                if l != "New Chat", !l.isEmpty { return l.components(separatedBy: " · ").first ?? l }
            }
            pause(0.3)
        } while Date() < end
        return ""
    }

    /// A long press on Ambo's icon on the home screen and one of its Quick Actions.
    private func quickAction(_ title: String) {
        XCUIDevice.shared.press(.home)
        let icon = springboard.icons["Ambo"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10), "Ambo on the home screen")
        for _ in 0..<3 where !icon.isHittable { springboard.swipeLeft() }
        icon.press(forDuration: 1.5)
        let item = springboard.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(title) offered")
        item.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "Ambo in front")
    }

    /// The bridge to test-real (the host): `name.req` with `body`, waited on until the host has done it.
    @discardableResult private func bridge(_ name: String, _ body: String = "") throws -> URL {
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real"))
        let done = dir.appendingPathComponent(name + ".done")
        try? FileManager.default.removeItem(at: done)
        // Written aside and moved in whole: the host's watcher must never read a request half written.
        let tmp = dir.appendingPathComponent(name + ".tmp")
        try Data(body.utf8).write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: dir.appendingPathComponent(name + ".req"))
        wait(90, "host did \(name)") { FileManager.default.fileExists(atPath: done.path) }
        if name == "down" { putBack.append("up") }
        if name == "chats-away" { putBack.append("chats-back") }
        if name == "up" || name == "chats-back" { putBack.removeAll { $0 == name } }
        return dir
    }

    /// Wholly in sight, below the navigation bar and inside the window.
    private func whole(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let f = e.frame
        guard f.minX.isFinite, f.minY.isFinite, !f.isEmpty else { return false }
        return f.minY >= app.navigationBars.firstMatch.frame.maxY && app.windows.firstMatch.frame.contains(f)
    }
}

/// The picture is drawn, not its placeholder: more than 1 % of its pixels strongly coloured (PictureTests).
@MainActor private func colourful(_ e: XCUIElement) -> Bool {
    guard e.exists, let p = pixels(e.screenshot().image) else { return false }
    var coloured = 0
    for i in stride(from: 0, to: p.bytes.count, by: 4) {
        let r = Int(p.bytes[i]), g = Int(p.bytes[i + 1]), b = Int(p.bytes[i + 2])
        if max(r, g, b) - min(r, g, b) > 80 { coloured += 1 }
    }
    return coloured * 100 > p.count
}

/// How far two shots of one small element differ: the mean of the channels' differences, 0...1 (sizes apart: 1).
private func difference(_ a: UIImage, _ b: UIImage) -> Double {
    guard let x = pixels(a), let y = pixels(b), x.bytes.count == y.bytes.count, x.count > 0 else { return 1 }
    var sum = 0
    for i in 0..<x.bytes.count where i % 4 != 3 { sum += abs(Int(x.bytes[i]) - Int(y.bytes[i])) }
    return Double(sum) / Double(x.count * 3 * 255)
}

private func pixels(_ image: UIImage) -> (bytes: [UInt8], count: Int)? {
    guard let cg = image.cgImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
    let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
        guard let ctx = CGContext(data: buf.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return true
    }
    return ok ? (bytes, cg.width * cg.height) : nil
}
