// FinderPictures: a file's picture exactly as Finder draws it, by the system's own means and nothing else.
//
// One file, kept in step across the maker's apps (every app that shows files copies it
// unchanged). The rule: every file is shown as
// Finder shows it, a video by its frame, a PDF or a document by its page, a song by its cover, a text by its first
// lines; a file the system has no picture of keeps the system's icon; no home-made placeholders.
//
// How: Quick Look's own thumbnail generator (QLThumbnailGenerator), asked in icon mode, which is Finder's icon view
// (the page edge and shadow of a document, the frame of a picture), or plain for a tile the app crops itself. Until
// the picture is made, and for good when the system has none (a folder, an app, an archive, an unknown file), the
// icon NSWorkspace gives the file stands in, as Finder shows the icon first. Made off the main thread, one request
// per file and size at a time, cached by path, size, scale, style and the file's version (change date, byte size,
// inode), so an edited file is drawn again; completions run on the main thread.
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Used from the main thread only (no actor annotation, so apps with and without strict concurrency take the file as is).
final class FinderPictures: @unchecked Sendable {   // safe: touched on the main thread only (above)
    static let shared = FinderPictures()

    enum Style {
        /// As Finder's icon view draws the file: Quick Look's icon mode (a document as a page, a picture framed).
        case icon
        /// The bare thumbnail, for a tile that crops or frames it itself.
        case plain
    }

    private let cache = NSCache<NSString, NSImage>()
    private var waiting: [String: [(NSImage) -> Void]] = [:]
    /// Files the system has no picture of at a size: not asked again while they stay unchanged.
    private var none = Set<String>()

    private init() { cache.countLimit = 600 }

    /// The icon Finder gives the file (its own for a folder, an app or a file with a custom icon), or the type's icon
    /// by its extension when the file is gone.
    func icon(for path: String) -> NSImage {
        if FarDisk.exists(path) { return NSWorkspace.shared.icon(forFile: path) }
        let ext = (path as NSString).pathExtension
        return NSWorkspace.shared.icon(for: ext.isEmpty ? .data : (UTType(filenameExtension: ext) ?? .data))
    }

    /// The picture already made for this file at this size, if any.
    func cached(_ path: String, side: CGFloat, scale: CGFloat = 2, style: Style = .icon) -> NSImage? {
        key(path, side, scale, style).flatMap { cache.object(forKey: $0 as NSString) }
    }

    /// What to draw now: the made picture, or the file's icon until it comes.
    func image(_ path: String, side: CGFloat, scale: CGFloat = 2, style: Style = .icon) -> NSImage {
        cached(path, side: side, scale: scale, style: style) ?? icon(for: path)
    }

    /// Asks Quick Look for the file's picture at `side` points; `ready` runs on the main thread once it is made, and
    /// never when the system has none (the icon stays) or the file is gone.
    func request(_ path: String, side: CGFloat, scale: CGFloat = 2, style: Style = .icon, ready: @escaping (NSImage) -> Void) {
        guard let k = key(path, side, scale, style) else { return }
        if let hit = cache.object(forKey: k as NSString) { ready(hit); return }
        if none.contains(k) { return }
        if waiting[k] != nil { waiting[k]?.append(ready); return }
        waiting[k] = [ready]
        let r = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side),
                                             scale: scale, representationTypes: .thumbnail)
        r.iconMode = style == .icon
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, _ in
            let box = rep.map { Box($0.cgImage) }
            DispatchQueue.main.async {
                let me = FinderPictures.shared
                let calls = me.waiting.removeValue(forKey: k) ?? []
                guard let cg = box?.image else { me.none.insert(k); return }
                let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
                me.cache.setObject(img, forKey: k as NSString)
                for c in calls { c(img) }
            }
        }
    }

    /// Whether a request is still out (tests wait on it).
    var busy: Bool { !waiting.isEmpty }

    /// Path, the file's version (change date, byte size, inode: an atomic save replaces the inode and may keep the
    /// date, as a copy with -p does), size in pixels and style: nil for a file that is gone (it keeps its icon).
    private func key(_ path: String, _ side: CGFloat, _ scale: CGFloat, _ style: Style) -> String? {
        let version: String? = FarDisk.ask(path, nil) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            let changed = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let bytes = (a[.size] as? NSNumber)?.int64Value ?? 0
            let inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            return "\(changed)|\(bytes)|\(inode)"
        }
        guard let version else { return nil }
        return "\(Int((side * scale).rounded()))|\(style == .icon ? "i" : "p")|\(version)|\(path)"
    }

    private final class Box: @unchecked Sendable {   // a CGImage is immutable
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
}

/// Draws a picture of FinderPictures into a square as Finder lays an icon out: whole, aspect kept, centred.
func drawFinderPicture(_ im: NSImage, in r: NSRect) {
    let s = im.size
    guard s.width > 0, s.height > 0 else { return }
    let f = min(r.width / s.width, r.height / s.height)
    let w = s.width * f, h = s.height * f
    im.draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver,
            fraction: 1, respectFlipped: true, hints: nil)
}
