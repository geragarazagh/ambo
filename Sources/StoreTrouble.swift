// What the person must know of their chats' files: one that could not be read at launch (it stays in its folder; the list just
// lacks it), and a save that failed (a full disk). Each is told once, as the system's alert; nothing is shown otherwise.
import AppKit

@MainActor enum StoreTrouble {
    // nosemgrep (the name of a settings key, not a secret)
    private static let toldKey = "toldUnreadable"
    private static var token: NSObjectProtocol?

    static func start() {
        token = NotificationCenter.default.addObserver(forName: Store.trouble, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { saveFailed() }
        }
        if !Store.shared.listed, !TestShot.offscreen {
            // An empty list looked as if every chat was gone.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    let a = NSAlert()
                    a.alertStyle = .critical
                    a.messageText = "The chats could not be read."
                    a.informativeText = "Their folder can’t be opened: " + WorkingFolder.display(Store.shared.dir.path)
                    show(a) { _ in }
                }
            }
        }
        let names = Store.shared.unreadable.map(\.lastPathComponent)
        let told = Set(UserDefaults.standard.stringArray(forKey: toldKey) ?? [])
        let new = Store.shared.unreadable.filter { !told.contains($0.lastPathComponent) }
        // Files read again since are taken off the told list: one that breaks again later is told again.
        if new.isEmpty {
            let kept = names.filter(told.contains)
            // nosemgrep (names of files already told about, no secret)
            if kept.count != told.count { UserDefaults.standard.set(kept.isEmpty ? nil : kept, forKey: toldKey) }
        }
        guard !new.isEmpty, !TestShot.offscreen else { return }
        // After the window is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                // nosemgrep (the names of chat files that could not be read, not sensitive)
                UserDefaults.standard.set(names, forKey: toldKey)
                let a = NSAlert()
                a.messageText = new.count == 1 ? "1 chat could not be opened." : "\(new.count) chats could not be opened."
                a.informativeText = "The file is damaged or was made by a newer version of Ambo. It is kept."
                a.addButton(withTitle: "OK")
                a.addButton(withTitle: "Show in Finder")
                show(a) { if $0 == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting(new) } }
            }
        }
    }

    private static func saveFailed() {
        guard let why = Store.shared.saveError, !TestShot.offscreen else { return }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "Chats are not being saved."
        a.informativeText = why + " Ambo keeps trying; what is not saved is lost when it quits."
        show(a) { _ in }
    }

    private static func show(_ a: NSAlert, then: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        if let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }), w.attachedSheet == nil {
            a.beginSheetModal(for: w) { r in MainActor.assumeIsolated { then(r) } }
        } else {
            // Not in the main queue's own block: the queue, and every chat with it, would stand still until OK.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { then(a.runModal()) } }
        }
    }
}
