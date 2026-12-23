// The composer while the person speaks: only the text is taken away. The wave stands in its place, one line high however
// long the text is, the time at its end, and the microphone becomes «stop»; +, the model, the effort and Send stay and work. Files are added, looked at and
// taken off as always, and quotes stand as tiles in the files' row, since the text that holds them is out of sight. While the last words are read the wave stands still, grey, a light going over it. The look and its numbers
// were chosen on a film drawn first (dev/ambo.md, «Voice»: look/voice/redo).
import AppKit

/// The wave (WaveDrawing.swift) as a view of the composer's.
@MainActor final class DictationWave: NSView {
    static let height = WaveDrawing.height
    private let wave = WaveDrawing()

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.addSublayer(wave.layer)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        paint()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(since: Date?, stopped: Date?, levels: [Float]) {
        wave.still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        wave.show(since: since, stopped: stopped, levels: levels)
        setAccessibilityLabel(stopped == nil ? "Recording" : "Recognizing")
    }
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            wave.colors = (NSColor.systemRed.cgColor, NSColor.tertiaryLabelColor.cgColor, NSColor.labelColor.cgColor)
        }
    }
    override func layout() { super.layout(); wave.layout(bounds.size) }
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
