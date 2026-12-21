import XCTest

/// The feed stands where the finger put it (Feed.swift). His recording of 2026-12-20: it jerked back on each pull up, showed a blank
/// screen over the first message, and the tap on the status bar did not reach the beginning.
///   /path/ios/test-real local DEVICE AmboUITests/FeedTests
///   AMBO_CHAT, AMBO_FIRST: another chat's title and words of its first message (AMBO_EXTRA_CHATS copies one in).
@MainActor final class FeedTests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30), "connected, chats listed")
    }

    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func shot(_ name: String) {
        guard let dir = env["AMBO_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("feed-\(name).png"))
    }

    /// The texts of the feed on the screen, by their words: where each begins.
    private func places() -> [String: CGFloat] {
        guard let root = try? app.scrollViews["feed"].firstMatch.snapshot() else { return [:] }
        var out: [String: CGFloat] = [:], twice: Set<String> = []
        func walk(_ e: any XCUIElementSnapshot) {
            let t = (e.value as? String) ?? e.label
            if [.textView, .staticText].contains(e.elementType), t.count > 3 {
                if out[t] != nil { twice.insert(t) }
                // XCTest cuts a frame at the screen's top edge: such a text says nothing of where it begins.
                if e.frame.minY > 0.5 { out[t] = e.frame.minY }
            }
            e.children.forEach(walk)
        }
        walk(root)
        return out.filter { !twice.contains($0.key) }
    }

    private func drag(_ from: CGFloat, _ to: CGFloat) {
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: from))
            .press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    func testStandsWhereTheFingerPutIt() {
        let chat = env["AMBO_CHAT"] ?? "Uneven long chat"
        app.showChatRow(chat).tap()
        XCTAssertTrue(app.scrollViews["feed"].waitForExistence(timeout: 10))
        pause(1)
        shot("end")
        // Pulled up at once, over rows not seen before: everything in sight moves as one and as far as the finger did.
        var bad: [String] = [], compared = 0
        let pull = app.windows.firstMatch.frame.height * 0.4
        for i in 0..<25 {
            let before = places()
            drag(0.3, 0.7)
            let after = places()
            let moves = before.compactMap { k, y in after[k].map { $0 - y } }
            compared += moves.count
            guard let least = moves.min(), let most = moves.max() else { continue }
            if most < 1, i > 0 { break }   // the beginning
            if most - least > 1.5 || least < pull - 25 && least > 1 && i < 20 || least < -1 { 
                let odd = before.first { k, y in after[k].map { abs($0 - y - least) < 1 } ?? false }
                bad.append("\(i): \(Int(least))…\(Int(most)) of \(Int(pull)), «\(odd?.key.prefix(40) ?? "")» from \(Int(odd?.value ?? 0))")
            }
        }
        shot("pulled")
        XCTAssertGreaterThan(compared, 20, "texts followed")
        XCTAssertTrue(bad.isEmpty, "the feed moved otherwise than the finger: \(bad)")
    }

    func testStatusBarTapReachesTheBeginning() {
        let chat = env["AMBO_CHAT"] ?? "Uneven long chat"
        app.showChatRow(chat).tap()
        XCTAssertTrue(app.scrollViews["feed"].waitForExistence(timeout: 10))
        pause(0.5)
        let bar = app.navigationBars.firstMatch.frame
        for round in 0..<3 {
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bar.width * 0.22, dy: 12)).tap()
            pause(1.5)
            shot("top-\(round)")
            let first = places().values.min() ?? 0
            XCTAssertTrue(first >= bar.maxY - 4 && first < bar.maxY + 60, "the first row right under the bar, not at \(first) (bar to \(bar.maxY))")
            if let words = env["AMBO_FIRST"] {
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.isHittable, "the first message")
            }
            let jump = app.buttons["jumpToBottom"]
            if round == 0 { for _ in 0..<3 { app.swipeUp(velocity: .fast) }; for _ in 0..<2 { app.swipeDown(velocity: .fast) } }
            if jump.exists { jump.tap() } else { drag(0.7, 0.3); if jump.waitForExistence(timeout: 2) { jump.tap() } }
            pause(1.5)
            shot("bottom-\(round)")
            XCTAssertFalse(jump.exists, "at the end")
        }
    }
}
