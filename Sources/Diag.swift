// The app's own diagnostics log, so a glitch the user sees (a row of file chips vanishing and coming back, a freeze, a
// blank launch) can be read by an agent afterwards without a screen recording.
// One JSON object per line in <Store.root>/diag/YYYY-MM-DD.jsonl (local day): {"ts": ISO 8601 with ms, "event": name,
// ...fields}. An event costs the caller one lock and an array append; a serial queue formats and appends the buffer
// every 2 s and at quit. Files older than 7 days are deleted at launch and when a new day's file starts. Nothing
// leaves the Mac but over the phone's own wire, below.
// Off until `start` (the harnesses that compile the app's files log nothing unless they start it themselves).
//
// The iPhone and iPad app compiles this file too (ios/project.yml, by path, as RemoteWire.swift) and logs into its own
// container (Library/Application Support/diag, seven days), because agents work on the Mac and the phone is not
// theirs: its lines go to the Mac over the existing wire (pictures vanishing as the user read). The phone
// sends what it has not sent yet as a `diag` frame (RemoteWire.swift; whole lines, at most ~192 KB a frame, while it is
// connected, every 2 s), the Mac answers `diagged` and only then does the phone move its cursor (diag/uplink.json), so
// lines written while the Mac is not reached stay on the phone and go when it is reached again. The Mac appends each
// line to its own log (`relay`) as the phone wrote it, with two changes: the event is prefixed «phone.» («phone.stall»,
// «phone.picture.loaded»), so nothing that counts the Mac's own events counts the phone's, and a `device` field names
// the paired device («Alex's iPhone»). `ts` stays the phone's time; the line lands in the Mac's file of that day, in
// the order it arrived. A Mac older than the `diag` frame cannot decode its kind, drops it (RemoteSession.receive) and
// never answers, so the phone keeps the lines and offers them again on its next connection.
// On iOS the stack is read with vm_read_overwrite (iOS has no mach_vm_read_overwrite), and a stall that spans a
// suspension (the app in the background) is not one: see `watch`.
//
// Freezes: a watchdog thread pings the main queue every 100 ms. When the main thread has not answered for 250 ms it is
// sampled where it hangs: suspended with Mach's thread_suspend, its registers read, its frame-pointer chain walked
// with mach_vm_read_overwrite (a bad pointer fails the read instead of crashing), resumed; only then are the addresses
// named with dladdr. Why not the alternatives: Thread.callStackSymbols taken when the main thread resumes shows the
// code after the stall, not in it; a signal handler on the main thread may not call the unsafe functions a stack
// symbolicator needs. While the main thread is suspended the watchdog allocates nothing and takes no lock (it might
// be holding malloc's). The last operation the app marked (`mark`) goes with the stall as a second clue.
//
// Agents read it with `ambo-cli diag tail [N] / path` and leave a line of their own with `ambo-cli diag mark TEXT`
// (an «agent.mark» event). When the Mac's rewind ring is on (Rewind.swift), a stall and a mark also save
// the minute of pictures before them under <diag>/rewind/, which the same seven-day rule removes.
import Darwin
import Foundation
import Synchronization

enum Diag {
    /// Days of logs kept, today included.
    static let keepDays = 7
    /// How long the main thread may stay away before it counts as a stall.
    static let stallMs = 250
    static let pingMs = 100
    static let flushSeconds = 2.0

    private struct Record {
        let date: Date
        let event: String
        let fields: [String: any Sendable]
        /// A whole line already formatted (another device's, `relay`); `event` and `fields` are unused then.
        var raw: Data? = nil
    }

    private struct State {
        var dir: URL?
        var buffer: [Record] = []
        var crumb: StaticString = "launch"
        var crumbDate = Date()
        var nextRow = 0
        /// Events logged since `start`: the phone's uplink reads its files again only when this has moved.
        var logged = 0
    }

    private static let state = Mutex(State())
    private static let queue = DispatchQueue(label: "ambo.diag", qos: .utility)
    private static let watchdogStarted = Mutex(false)

