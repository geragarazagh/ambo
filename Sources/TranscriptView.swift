import AppKit
import Synchronization
import Quartz

private enum Text {
    static let quote = "Quote"
    static let copy = "Copy"
    static let selectAll = "Select All"
    static let copyLink = "Copy Link"
}

// One chat as one read-only TextKit 2 text view: native selection kept inside one message (his word 2026-12-19: a chat is
// messages, not a text file; the whole of it is copied by Copy Chat with Steps and Copy Chat), the system find bar, smooth
// scrolling. User messages are right-aligned pills, assistant messages plain prose; chrome is drawn by layout
// fragments (TranscriptLayout.swift) and non-text pieces are attachments (TranscriptAttachments.swift).
@MainActor
final class TranscriptView: NSView {
    /// Width of the reading column at 100 %. 740 pt holds about 85 characters of 15 pt prose per line, a little wider
    /// than Claude's and ChatGPT's apps.
    static let baseColumnWidth: CGFloat = 740
    /// Max width of the reading column now: it grows and shrinks with the text (⌘+ / ⌘−), so a line keeps its
    /// measure at every size; the composer uses the same. The window's own geometry uses `baseColumnWidth`.
    static var columnWidth: CGFloat { (baseColumnWidth * zoomPercents[zoomStep] / 100).rounded() }
    /// Side margin when the window is narrower than the column.
    static let sideMargin: CGFloat = 28

    /// Body size at 100 %: 15 pt, Notes' and Siri AI's reading size on macOS 27.
    static let baseSize: CGFloat = 15
    /// Zoom steps in percent, Safari's own between 75 and 200, so each ⌘+ is a step the eye sees (1-pt steps were
    /// too fine to notice).
    static let zoomPercents: [CGFloat] = [75, 85, 100, 115, 125, 150, 175, 200]
    static let zoomSizes: [CGFloat] = zoomPercents.map { baseSize * $0 / 100 }
    static let defaultZoomStep = 2
    /// One for every transcript in the app; set through `setZoomStep`, which keeps it and tells every view.
    private(set) static var zoomStep = defaultZoomStep
    /// Posted when the zoom changes; every transcript (and anything else that follows the text size) re-renders.
    static let zoomDidChange = Notification.Name("ambo.zoomDidChange")
    // nosemgrep (the name of a settings key, not a secret)
    private static let zoomKey = "zoomPercent"

    /// Every run of work shown open, with its thinking (View ▸ Expand All); shared by every transcript.
    static private(set) var showAllWork = false
    static let showWorkChanged = Notification.Name("ambo.transcript.showWorkChanged")
    /// Every transcript alive, to know whether any of them has work opened by a click.
    private static let all = NSHashTable<TranscriptView>.weakObjects()
    /// Anything shown open anywhere: all the work, or a run or step opened by a click (one action
    /// must fold everything back, whatever was opened and however).
    static var anyWorkOpen: Bool {
        // Only the chat each one shows: what was opened in a chat left behind is on no screen.
        showAllWork || all.allObjects.contains { v in
            v.allHere == true || v.messages.contains { v.expandedRuns.contains($0.id) || v.openSteps.contains($0.id) }
        }
    }
    /// Collapse All when anything is open, Expand All when nothing is. Every transcript forgets its clicks.
    static func toggleShowWork() {
        showAllWork = !anyWorkOpen
        NotificationCenter.default.post(name: showWorkChanged, object: nil)
    }

    /// Where Copy writes (the general pasteboard; the harness gives its own, so a test run leaves the user's clipboard alone).
    static var pasteboard = NSPasteboard.general

    var onQuote: ((String) -> Void)?
    /// False where there is no field for a quote: a session that is only read.
    var quotes = true
    var onPreview: ((_ paths: [String], _ index: Int) -> Void)?
    /// The folder the chat works in: a relative path in an answer is one of its files.
    var folder: (() -> String)? { didSet { renderer.folder = folder } }
    /// The chat shown, for the diagnostics log of its attachment rows (Diag.swift).
    var diagChat: String { get { context.chat } set { context.chat = newValue } }

    /// Extra space under the last message (e.g. for a composer floating over the transcript).
    var bottomInset: CGFloat = 0 {
        didSet { applyInsets() }
    }

    private let scrollView = TranscriptScrollView()
    private let textView: TranscriptTextView
    /// Owned here because NSTextLayoutManager holds its delegate weakly.
    private let fragmentProvider = TranscriptLayoutDelegate()
    private let context: TranscriptContext
    private var renderer: MarkdownRenderer

    private var messages: [Message] = []
    /// The user's messages with «Not Delivered» under them (ChatController.notDelivered).
    private var notDelivered: Set<UUID> = []
    private var starts: [Int] = []          // storage location where each message begins
    private var prev: MarkdownRenderer.Prev = .none
    private var stream: Stream?
    private var flushScheduled = false
    /// The run of work at the very end of the text, which new steps join; nil once anything else follows it.
    private var lastRun: UUID?
    /// Runs opened to their rows, and steps opened whole, by a click (⌘O opens them all).
    private var expandedRuns: Set<UUID> = []
    private var openSteps: Set<UUID> = []
    /// Under Expand All: the runs (by key) and thinking pieces folded again by a click.
    private var folded: Set<UUID> = []
    /// Runs whose steps changed since they were drawn; redrawn together a moment later (thinking streams fast).
    private var staleRuns: Set<UUID> = []
    private var workFlushScheduled = false
    /// The live line at the very end («Working 0:42»), kept out of the messages: its text, and its length in the
    /// storage with the paragraph break before it (0 when absent).
    private var statusText: String?
    private var statusLength = 0
    private(set) var turnRunning = false
    private var inEdit = false
    /// What the current edit changed, in the old text's terms (edit(_:)): where it began, where it ended, how many
    /// passes of the storage's processing it took.
    private var editSpan = (low: Int.max, oldEnd: 0, passes: 0)
    /// The reader is at the bottom and the view follows new text. Kept as state rather than measured per edit:
    /// TextKit 2 refines its estimated document height as it lays out, which would otherwise unpin a reader who
    /// never moved.
    private var pinnedToBottom = true
    private var scrollingProgrammatically = false
    /// The reader's last wheel or trackpad move went up: the user is reading back, and nothing pins the user to the bottom again
    /// until the user scrolls down to it themselves (during a turn every small move up was
    /// undone by the next delta, since a move of less than the bottom's tolerance still counted as «at the bottom»).
    private var readingBack = false

    private struct Stream {
        var source = ""
        var committedGroups = 0
        var tailStart: Int
        var tailLength = 0
        var prev: MarkdownRenderer.Prev
        var reuse: [String: TranscriptAttachment] = [:]
    }

    private var storage: NSTextStorage { textView.textStorage ?? NSTextStorage() }

    override init(frame frameRect: NSRect) {
        let size = Self.zoomSizes[Self.zoomStep]
        context = TranscriptContext(bodySize: size)
        renderer = MarkdownRenderer(style: MarkdownStyle(size: size), context: context, containerWidth: Self.columnWidth)
        textView = TranscriptTextView.make()
        super.init(frame: frameRect)
        context.view = self
        setUp()
    }

    required init?(coder: NSCoder) { fatalError("TranscriptView is built in code") }

