// «Ambo» in the system Share sheet: a small sheet of Apple's own controls (a form with the message, what is shared,
// and a «Chat» picker: the chats as the app last saw them, or a new chat), Cancel and Send. Send goes straight to the
// Mac (its own connection with the stored pairing: files uploaded, then `send` or `new`); it is kept in ShareInbox
// meanwhile. When the Mac cannot be reached in a few seconds, it lands in that chat's field the next time Ambo opens; when it
// went out and no answer came, the app asks the Mac again under the same id. (SLComposeServiceViewController was the first try: on iOS 26.0 its title bar
// throws a layout exception and the extension dies.)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let host = UIHostingController(rootView: ShareSheet(providers: providers, typed: { [weak self] in
            self?.isModalInPresentation = $0   // a swipe down threw away what was typed; Cancel is there
        }) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ShareSheet: View {
    private enum Text {
        static let title = "Ambo"
        static let message = "Message"
        static let chat = "Chat"
        static let newChat = "New Chat"
        static let cancel = "Cancel"
        static let send = "Send"
        static let notPaired = "Pair this device in Ambo first."
        static let parked = "Not Sent Yet"
        static let parkedNote = "Your Mac did not answer. The message waits in Ambo, in that chat's field."
        static let waits = "The message waits in Ambo, in that chat's field."
        static let unconfirmedNote = "Your Mac did not confirm the message. Ambo will finish sending it when you open it."
        static let lost = "Some items could not be read."
        static let unkept = "Not Sent"
        static let unkeptNote = "The message could not be saved on this device."
        static let ok = "OK"
    }

    let providers: [NSItemProvider]
    let typed: (Bool) -> Void
    let done: () -> Void
    @State private var text = ""
    /// nil: a new chat. The top one was an unrelated agent's as often as not, and Send there cannot be taken back.
    @State private var chat: UUID?
    @State private var loaded: [ShareLoader.Loaded] = []
    @State private var slot = ShareInbox.slot()
    @State private var loading = true
    @State private var sending = false
    @State private var parked = false
    @State private var unconfirmed = false
    /// The Mac's own words when it refused the message (the chat gone, the model gone).
    @State private var reason: String?
    @State private var lost = false
    @State private var unkept = false
    private let chats = Vault.chats
    private let paired = Vault.payload != nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(Text.message, text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .onChange(of: text) { typed(!text.isEmpty) }
                        .accessibilityIdentifier("shareText")
                    ForEach(Array(loaded.enumerated()), id: \.offset) { _, item in
                        switch item {
                        case .file(let u): Label(u.lastPathComponent, systemImage: "doc")
                        case .text(let t): Label(t, systemImage: "link").lineLimit(2)
                        }
                    }
                    if loading { ProgressView() }
                }
                Section {
                    Picker(Text.chat, selection: $chat) {
                        SwiftUI.Text(Text.newChat).tag(UUID?.none)
                        ForEach(chats) { SwiftUI.Text($0.title).tag(UUID?.some($0.id)) }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("shareChat")
                } footer: {
                    if !paired { SwiftUI.Text(Text.notPaired) }
                }
            }
            .navigationTitle(Text.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Text.cancel, role: .cancel) {
                        try? FileManager.default.removeItem(at: slot)
                        done()
                    }
                    .disabled(sending)   // on its way: it may be with the agent already
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else {
                        Button(Text.send) { send() }
                            .disabled(!paired || loading || (loaded.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                            .accessibilityIdentifier("shareSend")
                    }
                }
            }
        }
        // Closing as after a send told the user the agent had it.
        .alert(Text.parked, isPresented: $parked) {
            Button(Text.ok) { done() }
        } message: { SwiftUI.Text(unconfirmed ? Text.unconfirmedNote : reason.map { "\($0) \(Text.waits)" } ?? Text.parkedNote) }
        .alert(Text.lost, isPresented: $lost) {
            Button(Text.ok) {}
        }
        .alert(Text.unkept, isPresented: $unkept) {
            Button(Text.ok) {}
        } message: { SwiftUI.Text(Text.unkeptNote) }
        .tint(.primary)   // Cancel and Send in label colour, as the app's chrome
        .task {
            var out: [ShareLoader.Loaded] = []
            for p in providers {
                if let l = await ShareLoader.load(p, into: slot) { out.append(l) } else { lost = true }
            }
            loaded = out
            loading = false
        }
    }

    private func send() {
        sending = true
        let files = loaded.compactMap { if case .file(let u) = $0 { return u } else { return nil } }
        let extra = loaded.compactMap { if case .text(let t) = $0 { return t } else { return nil } }
        // The shared page's address or text goes after what the user typed, each on its own line.
        let full = ([text] + extra).filter { !$0.isEmpty }.joined(separator: "\n")
        let chat = chat
        let slot = slot
        let req = UUID()
        // Kept before anything is sent: the sheet swiped away, or the extension ended, lost it without a word.
        let item = SharedItem(chat: chat, text: full, files: files, req: req, mac: Vault.payload?.pin)
        guard ShareInbox.put(item) else { sending = false; unkept = true; return }
        Task {
            switch await Self.sendNow(item, req: req) {
            case .taken:
                ShareInbox.remove(req)
                try? FileManager.default.removeItem(at: slot)
                done()
            case .app:
                done()
            case .notSent(let why):
                reason = why
                parked = true
            case .unconfirmed:
                unconfirmed = true
                parked = true
            }
        }
    }

    /// notSent: the Mac's reason when it refused; nil when it was not reached.
    private enum Outcome { case taken, app, notSent(String?), unconfirmed }

    /// Straight to the Mac.
    private static func sendNow(_ item: SharedItem, req: UUID) async -> Outcome {
        let s = MacSession()
        var defaults: (model: String, effort: String) = ("", "")
        var refused: String?, closed: String?, taken = false
        s.onFrame = { f in
            if f.t == .welcome { defaults = (f.model ?? f.models?.first?.id ?? "", f.effort ?? "") }
            if f.t == .error, f.req == req { refused = f.text ?? "" }
            if f.t == .error, f.req == nil, s.phase != .live { closed = f.text }   // not paired any more, another version
            if f.t == .sent, f.req == req { taken = true }
        }
        s.connect()
        // Its wait ends when the attempt does, so the limit closes the attempt.
        let limit = Task { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled, s.phase != .live { s.disconnect() } }
        let live = await s.waitLive()
        limit.cancel()
        guard live else { s.disconnect(); return .notSent(closed) }
        var ids: [UUID] = []
        do {
            for f in item.files { ids.append(try await s.upload(f, name: f.lastPathComponent)) }
        } catch {
            defer { s.disconnect() }
            return ShareInbox.holds(req) ? .notSent(s.phase == .live ? error.localizedDescription : nil) : .app
        }
        var f: Frame
        if let chat = item.chat {
            f = Frame(.send)
            f.chat = chat
        } else {
            f = Frame(.new)
            f.model = defaults.model
            f.effort = defaults.effort
        }
        f.text = item.text
        f.uploads = ids
        f.req = req
        // The app was opened meanwhile and has taken it: it sends it.
        guard ShareInbox.holds(req) else { s.disconnect(); return .app }
        var out = item
        out.transmitted = true
        ShareInbox.put(out)
        s.send(f)
        // The Mac says it has it, or why it does not take it (the chat gone, no such model); with neither, or a refusal, the
        // share stays for the app, as when the Mac was out of reach: it must not be lost.
        for _ in 0..<80 where refused == nil && !taken { try? await Task.sleep(for: .milliseconds(100)) }
        s.disconnect()
        if taken { return .taken }
        // Refused, it is in nobody's hands: the field has it again.
        if let why = refused {
            if ShareInbox.holds(req) { ShareInbox.put(item) }
            // Said in the Mac's words, as the app says them: «did not answer» was untrue of a Mac that answered no.
            return .notSent(why.isEmpty ? nil : why)
        }
        return .unconfirmed
    }
}

