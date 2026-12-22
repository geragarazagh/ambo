// Usage, from the chat's title menu: what the Mac's usage detail shows (UsagePopover.swift and the Usage window), read
// from the Mac: Claude's, Antigravity's and (when signed in) Codex's limits with their resets, each a bar in the provider's system colour with a
// mark for how much of the window has passed, then tokens and dollars at API prices for 24 Hours, 7 Days, 30 Days and
// All Time, each provider a row that opens its models. The limits come at once; the totals a moment later, once the Mac
// has read the CLIs' logs.
// Cut to what a reader needs, measured against Settings ▸ Battery and
// Screen Time, which give a row a title, a figure and at most one line under it: no list of the models under each of
// Antigravity's pools (the pool's own name says whose it is) and no «You are currently using your subscription…» under
// Claude; the Mac's Usage window keeps the providers' own words. A provider's models open as a page of their own, as
// Battery and Screen Time open their details, not as rows unfolding in place (that animation jumped).
import SwiftUI

struct UsageSheet: View {
    private enum Text {
        static let title = "Usage"
        static let done = "Done"
        static let fiveHour = "5-Hour Limit"
        static let week = "Weekly Limit"
        static let familyWeek = "Weekly Limit · %@"
        static let notNow = "Not in effect now"
        static let notStarted = "Not started"
        static let used = "%@ used"
        static let resets = "Resets %@"
        static let resetsIn = "Resets %@ · in %@"
        static let tomorrow = "tomorrow %@"
        // nosemgrep (interface text, not a secret)
        static let tokens = "%@ tokens"
        static let period = "Period"
        static let atAPI = "Tokens at API prices"
        static let dash = "—"
    }

