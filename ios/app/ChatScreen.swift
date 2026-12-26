// A chat: the transcript (the user's messages as pills on the right, the answers' prose on the column, the live line under
// the last answer), the limits line under the title, the composer at the bottom. A new chat is the same screen with
// the model and effort chosen from the title's menu; its first message makes the chat on the Mac. A session an agent
// started (Agents.swift) is the same screen read only: no composer (the Mac's line stands in its place), no action that
// changes it; its copies stay.
import QuickLookThumbnailing
import SwiftUI

struct ChatScreen: View {
    private enum Text {
        static let newChat = "New Chat"
        static let model = "Model"
        static let effort = "Effort"
        static let usage = "Usage"
    }

    let route: Route
    @Environment(AmboModel.self) private var model
    @State private var newModel = ""
    @State private var newEffort = ""
    @State private var newFolder: String?
    @State private var showUsage = false
    /// The open chat in Recently Deleted, asked to go for good.
    @State private var erasing = false
    @State private var showHelpers = false
    /// The screen's height without the bars and the keyboard: how far the composer may grow.
    @State private var room: CGFloat = 0
    /// The jump button's state, an object of its own: as plain state of this screen, each coming and going of the button
    /// re-made the whole screen and with it the feed.
    @State private var feedJump = FeedJump()

