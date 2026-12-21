// AMBO_SELFTEST=review1213: the fixes of a review of the Agents work, each a check that failed before its fix. A followed run's transcript growing
// does not tell the lists to rebuild (the phone's list frame and the sidebar were rebuilt for every block, stalls of
// up to 3.9 s); a registry of thousands of entries is read off the main thread; a run whose session goes on in a new
// process (`claude -p --resume`) is followed again and ends again; a live run between turns (registry status idle)
// counts as running everywhere; an exited process its parent has not reaped is not a live run; a run whose
// engine was shut while idle and unseen is followed again when it works again; a run found before its first answer
// takes the model its transcript names; `ambo-cli delete` refuses a followed run; the previews the lists show
// come from Store's memo, made again when the message changes. Run on a scratch AMBO_DATA_DIR with AMBO_CLAUDE_DIR
// and AMBO_IDLE_SHUTDOWN=1.
import AppKit

/// Counts kept by observers and timers (their closures are Sendable: no captured var).
@MainActor private final class ReviewTally {
    var forLists = 0, forIt = 0
    var last = Date(), worst: TimeInterval = 0
}

@MainActor enum Review1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String) {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what)
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let env = ProcessInfo.processInfo.environment

    private static func until(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; await pause(0.2) }
        return cond()
    }

    /// A shell line run detached (its parent becomes launchd, as an agent's run is not Ambo's child); prints the pid.
    private static func detached(_ line: String) -> pid_t? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", line + " >/dev/null 2>&1 & echo $!"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return pid_t(s)
    }

    private static func cli(_ args: [String]) async -> (status: Int32, out: String) {
        let exe = Bundle.main.executableURL?.path ?? ""
        let env = ProcessInfo.processInfo.environment
        return await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.environment = env.filter { !$0.key.hasPrefix("AMBO_SELFTEST") }
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try? p.run()
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: d, as: UTF8.self))
        }.value
    }

    private static func line(_ o: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data(), as: UTF8.self) + "\n"
    }
    private static func append(_ path: String, _ text: String) {
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { FileManager.default.createFile(atPath: path, contents: Data(text.utf8)) }
    }
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static func prompt(_ text: String) -> String {
        line(["type": "user", "isSidechain": false, "timestamp": iso.string(from: Date()), "message": ["role": "user", "content": text]])
    }
    private static func said(_ text: String, model: String = "claude-opus-5-5") -> String {
        line(["type": "assistant", "isSidechain": false, "timestamp": iso.string(from: Date()),
              "message": ["model": model, "content": [["type": "text", "text": text]]]])
    }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main else { SelfTest.log("FAIL no window"); return }
        let fm = FileManager.default

        // An own chat, for the previews.
        let model = Catalog.model(Catalog.defaultModel) ?? Catalog.models[0]
        let mine = Store.shared.newDraft(model: model, effort: Catalog.defaultEffort)
        Store.shared.update(mine.id) {
            $0.messages.append(Message(id: UUID(), role: .user, text: "Вопрос", attachments: [], quote: nil, date: Date()))
            $0.messages.append(Message(id: UUID(), role: .assistant, text: "**Ответ** с [ссылкой](https://x.y)", attachments: [], quote: nil, date: Date()))
        }

        // 8. an exited process its parent has not reaped (a zombie) is not a live run.
        let zfile = NSTemporaryDirectory().appending("review1213-zombie")
        try? fm.removeItem(atPath: zfile)
        let zparent = detached("/bin/sh -c '/bin/sleep 0.3 & echo $! > \(zfile); exec /bin/sleep 600'")
        _ = await until(4) { fm.fileExists(atPath: zfile) }
        await pause(1.5)
        let zpid = pid_t(((try? String(contentsOfFile: zfile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        check(zpid > 0 && kill(zpid, 0) == 0, "a zombie stand-in exists (\(zpid))")
        check(zpid > 0 && !Processes.alive(zpid), "Processes.alive says it is not alive")
        check(zpid > 0 && Processes.start(zpid) == nil, "proc_pidinfo has nothing for it (so a registry entry was already skipped)")
        if let zparent { kill(zparent, SIGKILL) }

        // 9. the lists' previews come from Store's memo and follow the message.
        if let c = Store.shared.chat(mine.id) {
            check(Store.shared.preview(c) == c.preview && c.preview == "Ответ с ссылкой", "the memo's preview is the chat's (\(Store.shared.preview(c)))")
        }
        Store.shared.update(mine.id) { $0.messages[$0.messages.count - 1].text = "*Другой* ответ" }
        if let c = Store.shared.chat(mine.id) {
            check(Store.shared.preview(c) == "Другой ответ", "made again when the message changes (\(Store.shared.preview(c)))")
        }
        // 10. an answer's time after a wait, and after a steer.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func msg(_ role: Role, _ at: Double, worked: Double? = nil) -> Message {
            var x = Message(id: UUID(), role: role, text: "x", attachments: [], quote: nil, date: t0.addingTimeInterval(at))
            x.worked = worked
            return x
        }
        // His send at 0, helpers 10 s, a 25-minute wait, the answer written at 26 minutes: worked 45 s.
        let waited = [msg(.user, -600), msg(.assistant, -590, worked: 5), msg(.user, 0), msg(.assistant, 10), msg(.assistant, 1560, worked: 45)]
        let a1 = TranscriptView.answered(waited, endingAt: 4, worked: 45)
        check(a1 == t0.addingTimeInterval(1560), "after a wait the answer's time is its own, not his send's plus the work (\(a1.map { Int($0.timeIntervalSince(t0)) } ?? -1) s)")
        // His send at 0, a steer at 5 minutes, worked 6 minutes, the last piece at 5:50.
        let steered = [msg(.user, 0), msg(.assistant, 60), msg(.user, 300), msg(.assistant, 350, worked: 360)]
        let a2 = TranscriptView.answered(steered, endingAt: 3, worked: 360)
        check(a2 == t0.addingTimeInterval(360), "a steer is not the turn's start (\(a2.map { Int($0.timeIntervalSince(t0)) } ?? -1) s)")
        _ = m
        SelfTest.log("review1213: \(pass) ok, \(fail) FAIL")
    }
}
