// One chat at work: its engine (made on the first send, resumed by the stored session id), its busy state and elapsed
// time, the context readout, and the stream of the model's prose and work (thinking, tool steps) into the store and
// into every pane that shows it (the same chat open in two windows stays one). An engine lives while its chat is shown
// somewhere, its turn runs, or its session still has background tasks (subagents, background commands: they live inside
// the CLI's process and die with it); an hour after none of these, it is shut down (matching Claude Code's 1-hour
// prompt cache while keeping background chats reachable to other agents and preventing unbounded process pileup), and
// the next send resumes it. The background tasks must count too: otherwise switching to another chat killed every
// helper of the orchestrator.
// The chat's status (ChatStatus) is read from what the engine reports, never guessed (a «Working
// 1:20:00» once showed while the model only waited for its background tasks): Thinking while a thinking piece streams, Running
// while a tool call is out, Writing while the answer streams, Working for the rest of a turn (the request is out and
// nothing streams yet: the word Codex uses for a running turn); Waiting once the turn has ended while the session's
// background tasks run or a wake-up the model set is due; Paused till the time a usage limit resets with the automatic
// continue armed; nothing when idle. The live line counts only the turns' own time, and «Worked for» is that sum over
// the stretch, the waits left out. A click on the line lists what runs under the chat: its helpers, live, and its
// background commands (Helpers.swift, HelperList); it is clickable while there is any. Gemini: agy reports no background
// tasks, helpers or timers, so there it is the turn alone.
import AppKit

private enum Text {
    // nosemgrep (interface text, not a secret)
    static let tokens = "%@ tokens"
    /// Apple's words for a failed attempt (Messages, App Store); ChatGPT says «Try again», Claude «Retry».
    static let tryAgain = "Try Again"
    static let chooseFolder = "Choose Folder…"
    // nosemgrep (interface text, not a secret)
    static let onCodex = "Continue in a New Chat on Codex"
    static let task = "1 task"
    static let tasks = "%d tasks"
    static let since = "since %@"
    static let wakes = "wakes at %@"
    /// The internet is down (Apple's own title, Reachability.swift), or the CLI could not connect while the Mac has a
    /// network (Claude Code's own words for that: «Unable to connect to API»); then the CLI's retry as its terminal
    /// shows it: «· retrying in 4s · attempt 3/10».
    static let offline = "No Internet Connection"
    static let unreachable = "Unable to connect to API"
    static let retryingIn = "retrying in %ds"
    static let retrying = "retrying…"
    static let attempt = "attempt %d/%d"
    static let sessionReopened = "The saved session could not be opened. A new one has the conversation so far."
}

/// What a chat is doing, in the words the sidebar, the line under the turn and `ambo-cli` all use (dry English words
/// as the official apps use; Claude Code's spinner says «thinking», Codex «Thinking», «Working»,
/// «Waiting for background terminal», «Worked for 12s»).
enum ChatStatus: Equatable {
    case thinking
    case running(step: String?)
    case writing
    case working
    case waiting(tasks: Int, wakeup: Date?, since: Date)
    case paused(until: Date)

    /// The one word, or «Paused till 15:01»: the sidebar's and `ambo-cli list`'s.
    var word: String {
        switch self {
        case .thinking: return Words.thinking
        case .running: return Words.running
        case .writing: return Words.writing
        case .working: return Words.working
        case .waiting: return Words.waiting
        case .paused(let until): return until > Date() ? String(format: Words.pausedTill, ChatStatus.when(until)) : Words.paused
        }
    }

    /// The turn itself runs (the live line counts).
    var inTurn: Bool {
        switch self {
        case .thinking, .running, .writing, .working: return true
        case .waiting, .paused: return false
        }
    }

    enum Words {
        static let thinking = "Thinking"
        static let running = "Running"
        static let writing = "Writing"
        static let working = "Working"
        static let waiting = "Waiting"
        static let pausedTill = "Paused till %@"
        /// Its time has come and there is no network.
        static let paused = "Paused"
        /// The words the sidebar's time column may show in place of a time (its width is measured over them).
        static let all = [thinking, running, writing, working, waiting]
    }

    /// A time of day in the person's own format and time zone (the system formatter: 12 or 24 hours as System Settings
    /// says, no zone label), so a time shows one way everywhere in the app.
    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// A moment ahead, as the usage panel names it: the time today, «tomorrow 7:20 PM», else the weekday and time.
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return clock(d) }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return "tomorrow " + clock(d) }
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// Paused: a usage limit's notice with the automatic continue armed and still ahead; the same in and out of the app.
    @MainActor static func paused(_ c: Chat) -> ChatStatus? {
        // A cut turn's continue is seconds away and nothing waits for a reset: no «Paused» word (Interrupted.swift).
        // Due and waiting for the network (AutoResume.fireDue), it is paused still, with its Turn Off.
        guard let at = c.autoResume, at > Date() || !AutoResume.shared.reaches, c.interrupted != true else { return nil }
        return .paused(until: at)
    }
}

extension ChatObserver {
    func chatQueueChanged() {}
    func chatAppendedMark(_ m: Message) {}
}

@MainActor protocol ChatObserver: AnyObject {
    func chatAppendedUser(_ m: Message)
    func chatBeganAssistant(_ m: Message)
    func chatAppendedAssistant(_ delta: String)
    func chatEndedAssistant()
    /// A thinking piece or a tool step was added (kind set), or one changed: more thinking text, a step finished.
    func chatAppendedWork(_ m: Message)
    func chatUpdatedWork(_ m: Message)
    /// A thinking piece is gone: all of it turned out to be the model's words (`narration`), now prose of its own.
    func chatRemovedWork(_ id: UUID)
    /// The turn is over. `worked`: the whole stretch of work in seconds, also stored on its last message, once nothing
    /// of it runs; nil while background tasks of the session go on after the turn (it comes with a later call).
    func chatEndedTurn(worked: Double?)
    /// The messages waiting for the running reply changed (Follow-up behavior: Queue; FollowUp.swift).
    func chatQueueChanged()
    /// A quiet mark of the app's in the transcript: where the provider compacted the conversation (Message.compacted).
    func chatAppendedMark(_ m: Message)
    /// Busy, the elapsed time (every second while busy), the context readout, an error.
    func chatStatusChanged()
    /// The model or effort changed, or the first message locked the family.
    func chatModelChanged()
    /// The draft was edited in another pane showing this chat: one draft per chat, shown alike in every window
    /// (before this the pane that saved last wiped the other's text).
    func chatDraftChanged(_ d: ComposerDraft)
}

extension ChatObserver {
    func chatDraftChanged(_ d: ComposerDraft) {}
}

/// What the composer held for a chat when its pane moved on (Messages keeps a draft per conversation).
struct ComposerDraft {
    var text = ""
    var attachments: [String] = []
    var quote: String?
}

@MainActor final class ChatController {
    /// userInfo["id"]: the chat's id.
    static let statusChanged = Notification.Name("ambo.chat.statusChanged")

    let id: UUID
    /// A turn runs (the composer's Stop, steering).
    private(set) var busy = false
    /// The session's background tasks (subagents, background commands) still running, after its turn or during it.
    private(set) var backgroundTasks: [BackgroundTask] = []
    /// A wake-up the model set (ScheduleWakeup): the session starts a turn by itself then, as long as its process lives.
    private(set) var wakeup: Date?
    private var wakeupExpiry: DispatchWorkItem?
    /// A wake-up that has not started its turn this long after its time is taken as gone (the CLI dropped it).
    private static let wakeupGrace: TimeInterval = 120
    /// Anything of the chat runs: its turn, background tasks, a pending wake-up, or the moment after the last task in
    /// which the CLI starts the turn that reads its result.
    var working: Bool { busy || !backgroundTasks.isEmpty || wakeup != nil || settling != nil }
    /// What runs inside the turn now, from the engine's last piece: a thinking piece, a tool call (the open ones by id,
    /// several at once in a parallel call), the answer; nil between pieces.
    private enum Piece { case thinking, writing }
    private var piece: Piece?
    private var openTools: [String: String] = [:]
    private var lastTool: String?
    /// The status the sidebar was last told of: it is told again only when the word changes, not on every delta.
    private var postedWord: String?
    /// The last background task ended with no turn running: the work counts as over only if no turn follows at once.
    private var settling: DispatchWorkItem?
    /// Measured 2026-12-10 (haiku): the CLI lists the tasks empty and reports «running» for the turn that reads the
    /// last result in the same burst of lines; this is the margin for that turn to show before «Worked for».
    private static let settleDelay: TimeInterval = 2.5
    /// The stretch of work, from the first turn until nothing of the chat runs: the turns' time closed so far, the
    /// running turn's start, and since when it has waited (the turn over, tasks or a wake-up still pending).
    private var workedBefore: TimeInterval = 0
    private var turnSince: Date?
    private var waitingSince: Date?
    /// When the chat began working this time (nil while idle): the helpers started since then, or running, are this
    /// stretch's (Helpers.swift).
    private(set) var stretchStart: Date?
    private(set) var contextPercent: Int?
    /// The running turn is the app's own `/compact`.
    private var compactTurn = false
    /// A message was queued after Stop, before the stopped turn ended.
    private var goOnAfterStop = false
    /// The message waits for its provider's CLI to be replaced on disk (`deliver`).
    private var heldDelivery = false
    /// What waits for it, in order: a second message sent meanwhile goes too (it stayed in the chat and reached nobody).
    private var deliveries: [Message] = []
    /// The `updated` of the stretch an idle compaction was last tried for: a compaction leaves `updated` as it was, so one
    /// that failed or was stopped would otherwise be due again at once and repeat, a request each round, until the cache
    /// hour was over. One try per idle stretch; the next real turn moves `updated` and makes the next one due.
    private var idleCompactTried: Date?
    /// The ids handed to the engine since this turn began, one entry for each send, oldest first: an engine that drops
    /// the last of them before its CLI had them (Stop during start-up) names how many (`EngineEvent.dropped`).
    private var handedThisTurn: [[UUID]] = []
    /// A notice beside the turn (`EngineEvent.notice`: a model switch refused, an interrupt not taken), kept apart from
    /// `lastError`: written there, it took the place of a failed turn's error with its Try Again, or of a limit's pause
    /// with its Turn Off. Shown on the line while no error is; only in memory (after a relaunch it is no news).
    private(set) var notice: String?
    /// The CLI of this turn could not be started (`EngineEvent.notStarted`): its engine is made anew for the next try.
    private var notStartedThisTurn = false
    /// Compact was chosen by the come-back mode and the user took it back.
    private var compactDeclined = false
    private(set) var contextTokens: Int?
    /// The provider compacts the conversation now (the app asked: Compact; Compaction.swift).
    private(set) var compacting = false
    /// The notice when the user comes back after the cache has gone (`cameBack`): how long the chat was idle and what the
    /// next message re-reads. Only in memory: the app's line, never the chat's; gone with the user's next message.
    private(set) var idleNotice: (idle: TimeInterval, tokens: Int)?
    /// Compact chosen for the next message (the line's Compact): the next message the user sends first
    /// asks the provider to compact, and goes when that ends. Only in memory, as the offer that shows it.
    private(set) var compactNext = false
    /// The clock the idle notice reads.
    static var now: () -> Date = { Date() }
    private var activeToken: NSObjectProtocol?
    private var titleToken: NSObjectProtocol?
    private(set) var lastError: String?
    /// The CLI's last retry of a failed request in this turn; gone with the next thing the turn does.
    private var retry: RetryNote?
    private var reachabilityToken: NSObjectProtocol?
    /// The composer's unsent text for this chat; kept in the chat's file too (`saveDraft`), so it survives a relaunch.
    var draft = ComposerDraft()
    private var engine: Engine?
    private var openAssistant: UUID?
    private var openThinking: UUID?
    /// The start of an answer held back while it could still be «No response requested.» (Message.quietReply): shown
    /// once it says anything else, dropped if that is all it says.
    private var held: String?
    /// The stretch of work showed something (the user's message, prose, a step): only then does it end with «Worked for».
    private var stretchShown = false
    /// Where the running turn's messages begin, and whether it reported an error: a turn that ends having said
    /// something (prose, a step, an error) leaves the chat unread when the user is not looking (Unread.swift); a turn that
    /// only said «No response requested.» does not.
    private var turnFrom = 0
    private var errorThisTurn = false
    /// Stop was pressed in the running turn: its end sends nothing from the queue.
    private var stopAsked = false
    /// The error on the line is a failed compaction's: Try Again asks for the compaction again.
    private var compactFailed = false
    var isCompacting: Bool { compactTurn }
    /// The running turn is an automatic continue, and how many of them in a row met no connection.
    private var continuesItself = false
    private var continueTries = 0
    /// The next turn is the continue of a cut one: its mark says so, so a second cut waits for the user (Interrupted.swift).
    private var nextTurnContinues = false
    private var observers: [WeakObserver] = []
    private var ticker: Timer?
    private var idleShutdown: DispatchWorkItem?
    private let store = Store.shared

