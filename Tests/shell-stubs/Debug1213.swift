// AMBO_SELFTEST=debug1213: the agents' rewind ring (Rewind.swift), asserted on the objects
// and measured in the same run. Off: nothing armed, no stall hook, nothing held, even while the window draws. On: the
// flag file, the hook; a frame when turned on, none while the window is idle, frames while an answer streams, never
// faster than 4 a second; the ring's 60 s and its byte bound; a saved set's pictures and index; a stall saves one by
// itself. Then the cost, off against on in the same minute: the main thread's time per frame by both ways of drawing,
// the process's CPU and memory while the same canned answer streams and while idle, and a scripted scroll's frame gaps.
// Run by Tests/debug-harness/run on a scratch AMBO_DATA_DIR, offscreen, with AMBO_STUB_REPLY a long answer
// (LIST-ANSWER) and DEBUG1213_OUT a folder for the measured pictures.
import AppKit
import Darwin

#if STUB_TRANSCRIPT
@MainActor enum Debug1213 { static func run() async { SelfTest.log("debug1213 needs the real transcript") } }
#else
@MainActor enum Debug1213 {
    private static var pass = 0, fail = 0
    private static func check(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        if ok { pass += 1 } else { fail += 1 }
        SelfTest.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  got: " + got()))
    }
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static let out = ProcessInfo.processInfo.environment["DEBUG1213_OUT"]

    private static func idle(_ ctl: ChatController) async {
        for _ in 0..<600 where ctl.busy { await pause(0.05) }
        await pause(0.3)
    }

    /// CPU seconds this process has used (user and system).
    private static func cpu() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// The process's memory as Activity Monitor counts it (phys_footprint), MB.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Streams the canned long answer in `ctl` and returns CPU seconds per wall second while it ran, and its length.
    private static func stream(_ ctl: ChatController, _ text: String) async -> (cpu: Double, seconds: Double) {
        let t0 = Date(), c0 = cpu()
        ctl.send(text: text, attachments: [], quote: nil)
        await idle(ctl)
        let wall = Date().timeIntervalSince(t0)
        return ((cpu() - c0) / wall, wall)
    }