    private func setUp() {
        textView.textLayoutManager?.delegate = fragmentProvider
        textView.isEditable = false
        textView.writingToolsBehavior = .none   // for a text one writes
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.allowsUndo = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.usesInspectorBar = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.writingToolsBehavior = .none
        textView.inlinePredictionType = .no
        textView.drawsBackground = false
        textView.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        if let container = textView.textContainer {
            container.widthTracksTextView = false
            container.lineFragmentPadding = 0
            container.size = NSSize(width: Self.columnWidth, height: .greatestFiniteMagnitude)
        }
        textView.owner = self

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.findBarPosition = .aboveContent
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
        applyInsets()

        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(documentFrameChanged),
                                               name: NSView.frameDidChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted),
                                               name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded),
                                               name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        // Posted on any thread.
        dayToken = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.messages.isEmpty { self.reloadKeepingPlace() } }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(zoomDidChange),
                                               name: Self.zoomDidChange, object: nil)
        Self.all.add(self)
        // A closed window's transcript forgets what was opened in it, so it does not count as open work for ⌘O.
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showWorkChanged),
                                               name: Self.showWorkChanged, object: nil)
    }

    /// Self-tests: the controls on the lines that close the turns (class names of their attachments, in order).
    var debugTurnControls: [String] {
        var names: [String] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
            if let a = v as? CodeCopyAttachment, a.iconOnly { names.append("CopyIcon") }
            if v is ShareAttachment { names.append("Share") }
        }
        return names
    }
    /// Self-tests: the text's zoom, and the span of the message whose text holds `offset` (what its Copy takes).
    var debugScale: CGFloat { renderer.style.scale }
    func debugMessageRange(containing offset: Int) -> NSRange? {
        guard starts.count == messages.count, let i = starts.lastIndex(where: { $0 <= offset }) else { return nil }
        let next = starts[(i + 1)...].first { $0 > starts[i] } ?? contentEnd
        return NSRange(location: starts[i], length: next - starts[i])
    }

    @objc private func windowClosing(_ n: Notification) {
        guard let w = n.object as? NSWindow, w === window else { return }
        allByChat = [:]
        expandedRuns = []
        openSteps = []
        folded = []
    }

    /// ⌘-click on a run or a step: everything of this chat opens, or closes when anything is open; the clicked place stays
    /// near the pointer.
    fileprivate func toggleAllWork(from toggle: String, at down: NSPoint) {
        guard let id = UUID(uuidString: String(toggle.dropFirst(2))), let i = messages.firstIndex(where: { $0.id == id }),
              let run = runKey(containing: i), let m = messages.firstIndex(where: { $0.id == run }) else { return }
        let y = textView.convert(down, from: nil).y - visibleTop
        allHere = !(showsAll || !expandedRuns.isEmpty || !openSteps.isEmpty)
        forgetClicks()
        readerScrolled(up: true)
        reloadKeepingPlace()
        scroll(to: Anchor(message: m, offset: 0, fraction: 0), down: y)
    }
    /// This chat's own answer to «all its work open», over the app's (showAllWork); nil: the app's.
    private var allHere: Bool? {
        get { allByChat[context.chat] }
        set { allByChat[context.chat] = newValue }
    }
    private var allByChat: [String: Bool] = [:]
    private var showsAll: Bool { allHere ?? Self.showAllWork }
    private func forgetClicks() {
        expandedRuns = []
        openSteps = []
        folded = []
    }

    @objc private func showWorkChanged() {
        allByChat = [:]
        expandedRuns = []
        openSteps = []
        folded = []
        reloadKeepingPlace()
    }

    /// A live scroll (trackpad gesture with its momentum, the scroller's knob dragged) is under way: only the very
    /// bottom pins the reader while it lasts (a knob dragged a few points up must not snap back), and its end decides.
    private var liveScrolling = false

    @objc private func liveScrollStarted() {
        liveScrolling = true
        pinnedToBottom = false
    }

    @objc private func liveScrollEnded() {
        liveScrolling = false
        pinnedToBottom = !readingBack && isAtBottom()
    }

    /// Where the clip view stood at its last move, to tell a move down from a move up.
    private var lastClipY: CGFloat = 0

    @objc private func clipBoundsChanged() {
        defer { updateAway() }
        let y = scrollView.contentView.bounds.minY
        let down = y > lastClipY + 0.5
        lastClipY = y
        guard !scrollingProgrammatically, !jumping else { return }
        // Down to the very end by the knob, Page Down, Space or ⌘↓ of the text view: the reader is back and the view
        // follows again (only a wheel move down cleared it, and the view stopped following a reader sitting at the end).
        if down, readingBack, isAtBottom(tolerance: 1) { readingBack = false }
        pinnedToBottom = !readingBack && isAtBottom(tolerance: liveScrolling ? 1 : 12)
    }

    // MARK: - Jump to the bottom

    /// He is far enough from the end for the pane's jump-to-bottom button (ChatPane): told when it changes.
    var onAwayChange: ((Bool) -> Void)?
    private(set) var away = false
    /// A jump to the bottom is animating: its own moves of the clip view neither unpin nor re-pin the user.
    private var jumping = false
    /// Counts the glides given up: the end of an old one is not the end of the one now under way.
    private var jumps = 0

    /// How far the end of the chat lies below the visible part, in points.
    var distanceFromBottom: CGFloat {
        let clip = scrollView.contentView
        return max(0, textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.maxY)
    }

    /// Away once the end is more than a quarter of the visible height below (at least 80 pt): a small move while
    /// reading does not flash the button, a real look back shows it, as in Messages and Telegram.
    private func updateAway() {
        let threshold = max(80, scrollView.contentView.bounds.height / 4)
        let now = !jumping && distanceFromBottom > threshold
        guard now != away else { return }
        away = now
        onAwayChange?(now)
    }

    /// The button's click and ⌘↓: to the end, smoothly, and the view follows new text again from there. From far up
    /// the view first jumps to a screen and a half above the end and glides the rest, as Telegram does, so a long chat
    /// does not scroll through every answer; with Reduce Motion on it goes at once.
    func scrollToEnd(animated: Bool = true) {
        // In the log, from where and where it ended: «the button does not work» was not reproduced on a
        // copy of a very long chat, so the next time it happens the log says what the view did.
        let from = Int(distanceFromBottom)
        defer { Diag.log("jump", ["from": from, "animated": animated]) }
        readingBack = false
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window != nil,
              let tlm = textView.textLayoutManager else {
            scrollToBottom()
            updateAway()
            return
        }
        tlm.ensureLayout(for: NSTextRange(location: tlm.documentRange.endLocation))
        scrollingProgrammatically = true
        textView.sizeToFit()
        scrollingProgrammatically = false
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let y = max(-insets.top, textView.frame.height + insets.bottom - clip.bounds.height)
        let distance = y - clip.bounds.minY
        guard distance > 0.5 else { scrollToBottom(); updateAway(); return }
        jumping = true
        let jump = jumps
        updateAway()
        let glide = min(distance, clip.bounds.height * 1.5)
        if distance > glide {
            scrollingProgrammatically = true
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y - glide))
            scrollView.reflectScrolledClipView(clip)
            scrollingProgrammatically = false
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.jumps == jump else { return }
                self.jumping = false
                // Text that came during the glide: the end as it is now, and pinned from here.
                self.scrollToBottom()
                self.updateAway()
                Diag.log("jump.end", ["left": Int(self.distanceFromBottom), "pinned": self.pinnedToBottom])
            }
        })
    }

    /// A wheel or trackpad move by the reader (TranscriptScrollView), before the view scrolls: up unpins at once, down
    /// lets the bottom pin the user again when the user gets there.
    fileprivate func readerScrolled(up: Bool) {
        if up {
            readingBack = true
            pinnedToBottom = false
        } else {
            readingBack = false
        }
    }

    @objc private func documentFrameChanged() {
        defer { updateAway() }
        guard pinnedToBottom, !scrollingProgrammatically, !jumping else { return }
        scrollToBottom()
    }

    // MARK: - Column geometry

    private var lastContainerWidth: CGFloat = 0

    override func layout() {
        super.layout()
        updateColumn()
    }

    /// The window made lower or higher with the reader at the end: the end stays in sight. The last lines went behind the composer,
    /// and the view stopped following.
    override func setFrameSize(_ new: NSSize) {
        let keep = pinnedToBottom && !liveScrolling && !jumping && new.height != frame.height && storage.length > 0
        super.setFrameSize(new)
        if keep, window != nil { scrollToBottom() }
    }

    private func updateColumn() {
        let width = scrollView.contentSize.width
        guard width > 0, let container = textView.textContainer else { return }
        let column = min(Self.columnWidth, max(200, width - 2 * Self.sideMargin))
        let inset = floor((width - column) / 2)
        let vertical = (renderer.style.size * 1.4).rounded()
        if textView.textContainerInset != NSSize(width: inset, height: vertical) {
            textView.textContainerInset = NSSize(width: inset, height: vertical)
        }
        guard column != lastContainerWidth else { return }
        Diag.mark("rewrap")
        lastContainerWidth = column
        container.size = NSSize(width: column, height: .greatestFiniteMagnitude)
        renderer.containerWidth = column
        updateUserIndents()
    }

    private func applyInsets() {
        scrollView.automaticallyAdjustsContentInsets = true
        if bottomInset > 0 {
            var insets = scrollView.contentInsets
            insets.bottom = bottomInset
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = insets
        }
    }

    /// User pills hug the right edge of the column, so their left indent follows the column width; so does the tab stop
    /// that holds a code block's Copy at its right edge.
    private func updateUserIndents() {
        let s = renderer.style.scale
        let width = renderer.containerWidth
        let full = NSRange(location: 0, length: storage.length)
        var edits: [(NSRange, NSParagraphStyle)] = []
        storage.enumerateAttribute(.amboBlock, in: full) { value, range, _ in
            guard let info = value as? BlockInfo,
                  let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let mutable = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            // A code block's Copy stands at a right tab stop on the text's right edge.
            if info.kind == .code {
                let location = MarkdownRenderer.codeTabLocation(containerWidth: width, scale: s)
                guard let tab = style.tabStops.first, tab.alignment == .right, tab.location != location else { return }
                mutable.tabStops = [NSTextTab(textAlignment: .right, location: location)]
                edits.append((range, mutable))
                return
            }
            guard info.kind == .userBubble || info.kind == .userQuote else { return }
            let indent = info.kind == .userBubble
                ? MarkdownRenderer.bubbleIndent(natural: info.naturalWidth, containerWidth: width, scale: s)
                    + (info.isBubbleQuote ? TranscriptMetrics.bubbleQuoteTextInset * s : 0)
                : MarkdownRenderer.quoteIndent(natural: info.naturalWidth, containerWidth: width, scale: s)
            // The pill's last paragraph holds the send time at a right tab stop on the pill's right edge.
            let stampTab = MarkdownRenderer.stampTabLocation(containerWidth: width, tailIndent: style.tailIndent)
            let tabMoved = style.tabStops.first.map { $0.alignment == .right && $0.location != stampTab } ?? false
            guard indent != style.headIndent || tabMoved else { return }
            mutable.headIndent = indent
            mutable.firstLineHeadIndent = indent
            if tabMoved { mutable.tabStops = [NSTextTab(textAlignment: .right, location: stampTab)] }
            edits.append((range, mutable))
        }
        guard !edits.isEmpty else { return }
        // One processing pass for all of them: each bare addAttribute is its own edit, which TextKit 2 answers by
        // walking the layout fragments to invalidate, so a re-wrap of a long chat cost bubbles × fragments.
        edit {
            storage.beginEditing()
            for (range, style) in edits { storage.addAttribute(.paragraphStyle, value: style, range: range) }
            storage.endEditing()
        }
    }

    /// An attachment whose size changed (a picture overwritten with other proportions, a chip's size text): its
    /// paragraph is laid out again, by setting the attachment anew on its character (one attribute edit, the way
    /// TextKit 2 is told a paragraph changed). Done on the next turn of the run loop, never inside the layout pass
    /// that may have asked (a view coming back on screen finds its file changed); several in one edit. A reader at the
    /// bottom stays there.
    func relayout(_ attachment: TranscriptAttachment) {
        if !pendingRelayout.contains(where: { $0 === attachment }) { pendingRelayout.append(attachment) }
        guard pendingRelayout.count == 1 else { return }
        let timer = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.flushRelayout() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private var pendingRelayout: [TranscriptAttachment] = []

    private func flushRelayout() {
        let pending = pendingRelayout
        pendingRelayout = []
        var ranges: [(NSRange, TranscriptAttachment)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let a = value as? TranscriptAttachment, pending.contains(where: { $0 === a }) { ranges.append((range, a)) }
        }
        guard !ranges.isEmpty else { return }
        Diag.mark("file.relayout")
        let follow = pinnedToBottom
        edit {
            storage.beginEditing()
            for (range, a) in ranges { storage.addAttribute(.attachment, value: a, range: range) }
            storage.endEditing()
        }
        if follow { scrollToBottom() }
    }

    // MARK: - Contract

    /// `notDelivered`: the messages marked «Not Delivered»; nil keeps those marked now (a reload of the same chat).
    func load(_ all: [Message], notDelivered: Set<UUID>? = nil) {
        Diag.mark("transcript.load")
        // A glide to the end of the chat left would finish on this one, over the place it opens at.
        if jumping {
            jumps += 1
            jumping = false
            let clip = scrollView.contentView
            NSAnimationContext.runAnimationGroup { $0.duration = 0; clip.animator().setBoundsOrigin(clip.bounds.origin) }
        }
        if let notDelivered { self.notDelivered = notDelivered }
        // Kept from earlier chat files: answers that said only «No response requested.» (Message).
        let messages = all.filter { !$0.isQuietReply }
        stream = nil
        flushScheduled = false
        staleRuns = []
        renderer.workCopies = [:]   // the steps' Copy controls of what was shown before
        self.messages = messages
        starts = []
        prev = .none
        lastRun = nil
        statusLength = 0
        let groups = messages.map { $0.role == .assistant && $0.kind == nil && $0.compacted == nil ? MarkdownBlocks.groups($0.text) : [] }
        renderer.usePreparsed(MarkdownRenderer.parseConcurrently(groups.flatMap { $0 }))
        defer { renderer.usePreparsed([]) }
        let doc = NSMutableAttributedString()
        var i = 0
        while i < messages.count {
            let start = doc.length == 0 ? 0 : doc.length + 1
            let first = i
            let piece: NSAttributedString
            if messages[i].kind != nil {
                var end = i
                while end < messages.count, messages[end].kind != nil { end += 1; if messages[end - 1].worked != nil { break } }
                piece = renderRun(first..<end)
                i = end
            } else {
                piece = render(messages[i], groups: groups[i], previous: i > 0 ? messages[i - 1] : nil,
                               turnModel: messages[i].role == .user ? ModelLine.previous(messages, before: i) : nil)
                i += 1
            }
            if piece.length > 0 { MarkdownRenderer.appendParagraph(piece, to: doc) }
            for _ in first..<i { starts.append(piece.length > 0 ? start : doc.length) }
            let last = messages[i - 1]
            if i == messages.count, last.kind != nil { lastRun = messages[first].id }
            // The end of a turn: its length closes it, also between two turns of work alone.
            if last.role == .assistant, let w = last.worked, i == messages.count || messages[i].role == .user || (last.kind != nil && messages[i].kind != nil) {
                MarkdownRenderer.appendParagraph(renderer.workedLine(w, gapBefore: workedGap, answer: answer(endingAt: i - 1),
                                                                     end: answeredDate(endingAt: i - 1, worked: w)), to: doc)
                prev = .turn(renderer.style.size * 1.5)
                lastRun = nil
            }
        }
        edit {
            storage.setAttributedString(doc)
            attachStatus()
        }
        scrollToBottom()
    }

    func append(user message: Message) {
        if stream != nil { endAssistant() }
        closeLastRun(next: message)
        let previous = messages.last
        let turnModel = ModelLine.previous(messages, before: messages.count)
        messages.append(message)
        let piece = render(message, previous: previous, turnModel: turnModel)
        // His own Send goes to the end by itself (onSend); one from the phone, the queue or a schedule does not take a reader from
        // where they read.
        let stay = !pinnedToBottom
        appendToDocument(piece)
        if !stay { scrollToBottom() }
    }

    /// The quiet mark where the conversation was compacted (Message.compacted), drawn as `render` draws it on load.
    func append(mark message: Message) { append(user: message) }

    /// `id`, `date`: the message's in the chat; with an id of the view's own the place kept in it was not found on return.
    func beginAssistant(id: UUID = UUID(), date: Date = Date()) {
        if stream != nil { endAssistant() }
        let follow = pinnedToBottom
        let m = Message(id: id, role: .assistant, text: "", attachments: [], quote: nil, date: date)
        context.message = m.id.uuidString
        closeLastRun(next: m)
        messages.append(m)
        starts.append(contentEnd)
        stream = Stream(tailStart: contentEnd, prev: prev)
        if follow { scrollToBottom() }
    }

    func appendAssistant(_ delta: String) {
        if stream == nil { beginAssistant() }
        stream?.source += delta
        scheduleFlush()
    }

    func endAssistant() {
        guard stream != nil else { return }
        let follow = pinnedToBottom
        flush(final: true)
        guard let s = stream else { return }
        stream = nil
        flushScheduled = false
        let index = messages.count - 1
        messages[index].text = s.source
        if s.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.removeLast()
            starts.removeLast()
            if s.tailLength > 0 || s.tailStart < contentEnd {
                let start = max(0, s.tailStart)
                atEnd { storage.deleteCharacters(in: NSRange(location: start, length: contentEnd - start)) }
            }
        }
        if follow { scrollToBottom() }
    }

    /// A thinking piece or a tool step began: it joins the run of work at the end, or starts one.
    func appendWork(_ m: Message) {
        if stream != nil { endAssistant() }
        let follow = pinnedToBottom
        messages.append(m)
        // A background turn after one that ended on work: the same run goes on. Begun anew, its first step's change drew the
        // whole run a second time, in the old place, and one line stayed at «Thinking».
        if lastRun == nil, messages.count > 1, messages[messages.count - 2].kind != nil, messages[messages.count - 2].worked == nil {
            lastRun = runKey(containing: messages.count - 2)
        }
        if let key = lastRun, rerenderRun(key) {
            starts.append(starts.last ?? 0)
        } else {
            lastRun = m.id
            let index = messages.count - 1
            let piece = renderRun(index..<messages.count)
            appendToDocument(piece)
        }
        if follow { scrollToBottom() }
    }

    /// A step changed (more thinking, a result came back): its run is redrawn shortly.
    func updateWork(_ m: Message) {
        guard let i = messages.lastIndex(where: { $0.id == m.id }) else { return }
        messages[i] = m
        guard let key = runKey(containing: i) else { return }
        staleRuns.insert(key)
        scheduleWorkFlush()
    }

    /// A piece of work is gone (a thinking piece that was all the model's words: ChatController, `narration`): its run
    /// is drawn without it, or taken out with the paragraph break before it when it held nothing else.
    func removeWork(_ id: UUID) {
        flushWork()
        guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].kind != nil,
              let key = runKey(containing: i), let old = storageRange(ofRun: key) else { return }
        let follow = pinnedToBottom
        messages.remove(at: i)
        starts.remove(at: i)
        openSteps.remove(id)
        staleRuns.remove(id)
        // The run's key is its first message: when that one goes, the next piece of the run (if any) takes over.
        var newKey: UUID? = key
        if key == id {
            newKey = i < messages.count && messages[i].kind != nil ? messages[i].id : nil
            if expandedRuns.remove(id) != nil, let k = newKey { expandedRuns.insert(k) }
            if folded.remove(id) != nil, let k = newKey { folded.insert(k) }
            if lastRun == id { lastRun = newKey }
        }
        let savedPrev = prev
        let piece = newKey.flatMap { runRange(of: $0) }.map { renderRun($0) }
        prev = savedPrev
        atEnd {
            let range: NSRange
            if let piece {
                range = old
                storage.replaceCharacters(in: old, with: piece)
            } else {
                // Nothing left: the run goes with the break before it (or after it, when it opens the text).
                let before = old.location > 0 ? 1 : 0
                let after = before == 0 && NSMaxRange(old) < contentEnd ? 1 : 0
                range = NSRange(location: old.location - before, length: old.length + before + after)
                storage.deleteCharacters(in: range)
            }
            let delta = (piece?.length ?? 0) - range.length
            guard delta != 0 else { return }
            for j in starts.indices where starts[j] > old.location { starts[j] += delta }
            if var st = stream, st.tailStart > old.location { st.tailStart += delta; stream = st }
        }
        if follow { scrollToBottom() }
    }

    /// The prose the model said in the turn ending at `index` (its messages back to the user's last one), paragraphs apart:
    /// what the Copy beside «Worked for» takes.
    func answer(endingAt index: Int) -> String {
        guard messages.indices.contains(index) else { return "" }
        var parts: [String] = []
        var i = index
        while i >= 0, messages[i].role != .user {
            if messages[i].role == .assistant, messages[i].kind == nil {
                let s = messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { parts.append(s) }
            }
            i -= 1
        }
        return parts.reversed().joined(separator: "\n\n")
    }

    /// The turn is over: what is open closes, the last run settles («Thinking» becomes «Thought»), and its length
    /// closes it.
    func endTurn(worked: Double?) {
        if stream != nil { endAssistant() }
        turnRunning = false
        flushWork()
        let follow = pinnedToBottom
        if let key = lastRun { _ = rerenderRun(key) }
        lastRun = nil
        if let w = worked, let last = messages.indices.last { messages[last].worked = w }   // his message's: the stretch's end only
        if let w = worked, let last = messages.indices.last, messages[last].role == .assistant {
            let piece = renderer.workedLine(w, gapBefore: workedGap, answer: answer(endingAt: last),
                                              end: answeredDate(endingAt: last, worked: w))
            atEnd {
                storage.insert(MarkdownRenderer.paragraphBreak(after: storage), at: contentEnd)
                storage.insert(piece, at: contentEnd)
            }
            prev = .turn(renderer.style.size * 1.5)
        }
        if follow { scrollToBottom() }
    }

    /// Marks these messages of the user's «Not Delivered» and no others: the line goes in under each new one and out from
    /// under each one no longer in the set, in place, the rest of the text untouched.
    func setNotDelivered(_ ids: Set<UUID>) {
        guard ids != notDelivered else { return }
        let changed = ids.symmetricDifference(notDelivered)
        notDelivered = ids
        guard starts.count == messages.count else { return }
        let follow = pinnedToBottom
        for id in changed {
            guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].role == .user, messages[i].kind == nil else { continue }
            atEnd {
                let key = id.uuidString
                var old: NSRange?
                storage.enumerateAttribute(.amboNotDelivered, in: NSRange(location: starts[i], length: max(0, contentEnd - starts[i]))) { v, r, stop in
                    if v as? String == key { old = r; stop.pointee = true }
                }
                let at: Int, delta: Int
                if let old {
                    guard !ids.contains(id) else { return }
                    storage.deleteCharacters(in: old)
                    at = NSMaxRange(old)
                    delta = -old.length
                } else {
                    guard ids.contains(id), contentEnd > starts[i] else { return }
                    // The message ends where the next piece begins, before the break that opens it (a piece with no
                    // text begins right at the end of this one, with no break).
                    let next = starts[(i + 1)...].first { $0 > starts[i] } ?? contentEnd
                    let end = (storage.string as NSString).character(at: next - 1) == 10 ? next - 1 : next
                    let piece = renderer.notDelivered(id, after: storage.attributedSubstring(from: NSRange(location: end - 1, length: 1)))
                    storage.insert(piece, at: end)
                    at = end
                    delta = piece.length
                }
                for j in starts.indices where j > i && starts[j] >= at { starts[j] += delta }
                if var st = stream, st.tailStart >= at { st.tailStart += delta; stream = st }
            }
        }
        if follow { scrollToBottom() }
    }

    /// The live line at the end of the transcript; nil removes it. `running`: a turn is under way.
    /// The words after the status line that do something (Turn Off, Continue on Antigravity), as links, each after
    /// « · »; called with the index of the one clicked.
    var onStatusAction: ((Int) -> Void)?
    /// Joins a status line and its action words for `setStatus` (one string, so an unchanged line is not redrawn).
    static func status(_ line: String, actions: [String]) -> String { ([line] + actions).joined(separator: "\u{1}") }
    static func status(_ line: String, action: String?) -> String { status(line, actions: action.map { [$0] } ?? []) }
    private static let statusActionPrefix = "ambo-action:status"
    private static func statusActionURL(_ i: Int) -> URL { URL(string: statusActionPrefix + (i == 0 ? "" : "/\(i)"))! }
    /// A model's id as the picker names it, for the line where the model changed (ModelLine); the pane sets it.
    var modelName: (String) -> String = { $0 }
    /// A click anywhere on the status line (the background tasks' list under «Waiting»): the line's rect in the text
    /// view, for a popover's arrow. The line itself looks as any status line.
    var onStatusLine: ((NSView, NSRect) -> Void)?
    /// A «Started a helper» step (its tool call's id): what the helper does now while it runs. Set by the pane (Helpers.swift).
    var helperNow: ((String) -> String?)?

    /// What the helpers do changed: the runs that show a helper's step open are drawn again (their rows only: a run
    /// whose text did not change is left alone, and a closed run shows no rows).
    func refreshHelperSteps() {
        var keys: Set<UUID> = []
        for (i, m) in messages.enumerated() where m.tool?.symbol == MarkdownRenderer.helperSymbol {
            if let key = runKey(containing: i), showsAll || expandedRuns.contains(key) { keys.insert(key) }
        }
        guard !keys.isEmpty else { return }
        staleRuns.formUnion(keys)
        scheduleWorkFlush()
    }

    /// Marks a status line as a whole clickable (`onStatusLine`).
    static func clickable(_ line: String) -> String { "\u{2}" + line }
    fileprivate static let statusToggle = "w:status"

    private func statusPiece(_ text: String) -> NSMutableAttributedString {
        var parts = text.components(separatedBy: "\u{1}")
        let whole = parts[0].hasPrefix("\u{2}")
        if whole { parts[0].removeFirst() }
        let piece = renderer.statusParagraph(parts[0], gapBefore: statusGap, wraps: !turnRunning)
        if whole {
            piece.addAttributes([.amboWorkToggle: Self.statusToggle, .cursor: NSCursor.pointingHand],
                                range: NSRange(location: 0, length: piece.length))
        }
        if parts.count > 1 {
            // A line with no words before its actions (an error the CLI sent with an empty message, kept as the chat's
            // lastError): the attributes come from a one-space line, since an empty piece has none at index 0 (reading
            // them raised NSRangeException, on every opening of that chat), and the first action needs no « · ».
            let attrs = (piece.length > 0 ? piece : renderer.statusParagraph(" ", gapBefore: statusGap, wraps: !turnRunning))
                .attributes(at: 0, effectiveRange: nil)
            for (i, word) in parts.dropFirst().enumerated() {
                if piece.length > 0 { piece.append(NSAttributedString(string: " · ", attributes: attrs)) }
                var link = attrs
                link[.link] = Self.statusActionURL(i)
                piece.append(NSAttributedString(string: word, attributes: link))
            }
        }
        return piece
    }

    func setStatus(_ line: String?, running: Bool) {
        let wasRunning = turnRunning
        turnRunning = running
        if wasRunning != running, let key = lastRun { _ = rerenderRun(key) }
        let text = line.flatMap { $0.isEmpty ? nil : $0 }
        guard text != statusText else { return }
        let follow = pinnedToBottom
        statusText = text
        if let text, statusLength > 0 {
            // Only the status paragraph's own characters are replaced: taking the break before it off and on again
            // ended the last message's paragraph anew every second of «Working», and TextKit dropped that paragraph's
            // attachment view (a sent file's row) until the model's first words.
            let end = contentEnd
            let start = end + (end > 0 ? 1 : 0)
            let piece = statusPiece(text)
            edit { storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: piece) }
            statusLength = storage.length - end
        } else {
            atEnd {}
        }
        if follow { scrollToBottom() }
    }

    func zoomIn() { Self.setZoomStep(Self.zoomStep + 1) }
    func zoomOut() { Self.setZoomStep(Self.zoomStep - 1) }
    func zoomReset() { Self.setZoomStep(Self.defaultZoomStep) }

    /// Opens the system find bar over the transcript (⌘F while the composer has focus).
    func showFindBar() {
        window?.makeFirstResponder(textView)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        textView.performFindPanelAction(item)
    }

    // MARK: - Rendering

    /// `previous`: the chat's message before this one (its date decides the time line over the user's message), nil for the first.
    /// `turnModel`: the model the turn before the user's message `m` was sent to (ModelLine): when `m` went to another, its name
    /// stands in the line over it, after the time when there is one.
    private func render(_ m: Message, groups: [String]? = nil, previous: Message? = nil, turnModel: String? = nil) -> NSMutableAttributedString {
        context.message = m.id.uuidString
        switch m.role {
        case .user:
            var time = TimeLine.text(for: m.date, after: previous?.date)
            if let model = m.model, let before = turnModel, model != before {
                time = [time, modelName(model)].compactMap { $0 }.joined(separator: " · ")
            }
            let r = renderer.renderUser(text: m.text, attachments: m.attachments, quote: m.quote, time: time,
                                        stamp: MessageTimes.text(m.date),
                                        notDelivered: notDelivered.contains(m.id) ? m.id : nil, prev: &prev)
            // A message the app sent by itself (the resume after a limit) reads quieter than the user's own.
            if m.auto == true { Self.quieten(r) }
            return r
        case .assistant:
            // Where the provider compacted the conversation: one quiet line in its own words (Compaction.swift).
            if m.compacted != nil { return renderer.statusParagraph(Compaction.Words.done, gapBefore: statusGap) }
            renderer.reuse = [:]
            let r = renderer.render(groups: groups ?? MarkdownBlocks.groups(m.text), firstKey: 0, prev: &prev)
            // A command's own answer («/usage»; Message.auto) reads quieter than the model's, as the terminal greys it.
            if m.auto == true { Self.quieten(r) }
            return r
        }
    }

    /// Text in the label colour turns secondary (the app's own messages, a command's answer).
    private static func quieten(_ r: NSMutableAttributedString) {
        r.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: r.length)) { v, range, _ in
            if (v as? NSColor) == .labelColor { r.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range) }
        }
    }

    private var workedGap: CGFloat { (renderer.style.size * 0.55).rounded() }

    /// When the turn ending at `index` was answered (static so a check can reach it: Review1213).
    private func answeredDate(endingAt index: Int, worked: Double) -> Date? {
        guard messages.indices.contains(index) else { return nil }
        return Self.answered(messages, endingAt: index, worked: worked)
    }

    /// The turn's start plus its length, and never before its last piece began: «Worked for» counts from the send
    /// that began the turn (a steer later in it is not its start) and leaves out the time spent waiting on helpers or a
    /// wake-up (ChatController), so after a wait the answer is no earlier than its own last piece (a reply written at 10:26 after a 25-minute wait read «10:00»; a steer at 10:05 put it at 10:11).
    /// Nil for a turn with no message of the user's.
    static func answered(_ messages: [Message], endingAt index: Int, worked: Double) -> Date? {
        var start: Date?
        var i = index - 1
        while i >= 0, messages[i].worked == nil {   // back to the end of the turn before
            if messages[i].role == .user { start = messages[i].date }
            i -= 1
        }
        if messages[index].role == .user { start = start ?? messages[index].date }
        return start.map { max($0.addingTimeInterval(worked), messages[index].date) }
    }

    /// The end of the messages' text: the live status line, when there, follows it.
    private var contentEnd: Int { storage.length - statusLength }

    private func appendToDocument(_ piece: NSAttributedString) {
        guard piece.length > 0 else { return }
        var start = 0
        atEnd {
            start = contentEnd == 0 ? 0 : contentEnd + 1
            if contentEnd > 0 { storage.insert(MarkdownRenderer.paragraphBreak(after: storage), at: contentEnd) }
            storage.insert(piece, at: contentEnd)
        }
        if starts.count < messages.count { starts.append(start) }
        if messages.last?.kind == nil { lastRun = nil }
    }

    /// One editing transaction; nested calls join the outer one.
    /// The reader's selection survives it as it was: TextKit 2 lets a selection that ends where text is inserted grow
    /// over the new text (a Select All or a quote taken before sending painted the new chips paragraph as
    /// one blue block). So the selection is read before the edit and put back after it: a range wholly before the
    /// edited text exactly as it was, a range wholly after it shifted by the change, and one reaching into it cut
    /// where the edit began, never extended over what was added.
    private func edit(_ body: () -> Void) {
        guard !inEdit else { body(); return }
        inEdit = true
        defer { inEdit = false }
        let before = textView.selectedRanges.map(\.rangeValue)
        let oldLength = storage.length
        editSpan = (low: Int.max, oldEnd: oldLength, passes: 0)
        let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                              object: storage, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.storage.editedMask.contains(.editedCharacters) else { return }
                let r = self.storage.editedRange, span = self.editSpan
                // One pass gives the old end of the edited text exactly; with several, everything after `low` counts
                // as edited (cut, not shifted: the safe side).
                self.editSpan = (low: min(span.low, r.location),
                                 oldEnd: span.passes == 0 ? NSMaxRange(r) - self.storage.changeInLength : oldLength,
                                 passes: span.passes + 1)
            }
        }
        if let content = textView.textContentStorage {
            content.performEditingTransaction(body)
        } else {
            body()
        }
        NotificationCenter.default.removeObserver(observer)
        let (low, oldEnd, _) = editSpan
        guard low != Int.max, before.contains(where: { $0.length > 0 || $0.location > 0 }) else { return }
        let delta = storage.length - oldLength
        let current = textView.selectedRanges.map(\.rangeValue)
        var kept: [NSRange] = []
        for r in before {
            if NSMaxRange(r) <= low {
                kept.append(r)
            } else if r.location >= oldEnd, oldEnd > low || r.location > low {
                kept.append(NSRange(location: r.location + delta, length: r.length))
            } else {
                let start = min(r.location, low)
                kept.append(NSRange(location: start, length: max(0, min(NSMaxRange(r), low) - start)))
            }
        }
        kept = kept.map { NSRange(location: min($0.location, storage.length), length: max(0, min($0.length, storage.length - min($0.location, storage.length)))) }
        let nonEmpty = kept.filter { $0.length > 0 }
        kept = nonEmpty.isEmpty ? [kept.first ?? NSRange(location: storage.length, length: 0)] : nonEmpty
        if kept != current { textView.selectedRanges = kept.map { NSValue(range: $0) } }
    }

    /// An edit at the end of the messages: the status line is taken off, the edit made, the status line put back.
    private func atEnd(_ body: () -> Void) {
        edit {
            if statusLength > 0 {
                storage.deleteCharacters(in: NSRange(location: storage.length - statusLength, length: statusLength))
                statusLength = 0
            }
            body()
            attachStatus()
        }
    }

    private var statusGap: CGFloat {
        (messages.last?.role == .user ? renderer.style.size * 0.9 : renderer.style.size * 0.6).rounded()
    }

    /// Opens what a click on the status line opens, when it is clickable (accessibility, scripted checks).
    func openStatusLine() {
        guard statusText?.hasPrefix("\u{2}") == true else { return }
        onStatusLine?(textView, statusLineRect())
    }

    /// Where the status line's text is drawn, in the text view.
    private func statusLineRect() -> NSRect {
        guard statusLength > 0, let window = textView.window else { return textView.visibleRect }
        var actual = NSRange()
        // The status chars start with the paragraph break before the line, when there is text above it.
        let skip = contentEnd > 0 ? 1 : 0
        let range = NSRange(location: contentEnd + skip, length: max(0, statusLength - skip))
        let screen = textView.firstRect(forCharacterRange: range, actualRange: &actual)
        return textView.convert(window.convertFromScreen(screen), from: nil)
    }

    private func attachStatus() {
        guard statusLength == 0, let text = statusText else { return }
        let before = storage.length
        let piece = statusPiece(text)
        if before > 0 { storage.append(MarkdownRenderer.paragraphBreak(after: storage)) }
        storage.append(piece)
        statusLength = storage.length - before
    }

    // MARK: - Work

    /// The first message of the run of work that holds message `index`.
    private func runKey(containing index: Int) -> UUID? {
        guard messages.indices.contains(index), messages[index].kind != nil else { return nil }
        var i = index
        while i > 0, messages[i - 1].kind != nil, messages[i - 1].worked == nil { i -= 1 }   // a turn's end closes its run
        return messages[i].id
    }

    private func runRange(of key: UUID) -> Range<Int>? {
        guard let first = messages.firstIndex(where: { $0.id == key }), messages[first].kind != nil else { return nil }
        var end = first
        while end < messages.count, messages[end].kind != nil { end += 1; if messages[end - 1].worked != nil { break } }
        return first..<end
    }

    private func renderRun(_ range: Range<Int>) -> NSMutableAttributedString {
        let items = Array(messages[range])
        var seconds: [UUID: Double] = [:]
        for i in range where messages[i].kind == .thinking && i + 1 < messages.count && messages[i + 1].role != .user {   // the person's next message ends no thought
            seconds[messages[i].id] = messages[i + 1].date.timeIntervalSince(messages[i].date)
        }
        let key = items[0].id
        let all = showsAll
        let open = all ? openSteps.union(items.filter { $0.kind == .thinking && !folded.contains($0.id) }.map(\.id)) : openSteps
        let run = WorkRun(items: items, thinkingSeconds: seconds, live: turnRunning && range.upperBound == messages.count,
                          expanded: all ? !folded.contains(key) : expandedRuns.contains(key), open: open)
        let size = renderer.style.size
        let gap: CGFloat
        if range.lowerBound == 0 { gap = 0 }
        else if messages[range.lowerBound - 1].role == .user { gap = (size * 1.3).rounded() }
        else { gap = (size * 0.75).rounded() }
        prev = .text
        return renderer.renderWork(run, gapBefore: gap)
    }

    /// The run's text where it stands now.
    private func storageRange(ofRun key: UUID) -> NSRange? {
        let id = key.uuidString
        var found: NSRange?
        storage.enumerateAttribute(.amboWork, in: NSRange(location: 0, length: contentEnd), options: .reverse) { value, r, stop in
            if value as? String == id { found = r; stop.pointee = true }
        }
        return found
    }

    /// Draws a run again in place; false when it is not in the text. Offsets after it move by the change.
    @discardableResult
    private func rerenderRun(_ key: UUID, force: Bool = false) -> Bool {
        guard let range = runRange(of: key) else { return false }
        var ok = false
        let savedPrev = prev
        let piece = renderRun(range)
        prev = savedPrev
        atEnd {
            guard let old = storageRange(ofRun: key) else { return }
            ok = true
            if !force, storage.attributedSubstring(from: old).string == piece.string { return }
            storage.replaceCharacters(in: old, with: piece)
            let delta = piece.length - old.length
            guard delta != 0 else { return }
            for j in starts.indices where starts[j] > old.location { starts[j] += delta }
            if var st = stream, st.tailStart > old.location { st.tailStart += delta; stream = st }
        }
        return ok
    }

    /// The run at the end is done growing once something else follows: it is drawn once more, now that the time
    /// of its last thinking is known.
    private func closeLastRun(next: Message) {
        guard let key = lastRun else { return }
        flushWork()
        messages.append(next)
        _ = rerenderRun(key)
        messages.removeLast()
        lastRun = nil
    }

    private func scheduleWorkFlush() {
        guard !workFlushScheduled else { return }
        workFlushScheduled = true
        // ~80 ms: a thinking stream redraws its run a dozen times a second at most.
        let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.flushWork() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func flushWork() {
        workFlushScheduled = false
        guard !staleRuns.isEmpty else { return }
        let follow = pinnedToBottom
        let keys = staleRuns
        staleRuns = []
        for key in keys { rerenderRun(key) }
        if follow { scrollToBottom() }
    }

    /// The message under a point of the text view, as its range in the text: the user's message or an answer's prose, not
    /// the work between (its own rows open and copy), not the live status line. For the context menu without a selection.
    fileprivate func messageRange(at point: NSPoint) -> NSRange? {
        guard let tlm = textView.textLayoutManager, starts.count == messages.count else { return nil }
        let origin = textView.textContainerOrigin
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = tlm.textLayoutFragment(for: p), fragment.layoutFragmentFrame.contains(p) else { return nil }
        let location = tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location)
        let end = contentEnd
        guard location < end, let i = starts.lastIndex(where: { $0 <= location }), messages[i].kind == nil else { return nil }
        let next = starts[(i + 1)...].first { $0 > starts[i] } ?? end
        return NSRange(location: starts[i], length: max(0, min(next, end) - starts[i]))
    }

    /// The piece a place in the text belongs to: a message of the user's, a piece of an answer's prose, or a run of work.
    /// What a selection begun there may cover. The live status line is nobody's.
    fileprivate func piece(at location: Int) -> NSRange? {
        let end = contentEnd
        guard starts.count == messages.count, location >= 0, location <= end, end > 0,
              let i = starts.lastIndex(where: { $0 <= min(location, end - 1) }) else { return nil }
        let next = starts[(i + 1)...].first { $0 > starts[i] } ?? end
        return NSRange(location: starts[i], length: max(0, min(next, end) - starts[i]))
    }

    /// The message whose piece holds a place in the text, and that piece as it stands now.
    fileprivate func message(at location: Int) -> UUID? {
        guard let p = piece(at: location), let i = starts.lastIndex(where: { $0 == p.location }) else { return nil }
        return messages[i].kind == nil ? messages[i].id : runKey(containing: i)
    }
    fileprivate func range(of id: UUID) -> NSRange? {
        guard let i = messages.firstIndex(where: { $0.id == id }), starts.indices.contains(i) else { return nil }
        return piece(at: starts[i])
    }

    /// One message's text as Copy gives it (its paragraphs, a table's Markdown, a picture's path), trimmed.
    fileprivate func messageText(_ r: NSRange) -> String {
        plainText(in: [r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The toggle under a point of the text view (its summary line or a step row), if any.
    fileprivate func workToggle(at point: NSPoint) -> String? {
        guard let tlm = textView.textLayoutManager else { return nil }
        let origin = textView.textContainerOrigin
        let p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        guard let fragment = tlm.textLayoutFragment(for: p), fragment.layoutFragmentFrame.contains(p) else { return nil }
        let location = tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location)
        guard location < storage.length else { return nil }
        return storage.attribute(.amboWorkToggle, at: location, effectiveRange: nil) as? String
    }

    /// Opens or closes a run («r:») or a step («s:»); the clicked line stays where it is on screen.
    fileprivate func toggleWork(_ toggle: String) {
        if toggle == Self.statusToggle { onStatusLine?(textView, statusLineRect()); return }
        guard let id = UUID(uuidString: String(toggle.dropFirst(2))) else { return }
        let key: UUID
        if toggle.hasPrefix("r:") {
            key = id
            if showsAll {
                folded.formSymmetricDifference([id])
            } else {
                expandedRuns.formSymmetricDifference([id])
            }
        } else {
            guard let i = messages.firstIndex(where: { $0.id == id }), let k = runKey(containing: i) else { return }
            key = k
            // Expand All holds every thinking piece open without listing it as opened.
            if showsAll, messages[i].kind == .thinking { folded.formSymmetricDifference([id]) }
            else { openSteps.formSymmetricDifference([id]) }
        }
        let clip = scrollView.contentView
        let y = clip.bounds.minY
        pinnedToBottom = false
        scrollingProgrammatically = true
        rerenderRun(key, force: true)
        textView.layoutSubtreeIfNeeded()
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        scrollingProgrammatically = false
        pinnedToBottom = !readingBack && isAtBottom()
    }

    // MARK: - Streaming

    /// What the last redraw of the open block cost, in seconds.
    private var flushCost = 0.0

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        // ~30 ms: one re-render per two frames at most, however fast the deltas come. A long table or block of code is drawn whole
        // each time: then as rarely as leaves the window two thirds of the time.
        let timer = Timer(timeInterval: min(0.5, max(0.03, flushCost * 2)), repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self, self.flushScheduled else { return }
                self.flushScheduled = false
                let began = CFAbsoluteTimeGetCurrent()
                self.flush(final: false)
                self.flushCost = CFAbsoluteTimeGetCurrent() - began
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Re-renders only the open (last) block group of the streaming message; groups that became complete since
    /// the last flush are rendered once and never touched again.
    private func flush(final: Bool) {
        Diag.mark("stream.flush")
        guard var s = stream else { return }
        let follow = pinnedToBottom
        let split = MarkdownBlocks.split(s.source, streaming: !final)
        let newComplete = Array(split.complete.dropFirst(s.committedGroups))
        let openText = final ? split.open : MarkdownBlocks.stableStreamingPrefix(of: split.open)

        var prev = s.prev
        renderer.reuse = s.reuse
        let committed = renderer.render(groups: newComplete, firstKey: s.committedGroups, prev: &prev)
        var reuse = renderer.produced
        let committedPrev = prev
        let open: NSMutableAttributedString
        if openText.isEmpty {
            open = NSMutableAttributedString()
        } else {
            renderer.reuse = s.reuse
            open = renderer.render(groups: [openText], firstKey: split.complete.count, prev: &prev)
            reuse.merge(renderer.produced) { a, _ in a }
        }

        let replacement = NSMutableAttributedString()
        let lead: NSAttributedString? = s.tailStart > 0
            ? storage.attributedSubstring(from: NSRange(location: s.tailStart - 1, length: 1)) : nil
        func add(_ piece: NSAttributedString) {
            guard piece.length > 0 else { return }
            if replacement.length > 0 {
                replacement.append(MarkdownRenderer.paragraphBreak(after: replacement))
            } else if let lead {
                replacement.append(MarkdownRenderer.paragraphBreak(after: lead))
            }
            replacement.append(piece)
        }
        add(committed)
        let committedLength = replacement.length
        add(open)

        let range = NSRange(location: s.tailStart, length: s.tailLength)
        // Only from where the new tail differs: the open block is rendered again at every flush, and replacing all of it
        // collapsed a selection in text already written (and a drag still selecting) to a caret 33 times a second.
        let same = Self.sharedPrefix(storage.attributedSubstring(from: range), replacement)
        atEnd {
            storage.replaceCharacters(in: NSRange(location: range.location + same, length: range.length - same),
                                      with: replacement.attributedSubstring(from: NSRange(location: same, length: replacement.length - same)))
        }
        if committed.length > 0 {
            s.tailStart += committedLength
            s.prev = committedPrev
        }
        s.tailLength = replacement.length - (committed.length > 0 ? committedLength : 0)
        s.committedGroups = split.complete.count
        s.reuse = reuse
        stream = s
        if final { self.prev = prev }
        if follow { scrollToBottom() }
    }

    /// How many UTF-16 units `a` and `b` share at their start, characters and attributes alike (not splitting a
    /// surrogate pair).
    static func sharedPrefix(_ a: NSAttributedString, _ b: NSAttributedString) -> Int {
        let s = a.string as NSString, t = b.string as NSString
        let n = min(s.length, t.length)
        var i = 0
        while i < n, s.character(at: i) == t.character(at: i) { i += 1 }
        if i > 0, i < s.length || i < t.length, UTF16.isLeadSurrogate(s.character(at: i - 1)) { i -= 1 }
        var j = 0
        while j < i {
            var ra = NSRange(), rb = NSRange()
            let x = a.attributes(at: j, longestEffectiveRange: &ra, in: NSRange(location: 0, length: i))
            let y = b.attributes(at: j, longestEffectiveRange: &rb, in: NSRange(location: 0, length: i))
            guard x.count == y.count, x.allSatisfy({ k, v in
                guard let w = y[k] else { return false }
                // A paragraph's layout facts are a new object at every render: the same when their values are.
                if let p = v as? BlockInfo, let q = w as? BlockInfo { return p.sameLayout(as: q) }
                return (v as AnyObject).isEqual(w)
            }) else { break }
            j = min(NSMaxRange(ra), NSMaxRange(rb))
        }
        return j
    }

    // MARK: - Scrolling

    private func isAtBottom(tolerance: CGFloat = 12) -> Bool {
        let clip = scrollView.contentView
        let docHeight = textView.frame.height
        let insetBottom = scrollView.contentInsets.bottom
        return clip.bounds.maxY >= docHeight + insetBottom - tolerance || docHeight <= clip.bounds.height
    }

    /// Deterministic: lays out only the last paragraph, sizes the text view to TextKit's usage bounds and moves
    /// the clip view now (NSTextView's own scrollToEndOfDocument may land later, over a reader who scrolled up).
    private func scrollToBottom() {
        guard let tlm = textView.textLayoutManager else { return }
        tlm.ensureLayout(for: NSTextRange(location: tlm.documentRange.endLocation))
        scrollingProgrammatically = true
        textView.sizeToFit()
        scrollingProgrammatically = false
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let y = max(-insets.top, textView.frame.height + insets.bottom - clip.bounds.height)
        pinnedToBottom = true
        readingBack = false
        if abs(clip.bounds.minY - y) > 0.5 {
            scrollingProgrammatically = true
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scrollView.reflectScrolledClipView(clip)
            scrollingProgrammatically = false
        }
    }

    // MARK: - Zoom

    /// The zoom kept from the last run (as a percent, so a change of the steps never lands on a wrong size).
    static func restoreZoom() {
        let p = UserDefaults.standard.double(forKey: zoomKey)
        if let i = zoomPercents.firstIndex(of: CGFloat(p)) { zoomStep = i }
    }

    /// Sets the app's zoom, keeps it at once (an app killed by a rebuild keeps it too) and re-renders every transcript.
    static func setZoomStep(_ step: Int) {
        let clamped = min(max(step, 0), zoomPercents.count - 1)
        guard clamped != zoomStep else { return }
        zoomStep = clamped
        // nosemgrep (a setting of the app, not sensitive data)
        UserDefaults.standard.set(Double(zoomPercents[clamped]), forKey: zoomKey)
        NotificationCenter.default.post(name: zoomDidChange, object: nil)
    }

    private var dayToken: NSObjectProtocol?
    isolated deinit { dayToken.map(NotificationCenter.default.removeObserver) }
    @objc private func zoomDidChange() {
        Diag.mark("zoom")
        let size = Self.zoomSizes[Self.zoomStep]
        guard renderer.style.size != size else { return }
        context.bodySize = size
        renderer = MarkdownRenderer(style: MarkdownStyle(size: size), context: context, containerWidth: renderer.containerWidth)
        renderer.folder = folder
        reloadKeepingPlace()
    }

    /// Renders everything again (another zoom, Show Work), keeping the reader where the user was: at the bottom the user stays at
    /// the bottom; mid-chat the line at the top of the view stays at the top, at the same point of its paragraph.
    /// (A zoom step once jumped toward the top: the place was kept only to the start of the message at the top, often
    /// thousands of points above a long answer's visible part, and found by a layout of that one spot, whose position
    /// TextKit 2 had only estimated.)
    private func reloadKeepingPlace() {
        let follow = pinnedToBottom
        let anchor = follow ? nil : topAnchor()
        // The new column first, so tables and pills are rendered once, at the width they will have.
        lastContainerWidth = 0
        updateColumn()
        let streaming = stream
        let written = streaming != nil ? messages.removeLast() : nil
        load(messages)
        if let streaming, let written {
            beginAssistant(id: written.id, date: written.date)
            stream?.source = streaming.source
            flush(final: false)
        }
        layoutSubtreeIfNeeded()
        if let anchor {
            scroll(to: anchor)
        } else {
            scrollToBottom()
        }
    }

    /// The text view as tall as the laid-out document, after a layout of all of it: sizeToFit can leave the height
    /// TextKit estimated before (measured 2026-12-13: 24 030 pt for a document whose laid-out usage was 33 695 pt), so a
    /// place far from the end is clamped short (a kept reading place, a search result).
    private func fitLaidOutHeight() {
        guard let tlm = textView.textLayoutManager else { return }
        textView.sizeToFit()
        let laidOut = tlm.usageBoundsForTextContainer.maxY + 2 * textView.textContainerInset.height
        if textView.frame.height < laidOut { textView.setFrameSize(NSSize(width: textView.frame.width, height: laidOut.rounded(.up))) }
    }

    /// A place in the text that survives a re-render: the message, the offset into it of the line at the visible top,
    /// and how far down that line's paragraph the visible top falls (0…1).
    private struct Anchor { var message: Int; var offset: Int; var fraction: CGFloat }

    private var visibleTop: CGFloat { scrollView.contentView.bounds.minY + scrollView.contentInsets.top }

    private func topAnchor() -> Anchor? {
        guard let tlm = textView.textLayoutManager else { return nil }
        let y = visibleTop - textView.textContainerOrigin.y
        guard let fragment = tlm.textLayoutFragment(for: CGPoint(x: 1, y: max(0, y) + 0.5)) else { return nil }
        let location = tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location)
        guard let i = starts.lastIndex(where: { $0 <= location }) else { return nil }
        let frame = fragment.layoutFragmentFrame
        let fraction = frame.height > 0 ? min(max((y - frame.minY) / frame.height, 0), 1) : 0
        return Anchor(message: i, offset: location - starts[i], fraction: fraction)
    }

    /// `down`: how far under the visible top the place comes to stand.
    private func scroll(to anchor: Anchor, down: CGFloat = 0) {
        guard let tlm = textView.textLayoutManager, anchor.message < starts.count else { return }
        let start = starts[anchor.message]
        let end = anchor.message + 1 < starts.count ? starts[anchor.message + 1] : contentEnd
        let target = min(start + anchor.offset, max(start, end - 1))
        guard let location = tlm.location(tlm.documentRange.location, offsetBy: target) else { return }
        // Everything laid out for real, so the paragraph's position is exact, not TextKit's estimate: above it for its
        // place, below it for the document's height, which otherwise stays estimated and clamps the scroll short of a
        // place far from the end (a chat reopened 4 000 pt below where it had been left).
        tlm.ensureLayout(for: tlm.documentRange)
        guard let fragment = tlm.textLayoutFragment(for: location) else { return }
        let frame = fragment.layoutFragmentFrame
        scrollingProgrammatically = true
        fitLaidOutHeight()
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let top = frame.minY + frame.height * anchor.fraction + textView.textContainerOrigin.y - insets.top - down
        let maxY = max(-insets.top, textView.frame.height + insets.bottom - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(top, -insets.top), maxY).rounded()))
        scrollView.reflectScrolledClipView(clip)
        scrollingProgrammatically = false
        pinnedToBottom = !readingBack && isAtBottom()
    }

    // MARK: - Text for copy and quote

    /// The selection as plain text: attachments give their own text (a table its Markdown, an image its
    /// Markdown), list markers become "• " / "1. ", line separators become newlines.
    func plainText(in ranges: [NSRange]) -> String {
        ranges.filter { $0.length > 0 }.map { range in
            var out = ""
            storage.enumerateAttribute(.amboCopy, in: range) { value, r, _ in
                if let replacement = value as? String {
                    // Part of a quote's line: the words selected, not the line whole.
                    var whole = NSRange()
                    _ = storage.attribute(.amboCopy, at: r.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
                    out += replacement.hasPrefix("> ") && r.length < whole.length ? (storage.string as NSString).substring(with: r) : replacement
                } else if let provider = value as? CopyTextProviding {
                    out += provider.copyText
                } else {
                    let chunk = (storage.string as NSString).substring(with: r)
                    out += chunk.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
                }
            }
            return out
        }.joined(separator: "\n")
    }

    /// What Copy (and a drag) carries: the selection's plain text, which lies inside one message.
    func copyText(in ranges: [NSRange]) -> String { plainText(in: ranges.filter { $0.length > 0 }) }

    fileprivate func quoteSelection() {
        let text = plainText(in: textView.selectedRanges.map(\.rangeValue)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onQuote?(text)
    }

    /// `index`: where the clicked link stands in the text.
    func isStatusAction(_ link: Any) -> Bool {
        ((link as? URL)?.absoluteString ?? link as? String ?? "").hasPrefix(Self.statusActionPrefix)
    }

    func openLink(_ link: Any, at index: Int) {
        let url: URL? = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return }
        if url.absoluteString.hasPrefix(Self.statusActionPrefix) {
            // Only the live status line's own words act (it lies after contentEnd): the same address written as a
            // Markdown link in an answer or its thinking («[Details](ambo-action:status/1)») is the model's text, and a
            // click on it pressed Try Again or Continue on another provider under a label the model chose.
            guard index >= contentEnd else { return }
            let rest = url.absoluteString.dropFirst(Self.statusActionPrefix.count)
            onStatusAction?(rest.hasPrefix("/") ? Int(rest.dropFirst()) ?? 0 : 0)
            return
        }
        if url.isFileURL {
            onPreview?([TranscriptPaths.file(url.path)], 0)
        } else if url.relativeString.hasPrefix("#") {
            return   // a heading of the answer itself
        } else if url.scheme == nil || url.absoluteString.wholeMatch(of: /[^:\/]+\.[^:\/]+:\d[\d:-]*/) != nil {   // «README.md:12» reads as a scheme
            let raw = url.relativeString.removingPercentEncoding ?? url.relativeString
            let path = raw.hasPrefix("~") ? (raw as NSString).expandingTildeInPath : raw.hasPrefix("/") ? raw : (folder?() ?? "") + "/" + raw
            onPreview?([TranscriptPaths.file(path)], 0)
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        } else {
            // Any other address starts an app with what the model wrote in it: asked first, the address shown whole.
            let a = NSAlert()
            a.messageText = "Open this link?"
            a.informativeText = url.absoluteString
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Open")
            guard let w = window else { return }
            a.beginSheetModal(for: w) { r in if r == .alertSecondButtonReturn { NSWorkspace.shared.open(url) } }
        }
    }

    // MARK: - Test hooks (used by Tests/transcript-harness)

    var debugTextView: NSTextView { textView }
    func debugToggleAll(_ toggle: String) { toggleAllWork(from: toggle, at: .zero) }
    func debugToggle(_ toggle: String) { toggleWork(toggle) }
    /// The text as drawn (scripted checks).
    var plainTextForTests: String { storage.string }
    var debugScrollView: NSScrollView { scrollView }
    /// Where the reader stands in this chat, to come back to when the user returns to it (Notes,
    /// Mail and Safari keep the place; a reader sent to the end of a 400-message chat each time loses it). Nil while the user
    /// is at the end: then the user comes back to the end, new answers included. Kept by message id, since the indices move
    /// when quiet replies are dropped or a run is merged.
    struct Place: Equatable { var message: UUID; var offset: Int; var fraction: CGFloat }

    func place() -> Place? {
        guard !pinnedToBottom, let a = topAnchor(), a.message < messages.count else { return nil }
        return Place(message: messages[a.message].id, offset: a.offset, fraction: a.fraction)
    }

    /// Back to a kept place, right after `load`; false when its message is gone (deleted, cleared), so the end stays.
    @discardableResult func restore(_ p: Place) -> Bool {
        guard let i = messages.firstIndex(where: { $0.id == p.message }) else { return false }
        layoutSubtreeIfNeeded()
        readerScrolled(up: true)
        scroll(to: Anchor(message: i, offset: p.offset, fraction: p.fraction))
        updateAway()
        return true
    }

    /// From the end to the beginning of the answer that waits there (AnswerStart.swift), a few lines of what stands before
    /// it left in sight; false, the view still at the end and following it, when the whole answer is in sight from there.
    /// Never moves a reader who is not at the end.
    @discardableResult func showAnswerStart() -> Bool {
        guard pinnedToBottom, let id = AnswerStart.message(in: messages), let i = messages.firstIndex(where: { $0.id == id }) else { return false }
        layoutSubtreeIfNeeded()
        readerScrolled(up: true)
        scroll(to: Anchor(message: i, offset: 0, fraction: 0), down: (renderer.style.size * 5).rounded())
        // The scroll stops at the end: there the answer's beginning is in sight already. The lines before it count for nothing:
        // an answer that fits without them opens whole.
        var fits = isAtBottom()
        if !fits {
            scroll(to: Anchor(message: i, offset: 0, fraction: 0), down: 0)
            fits = isAtBottom()
            if !fits { scroll(to: Anchor(message: i, offset: 0, fraction: 0), down: (renderer.style.size * 5).rounded()) }
        }
        if fits {
            readerScrolled(up: false)
            scrollToBottom()
        }
        updateAway()
        return !fits
    }

    var debugPinned: Bool { pinnedToBottom }
    /// A reader's move up by `points`, as a wheel event does it (TranscriptScrollView): told first, then scrolled.
    /// Opened from a search: the last place the words stand (the line the list showed), scrolled into view with the
    /// system's find indicator, and the view stops following the end, as a reader who scrolled there (Messages: «the
    /// transcript opens at the location of the search result»). False when the words are not in the text.
    /// `message`: the one the list's line came from. Where its text as drawn does not hold the words (a file's name, a
    /// folded piece of thinking) the view opens at that message, with nothing to point at.
    @discardableResult func reveal(_ query: String, in message: UUID? = nil) -> Bool {
        guard let r = drawnPlace(of: SearchWords(query), in: message) else {
            guard let message, let i = messages.firstIndex(where: { $0.id == message }) else { return false }
            layoutSubtreeIfNeeded()
            readerScrolled(up: true)
            scroll(to: Anchor(message: i, offset: 0, fraction: 0), down: scrollView.contentView.bounds.height / 3)
            updateAway()
            return true
        }
        if let tlm = textView.textLayoutManager { tlm.ensureLayout(for: tlm.documentRange) }
        readerScrolled(up: true)
        scrollingProgrammatically = true
        fitLaidOutHeight()
        scrollingProgrammatically = false
        textView.scrollRangeToVisible(r)
        // The line a third of the way down the view, where the eye starts reading, not glued to either edge.
        let clip = scrollView.contentView
        if let w = textView.window {
            let onScreen = textView.firstRect(forCharacterRange: r, actualRange: nil)
            let inView = textView.convert(w.convertFromScreen(onScreen), from: nil)
            let inClip = clip.convert(inView, from: textView)
            let y = clip.bounds.minY + (inClip.minY - clip.bounds.minY) - clip.bounds.height / 3
            let maxY = textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(-scrollView.contentInsets.top, y), max(maxY, -scrollView.contentInsets.top))))
            scrollView.reflectScrolledClipView(clip)
        }
        textView.showFindIndicator(for: r)
        revealed = r
        updateAway()
        return true
    }
    /// Where the words stand in the text as drawn: in the message given, else in the last one that holds
    /// them all.
    private func drawnPlace(of words: SearchWords, in message: UUID?) -> NSRange? {
        let s = textView.string as NSString
        func place(_ i: Int) -> NSRange? {
            guard starts.indices.contains(i), starts[i] < contentEnd, let p = piece(at: starts[i]) else { return nil }
            let text = s.substring(with: p)
            return words.best(in: text).map { r in
                let n = NSRange(r, in: text)
                return NSRange(location: p.location + n.location, length: n.length)
            }
        }
        if let message, let i = messages.firstIndex(where: { $0.id == message }) { return place(i) }
        // Only a message that holds them all: a chat found by its title opens at its end, not at some «the».
        return messages.indices.reversed().lazy.compactMap { i in
            self.starts.indices.contains(i) && self.starts[i] < self.contentEnd && (self.piece(at: self.starts[i]).map { words.missing(from: s.substring(with: $0)).isEmpty } ?? false)
                ? place(i) : nil
        }.first
    }

    /// The range the last reveal showed (self-tests).
    private(set) var revealed: NSRange?

    /// The view stands at the top of the chat (checks).
    var debugAtTop: Bool { scrollView.contentView.bounds.minY <= -scrollView.contentInsets.top + 1 }

    func debugReadBack(_ points: CGFloat) {
        readerScrolled(up: true)
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-scrollView.contentInsets.top, clip.bounds.minY - points)))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// The transcript's scroll view: tells the transcript which way the reader moves before the view scrolls, so a move up
/// stops the follow-the-bottom at once, however small.
@MainActor
final class TranscriptScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        // scrollingDeltaY > 0 moves toward the top of the document, with natural scrolling on or off.
        if event.scrollingDeltaY != 0, let owner = superview as? TranscriptView { owner.readerScrolled(up: event.scrollingDeltaY > 0) }
        super.scrollWheel(with: event)
    }
}

