// Files open in the system's Quick Look panel, one click, as in Finder: Space or Esc closes it, ← → step through the
// set it was opened with (every chip of the composer, every attachment of a message). No viewer of our own, no
// Preview.app, no Finder window, and no size of our own: the panel sizes itself to the item, as Finder's Space does
// (measured 2026-12-08: 400×300 px → 410×343 pt panel, 1520×952 px → 1530×995, 3840×2160 → fit to the screen).
import AppKit
import Quartz

@MainActor final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()
    private var items: [URL] = []
    /// The view that was clicked and the clicked item's rect in it: the panel zooms out of it and back into it.
    private weak var sourceView: NSView?
    private var sourceRect = NSRect.zero
    private var sourceIndex = 0

    func show(_ paths: [String], at index: Int) {
        guard !paths.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        items = paths.map { URL(fileURLWithPath: $0) }
        let i = min(max(0, index), items.count - 1)
        rememberSource(index: i)
        // Content first, then the window. The panel sizes itself to the item it holds when it is ordered front and
        // keeps that size while the item changes (as with the arrows); ordered front first, it sized itself to the
        // previous opening's list and index and then showed the clicked image in that frame. Already open (a click on
        // another file made our window key): it shows the new item and becomes key again, so Space, Esc and the
        // arrows keep going to it. The source is set here and again in beginPreviewPanelControl: with a window of
        // ours key the controller is its QuickLookWindowController (the transcript's text view declines it,
        // TranscriptTextView); with another window key there is none, and this is the only source.
        take(panel)
        panel.reloadData()
        panel.currentPreviewItemIndex = i
        panel.makeKeyAndOrderFront(nil)
        FileWatch.shared.watch(paths, by: self) { [weak self] path in self?.fileChanged(path) }
    }

    /// A file of the set changed on disk: the panel shows the new version of the item it shows now, as Finder's does;
    /// the others are read anew when the arrows reach them (the panel asks the data source each time). Closed: the
    /// set is no longer watched.
    private func fileChanged(_ path: String) {
        guard isOpen, let panel = QLPreviewPanel.shared(), panel.dataSource === self else {
            FileWatch.shared.unwatch(self)
            return
        }
        let i = panel.currentPreviewItemIndex
        guard items.indices.contains(i), items[i].path == path else { return }
        Diag.log("ql.refresh", ["path": path])
        panel.refreshCurrentPreviewItem()
    }

    var isOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false) }

    // The window controllers take the panel (QLPreviewPanel looks for a controller up the responder chain).
    func take(_ panel: QLPreviewPanel) { panel.dataSource = self; panel.delegate = self }

    /// The click that asked for the preview is the current event (onPreview keeps its contract, PLAN.md): the view
    /// under it, an inline image or a chip's icon, is the source of the zoom. A view drawing several files (a row of
    /// chips) names the clicked one's rect through QuickLookSource. No click (a menu, a key): no source, the panel fades.
    private func rememberSource(index: Int) {
        sourceView = nil
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp, let content = event.window?.contentView,
              let superview = content.superview,
              let hit = content.hitTest(superview.convert(event.locationInWindow, from: nil)) else { return }
        let point = hit.convert(event.locationInWindow, from: nil)
        sourceView = hit
        sourceRect = (hit as? QuickLookSource)?.quickLookRect(at: point) ?? hit.bounds
        sourceIndex = index
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: NSURL? = MainActor.assumeIsolated { items.indices.contains(index) ? items[index] as NSURL : nil }
        return url
    }

    /// The clicked item zooms out of its place on screen and back into it; any other item (reached with the arrows)
    /// gets .zero, which makes the panel fade, as Finder does for an icon scrolled out of view.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        let url = (item as? NSURL) as URL?
        return MainActor.assumeIsolated {
            guard let view = sourceView, let window = view.window, items.indices.contains(sourceIndex),
                  url == items[sourceIndex] else { return .zero }
            let visible = view.visibleRect.intersection(sourceRect)
            guard !visible.isEmpty else { return .zero }
            return window.convertToScreen(view.convert(visible, to: nil))
        }
    }

    /// Space closes the panel, as in Finder.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers == " " else { return false }
        MainActor.assumeIsolated { panel.orderOut(nil) }
        return true
    }
}

/// A view that shows several files (a row of chips) and says where in it the file at a point is drawn.
@MainActor protocol QuickLookSource: NSView {
    func quickLookRect(at point: NSPoint) -> NSRect?
}

/// A window controller that hands Quick Look its data. QLPreviewPanel calls these on the main thread; the SDK leaves
/// them unannotated.
class QuickLookWindowController: NSWindowController {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLook.shared.take(panel) }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}