    @Environment(AmboModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var period = "24 Hours"

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.usage, id: \.provider) { p in
                    Section {
                        limits(p)
                    } header: {
                        SwiftUI.Text(p.name)
                    }
                }
                Section {
                    let periods = model.spend ?? []
                    Picker(Text.period, selection: $period) {
                        ForEach(periods.isEmpty ? ["24 Hours", "7 Days", "30 Days", "All Time"] : periods.map(\.title), id: \.self) {
                            SwiftUI.Text($0).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    if let p = periods.first(where: { $0.title == period }) {
                        ForEach(p.providers, id: \.provider) { s in spendRows(s) }
                    } else if model.phase != .live {
                        SwiftUI.Text("Not Connected").foregroundStyle(.secondary)
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                } header: {
                    SwiftUI.Text(Text.atAPI)
                }
            }
            .navigationTitle(Text.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Text.done) { dismiss() }
                        .accessibilityIdentifier("usageDone")
                }
            }
            .accessibilityIdentifier("usageSheet")
        }
        .presentationDetents([.medium, .large])
        .onAppear { model.requestUsage() }
        .onChange(of: model.phase) { _, p in if p == .live { model.requestUsage() } }
    }

    @ViewBuilder private func limits(_ p: RemoteLimits) -> some View {
        // The Mac's provider colours (UsageColors.swift): Claude orange, Antigravity blue, Codex green.
        let color: Color = p.provider == "claude" ? .orange : p.provider == "codex" ? .green : .blue
        if p.provider == "claude" {
            let main = p.pools.first
            // A window the plan does not report is not drawn (the Mac's rule: no unknown figures).
            if main == nil || main?.fiveHour != nil { LimitRow(title: Text.fiveHour, window: main?.fiveHour, color: color) }
            if main == nil || main?.week != nil { LimitRow(title: Text.week, window: main?.week, color: color) }
            ForEach(p.pools.dropFirst().map { $0 }, id: \.name) { pool in
                LimitRow(title: String(format: Text.familyWeek, pool.name), window: pool.week, color: color)
            }
        } else if p.pools.isEmpty {
            LimitRow(title: Text.fiveHour, window: nil, color: color)
            LimitRow(title: Text.week, window: nil, color: color)
        } else {
            ForEach(p.pools, id: \.name) { pool in
                VStack(alignment: .leading, spacing: 10) {
                    // Codex's one limit is named «Codex», as the section: not said twice (the Mac does the same).
                    if p.pools.count > 1 || pool.name != p.name {
                        SwiftUI.Text(pool.name).font(.subheadline.weight(.semibold))
                    }
                    if pool.fiveHour != nil || pool.fiveHourOff {
                        LimitRow(title: Text.fiveHour, window: pool.fiveHour, color: color, off: pool.fiveHourOff)
                    }
                    if pool.week != nil { LimitRow(title: Text.week, window: pool.week, color: color) }
                }
            }
        }
    }

    @ViewBuilder private func spendRows(_ s: RemoteSpend) -> some View {
        if s.models.isEmpty {
            row(s.name, s.total, font: .body)
        } else {
            NavigationLink {
                List {
                    ForEach(Array(zip(s.models, s.byModel).enumerated()), id: \.offset) { _, m in
                        row(m.0, m.1, font: .body)
                    }
                }
                .navigationTitle("\(s.name) · \(period)")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                row(s.name, s.total, font: .body)
            }
            .accessibilityIdentifier("spend-\(s.provider)")
        }
    }

    private func row(_ name: String, _ t: RemoteTally, font: Font) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SwiftUI.Text(name).font(font)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                SwiftUI.Text(t.priced ? Self.usd(t.cost) : Text.dash).font(font).monospacedDigit()
                SwiftUI.Text(String(format: Text.tokens, Self.tokens(t.tokens))).font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private static let en = Locale(identifier: "en_US")

    /// As the Mac's Fmt: 41,774 → «41.8K»; under ten thousand as it is.
    static func tokens(_ n: Int) -> String {
        if abs(n) < 10_000 { return n.formatted(.number.locale(en)) }
        return n.formatted(.number.notation(.compactName).precision(.significantDigits(3)).locale(en))
    }

    static func usd(_ v: Double) -> String {
        v.formatted(.currency(code: "USD").precision(.fractionLength(v >= 1000 ? 0 : 2)).locale(en))
    }

    private struct LimitRow: View {
        let title: String
        let window: RemoteLimitWindow?
        let color: Color
        var off = false

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    SwiftUI.Text(title)
                    Spacer()
                    SwiftUI.Text(off ? Text.notNow : window.map { String(format: Text.used, $0.percent) } ?? Text.dash)
                        .monospacedDigit()
                        .foregroundStyle(window == nil || off ? .secondary : .primary)
                }
                if !off {
                    PaceBar(color: color, used: window?.used, passed: window.flatMap(Self.passed))
                    // A window not started says so where its reset would stand (it starts with the first message).
                    if let w = window, let line = w.started ? Self.resetLine(w) : Text.notStarted {
                        SwiftUI.Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }

        static func passed(_ w: RemoteLimitWindow) -> Double? {
            guard let r = w.resets, w.length > 0 else { return nil }
            return max(0, min(1, 1 - r.timeIntervalSinceNow / w.length))
        }

        /// The Mac's words (UsagePopover.LimitRow.resetLine): «Resets 7:20 PM · in 2h 14m».
        static func resetLine(_ w: RemoteLimitWindow) -> String? {
            guard let r = w.resets else { return nil }
            let cal = Calendar.current
            let time = r.formatted(date: .omitted, time: .shortened)
            let when = cal.isDateInToday(r) ? time
                : cal.isDateInTomorrow(r) ? String(format: Text.tomorrow, time)
                : r.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            let left = max(0, r.timeIntervalSinceNow)
            guard left > 0 else { return String(format: Text.resets, when) }
            let f = DateComponentsFormatter()
            f.unitsStyle = .abbreviated
            f.allowedUnits = left >= 86400 ? [.day, .hour] : [.hour, .minute]
            f.maximumUnitCount = 2
            return String(format: Text.resetsIn, when, f.string(from: left) ?? "")
        }
    }

    /// The Mac's PaceBar: the used part in the provider's colour, a thin mark at how much of the window has passed.
    private struct PaceBar: View {
        let color: Color
        let used: Double?
        let passed: Double?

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
}
