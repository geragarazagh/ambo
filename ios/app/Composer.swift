// The composer, as Messages has it on iOS 26: + on the left (Camera, Photos, Files), the field in a glass capsule with
// the quote and the attached files above the text, Send on the right; while the model works and the field is empty
// the button is Stop (the Mac's composer, Composer.swift). Sending while it works steers the turn, as on the Mac.
// The microphone beside Send (only while the Mac has STT) records and the Mac recognises (Dictation.swift): the wave stands in
// the text's place and the microphone becomes «stop»; +, the files, the quotes and Send stay and work, as on the Mac.
// The «/» list (Slash.swift, the Mac's SlashMenu.swift): a «/» that begins the field
// shows, over it, the chat's provider's skills and commands as the Mac lists them, narrowed as the user types, in sections as
// the Mac's; a tap puts «/name » into the field, nothing is sent. Nothing of Ambo's own is added.
import GameController
import PhotosUI
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct Composer: View {
    private enum Text {
        static let placeholder = "Anything"
        static let attach = "Attach"
        static let camera = "Camera"
        static let photos = "Photos"
        static let files = "Files"
        static let send = "Send"
        static let stop = "Stop"
        static let remove = "Remove"
        static let notConnected = "Not Connected"
        static let connecting = "Connecting…"
        static let takeBack = "Edit"
        static let sendNow = "Send Now"
        static let cancel = "Cancel"
        static let unreadable = "Some items could not be read."
        static let dictate = "Dictate"
        static let stopDictation = "Stop Dictation"
        static let dictation = "Dictation"
        static let delete = "Delete"
    }

    let route: Route
    var newModel = ""
    var newEffort = ""
    var newFolder: String?
    /// The height between the title and the keyboard (or the screen's foot).
    var room: CGFloat = 0
    /// What the quotes and files take when all of them are shown, and what the text takes.
    @State private var aboveHeight: CGFloat = 0
    @State private var textHeight: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    @Environment(AmboModel.self) private var model
    @State private var showCamera = false
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    /// For a second after a send the button that turned into Stop takes no tap: the second tap of an impatient thumb stopped
    /// the turn the message had just steered.
    @State private var justSent = false
    @ScaledMetric private var glyph: CGFloat = 30
    @State private var focus = FieldFocus()
    @Environment(\.undoManager) private var undo
    /// The row of the «/» list that a keyboard's Return takes.
    @State private var chosen = 0

    var body: some View {
        @Bindable var model = model
        let draft = model.drafts[route] ?? Draft()
        let waiting = model.outgoing(in: route)
        let reading = (model.loadingFiles[route] ?? 0) > 0
        let open: OpenChat? = { if case .chat(let id) = route, model.current?.id == id { return model.current }; return nil }()
        let queued = open?.queued ?? [], ids = open?.queuedIDs ?? []
        let busy: Bool = { if case .chat(let id) = route { return model.current?.id == id && model.current?.busy == true }; return false }()
        let live = model.phase == .live
        let dictating = model.dictation.has(route)
        let above = !draft.quotes.isEmpty || !draft.attachments.isEmpty
        // As Messages' field: it grows to a point, half of what is in sight, and then its parts scroll. Until 2026-12-23 the quotes, the
        // files and the text had each a limit of its own, and together they covered the chat.
        let most = room > 0 ? max(130, min(room / 2, 340)) : 300
        VStack(spacing: 6) {
            if let n = model.notice {
                SwiftUI.Text(n).font(.footnote).foregroundStyle(.secondary).lineLimit(4).modifier(OnGlass())
                    .accessibilityIdentifier("notice")
            } else if !live, let why = model.refusal {
                SwiftUI.Text(why).font(.footnote).foregroundStyle(.secondary).lineLimit(4).modifier(OnGlass())
                    .accessibilityIdentifier("refusal")
            } else if !live {
                SwiftUI.Text(model.phase == .connecting && !model.unreached ? Text.connecting : Text.notConnected).font(.footnote).foregroundStyle(.secondary).modifier(OnGlass())
            }
            // What has not reached the model yet: queued on the Mac behind the running reply, and what the Mac does not have.
            ForEach(Array(queued.enumerated()), id: \.offset) { i, t in
                PendingRow(symbol: "text.line.first.and.arrowtriangle.forward", text: t, note: "Queued",
                           action: live && i < ids.count ? Text.sendNow : nil) { Haptic.tap(); model.sendNow(ids[i]) }
            }
            ForEach(waiting) { o in
                let files = o.draft.attachments.count
                let here = model.isForThisMac(o)
                let up = model.uploaded.flatMap { $0.id == o.id && files > 0 ? $0 : nil }
                PendingRow(symbol: live && here ? "arrow.up.circle" : "wifi.slash", text: o.draft.whole.isEmpty ? o.draft.attachments.map(\.name).joined(separator: ", ") : o.draft.whole,
                           note: !here ? "For Another Mac" : o.cancel == true ? (live ? "Cancelling…" : "Cancels When Connected") : !live ? "Waits for the Mac"
                               : up.map { $0.all >= AmboModel.long ? Self.part($0.done, $0.all) : "Sending…" } ?? "Sending…",
                           action: model.canTakeBack(o) ? up == nil ? Text.takeBack : Text.cancel : nil) { model.takeBack(o) }
            }
            ForEach(model.receiving.values.sorted { $0.name < $1.name }) { r in
                PendingRow(symbol: "arrow.down.circle", text: r.name, note: Self.part(r.got, r.all), action: Text.cancel) { model.stopReceiving(r.id) }
            }
            ForEach(model.dictation.away(route)) { s in
                // With Send it took the field's words and files along: they are seen here.
                PendingRow(symbol: "waveform", text: ([Text.dictation + " " + Self.length(s.count ?? 0), s.draft?.whole ?? ""] + (s.draft?.attachments.map(\.name) ?? [])).filter { !$0.isEmpty }.joined(separator: " · "),
                           note: !model.dictation.mine(s) ? "For Another Mac" : live && model.dictation.there ? "Recognizing…" : live ? "Waits for STT" : "Waits for the Mac",
                           action: Text.delete) { model.dictation.drop(s, undo: undo) }
            }
            let rows = slashRows(draft)
            if !rows.isEmpty, !dictating {
                SlashList(rows: rows, chosen: GCKeyboard.coalesced == nil ? nil : min(chosen, rows.count - 1)) { put($0) }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button(Text.camera, systemImage: "camera") { showCamera = true }
                    }
                    Button(Text.photos, systemImage: "photo.on.rectangle") { showPhotos = true }
                    Button(Text.files, systemImage: "folder") { showFiles = true }
                } label: {
                    Image(systemName: "plus")
                        .font(.title3)
                        .foregroundStyle(.primary)   // neutral, as the Mac's + (only Send and Stop carry the accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .accessibilityLabel(Text.attach)
                .accessibilityIdentifier("attach")
                .glassEffect(.regular.interactive(), in: Circle())

                VStack(alignment: .leading, spacing: 8) {
                    if above {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                if !draft.quotes.isEmpty { QuotedAnswers(route: route).disabled(dictating) }
                                if !draft.attachments.isEmpty {
                                    ScrollView(.horizontal) {
                                        HStack(spacing: 8) {
                                            ForEach(draft.attachments) { a in
                                                AttachmentChip(attachment: a) { model.remove(a, from: route) }
                                            }
                                        }
                                        .padding([.top, .trailing], 6)   // the × stands out of its picture, and was cut
                                    }
                                    .scrollIndicators(.hidden)
                                }
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { aboveHeight = $0 }
                        }
                        .defaultScrollAnchor(.bottom)
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(aboveHeight, max(Self.leastAbove, most - textHeight - 18)))
                    }
                    HStack(alignment: .bottom, spacing: 6) {
                        if dictating {
                            DictationRow(voice: model.dictation) { Haptic.tap(); model.dictation.cancel(undo: undo) }
                                .transition(Self.turn)
                        } else {
                        ComposerField(text: Binding(
                            get: { model.drafts[route]?.text ?? "" },
                            set: { model.typed($0, in: route) }
                        ), placeholder: Text.placeholder,
                                      lines: max(1, min(8, Int((most - (above ? min(aboveHeight, Self.leastAbove) + 8 : 0) - 24) / line))),
                                      identifier: "composer", focus: focus, menu: rows.isEmpty ? nil : { key in
                                          switch key {
                                          case .up: chosen = max(0, min(chosen, rows.count - 1) - 1)
                                          case .down: chosen = min(rows.count - 1, chosen + 1)
                                          case .take: put(rows[min(chosen, rows.count - 1)])
                                          }
                                      },
                                      onLongText: { model.attachText($0, to: route) }, onItems: { model.take($0, into: route) })
                        .transition(Self.turn)
                        }
                        trailing(draft: draft, busy: busy, reading: reading, live: live, dictating: dictating)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                }
                .padding(.leading, 14)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                // Not interactive: the + menu opens over a tall field (two quotes, a picture), and glass that answers touches took
                // them from the menu; no row of it could be chosen (iOS 27.2, 2026-12-23).
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: 760)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 20,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: model.drafts[route]?.quotes.count ?? 0) { old, new in if new > old, !model.dictation.has(route) { focus.take() } }
        .onChange(of: draft.text) { _, _ in chosen = 0 }
        .onAppear { if route == .new, model.drafts[.new]?.isEmpty ?? true { focus.take() } }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            let load = model.beginLoading(route)
            Task {
                var lost = false
                for item in items {
                    if let f = try? await item.loadTransferable(type: PickedFile.self) { model.attach([f.url], load) } else { lost = true }
                }
                model.endLoading(load, lost: lost)
                if lost { model.say(Text.unreadable) }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let load = model.beginLoading(route)
            Task {
                var copied = await Task.detached(priority: .userInitiated) { urls.compactMap(Self.copyIn) }.value
                // A HEIC as a JPEG, as a photo or a drop comes: the models do not read it. (A TIFF may have pages.)
                for (i, u) in copied.enumerated() where ["heic", "heif"].contains(u.pathExtension.lowercased()) {
                    let jpg = u.deletingPathExtension().appendingPathExtension("jpg")
                    if await JPEGCopy.write(u, to: jpg) { try? FileManager.default.removeItem(at: u); copied[i] = jpg }
                }
                model.attach(copied, load)
                model.endLoading(load, lost: copied.count < urls.count)
                if copied.count < urls.count { model.say(Text.unreadable) }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraView { url in if let url { model.attach([url], to: route) } else { model.say(Text.unreadable) } }
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func trailing(draft: Draft, busy: Bool, reading: Bool, live: Bool, dictating: Bool) -> some View {
        let voice = model.dictation
        if reading {
            ProgressView()
                .frame(width: 34, height: 34)
        }
        if voice.there || dictating {
            Button {
                if voice.recording { Haptic.tap(); voice.end(send: false) } else { focus.leave(); voice.start(route) }
            } label: {
                // The pictures fade, never the button: one with no opacity takes no taps.
                ZStack {
                    Image(systemName: "microphone").font(.system(size: glyph * 0.6)).foregroundStyle(.secondary)
                        .animation(.easeOut(duration: 0.15)) { $0.opacity(dictating ? 0 : 1) }
                    StopMark().frame(width: glyph, height: glyph)
                        .animation(.easeOut(duration: 0.15)) { $0.opacity(dictating ? voice.recording ? 1 : 0.35 : 0) }   // the look alone, not the place
                }
                .frame(width: glyph + 4, height: glyph + 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.recording ? Text.stopDictation : Text.dictate)
            .modifier(SmallTap())
            .disabled(!(voice.recording || voice.canStart))
            .accessibilityIdentifier("dictate")
        }
        // Not while a dictation runs: two squares side by side, one for the voice and one for the model (his word 2026-12-23).
        if busy, !dictating {
            // Beside Send while something is typed: a turn gone wrong could not be stopped until the text was erased.
            Button(Text.stop, systemImage: "stop.circle.fill") { if !justSent { Haptic.tap(); model.stop() } }
                .labelStyle(.iconOnly)
                .font(.system(size: glyph))
                .foregroundStyle(draft.isEmpty ? AnyShapeStyle(.white) : AnyShapeStyle(.primary),
                                 draft.isEmpty ? AnyShapeStyle(Color.systemAccent) : AnyShapeStyle(.quaternary))
                .modifier(SmallTap())
                .disabled(!live)
                .keyboardShortcut(".", modifiers: .command)
                .accessibilityIdentifier("stop")
        }
        if !busy || !draft.isEmpty || dictating {
            let canSend = (dictating ? voice.reading(route)?.send != true : !draft.isEmpty && live) && !reading && !(route == .new && newModel.isEmpty)
            Button(Text.send, systemImage: "arrow.up.circle.fill") {
                Haptic.tap()
                if dictating { voice.end(send: true, model: newModel, effort: newEffort, folder: newFolder); return }
                model.send(route, model: newModel, effort: newEffort, folder: newFolder)
                justSent = true
                Task { try? await Task.sleep(for: .seconds(1)); justSent = false }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: glyph))
            .foregroundStyle(.white, canSend ? AnyShapeStyle(Color.systemAccent) : AnyShapeStyle(.quaternary))
            .modifier(SmallTap())
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("send")
        }
    }

    /// One goes at once, then the other comes, and the field takes its new height in one step, as it does for a pasted text:
    /// the bar over the feed is laid out from its top, so an animated height threw the field up and let it grow down.
    /// the words and the wave are never seen over each other.
    private static let turn = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.1)), removal: .identity)

    /// A quote's two lines stay in sight however long the text.
    private static let leastAbove: CGFloat = 60

    /// «12.4 MB of 310 MB».
    private static func part(_ done: Int, _ all: Int) -> String {
        func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
        return size(done) + " of " + size(all)
    }

    private static func length(_ samples: Int) -> String {
        let s = samples / 16000
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// The «/» list's rows for the field as it is: the open chat's provider's own (a new chat has none until its first
    /// turn tells the Mac its provider's list). The caret is taken to be at the end.
    private func slashRows(_ draft: Draft) -> [SlashEntry] {
        guard let q = SlashMenuLogic.query(draft.text, caret: (draft.text as NSString).length) else { return [] }
        switch route {
        case .chat(let id): return model.current?.id == id ? SlashMenuLogic.filter(model.current?.commands ?? [], q) : []
        case .new:
            let n = model.newCommands
            return n.model == newModel && n.folder == newFolder ? SlashMenuLogic.filter(n.list, q) : []
        }
    }

    /// A row taken: «/name » into the field; never sent.
    private func put(_ e: SlashEntry) { model.setText(e.insertion, in: route) }

    /// A file from Files: copied into the outbox while its security scope is open.
    private nonisolated static func copyIn(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = AmboModel.outboxSlot().appendingPathComponent(url.lastPathComponent)
        return (try? FileManager.default.copyItem(at: url, to: dest)) != nil ? dest : nil
    }
}

