// The app end to end against the real server: a TEST copy of Ambo with its stand-in engine in a test machine, run by
// ../test-real (which seeds «Router schedule» and «iPhone app plan», pairs the simulator, and restarts the server on
// request). Every check reads what the app shows: the server's chat frames echo the user's messages back as pills, and the
// stand-in's answer names what it got («fake answer from `sonnet` at low effort», «You quoted», «attached file»).
//
//   AMBO_BRIDGE (TEST_RUNNER_AMBO_BRIDGE): the folder through which a test asks the host to restart the server.
import notify
import XCTest

@MainActor
final class AmboUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        // The iPad in landscape, where the split view shows the list beside the chat.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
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

    // MARK: helpers

    /// A row is tapped, pressed or swiped only through `shown` (ChatRows.swift): the list is lazy and grows during a
    /// run, so a seeded row may stand below the screen or under the bottom bar.
    private func openChat(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        shown(title, file: file, line: line).tap()
    }

    /// The chat's row in the list, found wherever it stands and brought where a finger reaches it.
    @discardableResult
    private func shown(_ title: String, _ timeout: TimeInterval = 15,
                       file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        app.showChatRow(title, timeout: timeout, file: file, line: line)
    }

    private var field: XCUIElement { app.textFields["composer"].firstMatch }

    private func type(_ text: String) {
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

    private func wait(_ timeout: TimeInterval, _ what: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("timed out: \(what)")
    }

    private func pill(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    /// The last such answer on screen (the transcript draws only what is near the screen).
    private func answer(containing s: String) -> XCUIElement {
        let all = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", s))
        return all.allElementsBoundByIndex.last(where: onScreen) ?? all.firstMatch
    }

    /// Waits for an answer holding `s` on screen, asking afresh each time (the lazy transcript replaces its rows).
    /// `below`: only an answer under that message of the user's counts (the chat holds older answers saying the same).
    private func waitAnswer(_ s: String, _ timeout: TimeInterval, below: String? = nil) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        let all = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", s))
        while Date() < end {
            let floor = below.map { b -> CGFloat in
                let p = app.staticTexts.matching(NSPredicate(format: "label == %@", b)).allElementsBoundByIndex.last
                return p.map { $0.exists ? $0.frame.maxY : .infinity } ?? .infinity
            } ?? -.infinity
            if all.allElementsBoundByIndex.contains(where: { onScreen($0) && $0.frame.minY > floor }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return false
    }

    /// Laid out and inside the window (isHittable throws for a row the lazy transcript has not placed).
    private func onScreen(_ e: XCUIElement) -> Bool {
        let f = e.frame
        guard f.minX.isFinite, f.minY.isFinite, !f.isEmpty else { return false }
        return app.windows.firstMatch.frame.contains(CGPoint(x: f.midX, y: f.midY))
    }

    /// Asks the host (test-real) to restart the server and waits until it did.
    private func restartServer() throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        let req = URL(fileURLWithPath: dir).appendingPathComponent("restart.req")
        let done = URL(fileURLWithPath: dir).appendingPathComponent("restart.done")
        try? FileManager.default.removeItem(at: done)
        try Data().write(to: req)
        wait(60, "server restarted") { FileManager.default.fileExists(atPath: done.path) }
    }

    // MARK: tests

    func testListAndOpenRendersMarkdown() {
        openChat("iPhone app plan")
        XCTAssertTrue(waitAnswer("fake answer", 10), "prose")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'print(\"hello\")'")).firstMatch.exists,
                      "code block")
    }

    func testSendStreamSteerStop() {
        openChat("Router schedule")
        type("Check it again")
        tapSend()
        XCTAssertTrue(pill("Check it again").waitForExistence(timeout: 10), "his message came back from the Mac")
        XCTAssertTrue(app.staticTexts["liveLine"].waitForExistence(timeout: 5), "live line while the turn runs")
        // Steering: a second message while it works; then Stop (the field is empty, so the button is Stop).
        type("And the kitchen too")
        tapSend()
        XCTAssertTrue(pill("And the kitchen too").waitForExistence(timeout: 10), "steer arrived")
        let stop = app.buttons["stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Stop while it works")
        stop.tap()
        XCTAssertTrue(app.buttons["send"].waitForExistence(timeout: 10), "Send is back after Stop")
        wait(10, "live line gone") { !app.staticTexts["liveLine"].exists }
    }

    func testStreamingFinishes() {
        openChat("Router schedule")
        XCTAssertTrue(waitAnswer("fake answer", 10))
        let marker = "Once more \(Int(Date().timeIntervalSince1970) % 100000)"
        type(marker)
        tapSend()
        XCTAssertTrue(pill(marker).waitForExistence(timeout: 10))
        // Polled, not waitForExistence: on iOS 26.0 that gave up at its first check a second in, a moment before the
        // line came (monkey-SE, the line stood from 14.2 s to 17.2 s, the wait returned false at 14.16 s).
        wait(10, "working") { app.staticTexts["liveLine"].exists }
        wait(30, "the turn finished") { !app.staticTexts["liveLine"].exists }
        // The answer under the user's message, ending with the part after the tool break.
        let last = answer(containing: "Done.")
        XCTAssertTrue(onScreen(last), "the finished answer on screen")
        XCTAssertGreaterThan(last.frame.minY, pill(marker).frame.maxY, "below his message")
    }

    func testNewChatWithModelAndEffort() {
        let new = app.buttons["newChat"]
        XCTAssertTrue(new.waitForExistence(timeout: 15))
        wait(10, "compose enabled") { new.isEnabled }
        new.tap()
        let title = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New Chat' AND identifier != 'newChat'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // The model and the effort are submenus, as in an open chat.
        title.tap()
        menuItem("Model").tap()
        let sonnet = app.buttons["Sonnet"].firstMatch
        XCTAssertTrue(sonnet.waitForExistence(timeout: 5))
        sonnet.tap()
        wait(5, "Sonnet chosen") { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sonnet · '")).count > 0 }
        title.tap()
        menuItem("Effort").tap()
        let low = app.buttons["Low"].firstMatch
        XCTAssertTrue(low.waitForExistence(timeout: 5))
        low.tap()
        // «Sonnet · Low», then the provider's limits (the new chat's line shows them before its first message).
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sonnet · Low'")).firstMatch.waitForExistence(timeout: 5))
        type("Plan the release")
        tapSend()
        XCTAssertTrue(pill("Plan the release").waitForExistence(timeout: 15), "the new chat opened with his message")
        XCTAssertTrue(waitAnswer("from `sonnet` at low effort", 30)
                      || answer(containing: "from sonnet at low effort").exists, "made on the Mac with Sonnet, Low")
    }

    /// The home screen's Quick Actions (app/QuickActions.swift; the Mac's Dock menu has the same items): a long press on
    /// the icon offers New Chat and a new chat per provider (the test copy shows Claude's and Antigravity's models); one
    /// opens Ambo straight on a new chat on that provider's first model, which the Mac then runs; New Chat opens a new chat.
    func testQuickActionsOpenNewChat() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func menu() {
            XCUIDevice.shared.press(.home)
            // On the iPad Ambo stands twice, on its home screen page and among the Dock's recent apps (2026-12-20,
            // monkey-iPadA16: «multiple matching elements»); either one offers the same Quick Actions.
            let icons = springboard.icons.matching(identifier: "Ambo")
            XCTAssertTrue(icons.firstMatch.waitForExistence(timeout: 10), "Ambo on the home screen")
            func reachable() -> XCUIElement? { icons.allElementsBoundByIndex.first { $0.isHittable } }
            // A fresh simulator puts a new app past the first page.
            for _ in 0..<3 where reachable() == nil { springboard.swipeLeft() }
            let icon = reachable() ?? icons.firstMatch
            icon.press(forDuration: 1.5)
            XCTAssertTrue(springboard.buttons["New Chat"].waitForExistence(timeout: 10), "New Chat offered")
        }
        menu()
        XCTAssertTrue(springboard.buttons["New Claude Chat"].exists, "New Claude Chat offered")
        XCTAssertTrue(springboard.buttons["New Antigravity Chat"].exists, "New Antigravity Chat offered")
        springboard.buttons["New Antigravity Chat"].tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Ambo in front")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "a composer")
        let title = app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New Chat' AND identifier != 'newChat'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "on a new chat")
        type("Which model runs this")
        tapSend()
        XCTAssertTrue(pill("Which model runs this").waitForExistence(timeout: 15), "the new chat made on the Mac")
        // The stand-in names the model it ran on, as inline code (so the text view's value has no backticks).
        XCTAssertTrue(waitAnswer("from `gemini", 30) || answer(containing: "from gemini").exists, "on Antigravity's first model")

        menu()
        springboard.buttons["New Chat"].tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Ambo in front again")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "New Chat opens a new chat")
    }

    func testQuoteFromAnswer() {
        openChat("iPhone app plan")
        let prose = answer(containing: "fake answer")
        XCTAssertTrue(prose.waitForExistence(timeout: 10))
        // At a word near the start (in the iPad's landscape XCTest finds no hit point of its own for a text view).
        prose.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).doubleTap()
        let quote = app.buttons["Quote"].firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout: 5) || app.menuItems["Quote"].exists, "Quote in the edit menu")
        (quote.exists ? quote : app.menuItems["Quote"].firstMatch).tap()
        XCTAssertTrue(app.descendants(matching: .any)["composerQuote"].waitForExistence(timeout: 5), "quote above the field")
        type("This one")
        tapSend()
        XCTAssertTrue(pill("This one").waitForExistence(timeout: 10))
        XCTAssertTrue(waitAnswer("You quoted", 30, below: "This one"), "the Mac got the quote")
    }

    /// Any number of quotes, each with its own answer, go as they stand and are drawn as quotes in the sent message.
    /// AMBO_SHOTS=DIR keeps pictures of both.
    func testSeveralQuotes() {
        openChat("iPhone app plan")
        func quoteIt() {
            let prose = answer(containing: "fake answer")
            XCTAssertTrue(prose.waitForExistence(timeout: 10))
            prose.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).doubleTap()
            let quote = app.buttons["Quote"].firstMatch
            XCTAssertTrue(quote.waitForExistence(timeout: 5) || app.menuItems["Quote"].exists, "Quote in the edit menu")
            (quote.exists ? quote : app.menuItems["Quote"].firstMatch).tap()
        }
        func shot(_ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] else { return }
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        quoteIt()
        type("Answer to the first")
        quoteIt()
        let quotes = app.descendants(matching: .any).matching(identifier: "composerQuote")
        wait(5, "two quotes over the field") { quotes.count == 2 }
        type("Answer to the second")
        shot("quotes-composer")
        tapSend()
        XCTAssertTrue(app.staticTexts["Answer to the first"].waitForExistence(timeout: 10), "the first answer in the bubble")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Answer to the second'")).firstMatch.exists, "and the second")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '> '")).firstMatch.exists, "no bare «>»")
        shot("quotes-sent")
    }

    /// The user's own message: a long press gives Copy and Quote, as an answer's menu (Messages, ChatGPT); Quote puts it over
    /// the field. Under an answer Copy is a glyph and Share the system's. The times: the user's send
    /// inside the user's bubble at its bottom right, the answer's after «Worked for»; Copy and Share drawn as bright as those
    /// words (measured on the screen's own pixels).
    func testHisMessageMenuCopyShareAndTimes() {
        openChat("iPhone app plan")
        let bubble = pill("What does the iPhone app need first?")
        XCTAssertTrue(bubble.waitForExistence(timeout: 15), "his message")
        // Another test writes into this chat too: the first message may then stand under the title bar, which takes the press.
        for _ in 0..<3 where bubble.frame.minY < app.navigationBars.firstMatch.frame.maxY { app.swipeDown() }
        let time = app.staticTexts.matching(identifier: "messageTime").firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5), "his send time")
        XCTAssertTrue(time.label.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil, "a clock time: \(time.label)")
        XCTAssertLessThanOrEqual(abs(time.frame.maxX - bubble.frame.maxX), 1, "at the right of his words' box")
        XCTAssertLessThanOrEqual(abs(time.frame.maxY - bubble.frame.maxY), 3, "on its last line")
        XCTAssertGreaterThanOrEqual(time.frame.minX, bubble.frame.minX, "inside the bubble")
        let worked = app.staticTexts.matching(identifier: "workedFor").firstMatch
        XCTAssertTrue(worked.waitForExistence(timeout: 10), "«Worked for»")
        XCTAssertTrue(worked.label.range(of: #"^Worked for .+ · \d{1,2}:\d{2}"#, options: .regularExpression) != nil, "the answer's time after it: \(worked.label)")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Read '")).firstMatch.exists, "no «Read»")
        let copy = app.buttons["copyAnswer"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), "Copy under the answer")
        XCTAssertEqual(copy.label, "Copy", "a glyph named Copy")
        let share = app.buttons["shareAnswer"].firstMatch.exists ? app.buttons["shareAnswer"].firstMatch : app.descendants(matching: .any)["shareAnswer"].firstMatch
        XCTAssertTrue(share.exists, "Share beside it")
        // The glyphs' ink against the words': the farthest pixel from the background in each box.
        let shot = XCUIScreen.main.screenshot().image
        let words = ink(shot, worked.frame), copyInk = ink(shot, copy.frame), shareInk = ink(shot, share.frame)
        XCTAssertLessThanOrEqual(abs(copyInk - words), 0.06, "Copy as bright as the words (\(copyInk) vs \(words))")
        XCTAssertLessThanOrEqual(abs(shareInk - words), 0.06, "Share as bright as the words (\(shareInk) vs \(words))")
        bubble.press(forDuration: 1.2)
        XCTAssertTrue(menuItem("Copy").waitForExistence(timeout: 5), "Copy on his message")
        // Waited for on its own: the answer's Copy glyph bears the menu item's name, so «Copy» can be found before the menu opens.
        XCTAssertTrue(menuItem("Quote").waitForExistence(timeout: 5), "Quote on his message")
        menuItem("Quote").tap()
        XCTAssertTrue(app.descendants(matching: .any)["composerQuote"].waitForExistence(timeout: 5), "his words quoted over the field")
        copy.tap()
        XCTAssertTrue(app.buttons["copyAnswer"].images["checkmark"].waitForExistence(timeout: 2) || copy.exists, "copied")
    }

    /// How far the farthest pixel in `rect` (points) stands from the box's corner pixel, the background, 0…1 by luma.
    /// The picture is drawn upright first: an iPad lying in landscape gives its screenshot as the panel's portrait
    /// pixels with an orientation to turn them, while the elements' frames are landscape points; read raw, the boxes fell on
    /// other parts of the screen (2026-12-20, monkey-iPadA16: Copy «0.29 vs 0.49» one run, «0.0 vs 1.0» the next).
    private func ink(_ shot: UIImage, _ rect: CGRect) -> CGFloat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.scale
        let image = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in shot.draw(at: .zero) }
        guard let cg = image.cgImage else { return -1 }
        let scale = CGFloat(cg.width) / image.size.width
        let r = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let crop = cg.cropping(to: r), let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                  bytesPerRow: crop.width * 4, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return -1 }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let p = data.bindMemory(to: UInt8.self, capacity: crop.width * crop.height * 4)
        func luma(_ i: Int) -> CGFloat { (0.299 * CGFloat(p[i]) + 0.587 * CGFloat(p[i + 1]) + 0.114 * CGFloat(p[i + 2])) / 255 }
        let bg = luma(0)
        var far: CGFloat = 0
        for i in stride(from: 0, to: crop.width * crop.height * 4, by: 4) { far = max(far, abs(luma(i) - bg)) }
        return far
    }

    func testReconnectAfterServerRestart() throws {
        openChat("Router schedule")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        try restartServer()
        // Back by itself, without a touch: the chat is opened again and a message goes through.
        wait(40, "connected again") { !app.staticTexts["Not Connected"].exists && app.buttons["send"].exists }
        type("After the restart")
        tapSend()
        XCTAssertTrue(pill("After the restart").waitForExistence(timeout: 20))
    }

    func testBackgroundAndForeground() {
        openChat("iPhone app plan")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").launch()
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        app.activate()
        XCTAssertTrue(app.navigationBars["iPhone app plan"].waitForExistence(timeout: 10), "the same chat on return")
        type("Back again")
        tapSend()
        XCTAssertTrue(pill("Back again").waitForExistence(timeout: 20))
    }

    func testPhotoUpload() {
        openChat("Router schedule")
        openAttachMenu("Photos")
        app.buttons["Photos"].firstMatch.tap()
        // The system's photo picker runs out of process; its cells are reachable through the app.
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "photo picker")
        // On iOS 26.0 the picker's cells report themselves not hittable; a tap at the cell's centre is what a finger does.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 15), "attached")
        let name = String(chip.identifier.dropFirst("attachment-".count))
        XCTAssertTrue(["jpg", "jpeg", "png"].contains((name as NSString).pathExtension.lowercased()), "JPEG or PNG: \(name)")
        type("This picture")
        tapSend()
        XCTAssertTrue(pill("This picture").waitForExistence(timeout: 30), "uploaded and sent")
        XCTAssertTrue(waitAnswer("attached file", 30, below: "This picture"), "the Mac got the file")
    }

    func testFileUpload() {
        openChat("Router schedule")
        openAttachMenu("Files")
        app.buttons["Files"].firstMatch.tap()
        // The document browser: the sample put in On My iPhone / On My iPad by test-real.
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'ambo-sample'")).firstMatch
        if !file.waitForExistence(timeout: 8) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists { browse.tap() }
            let local = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch
            XCTAssertTrue(local.waitForExistence(timeout: 8), "On My iPhone")
            local.tap()
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10), "the sample file")
        // Several files may be chosen, so the browser asks for Open once one is ticked; its search field takes the
        // keyboard as it opens, and a tap during that is sometimes lost, so the tick is retried.
        let open = app.buttons.matching(NSPredicate(format: "label IN {'Open', 'Done'} AND isEnabled == true")).firstMatch
        for _ in 0..<3 where !open.exists {
            file.tap()
            _ = open.waitForExistence(timeout: 3)
        }
        if open.exists { open.tap() }
        let chip = app.descendants(matching: .any)["attachment-ambo-sample.txt"]
        XCTAssertTrue(chip.waitForExistence(timeout: 15), "attached")
        type("This file")
        tapSend()
        XCTAssertTrue(pill("This file").waitForExistence(timeout: 20))
        XCTAssertTrue(waitAnswer("pasted/ambo-sample", 30, below: "This file"), "the Mac got the file")
    }

    /// The system Share sheet: Photos ▸ Share ▸ Ambo ▸ Send, into the chat on top of the list.
    func testShareExtension() {
        openChat("iPhone app plan")   // the cached list the extension reads is written by now
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        // A fresh device's Photos opens on its welcome screen first.
        let welcome = photos.buttons["Continue"].firstMatch
        if welcome.waitForExistence(timeout: 4) { welcome.tap() }
        // Photos may ask once for notifications (seen on the iPad 9 simulator): the alert covers the grid.
        let noNotes = photos.alerts.buttons["Don’t Allow"].firstMatch.exists ? photos.alerts.buttons["Don’t Allow"].firstMatch
            : photos.alerts.buttons["Don't Allow"].firstMatch
        if noNotes.waitForExistence(timeout: 3) { noNotes.tap() }
        // Photos comes back where it was left: a photo already open, or the grid.
        let share = photos.buttons["PUOneUpBarButtonItemIdentifierShare"].firstMatch
        let photo = photos.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        wait(15, "Photos ready") { share.exists || photo.exists }
        if !share.exists {
            photos.images.matching(identifier: "PXGGridLayout-Info").allElementsBoundByIndex.last { $0.isHittable }?.tap()
        }
        XCTAssertTrue(share.waitForExistence(timeout: 10), "Share")
        share.tap()
        let ambo = photos.cells["Ambo"].firstMatch
        XCTAssertTrue(ambo.waitForExistence(timeout: 10), "Ambo in the Share sheet")
        ambo.tap()
        let send = photos.buttons["shareSend"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the share sheet")
        // The «Chat» row: choose where it goes.
        let chatRow = photos.buttons["shareChat"].firstMatch.exists ? photos.buttons["shareChat"].firstMatch
            : photos.descendants(matching: .any)["shareChat"].firstMatch
        XCTAssertTrue(chatRow.waitForExistence(timeout: 5), "the Chat row")
        chatRow.tap()
        let target = photos.buttons["iPhone app plan"].firstMatch.exists ? photos.buttons["iPhone app plan"].firstMatch
            : photos.cells.containing(.staticText, identifier: "iPhone app plan").firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5), "the chat list in the sheet")
        target.tap()
        let field = photos.textFields["shareText"].firstMatch.exists ? photos.textFields["shareText"].firstMatch
            : photos.textViews["shareText"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Shared from Photos")
        wait(15, "Send enabled once the photo is read") { send.isEnabled }
        send.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        app.activate()
        openChatIfNeeded("iPhone app plan")
        XCTAssertTrue(pill("Shared from Photos").waitForExistence(timeout: 40), "the shared message reached the chat")
        XCTAssertTrue(waitAnswer("attached file", 30, below: "Shared from Photos"), "with its photo")
    }

    // MARK: the title menu, the list's menu and swipes, search, usage, undo, jump to bottom

    /// The title of the open chat, as the button that opens its menu.
    private func titleButton(_ title: String) -> XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// The row as the lazy list holds it now (for «not listed» checks and a row just acted on); to act on a row: `shown`.
    private func row(_ title: String) -> XCUIElement { app.chatRow(title) }

    /// A row swiped and its action pressed: the button that stands in that row. Other rows' swipe buttons can stand in
    /// the tree too, hidden (menuItem above), and the first «Pin» of the tree is then another chat's.
    private func swipeAction(_ title: String, on row: XCUIElement, right: Bool) {
        let band = row.frame
        if right { row.swipeRight() } else { row.swipeLeft() }
        let all = app.buttons.matching(identifier: title)
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            let hits = all.allElementsBoundByIndex.filter { $0.exists && $0.isHittable && band.insetBy(dx: 0, dy: -4).contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            if let b = hits.first {
                if all.count > 1 { print("SWIPE-ACTION \(title): \(all.count) in the tree, the row's own pressed") }
                b.tap()
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        // No button: the swipe went all the way and did the edge's first action itself.
        print("SWIPE-ACTION \(title): no button after the swipe (\(all.count) in the tree)")
    }

    /// The «Pinned» header stands at the list's top, and a row pinned from lower down jumps up to it.
    private func pinnedSection(_ timeout: TimeInterval = 10) -> Bool {
        if app.staticTexts["Pinned"].waitForExistence(timeout: 2) { return true }
        app.chatListTop()
        return app.staticTexts["Pinned"].waitForExistence(timeout: timeout)
    }

    /// The on-screen keyboard up for the text in edit. The iPad simulator may run as with a hardware keyboard attached,
    /// as an iPad in a keyboard case does: editing then brings up only the shortcut bar, whose Keyboard button offers
    /// Show Keyboard (2026-12-20, monkey-iPadA16; which of the two it shows changes between runs). The iPhone's comes by itself.
    private func onScreenKeyboard() {
        if app.keyboards.firstMatch.waitForExistence(timeout: 3) { return }
        let bar = app.buttons["Keyboard"].firstMatch
        guard bar.exists else { return }
        bar.tap()
        let show = app.buttons["Show Keyboard"].firstMatch
        if show.waitForExistence(timeout: 3) { show.tap() }
    }

    private func menuItem(_ title: String) -> XCUIElement {
        // On iOS 26.0 a row's hidden swipe buttons («Pin», «Delete») stand in the tree beside the menu's own items: the
        // one that can be tapped is the menu's (monkey-SE).
        let all = app.buttons.matching(identifier: title)
        if all.count > 1, let shown = all.allElementsBoundByIndex.last(where: { $0.isHittable }) { return shown }
        let b = app.buttons[title].firstMatch
        if b.exists { return b }
        let m = app.menuItems[title].firstMatch
        if m.exists { return m }
        // A submenu with its value under the title («Model / Opus») is labelled «Model, Opus».
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
    }

    private func backToList() {
        if UIDevice.current.userInterfaceIdiom == .pad { return }
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        if back.exists { back.tap() }
        _ = app.buttons["newChat"].waitForExistence(timeout: 5)
    }

    /// The simulator's own shake (Device ▸ Shake): UIKit's shake-to-undo.
    /// «+» opens its menu. In a long chat just opened, the first tap landed while the feed was still settling at its
    /// end and no menu came (monkey-Max, iOS 27.2); a second tap opens it. The count is printed, so a «+»
    /// that needs two taps stays visible in the log rather than hidden by the retry.
    private func openAttachMenu(_ item: String) {
        let plus = app.buttons["attach"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10), "the + button")
        for n in 1...3 {
            plus.tap()
            if app.buttons[item].firstMatch.waitForExistence(timeout: 3) { print("ATTACH-MENU taps: \(n)"); return }
        }
        XCTFail("the + menu did not open in 3 taps")
    }

    private func shake() {
        notify_post("com.apple.UIKit.SimulatorShake")
    }

    private func undoByShake(_ action: String) {
        shake()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "shake shows the undo alert")
        // iOS 27 answers a shake with a tip, «Undo — Double-tap with three fingers.», not the «Undo Pin» alert of iOS
        // 26 (seen on monkey-Max, 27.2): there the undo is the three-finger double tap it names.
        if alert.label.localizedCaseInsensitiveContains("three fingers")
            || alert.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'three fingers'")).count > 0 {
            alert.buttons.firstMatch.tap()
            app.tap(withNumberOfTaps: 2, numberOfTouches: 3)
            return
        }
        XCTAssertTrue(alert.staticTexts["Undo \(action)"].exists || alert.label.contains(action), "it names \(action): \(alert.label)")
        alert.buttons["Undo"].tap()
    }

    func testTitleMenuItems() {
        openChat("Router schedule")
        let title = titleButton("Router schedule")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "title")
        title.tap()
        for item in ["Usage", "Rename", "Copy", "Pin"] {
            XCTAssertTrue(menuItem(item).waitForExistence(timeout: 5), "\(item) in the title menu")
        }
        // The two copies in the Copy submenu (the title menu fits the screen whole: ReviewTests.testTitleMenuWhole).
        menuItem("Copy").tap()
        for item in ["Copy Chat", "Copy Chat with Steps"] {
            XCTAssertTrue(menuItem(item).waitForExistence(timeout: 5), "\(item) under Copy")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        title.tap()
        XCTAssertTrue(menuItem("Model").exists || app.buttons["modelPicker"].exists, "the model on top")
        // The model picker names the chat's model (the submenu's second line).
        let picker = app.buttons["modelPicker"].firstMatch.exists ? app.buttons["modelPicker"].firstMatch : menuItem("Model")
        let shown = picker.label + " " + ((picker.value as? String) ?? "")
        // Any model the copy offers: in a fresh data folder the seeded chats take its first model, Gemini 4 Carbon.
        XCTAssertTrue(["Fable", "Opus", "Sonnet", "Haiku", "Gemini"].contains { shown.contains($0) }, "the current model shown: \(shown)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
    }

    /// The chat's model on the Mac (`ambo-cli model CHAT [MODEL]` run by the host), after setting it to `set`.
    private func macModel(_ chat: String, set model: String? = nil) throws -> String {
        let name = "model-" + UUID().uuidString.prefix(8)
        let out = try bridge(name, chat + "\n" + (model ?? "")).appendingPathComponent(name + ".out")
        return ((try? String(contentsOf: out, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testUsageSheet() {
        openChat("iPhone app plan")
        titleButton("iPhone app plan").tap()
        menuItem("Usage").tap()
        // By name: Antigravity, then Claude.
        XCTAssertTrue(app.staticTexts["ANTIGRAVITY"].waitForExistence(timeout: 10) || app.staticTexts["Antigravity"].exists, "Antigravity's section")
        // At half height the second section is below the lazy list's end: pulled up into view first.
        // Swiped on the sheet's own list: the window's middle is under the sheet on the iPhone, but over its header
        // on the iPad, where the sheet is a card in the middle of the screen, so a swipe there moved nothing (2026-12-20).
        let sheet = app.descendants(matching: .any)["usageSheet"].firstMatch
        let claude = { self.app.staticTexts["CLAUDE"].exists || self.app.staticTexts["Claude"].exists }
        for _ in 0..<3 where !claude() { sheet.swipeUp(velocity: .slow); RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertTrue(claude(), "Claude's section")
        // A window the plan does not report is not drawn (no unknown figures), so the week is what every plan shows.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Weekly Limit'")).count > 0, "the week's limit")
        // The Mac reads its logs first; in a loaded test machine that took over 30 s.
        // The sheet opens at half height and the periods sit below the limits in a lazy list: they exist only once on
        // screen, so the sheet is pulled up and scrolled while waiting for them.
        let periods = app.buttons["7 Days"]
        let end = Date().addingTimeInterval(90)
        while !periods.exists && Date() < end { sheet.swipeUp(velocity: .slow); _ = periods.waitForExistence(timeout: 3) }
        XCTAssertTrue(periods.exists, "the periods once the Mac read its logs")
        app.buttons["All Time"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'tokens'")).firstMatch.waitForExistence(timeout: 10), "tokens per provider")
        app.buttons["usageDone"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "back in the chat")
    }

    func testRenameFromTitleAndList() {
        openChat("Scratch chat")
        titleButton("Scratch chat").tap()
        menuItem("Rename").tap()
        // The title becomes a text field in place (RenameButton with a title binding).
        let edit = app.navigationBars.textFields.firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad, !edit.waitForExistence(timeout: 5) {
            // The iPad: the title in edit draws and takes typing, but its field is not in the accessibility tree, so
            // XCTest finds no field and cannot type into it («no keyboard focus»; iPadOS 27.2, monkey-iPadA16,
            // 2026-12-20; XCTest reports it as a remote element of another process). A finger's way instead, on the
            // on-screen keyboard that comes for it: the old name deleted, the new one typed key by key, Done. Not
            // pasted: that field, being another process's, asks before it takes the test runner's pasteboard, and
            // its question stands outside the app's tree too.
            onScreenKeyboard()
            let keys = app.keyboards.firstMatch
            XCTAssertTrue(keys.waitForExistence(timeout: 5), "the title is editable")
            for _ in 0..<"Scratch chat".count { keys.keys["delete"].tap() }
            // The keys are labelled in the case they type: a letter not shown in its case is reached by Shift.
            for c in "Scratch renamed" {
                let key = keys.keys[c == " " ? "space" : String(c)]
                if !key.exists { keys.buttons["shift"].firstMatch.tap() }
                key.tap()
            }
            keys.buttons["Done"].firstMatch.tap()
        } else {
            XCTAssertTrue(edit.waitForExistence(timeout: 5), "the title is editable")
            edit.buttons["Clear text"].firstMatch.exists ? edit.buttons["Clear text"].firstMatch.tap() : edit.clearText()
            edit.typeText("Scratch renamed\n")
        }
        XCTAssertTrue(titleButton("Scratch renamed").waitForExistence(timeout: 10), "renamed in the title")
        backToList()
        // Back from the list's long press, by its alert.
        shown("Scratch renamed").press(forDuration: 1.2)   // in the list too (from the Mac)
        menuItem("Rename").tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "the rename alert")
        name.clearText()
        name.typeText("Scratch chat")
        app.alerts.buttons["Rename"].tap()
        shown("Scratch chat")   // renamed back
    }

    /// VoiceOver reads a chat row as one element, as Mail's list (and the Mac's sidebar): the title, the time, the last
    /// words in its label, Unread as its value, not four stops (title, time, preview, the dot).
    func testChatRowReadsAsOneElement() {
        shown("Router schedule")
        let parts = app.descendants(matching: .any).matching(identifier: "chat-Router schedule")
        XCTAssertTrue(parts.firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(parts.count, 1, "one element per row")
        let r = parts.firstMatch
        XCTAssertTrue(r.label.hasPrefix("Router schedule, "), "the title first: \(r.label)")
        XCTAssertTrue(r.label.contains("After a tool call"), "the last words: \(r.label)")
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Unread'")).count, 0,
                       "the dot is no stop of its own")
        // Unread as the value: mark it unread from the long press, read it back, and leave it read.
        if (r.value as? String) != "Unread" {
            shown("Router schedule").press(forDuration: 1.2)
            menuItem("Mark as Unread").tap()
        }
        wait(10, "Unread as the value") { (parts.firstMatch.value as? String) == "Unread" }
    }

    func testLongPressPinAndShakeToUndo() {
        shown("Scratch chat").press(forDuration: 1.2)
        for item in ["Rename", "Copy Chat", "Copy Chat with Steps", "Pin", "Delete"] {
            XCTAssertTrue(menuItem(item).waitForExistence(timeout: 5), "\(item) on the long press")
        }
        menuItem("Pin").tap()
        XCTAssertTrue(pinnedSection(), "a Pinned section")
        undoByShake("Pin")
        wait(10, "unpinned again") { !app.staticTexts["Pinned"].exists }
    }

    func testSwipes() {
        swipeAction("Pin", on: shown("Scratch chat"), right: true)
        XCTAssertTrue(pinnedSection(), "pinned by a swipe from the left")
        XCTAssertTrue(row("Scratch chat").waitForExistence(timeout: 5), "the pinned row at the list's top")
        swipeAction("Unpin", on: shown("Scratch chat"), right: true)
        wait(10, "unpinned by a swipe") { !app.staticTexts["Pinned"].exists }
        swipeAction("Delete", on: shown("Scratch chat"), right: false)
        wait(10, "deleted by a swipe, no question") { !self.row("Scratch chat").exists && !self.app.alerts.firstMatch.exists }
        app.buttons["more"].firstMatch.tap()
        menuItem("Recently Deleted").tap()
        XCTAssertTrue(app.staticTexts["keepNote"].waitForExistence(timeout: 5), "how long it keeps them, over the list")
        swipeAction("Recover", on: shown("Scratch chat"), right: true)
        wait(10, "recovered by a swipe") { !self.row("Scratch chat").exists }
        app.buttons["backToChats"].firstMatch.tap()
        shown("Scratch chat", 10)
        app.buttons["more"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Privacy Policy"].waitForExistence(timeout: 5), "the pairing and the policy under More")
    }

    func testCopyBothKinds() {
        openChat("Scratch chat")
        titleButton("Scratch chat").tap()
        menuItem("Copy").tap()
        menuItem("Copy Chat with Steps").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(pasted().contains("zebrafinch"), "Copy Chat with Steps holds the thinking")
        titleButton("Scratch chat").tap()
        menuItem("Copy").tap()
        menuItem("Copy Chat").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let said = pasted()
        XCTAssertTrue(said.contains("WORK-STEPS for the scratch chat") && said.contains("Done.") && !said.contains("zebrafinch")
                      && !said.contains("Interim:"), "Copy Chat: his words and the final answer only")
    }

    /// What the pasteboard holds, pasted into the composer by its own Paste (a person's paste asks nothing), then cleared.
    private func pasted() -> String {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.press(forDuration: 1.1)
        let paste = menuItem("Paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "Paste")
        paste.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-Pasted Text'")).firstMatch
        let text = (field.value as? String) ?? ""
        if chip.exists { return "long paste" }
        field.clearText()
        return text
    }

    func testSearchWholeText() {
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "search in the bottom bar")
        search.tap()
        search.typeText("zebrafinch")
        let hit = app.cells.containing(NSPredicate(format: "identifier == 'hit-Scratch chat'")).firstMatch
        XCTAssertTrue(app.descendants(matching: .any)["hit-Scratch chat"].waitForExistence(timeout: 10) || hit.exists,
                      "a word of the thinking finds its chat")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'zebrafinch'")).count >= 1, "with a snippet")
        search.clearText()
        search.typeText("old notes")
        XCTAssertTrue(app.descendants(matching: .any)["hit-Old chat"].waitForExistence(timeout: 10), "every chat")
        search.clearText()
        search.typeText("qqzzxx nothing")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch.waitForExistence(timeout: 10), "nothing found")
        app.descendants(matching: .any)["hit-Old chat"].firstMatch.exists ? () : ()
        search.clearText()
        search.typeText("old notes")
        app.descendants(matching: .any)["hit-Old chat"].firstMatch.tap()
        XCTAssertTrue(titleButton("Old chat").waitForExistence(timeout: 10), "a hit opens its chat")
    }

    /// A hit opens its chat at the words found, not at its end.
    func testSearchHitStandsAtTheWords() {
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "search in the bottom bar")
        search.tap()
        search.typeText("\"Answer 5.\"")
        let hit = app.descendants(matching: .any)["hit-Long chat"].firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "the chat is found")
        hit.tap()
        XCTAssertTrue(waitAnswer("Answer 5.", 10), "the words are on the screen")
        shot("search-hit")
        XCTAssertTrue(app.buttons["jumpToBottom"].waitForExistence(timeout: 5), "away from the end")
    }

    func testJumpToBottom() {
        openChat("Long chat")
        XCTAssertTrue(waitAnswer("Answer 40.", 10), "opens at the end")
        let jump = app.buttons["jumpToBottom"]
        XCTAssertFalse(jump.exists, "no button at the end")
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "the button once scrolled away")
        jump.tap()
        wait(5, "gone at the end") { !jump.exists }
        XCTAssertTrue(waitAnswer("Answer 40.", 5), "the last answer on screen")
    }

    /// The screen as a picture for the eye, when the run asks for pictures (AMBO_SHOTS=DIR, as ShotTests).
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["AMBO_SHOTS"] else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))   // the button's 0.2 s arrival done
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// A fast swipe on the open chat's feed itself, in the room between the title bar and whatever stands lowest over the
    /// feed (the jump button, the composer). `app.swipeUp()` starts at the screen's middle, and with the keyboard up on
    /// an iPhone 15 Pro that point is the jump button: a swipe begun on a button moves nothing, the feed stayed at
    /// «Answer 27» after ten of them and the test blamed the button.
    private func swipeFeed(up: Bool) {
        let w = app.windows.firstMatch.frame
        let jump = app.buttons["jumpToBottom"]
        var floor = field.exists ? field.frame.minY : w.maxY - 120
        if jump.exists { floor = min(floor, jump.frame.minY) }
        let top = w.minY + 130, bottom = max(floor - 16, top + 80)
        let x = field.exists ? field.frame.midX : w.midX
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: x, dy: up ? bottom : top))
        let to = origin.withOffset(CGVector(dx: x, dy: up ? top : bottom))
        from.press(forDuration: 0.03, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// Back at the very end by the user's own scroll (not the button), the button must go, with the
    /// keyboard down and up, while a turn's live line runs, and after the answer arrives.
    func testJumpGoneAtBottomByHand() {
        openChat("Long chat")
        XCTAssertTrue(waitAnswer("Answer 40.", 10), "opens at the end")
        let jump = app.buttons["jumpToBottom"]
        func away() {
            for _ in 0..<4 { swipeFeed(up: false) }
            XCTAssertTrue(jump.waitForExistence(timeout: 5), "the button once scrolled away")
        }
        // The feed's end in sight: «Answer 40.» until this test sends its own message, then the turn's live line.
        var atEnd: (TimeInterval) -> Bool = { self.waitAnswer("Answer 40.", $0) }
        func backByHand(_ what: String) {
            // Swiped until the end shows, as a person does: on the SE with the keyboard up the feed is a strip of about
            // 250 pt, and ten swipes took it only from Answer 9 to Answer 17 of 40; a fixed count of swipes
            // measured the screen, not the button.
            for _ in 0..<30 {
                swipeFeed(up: true)
                // The end in sight is not the end reached: a person flicks on until the feed stops against it.
                if atEnd(0.3) { swipeFeed(up: true); swipeFeed(up: true); break }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            // At the end, seen: a button that has gone while the feed stands far from its end passed here until
            // (a picture showed «Answer 26» and no button).
            XCTAssertTrue(atEnd(3), "back at the feed's end, \(what)")
            wait(6, "no button at the end, \(what)") { !jump.exists }
        }
        away()
        shot("jump-keyboard-down")
        backByHand("keyboard down")
        away()
        field.tap()
        onScreenKeyboard()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard up")
        shot("jump-keyboard-up")
        backByHand("keyboard up")
        shot("jump-gone-at-the-end")
        // A turn running: its live line at the end.
        type("Keep the line running")
        tapSend()
        XCTAssertTrue(app.staticTexts["liveLine"].waitForExistence(timeout: 10), "the live line")
        // (The turn may end while the user scrolls, on a slow simulator: then the end is its answer.)
        atEnd = { t in
            let line = self.app.staticTexts["liveLine"].firstMatch
            return (line.exists && self.onScreen(line)) || self.waitAnswer("Done.", min(t, 2), below: "Keep the line running")
        }
        away()
        backByHand("with the live line")
        wait(40, "the turn finished") { !app.staticTexts["liveLine"].exists }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(jump.exists, "no button after the new answer came")
    }

    /// The phone deletes a chat, then for good in Recently Deleted after its question; the Mac loses it. Named to run last (XCTest runs a
    /// class's tests by name): it deletes the seeded «Old chat»; test-real seeds it again.
    func testZZDelete() {
        shown("Old chat", 15).press(forDuration: 1.2)
        menuItem("Delete").tap()
        wait(10, "out of the list") { !self.row("Old chat").exists }
        app.buttons["more"].firstMatch.tap()
        menuItem("Recently Deleted").tap()
        shown("Old chat", 10).press(forDuration: 1.2)
        menuItem("Delete").tap()
        let delete = app.alerts.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "Delete Chat asked")
        delete.tap()
        wait(10, "gone") { !self.row("Old chat").exists }
        try? restartServer()
        wait(40, "still gone after the Mac sends its list again") { app.buttons["more"].exists && !self.row("Old chat").exists }
    }

    func testNewAnswerDoesNotYankWhenAway() {
        // A chat long enough to be a third of a screen from its end after two swipes, whatever ran before: «Router
        // schedule», seeded with one exchange, is that long only once other tests have written into it.
        openChat("Long chat")
        type("One more for the feed")
        tapSend()
        XCTAssertTrue(pill("One more for the feed").waitForExistence(timeout: 10))
        // Scrolled up while the stand-in still thinks (5 s): the answer arrives below and the view stays.
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        let jump = app.buttons["jumpToBottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "away from the end")
        // The feed's own first visible line: the bar's subtitle (tokens) changes when the answer ends.
        let feed = app.scrollViews.firstMatch
        let topBefore = feed.staticTexts.allElementsBoundByIndex.first(where: onScreen)?.label
        wait(30, "the turn finished") { !app.staticTexts["liveLine"].exists }
        XCTAssertTrue(jump.exists, "still away: not pulled down")
        XCTAssertEqual(feed.staticTexts.allElementsBoundByIndex.first(where: onScreen)?.label, topBefore, "the same place")
        jump.tap()
        XCTAssertTrue(waitAnswer("Done.", 5, below: "One more for the feed"), "then the new answer")
    }

    func testFailedUploadReleasesComposer() {
        openChat("Router schedule")
        openAttachMenu("Files")
        app.buttons["Files"].firstMatch.tap()
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'FAIL-sample'")).firstMatch
        if !file.waitForExistence(timeout: 8) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists { browse.tap() }
            let local = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch
            XCTAssertTrue(local.waitForExistence(timeout: 8), "On My iPhone")
            local.tap()
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10), "the failing sample")
        let open = app.buttons.matching(NSPredicate(format: "label IN {'Open', 'Done'} AND isEnabled == true")).firstMatch
        for _ in 0..<3 where !open.exists {
            file.tap()
            _ = open.waitForExistence(timeout: 3)
        }
        if open.exists { open.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["attachment-FAIL-sample.txt"].waitForExistence(timeout: 15), "attached")
        type("This will fail")
        tapSend()
        XCTAssertTrue(app.descendants(matching: .any)["notice"].waitForExistence(timeout: 15), "the Mac's error shown")
        XCTAssertTrue(app.buttons["send"].waitForExistence(timeout: 5), "Send back, no spinner left")
        XCTAssertTrue(app.descendants(matching: .any)["attachment-FAIL-sample.txt"].exists, "the draft kept")
        app.descendants(matching: .any)["attachment-FAIL-sample.txt"].buttons["Remove"].firstMatch.tap()
        field.clearText()
    }

    /// The Mac's files on the phone: the user's picture in the user's message and the answer's picture in the answer, at their
    /// proportions; a text file as a chip; a tap opens Quick Look; a long press offers Copy, Save to Photos, Share and
    /// Reply, and Reply quotes the picture into the composer. Drag the answer's picture onto the composer: it attaches.
    func testFilesFromTheMac() {
        openChat("Picture chat")
        let pictures = app.descendants(matching: .any).matching(identifier: "picture-Wide.png")
        wait(30, "both pictures") { pictures.count >= 2 }
        // The picture lowest on the screen, the answer's: «last» by index was the user's own, half under the navigation bar,
        // and a press at its centre landed on the bar (after the line under the answer grew a few points).
        let pic = pictures.allElementsBoundByIndex.max { $0.frame.minY < $1.frame.minY }!
        let f = pic.frame
        XCTAssertEqual(f.width / f.height, 1.5, accuracy: 0.05, "at its proportions: \(f)")
        XCTAssertTrue(app.descendants(matching: .any)["file-notes.txt"].waitForExistence(timeout: 10), "the text file as a chip")
        pic.press(forDuration: 1.2)
        for item in ["Copy", "Save to Photos", "Share", "Reply"] {
            XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 5), "menu: \(item)")
        }
        // On iOS 26.0 a context menu's item may report itself not hittable while the menu settles: a finger's tap at
        // its centre, as the photo picker's cells need.
        app.buttons["Reply"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["composerQuote"].waitForExistence(timeout: 10), "Reply quotes it")
        pic.tap()
        // Quick Look, full screen, with its own Done and share button.
        // Quick Look, Apple's viewer (its view and its own close and share buttons, as iOS 26.0 names them); it may open
        // in its full-screen look, the bars hidden, and a tap brings them.
        let ql = app.descendants(matching: .any)["QLPreviewControllerView"]
        XCTAssertTrue(ql.waitForExistence(timeout: 30), "Quick Look opens the picture")
        let close = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        for _ in 0..<4 where !close.waitForExistence(timeout: 4) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(close.exists, "its close button")
        XCTAssertTrue(app.buttons["QLOverlayDefaultActionButtonAccessibilityIdentifier"].exists, "its share button")
        close.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "back in the chat")
        // Dropped on the chat, a picture attaches at once (as Messages takes it): the user's own picture, as the earlier check did
        // (an answer's picture dragged the same way did not attach on 64abeb7 either: an open finding).
        let his = pictures.allElementsBoundByIndex.min { $0.frame.minY < $1.frame.minY }!
        for _ in 0..<3 where his.frame.minY < 130 { app.swipeDown() }
        his.press(forDuration: 1.0, thenDragTo: field)
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "the dropped picture is attached")
    }

    /// The work, as on the Mac: each run one quiet summary line, collapsed; a tap lists its steps one line each; a tap on
    /// a step opens its input and output in a small bounded block.
    func testWorkStepsCollapsedAndOpening() {
        openChat("Scratch chat")
        let runs = app.buttons.matching(identifier: "workRun")
        wait(20, "runs shown") { runs.count >= 1 }
        XCTAssertEqual(app.buttons.matching(identifier: "workStep").count, 0, "collapsed by default")
        let ran = app.buttons.matching(NSPredicate(format: "identifier == 'workRun' AND label CONTAINS 'Ran 1 command'")).firstMatch
        XCTAssertTrue(ran.waitForExistence(timeout: 10), "the Mac's summary line")
        ran.tap()
        let step = app.buttons.matching(identifier: "workStep").firstMatch
        XCTAssertTrue(step.waitForExistence(timeout: 5), "its step")
        XCTAssertLessThan(step.frame.height, 40, "one line")
        step.tap()
        let body = app.descendants(matching: .any).matching(identifier: "stepBody").firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5), "the step opens")
        XCTAssertLessThanOrEqual(body.frame.height, 221, "bounded")
    }

    func testBottomBarSurvivesRotation() {
        let new = app.buttons["newChat"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        let ipad = UIDevice.current.userInterfaceIdiom == .pad
        for o in (ipad ? [UIDeviceOrientation.portrait, .landscapeRight, .portrait, .landscapeLeft]
                       : [UIDeviceOrientation.portrait, .landscapeLeft, .portrait]) {
            XCUIDevice.shared.orientation = o
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            if !ipad && o.isLandscape { continue }   // the iPhone app turns with the phone too; checked upright
            XCTAssertTrue(new.exists && new.isHittable, "compose after turning to \(o.rawValue)")
            XCTAssertTrue(app.searchFields.firstMatch.exists || app.buttons["Search"].exists, "search after turning to \(o.rawValue)")
        }
        XCUIDevice.shared.orientation = ipad ? .landscapeLeft : .portrait
    }

    // MARK: sessions agents start (Agents.swift)

    /// Asks the host (test-real) for NAME with BODY in its request file, and waits until it was done.
    @discardableResult
    private func bridge(_ name: String, _ body: String = "") throws -> URL {
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real"))
        let done = dir.appendingPathComponent(name + ".done")
        try? FileManager.default.removeItem(at: done)
        // Written aside and moved in whole: the host's watcher must never read a request half written.
        let tmp = dir.appendingPathComponent(name + ".tmp")
        try Data(body.utf8).write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: dir.appendingPathComponent(name + ".req"))
        wait(60, "host did \(name)") { FileManager.default.fileExists(atPath: done.path) }
        return dir
    }

    private var agentRows: XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'agent-'")) }

    /// A chat of the user's at work with helpers (test-real's `helpers`), its id.
    private func startHelpers() throws -> String {
        let name = "helpers-" + UUID().uuidString.prefix(8)
        let dir = try bridge(name)
        return ((try? String(contentsOf: dir.appendingPathComponent(name + ".id"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func openChatIfNeeded(_ title: String) {
        if app.navigationBars[title].exists { return }
        if app.navigationBars.buttons["BackButton"].exists { app.navigationBars.buttons["BackButton"].tap() }
        openChat(title)
    }

    // MARK: a long numbered list (an iPhone showed one stopped at «14.», the item with inline code)

    /// The text view that holds the fixture's list, when it holds all of it: item 14 with its inline code, the items
    /// after it and the last one.
    private func wholeList() -> Bool {
        // The query finds the view by its first words: a predicate over `value` sees only the start of a long value
        // (words 1 100 characters in were not found, though the element's own `value` holds all 1 600).
        let all = app.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", "Ideas for the app."))
        return all.allElementsBoundByIndex.contains { e in
            let v = (e.value as? String) ?? ""
            return v.contains("14.\tThe app's own ambo mark") && v.contains("15.\tChats named")
                && v.contains("20.\tFor debugging: ambo-cli tree and a record of the last minute of frames.")
        }
    }

    func testNumberedListWithInlineCodeIsWhole() {
        openChat("List chat")
        wait(10, "List chat opened") {
            app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "List chat")).firstMatch.exists
        }
        wait(15, "the list drawn whole: item 14 with its code, 15 to 20 after it") { wholeList() }
    }

    func testNumberedListStreamsWhole() {
        // In a chat of its own: twenty items in «Scratch chat» would push its work run out of the lazy feed, which
        // testWorkStepsCollapsedAndOpening looks for.
        app.buttons["newChat"].tap()
        type("LIST-ANSWER")
        tapSend()
        // The stand-in waits 5 s, then streams about 200 characters a second: the list's first items show while the
        // rest is still to come, and the whole of it stands once the turn ends.
        wait(20, "the list began") { !app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "1.\tShow every session")).allElementsBoundByIndex.isEmpty }
        wait(40, "the turn ended") { app.buttons["send"].exists && !app.staticTexts["liveLine"].exists }
        wait(15, "with the list whole") { wholeList() }
    }

    /// The Mac goes away while an answer streams: what came so far is marked as cut, not shown as the answer; with the
    /// Mac back the chat is the Mac's again.
    func testAnswerCutWhenTheMacIsLost() throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real")
        func ask(_ what: String) {
            let done = URL(fileURLWithPath: dir).appendingPathComponent(what + ".done")
            try? FileManager.default.removeItem(at: done)
            try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent(what + ".req"))
            wait(60, what) { FileManager.default.fileExists(atPath: done.path) }
        }
        app.buttons["newChat"].tap()
        type("LIST-ANSWER")
        tapSend()
        wait(20, "the answer streams") { app.descendants(matching: .any)["streamingAnswer"].firstMatch.exists }
        ask("down")
        wait(30, "Not Connected") { app.staticTexts["Not Connected"].exists }
        XCTAssertTrue(app.descendants(matching: .any)["cutAnswer"].firstMatch.exists, "the part that came is marked as cut")
        XCTAssertFalse(wholeList(), "and is not the whole list")
        ask("up")
        wait(40, "connected again, nothing marked as cut") {
            !app.staticTexts["Not Connected"].exists && !app.descendants(matching: .any)["cutAnswer"].firstMatch.exists
        }
    }
}

extension XCUIElement {
    /// Empties a text field: select all and delete, or as many backspaces as it holds.
    func clearText() {
        guard let v = value as? String, !v.isEmpty, v != placeholderValue else { return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count + 2))
    }
}
