// The Usage window, opened from the limits' popover (Show Usage History): everything the two usage commands and the
// local logs give, in one scrolling page: both providers' limits side by side; the periods 24 Hours,
// 7 Days, 30 Days and All Time; for the period each provider's tokens by kind and their cost at API prices (Prices.swift)
// and the total; a chart of both, stacked, each in its colour (UsageColors.swift); the models of each provider; and what
// the commands say beyond their figures, verbatim (Claude Code's «What's contributing to your usage?», Antigravity's
// account of how its pools are spent). All Time starts at the first record the logs and Ambo's archive hold
// (UsageHistory); the line under the periods says from when.
import AppKit
import Charts
import SwiftUI

@MainActor final class UsageWindowController: NSWindowController {
    static let shared = UsageWindowController()
    private let model = UsageModel()

    private init() {
        let host = NSHostingController(rootView: UsageWindowView(model: model))
        // AppWindow: a test copy keeps it off every screen too.
        let w = AppWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.title = TestBuild.mark("Usage")
        w.setContentSize(NSSize(width: 620, height: 780))
        w.contentMinSize = NSSize(width: 560, height: 420)
        w.isRestorable = false
        super.init(window: w)
        w.center()
        w.setFrameAutosaveName("Usage")
        // The limits are read again every few minutes while chats work: the tokens under them follow while the window stands open.
        token = NotificationCenter.default.addObserver(forName: UsageLimits.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true, Date().timeIntervalSince(self.loadedAt) > 60 else { return }
                self.loadedAt = Date()
                self.model.load()
            }
        }
    }
    private var token: NSObjectProtocol?
    private var loadedAt = Date.distantPast
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        // Scripted checks only (a test copy): the period shown and a taller window, so one shot holds the whole page.
        if TestBuild.on {
            let env = ProcessInfo.processInfo.environment
            if let p = env["AMBO_USAGE_PERIOD"].flatMap(Int.init).flatMap(UsagePeriod.init) { model.period = p }
            if let h = env["AMBO_USAGE_HEIGHT"].flatMap(Double.init) { window?.setContentSize(NSSize(width: 620, height: h)) }
        }
        loadedAt = Date()
        model.load()
        for provider in ProviderColors.shown { UsageLimits.of(provider).refresh(ifOlderThan: 30) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

private enum Words {
    static let since = "Since %@"
    static let sinceEach = "Antigravity since %@ · Claude since %@"
    static let fromProviders = "From the Providers"
    static let none = "No tokens in this period."
}

struct UsageWindowView: View {
    @ObservedObject var model: UsageModel
    private var providers: [Provider] { ProviderColors.shown }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 28) {
                    ForEach(providers, id: \.self) { p in
                        ProviderLimits(provider: p, limits: model.limits(p)).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                Divider()
                Picker("", selection: $model.period) {
                    ForEach(UsagePeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                PeriodDetail(model: model, period: model.period)
                notes
            }
            .padding(20)
        }
        .frame(minWidth: 560, minHeight: 420)
    }

    /// What the usage commands say besides their figures, as they say it.
    @ViewBuilder private var notes: some View {
        let claude = [model.claude?.plan, model.claude?.notes].compactMap { $0 }.joined(separator: "\n\n")
        let agy = model.gemini?.notes ?? ""
        let codex = ProviderColors.shown.contains(.codex) ? [model.codex?.plan, model.codex?.notes].compactMap { $0 }.joined(separator: "\n\n") : ""
        if !claude.isEmpty || !agy.isEmpty || !codex.isEmpty {
            Divider()
            Text(Words.fromProviders).font(.headline)
            if !agy.isEmpty { said(agy, .gemini) }
            if !claude.isEmpty { said(claude, .claude) }
            if !codex.isEmpty { said(codex, .codex) }
        }
    }

    private func said(_ text: String, _ p: Provider) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProviderLabel(provider: p, font: .subheadline.weight(.semibold))
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PeriodDetail: View {
    @ObservedObject var model: UsageModel
    var period: UsagePeriod

    var body: some View {
        let s = model.summaries[period]
        VStack(alignment: .leading, spacing: 14) {
            if period == .all, let s { Text(sinceLine(s)).font(.caption).foregroundStyle(.secondary) }
            totals(s)
                .overlay { if model.loading { ProgressView().controlSize(.small) } }
            chart
            if let s { byModel(s) }
        }
    }

    private func sinceLine(_ s: UsageSummary) -> String {
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
        let c = s.firstOf[.claude], g = s.firstOf[.gemini]
        if let c, let g, Calendar.current.startOfDay(for: c) != Calendar.current.startOfDay(for: g) {
            return String(format: Words.sinceEach, g.formatted(day), c.formatted(day))
        }
        return s.first.map { String(format: Words.since, $0.formatted(day)) } ?? ""
    }

    /// Each provider's tokens by kind and their cost, then both together.
    private func totals(_ s: UsageSummary?) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text(UsageWords.input); Text(UsageWords.output); Text(UsageWords.cacheRead); Text(UsageWords.cacheWrite)
                Text(UsageWords.tokens.capitalized); Text(UsageWords.atAPI.prefix(1).uppercased() + UsageWords.atAPI.dropFirst())
            }
            .font(.caption).foregroundStyle(.secondary)
            ForEach(ProviderColors.counted, id: \.self) { p in
                row(ProviderLabel(provider: p, font: .body), s?.slice(p).total)
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            row(Text(UsageWords.total).font(.body.weight(.semibold)), s?.total, bold: true)
        }
    }

    private func row(_ label: some View, _ t: Tally?, bold: Bool = false) -> some View {
        GridRow {
            label
            Group {
                Text(t.map { Fmt.tokens($0.input) } ?? UsageWords.dash)
                Text(t.map { Fmt.tokens($0.output) } ?? UsageWords.dash)
                Text(t.map { Fmt.tokens($0.cacheRead) } ?? UsageWords.dash)
                Text(t.map { Fmt.tokens($0.cacheWrite) } ?? UsageWords.dash)
            }
            .foregroundStyle(.secondary)
            Text(t.map { Fmt.tokens($0.total) } ?? UsageWords.dash).fontWeight(bold ? .semibold : .regular)
            Text(t.map(Fmt.cost) ?? UsageWords.dash).fontWeight(bold ? .semibold : .regular)
        }
        .monospacedDigit()
    }

    private var chart: some View {
        let bars = model.bars(period)
        let unit = model.starts[period].map { period.unit(from: $0, now: model.now) } ?? .day
        let shown = ProviderColors.counted
        let names = shown.map(ProviderColors.name)
        return Chart(bars) { b in
            BarMark(x: .value("Time", b.start, unit: unit), y: .value("Tokens", b.tokens))
                .foregroundStyle(by: .value("Provider", ProviderColors.name(b.provider)))
        }
        .chartForegroundStyleScale(domain: names, range: shown.map(ProviderColors.color))
        // Every bar's provider is named in the table above by the same colour.
        .chartLegend(.hidden)
        // From the period's first hour to the end of the bar now running, so the last bar is whole and clear of the axis.
        .chartXScale(domain: (model.starts[period].map { Calendar.current.dateInterval(of: unit, for: $0)?.start ?? $0 } ?? model.now)...(Calendar.current.dateInterval(of: unit, for: model.now)?.end ?? model.now))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine()
                AxisValueLabel { if let n = v.as(Int.self) { Text(Fmt.tokens(n)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: period == .day ? 6 : period == .week ? 7 : 6)) { _ in
                AxisGridLine()
                AxisValueLabel(format: period == .day ? .dateTime.hour() : period == .week ? .dateTime.weekday(.abbreviated)
                               : .dateTime.day().month(.abbreviated))
            }
        }
        .frame(height: 170)
        .overlay { if !model.loading && bars.isEmpty { Text(Words.none).foregroundStyle(.secondary) } }
    }

    /// Each provider's models, by tokens, with their cost; a model with no official price shows tokens only.
    private func byModel(_ s: UsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UsageWords.models).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(ProviderColors.counted, id: \.self) { p in
                    let rows = s.slice(p).byModel
                    if !rows.isEmpty {
                        GridRow {
                            ProviderLabel(provider: p, font: .subheadline.weight(.semibold)).gridCellColumns(3)
                        }
                        .padding(.top, p == .claude ? 0 : 6)
                        ForEach(rows, id: \.model) { r in
                            GridRow {
                                Text(UsageModels.name(r.model)).padding(.leading, 15)
                                Text(Fmt.tokens(r.tally.total)).monospacedDigit().foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(Fmt.cost(r.tally)).monospacedDigit().gridColumnAlignment(.trailing)
                            }
                        }
                    }
                }
            }
            .font(.callout)
        }
    }
}
