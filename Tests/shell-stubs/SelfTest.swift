// Runs one self-test in a TEST build when AMBO_SELFTEST names it (Tests/selftest starts them), its lines into
// $AMBO_SELFTEST_LOG, then quits. Each pins a fault that happened or guards the person's chats; its head says which.
import AppKit

/// Made by AppDelegate after launch when this file is in the build (NSClassFromString); starts nothing without
/// AMBO_SELFTEST.
@objc(AmboSelfTest) final class SelfTestHook: NSObject {
    override init() {
        super.init()
        MainActor.assumeIsolated { SelfTest.startOnce() }
    }
}

@MainActor enum SelfTest {
    private static var started = false
    private static let env = ProcessInfo.processInfo.environment
    private static var logURL: URL { URL(fileURLWithPath: env["AMBO_SELFTEST_LOG"] ?? "/tmp/ambo-selftest.log") }

    static func startOnce() {
        guard !started, let mode = env["AMBO_SELFTEST"] else { return }
        started = true
        try? Data().write(to: logURL)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))   // the first window laid out and its chat shown
            switch mode {
            case "answers1223": await Answers1223.run()
            case "caret1216": await Caret1216.run()
            case "filter1213": await Filter1213.run()
            case "restart1214": await Restart1214.run()
            case "review1213": await Review1213.run()
            case "review1217": await Review1217.run()
            case "review2": await Review2.run()
            case "roast1220": await Roast1220.run()
            case "search1224": await Search1224.run()
            case "updates1213": await Updates1213.run()
            case "repro": await Stress.repro()
            case "stress": await Stress.stress(kill: false)
            case "stress-kill": await Stress.stress(kill: true)
            case "verify": await Stress.verify()
            default: log("FAIL no self-test «\(mode)»")
            }
            log("DONE")
            try? await Task.sleep(for: .seconds(0.5))   // the last line on disk before the quit
            NSApp.terminate(nil)
        }
    }

    static func log(_ s: String) {
        guard let h = try? FileHandle(forWritingTo: logURL) else { return }
        h.seekToEndOfFile()
        h.write(Data((s + "\n").utf8))
        try? h.close()
    }
}
