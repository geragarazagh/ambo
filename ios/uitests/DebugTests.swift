// The agents' debugging commands on the phone (ios/app/DebugTree.swift), asked from the Mac
// as an agent asks (`ambo-cli tree --device`, `shot --device`, through test-real's bridge): the tree names the open
// chat's title and its last message, the picture is the screen's size, and nothing answers while the app is in the
// background. Run through ../test-real like AmboUITests:
//   ./test-real local DEVICE AmboUITests/DebugTests
import XCTest

@MainActor
final class DebugTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 60), "connected, chats listed")
    }

    private func wait(_ seconds: Double, _ what: String, _ ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !ok() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(ok(), what)
    }

    /// Asks the host (test-real) for NAME with BODY in its request file, and waits until it was done.
    private func bridge(_ name: String, _ body: String) throws -> URL {
        let dir = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["AMBO_BRIDGE"], "run through test-real"))
        let done = dir.appendingPathComponent(name + ".done")
        let tmp = dir.appendingPathComponent(name + ".tmp")
        try Data(body.utf8).write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: dir.appendingPathComponent(name + ".req"))
        wait(60, "host did \(name)") { FileManager.default.fileExists(atPath: done.path) }
        return dir
    }

    /// The Mac's command on this device: its exit code, its output, and where a picture would be.
    private func ask(_ what: String) throws -> (rc: Int, out: String, png: URL) {
        let name = "debug-" + UUID().uuidString.prefix(8)
        let dir = try bridge(name, what + "\n" + UIDevice.current.name)
        let out = (try? String(contentsOf: dir.appendingPathComponent(name + ".out"), encoding: .utf8)) ?? ""
        let rc = Int((try? String(contentsOf: dir.appendingPathComponent(name + ".rc"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1
        return (rc, out, dir.appendingPathComponent(name + ".png"))
    }

    private func openLongChat() {
        // Through the helper every class uses (ChatRows.swift): swiped up by hand, the row could rest under the bottom
        // bar, where the tap lands on the search field, and «Long chat opened» failed (2026-12-20, shots-15Pro).
        app.showChatRow("Long chat").tap()
        wait(10, "Long chat opened") {
            app.navigationBars.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Long chat")).firstMatch.exists
        }
        // The chat opens at its end; its text settles in a moment.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    func testTreeAndShotFromTheMac() throws {
        openLongChat()
        let tree = try ask("tree-full")
        XCTAssertEqual(tree.rc, 0, tree.out)
        XCTAssertTrue(tree.out.hasPrefix("window 1: "), tree.out)
        XCTAssertTrue(tree.out.contains("\"Long chat"), "the open chat's title in the tree:\n" + tree.out)
        XCTAssertTrue(tree.out.contains("Answer 40."), "its last message in the tree:\n" + tree.out)
        XCTAssertTrue(tree.out.contains(" active"), "said to be in front:\n" + tree.out)
        // Frames inside the window, from its top left.
        XCTAssertNotNil(tree.out.range(of: #"\[\d+,\d+ \d+×\d+\]"#, options: .regularExpression), tree.out)

        let json = try ask("tree-json")
        XCTAssertEqual(json.rc, 0, json.out)
        let list = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [[String: Any]], json.out)
        XCTAssertFalse(list.isEmpty)
        XCTAssertNotNil(list.first?["children"] as? [[String: Any]])

        let shot = try ask("shot")
        XCTAssertEqual(shot.rc, 0, shot.out)
        let img = try XCTUnwrap(UIImage(contentsOfFile: shot.png.path), "a PNG at \(shot.png.path): \(shot.out)")
        // The screen's own picture as the test runner takes it: its size in pixels is the device's.
        let ref = XCUIScreen.main.screenshot().image
        XCTAssertEqual(img.size.width * img.scale, ref.size.width * ref.scale, accuracy: 1, "the screen's width in pixels")
        XCTAssertEqual(img.size.height * img.scale, ref.size.height * ref.scale, accuracy: 1, "the screen's height in pixels")
        // Kept for the agent who checks this run (DEBUG_SHOTS: a folder on the host).
        if let dir = ProcessInfo.processInfo.environment["DEBUG_SHOTS"] {
            try? FileManager.default.copyItem(at: shot.png, to: URL(fileURLWithPath: dir).appendingPathComponent("phone-shot.png"))
            try? tree.out.write(toFile: dir + "/phone-tree.txt", atomically: true, encoding: .utf8)
        }
    }

    func testNothingAnswersInTheBackground() throws {
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let r = try ask("tree")
        XCTAssertNotEqual(r.rc, 0, r.out)
        XCTAssertFalse(r.out.contains("window 1"), r.out)
        XCTAssertTrue(r.out.contains("not connected") || r.out.contains("not in front"), r.out)
        app.activate()
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30))
        // Back in front, it answers again.
        wait(20, "answers once in front again") { (try? self.ask("tree"))?.rc == 0 }
    }
}
