// The files a chat shows, from the Mac (pictures and files the model shows are on the phone too:
// in the chat, full screen, copy, save to Photos or Files, share, reply; full quality, video plays). A picture stands
// in the column at its own proportions from the first frame (the Mac sends its size), its preview fetched first; a tap
// fetches the file itself and opens it in Quick Look, Apple's own viewer, which plays video and audio and carries the
// system share sheet (Save Image, Save to Files, Copy); a text file opens in Ambo's own view (TextFileView.swift). A long press: Copy, Save to Photos, Share, Reply. Any other file
// is a chip (icon, name, size) that opens the same way. A file changed on the Mac comes with a new version and is
// fetched again (RemoteFile.stamp).
//
// A picture once decoded is kept in memory (PictureCache) and drawn from there in the first frame of a view made again:
// the feed (Feed.swift) drops the views of rows far from the screen and makes them anew on the way back, and a
// picture kept only in its view's state came back as the grey placeholder, then loaded again, and stayed grey while the
// Mac was not reached (pictures vanished and reappeared late as the user read; UI test
// PictureTests). Each load leaves a line in the diagnostics log (picture.cached / loaded / failed / gone, Diag.swift).
import Photos
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    /// The chat the transcript shows: whose files a picture asks the Mac for.
    @Entry var macChat: UUID? = nil
    /// Whose composer Reply quotes into.
    @Entry var replyRoute: Route? = nil
    /// Opens a file of the Mac an answer links to, by the path in the link.
    @Entry var openMacFile: MacFileOpener? = nil
}

/// Compared by its chat: a bare closure in the environment would redraw every paragraph at each update.
struct MacFileOpener: Equatable {
    let chat: UUID
    let open: @MainActor (String) -> Void
    static func == (a: MacFileOpener, b: MacFileOpener) -> Bool { a.chat == b.chat }
}

private enum FileText {
    static let copy = "Copy"
    static let savePhotos = "Save to Photos"
    static let share = "Share"
    static let reply = "Reply"
    static let saved = "Saved to Photos"
    static let notSaved = "Ambo can’t save to Photos. Allow it in Settings."
}

extension RemoteFile {
    var isPicture: Bool { UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true }
    var isMovie: Bool { UTType(filenameExtension: (name as NSString).pathExtension).map { $0.conforms(to: .audiovisualContent) && !$0.conforms(to: .audio) } == true }
    var sizeText: String? { size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } }
    /// What Reply quotes: the picture as the answer's Markdown names it, a file by its path, so the model knows which.
    var replyText: String { isPicture ? "![\(name)](\(src ?? path))" : path }
}

/// What a picture or chip does on a tap and on a long press, shared by both.
struct FileActions: ViewModifier {
    let file: RemoteFile
    /// A sound's row plays on a tap of its own button; a tap beside it opens nothing.
    var opens = true
    @Binding var busy: Bool
    @Environment(AmboModel.self) private var model
    @Environment(\.macChat) private var chat
    @Environment(\.replyRoute) private var replyRoute
    @State private var opened: URL?
    @State private var share: SharedFile?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { if opens { Task { if let u = await original() { opened = u } } } }
            .contextMenu {
                Button(FileText.copy, systemImage: "doc.on.doc") { Task { await copy() } }
                if file.isPicture || (file.isMovie && file.kind != "audio") {
                    Button(FileText.savePhotos, systemImage: "square.and.arrow.down") { Task { await saveToPhotos() } }
                }
                Button(FileText.share, systemImage: "square.and.arrow.up") {
                    Task { if let u = await original() { share = SharedFile(url: u) } }
                }
                if let replyRoute {
                    Button(FileText.reply, systemImage: "arrowshape.turn.up.left") { model.quote(file.replyText, in: replyRoute) }
                }
            }
            .modifier(FileOpener(url: $opened))
            .sheet(item: $share) { ActivitySheet(items: [$0.url]).presentationDetents([.medium, .large]) }
    }

    /// The file itself, fetched once per version; nil (and the Mac's words shown) when it cannot come.
    private func original() async -> URL? {
        guard let chat else { return nil }
        busy = true
        defer { busy = false }
        do { return try await model.file(file, chat: chat, preview: false) } catch {
            model.say(error.localizedDescription)
            return nil
        }
    }

    private func copy() async {
        guard let u = await original() else { return }
        if file.isPicture, let image = UIImage(contentsOfFile: u.path) {
            UIPasteboard.general.image = image
        } else if let p = NSItemProvider(contentsOf: u) {
            UIPasteboard.general.setItemProviders([p], localOnly: false, expirationDate: nil)
        }
    }

    private func saveToPhotos() async {
        guard let u = await original() else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { model.say(FileText.notSaved); return }
        let movie = file.isMovie
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCreationRequest.forAsset().addResource(with: movie ? .video : .photo, fileURL: u, options: nil)
            }
            Haptic.done()
            model.say(FileText.saved)
        } catch {
            model.say(error.localizedDescription)
        }
    }
}

