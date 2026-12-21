// The detail behind the limits in the title line (TitleBar.swift): Claude's limits and Antigravity's under them (both providers, one under the other;
// Antigravity's pools as agy names them), each a bar in its provider's colour (UsageColors.swift) with its reset time and a tick for how much of
// the window has passed (a pace mark); then the last 24 hours' tokens and dollars of each provider, and a button to
// the Usage window (UsageWindow.swift), which holds the rest: the periods up to All Time, the chart, the kinds, by model
// and the providers' own words.
// Why a window: with everything the usage commands return and the spending split by provider, one column would be about
// 1 700 pt tall (measured 2026-12-10 on test copies: the limits 661 pt, the periods' part about 1 050), against 956 pt
// for the whole screen of a 13-inch MacBook Air, the smallest MacBook now; the limits alone fit a popover, the rest
// reads better at a window's width and scrolls there.
// A limit not known is a grey dash. SwiftUI in an AppKit popover.
import AppKit
import SwiftUI

enum UsageWords {
    static let notNow = "Not in effect now"
    static let notStarted = "Not started"
    static let fiveHour = "5-Hour Limit"
    static let week = "Weekly Limit"
    static let familyWeek = "Weekly Limit · %@"
    static let used = "%@ used"
    static let resets = "Resets %@"
    static let resetsIn = "Resets %@ · in %@"
    // nosemgrep (interface text, not a secret)
    static let tokens = "tokens"
    static let atAPI = "at API prices"
    static let input = "Input"
    static let output = "Output"
    static let cacheRead = "Cache Read"
    static let cacheWrite = "Cache Write"
    static let total = "Total"
    static let models = "By Model"
    static let showAll = "Show Usage History"
    static let dash = "—"
}

enum UsagePopover {
    @MainActor static func make() -> NSViewController {
        let model = UsageModel(periods: [.day])
        model.load()
        let c = NSHostingController(rootView: UsagePopoverView(model: model))
        c.sizingOptions = [.preferredContentSize]
        return c
    }
}

/// The limits of both providers and the tokens of the periods asked for, kept current while a view shows them.
@MainActor final class UsageModel: ObservableObject {
    @Published var claude: PlanLimits? = UsageLimits.claude.shown()
    @Published var gemini: PlanLimits? = UsageLimits.gemini.shown()
    @Published var codex: PlanLimits? = UsageLimits.codex.shown()
    @Published var summaries: [UsagePeriod: UsageSummary] = [:]
    @Published var loading = true
    @Published var period: UsagePeriod = .day
    let periods: [UsagePeriod]
    private var token: NSObjectProtocol?

    init(periods: [UsagePeriod] = UsagePeriod.allCases) {
        self.periods = periods
        token = NotificationCenter.default.addObserver(forName: UsageLimits.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.claude = UsageLimits.claude.shown()
                self?.gemini = UsageLimits.gemini.shown()
                self?.codex = UsageLimits.codex.shown()
            }
        }
    }
    isolated deinit { token.map(NotificationCenter.default.removeObserver) }

    func limits(_ p: Provider) -> PlanLimits? {
        switch p {
        case .claude: claude
        case .gemini: gemini
        case .codex: codex
        }
    }

    func load() {
        let now = Date()
        let periods = periods
        Task {
            await Prices.shared.refreshIfOld()
            // All Time first: its summary says where the record starts.
            let all = await UsageHistory.shared.summary(since: .distantPast, now: now)
            var out: [UsagePeriod: UsageSummary] = [:]
            for p in periods {
                out[p] = p == .all ? all : await UsageHistory.shared.summary(since: p.start(now: now, first: all.first), now: now)
            }
            starts = Dictionary(uniqueKeysWithValues: periods.map { ($0, $0.start(now: now, first: all.first)) })
            self.now = now
            summaries = out
            loading = false
        }
    }
    private(set) var starts: [UsagePeriod: Date] = [:]
    private(set) var now = Date()

    func bars(_ p: UsagePeriod) -> [UsageBar] {
        guard let s = summaries[p], let start = starts[p] else { return [] }
        return UsageBar.bars(s, period: p, start: start, now: now)
    }
}

struct UsagePopoverView: View {
    @ObservedObject var model: UsageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProviderLimits(provider: .gemini, limits: model.gemini)
            Divider()
            ProviderLimits(provider: .claude, limits: model.claude)
            Divider()
            if ProviderColors.shown.contains(.codex) {
                ProviderLimits(provider: .codex, limits: model.codex)
                Divider()
            }
            DayLine(summary: model.summaries[.day], loading: model.loading)
            HStack {
                Spacer()
                // The popover is transient: it closes by itself as the window comes forward.
                Button(UsageWords.showAll) { UsageWindowController.shared.show() }
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}

/// A provider's name, as every part of usage marks it: the name alone, no coloured dot before it;
/// the colour lives in the bars and the chart.
struct ProviderLabel: View {
    var provider: Provider
    var font: Font = .headline