    /// Starts logging into <root>/diag, deletes old days, and starts the flush timer and the stall watchdog. On the main
    /// thread (the watchdog samples the thread that calls it).
    static func start(root: URL, now: Date = Date()) {
        let dir = root.appendingPathComponent("diag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        state.withLock { $0.dir = dir }
        rotate(dir: dir, now: now)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + flushSeconds, repeating: flushSeconds, leeway: .milliseconds(500))
        timer.setEventHandler { write() }
        timer.resume()
        Self.timer.withLock { $0 = timer }
        startWatchdog()
    }

    private static let timer = Mutex<(any DispatchSourceTimer)?>(nil)

    /// Called on the watchdog's thread right after a stall is logged, with its length; nil unless the Mac's rewind ring
    /// is on (Rewind.swift: it saves the minute before the stall).
    static let onStall = Mutex<(@Sendable (Int) -> Void)?>(nil)

    /// Records one event. Cheap enough to call anywhere, any thread; does nothing before `start`.
    static func log(_ event: String, _ fields: [String: any Sendable] = [:]) {
        let r = Record(date: Date(), event: event, fields: fields)
        state.withLock { if $0.dir != nil { $0.buffer.append(r); $0.logged += 1 } }
    }

    /// How many events have been logged since `start`; equal twice, nothing was logged in between.
    static var logged: Int { state.withLock { $0.logged } }

    /// Names the high-level operation the main thread is entering (load, zoom, rewrap, drop …); a stall reports the last.
    static func mark(_ name: StaticString) {
        let now = Date()
        state.withLock { $0.crumb = name; $0.crumbDate = now }
    }

    /// The last operation marked, as text (attachment rows log it as the reason they were made or dropped).
    static var crumb: String { state.withLock { "\($0.crumb)" } }

    /// A number for an attachment row, unique for this run, so its events can be followed.
    static func nextRow() -> Int { state.withLock { $0.nextRow += 1; return $0.nextRow } }

    /// Writes what is buffered now (at quit, and in checks).
    static func flush() { queue.sync { write() } }

    /// The folder the day files are in, once started (the phone's uplink reads its unsent lines from it).
    static var dir: URL? { state.withLock { $0.dir } }