/// A tap on a link to a file of the Mac opens it as a tap on a chip does: fetched, then Quick Look; the Mac's words when it does
/// not serve it.
struct MacFileLinks: ViewModifier {
    @Environment(AmboModel.self) private var model
    let chat: UUID?
    @State private var opened: URL?
    @State private var coming: Set<String> = []

    func body(content: Content) -> some View {
        content
            .environment(\.openMacFile, chat.map { chat in MacFileOpener(chat: chat) { path in
                // No stamp is known for it, so what was fetched before is not taken for what the file is now.
                let file = RemoteFile(path: path, name: (path as NSString).lastPathComponent, stamp: "link-\(Date().timeIntervalSince1970)")
                guard coming.insert(path).inserted else { return }
                Task {
                    defer { coming.remove(path) }
                    // A large file takes a while, and the link looked dead.
                    let slow = Task { try? await Task.sleep(for: .milliseconds(600)); if !Task.isCancelled { model.say("Opening “\(file.name)”…") } }
                    defer { slow.cancel() }
                    do { opened = try await model.file(file, chat: chat, preview: false) } catch { model.say(error.localizedDescription) }
                }
            } })
            .modifier(FileOpener(url: $opened))
    }
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// The pictures decoded in this run, by file and version, for as long as the app runs: a row the transcript makes again
/// shows its picture at once, the Mac reached or not. Its own small LRU, not NSCache: NSCache evicts by a policy of its
/// own at moments the app does not see (it is reported to empty when the app goes to the background), and the case
/// that matters is exactly the return from the background, the Mac not yet reached. Emptied on a memory warning.
@MainActor enum PictureCache {
    /// Decoded bytes kept at most: about thirty previews of RemoteWire.previewPixels (1280 × 853 × 4 ≈ 4.4 MB each), a
    /// long chat's pictures, and a small share of any iPhone's memory.
    static let limit = 128 << 20
    private static var images: [String: (image: UIImage, bytes: Int)] = [:]
    /// Least recently used first.
    private static var order: [String] = []
    private static var bytes = 0
    private static var watching = false

    /// The key of a picture's preview: its path on the Mac and its version. Not the chat: the same file and version is
    /// the same picture wherever it is shown. Nil for a file the Mac has not got (nothing to show).
    static func key(_ f: RemoteFile) -> String? { f.stamp.map { f.path + "|" + $0 } }

    /// The picture without counting it as used (a view's state made from it).
    static func peek(_ key: String?) -> UIImage? { key.flatMap { images[$0]?.image } }

    static func image(_ key: String) -> UIImage? {
        guard let hit = images[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return hit.image
    }

    static func put(_ image: UIImage, _ key: String) {
        if !watching {
            watching = true
            NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                                   queue: .main) { _ in MainActor.assumeIsolated { clear() } }
        }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(image.size.width * image.size.height * 4)
        if let old = images[key] { bytes -= old.bytes; order.removeAll { $0 == key } }
        images[key] = (image, cost)
        order.append(key)
        bytes += cost
        while bytes > limit, order.count > 1 {
            let k = order.removeFirst()
            bytes -= images.removeValue(forKey: k)?.bytes ?? 0
        }
    }

    static func clear() {
        images = [:]
        order = []
        bytes = 0
    }
}

/// A picture in the column, at its proportions, never wider than it is.
struct PictureView: View {
    let file: RemoteFile
    var alt = ""
    /// The widest it may stand (the user's attachments in the pill are smaller than the answer's pictures).
    var maxWidth: CGFloat = .infinity
    var maxHeight: CGFloat = 460
    @Environment(AmboModel.self) private var model
    @Environment(\.macChat) private var chat
    @State private var image: UIImage?
    /// The version `image` shows (PictureCache.key), so a picture the cache gave at once is not loaded again.
    @State private var shown: String?
    /// Made with its picture from the cache: logged once, at its first load.
    @State private var fromCache = false
    @State private var failed = false
    @State private var busy = false

    init(file: RemoteFile, alt: String = "", maxWidth: CGFloat = .infinity, maxHeight: CGFloat = 460) {
        self.file = file
        self.alt = alt
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        // A row made again (it came near the screen again) draws its picture in its first frame.
        let key = PictureCache.key(file)
        let cached = PictureCache.peek(key)
        _image = State(initialValue: cached)
        _shown = State(initialValue: cached == nil ? nil : key)
        _fromCache = State(initialValue: cached != nil)
    }

    private var ratio: CGFloat {
        guard let w = file.width, let h = file.height, w > 0, h > 0 else { return 4 / 3 }
        return w / h
    }

    var body: some View {
        let natural = file.width.map { CGFloat($0) } ?? maxWidth
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().accessibilityIgnoresInvertColors()
            } else {
                Rectangle().fill(Color(.secondarySystemFill))
                Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
            if busy { ProgressView() }
        }
        .aspectRatio(ratio, contentMode: .fit)
        // As wide as the column allows, never wider than the picture is, and never so wide that a tall one passes
        // `maxHeight`: the width decides the height, so a tall picture is scaled down whole, not cropped.
        .frame(maxWidth: min(natural, maxWidth, maxHeight * ratio))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .modifier(FileActions(file: file, busy: $busy))
        .onDrag { dragItem() }
        .accessibilityElement()
        .accessibilityLabel(alt.isEmpty ? file.name : alt)
        .accessibilityValue(failed ? "Not available" : busy || image == nil ? "Loading" : "")
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityIdentifier("picture-\(file.name)")
        // The path too: a row reused for another picture of the same (or no) version loads that one.
        .task(id: "\(file.path)|\(file.stamp ?? "")|\(model.phase == .live)") { await load() }
    }