/// «Stop» in the microphone's place, as the Mac draws it.
struct StopMark: View {
    var body: some View {
        GeometryReader { g in
            Circle().fill(.red)
            RoundedRectangle(cornerRadius: g.size.width * 0.08, style: .continuous).fill(.white)
                .frame(width: g.size.width * 0.35, height: g.size.width * 0.35)
                .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .accessibilityHidden(true)
    }
}

/// The quotes in the composer, each with the field over it for what the user says before it; the main field answers the last.
private struct QuotedAnswers: View {
    let route: Route
    @Environment(AmboModel.self) private var model
    /// The field being written in stays while it is empty.
    @State private var writing: UUID?

    var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.drafts[route]?.quotes ?? []) { q in
                    if !q.above.isEmpty || writing == q.id {
                        ComposerField(text: Binding(
                            get: { model.drafts[route]?.quotes.first { $0.id == q.id }?.above ?? "" },
                            set: { model.setAbove($0, quote: q.id, in: route) }),
                                      lines: 200, label: "Message",   // the row it stands in scrolls
                                      onEditing: { on in if on { writing = q.id } else if writing == q.id { writing = nil } },
                                      onLongText: { model.attachText($0, to: route) }, onItems: { model.take($0, into: route) })
                    }
                    QuoteBar(text: q.quote) { model.drafts[route]?.remove(quote: q.id) }
                    .padding(.trailing, 10)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("composerQuote")
                }
            }
            .padding(.top, 6)
    }
}