    /// Appends lines another device logged (the phone's, `diag` frames: RemoteServer.swift) as described at the top:
    /// each a JSON object with `ts` and `event`; its event prefixed with `prefix`, `device` added. A line that is not such
    /// an object, or longer than `maxRelayLine`, is skipped. Returns how many were taken.
    @discardableResult
    static func relay(_ lines: [String], prefix: String, device: String) -> Int {
        var taken: [Record] = []
        for l in lines where l.utf8.count <= maxRelayLine {
            guard let o = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any],
                  let ts = o["ts"] as? String, let event = o["event"] as? String, let date = try? Date(ts, strategy: stamp)
            else { continue }
            var s = "{\"ts\":\(json(ts)),\"event\":\(json(prefix + event)),\"device\":\(json(device))"
            for key in o.keys.sorted() where key != "ts" && key != "event" && key != "device" {
                guard let v = o[key] else { continue }
                s += ",\(json(key)):\(json(v))"
            }
            s += "}\n"
            taken.append(Record(date: date, event: "", fields: [:], raw: Data(s.utf8)))
        }
        state.withLock { if $0.dir != nil { $0.buffer.append(contentsOf: taken) } }
        return taken.count
    }

    /// A relayed line longer than this is not a line of ours (a stall with its 64 frames is about 6 KB).
    static let maxRelayLine = 64 * 1024

    /// Runs `body` once, the first time the main run loop goes idle from now: Core Animation's commit observer runs
    /// before ours, so the frame that the work before it changed has been committed (`launchShown`, and the phone's
    /// «messages on screen»).
    @MainActor static func afterCommit(_ body: @escaping @MainActor () -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, Int.max) { _, _ in
            MainActor.assumeIsolated { body() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    // MARK: launch

    /// Call right after the main window is shown: the first time the run loop then goes idle, Core Animation has
    /// committed the window's first frame (its commit observer runs before ours), and the time since the process
    /// started is logged.
    @MainActor static func launchShown() {
        let finished = Date()
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, Int.max) { _, _ in
            let start = processStart()
            log("launch", ["ms": ms(Date().timeIntervalSince(start)), "toShowMs": ms(finished.timeIntervalSince(start))])
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// When the kernel started this process.
    static func processStart() -> Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000).rounded()) }

    /// One event written into <root>/diag at once, by a process that does not log (the command line's `diag mark` while
    /// the app is not running).
    static func writeNow(root: URL, _ event: String, _ fields: [String: any Sendable]) {
        let dir = root.appendingPathComponent("diag", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let r = Record(date: Date(), event: event, fields: fields)
        append(line(r), to: dir.appendingPathComponent("\(dayName(r.date)).jsonl"))
    }

    // MARK: writing

    private static func write() {
        let (dir, records) = state.withLock { s -> (URL?, [Record]) in
            let r = s.buffer
            s.buffer.removeAll(keepingCapacity: true)
            return (s.dir, r)
        }
        guard let dir, !records.isEmpty else { return }
        var byDay: [String: Data] = [:]
        for r in records { byDay[dayName(r.date), default: Data()].append(r.raw ?? line(r)) }
        for (day, data) in byDay { append(data, to: dir.appendingPathComponent("\(day).jsonl")) }
    }

    private static func append(_ data: Data, to url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            // A new day's file: the oldest goes now too, not only at launch, so an app left running for weeks
            // still keeps seven days (AGENTS.md).
            rotate(dir: url.deletingLastPathComponent(), now: Date())
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
        try? h.close()
    }

    private static func line(_ r: Record) -> Data {
        var s = "{\"ts\":\"\(r.date.formatted(stamp))\",\"event\":\(json(r.event))"
        for key in r.fields.keys.sorted() {
            guard let v = r.fields[key] else { continue }
            s += ",\(json(key)):\(json(v))"
        }
        s += "}\n"
        return Data(s.utf8)
    }

    private static func json(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject([v]),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return json(String(describing: v)) }
        return String(decoding: d, as: UTF8.self)
    }

    private static let stamp = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true, timeZone: .current)

    private static func dayName(_ date: Date) -> String {
        // Gregorian by name: on a Buddhist or Japanese calendar the year in a file's name made it «old» at once or never.
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Deletes day files older than `keepDays` days, by the date in their name.
    static func rotate(dir: URL, now: Date) {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -(keepDays - 1), to: Calendar.current.startOfDay(for: now)),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let oldest = dayName(cutoff)
        for name in names where name.hasSuffix(".jsonl") && name.count == 16 && String(name.prefix(10)) < oldest {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        // The rewind ring's saved sets (Rewind.swift), named from the day they were written: «2026-12-14T101500123-stall».
        let sets = dir.appendingPathComponent("rewind", isDirectory: true)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: sets.path)) ?? [] where name.count > 10 && String(name.prefix(10)) < oldest {
            try? FileManager.default.removeItem(at: sets.appendingPathComponent(name))
        }
    }

    // MARK: stalls

    private static func startWatchdog() {
        let begin = watchdogStarted.withLock { started -> Bool in
            defer { started = true }
            return !started
        }
        guard begin else { return }
        let main = MainThreadPort(port: mach_thread_self())
        let t = Thread { watch(main) }
        t.name = "ambo.diag.watchdog"
        t.qualityOfService = .userInitiated
        t.start()
    }

    private struct MainThreadPort: Sendable { let port: thread_act_t }

    /// Nobody waits for the window: a stall is still seen, up to a second late, and the Mac is not woken ten times a second for days.
    static let background = Mutex(false)

    private static func watch(_ main: MainThreadPort) {
        let answered = Mutex(true)
        let frames = UnsafeMutableBufferPointer<UInt>.allocate(capacity: 64)
        while true {
            answered.withLock { $0 = true }
            usleep(useconds_t((background.withLock { $0 } ? 1000 : pingMs) * 1000))
            answered.withLock { $0 = false }
            let sent = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async { answered.withLock { $0 = true } }
            var count = 0
            var crumb = ""
            var lastCrumb = ""
            var crumbAge = 0
            #if os(iOS)
            var suspended = false
            var checked = sent
            #else
            let suspended = false
            #endif
            while !answered.withLock({ $0 }) {
                usleep(10_000)
                let now = DispatchTime.now().uptimeNanoseconds
                #if os(iOS)
                // iOS suspends the whole app in the background, this thread too: a 10 ms sleep that took over a second
                // means the process was frozen, and the main thread's silence is the suspension, not a stall.
                if now - checked > 1_000_000_000 { suspended = true }
                checked = now
                #endif
                let waited = Int((now - sent) / 1_000_000)
                // Not sampled across a suspension: the sample would be thrown away below, and suspending the main
                // thread right as the app comes back to the front only slows it.
                if waited >= stallMs, count == 0, !suspended {
                    count = sample(main.port, into: frames)
                    let s = state.withLock { ($0.crumb, $0.crumbDate) }
                    crumbAge = ms(Date().timeIntervalSince(s.1))
                    lastCrumb = "\(s.0)"
                    // A crumb left before the main thread last answered names work that had already finished: the
                    // stall is the system's (a window going to the Dock, a sheet's animation, an input method starting).
                    // 32 stalls blamed on `transcript.load` had crumbs seconds to hours old.
                    crumb = crumbAge <= waited + pingMs ? lastCrumb : ""
                    if count == 0 { count = -1 }
                }
            }
            let length = Int((DispatchTime.now().uptimeNanoseconds - sent) / 1_000_000)
            guard length >= stallMs, !suspended else { continue }
            let stack = count > 0 ? symbols(UnsafeBufferPointer(rebasing: frames[0..<count])) : []
            log("stall", ["ms": length, "crumb": crumb, "lastCrumb": lastCrumb, "crumbAgeMs": crumbAge, "stack": stack])
            onStall.withLock { $0 }?(length)
        }
    }

    /// Suspends `thread`, copies its pc and frame-pointer chain into `out`, resumes it. Returns the frame count. No
    /// allocation and no lock between suspend and resume.
    private static func sample(_ thread: thread_act_t, into out: UnsafeMutableBufferPointer<UInt>) -> Int {
        #if arch(arm64)
        var regs = arm_thread_state64_t()
        var n = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
        let kr = withUnsafeMutablePointer(to: &regs) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(n)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &n) }
        }
        var count = 0
        if kr == KERN_SUCCESS {
            let mask: UInt = 0x0000_7FFF_FFFF_FFFF // user addresses; strips any pointer-auth bits
            out[0] = UInt(regs.__pc) & mask
            count = 1
            var fp = UInt(regs.__fp) & mask
            var pair: (UInt, UInt) = (0, 0)
            while count < out.count, fp != 0, fp & 7 == 0 {
                #if os(iOS)
                // iOS declares no mach_vm_* calls; vm_read_overwrite is the same read on a 64-bit task.
                var got: vm_size_t = 0
                let r = withUnsafeMutablePointer(to: &pair) {
                    vm_read_overwrite(mach_task_self_, vm_address_t(fp), 16, vm_address_t(UInt(bitPattern: $0)), &got)
                }
                #else
                var got: mach_vm_size_t = 0
                let r = withUnsafeMutablePointer(to: &pair) {
                    mach_vm_read_overwrite(mach_task_self_, mach_vm_address_t(fp), 16, mach_vm_address_t(UInt(bitPattern: $0)), &got)
                }
                #endif
                guard r == KERN_SUCCESS, got == 16 else { break }
                let ret = pair.1 & mask
                if ret == 0 { break }
                out[count] = ret
                count += 1
                let next = pair.0 & mask
                if next <= fp { break }
                fp = next
            }
        }
        thread_resume(thread)
        return count
        #else
        // Only arm64 is sampled (the Mac app is arm64 only; an Intel simulator build of the phone app logs stalls
        // without a stack).
        return 0
        #endif
    }

    /// «image+0xoffset symbol+offset» per frame: the image offset is what `atos -o <binary> -l 0x100000000` takes;
    /// Swift names stay mangled (`xcrun swift-demangle` reads them).
    private static func symbols(_ frames: UnsafeBufferPointer<UInt>) -> [String] {
        frames.map { addr in
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: addr), &info) != 0, let base = info.dli_fbase else {
                return String(format: "0x%lx", addr)
            }
            let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            var s = "\(image)+0x\(String(addr - UInt(bitPattern: base), radix: 16))"
            if let name = info.dli_sname, let at = info.dli_saddr {
                s += " \(String(cString: name))+\(addr - UInt(bitPattern: at))"
            }
            return s
        }
    }
}
