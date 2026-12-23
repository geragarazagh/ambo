// The composer while the person speaks: only the text is taken away. The wave stands in its place, one line high however
// long the text is, the time at its end, and the microphone becomes «stop»; +, the model, the effort and Send stay and work. Files are added, looked at and
// taken off as always, and quotes stand as tiles in the files' row, since the text that holds them is out of sight. While the last words are read the wave stands still, grey, a light going over it. The look and its numbers
// were chosen on a film drawn first (dev/ambo.md, «Voice»: look/voice/redo).
import AppKit

/// The wave. Its place is a function of the time alone, handed to the window server as one long even motion: it runs at
/// the screen's own rate however the levels arrive and whatever the main thread is at (an answer being laid out beside
/// it). A bar is drawn once its sound is known and never changes.
@MainActor final class DictationWave: NSView {
    /// 50 ms of sound a bar, 80 pt a second.
    static let perBar = 0.05, pitch: CGFloat = 4, bar: CGFloat = 2, height: CGFloat = 30
    private static var speed: CGFloat { pitch / perBar }

    private let bars = CAShapeLayer(), light = CAShapeLayer()
    private let sweep = CAGradientLayer(), edge = CAGradientLayer()
    private var since: Date?, stopped: Date?
    private var levels: [Float] = []
    /// How far the wave runs behind the voice, so that a bar's sound is always here before the bar comes in at the edge.
    private var lag = 0.0
    private var anchored = Date.distantPast

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = true
        // The oldest bars fade out at the left.
        edge.startPoint = CGPoint(x: 0, y: 0.5); edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        layer?.mask = edge
        for l in [bars, light] { l.anchorPoint = .zero; layer?.addSublayer(l) }
        sweep.startPoint = CGPoint(x: 0, y: 0.5); sweep.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.colors = [0, 0.5, 1, 0.5, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
        light.mask = sweep
        light.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        paint()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `since` nil: nothing to show. `stopped`: the recording has ended and its last words are being read.
    func show(since: Date?, stopped: Date?, levels: [Float]) {
        let begun = since != self.since, ended = stopped != self.stopped
        self.since = since; self.stopped = stopped; self.levels = levels
        guard let since else { bars.removeAllAnimations(); light.removeAllAnimations(); light.isHidden = true; bars.path = nil; return }
        let behind = (stopped ?? Date()).timeIntervalSince(since) - Double(levels.count) * Self.perBar
        // The first sound comes a moment after the microphone opens; later the wave gives way only when the sound is late.
        if begun { lag = levels.isEmpty ? 0.25 : behind + 0.05 }
        let late = stopped == nil && !levels.isEmpty && behind > lag
        if late { lag = behind + 0.05 }
        draw()
        if begun || ended || late || Date().timeIntervalSince(anchored) > 3000 { place() }
        if begun || ended { paint(); shine() }
        setAccessibilityLabel(stopped == nil ? "Recording" : "Recognizing")
    }

    /// Where the wave's beginning stands at `t`: the voice of that moment, less the lag, is at the right edge.
    private func x(at t: Date) -> CGFloat { bounds.width - CGFloat(t.timeIntervalSince(since ?? t) - lag) * Self.speed }

    private func place() {
        guard since != nil else { return }
        anchored = Date()
        let from = x(at: stopped ?? anchored)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [bars, light] {
            l.removeAnimation(forKey: "run")
            l.position = CGPoint(x: from, y: 0)
        }
        CATransaction.commit()
        guard stopped == nil else { return }
        let run = CABasicAnimation(keyPath: "position.x")
        run.fromValue = from; run.toValue = from - 3600 * Self.speed
        run.duration = 3600
        run.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        bars.add(run, forKey: "run")
    }

    /// The bars that can be in sight.
    private func draw() {
        let seen = Int(bounds.width / Self.pitch) + 12, first = max(0, levels.count - seen)
        let p = CGMutablePath(), tall = min(Self.height, bounds.height)
        for i in first..<max(first, levels.count) {
            let h = max(Self.bar, CGFloat(levels[i]) * tall)   // silence is a row of dots, so it is seen to run
            p.addRoundedRect(in: CGRect(x: CGFloat(i + 1) * Self.pitch - Self.bar, y: (bounds.height - h) / 2, width: Self.bar, height: h),
                             cornerWidth: Self.bar / 2, cornerHeight: Self.bar / 2)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bars.path = p; light.path = p
        CATransaction.commit()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bars.fillColor = (stopped == nil ? NSColor.systemRed : NSColor.tertiaryLabelColor).cgColor
            light.fillColor = NSColor.labelColor.cgColor
        }
    }

    /// The light over the grey wave; with Reduce Motion the wave stands grey and still.
    private func shine() {
        light.isHidden = stopped == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        sweep.removeAllAnimations()
        guard !light.isHidden else { return }
        let w: CGFloat = 200, left = -light.position.x
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sweep.frame = CGRect(x: left - w, y: 0, width: w, height: bounds.height)
        CATransaction.commit()
        let go = CABasicAnimation(keyPath: "position.x")
        go.fromValue = left - w / 2; go.toValue = left + bounds.width + w / 2
        go.duration = 1.3
        go.repeatCount = .infinity
        sweep.add(go, forKey: "go")
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        edge.frame = bounds
        edge.locations = [0, NSNumber(value: bounds.width > 0 ? min(1, 40 / Double(bounds.width)) : 0)]
        CATransaction.commit()
        guard since != nil else { return }
        draw(); place(); shine()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
}

/// «Stop» in the microphone's place: a picture over the button, which stays the button.
@MainActor final class StopMark: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        NSColor.white.setFill()
        let s: CGFloat = 9
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - s / 2, y: bounds.midY - s / 2, width: s, height: s), xRadius: 2, yRadius: 2).fill()
    }
}