/// One shared item: a file copied into the share's folder (a photo as JPEG, so the Mac's model reads it), or text
/// (a web page's address, plain text).
enum ShareLoader {
    enum Loaded {
        case file(URL)
        case text(String)
    }

    static func load(_ p: NSItemProvider, into folder: URL) async -> Loaded? {
        if p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !u.isFileURL {
                return .text(u.absoluteString)
            }
        }
        // Selected words come as plain and styled text at once (Notes, Safari), and became a file; a text file gives no String here.
        let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.allSatisfy({ t in [UTType.text, .rtfd, .flatRTFD, .webArchive].contains { t.conforms(to: $0) } }),
           p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let t = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String { return .text(t) }
        }
        // A photo in a format the Mac's model may not read (HEIC) is made a JPEG.
        if p.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           !p.hasItemConformingToTypeIdentifier(UTType.jpeg.identifier),
           !p.hasItemConformingToTypeIdentifier(UTType.png.identifier),
           !p.hasItemConformingToTypeIdentifier(UTType.gif.identifier) {
            if let u = await copy(p, type: .image, into: folder) {
                var jpg = u.deletingPathExtension().appendingPathExtension("jpg")
                if FileManager.default.fileExists(atPath: jpg.path) {
                    jpg = folder.appendingPathComponent(UUID().uuidString.prefix(4) + " " + jpg.lastPathComponent)
                }
                if await JPEGCopy.write(u, to: jpg, most: 4096) {
                    try? FileManager.default.removeItem(at: u)
                    return .file(jpg)
                }
                return .file(u)
            }
        }
        // Of a photo offered in several formats, one the models read.
        let photo = types.first?.conforms(to: .image) == true ? [UTType.gif, .jpeg, .png] : []
        let type = photo.first { p.hasItemConformingToTypeIdentifier($0.identifier) } ?? types.first { $0.conforms(to: .data) } ?? .data
        if let u = await copy(p, type: type, into: folder) { return .file(u) }
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let t = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
            return .text(t)
        }
        return nil
    }

    private static func copy(_ p: NSItemProvider, type: UTType, into folder: URL) async -> URL? {
        let suggested = p.suggestedName
        return await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
            _ = p.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else { c.resume(returning: nil); return }
                // The sharing app's name for the item, never a path: «../» in it wrote outside the share's folder, into
                // the app group the reminders and the pairing live in (the app's drops do the same, Drop.swift).
                let name = (suggested.map { n in
                    SharedName.of(n, file: url)
                } ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "-")
                var dest = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: dest.path) {
                    dest = folder.appendingPathComponent(UUID().uuidString.prefix(4) + " " + name)
                }
                c.resume(returning: (try? FileManager.default.copyItem(at: url, to: dest)) != nil ? dest : nil)
            }
        }
    }
}