    init(id: UUID) {
        self.id = id
        contextPercent = Store.shared.chat(id)?.contextPercent
        contextTokens = Store.shared.chat(id)?.contextTokens
        lastError = Store.shared.chat(id)?.lastError
        reachabilityToken = NotificationCenter.default.addObserver(forName: Reachability.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notifyStatus() }
        }
        // A limit notice whose limit has reset since (yesterday's, read at launch) is history, not news: it goes, unless a resume is still to fire for it (that sends, and the send clears it).
        if let c = Store.shared.chat(id), c.autoResume == nil,
           AutoResume.hasReset(c, limits: UsageLimits.of(c.provider).current, fetched: UsageLimits.of(c.provider).fetched) {
            lastError = nil
            Store.shared.update(id, notify: false) { $0.lastError = nil }
        }
        if let d = Store.shared.chat(id)?.draft { draft = ComposerDraft(text: d.text, attachments: d.attachments, quote: d.quote) }
        // Whoever changed the title (the titler, a rename here, on the phone or by `ambo-cli`, its undo), the session follows.
        titleToken = NotificationCenter.default.addObserver(forName: Store.didChange, object: nil, queue: .main) { [weak self] n in
            let changed = n.userInfo?["id"] as? UUID
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine, changed == nil || changed == self.id, let c = self.chat else { return }
                engine.rename(c.title)
            }
        }
        // The app comes forward with the chat shown: the user is back to it.
        activeToken = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isShown == true { self?.cameBack() } }
        }
    }

    /// What the composer holds now, kept in memory and in the chat (Store.setDraft).
    /// A key in one pane's composer: the draft in memory at once and in every other pane on this chat; the file is
    /// written by the pane's saveDraft a second later.
    func draftEdited(_ d: ComposerDraft, by o: ChatObserver?) {
        draft = d
        for x in live where x !== o { x.chatDraftChanged(d) }
    }

    func saveDraft(_ d: ComposerDraft) {
        draft = d
        store.setDraft(id, ChatDraft(text: d.text, attachments: d.attachments, quote: d.quote))
    }

    var chat: Chat? { store.chat(id) }

    // MARK: observers

    func attach(_ o: ChatObserver) {
        observers.removeAll { $0.value == nil || $0.value === o }
        observers.append(WeakObserver(value: o))
        idleShutdown?.cancel()
        idleShutdown = nil
        Helpers.shared.shownChanged(id)
        cameBack()
    }

    func detach(_ o: ChatObserver) {
        observers.removeAll { $0.value == nil || $0.value === o }
        if observers.isEmpty { store.discardIfDraft(id) }
        scheduleIdleShutdown()
        Helpers.shared.shownChanged(id)
    }

    var isShown: Bool { observers.contains { $0.value != nil } }
    private var live: [ChatObserver] { observers.compactMap(\.value) }

    /// The messages a pane loads, and the assistant text still streaming (shown with beginAssistant + append, so the
    /// next delta joins it).
    func snapshot() -> (closed: [Message], streaming: String?) {
        guard let c = chat else { return ([], nil) }
        guard let open = openAssistant, let last = c.messages.last, last.id == open else { return (c.messages, nil) }
        return (Array(c.messages.dropLast()), last.text)
    }

    /// What the chat is doing now; nil when idle.
    var status: ChatStatus? {
        if busy {
            if !openTools.isEmpty { return .running(step: lastTool.flatMap { openTools[$0] } ?? openTools.values.first) }
            switch piece {
            case .thinking: return .thinking
            case .writing: return .writing
            case nil: return .working
            }
        }
        if working { return .waiting(tasks: backgroundTasks.count, wakeup: wakeup, since: waitingSince ?? Date()) }
        return chat.flatMap(ChatStatus.paused)
    }

    /// The turns' own time in this stretch so far.
    var workedSoFar: TimeInterval { workedBefore + (turnSince.map { Date().timeIntervalSince($0) } ?? 0) }

    /// The quiet live line at the foot of the transcript (the status belongs in the transcript, as
    /// «typing…» in a messenger): «Running 0:42 · git status» while a turn runs, counting the turns' time only; «Waiting
    /// · 2 tasks · since 12:04» or «Waiting · wakes at 12:30» once it has ended, still and without a counter (a click
    /// lists the tasks); «Paused till 15:01» before a limit's notice; else the last error.
    var statusLine: String? {
        switch status {
        case .some(let s) where s.inTurn:
            if let net = networkLine { return net }
            if compacting { return Compaction.Words.running + " " + Self.elapsed(workedSoFar) }
            var line = s.word + " " + Self.elapsed(workedSoFar)
            if case .running(let step?) = s, !step.isEmpty { line += " · " + step }
            return backgroundTasks.isEmpty && !hasHelpers ? line : TranscriptView.clickable(line)
        case .waiting(let tasks, let wake, let since):
            var parts = [ChatStatus.Words.waiting]
            if tasks > 0 { parts.append(tasks == 1 ? Text.task : String(format: Text.tasks, tasks)) }
            parts.append(wake.map { String(format: Text.wakes, ChatStatus.clock($0)) }
                         ?? String(format: Text.since, ChatStatus.clock(since)))
            let line = parts.joined(separator: " · ")
            return tasks > 0 || hasHelpers ? TranscriptView.clickable(line) : line
        default:
            break
        }
        // A turn cut by Ambo's end (Interrupted.swift): «Interrupted · Auto-continue at 10:42» with Turn Off while the
        // continue is armed, «Interrupted» with Continue once it is off or after a second cut.
        if let c = chat, c.interrupted == true, !working {
            let actions = statusActions.map(\.title)
            if let at = c.autoResume {
                return TranscriptView.status(InterruptedText.interrupted + " · " + String(format: AutoResumeText.on, ChatStatus.clock(at)),
                                             actions: actions)
            }
            return TranscriptView.status(InterruptedText.interrupted, actions: actions)
        }
        // A limit notice says whether the chat goes on by itself after the reset, with a switch: «Turn Off» while it
        // will, «Turn On» while it will not and still could (the cancel became a toggle).
        // The time shows once, in the app's own format: «Paused till 7:20 PM · You've hit your 5-hour limit», not the CLI's
        // «· resets 7:20pm (Europe/Kiev)» after it.
        if let e = lastError, let c = chat {
            let line = statusActions.map(\.title)
            if let paused = ChatStatus.paused(c) {
                let why = (c.autoResume ?? .distantFuture) <= Date() ? Text.offline : AutoResume.shown(e, reset: nil)
                return TranscriptView.status(paused.word + " · " + why, actions: line)
            }
            if let at = resumeTime(c) {
                let reset = AutoResume.noticeReset(c) ?? at.addingTimeInterval(-AutoResume.delay)
                return TranscriptView.status(AutoResume.shown(e, reset: reset) + " · " + AutoResumeText.off, actions: line)
            }
            if AutoResume.isLimit(e, provider: c.provider) {
                return TranscriptView.status(AutoResume.shown(e, reset: AutoResume.noticeReset(c)), actions: line)
            }
            if !busy { return TranscriptView.status(e, actions: line) }
        }
        if lastError == nil, let n = notice { return n }
        if lastError == nil, !working {
            let actions = statusActions.map(\.title)
            let armed = compactNext ? " · " + Compaction.Words.armed : ""
            if let n = idleNotice {
                return TranscriptView.status(String(format: Compaction.Words.idle, Compaction.span(n.idle), Compaction.number(n.tokens)) + armed,
                                             actions: actions)
            }
            if let full = percentFull { return TranscriptView.status(String(format: Compaction.Words.offer, full) + armed, actions: actions) }
        }
        return lastError
    }

    /// How full the context is on the way to the provider's own compaction, in percent, once the offer applies
    /// (Compaction.percentFull); nil while it does not, while anything runs, or for a chat Ambo only follows.
    private var percentFull: Int? {
        guard canCompact else { return nil }
        guard let c = chat else { return nil }
        return Compaction.percentFull(c.provider, used: contextTokens, window: Self.contextWindow(c.model), reported: c.compactPoint)
    }

    /// A compaction could be asked of this chat's provider now: its own session, a conversation, nothing running.
    private var canCompact: Bool {
        guard let c = chat, c.sessionId != nil, !working else { return false }
        return Compaction.command(c.provider) != nil
    }

    /// He came back to the chat (it is shown in a window, or the app came forward with it shown): when its last turn
    /// ended longer ago than its provider's documented cache life and the context is over Compaction.idleMinTokens,
    /// the line says so once, until the user's next message.
    func cameBack() {
        guard Compaction.LongMode.current != .never || Compaction.IdleMode.current != .never,
              let c = chat, !working, let life = Compaction.cacheLifetime(c.provider), let tokens = contextTokens,
              tokens >= Compaction.idleMinTokens else { return }
        let idle = Self.now().timeIntervalSince(c.updated)
        guard idle > life else { return }
        idleNotice = (idle, tokens)
        // Compaction.IdleMode.comeBack: the user's next message compacts first, already chosen; Cancel on the line takes it back.
        // Once declined it stays declined until the next message: every return to the app chose it again.
        if Compaction.IdleMode.current == .comeBack, !compactDeclined, tokens >= Compaction.idleCompactMinTokens, canCompact { compactNext = true }
        notifyStatus()
    }

    /// Helpers run under the chat, or ran in this stretch of work: the live line opens their list.
    var hasHelpers: Bool { Helpers.shared.hasList(id) }

    /// The helpers under the chat changed (Helpers.swift): the line may have become clickable.
    func helpersChanged() { notifyStatus() }

    /// The chat's file changed what the line says from outside the controller (Interrupted.atLaunch): panes redraw it.
    func lineChanged() { notifyStatus() }

    /// What the status line's action words do.
    enum StatusAction: Equatable {
        case tryAgain, chooseFolder, toggleAutoResume(on: Bool), compact, cancelCompact, continueCut, newChatOnCodex
        /// Opens something on the Mac's screen: not offered to the phone.
        var macOnly: Bool { self == .chooseFolder || self == .newChatOnCodex }
        var title: String {
            switch self {
            case .continueCut: return InterruptedText.continueNow
            case .compact: return Compaction.Words.action
            case .cancelCompact: return Compaction.Words.cancel
            case .tryAgain: return Text.tryAgain
            case .chooseFolder: return Text.chooseFolder
            case .newChatOnCodex: return Text.onCodex
            case .toggleAutoResume(let on): return on ? AutoResumeText.turnOn : AutoResumeText.turnOff
            }
        }
    }

    /// The status line's actions, in order: after a usage limit the automatic continue's switch (when the reset is
    /// known); after any
    /// other error Try Again, which sends Claude Code's own nudge as the automatic continue does (a failed turn otherwise had no way to go on but typing). None while a turn runs.
    var statusActions: [StatusAction] {
        if let c = chat, c.interrupted == true {
            guard !working else { return [] }
            return c.autoResume != nil ? [.toggleAutoResume(on: false)] : [.continueCut]
        }
        // Compact while the context nears the provider's own compaction, or after the cache has gone (the idle notice):
        // it chooses compaction for the next message, and Cancel takes that back.
        if lastError == nil {
            // The notice says what went wrong beside the turn; nothing to do about it here.
            guard notice == nil, canCompact, percentFull != nil || idleNotice != nil else { return [] }
            return compactNext ? [.cancelCompact] : [.compact]
        }
        guard let e = lastError, let c = chat else { return [] }
        let codex: [StatusAction] = codexModel == nil ? [] : [.newChatOnCodex]
        if ChatStatus.paused(c) != nil {
            // Waiting to try a lost connection again: with the network back he need not wait for it.
            if c.autoResume != nil, AutoResume.isConnection(e), !AutoResume.isLimit(e, provider: c.provider), !busy { return [.tryAgain, .toggleAutoResume(on: false)] }
            return [.toggleAutoResume(on: false)] + codex
        }
        if resumeTime(c) != nil { return [.toggleAutoResume(on: true)] + codex }
        // The plan's own notice, or a plan used up: nothing to try before the reset. Antigravity's quota pattern also takes
        // a passing 429 or rate limit, which the next try gets past: with the plan not spent it keeps Try Again.
        if AutoResume.isLimit(e) || AutoResume.spent(c) { return codex }
        guard !busy else { return [] }
        return folderGone ? [.chooseFolder, .tryAgain] : [.tryAgain]
    }

    /// The Codex model a chat stopped by a usage limit can go on with: the first of the picker, or of Codex's own list
    /// when the picker shows none, once Codex is installed and
    /// signed in; nil in a Codex chat or without Codex, and then nothing is offered.
    private var codexModel: ModelInfo? {
        guard let c = chat, c.provider != .codex, !working, Accounts.shared.states[.codex]?.ready == true else { return nil }
        return Catalog.picker.first { $0.provider == .codex } ?? Catalog.models(of: .codex).first
    }

    /// The conversation goes on in a chat of its own on Codex; this one stays as it is, its automatic continue off, or both
    /// would do the same work after the reset. The new chat shows everything said so far, and its first message carries it to
    /// the model (Chat.handover).
    private func goOnWithCodex() {
        guard let m = codexModel, let c = chat else { return }
        // Pressed again: the chat it began is shown, not a second agent started on the same work.
        if let made = wentOnIn, Store.shared.chats[made] != nil { (NSApp.delegate as? AppDelegate)?.main?.open(made); return }
        if c.autoResume != nil { toggleAutoResume() }
        AutoResume.shared.neverArm(c)
        let new = store.newDraft(model: m, effort: Catalog.effort(c.effort, for: m)).id
        store.update(new) {
            $0.title = c.title
            $0.autoTitle = c.autoTitle
            $0.titlesWritten = c.titlesWritten
            $0.folder = c.folder
            $0.messages = c.messages
            $0.handover = true
            $0.queued = c.queued   // written for the work that goes on there
        }
        wentOnIn = new
        clearQueue()
        Chats.shared.controller(new).send(text: AutoResumeText.message, attachments: [], quote: nil, auto: true)
        (NSApp.delegate as? AppDelegate)?.main?.open(new)
    }
    /// The chat on Codex this one went on in.
    private var wentOnIn: UUID?

    /// The chat's folder is not there (renamed, moved, its disk unplugged): nothing can start in it until it is back or another is chosen.
    private var folderGone: Bool { chat.map { !WorkingFolder.isFolder($0.runFolder) } ?? false }

    /// After an error: the user's last message again when no engine ever had it (the CLI not installed, the folder gone, no
    /// session made), else the app's own continue. «Continue from where you left off.» to a session that never saw the
    /// message answered nothing, and the message stayed in the transcript as if it had been read.
    private func tryAgain() {
        guard let c = chat else { return }
        if compactFailed { compact(); return }   // «Continue…» began a turn nobody asked for
        // Pressed beside a retry that waits: failed again, it is tried by itself as before, from the first wait on.
        let itself = c.autoResume != nil
        defer { if itself { continuesItself = true; continueTries = 0 } }
        let asked = Interrupted.lastAsked(c)
        if let asked, c.undelivered == true || c.sessionId == nil || Compaction.isCommand(asked.text) {
            // Ambo's own «Continue…» that reached nobody too: his message before it was answered already.
            resend(asked)
        } else {
            send(text: AutoResumeText.message, attachments: [], quote: nil, auto: true)
        }
    }

    /// Choose Folder: the chat goes on in the folder the user picks. Its saved session belongs to the old one and may not
    /// open there; then the fresh session gets the whole conversation (EngineConfig.conversation).
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.begin { [weak self] r in
            MainActor.assumeIsolated {
                guard let self, r == .OK, let url = panel.url, !self.working else { return }
                self.moveTo(folder: url.path)
                self.tryAgain()
            }
        }
    }

    /// The folder's name for the line under the title, while it is not the working folder: where this chat's models work.
    var folderLine: String {
        guard let f = chat?.folder, f != WorkingFolder.current else { return "" }
        return (f as NSString).lastPathComponent
    }

    /// The folder the chat's turns run in from now on (Choose Folder, `ambo-cli chat-folder`); only while nothing runs.
    @discardableResult func moveTo(folder: String) -> Bool {
        guard !working, WorkingFolder.isFolder(folder) else { return false }
        engine?.shutdown()
        engine = nil
        store.update(id) { $0.folder = (folder as NSString).standardizingPath }
        WorkingFolder.used(folder)
        // Its «/» list is the folder's own too.
        live.forEach { $0.chatModelChanged() }
        notifyStatus()
        return true
    }

    /// The status line's action at `index` (the transcript's link, the phone's button); an index the line no longer has
    /// does nothing.
    func statusAction(_ index: Int = 0) {
        let actions = statusActions
        guard actions.indices.contains(index) else { return }
        switch actions[index] {
        case .tryAgain: tryAgain()
        case .chooseFolder: chooseFolder()
        case .newChatOnCodex: goOnWithCodex()
        case .toggleAutoResume: toggleAutoResume()
        case .compact: setCompactNext(true)
        case .cancelCompact: setCompactNext(false)
        case .continueCut: autoContinue()
        }
    }

    /// The app's own continue: «Continue from where you left off.» as its automatic message, or, for a turn cut before
    /// any session was saved, the user's last message again (Interrupted.resend). The automatic continue's timer, the line's
    /// Continue and `ambo-cli continue` all come here.
    /// `byItself`: the timer's, with nobody at the Mac: one that meets no connection is tried again (AutoResume.again).
    func autoContinue(byItself: Bool = false) {
        guard let c = chat else { return }
        continuesItself = byItself
        if !byItself { continueTries = 0 }
        if c.interrupted == true { nextTurnContinues = true }
        if c.interrupted == true, let his = Interrupted.resend(c) {
            resend(his)
        } else if c.undelivered == true, let last = Interrupted.lastAsked(c) {
            resend(last)   // as Try Again: the session never saw it
        } else {
            send(text: AutoResumeText.message, attachments: [], quote: nil, auto: true)
        }
        nextTurnContinues = false
    }

    /// His message, already in the transcript, goes to the engine again as a new turn's prompt: no second copy of it.
    private func resend(_ m: Message) {
        Chats.shared.recover(id)
        endAssistantIfOpen()
        openThinking = nil
        compactFailed = false
        wentOnIn = nil
        store.update(id) {
            $0.undelivered = nil
            $0.lastError = nil
            $0.autoResume = nil
            $0.interrupted = nil
        }
        lastError = nil
        notice = nil
        idleNotice = nil
        stretchShown = true
        if !busy { setBusy(true) }
        deliver(m)
    }

    /// Asks the provider to compact the conversation (Compaction.command): its request goes as the app's own quiet
    /// message, «Compacting conversation» shows while it runs, a quiet mark stays where it happened, and the readout
    /// follows the CLI's next figures. The transcript keeps every message: compaction is the CLI's matter. False when
    /// it cannot now (anything runs, no session yet, a provider without one).
    @discardableResult func compact() -> Bool {
        guard let c = chat, !working, c.sessionId != nil,
              !CLIUpdates.shared.isSwapping(c.provider),
              let command = Compaction.command(c.provider) else { return false }
        Chats.shared.recover(id)   // nothing runs in Recently Deleted
        let e = ensureEngine()
        var m = Message(id: UUID(), role: .user, text: command, attachments: [], quote: nil, date: Date())
        m.auto = true
        m.model = Catalog.canonical(c.model); m.provider = c.provider
        // Before the call: an engine that cannot start says so from within it.
        compactTurn = true
        guard e.compact() else { compactTurn = false; return false }
        if compactFailed { compactFailed = false; lastError = nil }
        idleNotice = nil
        compactNext = false
        store.update(id) {
            $0.messages.append(m)
        }
        live.forEach { $0.chatAppendedUser(m) }
        stretchShown = true
        return true
    }

    /// Compact before the next message, chosen or taken back on the line (Compact / Cancel), the phone's same buttons.
    func setCompactNext(_ on: Bool) {
        guard compactNext != on, !on || canCompact else { return }
        compactNext = on
        if !on { compactDeclined = true }
        Diag.log("chat.compactNext", ["chat": id.uuidString, "on": on])
        notifyStatus()
    }

    /// While a turn runs and the internet is down, or the CLI retries a connection that failed: that fact in place of
    /// «Working 0:42», with the CLI's retry when it gave one; nil otherwise.
    private var networkLine: String? {
        let offline = !Reachability.shared.online
        guard offline || retry?.connection == true else { return nil }
        var parts = [offline ? Text.offline : Text.unreachable]
        if let r = retry, r.connection {
            let left = Int(r.next.timeIntervalSinceNow.rounded(.up))
            parts.append(left > 0 ? String(format: Text.retryingIn, left) : Text.retrying)
            if r.max > 0 { parts.append(String(format: Text.attempt, r.attempt, r.max)) }
        }
        return parts.joined(separator: " · ")
    }

    /// When the chat would go on by itself after its limit notice, if that is still ahead.
    private func resumeTime(_ c: Chat) -> Date? {
        guard let e = c.lastError, let at = AutoResume.time(for: e, provider: c.provider, model: Catalog.info(c.model, provider: c.provider).name, limits: UsageLimits.of(c.provider).current, now: c.updated),
              at > Date() else { return nil }
        return at
    }

    /// The switch after a limit notice: a pending resume off, or back on while its time is still ahead.
    func toggleAutoResume() {
        guard let c = chat else { return }
        if c.autoResume == nil { Chats.shared.recover(id) }   // nothing goes on by itself in Recently Deleted
        if c.autoResume != nil {
            // A cut turn's continue turned off leaves «Interrupted» with Continue (no Turn On: its time was launch's).
            store.update(id) { $0.autoResume = nil }
            // Turned off is off: the next fetch of the limits armed it again.
            AutoResume.shared.neverArm(c)
        } else if let at = resumeTime(c) {
            store.update(id) { $0.autoResume = at }
        }
        notifyStatus()
    }

    /// The limit behind the notice has reset: the notice goes from the chat and from every pane showing it.
    func clearResetNotice() {
        guard lastError != nil || chat?.lastError != nil else { return }
        lastError = nil
        compactFailed = false
        store.update(id) { $0.lastError = nil }
        notifyStatus()
    }

    /// The window's subtitle: the exact context the last turn used («48,213 tokens»).
    var tokensLine: String {
        guard let t = contextTokens else { return "" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return String(format: Text.tokens, f.string(from: NSNumber(value: t)) ?? String(t))
    }

    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: commands

    /// `auto`: sent by the app itself (AutoResume), shown quieter; the user's own unsent text in the composer stays. While a
    /// turn runs, the user's message steers it or, with Follow-up behavior at Queue, waits for its end (FollowUp.swift); the
    /// app's own continue never waits. `fromQueue`: a queued message going now; what the user has typed since stays.
    /// `elsewhere`: from the phone or the command line: what is typed and unsent on the Mac stays.
    /// `dictated`: words of it were dictated there (Dictation.moved): their marks go with it.
    /// `device`: the phone or tablet it was written on (Message.device).
    /// `now`: Send Now on a queued message (sendQueuedNow).
    func send(text: String, attachments: [String], quote: String?, auto: Bool = false, fromQueue: Bool = false,
              elsewhere: Bool = false, dictated: Bool = false, device: String? = nil, now: Bool = false) {
        guard let c = chat, !Store.shared.isSession(id) else { return }
        // Where the model takes the user to be: as their last message told it, Ambo's own («/compact», a continue) passed over.
        let newest = c.messages.lastIndex { $0.role == .user && $0.auto != true }
        let before = newest.flatMap { c.messages[$0].device }
        let device = elsewhere && device == nil ? WrittenOn.unsaid : device
        if !auto { continuesItself = false; continueTries = 0 }
        wentOnIn = nil   // the work goes on here: Continue on Codex begins anew
        // Written to, a chat in Recently Deleted is back in the list (his word 2026-12-19: nothing goes on out of sight).
        Chats.shared.recover(id)
        // A compaction is no talk to join: the message goes after it, or its answer was taken for the compaction's.
        if busy, !auto, !fromQueue, FollowUp.current == .queue || compactTurn {
            // Typed right after Stop, while the turn is still ending: the user goes on, so the queue does too.
            if stopAsked { goOnAfterStop = true }
            enqueue(QueuedMessage(id: UUID(), text: text, attachments: attachments, quote: quote, device: device), elsewhere: elsewhere)
            return
        }
        // Compact chosen for this message: the provider compacts first (its quiet «/compact» goes
        // in front) and this message waits in the chat's queue, shown under the running line, going when the
        // compaction ends as a queued message goes (turnOver); after a Stop or a failed compaction it waits there, as
        // any queued message does, for the user's next send or the user's ×.
        if compactNext, !auto, !busy, !fromQueue, compact() {
            enqueue(QueuedMessage(id: UUID(), text: text, attachments: attachments, quote: quote, device: device), elsewhere: elsewhere)
            return
        }
        compactNext = false
        beforeSwitch = nil
        if !auto { answerUntold = false }
        endAssistantIfOpen()
        openThinking = nil
        var m = Message(id: UUID(), role: .user, text: text, attachments: attachments, quote: quote, date: Date())
        if auto { m.auto = true } else if !elsewhere || dictated { m.heard = Dictation.shared.heard(text, in: id, files: attachments) }
        // Ambo's own and the command line's say nothing of where the user is; a command goes to a program, with no note after it.
        let quiet = auto || text.hasPrefix("/")
        m.device = quiet || device == WrittenOn.unsaid ? before : device
        let forgotten = !quiet && (deviceForgotten || c.sessionId == nil || c.messages[(newest ?? 0)...].contains { $0.compacted != nil })
        if !quiet { deviceForgotten = false }
        if let note = WrittenOn.note(m.device, before: before, forgotten: forgotten) { m.heard = [m.heard ?? text, note].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        // A message that starts a turn records the model it went to (ModelLine); a steer joins the running turn's.
        if !busy { m.model = Catalog.canonical(c.model); m.provider = c.provider }
        let first = c.messages.isEmpty && c.title.isEmpty
        compactDeclined = false
        compactFailed = false
        store.update(id) {
            if !busy { $0.undelivered = nil }
            if first {
                $0.title = Chat.autoTitle(text: text, attachments: attachments)
                $0.autoTitle = $0.title
            }
            $0.messages.append(m)
            $0.updated = m.date
            $0.lastError = nil
            // Whatever the user sends goes on from the limit by itself: no resume after it.
            $0.autoResume = nil
            $0.interrupted = nil
            if !auto, !fromQueue, !elsewhere { $0.draft = nil }
        }
        // After a relaunch only the lowered level is known: where it is what the last chosen one comes to on this model, that one stays.
        let last = Catalog.lastEffort, lowered = Catalog.model(c.model, provider: c.provider).map { Catalog.effort(last, for: $0) == c.effort } ?? false
        Catalog.remember(model: c.model, effort: chosenEffort ?? (lowered ? last : c.effort))
        live.forEach { $0.chatAppendedUser(m); $0.chatModelChanged() }
        lastError = nil
        notice = nil
        idleNotice = nil
        stretchShown = true
        if now, busy { goesNow = m.id }
        if !busy { setBusy(true) }
        deliver(m)
        if !auto, !ChatTitler.needsAnswer(user: text) { nameIfDue() }
    }

    /// Stop, the composer's button (and ⌘., the phone's Stop). First the provider's own interrupt, as its terminal's Esc.
    /// A CLI that ignores it (hung) is ended harder by the same button (no separate Restart Session
    /// in the menus): a second Stop on the same turn, or the turn still running `hardStopAfter` after the first, ends the
    /// engine's process (restartSession), and the next message resumes the saved session.
    func stop() {
        // A stopped turn sends no queued message: the queue waits for the user's next send or the user's ×.
        goesNow = nil
        // Between turns only background commands, helpers or a wake-up hold the chat: no maker's interrupt reaches them, they
        // live in the CLI's process and end with it. The next message resumes the session.
        guard busy else { if working { restartSession() }; return }
        if stopAsked, canRestart {
            // Esc held down or a double click is one Stop: the second ends the process with its helpers.
            guard Date().timeIntervalSince(stopAt) > Self.secondStopAfter else { return }
            Diag.log("chat.stop.hard", ["chat": id.uuidString, "why": "second"])
            restartSession()
            return
        }
        stopAsked = true
        stopAt = Date()
        if heldDelivery {
            // No engine has the message yet (an update may hold it for minutes): the turn ends now, as a stopped one.
            // The held messages stay in the chat as unseen ones, so the next message hands them in front of itself
            // (`hand`); marked only undelivered, the next send cleared the mark and they never reached the model.
            heldDelivery = false
            let held = deliveries.map(\.id)
            deliveries = []
            store.update(id, notify: false) {
                $0.undelivered = true
                $0.unseen = ($0.unseen ?? []).filter { !held.contains($0) } + held
            }
            endTurn()
            setBusy(false)
            clearTurnMark()
            turnOver()
            return
        }
        engine?.interrupt()
        let turn = turnSince
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hardStopAfter) { [weak self] in
            guard let self, self.busy, self.stopAsked, self.turnSince == turn, self.canRestart else { return }
            Diag.log("chat.stop.hard", ["chat": self.id.uuidString, "why": "timeout"])
            self.restartSession()
        }
    }

    /// How long a stopped turn may take to end on its own before Stop ends the process. The CLIs end an interrupted turn
    /// in well under a second (Claude Code's Esc, ACP's session/cancel, Codex's turn/interrupt; a running tool is killed
    /// with it), so 9 s is a hang, not a slow stop (5 s felt too short).
    static let hardStopAfter: TimeInterval = 9
    static let secondStopAfter: TimeInterval = 1
    private var stopAt = Date.distantPast

    // MARK: the queue (Follow-up behavior: Queue)

    var queued: [QueuedMessage] { chat?.queued ?? [] }
    private func enqueue(_ q: QueuedMessage, elsewhere: Bool) {
        store.update(id) {
            $0.queued = ($0.queued ?? []) + [q]
            if !elsewhere { $0.draft = nil }
        }
        live.forEach { $0.chatQueueChanged() }
    }

    /// Takes a queued message off: its × (nil back), or a click that puts it back in the composer (the message back).
    @discardableResult func unqueue(_ qid: UUID) -> QueuedMessage? {
        guard let q = queued.first(where: { $0.id == qid }) else { return nil }
        store.update(id) {
            $0.queued?.removeAll { $0.id == qid }
            if $0.queued?.isEmpty == true { $0.queued = nil }
        }
        live.forEach { $0.chatQueueChanged() }
        return q
    }

    /// Puts a queued message back where its × took it from (Edit ▸ Undo).
    func requeue(_ q: QueuedMessage, at i: Int) {
        guard chat != nil, !queued.contains(where: { $0.id == q.id }) else { return }
        store.update(id) {
            var all = $0.queued ?? []
            all.insert(q, at: min(max(0, i), all.count))
            $0.queued = all
        }
        live.forEach { $0.chatQueueChanged() }
    }

    func clearQueue() {
        guard !queued.isEmpty else { return }
        store.update(id) { $0.queued = nil }
        live.forEach { $0.chatQueueChanged() }
    }

    /// The turn ended as it should: the oldest queued message goes as the next turn. On the next pass of the main queue,
    /// so the engine has closed its turn before a new message reaches it.
    private func sendNextQueued() {
        guard !queued.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.busy, let q = self.queued.first else { return }
                self.unqueue(q.id)
                self.send(text: q.text, attachments: q.attachments, quote: q.quote, fromQueue: true, device: q.device)
            }
        }
    }

    /// Another provider's model may be chosen: only in a chat with nothing sent yet. A session belongs to the provider it began
    /// with (his word 2026-12-19; until then a chat moved between them, the conversation handed over).
    var canSwitchProvider: Bool { chat.map(\.messages.isEmpty) ?? false }

    /// Send Now on a queued message, as each maker has it (Engine.sendNow); with no turn running, a turn of its own. Not over a
    /// compaction, which is no talk to join: the queue goes on right after it.
    func sendQueuedNow(_ qid: UUID) {
        guard canSendNow, let q = unqueue(qid) else { return }
        send(text: q.text, attachments: q.attachments, quote: q.quote, fromQueue: true, device: q.device, now: true)
    }
    var canSendNow: Bool { !compactTurn }
    /// The session was opened anew without the notes of the old one (WrittenOn).
    private var deviceForgotten = false
    /// Sent so over a running turn and not yet read by the model. Claude Code may end that turn for it: the queue does not go on then,
    /// or its next message came between the two.
    private var goesNow: UUID?

    /// Another model: within the provider the engine switches in place; another provider's only in an empty chat. False when the
    /// model was not taken.
    @discardableResult func setModel(_ modelID: String, effort wanted: String? = nil) -> Bool {
        guard let c = chat, let m = Catalog.model(modelID) else { return false }
        // The level he chose, not what the model between made of it: a look at one without levels, or with fewer, left the chat
        // and every new one lower for good.
        let chosen = wanted ?? chosenEffort ?? (c.effort.isEmpty ? Catalog.lastEffort : c.effort)
        let effort = Catalog.effort(chosen, for: m)
        chosenEffort = effort == chosen ? nil : chosen
        if m.provider != c.provider {
            guard canSwitchProvider else { return false }
            engine?.shutdown()
            engine = nil
            store.update(id) { $0.provider = m.provider; $0.model = m.id; $0.effort = effort }
            notifyStatus()
        } else {
            if engine?.hasProcess == true { beforeSwitch = (c.model, c.effort) }
            store.update(id) { $0.model = m.id; $0.effort = effort }
            engine?.update(model: m.engineID, effort: effort)
        }
        Catalog.remember(model: m.id, effort: chosen)
        live.forEach { $0.chatModelChanged() }
        return true
    }

    /// The effort he chose, while the chat's model has a lower one in its place.
    private var chosenEffort: String?

    /// The model and effort the living session had before the picker's last change: a refused switch (`switchRefused`,
    /// it comes within the moment) puts them back. Forgotten at the next message, which goes to what the session then has.
    private var beforeSwitch: (model: String, effort: String)?

    /// The context window an engine last reported for a model (kept across launches, `contextWindows` in the app's
    /// defaults), else Handover.defaultWindow.
    static func contextWindow(_ model: String) -> Int {
        (UserDefaults.standard.dictionary(forKey: Self.windowsKey)?[Catalog.canonical(model)] as? Int) ?? Handover.defaultWindow
    }
    // nosemgrep (the name of a settings key, not a secret)
    static let windowsKey = "contextWindows"

    func setEffort(_ e: String) {
        guard let c = chat else { return }
        guard let m = Catalog.model(c.model, provider: c.provider) else { live.forEach { $0.chatModelChanged() }; return }   // the pop-up goes back to what stands
        let effort = Catalog.effort(e, for: m)
        chosenEffort = nil
        if engine?.hasProcess == true { beforeSwitch = (c.model, c.effort) }
        store.update(id) { $0.effort = effort }
        engine?.update(model: m.engineID, effort: effort)
        Catalog.remember(model: m.id, effort: effort)
        live.forEach { $0.chatModelChanged() }
    }

    /// Its observers go with it: block observers stay registered until removed, and every chat ever opened left three
    isolated deinit {
        for t in [reachabilityToken, activeToken, titleToken].compactMap({ $0 }) { NotificationCenter.default.removeObserver(t) }
    }

    func shutdown() {
        engine?.shutdown()
        engine = nil
        backgroundTasks = []
        setWakeup(nil)
        settling?.cancel()
        settling = nil
        ticker?.invalidate()
        ticker = nil
        idleShutdown?.cancel()
        endAssistantIfOpen()
        if busy { endTurn(); busy = false }
        resetStretch()
        // Not through workChanged, which clears the turn's mark that a quit keeps: a chat deleted and recovered began its
        // next stretch with the old start and its helpers.
        stretchStart = nil
    }

    /// Into Recently Deleted: the process and everything waiting on it end. The controller stays the chat's one: a window or a phone
    /// may still show it, and a message from there must not meet a second.
    func sleep() {
        for step in openTools.keys { handle(.toolFinished(id: step, failed: true, output: nil)) }
        shutdown()
        heldDelivery = false
        stopAsked = false
        goOnAfterStop = false
        compacting = false
        compactNext = false
        compactTurn = false
        retry = nil
    }

    /// The hard stop (reached through Stop, not a menu item of its own, and
    /// `ambo-cli restart` for the agents): for a CLI that ignores Stop's interrupt. The engine's process group ends
    /// as quitting and deleting end it (Engine.shutdown: SIGTERM, then SIGKILL after 2 s), the running turn ends as a
    /// stopped one (its mark goes: the user restarted it by hand, so it does not continue by itself), and the next message
    /// starts the engine again with its provider's resume of the saved session. Its background tasks end with the
    /// process (the caller asks first when any run: `restartQuestion`). False when the chat has no process of its own.
    @discardableResult func restartSession() -> Bool {
        guard canRestart else { return false }
        Diag.log("chat.restart", ["chat": id.uuidString, "busy": busy, "tasks": backgroundTasks.count])
        if busy { stopAsked = true }
        let wasBusy = busy
        answerUntold = false   // stopped by hand
        // The steps still open end as failed, as the engine says it (its own words for them come after it is let go).
        for step in openTools.keys { handle(.toolFinished(id: step, failed: true, output: nil)) }
        engine?.shutdown()
        engine = nil
        backgroundTasks = []
        setWakeup(nil)
        settling?.cancel()
        settling = nil
        compacting = false
        retry = nil
        if wasBusy {
            endTurn()
            setBusy(false)
            clearTurnMark()
            turnOver()
        } else {
            workChanged()
        }
        return true
    }

    /// Restart Session applies: a process of the chat's own engine lives (not a run Ambo only follows).
    var canRestart: Bool {
        guard chat != nil, let e = engine else { return false }
        return e.hasProcess
    }

    // MARK: engine

    /// An engine is attached (a run).
    var hasEngine: Bool { engine != nil }

    /// Hands a message to the engine at once, or, in the seconds when an update replaces the provider's CLI on disk
    /// (CLIUpdates.swift), right after: the chat shows as working meanwhile, and Stop drops the message as it would a turn.
    private func deliver(_ m: Message) {
        let provider = chat?.provider ?? .claude
        guard CLIUpdates.shared.isSwapping(provider) else { return hand(m) }
        if !heldDelivery { deliveries = [] }
        deliveries.append(m)
        guard !heldDelivery else { return }
        heldDelivery = true
        let turn = turnSince
        CLIUpdates.shared.whenReady(provider) { [weak self] in
            guard let self, self.chat != nil, self.busy, self.heldDelivery, self.turnSince == turn else { return }
            self.heldDelivery = false
            let waiting = self.deliveries
            self.deliveries = []
            waiting.forEach { self.hand($0) }
        }
    }

    /// Asked while the chat worked: its engine goes when it comes to rest, or a changed setting never reached it.
    private var endWhenIdle = false
    /// Ends the engine of a chat at rest (its CLI was updated): the next message starts the new version with the saved session.
    func endIdleEngine() {
        guard engine != nil else { return }
        guard !working else { endWhenIdle = true; return }
        endWhenIdle = false
        idleShutdown?.cancel()
        idleShutdown = nil
        engine?.shutdown()
        engine = nil
    }

    /// Everything said before the message this turn began with, for a session found gone (EngineConfig.conversation); nil when
    /// there was nothing.
    private var conversationBeforeTurn: String? {
        guard let c = chat else { return nil }
        let from = min(turnFrom, c.messages.count)
        guard let asked = c.messages[..<from].lastIndex(where: { $0.role == .user }), asked > 0 else { return nil }
        return Handover.block(Array(c.messages[..<asked]), missed: false, window: Self.contextWindow(c.model),
                              name: { Catalog.model($0)?.name ?? $0 })
    }

    /// Gives a message to the engine. The messages no process has read (Chat.unseen: the last one ended first, or a Stop
    /// came before its CLI had them) go in front: the model saw nothing of them, though they stand in the chat. Those
    /// handed to the living process and not yet taken are not sent twice. A «/» command goes alone.
    private func hand(_ m: Message) {
        let e = ensureEngine()
        var ids = [m.id], text = m.heard ?? m.text, attachments = m.attachments, quote = m.quote
        if !e.hasProcess { handed = [] }
        let inFlight = Set(handed.flatMap { $0 })
        let waiting = (chat?.unseen ?? []).filter { $0 != m.id && !inFlight.contains($0) }
        let missed = waiting.isEmpty ? [] : chat?.messages.filter { waiting.contains($0.id) } ?? []
        if !missed.isEmpty, !m.text.hasPrefix("/") {
            Diag.log("chat.unseen", ["chat": id.uuidString, "messages": missed.count])
            ids = missed.map(\.id) + ids
            text = (missed + [m]).map { PromptText.compose(text: $0.heard ?? $0.text, attachments: $0.attachments, quote: $0.quote) }
                .joined(separator: "\n\n")
            attachments = []
            quote = nil
        }
        // A chat begun with another provider's messages: its new session has none of them until this one brings them.
        if let c = chat, c.handover == true, c.sessionId == nil, let block = conversationBeforeTurn {
            text = HandoverText.prefixed(PromptText.compose(text: text, attachments: attachments, quote: quote), with: block)
            attachments = []
            quote = nil
        }
        handedThisTurn.append(ids)
        if e.acknowledges {
            handed.append(ids)
            store.update(id, save: .soon, notify: false) { $0.unseen = ($0.unseen ?? []).filter { $0 != m.id } + [m.id] }
        } else {
            // No word comes back from this engine when the model reads them: handed is as far as they can be followed.
            // The message itself too: a held one sent again alone (Try Again) stayed unseen and went once more in front
            // of the next message.
            let sent = Set(ids)
            store.update(id, save: .soon, notify: false) {
                let left = ($0.unseen ?? []).filter { !sent.contains($0) }
                $0.unseen = left.isEmpty ? nil : left
            }
        }
        if goesNow == m.id {
            e.sendNow(text: text, attachments: attachments, quote: quote)
            if !e.acknowledges { goesNow = nil }
        } else { e.send(text: text, attachments: attachments, quote: quote) }
    }
    /// The user's messages shown «Not Delivered» under them (TranscriptView, the phone's pill): those the agent has not had
    /// (Chat.unseen) once nothing runs that could still take them. Not while a turn runs, nor those handed to a living
    /// process that has not said it read them: a message on its way is not marked for a moment. The next message carries
    /// them (`hand`), and its turn takes the mark away.
    var notDelivered: Set<UUID> {
        guard !busy, let unseen = chat?.unseen, !unseen.isEmpty else { return [] }
        let onTheirWay = engine?.hasProcess == true ? Set(handed.flatMap { $0 }) : []
        return Set(unseen).subtracting(onTheirWay)
    }
    /// The messages of each send to the living process, oldest first, until it says the model has them.
    private var handed: [[UUID]] = []

    private func ensureEngine() -> Engine {
        if let engine { return engine }
        endWhenIdle = false
        let c = chat
        let folder = c?.runFolder ?? WorkingFolder.current
        if c != nil, c?.folder == nil { Store.shared.update(id, notify: false) { $0.folder = folder } }
        let e = makeEngine(EngineConfig(provider: c?.provider ?? .claude, model: Catalog.engineID(c?.model ?? Catalog.defaultModel),
                                        effort: c?.effort ?? Catalog.defaultEffort,
                                        cwd: folder, resumeSessionId: c?.sessionId,
                                        conversation: { [weak self] in self?.conversationBeforeTurn },
                                        title: { [weak self] in self?.chat?.title ?? "" }))
        e.onEvent = { [weak self] event in self?.handle(event) }
        engine = e
        return e
    }

    private func handle(_ event: EngineEvent) {
        guard chat != nil else { return }
        let unreached = retry?.connection == true || !Reachability.shared.online   // read before the error takes it off
        switch event {
        case .retrying, .taken, .session, .background, .wakeup, .context, .compactPoint, .title, .compacting, .commands: break
        default: if retry != nil { retry = nil; notifyStatus() }   // the turn moved on: the request went through
        }
        switch event {
        case .retrying(let r):
            retry = r
            notifyStatus()
        case .session(let sid):
            // A fresh session in place of the saved one (another folder, the old one gone): the old one's files go when
            // the chat goes for good, as the current one's do.
            if let c = chat, let old = c.sessionId, !old.isEmpty, old != sid {
                SessionFiles.replaced(provider: c.provider, session: old, chat: id)
            }
            store.update(id, notify: false) { $0.sessionId = sid; $0.handover = nil }
            // A new chat's turn starts before its session has an id, and the helpers' folder is named by that id: looked
            // for now, not at the status line's next change of word (one self-test run in about ten listed
            // no helper for a whole turn whose word never changed).
            Helpers.shared.sessionChanged(id)
        case .busy(let b):
            let ended = !b && busy
            if !b { endTurn() }
            setBusy(b)
            // The turn ended as turns end (an answer, Stop, an error, a limit): its mark goes with the last of the chat's
            // work (Interrupted.swift, `turnEndedMark`). Not in shutdown(), which quitting runs: work cut by the quit
            // keeps its mark and goes on after the next launch.
            if ended { turnEndedMark(); turnOver() }
        case .assistantText(let delta):
            guard !delta.isEmpty else { return }
            openThinking = nil
            setPiece(.writing)
            if openAssistant == nil {
                let soFar = (held ?? "") + delta
                let start = String(soFar.drop { $0.isWhitespace || $0.isNewline })
                if Message.quietReply.hasPrefix(start) || Message.isQuiet(soFar) {
                    held = soFar
                    return
                }
                held = nil
                openAssistantPiece(soFar)
                return
            }
            store.update(id, save: .soon) { c in
                if let i = c.messages.indices.last, c.messages[i].id == openAssistant { c.messages[i].text += delta }
            }
            live.forEach { $0.chatAppendedAssistant(delta) }
        case .thinking(let delta):
            guard !delta.isEmpty else { return }
            endAssistantIfOpen()
            setPiece(.thinking)
            if let open = openThinking, let m = updateMessage(open, { $0.text += delta }) {
                live.forEach { $0.chatUpdatedWork(m) }
            } else {
                let m = Message(id: UUID(), role: .assistant, text: delta, attachments: [], quote: nil, date: Date(),
                                kind: .thinking)
                openThinking = m.id
                stretchShown = true
                store.update(id, save: .soon) { $0.messages.append(m) }
                live.forEach { $0.chatAppendedWork(m) }
            }
        case .narration(let text):
            // The model's words to the user streamed as thinking (ClaudeEngine): they leave the thinking piece and stand
            // as prose of their own, never folded into the run of work.
            if let open = openThinking, let current = chat?.messages.last(where: { $0.id == open })?.text, current.hasSuffix(text) {
                let rest = String(current.dropLast(text.count))
                if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.update(id, save: .soon) { $0.messages.removeAll { $0.id == open } }
                    live.forEach { $0.chatRemovedWork(open) }
                } else if let m = updateMessage(open, { $0.text = rest }) {
                    live.forEach { $0.chatUpdatedWork(m) }
                }
            }
            openThinking = nil
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return }
            endAssistantIfOpen()
            handle(.assistantText(words))
            endAssistantIfOpen()
        case .toolStarted(let step):
            endAssistantIfOpen()
            openThinking = nil
            let m = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: Date(),
                            kind: .tool, tool: step)
            stretchShown = true
            store.update(id, save: .soon) { $0.messages.append(m) }
            live.forEach { $0.chatAppendedWork(m) }
            // What runs, as the official clients name it under their status (Codex: «Working» over the command; Claude
            // Code: «Running <description>»): the step's object, the command or the file, or its verb when it has none.
            openTools[step.id] = step.detail.isEmpty ? step.verb : step.detail
            lastTool = step.id
            statusMoved()
        case .toolFinished(let toolID, let failed, let output):
            guard let mid = chat?.messages.last(where: { $0.tool?.id == toolID })?.id,
                  let m = updateMessage(mid, { $0.tool?.failed = failed; $0.tool?.output = output }) else { return }
            live.forEach { $0.chatUpdatedWork(m) }
            if openTools.removeValue(forKey: toolID) != nil {
                // The call is back: until the next piece streams the model works on its result.
                if openTools.isEmpty { piece = nil }
                statusMoved()
            }
        case .background(let tasks):
            // The turn itself ended at its result (`busy(false)`); the chat waits until the last task ends (a «Working 26:26» with nothing to say why is worse). The tasks keep the engine alive too: the
            // idle shutdown waits for them.
            let ended = !backgroundTasks.isEmpty && tasks.isEmpty
            backgroundTasks = tasks
            if ended, !busy { settle() }
            workChanged()
        case .wakeup(let at):
            let off = at == nil && wakeup != nil
            setWakeup(at)
            // Called off with nothing else to wait for: as after the last task, a turn may follow at once.
            if off, !busy, backgroundTasks.isEmpty { settle() }
            workChanged()
        case .assistantBreak:
            endAssistantIfOpen()
        case .context(let used, let window):
            guard window > 0 else { return }
            let p = min(100, Int((Double(used) * 100 / Double(window)).rounded()))
            contextPercent = p
            contextTokens = used
            if let model = chat?.model, Self.contextWindow(model) != window {
                var all = UserDefaults.standard.dictionary(forKey: Self.windowsKey) ?? [:]
                all[Catalog.canonical(model)] = window
                // nosemgrep (a setting of the app, not sensitive data)
                UserDefaults.standard.set(all, forKey: Self.windowsKey)
            }
            if chat?.contextPercent != p || chat?.contextTokens != used {
                store.update(id, save: .soon, notify: false) { $0.contextPercent = p; $0.contextTokens = used }
            }
            notifyStatus()
        case .compactPoint(let n):
            guard chat?.compactPoint != n else { return }
            store.update(id, save: .soon, notify: false) { $0.compactPoint = n }
            notifyStatus()
        case .compacting(let on):
            guard compacting != on else { return }
            compacting = on
            notifyStatus()
        case .compacted(let before):
            compacting = false
            endAssistantIfOpen()
            openThinking = nil
            var mark = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: Date())
            mark.compacted = before ?? 0
            // The figures before it are history; the readout shows the CLI's next ones.
            contextPercent = nil
            contextTokens = nil
            store.update(id, save: .soon) {
                $0.messages.append(mark)
                $0.contextPercent = nil
                $0.contextTokens = nil
            }
            live.forEach { $0.chatAppendedMark(mark) }
            notifyStatus()
        case .commands(let list, let terminal):
            // The session's own «/» list, kept for its folder (and as the provider's latest) for every chat's menu.
            guard let c = chat else { return }
            SlashCatalog.shared.set(c.provider, folder: c.runFolder, entries: list, terminal: terminal)
        case .commandOutput(let text):
            // What «/usage» or «/context» printed: the CLI's answer, not the model's, kept in the chat as a quiet
            // assistant message (auto), as the terminal prints it under the command.
            endAssistantIfOpen()
            openThinking = nil
            var m = Message(id: UUID(), role: .assistant, text: text, attachments: [], quote: nil, date: Date())
            m.auto = true
            store.update(id, save: .soon) { $0.messages.append(m) }
            live.forEach { $0.chatAppendedMark(m) }
        case .title(_):
            // Native provider titles are ignored: ChatTitler owns every chat's title so all
            // providers keep the same short format (1-2 words, at most ChatTitler.maxLength characters, the user's language).
            break
        case .taken(let all):
            let read = Set(all ? handed.flatMap { $0 } : handed.first ?? [])
            handed = all ? [] : Array(handed.dropFirst())
            guard !read.isEmpty else { break }
            if let g = goesNow, read.contains(g) { goesNow = nil }
            store.update(id, save: .soon, notify: false) {
                let left = ($0.unseen ?? []).filter { !read.contains($0) }
                $0.unseen = left.isEmpty ? nil : left
            }
            // Read after its turn ended (Claude says so when it comes to rest): no mark stays on it.
            if !busy { notifyStatus() }
        case .reopened(let why):
            deviceForgotten = true
            Diag.log("session.reopened", ["chat": id.uuidString, "why": why])
            // He is told on the line, as a notice: the agent's memory of the chat is now the conversation handed over,
            // shortened when long, not its saved session.
            handle(.notice(Text.sessionReopened))
        case .switchRefused:
            guard let was = beforeSwitch else { break }
            beforeSwitch = nil
            store.update(id) { $0.model = was.model; $0.effort = was.effort }
            live.forEach { $0.chatModelChanged() }
        case .notStarted(let raw):
            // Nothing of this turn reached the provider: Try Again sends the message itself. A compaction's own «/compact»
            // is no message of his: marked undelivered, Try Again sent his last message again, one already answered.
            notStartedThisTurn = true
            if !compactTurn { store.update(id, notify: false) { $0.undelivered = true } }
            handle(.error(raw))
        case .dropped(let n):
            // Stopped before its CLI had them: they stay in the chat as unseen and go in front of the next message.
            let ids = handedThisTurn.suffix(n).flatMap { $0 }
            handedThisTurn.removeLast(min(n, handedThisTurn.count))
            guard !ids.isEmpty else { break }
            Diag.log("chat.dropped", ["chat": id.uuidString, "messages": ids.count])
            store.update(id, save: .soon, notify: false) { $0.unseen = ($0.unseen ?? []).filter { !ids.contains($0) } + ids }
            // Said after the turn ended: the mark shows now, not at the next change of the line.
            if !busy { notifyStatus() }
        case .notice(let raw):
            // Something beside the turn went wrong (a model switch refused, an interrupt not taken): said on the line,
            // while the turn goes on as it was; no failed turn, no unread mark, no Try Again.
            Diag.log("turn.notice", ["chat": id.uuidString, "text": raw])
            notice = raw
            notifyStatus()
        case .error(let raw):
            let e = Accounts.withSignInHint(raw)
            Diag.log("turn.error", ["chat": id.uuidString, "text": e])
            lastError = e
            notice = nil
            if busy { errorThisTurn = true }
            AutoResume.shared.failed(id)
            if compactTurn {
                // On the line for now, and not in the chat's file: read after a relaunch, it was taken for a failed turn. A limit it met
                // asks for no continue, now or from the limits fetched after it (AutoResume.armFromLimits).
                compactFailed = true
                if let c = chat {
                    AutoResume.shared.neverArm(c)
                    // The notice of a limit is the chat's all the same: it goes at the reset, and Turn On stands by it.
                    if AutoResume.isLimit(e, provider: c.provider) { store.update(id, save: .soon, notify: false) { $0.lastError = e } }
                }
                notifyStatus()
                return
            }
            var resume = !AutoResume.on ? nil : AutoResume.time(for: e, provider: chat?.provider ?? .claude,
                                                                          model: chat.map { Catalog.info($0.model, provider: $0.provider).name }, limits: UsageLimits.of(chat?.provider ?? .claude).current)
            if resume == nil, AutoResume.on, continuesItself, !stopAsked, chat?.autoResume == nil, continueTries < AutoResume.again.count, unreached || AutoResume.isConnection(e) {
                resume = Date().addingTimeInterval(AutoResume.again[continueTries])
                continueTries += 1
            }
            let again = resume
            store.update(id, save: .soon, notify: again != nil) {
                $0.lastError = e
                if let again { $0.autoResume = again }
            }
            notifyStatus()
        }
    }

    /// Changes one message of the chat in place; the changed message, or nil when it is gone.
    private func updateMessage(_ mid: UUID, _ change: (inout Message) -> Void) -> Message? {
        var result: Message?
        store.update(id, save: .soon, notify: false) { c in
            guard let i = c.messages.lastIndex(where: { $0.id == mid }) else { return }
            change(&c.messages[i])
            result = c.messages[i]
        }
        return result
    }

    /// The turn is over: the open prose closes and the panes close the turn; with no background task left the whole
    /// stretch's length goes on its last message («Worked for»), else that waits for the last task (`finishWork`).
    private func endTurn() {
        endAssistantIfOpen()
        openThinking = nil
        piece = nil
        openTools = [:]
        lastTool = nil
        // A compaction is no talk: the chat keeps its place and time in the list.
        store.update(id) { if !compactTurn { $0.updated = Date() } }
        if backgroundTasks.isEmpty, wakeup == nil {
            finishWork()
        } else {
            live.forEach { $0.chatEndedTurn(worked: nil) }
        }
        if let p = chat?.provider { UsageLimits.of(p).refreshAfterTurn() }
    }

    /// The engine said the turn is over (not a shutdown): the chat turns unread if the user did not see it end.
    private func turnOver() {
        guard let c = chat else { return }
        let from = min(turnFrom, c.messages.count)
        // A compaction is no answer: failed at night by itself, it marked the chat unread.
        let said = !compactTurn && (errorThisTurn || c.messages[from...].contains { m in
            m.role == .assistant && !m.isQuietReply
                && (m.kind != nil || !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !m.attachments.isEmpty)
        })
        // The queue goes on only after a turn that ended as it should: not one the user stopped, not one that ended in an
        // error (a usage limit would only fail it again; the automatic continue or the user's message goes first).
        // A compaction that failed («Not enough messages to compact.») is no reason to hold the message it was chosen for.
        let compactionFailed = compactTurn && errorThisTurn && c.undelivered != true
            && !(lastError.map { AutoResume.isLimit($0, provider: c.provider) } ?? false)
        compactTurn = false
        let goesOn = (!stopAsked || goOnAfterStop) && (!errorThisTurn || compactionFailed) && !queued.isEmpty && goesNow == nil
        // Unread means «your turn»: not while a command, a helper, a wake-up or a queued message keeps the chat at work
        // (his word 2026-12-20: the dot stood on chats that were only waiting). An error is told at once.
        if said {
            if errorThisTurn || (!goesOn && goesNow == nil && backgroundTasks.isEmpty && wakeup == nil && settling == nil) { tellDone() } else { answerUntold = true }
        }
        nameIfDue()
        if goesOn { sendNextQueued() }
        stopAsked = false
        goOnAfterStop = false
        continuesItself = false
        if !errorThisTurn { continueTries = 0 }
        // Never started: the next try makes its engine anew, in the folder the chat has then.
        if c.undelivered == true || notStartedThisTurn { engine?.shutdown(); engine = nil }
    }

    /// Nothing of the chat runs any more: «Worked for» the turns' time over the whole stretch, the waits for background
    /// tasks and wake-ups between them left out.
    /// A stretch stopped or failed before any answer still records its length, on the user's message: nothing draws it there
    /// (only an answer's is drawn), but it marks where the stretch ended, so the next answer's time counts from the
    /// message that began its own (without it the time walked back to the stopped turn's message).
    private func finishWork() {
        var worked: Double?
        if workedSoFar > 0, stretchShown, let last = chat?.messages.last {
            let w = workedSoFar
            worked = w
            _ = updateMessage(last.id) { $0.worked = w }
            store.update(id) { _ in }
        }
        resetStretch()
        live.forEach { $0.chatEndedTurn(worked: worked) }
        scheduleIdleCompaction()
    }

    /// The idle compaction (Compaction.IdleMode.expire): once nothing of the chat runs, `/compact` is due when Claude
    /// Code would send it, about 54 minutes after the last turn and still inside the one-hour cache. Checked again
    /// when it is due: still idle, nothing queued, the context still over Claude Code's bound.
    private var idleCompactWork: DispatchWorkItem?
    /// A test copy's shorter wait (AMBO_IDLE_COMPACT_AFTER seconds).
    private static let idleCompactAfterOverride = TestBuild.env("AMBO_IDLE_COMPACT_AFTER").flatMap(TimeInterval.init)
    func scheduleIdleCompaction() {
        idleCompactWork?.cancel()
        idleCompactWork = nil
        guard Compaction.IdleMode.current == .expire, let c = chat,
              let base = Compaction.idleCompactAfter(c.provider) else { return }
        guard idleCompactTried != c.updated else { return }
        let after = Self.idleCompactAfterOverride ?? base
        let wait = c.updated.addingTimeInterval(after).timeIntervalSince(Self.now())
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.idleCompactDue() } }
        idleCompactWork = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, wait), execute: work)   // the wall's clock: the cache ages while the Mac sleeps
    }

    private func idleCompactDue() {
        idleCompactWork = nil
        guard Compaction.IdleMode.current == .expire, let c = chat, !c.isDeleted, canCompact, queued.isEmpty,
              let tokens = contextTokens, tokens >= Compaction.idleCompactMinTokens,
              let life = Compaction.cacheLifetime(c.provider), Self.now().timeIntervalSince(c.updated) < life,
              idleCompactTried != c.updated else { return }
        Diag.log("chat.idleCompact", ["chat": id.uuidString, "tokens": tokens])
        idleCompactTried = c.updated
        guard !compact() else { return }
        // Not begun (its CLI being replaced, the engine not ready): this stretch has not had its try. Asked again in a
        // minute while the cache lasts, as idleCompactDue checks again.
        idleCompactTried = nil
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.idleCompactDue() } }
        idleCompactWork = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + 60, execute: work)
    }

    private func resetStretch() {
        stretchShown = false
        workedBefore = 0
        turnSince = nil
        waitingSince = nil
    }

    /// A piece of the turn began streaming: the status follows when its word changes.
    private func setPiece(_ p: Piece) {
        guard piece != p else { return }
        piece = p
        statusMoved()
    }

    /// The status may have changed inside the turn: every pane now, the sidebar only when the word did.
    private func statusMoved() {
        notifyStatus()
        postIfWordChanged()
    }

    private func postIfWordChanged() {
        let word = status?.word
        guard word != postedWord else { return }
        postedWord = word
        postStatusChanged()
    }

    /// The wake-up the model set, or none; it goes when the turn it starts begins, when the process ends, or, not
    /// having started, `wakeupGrace` after its time.
    private func setWakeup(_ at: Date?) {
        wakeupExpiry?.cancel()
        wakeupExpiry = nil
        wakeup = at
        guard let at else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wakeup == at else { return }
                // A turn runs at the expiry (one of his, not the one the wake-up starts): looked at again a grace later,
                // or a wake-up the CLI dropped held the chat as waiting until his next message.
                guard !self.busy else { self.setWakeup(at); return }
                self.wakeup = nil
                if self.backgroundTasks.isEmpty, self.settling == nil { self.finishWork(); if self.answerUntold { self.tellDone() } }
                self.workChanged()
            }
        }
        wakeupExpiry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at.timeIntervalSinceNow) + Self.wakeupGrace, execute: w)
    }

    private var naming = false

    /// The chat answered while something of it still ran; told (Unread) when the last of that ends.
    private var answerUntold = false
    private func tellDone() {
        answerUntold = false
        Unread.shared.turnEnded(id)
    }

    /// Has the chat's title written when it is due (ChatTitler.at), while the one it has is the app's own: at a message that says
    /// something, else once the answer is there. A failed request is asked again at the next message or turn's end.
    private func nameIfDue() {
        guard !naming, let c = chat, c.autoTitle == nil || c.autoTitle == c.title else { return }
        let said = c.messages.filter { $0.role == .user && $0.auto != true }
        guard let first = said.first, ChatTitler.due(messages: said.count, times: c.titlesWritten ?? 0) else { return }
        func words(_ m: Message) -> String { m.text.isEmpty ? Chat.autoTitle(text: "", attachments: m.attachments) : m.text }
        let answer = c.messages.last { $0.role == .assistant && $0.kind == nil && !$0.isQuietReply && !$0.text.isEmpty }?.text
        let recent = said.dropFirst().suffix(6).map(words)
        let id = self.id, before = c.title
        naming = true
        ChatTitler.make(provider: c.provider, user: words(first), assistant: answer, taken: ChatTitler.taken(except: id),
                        // Not the name the first message gave: a model shown it as the current title kept it.
                        current: before == Chat.autoTitle(text: first.text, attachments: first.attachments) ? nil : before, recent: recent) { [weak self] named in
            self?.naming = false
            guard let named, let now = Store.shared.chat(id), now.title == before else { return }
            Store.shared.update(id) {
                if case .title(let title) = named {
                    $0.title = title
                    $0.autoTitle = title
                }
                // The message it was written at, so a chat that grew meanwhile does not spend the rest at once.
                $0.titlesWritten = ChatTitler.at.filter { $0 <= said.count }.count
            }
        }
    }

    /// A new prose piece with its first text.
    private func openAssistantPiece(_ text: String) {
        stretchShown = true
        let m = Message(id: UUID(), role: .assistant, text: "", attachments: [], quote: nil, date: Date())
        openAssistant = m.id
        store.update(id, save: .soon) { $0.messages.append(m) }
        live.forEach { $0.chatBeganAssistant(m) }
        store.update(id, save: .soon) { c in
            if let i = c.messages.indices.last, c.messages[i].id == m.id { c.messages[i].text += text }
        }
        live.forEach { $0.chatAppendedAssistant(text) }
    }

    /// The piece ends while its start is held: «No response requested.» goes; anything shorter that only looked like
    /// its start («No») is shown after all.
    private func settleHeld() {
        guard let h = held else { return }
        held = nil
        if !Message.isQuiet(h), !h.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { openAssistantPiece(h) }
    }

    private func endAssistantIfOpen() {
        settleHeld()
        guard openAssistant != nil else { return }
        openAssistant = nil
        store.update(id) { _ in }
        live.forEach { $0.chatEndedAssistant() }
    }

    /// A turn starts: its chat's file says so at once (Chat.turn), so a crash a second later still leaves the mark.
    private func markTurn() {
        guard chat != nil else { return }
        let mark = TurnMark(started: Date(), continued: nextTurnContinues ? true : nil)
        store.update(id, notify: false) {
            $0.turn = mark
            $0.interrupted = nil
        }
    }

    private func clearTurnMark() {
        guard chat?.turn != nil else { return }
        store.update(id, notify: false) { $0.turn = nil }
    }

    /// A turn ended in an ordinary way. With nothing of the chat left running the mark goes. While its background
    /// tasks, helpers or a wake-up still run, the stretch of work is not over and the mark stays until it is
    /// (`workChanged`): they die with Ambo too, and a chat that waited for them is told to go on after the next launch,
    /// or an orchestrator waiting for its helpers would sit for ever over helpers that no longer exist.
    /// Only the «this turn is a continue» part goes: the loop guard is about a turn that ends Ambo, and
    /// this one ended well.
    private func turnEndedMark() {
        guard let m = chat?.turn else { return }
        if !working { clearTurnMark() }
        else if m.continued == true { store.update(id, notify: false) { $0.turn?.continued = nil } }
    }

    private func setBusy(_ b: Bool) {
        if b, !busy {
            markTurn()
            turnFrom = chat?.messages.count ?? 0
            errorThisTurn = false
            notStartedThisTurn = false
            handedThisTurn = []
            stopAsked = false
            turnSince = Date()
            waitingSince = nil
            piece = nil
            // The turn the wake-up starts (the CLI begins it by itself at the time): the timer is spent.
            if let w = wakeup, w.timeIntervalSinceNow < 5 { setWakeup(nil) }
        } else if !b, busy, let since = turnSince {
            workedBefore += Date().timeIntervalSince(since)
            turnSince = nil
            waitingSince = Date()
        }
        busy = b
        if b { settling?.cancel(); settling = nil }
        workChanged()
    }

    /// The last task ended between turns: a turn that starts within `settleDelay` (the CLI reading the task's result)
    /// carries the same stretch on; otherwise it closes with «Worked for».
    private func settle() {
        settling?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.settling != nil else { return }
                self.settling = nil
                if !self.busy, self.backgroundTasks.isEmpty, self.wakeup == nil { self.finishWork(); if self.answerUntold { self.tellDone() } }
                self.workChanged()
            }
        }
        settling = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: w)
    }

    /// The turn or the background tasks changed: the span's start, the ticker, the idle shutdown, every pane and the
    /// sidebar follow.
    private func workChanged() {
        if working {
            if stretchStart == nil { stretchStart = Date() }
            idleShutdown?.cancel()
            idleShutdown = nil
        } else {
            stretchStart = nil
            resetStretch()
            scheduleIdleShutdown()
            if endWhenIdle { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.endIdleEngine() } } }
            // Nothing of the chat runs any more: nothing to go on with after a relaunch (`turnEndedMark`). Quitting
            // never comes here (shutdown() tells nobody), so work cut by the quit keeps its mark.
            clearTurnMark()
        }
        // Only a turn counts on the screen; a wait reads still («since 12:04»).
        if busy {
            if ticker == nil {
                // Common modes: the live «Running 0:42» keeps counting while a menu is open or the window resizes.
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.live.forEach { $0.chatStatusChanged() } }
                }
                RunLoop.main.add(t, forMode: .common)
                ticker = t
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
        notifyStatus()
        postedWord = status?.word
        postStatusChanged()
        Chats.shared.holdActivity()
    }

    private func notifyStatus() { live.forEach { $0.chatStatusChanged() } }

    private func postStatusChanged() {
        NotificationCenter.default.post(name: Self.statusChanged, object: self, userInfo: ["id": id])
    }

    private func scheduleIdleShutdown() {
        idleShutdown?.cancel()
        idleShutdown = nil
        guard engine != nil, !working, !isShown else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.working, !self.isShown else { return }
                self.engine?.shutdown()
                self.engine = nil
            }
        }
        idleShutdown = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDelay, execute: w)
    }

    /// How long an engine lives unseen and idle (1 hour, matching Claude Code's 1-hour prompt cache so
    /// background chats stay reachable to other agents and warm on return). AMBO_IDLE_SHUTDOWN (seconds) for tests.
    static var idleDelay: TimeInterval {
        TestBuild.env("AMBO_IDLE_SHUTDOWN").flatMap(Double.init) ?? 3600
    }
}

