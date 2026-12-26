// The chat's feed: every row's height is known exactly before the row is shown, so nothing the user scrolls over changes its
// place. It replaced SwiftUI's LazyVStack (2026-12-20), which guesses the heights it has not measured and corrects the guess under
// the finger: the feed jerked back on every pull up, stood on a blank screen over the first message, and a tap on the status bar
// or the jump button landed where the guess was. It also laid every text out again at every pass, a quarter of the main
// thread's time on an iPhone 15 Pro (Time Profiler).
//
// How it works: the chat is cut into rows (FeedBuilder): a paragraph, a list, a table, a message of the user's, a run of work.
// Rows are measured from the end up: two screens at once, the rest in slices of a few milliseconds. A row not measured yet is not
// in the feed at all, and when it joins at the top the offset moves by exactly its height, so the screen stands still. Only the rows
// near the screen have views. Whoever stands at the end is kept there; whoever reads above keeps the line under their eyes.
import SwiftUI
import UIKit

struct FeedRow: Equatable {
    enum Kind: Equatable {
        /// A quiet centred line, by its accessibility name: the time, the model, the compaction.
        case note(String, name: String)
        case pill(RemoteMessage)
        /// What the app itself sent (the resume after a limit).
        case auto(String)
        case prose(String, quiet: Bool)
        case block(Segment, media: [RemoteFile], quiet: Bool)
        case files([RemoteFile])
        case worked(Double, answer: String, end: Date?)
        /// `open`: the run's steps shown, and which of them are open, since both change the height.
        case run(RemoteRun, answer: String, end: Date?, open: Set<UUID>?)
        case line(String, opens: Bool)
        case actions([String])
    }
    /// The answer being written, and the one cut where the Mac was lost.
    enum Live: Equatable { case no, streaming, cut }

    let id: String
    /// The space over the row.
    var gap: CGFloat
    var kind: Kind
    var live = Live.no
    /// The words of the search that led here, in the rows of the message it found.
    var marks: String? = nil
}

/// Where the feed goes when the chat was opened from a search.
struct FeedPlace: Equatable {
    let count: Int
    let row: String
    let query: String

    /// The found message's rows marked, and the one of them that holds the most of the words.
    @MainActor static func mark(_ rows: [FeedRow], _ found: AmboModel.Found?) -> ([FeedRow], FeedPlace?) {
        guard let f = found, f.settled, let m = f.message else { return (rows, nil) }
        let words = SearchWords(f.query), whole = f.run.map { "run-\($0)" } ?? "\(m)", part = whole + "-"
        var out = rows, best: (row: String, words: Int)?
        for i in rows.indices where rows[i].id == whole || rows[i].id.hasPrefix(part) || rows[i].id == "files-\(m)" {
            out[i].marks = f.query
            let n = words.words.count - words.missing(from: text(rows[i].kind)).count
            if n > best?.words ?? -1 { best = (rows[i].id, n) }
        }
        return (out, best.map { FeedPlace(count: f.count, row: $0.row, query: f.query) })
    }

    static func text(_ k: FeedRow.Kind) -> String {
        switch k {
        case .pill(let m): ([m.quote ?? "", m.text] + m.files).joined(separator: "\n")
        case .prose(let t, _), .auto(let t), .block(.code(let t), _, _): t
        case .block(.table(let r), _, _): r.map { $0.joined(separator: " ") }.joined(separator: "\n")
        case .files(let f): f.map(\.name).joined(separator: "\n")
        default: ""
        }
    }
}

extension EnvironmentValues {
    @Entry var foundWords: SearchWords? = nil
}
extension UIColor {
    /// The system's yellow of a found word, as Notes and Safari mark it, faint enough for the text over it in both appearances.
    static let foundMark = UIColor.systemYellow.withAlphaComponent(0.45)
}
extension AttributedString {
    mutating func mark(_ words: SearchWords?) {
        guard let words else { return }
        let s = String(characters)
        for r in words.ranges(in: s) { if let at = Range(r, in: self) { self[at].backgroundColor = Color(uiColor: .foundMark) } }
    }
}

/// The chat as rows. What is settled is made again only when it changes: the answer being written comes many times a second.
@MainActor final class FeedBuilder {
    private var messages: [RemoteMessage] = []
    private var runs: [RemoteRun] = []
    private var openRuns: Set<UUID> = [], openSteps: Set<UUID> = []
    private var settled: [FeedRow] = []
    private var day = Date.distantPast
    private var parsed: [UUID: (message: RemoteMessage, rows: [FeedRow])] = [:]

    private static let between: CGFloat = 18, groups: CGFloat = 12, segments: CGFloat = 10

