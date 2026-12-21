// Timing scenarios for the main window, built only with the stand-ins and started by AMBO_SELFTEST=perf: window
// resizes (plain and animated, which AppKit runs as a live resize) and files dropped on the pane, each measured as
// the main thread's own time for the change plus its layout and display, and the longest stall of a 5 ms heartbeat
// timer while it ran. Results go to $AMBO_SELFTEST_LOG as «PERF name …» lines.
import AppKit

@MainActor enum Perf {
    /// The longest gap between two ticks of a 5 ms timer, in ms: how long the main thread was held.
    @MainActor private final class Heartbeat {
        var last = CACurrentMediaTime()
        var worst = 0.0
        var timer: Timer?
        func start() {
            last = CACurrentMediaTime(); worst = 0
            let t = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = CACurrentMediaTime()
                    self.worst = max(self.worst, (now - self.last) * 1000)
                    self.last = now
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        func stop() -> Double { timer?.invalidate(); return worst }
    }

    private static func ms(_ body: () -> Void) -> Double {
        let t = CACurrentMediaTime()
        body()
        return (CACurrentMediaTime() - t) * 1000
    }

    private static func stats(_ name: String, _ xs: [Double], stall: Double) {
        let s = xs.sorted()
        guard !s.isEmpty else { return }
        SelfTest.log(String(format: "PERF %@ n=%d median=%.1fms p90=%.1fms max=%.1fms total=%.0fms stall=%.0fms",
                            name, s.count, s[s.count / 2], s[s.count * 9 / 10], s.last ?? 0, s.reduce(0, +), stall))
    }

    /// AMBO_SELFTEST=perf-switch: switching between the largest chats as a click in the sidebar does it (the pane loads
    /// the chat, the window lays it out and draws), three rounds; first visits and returns are counted apart, since a
    /// return may be served from what the pane kept. Review M-3 (2026-12-12): the user's log put switch stalls at ~0.4 s.
    static func runSwitch() async {
        guard let main = (NSApp.delegate as? AppDelegate)?.main, let w = main.window else { SelfTest.log("PERF no window"); return }
        let hb = Heartbeat()
        try? await Task.sleep(for: .seconds(1))
        let chats = Store.shared.chats.values.sorted { $0.messages.count > $1.messages.count }.prefix(8)
        SelfTest.log("PERF switch chats=\(chats.map { $0.messages.count })")
        var first: [Double] = [], back: [Double] = [], seen = Set<UUID>()
        hb.start()
        for _ in 0..<3 {
            for c in chats {
                let t = ms {
                    main.show(c.id)
                    main.sidebar.select(c.id)
                    w.displayIfNeeded()
                }
                if seen.insert(c.id).inserted { first.append(t) } else { back.append(t) }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        stats("switch-first", first, stall: 0)
        stats("switch-return", back, stall: hb.stop())
    }

    static func run() async {
        guard let w = (NSApp.delegate as? AppDelegate)?.main?.window else { SelfTest.log("PERF no window"); return }
        let pane = (NSApp.delegate as? AppDelegate)?.main?.pane
        let base = w.frame
        let hb = Heartbeat()
        try? await Task.sleep(for: .seconds(1))
        SelfTest.log("PERF chat messages=\(pane?.controller?.chat?.messages.count ?? -1)")

        // 1. Plain resizes, each followed by its layout and display, as one frame of a drag would be.
        for (label, widths) in [("resize-wide", stride(from: 1500, to: 1200, by: -15)),
                                ("resize-narrow", stride(from: 1200, to: 900, by: -15)),
                                ("resize-zoomed", stride(from: 1500, to: 1100, by: -20))] {
            // At a larger text size the column is wider than the window allows, so every step re-wraps it.
            if label == "resize-zoomed" { TranscriptView.setZoomStep(TranscriptView.zoomPercents.count - 1) ; try? await Task.sleep(for: .seconds(2)) }
            hb.start()
            var times: [Double] = []
            for wd in widths {
                var f = w.frame
                f.size = NSSize(width: CGFloat(wd), height: 900)
                times.append(ms {
                    w.setFrame(f, display: false)
                    w.displayIfNeeded()
                })
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(300))
            stats(label, times, stall: hb.stop())
            if label == "resize-zoomed" { TranscriptView.setZoomStep(TranscriptView.defaultZoomStep); try? await Task.sleep(for: .seconds(1)) }
        }

        // 2. Animated resizes (AppKit runs them as a live resize: viewWillStartLiveResize … viewDidEndLiveResize).
        hb.start()
        var anim: [Double] = []
        for wd in [1100.0, 1450.0, 1000.0, 1300.0] {
            var f = w.frame
            f.size = NSSize(width: wd, height: 880)
            // Beyond the animation's own length: what the app adds to a live resize.
            let own = w.animationResizeTime(f) * 1000
            anim.append(ms { w.setFrame(f, display: true, animate: true) } - own)
            try? await Task.sleep(for: .milliseconds(200))
        }
        stats("resize-animated-overhead", anim, stall: hb.stop())

        // 3. Files dropped on the pane (what DropView passes on), then taken away again.
        // PERF_FILES: a file listing the paths to drop, one per line.
        let list = ProcessInfo.processInfo.environment["PERF_FILES"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        let files = list.split(separator: "\n").map(String.init)
        if let pane, !files.isEmpty {
            hb.start()
            var drops: [Double] = []
            var clears: [Double] = []
            for _ in 0..<5 {
                drops.append(ms {
                    pane.composer.addFiles(files)
                    w.displayIfNeeded()
                })
                try? await Task.sleep(for: .milliseconds(400))
                clears.append(ms {
                    pane.composer.draft = ComposerDraft()
                    w.displayIfNeeded()
                })
                try? await Task.sleep(for: .milliseconds(200))
            }
            stats("drop-\(files.count)", drops, stall: hb.stop())
            stats("drop-clear", clears, stall: 0)
        }
        w.setFrame(base, display: true)
    }
}
