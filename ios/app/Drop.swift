// What is dropped onto a chat (screenshots dragged onto the iPhone's composer showed the «+2»
// badge and were not attached; whatever is dropped, many screenshots at once or files, attaches at once, as Messages
// takes it). The cause: the composer had no drop destination at all, only the text field's own, which takes text and
// nothing else. Now the whole chat screen takes any item (SwiftUI's onDrop with the items' providers, Apple's way):
// each becomes a file in the outbox, in the order dropped; pictures as PNG, JPEG, GIF or WebP as they come (HEIC made
// JPEG, which the models read), video and any other file as they are; text that is only text goes into the field.
import SwiftUI
import UniformTypeIdentifiers

enum DropIntake {
    /// The pictures a model reads, kept as they come; any other picture becomes a JPEG.
    private static let readable: [UTType] = [.png, .jpeg, .gif, .webP]

    struct Result {
        var files: [URL] = []
        var text: [String] = []
    }

    @MainActor static func load(_ providers: [NSItemProvider]) async -> Result {
        var out = Result()
        for (i, p) in providers.enumerated() {
            if let u = await file(p, index: i + 1, of: providers.count) { out.files.append(u) }
            else if let t = await text(p) { out.text.append(t) }
        }
        return out
    }

    private static func file(_ p: NSItemProvider, index: Int, of count: Int) async -> URL? {
        let types = p.registeredContentTypes
        if types.contains(where: { $0.conforms(to: .image) }) {
            if let t = readable.first(where: { r in types.contains { $0.conforms(to: r) } }),
               let u = await copy(p, type: t, name: name(p, ext: t.preferredFilenameExtension, index: index, of: count)) {
                return u
            }
            // HEIC, TIFF and the like: the picture itself, as a JPEG.
            if let u = await copy(p, type: .image, name: "source") {
                defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
                let url = AmboModel.outboxSlot().appendingPathComponent(name(p, ext: "jpg", index: index, of: count))
                if await JPEGCopy.write(u, to: url) { return url }
            }
        }
        // Text alone (a selection dragged from Safari or Notes) is text, not a file; a URL of a web page too. Such a selection offers
        // a web archive or an RTFD beside its words, and came as that file.
        let named = UTType(filenameExtension: ((p.suggestedName ?? "") as NSString).pathExtension).map { !$0.isDynamic } ?? false
        if !named, types.contains(where: { $0.conforms(to: .text) }), !types.contains(where: { $0.conforms(to: .fileURL) }) { return nil }
        let fileTypes = types.filter { t in
            // A name with a text file's extension is a file's (Files): source, JSON and CSV landed in the field as words, or were
            // refused. «Notes 10.15» and «example.com» only hold a dot.
            !(t.conforms(to: .text) || t.conforms(to: .url)) || t.conforms(to: .fileURL)
                || (t.conforms(to: .text) && UTType(filenameExtension: ((p.suggestedName ?? "") as NSString).pathExtension, conformingTo: .text).map { !$0.isDynamic } == true)
        }
        guard let t = fileTypes.first(where: { $0.conforms(to: .data) || $0.conforms(to: .package) }) ?? fileTypes.first else { return nil }
        return await copy(p, type: t, name: nil)
    }

    /// The item's file, copied into a new outbox folder while the system holds it (it is gone once the callback returns).
    private static func copy(_ p: NSItemProvider, type: UTType, name: String?) async -> URL? {
        let suggested = p.suggestedName
        return await withCheckedContinuation { (k: CheckedContinuation<URL?, Never>) in
            _ = p.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else { k.resume(returning: nil); return }
                var n = name ?? url.lastPathComponent
                if name == nil, let s = suggested, !s.isEmpty {
                    n = SharedName.of(s, file: url)
                }
                let dest = AmboModel.outboxSlot().appendingPathComponent(n.replacingOccurrences(of: "/", with: "-"))
                k.resume(returning: (try? FileManager.default.copyItem(at: url, to: dest)) != nil ? dest : nil)
            }
        }
    }


    private static func text(_ p: NSItemProvider) async -> String? {
        guard p.canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<String?, Never>) in
            _ = p.loadObject(ofClass: String.self) { s, _ in k.resume(returning: s) }
        }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()

    /// The item's own name when it has one, else as the Mac names a screenshot, numbered when several came at once.
    private static func name(_ p: NSItemProvider, ext: String?, index: Int, of count: Int) -> String {
        let e = ext.map { "." + $0 } ?? ""
        if let s = p.suggestedName, !s.isEmpty { let known = UTType(filenameExtension: (s as NSString).pathExtension).map { !$0.isDynamic } ?? false
            return (known ? (s as NSString).deletingPathExtension : s) + e
        }
        return "Image " + stamp.string(from: Date()) + (count > 1 ? " \(index)" : "") + e
    }
}

extension View {
    /// Anything dropped on the view attaches to the route's draft at once.
    func takesDrops(into route: Route, model: AmboModel) -> some View {
        onDrop(of: [.item], isTargeted: nil) { providers in
            model.take(providers, into: route)
            return true
        }
    }
}

extension AmboModel {
    /// What was dropped on the chat or pasted into its field.
    func take(_ providers: [NSItemProvider], into route: Route) {
        let load = beginLoading(route)
        Task { @MainActor in
            let r = await DropIntake.load(providers)
            let route = load.route
            let lost = r.files.count + r.text.count < providers.count
            defer { endLoading(load, lost: lost) }
            attach(r.files, load)
            if lost { say("Some items could not be read.") }
            for t in r.text {
                let d = Data(t.utf8)
                if LongText.isLong(d) { attachText(d, to: route); continue }
                let old = drafts[route]?.text ?? ""
                setText(old.isEmpty ? t : old + "\n" + t, in: route)
            }
        }
    }
}