    var body: some View {
        Transcript(route: route, feedJump: feedJump, onLine: { showHelpers = true })
            // Over the feed, just above the bar, never a row of it: as a row its coming and going changed the feed's height.
            // An overlay of the feed lies inside the feed's frame, so a tap reaches it, and inside its safe area, so it
            // stands above the bar and the keyboard.
            .overlay(alignment: .bottom) { JumpOverlay(state: feedJump) }
            .safeAreaBar(edge: .bottom) {
                // The bar's glass («+», the field) in one container: glass cannot sample other glass (Apple: «Build a
                // SwiftUI app with the new design», WWDC25). The jump button is outside it now, 12 pt above the bar:
                // when it was a row of the bar beside the composer, its press swelled over the composer's glass and
                // drew a black rectangle there, so the gap must stay
                // larger than the press's swell. Spacing 0: they share the container's sampling but never melt.
                GlassEffectContainer(spacing: 0) {
                    VStack(spacing: 8) {
                        // A session is only read: no field, as on the Mac.
                        if !reads { Composer(route: route, newModel: newModel, newEffort: newEffort, newFolder: newFolder, room: room) }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
            .modifier(Drops(route: route))
            .modifier(TitleModifier(route: route, title: title))
            .navigationBarTitleDisplayMode(.inline)
            .navigationSubtitle(subtitle)
            .toolbarTitleMenu { titleMenu }
            .sheet(isPresented: $showUsage) { UsageSheet() }
            .alert("Delete Chat", isPresented: $erasing) {
                Button("Delete", role: .destructive) { if case .chat(let id) = route { model.erase([id]) } }
                Button("Cancel", role: .cancel) {}
            } message: { SwiftUI.Text("This chat will be permanently deleted. This action cannot be undone.") }
            .sheet(isPresented: $showHelpers) { HelpersSheet() }
            .background(UndoAnchor().frame(width: 0, height: 0))
            // A new chat's line shows its provider's limits, which the Mac sends when asked (and on every change after).
            .onAppear { if route == .new { model.requestUsage(limitsOnly: true) } }
            .onChange(of: model.models, initial: true) { _, _ in
                defer { takeAsk() }
                if route == .new, newModel.isEmpty, let p = model.newPick, !(model.drafts[.new]?.isEmpty ?? true), model.model(p[0]) != nil {
                    (newModel, newEffort, newFolder) = (p[0], p[1], model.folders.contains { $0.path == p[2] } ? p[2] : nil)
                }
                guard route == .new, model.model(newModel) == nil else { return }
                newModel = model.defaultModel
                newEffort = AmboModel.effort(model.defaultEffort, for: model.model(newModel), fallback: model.defaultEffort)
            }
            .onChange(of: model.newChatAsk) { _, _ in takeAsk() }
            .onChange(of: [newModel, newFolder ?? "", model.phase == .live ? "live" : ""], initial: true) { _, _ in
                if route == .new { model.askCommands(model: newModel, folder: newFolder) }
            }
            .onChange(of: [newModel, newEffort, newFolder ?? ""]) { _, p in if route == .new, !p[0].isEmpty { model.newPick = p } }
            // A folder the Mac no longer offers: back to its working folder, as the subtitle then showed none and the Mac
            // refused the message. An empty list is the Mac not heard yet, not every folder gone.
            .onChange(of: model.folders) { _, fs in
                if let f = newFolder, !fs.isEmpty, !fs.contains(where: { $0.path == f }) { newFolder = nil }
            }
            .onChange(of: newModel) { _, m in
                newEffort = AmboModel.effort(newEffort, for: model.model(m), fallback: model.defaultEffort)
            }
    }

    /// A Quick Action's provider (AmboModel.newChatAsk): the new chat on that provider's first model in the user's order, as
    /// the Mac's Dock menu starts it. Waits for the Mac's models; taken once they are here.
    private func takeAsk() {
        guard route == .new, model.newChatAsk.pending, !model.models.isEmpty else { return }
        if let p = model.newChatAsk.provider {
            if let m = model.models.first(where: { $0.provider == p }) { newModel = m.id }
        } else if model.drafts[.new]?.isEmpty ?? true {
            // New Chat: the user's default model and effort, whatever this screen was set to.
            newModel = model.defaultModel
            newEffort = AmboModel.effort(model.defaultEffort, for: model.model(newModel), fallback: model.defaultEffort)
        }
        model.newChatAskTaken()
    }

    private var reads: Bool { model.reads(route) }

    /// The chevron by the title: the model and effort on top, as ChatGPT and Gemini have them,
    /// then Usage (the Mac's click on its limits line), then the chat's actions as the list's long press has them. A new
    /// chat's menu is an open chat's without its actions (it gave a flat model list
    /// with the efforts clipped, no providers and no limits).
    @ViewBuilder private var titleMenu: some View {
        switch route {
        case .new:
            ModelMenu(model: $newModel, effort: $newEffort, choices: model.models,
                      name: model.model(newModel)?.name ?? newModel)
            if model.folders.count > 1 {
                Picker(selection: $newFolder) {
                    ForEach(Array(model.folders.enumerated()), id: \.element) { i, f in SwiftUI.Text(f.name).tag(i == 0 ? String?.none : f.path) }
                } label: { Label("Folder", systemImage: "folder") }
                .pickerStyle(.menu)
            }
            usageItem
        case .chat(let id) where reads:
            Button(ChatActions.Text.copyChat, systemImage: "text.bubble") { model.copy(id, work: false) }
        case .chat(let id):
            if let c = model.current, c.id == id {
                let name = model.model(c.model)?.name ?? (c.modelName.isEmpty ? c.model : c.modelName)
                // Its own provider's models: a chat stays with the provider it began with (`switchable`: nothing sent yet).
                ModelMenu(model: Binding(get: { c.model }, set: { model.setModel(c.id, model: $0) }),
                          effort: Binding(get: { c.effort }, set: { model.setModel(c.id, effort: $0) }),
                          choices: c.switchable || c.provider.isEmpty ? model.models : model.models.filter { $0.provider == c.provider },
                          name: name)
                usageItem
                if let row = model.chat(id), !row.draft {
                    ChatActions(chat: row, onErase: { erasing = true }, compact: true)
                }
            }
        }
    }

    private var usageItem: some View {
        Section {
            Button(Text.usage, systemImage: "gauge.with.dots.needle.33percent") { showUsage = true }
        }
    }

    private var title: String {
        switch route {
        case .new: return Text.newChat
        case .chat(let id):
            let t = model.current?.id == id ? model.current?.title ?? "" : ""
            return t.isEmpty ? (model.chat(id)?.title ?? "") : t
        }
    }

    private var subtitle: String {
        switch route {
        case .new:
            // The model and effort, then its provider's limits, as an open chat's line has them after its tokens and the
            // Mac's empty chat shows them (always, before any answer).
            guard let m = model.model(newModel) else { return "" }
            let line = model.usage.first { $0.provider == m.provider }?.line(model: m.name) ?? ""
            let folder = model.folders.first { $0.path == newFolder }?.name ?? ""
            return [folder, m.name, newEffort.isEmpty ? "" : AmboModel.effortName(newEffort), line].filter { !$0.isEmpty }.joined(separator: " · ")
        case .chat:
            return model.current?.limits ?? ""
        }
    }
}

/// A chat that is not here yet: nothing for the first second (it comes in a tenth of one), then the spinner, or why there is none.
private struct Waiting: View {
    let live: Bool
    /// The Mac's refusal, when that is why.
    let why: String?
    @State private var late = false

    var body: some View {
        Group {
            if !late { Color.clear } else if live { ProgressView() } else {
                ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: SwiftUI.Text(why ?? "The chat is on the Mac. It opens when the Mac answers."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { try? await Task.sleep(for: .seconds(1)); late = true }
    }
}

/// An existing chat's title is a binding (Apple's document-rename pattern: RenameButton in the title menu makes the
/// title editable in place); a new chat's is plain text.
private struct TitleModifier: ViewModifier {
    let route: Route
    let title: String
    @Environment(AmboModel.self) private var model
    @Environment(\.undoManager) private var undo

    func body(content: Content) -> some View {
        if case .chat(let id) = route, !model.reads(route) {
            content.navigationTitle(Binding(get: { title }, set: { model.rename(id, to: $0, undo: undo) }))
        } else {
            content.navigationTitle(title)
        }
    }
}

/// The model and effort, as the Mac's composer picker offers them, each a submenu whose second line is the current
/// choice («Model / Opus», as Apple's «Sort By / Date»), so the menu stays short and an effort's name is never cut (a
/// new chat had them inline: «Extra High» clipped). The models come as the Mac's picker lays them out (Settings ▸
/// Models): a section per provider under its name, in the provider order, or one list
/// (Frame.pickerLayout); a model the Mac marks «New» says so on its second line.
private struct ModelMenu: View {
    private enum Text {
        static let model = "Model"
        static let effort = "Effort"
        static let new = "New"
    }

    @Binding var model: String
    @Binding var effort: String
    /// In the Mac's picker order (grouped: provider by provider).
    let choices: [RemoteModel]
    /// The current model's name (one hidden in Settings ▸ Models on the Mac is still the chat's: named, so it shows).
    let name: String
    @Environment(AmboModel.self) private var amboModel

    private struct Group: Identifiable {
        /// nil: the Mac's one list, no title.
        let provider: String?
        let models: [RemoteModel]
        var id: String { provider ?? "" }
    }

    /// Providers in the order their models come; one nameless group for the Mac's one list.
    private var groups: [Group] {
        if amboModel.pickerLayout == "list" { return choices.isEmpty ? [] : [Group(provider: nil, models: choices)] }
        let providers = choices.reduce(into: [String]()) { if !$0.contains($1.provider) { $0.append($1.provider) } }
        return providers.map { p in Group(provider: p, models: choices.filter { $0.provider == p }) }
    }

    var body: some View {
        Section {
            Menu {
                // The rows are toggles, not an inline Picker: a Picker in a submenu draws no group title (iOS 27.2,
                // measured neither sections inside one picker nor Section("Claude") around one showed it)
                // and drops a row's second line, while a Section of toggles shows both (the models prototype's shots,
                //). A toggle is a menu item with the system's checkmark.
                ForEach(groups) { g in
                    if let p = g.provider {
                        Section(AmboModel.providerName(p)) { rows(g.models) }
                    } else {
                        Section { rows(g.models) }
                    }
                }
                if !choices.contains(where: { $0.id == model }) {
                    Section { rows([RemoteModel(id: model, name: name, provider: "", efforts: [])]) }
                }
            } label: {
                Image(systemName: "cpu")
                SwiftUI.Text(Text.model)
                SwiftUI.Text(name)
            }
            // Said outright: with sections of models inside, the row read the first model of the second section
            // («Model, Gemini 4 Carbon» for a Fable chat; UI test testTitleMenuItems).
            .accessibilityLabel(SwiftUI.Text(Text.model))
            .accessibilityValue(SwiftUI.Text(name))
            .accessibilityIdentifier("modelPicker")
            if let m = amboModel.model(model), !m.efforts.isEmpty {
                Menu {
                    Picker(Text.effort, selection: $effort) {
                        ForEach(m.efforts, id: \.self) { SwiftUI.Text(AmboModel.effortName($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "gauge.with.needle")
                    SwiftUI.Text(Text.effort)
                    SwiftUI.Text(AmboModel.effortName(effort))
                }
                .accessibilityIdentifier("effortPicker")
            }
        }
    }

    private func rows(_ models: [RemoteModel]) -> some View {
        ForEach(models) { m in
            Toggle(isOn: Binding(get: { m.id == model }, set: { if $0 { model = m.id } })) {
                // Title and subtitle, as a menu item takes them.
                SwiftUI.Text(m.name)
                if m.fresh == true { SwiftUI.Text(Text.new) }
            }
        }
    }
}

/// Files and text dropped on the screen go into its composer.
private struct Drops: ViewModifier {
    let route: Route
    @Environment(AmboModel.self) private var model

    func body(content: Content) -> some View {
        if model.reads(route) { content } else { content.takesDrops(into: route, model: model) }
    }
}

/// Whether the feed stands away from its end, and the taps on the button that brings it back. Only JumpOverlay reads
/// `away` in a body; the feed writes it from its scroll callbacks and reads `taps` alone, so the button's coming and going
/// redraws the button and nothing else.
@MainActor @Observable final class FeedJump {
    var away = false
    var taps = 0
    func set(_ on: Bool) { if away != on { away = on } }
}

private struct JumpOverlay: View {
    let state: FeedJump
    var body: some View {
        ZStack {
            if state.away {
                JumpButton { state.taps += 1 }
                    .padding(.bottom, 12)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: state.away)
    }
}

/// Messages', Telegram's and ChatGPT's button over the feed when the user has scrolled away from its end.
private struct JumpButton: View {
    var action: () -> Void

    var body: some View {
        Button("Scroll to Bottom", systemImage: "arrow.down", action: action)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityIdentifier("jumpToBottom")
    }
}

struct Transcript: View {
    let route: Route
    let feedJump: FeedJump
    /// A tap on the live line while helpers run under the chat (or ran in this stretch of work): their list.
    var onLine: (() -> Void)? = nil
    @Environment(AmboModel.self) private var model
    @State private var builder = FeedBuilder()

    var body: some View {
        let c: OpenChat? = { if case .chat(let id) = route, model.current?.id == id { return model.current }; return nil }()
        // The feed is made once the Mac's chat is here, so its first layout has its rows and stands at their end. A new chat has
        // nothing to wait for.
        if route != .new, c?.loaded != true {
            Waiting(live: model.phase == .live, why: model.refusal)
        } else {
            let all = c.map {
                builder.rows($0, openRuns: model.openRuns, openSteps: model.openSteps, live: model.phase == .live,
                             helpers: model.helpersChat == $0.id && !model.helpers.isEmpty)
            } ?? []
            let (rows, place) = FeedPlace.mark(all, model.found.flatMap { $0.chat == c?.id ? $0 : nil })
            let jump = feedJump
            GeometryReader { g in
                Feed(rows: rows, route: route, chat: c?.id, insets: EdgeInsets(top: g.safeAreaInsets.top, leading: 0, bottom: g.safeAreaInsets.bottom, trailing: 0), jumps: jump.taps, sends: model.sends, place: place,
                     start: model.start.flatMap { $0.chat == c?.id ? $0 : nil }, model: model,
                     // A moment later: the feed may say it while SwiftUI updates this very screen.
                     away: { on in DispatchQueue.main.async { jump.set(on) } },
                     // Once per open, after open.shown (AmboModel): the feed's end was drawn in sight.
                     reachedEnd: { if let c { Diag.log("open.end", ["chat": c.id.uuidString]) } },
                     onLine: onLine)
                    // Under the bars above and below only. Sideways too, on the iPad's split view the feed was laid over the whole window's width from
                    // the list's edge on, and its text stood a list's width to the right, cut off by the screen (2026-12-20).
                    .ignoresSafeArea(edges: .vertical)
            }
            .modifier(MacFileLinks(chat: c?.id))
        }
    }
}

struct UserPill: View {
    let message: RemoteMessage
    var onQuote: ((String) -> Void)?
    @Environment(\.foundWords) private var words
    static let stampFont = Font.caption2.monospacedDigit()

    /// The user's words as typed, the web addresses in them as links.
    private static func linked(_ text: String, _ words: SearchWords?) -> AttributedString {
        var out = AttributedString(text)
        out.mark(words)
        guard text.contains("http") || text.contains("www."), let detector else { return out }
        for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = m.url, let r = Range(m.range, in: text), let at = Range(r, in: out) else { continue }
            out[at].link = url
            out[at].underlineStyle = .single
        }
        return out
    }
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                // The user's files as the Mac has them (pictures at their proportions, the rest as chips); from a Mac
                // before media, their names only.
                if let media = message.media, !media.isEmpty {
                    MediaList(files: media.filter { $0.src == nil }, alignment: .trailing, pictureWidth: 220)
                } else {
                    ForEach(message.files, id: \.self) { name in
                        Label(name, systemImage: FileIcon.symbol(name))
                            .font(.footnote)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(.secondarySystemFill), in: Capsule())
                    }
                }
                let quote = message.quote ?? ""
                let stamp = MessageTimes.text(message.date)
                if quote.isEmpty && message.text.isEmpty {
                    // Files alone: no bubble to hold the time, so it stands under them at the right (none).
                    time(stamp)
                }
                if !quote.isEmpty || !message.text.isEmpty {
                    QuotedColumn {
                        if !quote.isEmpty { QuoteBar(text: quote) }
                        let pieces = QuoteText.split(message.text)
                        ForEach(Array(pieces.enumerated()), id: \.offset) { i, p in
                            switch p {
                            case .quote(let q): QuoteBar(text: q)
                            case .text(let t):
                                if i < pieces.count - 1 { SwiftUI.Text(Self.linked(t, words)) } else {
                                    // The user's send time inside the bubble at its bottom right (MessageTimes, MarkdownBlocks.swift),
                                    // Telegram's way: an invisible copy of the time ends the user's last line and keeps its room (on a
                                    // full line it takes a line of its own), the time itself stands in the corner. The space
                                    // before it, widened, is the least gap and the one place the line may break.
                                    SwiftUI.Text("\(SwiftUI.Text(Self.linked(t, words)))\(SwiftUI.Text(verbatim: " ").kerning(8))\(SwiftUI.Text(verbatim: stamp).font(Self.stampFont).foregroundStyle(.clear))")
                                        .accessibilityLabel(SwiftUI.Text(verbatim: t))   // the user's words; the time is its own element
                                }
                            }
                        }
                        if case .text? = pieces.last {
                        } else {
                            // A quote alone: the time takes a line of its own under it.
                            SwiftUI.Text(verbatim: stamp).font(Self.stampFont).hidden()
                        }
                    }
                    // In the corner of the bubble's content, not of the user's words: under a quote wider than a short reply
                    // the time stood mid-bubble after «ok». The user's last line keeps the room it needs either way.
                    .overlay(alignment: .bottomTrailing) { time(stamp) }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    // A long press on the user's message: Copy and Quote, as on an answer (Messages and
                    // ChatGPT give a bubble a menu, not a text selection).
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contextMenu {
                        if !message.text.isEmpty {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text; Haptic.tap() }
                            if let onQuote {
                                Button("Quote", systemImage: "text.quote") { onQuote(message.text) }
                            }
                        }
                    }
                }
                if message.notDelivered == true {
                    // The agent has not had it (the Mac decides: ChatController.notDelivered): said under it at the right as
                    // Messages says so, inset by half the bubble's side padding as on the Mac. The next message carries it.
                    SwiftUI.Text(verbatim: "Not Delivered")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 7)
                        .accessibilityIdentifier("notDelivered")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("You")   // who speaks stands only in the place and the colour
        .accessibilityIdentifier("userMessage")
    }

    private func time(_ stamp: String) -> some View {
        SwiftUI.Text(verbatim: stamp)
            .font(Self.stampFont)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("messageTime")
    }
}

/// A quote in the user's message, in the field and in the bubble alike, as the Mac draws it: a faint accent block, a bar down its
/// left side, a closing quote mark at its top right (in the field a cross to take it out).
struct QuoteBar: View {
    let text: String
    var remove: (() -> Void)?
    @Environment(\.foundWords) private var words

    var body: some View {
        SwiftUI.Text({ var a = AttributedString(text); a.mark(words); return a }())
            .accessibilityLabel("Quote: \(text)")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(remove == nil ? 3 : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 11)
            .padding(.trailing, 28)
            .padding(.vertical, 5)
            .background(Color.systemAccent.opacity(0.14))
            .overlay(alignment: .leading) { Color.systemAccent.frame(width: 3) }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if let remove {
                    Button("Remove Quote", systemImage: "xmark.circle.fill", action: remove)
                        .labelStyle(.iconOnly)
                        .font(.subheadline)
                        .modifier(RemoveLook())
                        .buttonStyle(.plain)
                        .modifier(SmallTap())
                        .padding(5)
                } else {
                    Image(systemName: "quote.closing")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.systemAccent)
                        .padding(7)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutValue(key: QuotedColumn.IsQuote.self, value: true)
    }
}

/// The user's words and quotes under each other in a bubble: the bubble hugs the words as before, a quote asks for its own
/// words' width, and every quote is then as wide as the bubble.
struct QuotedColumn: Layout {
    struct IsQuote: LayoutValueKey { static let defaultValue = false }
    var spacing: CGFloat = 6

    private func width(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        let most = proposal.width ?? .infinity
        return subviews.map { s in
            s[IsQuote.self] ? min(s.sizeThatFits(.unspecified).width, most) : s.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).width
        }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = width(proposal, subviews)
        let h = subviews.map { $0.sizeThatFits(ProposedViewSize(width: w, height: nil)).height }.reduce(0, +)
        return CGSize(width: w, height: h + spacing * CGFloat(max(subviews.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for s in subviews {
            let p = ProposedViewSize(width: bounds.width, height: nil)
            s.place(at: CGPoint(x: bounds.minX, y: y), proposal: p)
            y += s.sizeThatFits(p).height + spacing
        }
    }
}

enum FileIcon {
    static func symbol(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic", "gif", "webp", "tiff", "bmp"].contains(ext) { return "photo" }
        if ["mov", "mp4", "m4v"].contains(ext) { return "film" }
        if ["mp3", "m4a", "wav", "aac"].contains(ext) { return "waveform" }
        return "doc"
    }
}