private struct WeakObserver { weak var value: ChatObserver? }

/// Every chat controller of the app, one per chat, shared by all windows.
@MainActor final class Chats {
    static let shared = Chats()
    private var controllers: [UUID: ChatController] = [:]

    func controller(_ id: UUID) -> ChatController {
        if let c = controllers[id] { return c }
        let c = ChatController(id: id)
        controllers[id] = c
        return c
    }

    func existing(_ id: UUID) -> ChatController? { controllers[id] }
    /// A compaction setting changed: every chat in memory sets its idle compaction and its line anew.
    func compactionChanged() { controllers.values.forEach { $0.scheduleIdleCompaction(); $0.lineChanged() } }

    /// While any chat works, App Nap must not slow the app with its windows hidden or closed (Quit.swift), and the Mac does
    /// not go to sleep by itself in the middle of the work, whatever Settings ▸ General ▸ Keep Mac awake says (2026-12-23). A chat that
    /// only waits for its wake-up time does not hold the Mac.
    private var activity: NSObjectProtocol?
    private var awake: NSObjectProtocol?
    var holdsMacAwake: Bool { awake != nil }
    func holdActivity() {
        let runs = controllers.values.contains { $0.busy || !$0.backgroundTasks.isEmpty }
        if runs, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Chats working")
        } else if !runs, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
        let any = controllers.values.contains(where: \.working)
        if any, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Chats working")
        } else if !any, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
    func isBusy(_ id: UUID) -> Bool { controllers[id]?.busy ?? false }
    /// Any chat of this provider at work, a followed run included (CLIUpdates.swift waits for it).
    func anyWorking(_ p: Provider) -> Bool { controllers.values.contains { $0.working && Store.shared.chat($0.id)?.provider == p } }
    func endIdleEngines(_ p: Provider) {
        for c in controllers.values where Store.shared.chat(c.id)?.provider == p { c.endIdleEngine() }
    }
    /// What the chat is doing (the sidebar, `ambo-cli`); a chat with no controller can only be paused or idle.
    func status(_ id: UUID) -> ChatStatus? {
        if let c = controllers[id] { return c.status }
        return Store.shared.chat(id).flatMap(ChatStatus.paused)
    }
    /// Its turn runs or its background tasks do (the sidebar's mark, the quit question).
    func isWorking(_ id: UUID) -> Bool { controllers[id]?.working ?? false }
    /// The chats working now and their background tasks, for the quit question.
    /// `turns`: those that go on after a relaunch (Interrupted.swift): each of them, since the mark lasts as long as
    /// the work does; kept apart from `chats` for the quit question's wording.
    var workingNow: (chats: Int, tasks: Int, turns: Int) {
        let w = controllers.values.filter { $0.working }
        return (w.count, w.reduce(0) { $0 + $1.backgroundTasks.count }, w.filter { Store.shared.chat($0.id)?.turn != nil }.count)
    }

    /// Posted with the chat's `id` when it came back from Recently Deleted.
    static let recovered = Notification.Name("ambo.chat.recovered")

    /// Into Recently Deleted: what the chat runs ends now. A new chat with nothing in it just goes.
    func delete(_ id: UUID) {
        guard let c = Store.shared.chats[id] else { return }
        if c.messages.isEmpty, !c.isKeptDraft { erase(id); return }
        controllers[id]?.sleep()
        holdActivity()
        Store.shared.trash(id)
        controllers[id]?.lineChanged()
    }

    /// Back in the list; nothing for a chat that is there.
    func recover(_ id: UUID) {
        guard Store.shared.deleted[id] != nil else { return }
        Store.shared.recover(id)
        NotificationCenter.default.post(name: Self.recovered, object: self, userInfo: ["id": id])
    }

    /// Gone for good, with its agent's session.
    func erase(_ id: UUID) {
        guard let gone = Store.shared.chat(id) else { return }
        controllers[id]?.shutdown()
        controllers[id] = nil
        holdActivity()
        Store.shared.erase(id)
        SessionFiles.erased(gone)
    }

    private var dayToken: NSObjectProtocol?
    /// What has been in Recently Deleted for its time (KeepDeleted) goes for good: at launch and as each day begins (the system says so after
    /// a sleep too). A chat open in a window waits for a later day: nobody's reading is cut.
    func startErasing() {
        dayToken = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Chats.shared.eraseDue() }
        }
        eraseDue()
    }

    /// The chats there whose time is over, kept so long; not one a window or a phone shows.
    func due(_ k: KeepDeleted, _ now: Date = Date()) -> [Chat] {
        Store.shared.deleted.values.filter { c in (k.due(c).map { $0 <= now } ?? false) && !(controllers[c.id]?.isShown ?? false) }
    }

    func eraseDue(_ now: Date = Date()) {
        for c in due(KeepDeleted.current, now) {
            Diag.log("chat.eraseDue", ["chat": c.id.uuidString])
            erase(c.id)
        }
    }

    /// Quitting: every engine ends; a running turn keeps its mark in its file and goes on after the next launch.
    func shutdownAll() {
        controllers.values.forEach { $0.shutdown() }
        Store.shared.flushAll()
    }
}
