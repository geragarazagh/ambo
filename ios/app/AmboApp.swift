// Ambo for iPhone and iPad: the entry. One window: the chat list and a chat (a split view on the iPad, a stack on the
// iPhone, the same NavigationSplitView collapsing as the system does).
import SwiftUI

@main
struct AmboApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AmboModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // The diagnostics log (Diag.swift, shared with the Mac), before anything else runs: in Application Support, not
        // Caches, since lines the Mac has not got yet must survive the system's cache purges. On the main thread, which
        // its stall watchdog samples.
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            Diag.start(root: support)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.pair(link: $0) }
                .alert(PairText.title(model.pairingAsk?.mac ?? ""), isPresented: Binding(
                    get: { model.pairingAsk != nil }, set: { if !$0 { model.pairingAsk = nil } })) {
                    Button(PairText.pair) { model.confirmPairing() }
                    Button(PairText.cancel, role: .cancel) { model.pairingAsk = nil }
                } message: {
                    SwiftUI.Text(model.paired ? PairText.replaces(model.macName) : PairText.only)
                }
                .onAppear { QuickActions.handler = { [model] in model.quickAction($0) } }
        }
        // The Mac's keys on an iPad's keyboard, and its menu bar.
        .commands {
            CommandGroup(replacing: .newItem) { Button("New Chat") { model.newChat() }.keyboardShortcut("n").disabled(!model.paired) }
            CommandGroup(after: .toolbar) { Button("Search Chats") { model.finds += 1 }.keyboardShortcut("f").disabled(!model.paired) }
        }
        .onChange(of: scenePhase, initial: true) { _, p in
            switch p {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }
    }
}

struct RootView: View {
    enum Text {
        static let notPaired = "Not Paired"
        static let otherVersion = "Versions Don’t Match"
        // The Mac's own words: its pane «iPhone & iPad» and its button (Sources/DevicesSettings.swift).
        static let howToPair = "In Ambo on your Mac, choose Settings > iPhone & iPad > Pair iPhone or iPad…, then scan the code with the Camera app here. Both devices must be on the same network."
        static let forMac = "Ambo for Mac"
        static let privacy = "Privacy Policy"
        static let noChat = "No Chat Selected"
    }

    @Environment(\.horizontalSizeClass) private var width
    @Environment(AmboModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // Refused by the Mac, the chats and what was not sent stay to be read; the list says why (ChatList.refused).
        if model.paired, model.refusal == nil || model.hasSomething {
            NavigationSplitView {
                ChatList(beside: width == .regular)
            } detail: {
                Group { switch model.selection {
                case .chat(let id)?:
                    ChatScreen(route: .chat(id))
                    .id(id)
                case .new?:
                    ChatScreen(route: .new)
                case nil:
                    ContentUnavailableView(Text.noChat, systemImage: "bubble.left.and.text.bubble.right")
                } }
                .toolbar { if width == .regular { ToolbarItem(placement: .topBarLeading) { NewChatButton() } } }
            }
            // One look with the Mac: the chrome (back chevron, toolbar buttons, the title menu) in label colours; the
            // accent only where the Mac has it (Send and Stop, the composer's quote, quote bars, links), and always
            // the system's own (Color.systemAccent, set explicitly where used).
            .tint(.primary)
        } else {
            // The first screen of everyone who installs the app: what to do, where the Mac's app is, and the privacy
            // policy, which the App Store asks to be reachable inside the app (guideline 5.1.1(i)).
            ContentUnavailableView {
                Label(model.otherVersion ? Text.otherVersion : Text.notPaired, systemImage: "laptopcomputer.and.iphone")
            } description: {
                // A notice too (a pairing link refused): this screen has no other place for one.
                SwiftUI.Text([model.notice, model.refusal, model.otherVersion ? nil : Text.howToPair].compactMap { $0 }.joined(separator: "\n\n"))
            } actions: {
                Link(Text.forMac, destination: URL(string: "https://geragaraza.com/apps/ambo/")!)
                    .buttonStyle(.bordered)
                Link(Text.privacy, destination: URL(string: "https://geragaraza.com/apps/ambo/privacy/")!)
                    .font(.footnote)
            }
        }
    }
}

/// The question before a pairing link pairs.
enum PairText {
    static func title(_ mac: String) -> String { mac.isEmpty ? "Pair with this Mac?" : "Pair with “\(mac)”?" }
    static let pair = "Pair"
    static let cancel = "Cancel"
    static let only = "Pair only with a Mac of yours: it will see and send to your chats."
    static func replaces(_ mac: String) -> String { "Ambo is paired with “\(mac)”. Pairing with this Mac replaces it." }
}
