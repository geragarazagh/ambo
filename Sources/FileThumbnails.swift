// What a file chip shows and offers, for the composer's chips and the chips above a sent message alike: the file's
// picture exactly as Finder draws it (FinderPictures.swift, the shared file: Quick Look's thumbnail in Finder's icon
// mode, a video's frame, a page, a cover, a text's first lines, the file's own icon until it comes and for good when
// the system has none), its size, and the right-click menu Finder and Mail give an
// attachment. Nothing home-made: no play mark, no crop, no frame of our own.
import AppKit

@MainActor
final class FileThumbnails {
    static let shared = FileThumbnails()
    /// The last picture made of each file, at any size. It stands in while one of a new size is made (a zoom step
    /// asks for another size), and for good once the file is gone: a screen recording may be deleted after reading
    /// them, and a zoom step then left only the type icon until ⌘0 found the old size again.
    private let latest = NSCache<NSString, NSImage>()
    /// Every picture asked of Quick Look, in order (the harnesses check that every kind of file asks).
    private(set) var requested: [String] = []

    /// Whether the file is still there: one stat, cheap enough for every chip each time it is shown or clicked.
    static func exists(_ path: String) -> Bool { FarDisk.exists(path) }

    /// The file's size as Finder writes it («1,2 MB»); nil for a folder, a package or a file that is gone.
    static func sizeText(of path: String) -> String? {
        let bytes: Int64? = FarDisk.ask(path, nil) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path), (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
            return (attrs[.size] as? NSNumber)?.int64Value
        }
        guard let bytes else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The icon Finder gives the file (its own for a folder or an app), drawn until its picture comes.
    func icon(for path: String) -> NSImage { FinderPictures.shared.icon(for: path) }

    /// The picture at `side` points and `scale`, if it was made already.
    func cached(path: String, side: CGFloat, scale: CGFloat) -> NSImage? {
        let hit = FinderPictures.shared.cached(path, side: side, scale: scale)
        if hit != nil { Diag.log("thumb.hit", ["path": path, "px": Int(side * scale)]) }
        return hit
    }

    /// The last picture made of the file at any size, to draw while the right size is made or when it cannot be.
    func anySize(path: String) -> NSImage? {
        let image = latest.object(forKey: path as NSString)
        if image != nil { Diag.log("thumb.standin", ["path": path]) }
        return image
    }

    /// Asks Quick Look for the file's picture, any kind of file; `completion` runs on the main thread only when one
    /// was made (a file the system has no picture of keeps its icon, as in Finder).
    func thumbnail(path: String, side: CGFloat, scale: CGFloat, completion: @escaping (NSImage) -> Void) {
        guard Self.exists(path) else { return }
        let asked = Date()
        if FinderPictures.shared.cached(path, side: side, scale: scale) == nil {
            Diag.log("thumb.miss", ["path": path, "px": Int(side * scale)])
            requested.append(path)
        }
        FinderPictures.shared.request(path, side: side, scale: scale) { image in
            MainActor.assumeIsolated {
                Diag.log("thumb.made", ["path": path, "px": Int(side * scale), "ms": Diag.ms(Date().timeIntervalSince(asked))])
                FileThumbnails.shared.latest.setObject(image, forKey: path as NSString)
                completion(image)
            }
        }
    }

    /// Whether a request is still out (the harnesses wait on it).
    var busy: Bool { FinderPictures.shared.busy }
}

/// Draws a chip's picture into its square as Finder lays an icon out: whole, aspect kept, centred.
@MainActor
enum FileTile {
    static func draw(path: String, thumbnail: NSImage?, in rect: CGRect) {
        drawFinderPicture(thumbnail ?? FileThumbnails.shared.icon(for: path), in: rect)
    }
}

/// The right-click menu of a file chip, in Finder's words: Quick Look, Open, Show in Finder, Copy; in the transcript
/// also Save (SaveFolder.swift: a file or picture of the feed), in the composer Remove. A file that is gone keeps
/// only Remove enabled.
@MainActor
enum FileMenu {
    static let quickLook = "Quick Look"
    static let open = "Open"
    static let showInFinder = "Show in Finder"
    static let copy = "Copy"
    static let remove = "Remove"

    static func make(path: String, preview: @escaping () -> Void, save: Bool = false, remove: (() -> Void)? = nil) -> NSMenu {
        let url = URL(fileURLWithPath: path)
        let exists = FileThumbnails.exists(path)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool, _ run: @escaping () -> Void) {
            let action = MenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            item.target = action
            item.representedObject = action // the item keeps its action alive
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(quickLook, enabled: exists, preview)
        add(open, enabled: exists) { NSWorkspace.shared.open(url) }
        add(showInFinder, enabled: exists) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        menu.addItem(.separator())
        if save {
            if let folder = SaveFolder.current { add(SaveFolder.title(folder), enabled: exists) { SaveFolder.save(path, to: folder) } }
            add(SaveFolder.saveAs, enabled: exists) { SaveFolder.saveAs(path) }
        }
        add(copy, enabled: exists) {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
        }
        if let remove {
            menu.addItem(.separator())
            add(Self.remove, enabled: true, remove)
        }
        return menu
    }

    private final class MenuAction: NSObject {
        let fn: () -> Void
        init(_ fn: @escaping () -> Void) { self.fn = fn }
        @objc func run() { fn() }
    }
}

/// Drags a file of the feed out as the file itself (Finder, the Desktop, Telegram take its URL and copy it), with its
/// picture under the pointer. The file exists, so no promise is needed.
@MainActor
enum FileDrag {
    static func begin(_ path: String, from view: NSView & NSDraggingSource, event: NSEvent, frame: NSRect, image: NSImage) {
        let session = view.beginDraggingSession(with: [item(path, frame: frame, image: image)], event: event, source: view)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    static func item(_ path: String, frame: NSRect, image: NSImage) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
        item.setDraggingFrame(frame, contents: image)
        return item
    }

    /// Outside the app a drop copies the file; inside it nothing takes one.
    static func operation(_ context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? .copy : [] }
}
