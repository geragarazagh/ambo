// The running wave of a dictation, one drawing for the Mac's composer (ComposerDictation.swift) and the phone's
// (ios/app/DictationRow.swift): Core Animation only, so both move alike.
import QuartzCore

/// Its place is a function of the time alone, handed to the system's compositor as one long even motion: it runs at
/// the screen's own rate however the levels arrive and whatever the main thread is at (an answer being laid out beside
/// it). A bar is drawn once its sound is known and never changes.
@MainActor final class WaveDrawing {
    /// 50 ms of sound a bar, 80 pt a second.
    static let perBar = 0.05, pitch: CGFloat = 4, bar: CGFloat = 2, height: CGFloat = 30
    private static var speed: CGFloat { pitch / perBar }

    let layer = CALayer()
    var still = false   // Reduce Motion: no light over the grey wave
    var colors: (live: CGColor, read: CGColor, light: CGColor)? { didSet { paint() } }
    private let bars = CAShapeLayer(), light = CAShapeLayer()
    private let sweep = CAGradientLayer(), edge = CAGradientLayer()
    private var bounds = CGRect.zero
    private var since: Date?, stopped: Date?
    private var levels: [Float] = []
    /// How far the wave runs behind the voice, so that a bar's sound is always here before the bar comes in at the edge.
    private var lag = 0.0
    private var anchored = Date.distantPast

    init() {
        layer.anchorPoint = .zero
        layer.masksToBounds = true
        // The oldest bars fade out at the left.
        let clear = CGColor(gray: 0, alpha: 0), full = CGColor(gray: 0, alpha: 1)
        edge.startPoint = CGPoint(x: 0, y: 0.5); edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.colors = [clear, full]
        layer.mask = edge
        for l in [bars, light] { l.anchorPoint = .zero; layer.addSublayer(l) }
        sweep.startPoint = CGPoint(x: 0, y: 0.5); sweep.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.colors = [0, 0.5, 1, 0.5, 0].map { CGColor(gray: 0, alpha: $0) }
        light.mask = sweep
        light.isHidden = true
    }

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
        guard let colors else { return }
        bars.fillColor = stopped == nil ? colors.live : colors.read
        light.fillColor = colors.light
    }

    /// The light over the grey wave; with Reduce Motion the wave stands grey and still.
    private func shine() {
        light.isHidden = stopped == nil || still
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

    func layout(_ size: CGSize) {
        guard size != bounds.size else { return }
        bounds = CGRect(origin: .zero, size: size)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.bounds = bounds
        edge.frame = bounds
        edge.locations = [0, NSNumber(value: bounds.width > 0 ? min(1, 40 / Double(bounds.width)) : 0)]
        CATransaction.commit()
        guard since != nil else { return }
        draw(); place(); shine()
    }
}