/// The × over a picture or a quote: white on a grey disc, seen on a black picture (3.4:1) and on a white one (6.2:1) alike. The
/// symbol's own × is a hole, and on a dark picture it was black on black (his word 2026-12-23).
struct RemoveLook: ViewModifier {
    func body(content: Content) -> some View {
        content.symbolRenderingMode(.palette).foregroundStyle(.white, Color(white: 0.38))
    }
}

/// A glyph drawn small and tapped as Apple's 44 points: the room around it takes the tap and changes no layout.
struct SmallTap: ViewModifier {
    func body(content: Content) -> some View { content.contentShape(Rectangle().inset(by: -8)) }
}

/// A message that has not reached the model: one line over the field, with what it waits for, and a way to take it back.
struct PendingRow: View {
    let symbol: String
    let text: String
    let note: String
    var action: String?
    var onAction: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var whole = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.footnote).foregroundStyle(.secondary)
            SwiftUI.Text(verbatim: text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text)
                .font(.footnote).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // All of it to read, and to copy: with the Mac gone for good it stands nowhere else.
                .onTapGesture { whole = true }
                .accessibilityAddTraits(.isButton)
                .sheet(isPresented: $whole) {
                    NavigationStack {
                        ScrollView { SwiftUI.Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                            .navigationTitle(note).navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { whole = false } } }
                    }
                    .presentationDetents([.medium, .large])
                }
            SwiftUI.Text(note).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            if let action {
                Button(action, action: onAction).font(.footnote.weight(.medium)).foregroundStyle(Color.systemAccent)
                    .buttonStyle(.plain).modifier(SmallTap())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pending")
    }
}