    func rows(_ c: OpenChat, openRuns: Set<UUID>, openSteps: Set<UUID>, live: Bool, helpers: Bool) -> [FeedRow] {
        // «Today at 14:32» is of the day it was made on.
        let today = Calendar.current.startOfDay(for: Date())
        if today != day || settled.isEmpty || c.messages != messages || c.runs != runs || openRuns != self.openRuns || openSteps != self.openSteps {
            day = today
            messages = c.messages
            runs = c.runs
            self.openRuns = openRuns
            self.openSteps = openSteps
            settle()
        }
        var out = settled
        if let s = c.streaming, !s.isEmpty {
            // An answer cut where the Mac was lost (the phone asleep, the Wi-Fi gone) is not the answer: it is drawn fainter until the
            // Mac is back and sends the chat whole.
            let cut = MarkdownBlocks.split(s, streaming: true)
            let open = MarkdownBlocks.stableStreamingPrefix(of: cut.open)
            var rows = Self.markdown(cut.complete + (open.isEmpty ? [] : [open]), media: [], quiet: false, id: "streaming")
            for i in rows.indices { rows[i].live = live ? .streaming : .cut }
            out += rows
        }
        if let line = c.line, !line.isEmpty {
            // One line, cut at the end, as the Mac's status.
            out.append(FeedRow(id: "line", gap: Self.between,
                               kind: .line(line.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? line, opens: helpers)))
            if !c.actions.isEmpty { out.append(FeedRow(id: "actions", gap: Self.between, kind: .actions(c.actions))) }
        }
        if !out.isEmpty { out[0].gap = 0 }
        return out
    }

    private func settle() {
        var out: [FeedRow] = []
        let after = Dictionary(grouping: runs, by: \.after)
        let turns = Turns(messages, after)
        func add(_ r: RemoteRun, _ answer: String) {
            let open = openRuns.contains(r.id) ? Set(r.steps.map(\.id)).intersection(openSteps) : nil
            out.append(FeedRow(id: "run-\(r.id)", gap: Self.between,
                               kind: .run(r, answer: answer, end: r.worked.flatMap { turns.answered(closingAt: r.id, worked: $0) }, open: open)))
        }
        for r in after[nil] ?? [] { add(r, "") }
        for (i, m) in messages.enumerated() {
            // The time over a message after an hour's quiet (TimeLine, MarkdownBlocks.swift), and the model's name where another
            // model took the turn (ModelLine, the Mac's line), one quiet centred line as the Mac draws it.
            if m.role == "user" {
                let t = [TimeLine.text(for: m.date, after: i > 0 ? messages[i - 1].date : nil), m.modelLine].compactMap { $0 }.joined(separator: " · ")
                if !t.isEmpty { out.append(FeedRow(id: "time-\(m.id)", gap: Self.between, kind: .note(t, name: "timeLine"))) }
            }
            if let p = parsed[m.id], p.message == m { out += p.rows } else {
                let rows = Self.message(m)
                parsed[m.id] = (m, rows)
                out += rows
            }
            if let w = m.worked, m.role == "assistant" {
                out.append(FeedRow(id: "worked-\(m.id)", gap: Self.between,
                                   kind: .worked(w, answer: Turns.answer(endingAt: i, in: messages), end: turns.answered(closingAt: m.id, worked: w))))
            }
            // A turn that ends on work closes with the same line as one that ends on prose: its time and the turn's answer.
            for r in after[m.id] ?? [] { add(r, r.worked == nil ? "" : Turns.answer(endingAt: i, in: messages)) }
            // Where the provider compacted the conversation, in Claude Code's own words, as the Mac's (Compaction.Words.done).
            if m.compacted == true { out.append(FeedRow(id: "compacted-\(m.id)", gap: Self.between, kind: .note("Conversation compacted", name: "compactedLine"))) }
        }
        let ids = Set(messages.map(\.id))
        parsed = parsed.filter { ids.contains($0.key) }
        settled = out
    }

    private static func message(_ m: RemoteMessage) -> [FeedRow] {
        if m.role == "user" { return [FeedRow(id: "\(m.id)", gap: between, kind: m.auto ? .auto(m.text) : .pill(m))] }
        let media = m.media ?? []
        // A command's own answer («/usage»: Message.auto on the Mac) reads quieter than the model's, as there.
        var rows = markdown(MarkdownBlocks.groups(m.text), media: media, quiet: m.auto, id: "\(m.id)")
        // Files the answer has that its text does not place (a picture it links to stands in the text).
        let loose = media.filter { f in f.src.map { MarkdownSegments.picture(in: Substring(m.text), pictures: [$0]) == nil } ?? true }
        if !loose.isEmpty { rows.append(FeedRow(id: "files-\(m.id)", gap: rows.isEmpty ? between : groups, kind: .files(loose))) }
        return rows
    }

