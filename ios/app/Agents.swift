// What runs under a chat: the sheet behind its live line, and its rows.
import SwiftUI

/// What runs under a chat, as the Mac lists it behind its live line (Helpers.swift): its helpers, live, a check mark on
/// those finished in this stretch of work, then its background commands. A statement: nothing in it opens.
struct HelpersSheet: View {
    private enum Text {
        static let title = "Helpers"
        static let done = "Done"
        static let none = "Nothing Running"
        static let notConnected = "Not Connected"
    }
    @Environment(AmboModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.helpers) { a in
                    AgentRow(agent: a)
                        .accessibilityIdentifier("\(a.plain == true ? "helperCommand" : "helper")-\(a.title)")
                }
            }
            .listStyle(.plain)
            .overlay {
                if model.phase != .live { ContentUnavailableView(Text.notConnected, systemImage: "wifi.slash") }
                else if model.helpers.isEmpty { ContentUnavailableView(Text.none, systemImage: "person.2") }
            }
            .navigationTitle(Text.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(Text.done, systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("helpersDone")
                }
            }
            .tint(.primary)
        }
        .presentationDetents([.medium, .large])
    }
}

/// One session, as the Mac's row (AgentRowView): the system's spinner while it works or a check mark once done, the
/// title and its time (counting while it runs, when it ended once done), what it does now, how it was started and on
/// which model.
struct AgentRow: View {
    let agent: RemoteAgent
    /// The indicator's column, the width of the system's spinner.
    @ScaledMetric(relativeTo: .headline) private var mark: CGFloat = 20
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                if agent.running {
                    ProgressView()
                } else {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: mark)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
            VStack(alignment: .leading, spacing: 2) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                layout {
                    SwiftUI.Text(agent.title)
                        .font(.headline)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    time
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                SwiftUI.Text(agent.now)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !kind.isEmpty {
                    SwiftUI.Text(kind)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, CGFloat(agent.indent ?? 0) * 16)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([agent.title, agent.now, kind].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(agent.running ? Self.elapsed(Date().timeIntervalSince(agent.started)) : ChatList.when(agent.ended ?? agent.started))
    }

    /// How it was started, or a helper's kind, and its model; nothing for a background command.
    private var kind: String { [agent.via, agent.modelName].filter { !$0.isEmpty }.joined(separator: " · ") }

    /// While it runs the time since it began, ticking each second; once done when it ended (the Mac's row).
    @ViewBuilder private var time: some View {
        if agent.running {
            TimelineView(.periodic(from: agent.started, by: 1)) { ctx in
                SwiftUI.Text(Self.elapsed(ctx.date.timeIntervalSince(agent.started)))
            }
        } else {
            SwiftUI.Text(ChatList.when(agent.ended ?? agent.started))
        }
    }

    /// 4:07, or 1:02:09 past an hour: the Mac's live line's form (ChatController.elapsed).
    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