    var body: some View {
        Text(ProviderColors.name(provider)).font(font)
    }
}

/// One provider's limits: Claude's 5-hour, week and family weeks; Antigravity's pools, each with its two windows. agy's
/// sentences on a window (`note`) are its tooltip.
struct ProviderLimits: View {
    var provider: Provider
    var limits: PlanLimits?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProviderLabel(provider: provider)
            if provider == .claude {
                // Before the figures come (limits nil) both rows wait; after, a window the plan does not have (no
                // 5-hour window on that plan) is not drawn.
                if limits == nil || limits?.fiveHour != nil {
                    LimitRow(provider: provider, title: UsageWords.fiveHour, window: limits?.fiveHour)
                }
                if limits == nil || limits?.week != nil {
                    LimitRow(provider: provider, title: UsageWords.week, window: limits?.week)
                }
                // A week of one model family, where the plan has one («Current week (Fable)» in Claude Code's /usage).
                ForEach(limits?.pools.dropFirst().map { $0 } ?? [], id: \.name) { p in
                    LimitRow(provider: provider, title: String(format: UsageWords.familyWeek, p.name), window: p.week)
                }
            } else if let pools = limits?.pools {
                ForEach(pools, id: \.name) { p in
                    VStack(alignment: .leading, spacing: 8) {
                        // Codex's one limit is named «Codex», as the provider above it: not said twice. The models of a
                        // pool are not listed under it (the pool's name says whose it is);
                        // the Usage window keeps agy's own words.
                        if pools.count > 1 || p.name != ProviderColors.name(provider) {
                            Text(p.name).font(.subheadline.weight(.semibold))
                        }
                        // A limit the provider did not report is not drawn (no unknown figures; an earlier version drew
                        // «5-Hour Limit —», an empty bar and a lone dash).
                        if p.fiveHour != nil || p.fiveHourOff {
                            LimitRow(provider: provider, title: UsageWords.fiveHour, window: p.fiveHour, off: p.fiveHourOff, offNote: p.offNote)
                        }
                        if p.week != nil { LimitRow(provider: provider, title: UsageWords.week, window: p.week) }
                    }
                }
            } else {
                LimitRow(provider: provider, title: UsageWords.fiveHour, window: nil)
                LimitRow(provider: provider, title: UsageWords.week, window: nil)
            }
        }
    }
}

struct LimitRow: View {
    var provider: Provider
    var title: String
    var window: LimitWindow?
    /// Antigravity says this window does not apply now: its words instead of a figure, no bar.
    var off = false
    var offNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer()
                Text(off ? UsageWords.notNow : window.map { String(format: UsageWords.used, $0.percent) } ?? UsageWords.dash)
                    .monospacedDigit()
                    .foregroundStyle(window == nil ? .secondary : .primary)
            }
            if !off {
                PaceBar(color: ProviderColors.color(provider), used: window?.used, passed: window.flatMap(Self.passed))
                // A window not started says so where its reset would stand: it starts with the first message.
                if let w = window, let line = w.started ? Self.resetLine(w) : UsageWords.notStarted {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .help(off ? offNote ?? "" : window?.note ?? "")
    }

    /// The part of the window already gone, 0...1, from its reset time.
    static func passed(_ w: LimitWindow) -> Double? {
        guard let r = w.resets else { return nil }
        let left = r.timeIntervalSinceNow
        return max(0, min(1, 1 - left / w.length))
    }

    static func resetLine(_ w: LimitWindow) -> String? {
        guard let r = w.resets else { return nil }
        let cal = Calendar.current
        let time = r.formatted(date: .omitted, time: .shortened)
        let when = cal.isDateInToday(r) ? time
            : cal.isDateInTomorrow(r) ? "tomorrow " + time
            : r.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        let left = max(0, r.timeIntervalSinceNow)
        guard left > 0 else { return String(format: UsageWords.resets, when) }
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.allowedUnits = left >= 86400 ? [.day, .hour] : [.hour, .minute]
        f.maximumUnitCount = 2
        return String(format: UsageWords.resetsIn, when, f.string(from: left) ?? "")
    }
}

/// The used part of a limit in its provider's colour, and a thin mark at how much of its window has passed: a bar past
/// the mark spends faster than the window runs.
struct PaceBar: View {
    var color: Color
    var used: Double?
    var passed: Double?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                if let used {
                    Capsule().fill(color).frame(width: max(used > 0 ? 6 : 0, g.size.width * used / 100))
                }
                if let passed {
                    Rectangle().fill(Color.primary.opacity(0.55))
                        .frame(width: 1.5, height: g.size.height + 4)
                        .offset(x: min(g.size.width - 1.5, max(0, g.size.width * passed - 0.75)), y: 0)
                }
            }
        }
        .frame(height: 6)
    }
}

/// The popover's foot: the last 24 hours, each provider's tokens and their cost at API prices.
private struct DayLine: View {
    var summary: UsageSummary?
    var loading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(UsagePeriod.day.title).font(.subheadline.weight(.semibold))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(ProviderColors.counted, id: \.self) { p in
                    let t = summary?.slice(p).total
                    GridRow {
                        ProviderLabel(provider: p, font: .body)
                        Text(t.map { Fmt.tokens($0.total) + " " + UsageWords.tokens } ?? UsageWords.dash).monospacedDigit()
                            .foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(t.map(Fmt.cost) ?? UsageWords.dash).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                }
            }
        }
    }
}

enum Fmt {
    private static let en = Locale(identifier: "en_US")

    /// 41,774 → «41.8K», 3,971,485,627 → «3.97B»; under ten thousand as it is.
    static func tokens(_ n: Int) -> String {
        if abs(n) < 10_000 { return n.formatted(.number.locale(en)) }
        return n.formatted(.number.notation(.compactName).precision(.significantDigits(3)).locale(en))
    }

    static func usd(_ v: Double) -> String {
        v.formatted(.currency(code: "USD").precision(.fractionLength(v >= 1000 ? 0 : 2)).locale(en))
    }

    /// The dollar figure of a tally, or nothing when none of its requests has an official price (a
    /// model with no official price shows tokens only).
    /// With some of them unpriced the sum is the least it can be: «$1.20+».
    static func cost(_ t: Tally) -> String {
        t.requests > 0 && t.requests == t.unpriced ? "" : usd(t.cost) + (t.unpriced > 0 ? "+" : "")
    }
}