    private static func markdown(_ parts: [String], media: [RemoteFile], quiet: Bool, id: String) -> [FeedRow] {
        var rows: [FeedRow] = []
        let pictures = Set(media.compactMap(\.src))
        for (g, part) in parts.enumerated() {
            for (s, segment) in MarkdownSegments.segments(part, pictures: pictures).enumerated() {
                let gap = rows.isEmpty ? between : s == 0 ? groups : segments
                var own: [RemoteFile] = []
                if case .picture(let src, _) = segment {
                    guard let f = media.first(where: { $0.src == src }) else { continue }
                    own = [f]
                }
                let kind: FeedRow.Kind = if case .prose(let t) = segment { .prose(t, quiet: quiet) } else { .block(segment, media: own, quiet: quiet) }
                rows.append(FeedRow(id: "\(id)-\(g)-\(s)", gap: gap, kind: kind))
            }
        }
        return rows
    }
}

/// When a turn was answered and what its answer is.
struct Turns {
    private var pieces: [(user: Bool, date: Date?, worked: Double?)] = []
    private var places: [UUID: Int] = [:]

    /// The transcript's pieces in order, as the Mac's messages are: runs at the top, then each message and its runs.
    init(_ messages: [RemoteMessage], _ after: [UUID?: [RemoteRun]]) {
        func run(_ r: RemoteRun) { places[r.id] = pieces.count; pieces.append((false, nil, r.worked)) }
        for r in after[nil] ?? [] { run(r) }
        for m in messages {
            places[m.id] = pieces.count
            pieces.append((m.role == "user", m.date, m.worked))
            for r in after[m.id] ?? [] { run(r) }
        }
    }

    /// When the turn closed by `id` (a message, or a run of work, with the turn's `worked`) was answered: the Mac's
    /// TranscriptView.answered on the phone's pieces, so both show one time. The turn's start is the send that began it, not a steer
    /// later in it; plus the turn's length, which leaves out the waits on helpers and wake-ups; and never before the turn's last dated
    /// piece began (an answer written at 10:26 after a 25-minute wait read «10:00»). A run has no date on the wire, so a turn ending on
    /// work is floored by the message before it. Nil for a turn with no message of the user's.
    func answered(closingAt id: UUID, worked: Double) -> Date? {
        guard let index = places[id] else { return nil }
        var start: Date?
        var i = index - 1
        while i >= 0, pieces[i].worked == nil {   // back to the end of the turn before
            if pieces[i].user { start = pieces[i].date }
            i -= 1
        }
        let last = pieces[(i + 1)...index].last { $0.date != nil }?.date
        return start.map { s in max(s.addingTimeInterval(worked), last ?? s) }
    }

    /// The turn's answer, its prose back to the user's message, as the Mac's Copy beside «Worked for» takes it.
    static func answer(endingAt i: Int, in ms: [RemoteMessage]) -> String {
        var parts: [String] = []
        var j = i
        while j >= 0, ms[j].role != "user" {
            let t = ms[j].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
            j -= 1
        }
        return parts.reversed().joined(separator: "\n\n")
    }
}

/// The feed in SwiftUI. It fills the screen under the bars; `insets` are what they cover.
struct Feed: UIViewRepresentable {
    let rows: [FeedRow]
    let route: Route
    let chat: UUID?
    let insets: EdgeInsets
    /// Counts: a tap on the jump button, a message sent. Either brings the user to the end.
    let jumps: Int
    let sends: Int
    /// What a search found, gone to once.
    let place: FeedPlace?
    /// The beginning of the answer that waited, gone to once.
    let start: FeedStart?
    let model: AmboModel
    let away: (Bool) -> Void
    let reachedEnd: () -> Void
    let onLine: (() -> Void)?

    func makeUIView(context: Context) -> FeedView { FeedView() }

    func updateUIView(_ v: FeedView, context: Context) {
        let size = context.environment.dynamicTypeSize, opener = context.environment.openMacFile
        let route = route, chat = chat, model = model, onLine = onLine
        v.onAway = away
        v.onEnd = reachedEnd
        v.quote = model.reads(route) ? nil : { model.quote($0, in: route) }
        v.opener = opener
        if let chat {
            v.spot = v.spot ?? .some(place == nil ? model.places[chat] : nil)
            v.onSpot = { model.places[chat] = $0 }
        }
        v.content = { row in
            AnyView(FeedRowView(row: row, chat: chat, onLine: onLine)
                .environment(model)
                .environment(\.macChat, chat)
                .environment(\.replyRoute, model.reads(route) ? nil : route)
                .environment(\.openMacFile, opener)
                .environment(\.dynamicTypeSize, size)
                .tint(.primary)
                .font(.body))
        }
        let flip = context.environment.layoutDirection == .rightToLeft
        v.update(rows, size: size, insets: UIEdgeInsets(top: insets.top, left: flip ? insets.trailing : insets.leading, bottom: insets.bottom,
                                                        right: flip ? insets.leading : insets.trailing), animation: context.transaction.animation)
        v.bringToEnd(jumps: jumps, sends: sends)
        v.go(to: place)
        v.goToSpot()
        v.go(to: start)
    }

    /// The chat is left: SwiftUI takes the screen apart.
    static func dismantleUIView(_ v: FeedView, coordinator: ()) { v.leave() }
}

