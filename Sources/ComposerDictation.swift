// «Stop» in the microphone's place while a dictation runs, all that a dictation shows in the composer (his word 2026-12-25: a wave,
// the time and × in the text's place kept him from typing).
import AppKit

/// A picture over the button, which stays the button.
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
