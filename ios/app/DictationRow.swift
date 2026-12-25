// Over the chat list a recording goes on, with no composer in sight: that it runs, for how long, and the ways to end it.
import SwiftUI

/// Ended here, its words go to the chat it was last in.
struct RecordingBar: View {
    let voice: PhoneDictation
    @Environment(\.undoManager) private var undo
    @ScaledMetric private var glyph: CGFloat = 30
    @ScaledMetric private var cross: CGFloat = 15

    var body: some View {
        HStack(spacing: 10) {
            // At the far end from «stop»: a thumb that means one does not reach the other.
            Button("Cancel Dictation", systemImage: "xmark") { Haptic.tap(); voice.cancel(undo: undo) }
                .labelStyle(.iconOnly)
                .font(.system(size: cross, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .modifier(SmallTap())
                .accessibilityIdentifier("cancelDictation")
            Spacer()
            TimelineView(.periodic(from: voice.since ?? .now, by: 1)) { t in
                let s = Int(max(0, t.date.timeIntervalSince(voice.since ?? t.date)) + 0.05)
                SwiftUI.Text("\(s / 60):" + String(format: "%02d", s % 60))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button { Haptic.tap(); voice.end(send: false) } label: { StopMark().frame(width: glyph, height: glyph) }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop Dictation")
                .modifier(SmallTap())
                .accessibilityIdentifier("listStopDictation")
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}
