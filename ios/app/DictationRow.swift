// What stands in the text's place while a dictation runs: the × that throws it away, the wave (Sources/WaveDrawing.swift, the
// Mac's own) and the time. The × is at the far end from «stop» and Send: a thumb that means one of them does not reach it.
import SwiftUI

struct DictationRow: View {
    /// Read here alone: its levels change ten times a second, and read by the composer they made all of it anew each time, an
    /// open + menu with it.
    let voice: PhoneDictation
    let cancel: () -> Void
    @ScaledMetric private var glyph: CGFloat = 15

    var body: some View {
        let since = voice.since, stopped = voice.stopped, levels = voice.levels
        HStack(spacing: 10) {
            // Its place stays while the last words are read, so the wave does not move.
            Button("Cancel Dictation", systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
                .font(.system(size: glyph, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .modifier(SmallTap())
                .opacity(voice.recording ? 1 : 0)
                .disabled(!voice.recording)
                .accessibilityIdentifier("cancelDictation")
            Wave(since: since, stopped: stopped, levels: levels)
                .frame(height: WaveDrawing.height)
                .accessibilityElement()
                .accessibilityLabel(stopped == nil ? "Recording" : "Recognizing")
                .accessibilityIdentifier("wave")
            TimelineView(.periodic(from: since ?? .now, by: 1)) { t in
                let s = Int(max(0, (stopped ?? t.date).timeIntervalSince(since ?? t.date)) + 0.05)
                SwiftUI.Text("\(s / 60):" + String(format: "%02d", s % 60))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 34)
    }
}

/// Over the chat list a recording goes on: seen there, thrown away or ended there. Ended, its words go to the chat it was last in.
struct RecordingBar: View {
    let voice: PhoneDictation
    @Environment(\.undoManager) private var undo
    @ScaledMetric private var glyph: CGFloat = 30

    var body: some View {
        HStack(spacing: 6) {
            DictationRow(voice: voice) { Haptic.tap(); voice.cancel(undo: undo) }
            Button { Haptic.tap(); voice.end(send: false) } label: { StopMark().frame(width: glyph, height: glyph) }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop Dictation")
                .modifier(SmallTap())
                .accessibilityIdentifier("listStopDictation")
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

private struct Wave: UIViewRepresentable {
    let since: Date?, stopped: Date?
    let levels: [Float]
    @Environment(\.accessibilityReduceMotion) private var still

    final class View: UIView {
        let wave = WaveDrawing()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            layer.addSublayer(wave.layer)
            paint()
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (v: View, _: UITraitCollection) in v.paint() }
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        private func paint() {
            func c(_ u: UIColor) -> CGColor { u.resolvedColor(with: traitCollection).cgColor }
            wave.colors = (c(.systemRed), c(.tertiaryLabel), c(.label))
        }
        override func layoutSubviews() { super.layoutSubviews(); wave.layout(bounds.size) }
    }
    func makeUIView(context: Context) -> View { View() }
    func updateUIView(_ v: View, context: Context) {
        v.wave.still = still
        v.wave.show(since: since, stopped: stopped, levels: levels)
    }
}
