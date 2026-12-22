// The composer while the person speaks: the row of controls becomes × (Cancel), a red dot, the running wave and the time,
// ✓ (the words into the field) and Send (the words sent at once); while the last words are read, a spinner. The chat's
// text, files and quotes stay where they are over it.
import AppKit

/// The dot, the wave of the last seconds, newest at the right, and the time.
@MainActor final class DictationWave: NSView {
    var levels: [Double] = [] { didSet { needsDisplay = true } }
    var since: Date?
    private let time = NSTextField(labelWithString: "0:00")

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.translatesAutoresizingMaskIntoConstraints = false
        time.setAccessibilityLabel("Recording")
        addSubview(time)
        NSLayoutConstraint.activate([time.trailingAnchor.constraint(equalTo: trailingAnchor), time.centerYAnchor.constraint(equalTo: centerYAnchor),
                                     heightAnchor.constraint(equalToConstant: 26)])
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func tick() {
        let s = Int(max(0, since.map { Date().timeIntervalSince($0) } ?? 0))
        time.stringValue = "\(s / 60):" + String(format: "%02d", s % 60)
    }

    private static let bar: CGFloat = 2, step: CGFloat = 4, dot: CGFloat = 7

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: NSRect(x: 4, y: (bounds.midY - Self.dot / 2).rounded(), width: Self.dot, height: Self.dot)).fill()
        let left: CGFloat = 20, right = time.frame.minX - 10
        guard right > left else { return }
        NSColor.labelColor.setFill()
        var x = (right - Self.bar).rounded()
        for l in levels.reversed() {
            guard x >= left else { break }
            // A silent moment is a dot, so the row is seen to run while nothing is said.
            let h = max(Self.bar, (CGFloat(l) * (bounds.height - 4)).rounded())
            NSBezierPath(roundedRect: NSRect(x: x, y: bounds.midY - h / 2, width: Self.bar, height: h), xRadius: 1, yRadius: 1).fill()
            x -= Self.step
        }
    }
}
