// The model's work on the phone, as on the Mac (the transcript on the phone the same as the Mac's;
// 19:57: one consistent look, collapsed by default, opening on a tap, clear and easy on the eye, never a running step's
// whole command in big grey lines). Each run of work between two pieces of prose is one quiet line, the Mac's own
// summary («Edited 1 file, ran 3 commands», «Thought for 8s») with a chevron; a tap lists its steps, one line each
// (glyph, verb, the detail in small monospaced type, cut at the end); a tap on a step opens what it did: the thinking as
// quiet text, a tool's input and output in small monospaced blocks that scroll inside a bounded height. Viewing only.
import SwiftUI

enum WorkText {
    static let workedFor = "Worked for %@"

    /// «6s», «1m 3s», «1h 2m»: the Mac's WorkText.duration.
    static func duration(_ t: Double) -> String {
        let s = max(1, Int(t.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return s / 60 % 60 == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(s / 60 % 60)m"
    }
}

/// The dim line that closes a turn, as on the Mac: «Worked for» and the time the answer came («Worked for 21s · 9:18
/// AM», MessageTimes), then Copy as its glyph (a checkmark once copied, as ChatGPT draws it) and the system's Share of
/// the turn's answer. The glyphs in the very colour of the words (drawn
/// darker, they looked hidden): plain buttons in the line's secondary style, not a tint.
struct WorkedLine: View {
    let seconds: Double
    var answer = ""
    var end: Date? = nil
    @State private var copied = false
    /// The check mark's way back to the copy glyph; a second tap starts it again (the first
    /// tap's timer took the check mark away right after the second).
    @State private var uncopy: Task<Void, Never>?
    var body: some View {
        HStack(spacing: 14) {
            Text(MessageTimes.worked(String(format: WorkText.workedFor, WorkText.duration(seconds)), end: end))
                .accessibilityIdentifier("workedFor")
            if !answer.isEmpty {
                Button {
                    UIPasteboard.general.string = answer
                    Haptic.tap()
                    copied = true
                    uncopy?.cancel()
                    uncopy = Task { @MainActor in
                        try? await Task.sleep(for: CopyGlyph.shown)
                        if !Task.isCancelled { copied = false }
                    }
                } label: {
                    CopyGlyph(copied: copied).modifier(TapRoom())
                }
                .accessibilityIdentifier("copyAnswer")
                ShareLink(item: answer) { Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly).modifier(TapRoom()) }
                    .simultaneousGesture(TapGesture().onEnded { Haptic.tap() })
                    .accessibilityIdentifier("shareAnswer")
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
    }
}

/// Copy's glyph, a check mark for a moment once copied. Both stand in one frame as wide as the wider, so what is beside it does
/// not move, and the change takes half the system's time (his recording 2026-12-20: Share jumped left and right, the mark came slowly).
struct CopyGlyph: View {
    static let shown: Duration = .seconds(0.9)
    let copied: Bool
    var body: some View {
        ZStack {
            Image(systemName: "doc.on.doc").hidden()
            Image(systemName: "checkmark").hidden()
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace, options: .speed(2)))
        }
        .animation(.easeOut(duration: 0.12), value: copied)
        .accessibilityElement()
        .accessibilityLabel(Text(copied ? "Copied" : "Copy"))
    }
}

/// A small glyph's tap area grown to the 44-point height Apple's guidelines ask for, and sideways to half the gap to
/// its neighbour, without moving anything drawn (Copy and Share under an answer were about
/// 15 points square, so a tap often missed or hit the other).
private struct TapRoom: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.vertical, 14)
            .padding(.horizontal, 7)
            .contentShape(Rectangle())
            .padding(.vertical, -14)
            .padding(.horizontal, -7)
    }
}

struct WorkRunView: View {
    let run: RemoteRun
    /// For a run that ends its turn (`worked`): the turn's answer to copy and when it was answered (Turns.answered).
    var answer = ""
    var end: Date? = nil
    @Environment(AmboModel.self) private var model