/// A photo or video from the library, as a file in the outbox (JPEG and H.264 by `.compatible`, so the Mac's model
/// reads it; HEIC it may not).
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in try PickedFile(copying: received.file) }
        FileRepresentation(importedContentType: .movie) { received in try PickedFile(copying: received.file) }
    }

    init(url: URL) { self.url = url }

    init(copying file: URL) throws {
        let dest = AmboModel.outboxSlot().appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        url = dest
    }
}

/// A capsule under the words that stand over the feed. Not glass: beside the field's own in one container it drew Send with a square corner.
private struct OnGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 14).padding(.vertical, 7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct AttachmentChip: View {
    private enum Text {
        static let remove = "Remove"
    }

    let attachment: Attachment
    var removable = true
    var onRemove: () -> Void
    @State private var opened: URL?
    @State private var thumbnail: UIImage?
    @Environment(\.displayScale) private var scale

    private var size: String? {
        let bytes = (try? attachment.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }

    var body: some View {
        VStack(spacing: 3) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill().accessibilityIgnoresInvertColors()
                } else {
                    Image(systemName: FileIcon.symbol(attachment.name)).font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 56, height: 56)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            // Two screenshots look alike this small: a tap shows the one that will go.
            .onTapGesture { opened = attachment.url }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Open \(attachment.name)")
            .accessibilityAction { opened = attachment.url }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            // As the Mac's chip: the name in label, the size in secondary label.
            SwiftUI.Text(attachment.name)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 64)
            if let size {
                SwiftUI.Text(size)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .overlay(alignment: .topTrailing) {
            if removable {
                Button(Text.remove, systemImage: "xmark.circle.fill", action: onRemove)
                    .labelStyle(.iconOnly)
                    .modifier(RemoveLook())
                    .buttonStyle(.plain)
                    .modifier(SmallTap())
                    .accessibilityLabel("\(Text.remove) \(attachment.name)")
                    .offset(x: 4, y: -4)
            }
        }
        .accessibilityElement(children: .contain)
        .modifier(FileOpener(url: $opened))
        .accessibilityIdentifier("attachment-\(attachment.name)")
        .task(id: attachment.url) {
            let r = QLThumbnailGenerator.Request(fileAt: attachment.url, size: CGSize(width: 56, height: 56),
                                                 scale: scale, representationTypes: .all)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).uiImage
        }
    }
}