/// A row that is not prose, which is a text view of its own (ProseView).
private struct FeedRowView: View {
    let row: FeedRow
    let chat: UUID?
    let onLine: (() -> Void)?
    @Environment(AmboModel.self) private var model
    @Environment(\.replyRoute) private var route

    var body: some View {
        content.opacity(row.live == .cut ? FeedView.cutOpacity : 1)
            .environment(\.foundWords, row.marks.map { SearchWords($0) })
    }

    @ViewBuilder private var content: some View {
        switch row.kind {
        case .note(let t, let name):
            Text(t).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity).accessibilityIdentifier(name)
        case .pill(let m): UserPill(message: m, onQuote: quote)
        case .auto(let t):
            Text(t).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
        case .prose(let t, let quiet): ProseView(text: t, color: quiet ? .secondaryLabel : nil, onQuote: quote)
        case .block(let s, let media, let quiet):
            SegmentView(segment: s, media: media, quiet: quiet, onQuote: quote)
                .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        case .files(let f): MediaList(files: f)
        case .worked(let w, let answer, let end): WorkedLine(seconds: w, answer: answer, end: end)
        case .run(let r, let answer, let end, _): WorkRunView(run: r, answer: answer, end: end)
        case .line(let t, let opens):
            let text = Text(t).font(.footnote.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            // While something runs under the chat, the line opens its list, as a click on the Mac's does; it looks the same.
            if opens, let onLine {
                Button(action: onLine) { text.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("liveLine")
                    .accessibilityHint("Shows what runs under this chat")
            } else {
                text.accessibilityIdentifier("liveLine")
            }
        case .actions(let words):
            // Its action words, as the Mac's links after the line (Turn Off, Continue).
            HStack(spacing: 14) {
                ForEach(Array(words.enumerated()), id: \.offset) { i, a in
                    Button(a) { if let chat { model.statusAction(chat, index: i, words: a) } }
                        .font(.footnote)
                        .foregroundStyle(Color.systemAccent)   // a link's colour, as the Mac's
                        .accessibilityIdentifier("lineAction")
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// nil where there is no field for it: a session is only read.
    private var quote: ((String) -> Void)? { route.flatMap { r in model.reads(r) ? nil : { model.quote($0, in: r) } } }
}

@MainActor final class FeedView: UIScrollView, UIScrollViewDelegate {
    /// The secondary label colour's own opacity (iOS: 60 %), for an answer cut off by a lost connection.
    static let cutOpacity = 0.6
    private static let edge: CGFloat = 12, side: CGFloat = 16, widest: CGFloat = 760

    var content: ((FeedRow) -> AnyView)?
    var quote: ((String) -> Void)?
    var opener: MacFileOpener?
    var onAway: ((Bool) -> Void)?
    var onEnd: (() -> Void)?

    private var rows: [FeedRow] = []
    private var size = DynamicTypeSize.large
    private var bars = UIEdgeInsets.zero
    /// The first row that is measured and stands in the feed; those before it join as they are measured.
    private var first = 0
    /// Where the rows from `first` on begin (their gap included), and where the last one ends.
    private var tops: [CGFloat] = []
    private var length: CGFloat = 0
    /// Short of a screen the rows stand at its foot, over the composer.
    private var lead: CGFloat = 0
    private var heights: [String: (row: FeedRow, height: CGFloat)] = [:]
    private var shown: [String: RowHolder] = [:]
    private let canvas = UIView()
    private let sizer = UIHostingController(rootView: AnyView(EmptyView()))
    private var laidOut = CGSize.zero

    /// The user stands at the end and is kept there as it grows; the first move up lets go, the end reached again takes hold.
    private var follows = true
    private var lastY: CGFloat = 0
    private var moving = false   // our own change of the offset
    private var endSeen = false
    private var counts: (jumps: Int, sends: Int)?
    private var filling: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        delegate = self
        addSubview(canvas)
        contentInsetAdjustmentBehavior = .never
        automaticallyAdjustsScrollIndicatorInsets = false
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        backgroundColor = .clear
        // The system's fade under the bar with the composer came only while the field was pressed (the glass swells, the bar
        // counts as changed): the lines beside and below it went dark at every tap. Never there at rest, so never at all.
        bottomEdgeEffect.isHidden = true
        sizer.safeAreaRegions = []
        accessibilityIdentifier = "feed"
    }

    required init?(coder: NSCoder) { fatalError() }

    // A drag that begins on a button scrolls, as in SwiftUI's own scroll view.
    override func touchesShouldCancel(in view: UIView) -> Bool { true }

    // MARK: geometry

    private var column: CGRect {
        let room = bounds.width - bars.left - bars.right - 2 * Self.side
        let w = max(0, min(room, Self.widest - 2 * Self.side))
        return CGRect(x: bars.left + Self.side + ((room - w) / 2).rounded(), y: 0, width: w, height: 0)
    }
    private var window_: CGFloat { max(0, bounds.height - bars.top - bars.bottom) }
    private var lowest: CGFloat { -bars.top }
    private var highest: CGFloat { max(lowest, contentSize.height + bars.bottom - bounds.height) }
    private var gap: CGFloat { highest - bounds.minY }
    private var byHand: Bool { isTracking || isDragging || isDecelerating }

    private func top(_ i: Int) -> CGFloat { lead + Self.edge + tops[i - first] }
    private func bottom(_ i: Int) -> CGFloat { i + 1 < rows.count ? top(i + 1) : lead + Self.edge + length }
    /// The first row of the feed that ends below `y`.
    private func row(at y: CGFloat) -> Int {
        var lo = first, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bottom(mid) > y { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    private func move(to y: CGFloat) {
        guard abs(bounds.minY - y) > 0.01 else { return }
        moving = true
        // The bounds, not setContentOffset: a glide or a drag under way goes on from the new place.
        bounds.origin.y = y
        moving = false
        lastY = y
    }

    // MARK: measuring

    private func height(_ r: FeedRow, _ width: CGFloat) -> CGFloat {
        if let h = heights[r.id], h.row == r { return h.height }
        let h = r.gap + measure(r, width)
        heights[r.id] = (r, h)
        return h
    }

    private func measure(_ r: FeedRow, _ width: CGFloat) -> CGFloat {
        if case .prose(let t, _) = r.kind { return ProseView.height(t, size: size, width: width) }
        guard let content else { return 0 }
        sizer.rootView = AnyView(content(r).fixedSize(horizontal: false, vertical: true))
        return ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    /// Puts the rows from `first` on in their places.
    private func place() {
        let w = column.width
        tops.removeAll(keepingCapacity: true)
        var y: CGFloat = 0
        for r in rows[first...] {
            tops.append(y)
            y += height(r, w)
        }
        length = y
        setSize()
    }

    private func setSize() {
        lead = max(0, window_ - length - 2 * Self.edge)
        let s = CGSize(width: bounds.width, height: lead + length + 2 * Self.edge)
        if contentSize != s {
            moving = true
            contentSize = s
            moving = false
        }
        canvas.frame = CGRect(origin: .zero, size: s)
    }

    /// Measures rows above the feed and lets them join it, the screen standing still: `room` points of them, then on while the time lasts.
    private func fill(_ room: CGFloat, seconds: Double) {
        guard first > 0, column.width > 0 else { return }
        let w = column.width, until = CACurrentMediaTime() + seconds
        let was = lead
        var added: CGFloat = 0, joined: [CGFloat] = []
        while first > 0, added < room || CACurrentMediaTime() < until {
            first -= 1
            let h = height(rows[first], w)
            joined.append(h)
            added += h
        }
        guard added > 0 else { return }
        var y: CGFloat = 0
        let before = joined.reversed().map { h in defer { y += h }; return y }
        tops = before + tops.map { $0 + added }
        length += added
        setSize()
        move(to: bounds.minY + added + lead - was)
        arrange()
    }

    /// The rest of the chat, between frames: a few hundred rows take a fraction of a second.
    private func keepFilling() {
        guard filling == nil, first > 0 else { return }
        filling = Task { [weak self] in
            while let self, self.first > 0, !Task.isCancelled {
                if self.window != nil { self.fill(1, seconds: self.byHand ? 0.001 : 0.005) }
                try? await Task.sleep(for: .milliseconds(8))
            }
            self?.filling = nil
        }
    }

    // MARK: change

    func update(_ new: [FeedRow], size: DynamicTypeSize, insets: UIEdgeInsets, animation: Animation?) {
        let newSize = size != self.size, newBars = insets != bars
        guard newSize || newBars || new != rows else { return }
        // Opened or closed by the user's tap (a run of work, a step): what the user tapped stays under the finger, also at the end.
        let tapped = animation != nil && new.count == rows.count && !newBars && zip(new, rows).contains {
            if case .run(_, _, _, let a) = $0.0.kind, case .run(_, _, _, let b) = $0.1.kind { a != b } else { false }
        }
        self.size = size
        guard bounds.width > 0 else { rows = new; bars = insets; first = rows.count; return }
        let change = {
            let room = self.bounds.width - insets.left - insets.right - (self.bounds.width - self.bars.left - self.bars.right)
            self.keepingPlace(stay: tapped, rewrap: newSize || room != 0) {
                if newSize {
                    self.heights = [:]
                    for h in self.shown.values { h.view.removeFromSuperview() }
                    self.shown = [:]
                }
                let width = self.column.width
                self.bars = insets
                self.moving = true   // the system may move the offset with it: no scrolling of the user's
                self.contentInset = insets
                self.moving = false
                self.verticalScrollIndicatorInsets = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
                if self.column.width != width { self.heights = [:] }
                let old = self.first < self.rows.count ? self.rows[self.first].id : nil
                self.rows = new
                self.first = old.flatMap { id in new.firstIndex { $0.id == id } } ?? new.count
            }
        }
        if let animation, tapped || newBars { UIView.animate(animation, changes: change) } else { UIView.performWithoutAnimation(change) }
        if heights.count > 2 * rows.count + 200 {
            let ids = Set(rows.map(\.id))
            heights = heights.filter { ids.contains($0.key) }
        }
        keepFilling()
    }

    /// Changes the rows or the room for them. Afterwards the end is at the end for whoever stands there, else the first line in sight
    /// stands where it stood.
    private func keepingPlace(stay: Bool = false, rewrap: Bool = false, _ change: () -> Void) {
        let eye = bounds.minY + bars.top
        // Another width measures every row anew: those above the screen join again between frames, as at the opening, not all in this one.
        let from = rewrap && !tops.isEmpty ? min(row(at: eye), rows.count - 1) : first
        var marks: [(id: String, y: CGFloat)] = []
        if !tops.isEmpty {
            var i = row(at: eye)
            while i < rows.count, top(i) < bounds.maxY { marks.append((rows[i].id, top(i) - bounds.minY)); i += 1 }
        }
        if rewrap { first = max(first, from) }
        change()
        place()
        // At least two screens stand from the first moment on.
        if first > 0, length < 2 * bounds.height {
            while first > 0, length < 2 * bounds.height {
                first -= 1
                length += height(rows[first], column.width)
            }
            place()
        }
        if follows, !byHand, !stay {
            move(to: highest)
        } else if let m = marks.first(where: { m in rows[first...].contains { $0.id == m.id } }), let i = rows.firstIndex(where: { $0.id == m.id }) {
            let y = top(i) - m.y
            move(to: byHand ? y : min(max(y, lowest), highest))
        } else if !byHand {
            move(to: min(max(bounds.minY, lowest), highest))
        }
        if stay { follows = gap <= 2 }
        arrange()
        look()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOut, bounds.width > 0 {
            let width = laidOut.width
            laidOut = bounds.size
            keepingPlace(rewrap: width != bounds.width) {
                moving = true
                contentInset = bars
                moving = false
                verticalScrollIndicatorInsets = UIEdgeInsets(top: bars.top, left: 0, bottom: bars.bottom, right: 0)
                if width != bounds.width { heights = [:] }
            }
            keepFilling()
        }
        goToPlace()
        goToSpot()
        goToStart()
        guard !tops.isEmpty else { return }
        // The user came near the first row that stands here before the rest was measured.
        let above = bounds.minY - top(first)
        if first > 0, above < bounds.height { fill(above < 0 ? bounds.height : 1, seconds: 0.002) }
        arrange()
    }

    // MARK: views

    /// Views for the rows on the screen and about a screen either way, each in its exact place.
    private func arrange() {
        guard !tops.isEmpty, column.width > 0 else {
            for h in shown.values { h.view.removeFromSuperview() }
            shown = [:]
            return
        }
        let near = bounds.insetBy(dx: 0, dy: -0.8 * bounds.height)
        var i = row(at: near.minY)
        var keep: Set<String> = []
        let c = column
        // Rows beside the screen are made one at a time while it moves, so no frame makes many.
        var spare = byHand || isScrollAnimating ? 1 : Int.max
        var next: [(Int, RowHolder)] = []
        while i < rows.count, top(i) < near.maxY {
            let r = rows[i]
            let seen = bottom(i) > bounds.minY && top(i) < bounds.maxY
            let frame = CGRect(x: c.minX, y: top(i) + r.gap, width: c.width, height: bottom(i) - top(i) - r.gap)
            if let h = shown[r.id], h.fits(r) {
                keep.insert(r.id)
                h.set(r, in: self)
                if h.view.frame != frame { h.view.frame = frame }
                next.append((i, h))
            } else if seen || spare > 0 {
                if !seen { spare -= 1 }
                shown[r.id]?.view.removeFromSuperview()
                UIView.performWithoutAnimation {
                    let h = RowHolder(r, in: self)
                    h.view.frame = frame
                    if let above = next.last?.1.view { canvas.insertSubview(h.view, aboveSubview: above) } else { canvas.insertSubview(h.view, at: 0) }
                    h.view.layoutIfNeeded()
                    shown[r.id] = h
                    next.append((i, h))
                }
                keep.insert(r.id)
            }
            i += 1
        }
        for (id, h) in shown where !keep.contains(id) {
            h.view.removeFromSuperview()
            shown[id] = nil
        }
    }

    fileprivate func hosted(_ r: FeedRow) -> UIContentConfiguration {
        let id = r.id
        return UIHostingConfiguration { [weak self, content] in
            content?(r)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] h in
                    // Something in the row changed its own height (none is known to): measured again, the place kept.
                    DispatchQueue.main.async { self?.resized(id, h) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .margins(.all, 0)
        .minSize(width: 0, height: 0)
    }

    private func resized(_ id: String, _ h: CGFloat) {
        guard let known = heights[id], let i = rows.firstIndex(where: { $0.id == id }), known.row == rows[i],
              abs(known.height - known.row.gap - h) > 1 else { return }
        let now = known.row.gap + measure(known.row, column.width)
        guard abs(now - known.height) > 0.5 else { return }
        Diag.log("feed.resized", ["row": id, "by": Int(now - known.height)])
        keepingPlace { heights[id] = (known.row, now) }
    }

    // MARK: scrolling

    /// Tells the jump button and the log where the user stands.
    private func look() {
        let far = gap > max(240, bounds.height / 3)
        if !far || follows { onAway?(false) } else if byHand { onAway?(true) }
        if !endSeen, gap <= 8, !rows.isEmpty, window != nil {
            endSeen = true
            onEnd?()
        }
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard !moving else { return }
        let y = bounds.minY
        if byHand {
            // Any move up lets go of the end: within some points of it the next word of the answer pulled the reader back.
            if gap <= 2 { follows = true } else if y < lastY { follows = false }
        } else if y < lastY - 1, gap > 2 {
            // Up without a finger: VoiceOver, Switch Control, a keyboard. Our own glides go down, or let go first.
            follows = false
            if gap > max(240, bounds.height / 3) { onAway?(true) }   // the button back to the end, as for a finger
        } else if y > lastY + 1, gap <= 2 { follows = true }
        lastY = y
        look()
    }

    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate glides: Bool) { if !glides { settled() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { settled() }
    func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { settled() }

    /// What was written while the finger held the feed at its end, and the rows put off while it moved.
    private func settled() {
        if follows, gap > 0.5 { setContentOffset(CGPoint(x: 0, y: highest), animated: true) }
        setNeedsLayout()
        look()
        leave()
    }

    /// The tap on the status bar: the chat's real beginning, all of it measured.
    func scrollViewShouldScrollToTop(_ s: UIScrollView) -> Bool {
        fill(.infinity, seconds: 0)
        follows = false
        glide(to: lowest)
        return false
    }

    private var target: FeedPlace?, placed = 0
    /// To what a search found, once for each opening: before the first frame, so the chat is never seen at its end first.
    func go(to p: FeedPlace?) {
        guard let p, p.count != placed else { return }
        spot = .some(nil)   // the search leads elsewhere
        target = p
        goToPlace()
    }
    private func goToPlace() {
        guard let p = target, bounds.width > 0, !tops.isEmpty, let i = rows.firstIndex(where: { $0.id == p.row }) else { return }
        target = nil
        placed = p.count
        follows = false
        // The row and a screen over it.
        while first > 0, first > i || top(i) < bounds.height { fill(bounds.height, seconds: 0) }
        // The words a third down from the bar, where the eye is, with what led to them above.
        let y = top(i) + rows[i].gap + down(rows[i], SearchWords(p.query), height: bottom(i) - top(i) - rows[i].gap)
        move(to: min(max(y - bars.top - window_ * 0.3, lowest), highest))
        arrange()
        follows = gap <= 2   // found in the last screen: a chat at work goes on being followed
        if gap > max(240, bounds.height / 3) { onAway?(true) }
        Diag.log("feed.found", ["row": p.row, "rows": rows.count])
        if let v = shown[p.row]?.view { UIAccessibility.post(notification: .layoutChanged, argument: v) }
    }

    // MARK: where the chat was left, and the answer that waited (ReadingPlace.swift)

    /// The place to open at: nil until the feed is told, then taken once.
    var spot: FeedSpot??
    var onSpot: ((FeedSpot?) -> Void)?
    private var begin: FeedStart?, begun = 0

    /// Tells where the reader stands now; at the end there is no place to keep. At every stop of the finger too: iOS ends
    /// an app in the background without a word.
    func leave() {
        guard !tops.isEmpty, bounds.width > 0, let onSpot else { return }
        let eye = bounds.minY + bars.top, i = row(at: eye)
        guard !follows, gap > 2, i < rows.count else { return onSpot(nil) }
        let live = rows[i].id.hasPrefix(FeedSpot.live)
        onSpot(FeedSpot(row: rows[i].id, down: (eye - top(i)) / max(1, bottom(i) - top(i)),
                        after: live ? rows[..<i].last { !$0.id.hasPrefix(FeedSpot.live) }?.id : nil))
    }

    func goToSpot() {
        guard let wanted = spot, bounds.width > 0, !tops.isEmpty else { return }
        spot = .some(nil)
        // Its row gone (the chat cleared, a message taken back): the end, as for a chat never read.
        guard let s = wanted, let i = s.index(in: rows) else { return }
        follows = false
        while first > 0, first > i || top(i) < bounds.height { fill(bounds.height, seconds: 0) }
        move(to: min(max(top(i) + s.down * (bottom(i) - top(i)) - bars.top, lowest), highest))
        arrange()
        if gap > max(240, bounds.height / 3) { onAway?(true) }
        Diag.log("feed.kept", ["row": s.row])
    }

    /// From the end to the beginning of an answer longer than the screen, some lines of what led to it left in sight. A reader who
    /// is not at the end is never moved.
    func go(to s: FeedStart?) {
        guard let s, s.count != begun else { return }
        begin = s
        goToStart()
    }
    private func goToStart() {
        guard let s = begin, bounds.width > 0, !tops.isEmpty, let i = rows.firstIndex(where: { $0.id.hasPrefix("\(s.message)-") }) else { return }
        begin = nil
        begun = s.count
        guard follows, !byHand else { return }
        while first > 0, first > i || top(i) < bounds.height { fill(bounds.height, seconds: 0) }
        let y = top(i) + rows[i].gap
        guard contentSize.height - y > window_ else { return }   // all of it is in sight from the end
        follows = false
        move(to: min(max(y - bars.top - window_ * 0.12, lowest), highest))
        arrange()
        if gap > max(240, bounds.height / 3) { onAway?(true) }
        Diag.log("feed.start", ["row": rows[i].id, "rows": rows.count])
        if let v = shown[rows[i].id]?.view { UIAccessibility.post(notification: .layoutChanged, argument: v) }
    }

    /// How far down its row the words stand. Prose is laid out for it; the rest is reckoned by lines, exact enough for a place a third
    /// down the screen.
    private func down(_ r: FeedRow, _ words: SearchWords, height: CGFloat) -> CGFloat {
        let w = column.width
        switch r.kind {
        case .prose(let t, _): return ProseView.place(words, in: t, size: size, width: w) ?? 0
        case .pill(let m):
            guard let at = words.best(in: m.text) else { return 0 }
            // The bubble's text ends the row; its width is the column's less the room at its left and its sides (UserPill).
            let s = NSAttributedString(string: m.text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body)])
            let all = ProseView.place(NSRange(location: 0, length: s.length), in: s, width: w - 48 - 28)
            return max(0, height - 40 - all + ProseView.place(NSRange(at, in: m.text), in: s, width: w - 48 - 28))
        case .run(let run, _, _, _):
            // One line a step until the open one.
            let lines = run.steps.firstIndex { s in words.missing(from: [s.detail, s.input ?? "", s.output ?? ""].joined(separator: "\n")).isEmpty } ?? 0
            return min(CGFloat(lines) * 28, height)
        default:
            let t = FeedPlace.text(r.kind)
            guard let at = words.best(in: t) else { return 0 }
            let before = t[..<at.lowerBound].count { $0 == "\n" }, all = t.count { $0 == "\n" } + 1
            return height * CGFloat(before) / CGFloat(all)
        }
    }

    func bringToEnd(jumps: Int, sends: Int) {
        defer { counts = (jumps, sends) }
        guard let counts, counts != (jumps, sends) else { return }
        follows = true
        onAway?(false)
        if counts.jumps != jumps { glide(to: highest) } else { setContentOffset(bounds.origin, animated: false); move(to: highest); arrange(); leave() }
    }

    /// An animated scroll over at most a screen and a half, the rest skipped (Messages' way): the rows between are not made in passing.
    private func glide(to y: CGFloat) {
        setContentOffset(bounds.origin, animated: false)   // a glide under way ends
        let most = 1.5 * bounds.height
        if abs(y - bounds.minY) > most { move(to: y > bounds.minY ? y - most : y + most) }
        arrange()
        setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }
}

/// One row's view: prose is the text view itself, anything else SwiftUI in a hosting content view.
@MainActor private final class RowHolder {
    let view: UIView
    private var row: FeedRow
    private let prose: ProseView.Coordinator?

    init(_ r: FeedRow, in feed: FeedView) {
        row = r
        if case .prose = r.kind {
            let c = ProseView.Coordinator()
            prose = c
            view = ProseView.make(c)
            fill(r, in: feed)
        } else {
            prose = nil
            view = feed.hosted(r).makeContentView()
            view.backgroundColor = .clear
            view.clipsToBounds = { if case .run = r.kind { true } else { false } }()   // a run opening shows its steps as it grows
        }
    }

    func fits(_ r: FeedRow) -> Bool { if case .prose = r.kind { prose != nil } else { prose == nil } }

    func set(_ r: FeedRow, in feed: FeedView) {
        guard r != row else { return }
        row = r
        if prose != nil { fill(r, in: feed) } else { (view as? any UIView & UIContentView)?.configuration = feed.hosted(r) }
    }

    private func fill(_ r: FeedRow, in feed: FeedView) {
        guard let prose, let v = view as? UITextView, case .prose(let t, let quiet) = r.kind else { return }
        ProseView.fill(v, prose, text: t, color: quiet ? .secondaryLabel : nil, size: feed.typeSize, marks: r.marks)
        prose.onQuote = feed.quote
        prose.openMacFile = feed.opener
        v.alpha = r.live == .cut ? FeedView.cutOpacity : 1
        v.accessibilityIdentifier = switch r.live { case .no: nil; case .streaming: "streamingAnswer"; case .cut: "cutAnswer" }
    }
}

extension FeedView { fileprivate var typeSize: DynamicTypeSize { size } }
