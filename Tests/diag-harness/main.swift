// Checks Sources/Diag.swift against its promises, in a folder of its own (never the app's data).
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory())
let root = out.appendingPathComponent("data-\(getpid())", isDirectory: true)
let dir = root.appendingPathComponent("diag", isDirectory: true)
try? FileManager.default.removeItem(at: root)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

var failures = 0
@MainActor func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

func day(_ offset: Int) -> String {
    let d = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
    let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

// Rotation: 8 days old goes, 6 days old and a stranger stay.
for name in ["\(day(-8)).jsonl", "\(day(-6)).jsonl", "notes.txt"] {
    FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data("{}\n".utf8))
}
Diag.start(root: root)
let left = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
check(!left.contains("\(day(-8)).jsonl"), "rotation deletes the 8-day-old file")
check(left.contains("\(day(-6)).jsonl") && left.contains("notes.txt"), "rotation keeps the 6-day-old file and others")

// Not a tail call (its frame must stay on the stack while it sleeps): it counts the sleep afterwards.
var blocks = 0
@MainActor @inline(never) func blockMainForTest() { usleep(400_000); blocks += 1 } // the stall under test, not a wait

@MainActor func events() -> [[String: Any]] {
    let url = dir.appendingPathComponent("\(day(0)).jsonl")
    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated {
    Diag.log("test.event", ["chat": "c1", "msg": "m1", "n": 3, "flag": true, "path": "/a/b c.png", "q": "say \"hi\"\n"])
    Diag.mark("test.block")
    blockMainForTest()
} }
// A mark left while the main thread still answered, then a block with no mark of its own: the stall is not that mark's.
DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { Diag.mark("test.stale") } }
DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { MainActor.assumeIsolated { blockMainForTest() } }
DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { MainActor.assumeIsolated {
    // Cost of one event on the caller.
    let n = 100_000
    let t0 = DispatchTime.now().uptimeNanoseconds
    for i in 0..<n { Diag.log("bench", ["i": i, "chat": "c"]) }
    let per = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(n) / 1000
    print(String(format: "cost: %.2f µs per event on the caller", per))
    let w0 = DispatchTime.now().uptimeNanoseconds
    Diag.flush()
    print(String(format: "flush of %d events: %.0f ms (off the main thread in the app)", n, Double(DispatchTime.now().uptimeNanoseconds - w0) / 1e6))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated {
        // The phone's lines, relayed as RemoteServer does with a `diag` frame: one good, one not JSON, one without an event.
        let phoneTs = Date().addingTimeInterval(-5)
            .formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .current))
        let taken = Diag.relay(["{\"ts\":\"\(phoneTs)\",\"event\":\"picture.loaded\",\"ms\":42,\"name\":\"Wide.png\",\"device\":\"spoof\"}",
                                "not json", "{\"ts\":\"\(phoneTs)\"}"], prefix: "phone.", device: "Test iPhone")
        Diag.flush()
        let all = events()
        let relayed = all.filter { $0["event"] as? String == "phone.picture.loaded" }
        check(taken == 1 && relayed.count == 1, "a relayed line is written once as phone.<event>, the broken ones skipped (\(taken) taken)")
        check(relayed.first?["device"] as? String == "Test iPhone" && relayed.first?["ms"] as? Int == 42
              && relayed.first?["name"] as? String == "Wide.png", "the relayed line keeps its fields and names the device")
        check(relayed.first?["ts"] as? String == phoneTs, "the relayed line keeps the phone's ts")
        let e = all.first { $0["event"] as? String == "test.event" }
        check(e != nil, "event written as one JSON line")
        check((e?["ts"] as? String).map { $0.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}"#, options: .regularExpression) != nil } ?? false,
              "ts is ISO 8601 with ms")
        check(e?["chat"] as? String == "c1" && e?["n"] as? Int == 3 && e?["flag"] as? Bool == true
              && e?["q"] as? String == "say \"hi\"\n" && e?["path"] as? String == "/a/b c.png", "fields round-trip")
        check(all.filter { $0["event"] as? String == "bench" }.count == n, "all \(n) bench events written")
        let stalls = all.filter { $0["event"] as? String == "stall" }
        let s = stalls.first { ($0["ms"] as? Int ?? 0) >= 300 }
        check(s != nil, "400 ms block logged (the ping every 100 ms measures it from the ping, so 300-400) as a stall (\(stalls.map { $0["ms"] ?? "" }))")
        check(s?["crumb"] as? String == "test.block", "stall carries the last mark")
        let stale = stalls.first { $0["lastCrumb"] as? String == "test.stale" && ($0["ms"] as? Int ?? 0) >= 300 }
        check(stale != nil && stale?["crumb"] as? String == "", "a mark left before the main thread last answered is not the stall's crumb (lastCrumb keeps it)")
        let stack = s?["stack"] as? [String] ?? []
        check(stack.contains { $0.contains("blockMainForTest") }, "stall stack names the blocking function")
        check(stack.contains { $0.contains("usleep") || $0.contains("nanosleep") || $0.contains("__semwait") }, "stall stack is taken inside the block")
        print(stack.prefix(6).joined(separator: "\n"))
        // The phone's uplink (ios/app/DiagUplink.swift) reading its own day files: a file of an earlier day whose last
        // line the app's end cut off does not hold back the days after it; the newest file's unfinished line waits
        // (review2 M5: the uplink stopped for good at such a file).
        let up = root.appendingPathComponent("uplink", isDirectory: true)
        try? FileManager.default.createDirectory(at: up, withIntermediateDirectories: true)
        try? Data("{\"a\":1}\n{\"b\":2}\n{\"cut".utf8).write(to: up.appendingPathComponent("\(day(-2)).jsonl"))
        try? Data("{\"c\":3}\n{\"d".utf8).write(to: up.appendingPathComponent("\(day(-1)).jsonl"))
        var cursor: DiagUplink.Cursor?
        var sent: [String] = []
        for _ in 0..<5 {
            guard let b = DiagUplink.pending(in: up, from: cursor) else { break }
            sent += b.lines
            cursor = b.end
        }
        check(sent == ["{\"a\":1}", "{\"b\":2}", "{\"c\":3}"], "the uplink passes an earlier day's cut last line and goes on (\(sent))")
        check(cursor == DiagUplink.Cursor(file: "\(day(-1)).jsonl", offset: 8), "and stops before the newest file's unfinished line (\(String(describing: cursor)))")
        try? FileManager.default.removeItem(at: root)
        print(failures == 0 ? "diag harness: all passed" : "diag harness: \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    } }
} }
RunLoop.main.run()
