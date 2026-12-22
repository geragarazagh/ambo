// Pictures of every screen for a look against Apple's own apps (nothing asserted beyond reaching each), against the
// real server through ../test-real:  ./test-real mac-27b DEVICE AmboUITests/ShotTests AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
import XCTest

@MainActor
final class ShotTests: XCTestCase {
    func testShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let ipad = UIDevice.current.userInterfaceIdiom == .pad
        if ipad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        if !ipad { shot("1-list") }
        app.cells.containing(.any, identifier: "chat-iPhone app plan").firstMatch.tap()
        pause(2)
        shot(ipad ? "1-split" : "2-chat")
        // Streaming: shot while the live line runs, then again as text comes in.
        let field = app.textFields["composer"].firstMatch
        _ = field.waitForExistence(timeout: 5)
        field.tap()
        field.typeText("Check it again")
        app.buttons["send"].tap()
        let sent = Date()
        _ = app.staticTexts["liveLine"].waitForExistence(timeout: 5)
        pause(1)
        shot("3-working")
        // The stand-in thinks 5 s (test-real), then streams for about 1.5 s.
        pause(max(0, 5.6 - Date().timeIntervalSince(sent)))
        shot("4-streaming")
        pause(4)
        // Composer with a quote and a photo.
        let window = app.windows.firstMatch.frame
        let prose = app.textViews.matching(NSPredicate(format: "value CONTAINS 'fake answer'")).allElementsBoundByIndex
        prose.last { e in let f = e.frame; return f.minY.isFinite && window.contains(CGPoint(x: f.midX, y: f.midY)) }?
            .coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).doubleTap()
        pause(1)
        shot("5-quote-menu")
        (app.buttons["Quote"].firstMatch.exists ? app.buttons["Quote"].firstMatch : app.menuItems["Quote"].firstMatch).tap()
        app.buttons["attach"].tap()
        app.buttons["Photos"].firstMatch.tap()
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        _ = photo.waitForExistence(timeout: 10)
        photo.tap()
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        pause(2)
        field.tap()
        field.typeText("Why this one?")
        pause(1)
        shot("6-composer")
        // New chat with the model menu open.
        if !ipad { app.navigationBars.buttons["BackButton"].firstMatch.tap() }
        pause(1)
        app.buttons["newChat"].tap()
        pause(1)
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New Chat' AND identifier != 'newChat'")).firstMatch.tap()
        pause(1)
        shot("7-new-chat-menu")
    }

    /// Recently Deleted: a chat deleted by a swipe, the list, its row's long press, the chat open there. Puts the chat back.
    func testShotsDeleted() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        func shot(_ name: String) {
            pause(1)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        let app = XCUIApplication()
        app.launch()
        let row = app.cells.containing(.any, identifier: "chat-Scratch chat").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.swipeLeft(velocity: .slow)
        pause(0.8)
        if app.buttons["Delete"].firstMatch.exists { app.buttons["Delete"].firstMatch.tap() }
        pause(1)
        app.buttons["more"].firstMatch.tap()
        shot("deleted-1-menu")
        app.buttons["Recently Deleted"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        shot("deleted-2-list")
        row.press(forDuration: 1.2)
        shot("deleted-3-long-press")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        pause(1)
        row.tap()
        shot("deleted-4-open")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        pause(1)
        row.press(forDuration: 1.2)
        app.buttons["Recover"].firstMatch.tap()
        pause(1)
        app.buttons["backToChats"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "back among the chats")
        shot("deleted-5-back")
    }

    /// 2026-12-12: the title menu, usage, the list's long press and swipe, search, the bottom bar, jump to bottom.
    ///   ./test-real mac-27b DEVICE AmboUITests/ShotTests/testShots1212 AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShots1212() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        let only = env["AMBO_SHOT_ONLY"]
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        func item(_ t: String) -> XCUIElement { app.buttons[t].firstMatch.exists ? app.buttons[t].firstMatch : app.menuItems[t].firstMatch }
        func dismissMenu() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.12)).tap(); pause(0.8) }
        func back() {
            if !ipad { let b = app.navigationBars.buttons["BackButton"].firstMatch; if b.exists { b.tap() } }
            pause(1)
        }
        let ipad = UIDevice.current.userInterfaceIdiom == .pad
        if ipad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1.5)
        shot("01-list-bottom-bar")
        if only == "bar" { return }
        if only == "menu" {
            app.cells.containing(.any, identifier: "chat-Router schedule").firstMatch.tap()
            pause(2)
            app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Router schedule'")).firstMatch.tap()
            pause(1)
            shot("06-title-menu")
            return
        }
        if ipad {
            XCUIDevice.shared.orientation = .portrait
            pause(2)
            shot("01b-list-portrait")
            XCUIDevice.shared.orientation = .landscapeLeft
            pause(2)
            shot("01c-list-landscape-again")
        }
        // Long press on a row.
        let scratch = app.cells.containing(.any, identifier: "chat-Scratch chat").firstMatch
        scratch.press(forDuration: 1.2)
        pause(1)
        shot("02-list-long-press")
        dismissMenu()
        // Swipe from the left (pin) and from the right (delete), held open.
        scratch.swipeRight()
        pause(1)
        shot("03-swipe-pin")
        dismissMenu()
        scratch.swipeLeft(velocity: .slow)
        pause(1)
        shot("04-swipe-delete")
        dismissMenu()
        // Search.
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("point")
        pause(2.5)
        shot("05-search-results")
        let close = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', 'close'}")).firstMatch
        if close.exists { close.tap() } else { search.buttons["Clear text"].firstMatch.tap(); app.typeText("\n") }
        pause(1)
        shot("05b-after-search")
        // The title menu and the model submenu.
        app.cells.containing(.any, identifier: "chat-Router schedule").firstMatch.tap()
        pause(2)
        shot("05c-chat")
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Router schedule'")).firstMatch.tap()
        pause(1)
        shot("06-title-menu")
        let picker = app.buttons["modelPicker"].firstMatch.exists ? app.buttons["modelPicker"].firstMatch : item("Model")
        picker.tap()
        pause(1)
        shot("07-model-submenu")
        dismissMenu()
        // Usage.
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Router schedule'")).firstMatch.tap()
        pause(0.8)
        item("Usage").tap()
        _ = app.buttons["7 Days"].waitForExistence(timeout: 30)
        pause(1)
        shot("08-usage-sheet")
        app.swipeUp()
        pause(1)
        shot("09-usage-sheet-large")
        app.buttons["usageDone"].tap()
        pause(1)
        back()
        // Jump to bottom.
        app.cells.containing(.any, identifier: "chat-Long chat").firstMatch.tap()
        pause(2)
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        pause(1.5)
        shot("10-jump-to-bottom")
        back()
    }

    /// Night 2026-12-12: the work as on the Mac (collapsed, a run open, a step open) and the Mac's pictures and files.
    ///   ./test-real mac-27b DEVICE AmboUITests/ShotTests/testShotsPhone2 AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShotsPhone2() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        app.cells.containing(.any, identifier: "chat-Scratch chat").firstMatch.tap()
        _ = app.buttons["workRun"].firstMatch.waitForExistence(timeout: 20)
        pause(2)
        shot("1-work-collapsed")
        app.buttons.matching(NSPredicate(format: "identifier == 'workRun' AND label CONTAINS 'Ran'")).firstMatch.tap()
        pause(1)
        app.buttons.matching(NSPredicate(format: "identifier == 'workRun' AND label CONTAINS 'Thought'")).firstMatch.tap()
        pause(1)
        shot("2-work-runs-open")
        app.buttons.matching(identifier: "workStep").allElementsBoundByIndex.forEach { $0.tap(); pause(0.5) }
        pause(1)
        shot("3-work-steps-open")
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        pause(1)
        app.cells.containing(.any, identifier: "chat-Picture chat").firstMatch.tap()
        _ = app.descendants(matching: .any)["picture-Wide.png"].firstMatch.waitForExistence(timeout: 30)
        pause(3)
        shot("4-files-bottom")
        app.swipeDown()
        pause(2)
        shot("5-files-his-message")
    }

    /// 2026-12-22: «Not Delivered» under a message the agent has not had, from a chat file whose last message is unseen
    /// (AMBO_EXTRA_CHATS holds it, titled «Rename files»).
    ///   AMBO_EXTRA_CHATS=DIR ./test-real local DEVICE AmboUITests/ShotTests/testShotNotDelivered AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShotNotDelivered() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        app.cells.containing(.any, identifier: "chat-Rename files").firstMatch.tap()
        XCTAssertTrue(app.staticTexts["notDelivered"].firstMatch.waitForExistence(timeout: 20), "«Not Delivered» under the message")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-not-delivered.png"))
    }

    /// 2026-12-13 morning: the More menu, the user's message's menu, Copy and Share under an answer.
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testShots1213 AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShots1213() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        app.buttons["more"].firstMatch.tap()
        pause(1)
        shot("1-more-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        pause(0.5)
        app.cells.containing(.any, identifier: "chat-iPhone app plan").firstMatch.tap()
        _ = app.buttons["copyAnswer"].firstMatch.waitForExistence(timeout: 20)
        pause(1.5)
        shot("3-answer-copy-share")
        app.staticTexts["What does the iPhone app need first?"].firstMatch.press(forDuration: 1.2)
        pause(1)
        shot("4-his-message-menu")
    }

    /// 2026-12-13 10:35, the user's pick: the times in the user's bubble and after «Worked for», Copy and Share as bright as it; two
    /// chats of the seeded copy (run once in the light look, once in the dark: `xcrun simctl ui DEVICE appearance`).
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testShotsTimes AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShotsTimes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        for (i, title) in ["iPhone app plan", "Router schedule"].enumerated() {
            app.cells.containing(.any, identifier: "chat-" + title).firstMatch.tap()
            _ = app.buttons["copyAnswer"].firstMatch.waitForExistence(timeout: 20)
            pause(2)
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(i + 1).png"))
            app.navigationBars.buttons.firstMatch.tap()
            pause(1)
        }
    }

    /// 2026-12-13: a chat's helpers (the Mac's Helpers.swift): the sheet from the live line, a helper read only.
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testShotsHelpers AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShotsHelpers() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"], let bridge = env["AMBO_BRIDGE"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        func ask(_ name: String, _ body: String = "") -> String {
            let d = URL(fileURLWithPath: bridge)
            let tmp = d.appendingPathComponent(name + ".tmp")
            try? Data(body.utf8).write(to: tmp)
            try? FileManager.default.moveItem(at: tmp, to: d.appendingPathComponent(name + ".req"))
            let end = Date().addingTimeInterval(60)
            while Date() < end, !FileManager.default.fileExists(atPath: d.appendingPathComponent(name + ".done").path) { pause(0.3) }
            return ((try? String(contentsOf: d.appendingPathComponent(name + ".id"), encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        let id = ask("helpers-shot")
        app.cells.containing(.any, identifier: "chat-Helpers chat").firstMatch.tap()
        _ = app.buttons["liveLine"].waitForExistence(timeout: 20)
        pause(3)
        app.buttons["liveLine"].firstMatch.tap()
        _ = app.navigationBars["Helpers"].waitForExistence(timeout: 5)
        pause(3)
        shot("helpers-sheet")
        app.buttons["helper-Build the iPhone sheet"].firstMatch.tap()
        _ = app.staticTexts["readOnlyLine"].waitForExistence(timeout: 10)
        pause(3)
        shot("helper")
        _ = ask("interrupt-h", id)
    }

    /// Night 2026-12-13, the iPhone review: each screen as a user meets it, with the accessibility tree beside each shot,
    /// for a look against Messages and the model apps at any text size, appearance and width.
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testReview AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testReview() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        let app = XCUIApplication()
        func shot(_ name: String) {
            let base = URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name)")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: base.appendingPathExtension("png"))
            try? app.debugDescription.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        func back() { let b = app.navigationBars.buttons["BackButton"].firstMatch; if b.exists { b.tap() }; pause(1) }
        /// A row, scrolled to: at the largest text sizes only two rows fit the screen.
        func open(_ title: String) {
            let r = app.cells.containing(.any, identifier: "chat-" + title).firstMatch
            for _ in 0..<6 where !(r.exists && r.isHittable) { app.swipeDown(); pause(0.5) }
            for _ in 0..<6 where !(r.exists && r.isHittable) { app.swipeUp(); pause(0.5) }
            r.tap()
        }
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1.5)
        shot("01-list")
        open("Long chat")
        pause(2)
        shot("02-long-chat")
        let field = app.textFields["composer"].firstMatch
        _ = field.waitForExistence(timeout: 5)
        field.tap()
        pause(1)
        shot("03-keyboard")
        field.typeText(String(repeating: "so the thing is I want the list to keep its place when I come back and also ", count: 6))
        pause(1)
        shot("04-dictation-length")
        back()
        open("Router schedule")
        pause(2)
        shot("05-chat")
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Router schedule'")).firstMatch.tap()
        pause(1)
        shot("06-title-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        pause(1)
        field.tap()
        field.typeText("First message while it works")
        app.buttons["send"].tap()
        pause(1.5)
        field.typeText("And a second one")
        pause(0.5)
        shot("07-typing-while-busy")
        app.buttons["send"].tap()
        pause(1)
        shot("08-sent-while-busy")
        pause(9)
        shot("09-after-answer")
        back()
        open("Picture chat")
        pause(4)
        shot("10-picture-chat")
        back()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("part 7")
        pause(2.5)
        shot("11-search")
    }

    /// 2026-12-13: a long answer ending in a numbered list of twenty («List chat», test-real), as it opens and after
    /// scrolling: the numbers in their column, the items with inline code.
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testShotsList AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    func testShotsList() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let app = XCUIApplication()
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        let row = app.cells.containing(.any, identifier: "chat-List chat").firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp(); pause(0.5) }
        row.tap()
        pause(0.5)
        shot("list-0-opened")
        pause(3)
        shot("list-1-settled")
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        pause(1.5)
        shot("list-2-up")
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        pause(1.5)
        shot("list-3-up")
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        pause(1.5)
        shot("list-4-down")
    }

    /// 2026-12-14: the model choice as the Mac's Settings ▸ Models lays it out (a section per provider under its name, or
    /// one list): a new chat's title menu and its Model submenu, scrolled to its end, then an open chat's.
    ///   ./test-real local DEVICE AmboUITests/ShotTests/testShotsModels AMBO_SHOTS=DIR AMBO_SHOT_TAG=TAG
    /// (AMBO_MODELS_FIXTURE=/path/models.json before it gives the copy a model list of the real providers' size.)
    func testShotsModels() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["AMBO_SHOTS"] else { throw XCTSkip("no AMBO_SHOTS") }
        let tag = env["AMBO_SHOT_TAG"] ?? "shot"
        func shot(_ name: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        let app = XCUIApplication()
        // The Model submenu by its identifier, or as the menu item «Model, …» (iOS 27.2 gives the item its label only).
        func model() -> XCUIElement {
            let b = app.buttons["modelPicker"].firstMatch
            return b.exists ? b : app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Model'")).firstMatch
        }
        app.launch()
        _ = app.cells.firstMatch.waitForExistence(timeout: 30)
        pause(1)
        app.buttons["newChat"].tap()
        pause(1.5)
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New Chat' AND identifier != 'newChat'")).firstMatch.tap()
        pause(1.2)
        shot("1-new-menu")
        model().tap()
        pause(1.2)
        shot("2-new-models")
        // A menu taller than the room under the title scrolls: the rest of it.
        let rows = app.buttons.allElementsBoundByIndex.filter { $0.isHittable && !$0.label.isEmpty }
        if let last = rows.last, rows.count > 3 {
            last.swipeUp(velocity: .slow)
            pause(1.2)
            shot("3-new-models-scrolled")
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        pause(1)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        pause(1.5)
        let row = app.cells.containing(.any, identifier: "chat-Router schedule").firstMatch
        _ = row.waitForExistence(timeout: 10)
        row.tap()
        pause(2)
        app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Router schedule'")).firstMatch.tap()
        pause(1.2)
        shot("4-chat-menu")
        model().tap()
        pause(1.2)
        shot("5-chat-models")
    }
}