/// The system camera; the photo becomes a JPEG in the outbox, named as the Mac names a screenshot.
struct CameraView: UIViewControllerRepresentable {
    var onPhoto: (URL?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraView
        init(_ p: CameraView) { parent = p }

        private static let stamp: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            return f
        }()

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) {
                let name = "Photo " + Self.stamp.string(from: Date()) + ".jpg"
                let url = AmboModel.outboxSlot().appendingPathComponent(name)
                parent.onPhoto((try? data.write(to: url)) != nil ? url : nil)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}


/// The «/» list over the composer, drawn as iOS draws suggestions over a field (Messages' mentions): a glass panel of
/// plain rows, the name and its description in the secondary colour, small section headings; the last row nearest the
/// field. At most about six rows show; more scroll.
struct SlashList: View {
    let rows: [SlashEntry]
    /// The one a keyboard's Return takes; nil without a keyboard.
    var chosen: Int?
    let take: (SlashEntry) -> Void

    @ScaledMetric(relativeTo: .caption) private var heading: CGFloat = 34
    @ScaledMetric(relativeTo: .body) private var plain: CGFloat = 38
    @ScaledMetric(relativeTo: .body) private var detailed: CGFloat = 56
    private var height: CGFloat {
        var h: CGFloat = 8
        for (i, e) in rows.enumerated() {
            if i == 0 || rows[i - 1].kind != e.kind { h += heading }
            h += e.detail.isEmpty ? plain : detailed
        }
        return h
    }

    var body: some View {
        ScrollViewReader { at in ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, e in
                    if i == 0 || rows[i - 1].kind != e.kind {
                        SwiftUI.Text(SlashMenuLogic.sectionTitle(e.kind))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                    }
                    Button { take(e) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            SwiftUI.Text(e.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !e.detail.isEmpty {
                                SwiftUI.Text(e.detail)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .background { if i == chosen { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary).padding(.horizontal, 6) } }
                    }
                    .buttonStyle(.plain)
                    .id(i)
                    .accessibilityAddTraits(i == chosen ? .isSelected : [])
                    .accessibilityIdentifier("slashRow")
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: chosen) { _, i in if let i { at.scrollTo(i) } }
        }
        // As tall as its rows, up to about six (a ScrollView takes all the height it is offered otherwise).
        .frame(height: min(300, height))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityIdentifier("slashList")
    }
}
