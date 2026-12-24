// A chat in a window of its own (Open in New Window, as Siri AI, Notes and Messages open one): the chat alone, its
// title in the title bar. It shares the chat's controller with the main window, so both show the same stream. It
// closes when its chat is deleted; it is not brought back at the next launch.
import AppKit

@MainActor final class StandaloneWindowController: QuickLookWindowController, NSWindowDelegate, NSToolbarDelegate {
    let pane = ChatPane()
    let chatID: UUID
    var onClose: ((StandaloneWindowController) -> Void)?
    private let fieldEditor = PlainFieldEditor.make()
    private var observer: NSObjectProtocol?

    init(chat id: UUID, cascadeFrom main: NSWindow?) {
        chatID = id
        let w = AppWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        super.init(window: w)
        w.contentViewController = pane
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.tabbingMode = .disallowed
        w.collectionBehavior = [.fullScreenPrimary]
        // As a note opened in its own window in Notes: the chat's title on the bar (with its tokens and the limits under
        // it, TitleBar.swift) and the options menu, the transcript scrolling under it with the system's edge effect.
        w.titleVisibility = .hidden
        let tb = NSToolbar(identifier: "Ambo Chat")
        tb.delegate = self
        tb.displayMode = .iconOnly
        // One fixed set: no Customize Toolbar…, and no Icon and Text /
        // Icon Only / Text Only on a right-click (on by default for apps linked on macOS 15 and later).
        tb.allowsUserCustomization = false
        tb.allowsDisplayModeCustomization = false
        w.toolbar = tb
        w.toolbarStyle = .unified
        // As the main window with its sidebar hidden: never narrower than the whole reading column.
        let minPane = NSSize(width: WindowGeometry.paneMinimumWidth(column: TranscriptView.baseColumnWidth,
                                                                    margin: TranscriptView.sideMargin, pane: ChatPane.minimumWidth),
                             height: ChatPane.minimumHeight + WindowGeometry.toolbarHeight)
        w.minSize = minPane
        let screen = main?.screen ?? NSScreen.main
        let v = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = WindowGeometry.standaloneSize(column: TranscriptView.baseColumnWidth, minimumPane: minPane, visible: v)
        var f = NSRect(origin: .zero, size: size)
        if let m = main, m.isVisible {
            // To the right of the main window's top-left, as a new document window cascades.
            f.origin = NSPoint(x: m.frame.minX + 28, y: m.frame.maxY - 28 - size.height)
        } else {
            f.origin = NSPoint(x: v.midX - size.width / 2, y: v.minY + (v.height - size.height) * 2 / 3)
        }
        // Each further chat window a step on from one already there, as documents cascade: on the same spot it hid it.
        let taken = NSApp.windows.filter { $0 !== w && $0.isVisible && $0.windowController is StandaloneWindowController }.map(\.frame.origin)
        while taken.contains(where: { abs($0.x - f.minX) < 2 && abs($0.y - f.minY) < 2 }) { f.origin.x += 28; f.origin.y -= 28 }
        // Whole on the screen: near its foot the composer stood under the Dock or below the edge.
        f.origin.x = max(v.minX, min(f.minX, v.maxX - f.width))
        f.origin.y = max(v.minY, min(f.minY, v.maxY - f.height))
        w.setFrame(f, display: false)
        pane.show(id)
        updateTitle()
        observer = NotificationCenter.default.addObserver(forName: Store.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.storeChanged() }
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func storeChanged() {
        if Store.shared.chats[chatID] == nil { close(); return }   // deleted: the main window has Recently Deleted
        updateTitle()
    }

    private func updateTitle() {
        guard let c = Store.shared.chat(chatID) else { return }
        let t = TestBuild.mark(String(c.listTitle.prefix(300)))
        if window?.title != t { window?.title = t }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.chatTitle, .flexibleSpace, .chatOptions] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .chatTitle: return ChatTitleView.item(pane.titleView)
        case .chatOptions: return ChatOptions.item(pane)
        default: return nil
        }
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { fieldEditor }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        Dictation.shared.closing(pane.composer)
        pane.show(nil)
        onClose?(self)
    }
}