private enum ComposerKeys {
    /// Return or the keypad's Enter, alone.
    static func isReturn(_ e: NSEvent) -> Bool {
        (e.keyCode == 36 || e.keyCode == 76) && e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
    }
}

/// The container of a text that must stay on TextKit 2 (TranscriptTextView.make).
final class TextKit2Container: NSTextContainer {
    override var layoutManager: NSLayoutManager? {
        get { Self.refused("container"); return nil }
        set { super.layoutManager = newValue }
    }
    /// The first twenty of a run are enough to know who asks; one that asked at every redraw would fill the log.
    private static let told = Mutex(0)
    static func refused(_ what: String) {
        guard told.withLock({ $0 += 1; return $0 <= 20 }) else { return }
        let stack = Thread.callStackSymbols.dropFirst(2).prefix(16).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst().joined(separator: " ") }
        Diag.log("text.engine", ["asked": what, "stack": stack.joined(separator: " | ")])
    }
}

/// The transcript's text view: read-only, plain-text copy; its context menu is Quote / Copy / Select All and, over chosen
/// words, the system's own items for a text that is read (TextMenu.swift).
@MainActor
final class TranscriptTextView: NSTextView {
    weak var owner: TranscriptView?

    /// TextKit 2 for good. AppKit turns such a view to TextKit 1 the moment anybody reads its layoutManager or its container's
    /// (the two ways in found on macOS 27.2), and never back: on 2026-12-26 every bubble, picture and file row was gone until the next
    /// launch, since TextKit 2 alone draws them. So both say there is none, and the log says who asked («text.engine»).
    static func make() -> TranscriptTextView {
        let content = NSTextContentStorage(), layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        layout.textContainer = TextKit2Container(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        let view = TranscriptTextView(frame: .zero, textContainer: layout.textContainer)
        view.content = content
        return view
    }
    /// Held here: neither the view nor the layout manager keeps the storage alive when it was made by hand.
    private var content: NSTextContentStorage?
    override var layoutManager: NSLayoutManager? { TextKit2Container.refused("view"); return nil }

    /// A rich text view takes the Quick Look panel when it is first responder (AppKit's Quick Look of selected
    /// attachments) and shows «No items selected»: the attachments here are views, opened through onPreview. Declined,
    /// the panel's controller is the window controller's (QuickLook.swift).
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let hasSelection = selectedRanges.contains { $0.rangeValue.length > 0 }
        menuMessage = nil
        if hasSelection {
            if owner?.quotes != false { menu.addItem(NSMenuItem(title: Text.quote, action: #selector(quoteSelection(_:)), keyEquivalent: "")) }
            menu.addItem(NSMenuItem(title: Text.copy, action: #selector(copy(_:)), keyEquivalent: ""))
        } else if let r = owner?.messageRange(at: convert(event.locationInWindow, from: nil)) {
            // No selection: the message under the pointer, as Messages and Telegram act on the bubble right-clicked.
            menuMessage = owner?.message(at: r.location)
            if owner?.quotes != false { menu.addItem(NSMenuItem(title: Text.quote, action: #selector(quoteMessage(_:)), keyEquivalent: "")) }
            menu.addItem(NSMenuItem(title: Text.copy, action: #selector(copyMessage(_:)), keyEquivalent: ""))
        }
        let at = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let s = textStorage, at < s.length, let link = s.attribute(.link, at: at, effectiveRange: nil).flatMap({ ($0 as? URL)?.absoluteString ?? $0 as? String }),
           !link.hasPrefix("ambo-action:") {
            let item = NSMenuItem(title: Text.copyLink, action: #selector(copyLink(_:)), keyEquivalent: "")
            item.representedObject = link
            menu.addItem(item)
        }
        menuPiece = owner?.message(at: at)
        menu.addItem(NSMenuItem(title: Text.selectAll, action: #selector(selectMessage(_:)), keyEquivalent: ""))
        for item in menu.items { item.target = self }
        // With no selection the items are the whole message's, and AppKit's are a word's: it would select the one under the pointer.
        guard hasSelection else { menu.allowsContextMenuPlugIns = false; menu.automaticallyInsertsWritingToolsItems = false; return menu }
        let own = menu.items
        menu.removeAllItems()
        return TextMenu.menu(for: self, event, own: own, edits: false, canPaste: false) { super.menu(for: $0) }
    }

    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }

    /// The context menu's Select All: the message under the pointer, as its Quote and Copy take.
    @objc private func selectMessage(_ sender: Any?) {
        if let r = (menuMessage ?? menuPiece).flatMap({ owner?.range(of: $0) }) { setSelectedRange(r) } else { selectAll(sender) }
    }

    /// The piece the mouse went down in, while it is down: a drag past its edge selects to the edge and no further.
    private var dragPiece: NSRange?

    /// Every change of the selection passes here (the mouse, the keys, the find bar): it stays inside one message.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let first = ranges.first?.rangeValue ?? NSRange()
        guard let owner, ranges.contains(where: { $0.rangeValue.length > 0 }),
              let piece = dragPiece ?? owner.piece(at: anchor(of: first)) else {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            return
        }
        let kept = ranges.map { NSIntersectionRange($0.rangeValue, piece) }.filter { $0.length > 0 }
        let none = NSRange(location: min(max(first.location, piece.location), NSMaxRange(piece)), length: 0)
        super.setSelectedRanges((kept.isEmpty ? [none] : kept).map { NSValue(range: $0) }, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// Where a selection was begun: the end of the one before that the new one keeps (Shift with an arrow, either way),
    /// else its own start.
    private func anchor(of new: NSRange) -> Int {
        let old = selectedRange()
        // Grown from a caret: the caret is the anchor, up or down.
        if old.length == 0, new.location == old.location || NSMaxRange(new) == old.location { return old.location }
        return old.length > 0 && NSIntersectionRange(old, new).length > 0 ? old.location : new.location
    }

    /// ⌘A: the message clicked last, whole.
    override func selectAll(_ sender: Any?) {
        guard let piece = owner?.piece(at: selectedRange().location) else { return }
        setSelectedRange(piece)
    }

    /// Over a control or a picture that lies on the text the pointer is the system's arrow: the text view set its I-beam on
    /// every move, over the controls' own cursor rectangles too, so Copy and Share looked like places to type.
    private func overControl(_ event: NSEvent) -> Bool {
        guard let superview, let hit = hitTest(superview.convert(event.locationInWindow, from: nil)), hit !== self else { return false }
        if let table = hit as? TableGridView, table.link(at: table.convert(event.locationInWindow, from: nil)) != nil { NSCursor.pointingHand.set(); return true }
        if !(hit is NSText) { NSCursor.arrow.set() }   // a text file shown in the answer keeps its own
        return true
    }
    override func mouseMoved(with event: NSEvent) { if !overControl(event) { super.mouseMoved(with: event) } }
    override func cursorUpdate(with event: NSEvent) { if !overControl(event) { super.cursorUpdate(with: event) } }

    @objc private func quoteSelection(_ sender: Any?) {
        owner?.quoteSelection()
    }

    /// The message a right-click without a selection landed on (menu(for:)), and the piece under the pointer, a run of work too.
    /// Kept by id: text that came while the menu stood open moved the ranges, and Copy took other words or raised.
    private var menuMessage: UUID?
    private var menuPiece: UUID?

    @objc private func quoteMessage(_ sender: Any?) {
        guard let owner, let r = menuMessage.flatMap(owner.range(of:)) else { return }
        let text = owner.messageText(r)
        if !text.isEmpty { owner.onQuote?(text) }
    }

    @objc private func copyMessage(_ sender: Any?) {
        guard let owner, let r = menuMessage.flatMap(owner.range(of:)) else { return }
        let text = owner.messageText(r)
        guard !text.isEmpty else { return }
        let pb = TranscriptView.pasteboard
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Test hook: the context menu a right-click at a point of the text view would show, and its message's text.
    func debugMenu(at point: NSPoint) -> (titles: [String], message: String?) {
        guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                         windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let m = menu(for: e) else { return ([], nil) }
        return (m.items.map(\.title), menuMessage.flatMap { owner?.range(of: $0) }.flatMap { owner?.messageText($0) })
    }

    /// Return with the caret on a run of work, a step or a link does what a click there does: they opened by mouse only.
    override func keyDown(with event: NSEvent) {
        guard ComposerKeys.isReturn(event), selectedRange().length == 0, let s = textStorage, let owner else { super.keyDown(with: event); return }
        let at = selectedRange().location
        if at < s.length {
            if let toggle = s.attribute(.amboWorkToggle, at: at, effectiveRange: nil) as? String {
                owner.toggleWork(toggle)
                setSelectedRange(NSRange(location: min(at, s.length), length: 0))
                return
            }
            // Never the status line's: a stray Return would press Try Again or Continue, a turn that costs.
            if let link = s.attribute(.link, at: at, effectiveRange: nil), !owner.isStatusAction(link) { owner.openLink(link, at: at); return }
        }
        super.keyDown(with: event)
    }

    /// ⌘↓ (and End, Fn-→) with the focus in the transcript: to the end as the jump-to-bottom button goes, following
    /// new text from there. (In the composer ⌘↓ stays the text's own: the caret to the end of what the user types.)
    override func moveToEndOfDocument(_ sender: Any?) { owner?.scrollToEnd() }
    override func scrollToEndOfDocument(_ sender: Any?) { owner?.scrollToEnd() }

    override func copy(_ sender: Any?) {
        guard let owner else { return }
        let text = owner.copyText(in: selectedRanges.map(\.rangeValue))
        guard !text.isEmpty else { return }
        let pb = TranscriptView.pasteboard
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // Dragging a selection out carries the same plain text as Copy.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let owner else { return false }
        return pboard.setString(owner.copyText(in: selectedRanges.map(\.rangeValue)), forType: .string)
    }

    /// Services take the chosen words as plain text and put nothing back.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard returnType == nil, sendType == .string, selectedRanges.contains(where: { $0.rangeValue.length > 0 }) else { return nil }
        return self
    }

    /// A click (not a drag) on a run's summary line or a step row opens or closes it; dragging there still selects.
    /// A click that lands on an attachment's paragraph (chips, a picture) whose view is not placed yet reaches the text
    /// view, which selects the attachment character and paints the whole row as one blue block ): a click selects nothing there; a drag across still selects it.
    override func mouseDown(with event: NSEvent) {
        let toggle = event.clickCount == 1 ? owner?.workToggle(at: convert(event.locationInWindow, from: nil)) : nil
        let down = event.locationInWindow
        // Shift-click extends what is selected, inside the message it is in.
        let from = event.modifierFlags.contains(.shift) ? selectedRange().location : characterIndexForInsertion(at: convert(down, from: nil))
        dragPiece = owner?.piece(at: from)
        super.mouseDown(with: event)
        dragPiece = nil
        if let toggle, selectedRanges.allSatisfy({ $0.rangeValue.length == 0 }) { 
            // ⌘-click on any of them: all of this chat's work (his word 2026-12-20, instead of ⌘O).
            if event.modifierFlags.contains(.command), toggle != TranscriptView.statusToggle { owner?.toggleAllWork(from: toggle, at: down) } else { owner?.toggleWork(toggle) }
        }
        let up = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp ? $0.locationInWindow : nil } ?? down
        let dragged = hypot(up.x - down.x, up.y - down.y) > 3
        guard event.clickCount == 1, !dragged, let storage = textStorage else { return }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty, ranges.allSatisfy({ r in
            var onlyAttachments = true
            storage.enumerateAttribute(.attachment, in: r) { v, _, stop in
                if v == nil { onlyAttachments = false; stop.pointee = true }
            }
            return onlyAttachments
        }) else { return }
        setSelectedRange(NSRange(location: ranges[0].location, length: 0))
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        owner?.openLink(link, at: charIndex)
    }
}