    /// Dragged out (into another app, or onto the composer, as Messages lets a picture go): the file itself, fetched
    /// from the Mac when the drop asks for it.
    private func dragItem() -> NSItemProvider {
        let p = NSItemProvider()
        p.suggestedName = (file.name as NSString).deletingPathExtension
        guard let chat else { return p }
        let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .image
        let model = model, file = file
        p.registerFileRepresentation(for: type, visibility: .all, openInPlace: false) { done in
            // The system calls `done` from any thread and expects it once; it is not marked Sendable in the SDK.
            nonisolated(unsafe) let finish = done
            Task { @MainActor in
                do { finish(try await model.file(file, chat: chat, preview: false), false, nil) } catch { finish(nil, false, error) }
            }
            return nil
        }
        return p
    }

    /// Shows the picture of the file's version: from memory, else from the preview fetched earlier in this run (on disk,
    /// so it comes back while the Mac is not reached), else fetched from the Mac once it is reached (the task's id holds
    /// the phase, so it runs again then). Each outcome is a line in the diagnostics log.
    private func load() async {
        let key = PictureCache.key(file)
        if let key, shown == key, image != nil {
            if fromCache {
                fromCache = false
                Diag.log("picture.cached", ["name": file.name])
            }
            _ = PictureCache.image(key)   // used now: the last to go
            return
        }
        guard let chat, let key else {
            // Gone on the Mac (no version): its missing-picture placeholder, not the picture it was.
            if file.stamp == nil { image = nil; shown = nil }
            failed = file.stamp == nil
            return
        }
        if let hit = PictureCache.image(key) {
            image = hit
            shown = key
            failed = false
            Diag.log("picture.cached", ["name": file.name])
            return
        }
        let start = Date()
        var source = "disk"
        var url = model.fetched(file, preview: true)
        if url == nil {
            guard model.phase == .live else { return }
            source = "mac"
            do { url = try await model.file(file, chat: chat, preview: true) } catch {
                failed = true
                Diag.log("picture.failed", ["name": file.name, "ms": Diag.ms(Date().timeIntervalSince(start)), "error": "\(error.localizedDescription)"])
                return
            }
        }
        guard let url else { return }
        let decoded = await Task.detached(priority: .userInitiated) { UIImage(contentsOfFile: url.path)?.preparingForDisplay() }.value
        let ms = Diag.ms(Date().timeIntervalSince(start))
        guard let decoded else {
            failed = true
            Diag.log("picture.failed", ["name": file.name, "ms": ms, "error": "not decoded", "from": source])
            return
        }
        // Kept even when the row went meanwhile: the next one shows it at once.
        PictureCache.put(decoded, key)
        if Task.isCancelled {
            Diag.log("picture.gone", ["name": file.name, "ms": ms, "from": source])
            return
        }
        image = decoded
        shown = key
        failed = false
        Diag.log("picture.loaded", ["name": file.name, "ms": ms, "from": source])
    }
}

/// A file standing in an answer's text: a picture, a film's frame with Play over it (a tap fetches the film and Quick
/// Look plays it), a sound that plays where it stands, anything else a chip that opens in Quick Look.
struct FileInTextView: View {
    let file: RemoteFile
    var alt = ""

    var body: some View {
        switch file.kind {
        case "audio": AudioRow(file: file, title: alt.isEmpty ? (file.name as NSString).deletingPathExtension : alt)
        case "video":
            PictureView(file: file, alt: alt).overlay {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 54))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.45))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        default:
            if file.isPicture { PictureView(file: file, alt: alt) } else { FileChipView(file: file) }
        }
    }
}

/// Any other file: its icon, name and size, as the Mac's chip.
struct FileChipView: View {
    let file: RemoteFile
    @Environment(\.foundWords) private var words
    @State private var busy = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if busy { ProgressView() } else { Image(systemName: FileIcon.symbol(file.name)).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text({ var a = AttributedString(file.name); a.mark(words); return a }())
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let s = file.sizeText {
                    Text(s).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .modifier(FileActions(file: file, busy: $busy))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("file-\(file.name)")
    }
}

/// A message's files that its text does not place: pictures first, then chips.
struct MediaList: View {
    let files: [RemoteFile]
    var alignment: HorizontalAlignment = .leading
    var pictureWidth: CGFloat = .infinity

    var body: some View {
        VStack(alignment: alignment, spacing: 8) {
            ForEach(files.filter(\.isPicture), id: \.path) { PictureView(file: $0, maxWidth: pictureWidth, maxHeight: 320) }
            ForEach(files.filter { !$0.isPicture }, id: \.path) { FileChipView(file: $0) }
        }
    }
}