    /// The transcript scrolled by script, a step each 1/60 s: the main thread's gaps between steps (ms), sorted.
    private static func scroll(_ t: TranscriptView) async -> [Double] {
        let clip = t.debugScrollView.contentView
        var gaps: [Double] = []
        var last = DispatchTime.now().uptimeNanoseconds
        let top = clip.bounds.origin.y
        for i in 0..<180 {
            var p = clip.bounds.origin
            p.y = max(0, top - 40 * CGFloat(i < 90 ? i : 180 - i))
            clip.scroll(to: p)
            t.debugScrollView.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(16))
            let now = DispatchTime.now().uptimeNanoseconds
            gaps.append(Double(now - last) / 1e6)
            last = now
        }
        return gaps.sorted()
    }

    private static func pct(_ a: [Double], _ p: Double) -> Double { a.isEmpty ? 0 : a[min(a.count - 1, Int(Double(a.count) * p))] }
    private static func f1(_ x: Double) -> String { String(format: "%.1f", x) }

    static func run() async {
        await pause(1)
        guard let m = (NSApp.delegate as? AppDelegate)?.main, let w = m.window, let theme = w.contentView?.superview else {
            SelfTest.log("FAIL no window"); return finish()
        }
        // About a window on the 14" MacBook Pro (1512 × 982 points of screen).
        w.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 880), display: true)
        let lineup = Catalog.lineup
        defer { Catalog.lineup = lineup }
        Catalog.lineup = ModelLineup(order: Catalog.arranged.map(\.id), shown: Set(Catalog.models.map(\.id)))
        guard let claude = Catalog.models(of: .claude).first else { SelfTest.log("FAIL no Claude model"); return finish() }

        // Off: armed nowhere, nothing held, even while the window draws.
        check(!Rewind.armed && Rewind.shared.since == nil, "off: not armed")
        check(Diag.onStall.withLock { $0 == nil }, "off: no stall hook")
        check(Rewind.shared.inputMonitor == nil, "off: no event monitor")
        check(!FileManager.default.fileExists(atPath: Rewind.file.path), "off: no flag file")
        let c = Store.shared.newDraft(model: claude, effort: Catalog.effort("low", for: claude))
        m.show(c.id); m.sidebar.select(c.id)
        for _ in 0..<5 { theme.needsDisplay = true; w.displayIfNeeded(); await pause(0.1) }
        check(Rewind.held.count == 0, "off: nothing held while the window draws", "\(Rewind.held.count)")
        let ctl = Chats.shared.controller(c.id)

        // The cost with rewind off: the same canned answer streamed, then idle, then a scroll. (A first turn warms the
        // chat up: its title, the first layout.)
        _ = await stream(ctl, "LIST-ANSWER warm")
        let fp0 = footprint()
        let offStream = await stream(ctl, "LIST-ANSWER one")
        let fpOffStream = footprint()
        var c0 = cpu()
        await pause(5)
        let offIdle = (cpu() - c0) / 5
        let offGaps = await scroll(m.pane.transcript)

        // On.
        Rewind.shared.set(true)
        check(Rewind.armed && Rewind.shared.since != nil, "on: armed")
        check(Diag.onStall.withLock { $0 != nil }, "on: the stall hook is set")
        check(Rewind.shared.inputMonitor != nil, "on: the event monitor is set")
        check(FileManager.default.fileExists(atPath: Rewind.file.path), "on: the flag file kept for the next launch")
        await pause(1.5)
        let first = Rewind.held.count
        check(first >= 1, "on: the window as it is, at once", "\(first)")
        c0 = cpu()
        Diag.log("test.idle", ["at": "start"])
        await pause(5)
        Diag.log("test.idle", ["at": "end"])
        let onIdle = (cpu() - c0) / 5
        check(Rewind.held.count == first, "idle: no frames while nothing changes", "\(first) → \(Rewind.held.count)")

        let beforeStream = Rewind.held.count
        let onStream = await stream(ctl, "LIST-ANSWER two")
        let fpOnStream = footprint()
        let h = Rewind.held
        let streamed = h.count - beforeStream
        check(streamed >= Int(onStream.seconds * 2), "streaming: frames as the answer comes (\(streamed) in \(f1(onStream.seconds)) s)")
        // The pace: what the ring holds were never taken faster than 4 a second (a few ms of timer slack).
        let pace = Rewind.debugDates
        let minGap = zip(pace.dropFirst(), pace).map { $0.timeIntervalSince($1) }.min() ?? 1
        check(minGap >= 1 / Rewind.perSecond - 0.02, "at most 4 frames a second (closest \(Int(minGap * 1000)) ms)")
        let draws = h.drawMs.sorted()
        let onGaps = await scroll(m.pane.transcript)

        // While the user scrolls (real scroll events, as the wheel sends them, of no distance) no frame is drawn, even as
        // the window draws; one comes once the user stops.
        await pause(1)
        // Judged by when each frame was drawn, not by the count: a frame drawn just before the first event may still be
        // encoding and join the ring during the scroll (one drawn 1 ms before it counted as «while»).
        let t0 = Date()
        for _ in 0..<20 {
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0),
               let e = NSEvent(cgEvent: cg) { NSApp.postEvent(e, atStart: false) }
            theme.needsDisplay = true
            await pause(0.1)
        }
        let t1 = Date()
        await pause(0.3)
        let during = Rewind.debugDates.filter { $0 > t0.addingTimeInterval(0.05) && $0 <= t1 }
        check(during.isEmpty, "while he scrolls: no frame", "\(during.map { Int($0.timeIntervalSince(t0) * 1000) }) ms")
        await pause(1)
        let after = Rewind.debugDates.filter { $0 > t1 }
        check(after.count == 1, "once he stops: one frame", "\(after.map { Int($0.timeIntervalSince(t1) * 1000) }) ms after")

        // A second pair, off and on, in the same minutes.
        Rewind.shared.set(false)
        let offStream2 = await stream(ctl, "LIST-ANSWER three")
        Rewind.shared.set(true)
        let onStream2 = await stream(ctl, "LIST-ANSWER four")
        let streamed2 = Rewind.held

        // A saved set: its pictures and index.
        if let set = Rewind.save(why: "check") {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: set.path)) ?? []).sorted()
            let jpgs = names.filter { $0.hasSuffix(".jpg") }
            let index = (try? JSONSerialization.jsonObject(with: Data(contentsOf: set.appendingPathComponent("index.json")))) as? [String: Any]
            let frames = index?["frames"] as? [[String: Any]] ?? []
            check(!jpgs.isEmpty && jpgs.count == frames.count && frames.map { $0["file"] as? String ?? "" } == jpgs,
                  "save: every frame and its line in index.json", "\(jpgs.count) files, \(frames.count) lines")
            let ts = frames.compactMap { $0["ts"] as? String }
            check(ts == ts.sorted() && ts.count == frames.count, "save: times in order")
            check(frames.allSatisfy { ($0["bytes"] as? Int) == (try? Data(contentsOf: set.appendingPathComponent($0["file"] as? String ?? "")).count) },
                  "save: each size as written")
            if let last = jpgs.last, let img = NSImage(contentsOf: set.appendingPathComponent(last)),
               let rep = img.representations.first {
                check(rep.pixelsWide == Int(theme.bounds.width * Rewind.scale) && rep.pixelsHigh == Int(theme.bounds.height * Rewind.scale),
                      "save: a frame is the window at 1 pixel a point", "\(rep.pixelsWide)×\(rep.pixelsHigh)")
            } else { check(false, "save: the last frame reads as a picture") }
            check(set.deletingLastPathComponent().deletingLastPathComponent() == Diag.dir, "save: under the log's folder")
        } else { check(false, "save: a set was written") }

        // A stall saves the minute before it by itself.
        let rewindDir = Diag.dir!.appendingPathComponent("rewind")
        func stalls() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: rewindDir.path)) ?? []).filter { $0.hasSuffix("-stall") } }
        let stallsBefore = stalls().count
        usleep(450_000)
        await pause(2)
        check(stalls().count == stallsBefore + 1, "a stall saves a set", "\(stalls())")

        // The bounds, on the ring itself: 60 s, and its bytes.
        let now = Date()
        Rewind.keep(Rewind.Shot(date: now.addingTimeInterval(-61), jpeg: Data(count: 10), crumb: "old", drawMs: 0))
        Rewind.keep(Rewind.Shot(date: now, jpeg: Data(count: 10), crumb: "new", drawMs: 0))
        check(Rewind.debugDates.first.map { now.timeIntervalSince($0) <= Rewind.keepSeconds } ?? false, "the ring keeps 60 s")
        for _ in 0..<40 { Rewind.keep(Rewind.Shot(date: Date(), jpeg: Data(count: 1 << 20), crumb: "", drawMs: 0)) }
        check(Rewind.held.bytes <= Rewind.maxBytes, "the ring keeps its byte bound", "\(Rewind.held.bytes)")

        if let out, let img = Rewind.draw(theme), let d = Rewind.jpeg(img) {
            try? d.write(to: URL(fileURLWithPath: out + "/frame.jpg"))
        }
        Rewind.shared.set(false)
        check(!Rewind.armed && Rewind.held.count == 0 && Diag.onStall.withLock({ $0 == nil }) && !FileManager.default.fileExists(atPath: Rewind.file.path),
              "off again: the ring emptied, the hook and the flag gone")

        SelfTest.log("COST window \(Int(theme.bounds.width))×\(Int(theme.bounds.height)) pt; frames held \(h.count), \(f1(Double(h.bytes) / 1_048_576)) MB")
        let draws2 = streamed2.drawMs.sorted()
        SelfTest.log("COST main thread per frame while streaming: median \(f1(pct(draws, 0.5))) ms, p90 \(f1(pct(draws, 0.9))) ms (second run \(f1(pct(draws2, 0.5))) / \(f1(pct(draws2, 0.9))) ms)")
        SelfTest.log("COST frames: \(streamed) in \(f1(onStream.seconds)) s of streaming; second run \(streamed2.count) held")
        SelfTest.log("COST streaming CPU: off \(f1(offStream.cpu * 100))% over \(f1(offStream.seconds)) s, on \(f1(onStream.cpu * 100))% over \(f1(onStream.seconds)) s; again off \(f1(offStream2.cpu * 100))% over \(f1(offStream2.seconds)) s, on \(f1(onStream2.cpu * 100))% over \(f1(onStream2.seconds)) s")
        SelfTest.log("COST idle CPU: off \(f1(offIdle * 100))%, on \(f1(onIdle * 100))%")
        SelfTest.log("COST memory: start \(f1(fp0)) MB, after the stream off \(f1(fpOffStream)) MB, after the stream on \(f1(fpOnStream)) MB")
        SelfTest.log("COST scroll gaps at 60 steps/s: off median \(f1(pct(offGaps, 0.5))) p95 \(f1(pct(offGaps, 0.95))) max \(f1(offGaps.last ?? 0)) ms, over 33 ms \(offGaps.filter { $0 > 33 }.count); on median \(f1(pct(onGaps, 0.5))) p95 \(f1(pct(onGaps, 0.95))) max \(f1(onGaps.last ?? 0)) ms, over 33 ms \(onGaps.filter { $0 > 33 }.count)")
        finish()
    }

    private static func finish() {
        SelfTest.log("debug1213: \(pass)/\(pass + fail)")
        SelfTest.log(fail == 0 ? "ALL OK" : "\(fail) FAILED")
    }
}
#endif