    var body: some View {
        let open = model.openRuns.contains(run.id)
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if open { model.openRuns.remove(run.id) } else { model.openRuns.insert(run.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(run.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workRun")
            .accessibilityValue(open ? "expanded" : "collapsed")
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(run.steps) { StepView(step: $0) }
                }
                .transition(.opacity)
            }
            if let w = run.worked { WorkedLine(seconds: w, answer: answer, end: end) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StepView: View {
    let step: RemoteStep
    @Environment(\.foundWords) private var words
    @Environment(AmboModel.self) private var model

    var body: some View {
        let open = model.openSteps.contains(step.id)
        let hasBody = !(step.input ?? "").isEmpty || !(step.output ?? "").isEmpty
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard hasBody else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    if open { model.openSteps.remove(step.id) } else { model.openSteps.insert(step.id) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // A failed step's glyph, and only it, in the system red, as on the Mac.
                    Image(systemName: UIImage(systemName: step.symbol) == nil ? "gearshape" : step.symbol)
                        .font(.footnote)
                        .foregroundStyle(step.failed ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(step.verb)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                    if !step.detail.isEmpty {
                        Text({ var a = AttributedString(step.detail); a.mark(words); return a }())
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if step.failed {
                        Text("failed").font(.footnote).foregroundStyle(.secondary).layoutPriority(1)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle().inset(by: -3))   // half the gap to the next step
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workStep")
            .accessibilityValue(hasBody ? open ? "expanded" : "collapsed" : "")
            .accessibilityRemoveTraits(hasBody ? [] : .isButton)
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    if step.thinking {
                        StepBlock(text: step.input ?? "", mono: false)
                    } else {
                        // An edit's lines as the Mac colours them: removed on a faint red, added on a faint green.
                        let edit = ["Edited", "Wrote"].contains(step.verb) || ["pencil", "square.and.pencil"].contains(step.symbol)
                        if let i = step.input, !i.isEmpty {
                            StepBlock(text: i, mono: true, diff: edit ? (step.symbol == "square.and.pencil" ? .written : .hunks) : nil)
                        }
                        if let o = step.output, !o.isEmpty { StepBlock(text: o, mono: true, diff: edit ? .hunks : nil) }
                    }
                }
                .padding(.leading, 26)
                .transition(.opacity)
            }
        }
    }
}

/// A step's text: small, in a block that scrolls inside a bounded height (and sideways, for code), never huge.
private struct StepBlock: View {
    enum Diff { case hunks, written }

    let text: String
    let mono: Bool
    var diff: Diff? = nil
    @Environment(\.foundWords) private var words
    /// The block's width: a line shorter than it stays at the leading edge (a scroll view centres narrower content).
    @State private var width: CGFloat = 0

    private var foundAt: UnitPoint? {
        guard let r = words?.best(in: text) else { return nil }
        return UnitPoint(x: 0, y: CGFloat(text[..<r.lowerBound].count { $0 == "\n" }) / CGFloat(max(1, text.count { $0 == "\n" })))
    }

    var body: some View {
        ScrollView(mono ? [.vertical, .horizontal] : .vertical) {
            Text({ var a = diff.map { Self.colored(text, $0) } ?? AttributedString(text); a.mark(words); return a }())
                .font(mono ? .caption.monospaced() : .footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: mono, vertical: true)
                .padding(10)
                .frame(minWidth: width, maxWidth: mono ? nil : .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Opened from a search, at the line that holds the words: it may be far down.
        .defaultScrollAnchor(foundAt)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .frame(maxWidth: .infinity, maxHeight: 220, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("stepBody")
    }

    /// The Mac's colorDiff (TranscriptWork.swift): inside a hunk (after an «@@» line) a line's own «-» or «+» decides;
    /// for a written file every line after the first blank one is added.
    static func colored(_ text: String, _ diff: Diff) -> AttributedString {
        var out = AttributedString()
        var inHunk = false, content = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            var a = AttributedString(String(line) + (i < lines.count - 1 ? "\n" : ""))
            var added = false, removed = false
            switch diff {
            case .written:
                if content { added = true } else if line.isEmpty { content = true }
            case .hunks:
                if line.hasPrefix("@@") { inHunk = true }
                else if inHunk, line.hasPrefix("-") { removed = true }
                else if inHunk, line.hasPrefix("+") { added = true }
                else if !line.hasPrefix(" ") { inHunk = false }
            }
            if removed { a.backgroundColor = Color.red.opacity(0.12); a.foregroundColor = .red }
            if added { a.backgroundColor = Color.green.opacity(0.14) }
            out += a
        }
        return out
    }
}
