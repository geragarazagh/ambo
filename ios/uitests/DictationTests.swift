// Dictation on the phone (app/Dictation.swift) against the real Mac side and the real STT: its test copy runs on this Mac
// (stt-cli's «STT Test.app», started by hand; without it the tests are skipped), and a recording stands in the microphone's place.
//   ./test-real local DEVICE AmboUITests/DictationTests AMBO_SOUND=FILE.pcm AMBO_WORDS=WORD [AMBO_SHOTS=DIR]
//   FILE.pcm: 16 kHz mono 16-bit speech; WORD: a word that is heard in it.
import XCTest

@MainActor
final class DictationTests: XCTestCase {
    private var app: XCUIApplication!
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var field: XCUIElement { app.textViews["composer"].firstMatch }
    private var mic: XCUIElement { app.buttons["dictate"].firstMatch }
    private var wave: XCUIElement { app.descendants(matching: .any)["wave"].firstMatch }
    private var pending: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "pending") }
    private var word: String { env["AMBO_WORDS"] ?? "" }
    private var words: String { field.exists ? field.value as? String ?? "" : "" }

    override func setUp() async throws {
        continueAfterFailure = false
        guard let sound = env["AMBO_SOUND"] else { throw XCTSkip("no AMBO_SOUND") }
        app = XCUIApplication()
        app.launchEnvironment["AMBO_SOUND"] = sound
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }
    override func tearDown() async throws { if env["AMBO_SOUND"] != nil { try ask("thaw"); try ask("room") } }

    private func ask(_ what: String) throws {
        let dir = try XCTUnwrap(env["AMBO_BRIDGE"], "run through test-real")
        let done = URL(fileURLWithPath: dir).appendingPathComponent(what + ".done")
        try? FileManager.default.removeItem(at: done)
        try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent(what + ".req"))
        wait(30, what) { FileManager.default.fileExists(atPath: done.path) }
    }
    private func wait(_ timeout: TimeInterval, _ what: String, _ check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if check() { return }; pause(0.2) }
        XCTFail("timed out: \(what); field: \(words)")
    }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func shot(_ name: String) {
        guard let dir = env["AMBO_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["AMBO_SHOT_TAG"] ?? "dictation")-\(name).png"))
    }

    /// Begun in one chat, ended in another: the words go after what is there; typed text is out of sight meanwhile.
    func testFollows() throws {
        app.showChatRow("List chat").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("Before.")
        app.navigationBars.buttons.firstMatch.tap()
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20), "the Mac has STT")
        shot("1-rest")
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5), "the wave")
        XCTAssertFalse(field.exists, "no typing")
        XCTAssertTrue(app.buttons["attach"].isEnabled && app.buttons["send"].isEnabled, "+ and Send stay")
        pause(3); shot("2-recording")
        app.navigationBars.buttons.firstMatch.tap()
        pause(1)
        app.showChatRow("List chat").tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5), "it goes on in the other chat")
        pause(2)
        mic.tap()
        pause(0.4); shot("3-reading")
        wait(40, "the words") { self.words.contains(self.word) }
        let before = words.range(of: "Before.", options: .backwards), said = words.range(of: word)
        XCTAssertTrue(before.map { b in said.map { b.upperBound <= $0.lowerBound } ?? false } ?? false, "after what was there: \(words)")
        shot("4-words")
        app.navigationBars.buttons.firstMatch.tap()
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(words.contains(word), "nothing in the first")
    }

    /// The × beside the wave: the field is as it was, nothing comes later, and the microphone is ready again.
    func testCancel() throws {
        app.showChatRow("Varied chat").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(mic.waitForExistence(timeout: 20), "the Mac has STT")
        field.tap(); field.typeText("Kept.")
        let before = words   // with what an earlier run left
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        pause(4); shot("cancel-recording")
        app.buttons["cancelDictation"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the field is back")
        XCTAssertEqual(words, before)
        pause(8)
        XCTAssertEqual(words, before, "no words come later")
        XCTAssertFalse(pending.firstMatch.exists)
        XCTAssertTrue(mic.isEnabled)
        shot("cancel-after")
    }

    /// Quotes and a long text together: the field stops at half of what is in sight, and the chat stays seen.
    func testFieldHasAnEnd() throws {
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let prose = app.textViews.matching(NSPredicate(format: "value CONTAINS 'Answer 40'")).firstMatch
        for _ in 0..<4 {
            prose.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).doubleTap()
            let quote = app.buttons["Quote"].firstMatch.exists ? app.buttons["Quote"].firstMatch : app.menuItems["Quote"].firstMatch
            guard quote.waitForExistence(timeout: 4) else { break }
            quote.tap()
            pause(0.6)
        }
        shot("6-quotes")
        field.tap()
        field.typeText((1...14).map { "Line \($0) of a long text that wraps." }.joined(separator: " "))
        pause(0.5)
        shot("7-quotes-and-text")
        let bar = app.navigationBars.firstMatch.frame.maxY, keys = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY : app.frame.maxY
        let top = min(field.frame.minY, app.descendants(matching: .any)["composerQuote"].firstMatch.exists ? app.descendants(matching: .any).matching(identifier: "composerQuote").allElementsBoundByIndex.filter(\.isHittable).map(\.frame.minY).min() ?? .infinity : .infinity)
        XCTAssertGreaterThan(top - bar, (keys - bar) * 0.35, "the chat is seen over it")
    }

    /// A picture put on while speaking; and one square, not two, while the model works.
    func testPictureAndOneStop() throws {
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        app.buttons["attach"].tap()
        let photos = app.buttons["Photos"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 5), "the menu")
        pause(1)
        XCTAssertTrue(photos.exists, "and it stays open while the wave runs")
        photos.tap()   // over the quotes testFieldHasAnEnd leaves in this chat: the field's glass took the touch (2026-12-23)
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "photo picker")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'attachment-'")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(wave.exists, "it goes on")
        pause(1); shot("8-picture")
        app.buttons["send"].tap()
        wait(40, "the model works") { self.app.buttons["stop"].exists }
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["stop"].exists, "the model's own stop is away")
        shot("9-busy")
    }

    /// Send while speaking: the message goes with the words, once they are read.
    func testSend() throws {
        app.buttons["newChat"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        pause(1)
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        pause(5)
        app.buttons["send"].tap()
        wait(40, "sent with its words") {
            self.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", self.word)).count > 0 && self.field.exists && !self.words.contains(self.word)
        }
    }

    /// Send with the Mac out of reach takes the field along: its row shows the words, and what is typed after stays for the next message.
    func testAwayTakesItsFieldAlone() throws {
        app.showChatRow("Timed chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        field.tap(); field.typeText("Before.")
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        pause(2)
        try ask("freeze")
        pause(1)
        app.buttons["send"].tap()
        wait(50, "it waits in a line") { self.pending.count > 0 }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Before.' AND label CONTAINS 'Dictation'")).firstMatch.exists, "the row says what it took")
        shot("10-away")
        field.tap(); field.typeText("Next")
        try ask("thaw")
        wait(60, "sent with its own words") { self.pending.count == 0 && self.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Before. " , self.word)).count > 0 }
        XCTAssertEqual(words, "Next")
        shot("11-away-sent")
    }

    /// A full disk as a dictated message goes: its sound is kept, heard again at the next launch, and the message is still one.
    func testFullDiskSendsOnce() throws {
        app.showChatRow("Pill chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        let mine = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND identifier != 'pending'", word))
        try ask("full")
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        pause(3)
        app.buttons["send"].tap()
        wait(40, "sent") { mine.count > 0 && self.pending.count == 0 }
        let sent = mine.count
        wait(40, "the turn ends") { !self.app.buttons["stop"].exists }
        app.terminate()
        try ask("room")
        app.launch()
        app.showChatRow("Pill chat").tap()
        wait(20, "the chat") { mine.count > 0 }
        pause(12); shot("12-full-disk")
        XCTAssertEqual(mine.count, sent, "not a second time")
        XCTAssertEqual(pending.count, 0, "and nothing waits")
        XCTAssertFalse(words.contains(word), "nor stands in the field")
    }

    /// Send pressed while a photo is still being read, and the photo cannot be: the words wait in the field, nothing goes without it.
    func testLostPhotoHoldsTheWords() throws {
        app.showChatRow("Old chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        app.buttons["attach"].tap()
        let photos = app.buttons["Photos"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 5), "the menu")
        photos.tap()
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "photo picker")
        try ask("full")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() }
        wait(10, "the picker is gone") { self.app.buttons["send"].isHittable && !photo.exists }
        pause(0.5)
        app.buttons["send"].tap()
        wait(40, "the words are in the field") { self.words.contains(self.word) }
        shot("13-lost-photo")
        pause(8)
        XCTAssertTrue(words.contains(word), "and stay there")
        XCTAssertFalse(app.buttons["stop"].exists, "nothing was sent")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).count, 0)
    }

    /// The Mac stops answering while one speaks, and iOS ends the app: the sound is kept, and the words come when both are back.
    func testNothingLost() throws {
        app.showChatRow("Long chat").tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        mic.tap()
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        pause(1)
        try ask("freeze")
        pause(4)
        mic.tap()
        wait(5, "it has ended") { !self.mic.isEnabled }
        pause(1)
        app.terminate()
        app.launch()
        app.showChatRow("Long chat").tap()
        wait(10, "it waits in a line") { self.pending.count > 0 }
        XCTAssertTrue(field.exists, "and the field is free")
        shot("5-waits")
        try ask("thaw")
        wait(60, "the words") { self.words.contains(self.word) }
        XCTAssertEqual(pending.count, 0)
    }
}
