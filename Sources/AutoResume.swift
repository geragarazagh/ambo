// When a turn ends on Claude's usage limit («You've hit your 5-hour limit · resets 6am (Europe/Kiev)»), the chat goes
// on by itself after the reset: 9 seconds after the reset time
// the app sends «Continue from where you left off.» into that chat, once, as a message marked automatic: Claude Code's
// own nudge after an interruption, word for word (its binary, 2.1.332), one dry English sentence the same for everyone.
// Anything the user
// sends there first cancels it; «Turn Off» / «Turn On» after the notice at the transcript's foot switches it. The time is kept in the chat's file (Chat.autoResume), so it survives a relaunch; a timer fires it, and
// a launch or a wake from sleep past the time fires it then. The reset time comes from the notice itself, or else from
// the limits the title line fetches. A turn cut by Ambo's end gets the same continue at launch (Interrupted.swift).
// The reset is one moment for the whole window (the title line had refreshed while the foot still
// said «Continues at …» long after): at it the limits are fetched again and every notice whose limit has reset leaves
// its chat, resumed or not. A notice's time is read from when it came, which is the chat's last activity (`updated`:
// the turn that ended on it set it, and nothing but a turn or a draft moves it).
import AppKit

enum AutoResumeText {
    static let message = "Continue from where you left off."
    static let on = "Auto-continue at %@"
    static let off = "Auto-continue off"
    static let turnOff = "Turn Off"
    static let turnOn = "Turn On"
    /// The limit's second action : the chat goes on with another provider, named as the usage
    /// panel names it (ProviderColors.name).
}

@MainActor final class AutoResume {
    static let shared = AutoResume()
    /// Settings ▸ Chats ▸ Continue chats after a limit resets: what a limit's notice arms; each chat's line switches its own.
    // nosemgrep (the name of a settings key, not a secret)
    static let key = "continueAfterLimit"
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            // nosemgrep (a setting of the app, not sensitive data)
            UserDefaults.standard.set(newValue, forKey: key)
            if newValue {
                // Off and on again: the chats this took it from have it back, if nothing went on in them since.
                for (id, was) in takenBack {
                    guard let c = Store.shared.chats[id], c.autoResume == nil, c.lastError != nil, c.updated == was.updated else { continue }
                    Store.shared.update(id) { $0.autoResume = was.at }
                    Chats.shared.existing(id)?.lineChanged()
                }
                takenBack = [:]
                return
            }
            // Off means no chat goes on by itself: those already armed went on hours later all the same.
            for c in Store.shared.chats.values {
                guard let at = c.autoResume else { continue }
                takenBack[c.id] = (at, c.updated)
                Store.shared.update(c.id) { $0.autoResume = nil }
                Chats.shared.existing(c.id)?.lineChanged()
            }
        }
    }
    private static var takenBack: [UUID: (at: Date, updated: Date)] = [:]
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []

    /// After the reset, how long to wait (the plan's counters settle). AMBO_RESUME_DELAY (seconds) for tests.
    static var delay: TimeInterval {
        TestBuild.env("AMBO_RESUME_DELAY").flatMap(Double.init) ?? 9
    }

    func start() {
        guard tokens.isEmpty else { return }
        // Chats a quit, an update or a crash cut mid-turn get this continue too (Interrupted.swift), before the timer.
        Interrupted.atLaunch()
        tokens.append(NotificationCenter.default.addObserver(forName: Store.didChange, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { AutoResume.shared.schedule() }
        })
        // A Mac asleep past the time fires on waking; a timer alone would wait for its own late tick.
        tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                      queue: nil) { _ in
            MainActor.assumeIsolated { AutoResume.shared.fireDue() }
        })
        // Due while the internet was down: they go once it is back, a few seconds in, when names resolve again.
        tokens.append(NotificationCenter.default.addObserver(forName: Reachability.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoResume.shared.back = Date().addingTimeInterval(5); AutoResume.shared.schedule() }
        })
        // Fresh limits may show a reset a notice gave no time for.
        tokens.append(NotificationCenter.default.addObserver(forName: UsageLimits.didChange, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { AutoResume.shared.clearReset(); AutoResume.shared.armFromLimits() }
        })
        // At launch, a time already passed fires a few seconds in (the window first).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AutoResume.shared.fireDue() }
        schedule()
    }

    /// One timer, for the earliest pending resume or notice reset still ahead.
    func schedule() {
        let now = Date()
        let resets = Store.shared.chats.values.compactMap { c in Self.noticeReset(c).flatMap { $0 > now ? $0 : nil } }
        // Those due wait for the network, and then for `back`.
        let online = Reachability.shared.online
        let resumes = Store.shared.chats.values.compactMap(\.autoResume).filter { online || $0 > now }
        let next = (resumes + resets).min()
        guard let next else { timer?.invalidate(); timer = nil; return }
        let fire = max(next, now.addingTimeInterval(1), resumes.contains { $0 <= now } ? back : now)
        // A timer that fires no later than needed stays (an early one only re-arms): with `fireDate == next` alone, a
        // resume already due in the timer's tolerance was set a second on at every change of the store, which every
        // streamed word of any chat posts, and never fired while another chat wrote.
        if let t = timer, t.isValid, t.fireDate <= fire { return }
        timer?.invalidate()
        let t = Timer(fire: fire, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { AutoResume.shared.fireDue() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The network is there, and has been long enough for names to resolve.
    private var back = Date.distantPast
    var reaches: Bool { Reachability.shared.online && Date() >= back }

    func fireDue() {
        let now = Date()
        for c in Store.shared.chats.values {
            // With no network the one continue was spent on an error; it waits for the network (Reachability.didChange).
            guard let at = c.autoResume, at <= now, reaches else { continue }
            // Not into a compaction, which is no work to go on with: a minute later.
            if Chats.shared.existing(c.id)?.isCompacting == true { Store.shared.update(c.id) { $0.autoResume = now.addingTimeInterval(60) }; continue }
            // Once: the pending time goes before the message is sent.
            Store.shared.update(c.id) { $0.autoResume = nil }
            Chats.shared.controller(c.id).autoContinue(byItself: true)
        }
        clearReset()
        schedule()
    }

    /// An automatic continue that met no connection (a Wi-Fi that joins late after sleep, a power cut) is tried again after
    /// these many minutes, and then left to him.
    static let again: [TimeInterval] = [5, 10, 20, 40].map { $0 * 60 }
    nonisolated static func isConnection(_ error: String) -> Bool {
        error.range(of: #"unable to connect|connection (error|refused|reset|failed|closed|timed out)|request timed out|network|offline|ECONN|ENOTFOUND|EAI_AGAIN|ETIMEDOUT|EHOSTUNREACH|fetch failed|no such host|dial tcp"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Antigravity's and Codex's notices name no reset, and the limits read when the turn failed may have been fetched
    /// before the plan ran out (under 95 %): the fetch right after the turn (refreshAfterTurn) arms the continue then.
    /// Only for a fetch within half an hour of the notice (the first may fail, or come late), and once for each notice: a continue he turned off stays off, while
    /// a later limit in the same chat (a later turn, so a later `updated`) is armed again.
    func armFromLimits() {
        guard Self.on else { return }
        for c in Store.shared.chats.values where c.autoResume == nil && c.interrupted != true && c.provider != .claude {
            guard failedNow.contains(c.id), let e = c.lastError, armedFromLimits[c.id] != c.updated else { continue }
            let usage = UsageLimits.of(c.provider)
            guard let fetched = usage.fetched, fetched > c.updated, fetched < c.updated.addingTimeInterval(1800),
                  let at = Self.time(for: e, provider: c.provider, model: Self.modelName(c), limits: usage.current) else { continue }
            armedFromLimits[c.id] = c.updated
            Store.shared.update(c.id) { $0.autoResume = at }
            Chats.shared.existing(c.id)?.lineChanged()
        }
    }
    /// Each chat's `updated` when its notice was armed, or was taken as one never to arm.
    private var armedFromLimits: [UUID: Date] = [:]

    /// Chats whose error came in this run of Ambo: one only read from a file (which any program of the person's can write,
    /// ChatSeal.swift) is never armed from it.
    private var failedNow: Set<UUID> = []
    func failed(_ id: UUID) { failedNow.insert(id) }

    /// A compaction ended on the limit: no continue was asked for (none is set for a compaction's error), and its
    /// notice keeps the `updated` of the turn before it, so the fetch after it must not arm one either.
    func neverArm(_ c: Chat) { armedFromLimits[c.id] = c.updated }

    /// Every notice whose limit has reset leaves its chat (and the panes showing it); the limits are fetched again,
    /// so the title line moves at the same moment.
    func clearReset() {
        var refresh: Set<Provider> = []
        for c in Store.shared.chats.values where c.autoResume == nil && c.lastError != nil {
            // The notice is the chat's provider's: a switch of provider takes it off (ChatController.setModel).
            let usage = UsageLimits.of(c.provider)
            guard Self.hasReset(c, limits: usage.current, fetched: usage.fetched) else { continue }
            refresh.insert(c.provider)
            if let ctl = Chats.shared.existing(c.id) { ctl.clearResetNotice() } else { Store.shared.update(c.id) { $0.lastError = nil } }
        }
        for p in refresh { UsageLimits.of(p).refresh() }
    }

    /// Claude Code's limit notice («You've hit your 5-hour limit», «… limit reached»); Codex words its
    /// usageLimitExceeded the same way («You've hit your usage limit», CodexEngine.errorText makes sure).
    nonisolated static func isLimit(_ notice: String) -> Bool {
        let lower = notice.lowercased()
        if lower.hasPrefix("usage limit reached") { return true }   // Codex's own code for it, put in front by CodexEngine
        guard lower.contains("limit"), lower.contains("hit") || lower.contains("reached") else { return false }
        // Other limits say the same words and have no plan's reset behind them: the context's, an answer's length, the
        // API's rate, a spending cap. Taken for the plan's, they paused the chat for hours instead of Try Again.
        return lower.range(of: #"context|rate.?limit|output|token|turns?\b|request|spend|concurren|length"#, options: .regularExpression) == nil
    }

    /// The provider-neutral test that a chat's error is its provider's quota running out.
    /// Antigravity has no notice of its own words: its quota errors are the API's, and agy tells them by the pattern
    /// its own code uses (1.5.25, `QUOTA_RE = /RESOURCE_EXHAUSTED|quota|\b429\b|exhausted your capacity|rate.?limit/i`,
    /// read from its binary, not measured by spending quota).
    nonisolated static func isLimit(_ notice: String, provider: Provider) -> Bool {
        if isLimit(notice) { return true }
        guard provider == .gemini else { return false }
        return notice.range(of: #"RESOURCE_EXHAUSTED|quota|\b429\b|exhausted your capacity|rate.?limit"#,
                            options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A chat whose turn ended in an error while its provider's own figures show the model's limit used up: out of quota
    /// whatever the CLI's words were (agy's are the API's).
    @MainActor static func spent(_ c: Chat) -> Bool {
        c.lastError != nil && exhausted(c.provider, model: Catalog.info(c.model, provider: c.provider).name)
    }

    /// The provider's last figures show the pool of `model` (or its first) at 100 % in a window still running.
    @MainActor static func exhausted(_ p: Provider, model: String?) -> Bool {
        guard let pool = UsageLimits.of(p).limits?.shown(at: Date())?.pool(for: model) else { return false }
        return [pool.fiveHour, pool.week].contains { ($0?.used ?? 0) >= 100 }
    }

    /// When the limit behind the chat's notice resets, by the time in the notice, read from when the notice came.
    static func noticeReset(_ c: Chat) -> Date? {
        guard let e = c.lastError, isLimit(e, provider: c.provider) else { return nil }
        return resetTime(in: e, now: c.updated)
    }

    /// The limit behind the chat's notice has reset: the notice's own time has passed, or, when it names none, limits
    /// fetched well after it show that window open again (under 95 % used).
    static func hasReset(_ c: Chat, limits all: PlanLimits?, fetched: Date?, now: Date = Date()) -> Bool {
        guard let e = c.lastError, isLimit(e, provider: c.provider) else { return false }
        if let r = noticeReset(c) { return r <= now }
        guard let limits = all?.pool(for: modelName(c)), let fetched, fetched > c.updated.addingTimeInterval(30) else { return false }
        // A notice that names no window may be either's: both have to be open (a spent week's was taken off as reset).
        let named = e.lowercased().contains("week") ? [limits.week] : e.lowercased().contains("hour") ? [limits.fiveHour] : [limits.week, limits.fiveHour]
        let known = named.compactMap { $0 }
        return !known.isEmpty && known.allSatisfy { $0.used < 95 }
    }

    /// The name the provider's pools list the chat's model by (Antigravity's Claude models have a pool of their own).
    private static func modelName(_ c: Chat) -> String { Catalog.info(c.model, provider: c.provider).name }

    /// The pending resume for a limit notice, or nil when the notice is not about a limit or its reset is unknown.
    static func time(for notice: String, provider: Provider = .claude, model: String? = nil, limits all: PlanLimits?, now: Date = Date()) -> Date? {
        guard isLimit(notice, provider: provider) else { return nil }
        let lower = notice.lowercased(), limits = all?.pool(for: model)
        // Antigravity's and Codex's words name no window, and a passing «429» is no used-up plan: their own figures decide.
        let used = provider == .claude ? (lower.contains("week") ? limits?.week : limits?.fiveHour)
            : [limits?.week, limits?.fiveHour].compactMap { $0 }.first { $0.used >= 95 }
        let reset = resetTime(in: notice, now: now) ?? used?.resets
        // Figures not refreshed since the window ended give a reset already past: armed, it fired at once and again after
        // every refusal. A reset named by the notice itself may be a few seconds old: then the next try waits a minute.
        guard let reset, reset > now.addingTimeInterval(-60) else { return nil }
        return max(reset.addingTimeInterval(delay), reset > now ? .distantPast : now.addingTimeInterval(60))
    }

    /// The CLI's reset clause, with the separator before it: «· resets 6am (Europe/Kiev)», «resets Dec 15, 5pm».
    private static let resetClause = try? NSRegularExpression(
        pattern: #"(?:\s*[·•|,-]\s*|\s+)?resets\s+(?:([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?:\s*\(([^)]+)\))?"#,
        options: [.caseInsensitive])

    /// A limit notice as the app shows it: the CLI's own reset clause (its 12-hour clock and its zone label) taken out,
    /// and, when `reset` is given, put back once in the person's own format and zone («· resets 19:20»).
    static func shown(_ notice: String, reset: Date?, now: Date = Date()) -> String {
        var s = notice
        if let re = resetClause, let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) {
            s.removeSubrange(r)
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard let reset else { return s }
        return s + " · resets " + ChatStatus.when(reset, now: now)
    }

    /// «resets 6am (Europe/Kiev)», «resets 6:30pm», «resets Dec 15, 5pm (Europe/Kiev)»: the next such moment, read in
    /// the zone the notice names (the Mac's own when it names none), so it is one absolute moment shown in local time.
    static func resetTime(in notice: String, now: Date = Date()) -> Date? {
        guard let re = resetClause,
              let m = re.firstMatch(in: notice, range: NSRange(notice.startIndex..., in: notice)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: notice).map { String(notice[$0]) } }
        var hour = Int(group(3) ?? "") ?? 0
        let minute = Int(group(4) ?? "") ?? 0
        let pm = group(5)?.lowercased() == "pm"
        if hour == 12 { hour = pm ? 12 : 0 } else if pm { hour += 12 }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = group(6).flatMap { TimeZone(identifier: $0) ?? TimeZone(identifier: $0.replacingOccurrences(of: "Kiev", with: "Kyiv")) } ?? .current
        if let mon = group(1), let day = Int(group(2) ?? "") {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            let months = f.shortMonthSymbols.map { $0.lowercased() }
            guard let mi = months.firstIndex(of: String(mon.lowercased().prefix(3))) else { return nil }
            var dc = cal.dateComponents([.year], from: now)
            dc.month = mi + 1; dc.day = day; dc.hour = hour; dc.minute = minute
            guard var d = cal.date(from: dc) else { return nil }
            if d < now.addingTimeInterval(-86400) { dc.year = (dc.year ?? 0) + 1; d = cal.date(from: dc) ?? d }
            return d
        }
        return cal.nextDate(after: now.addingTimeInterval(-60), matching: DateComponents(hour: hour, minute: minute, second: 0),
                            matchingPolicy: .nextTime)
    }
}
