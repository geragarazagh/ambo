import AppKit

/// Where Save in a file's menu puts the copy (Settings ▸ General ▸ Save files to; `ambo-cli save-to`), after Safari's
/// «File download location»: a folder, or a question for each file. Downloads until something is chosen, as everywhere
/// on the Mac. With a folder the menu has Safari's two items, «Save to “Desktop”» and «Save As…»; asking each time, or
/// with the folder gone (a disk unplugged), only «Save As…».
@MainActor
enum SaveFolder {
    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "saveFolder"
    /// The stored word for «ask each time»; a path is always absolute, so the two cannot meet.
    static let ask = "ask"

    static var downloads: String { folder(.downloadsDirectory, "Downloads") }
    static var desktop: String { folder(.desktopDirectory, "Desktop") }
    private static func folder(_ d: FileManager.SearchPathDirectory, _ name: String) -> String {
        FileManager.default.urls(for: d, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/" + name
    }

    /// The folder, or nil when each file is asked about.
    static var current: String? {
        get { resolve(UserDefaults.standard.string(forKey: defaultsKey)) }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.map { ($0 as NSString).standardizingPath } ?? ask, forKey: defaultsKey) }
    }

    static func resolve(_ stored: String?) -> String? {
        guard let stored else { return downloads }
        return stored != ask && WorkingFolder.isFolder(stored) ? stored : nil
    }

    static func title(_ folder: String) -> String { "Save to “\(FileManager.default.displayName(atPath: folder))”" }
    static let saveAs = "Save As…"

    /// Copies the file into `folder` under its own name, or «name (2).ext», «name (3).ext» when that is taken. Off the
    /// main thread: a clone on the same disk is instant, a copy to another one is not.
    static func save(_ path: String, to folder: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            let name = (path as NSString).lastPathComponent
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            var target = dir.appendingPathComponent(name)
            var n = 2
            while fm.fileExists(atPath: target.path) {
                target = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
                n += 1
            }
            // The file itself, not a link to it: «latest.png -> run-12.png» arrived as a link that led nowhere.
            do { try fm.copyItem(at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), to: target) } catch { report(error) }
        }
    }

    /// The system's save panel on the window in front; it remembers its last folder by itself.
    static func saveAs(_ path: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (path as NSString).lastPathComponent
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let done: (NSApplication.ModalResponse) -> Void = { r in
            MainActor.assumeIsolated {
                guard r == .OK, let target = panel.url else { return }
                replace(target, with: path)
            }
        }
        // Not on Quick Look's panel, which is key while a file is looked at.
        if let w = [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }).first(where: { !($0 is NSPanel) }) { panel.beginSheetModal(for: w, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    /// The panel has already asked about a name that is taken. The copy is made beside the target first, so a copy that
    /// fails half-way leaves the file that was there.
    static func replace(_ target: URL, with path: String) {
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()   // the file, not a link to it
        guard target.resolvingSymlinksInPath().path != source.path else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            do {
                guard fm.fileExists(atPath: target.path) else { try fm.copyItem(at: source, to: target); return }
                let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
                defer { try? fm.removeItem(at: dir) }
                let copy = dir.appendingPathComponent(target.lastPathComponent)
                try fm.copyItem(at: source, to: copy)
                _ = try fm.replaceItemAt(target, withItemAt: copy)
            } catch { report(error) }
        }
    }

    /// A full disk, a folder without permission: the system's own words.
    nonisolated private static func report(_ error: any Error) {
        // Not in a block of the main queue: the queue would stand still until OK (answers, the phone, saves).
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = NSAlert(error: error).runModal() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())   // a block given to the loop does not wake it
    }
}

/// Downloads, Desktop, a folder of one's own when chosen, then Ask Each Time (Merum's word) and Other…, in Safari's order.
@MainActor final class SaveFolderPopup: NSPopUpButton {
    static let note = "Save in a file’s menu puts a copy here."
    static let askNote = "Save in a file’s menu asks where to put each file."

    init() {
        super.init(frame: .zero, pullsDown: false)
        target = self
        action = #selector(chosen)
        reload()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        removeAllItems()
        let now = SaveFolder.current
        var folders = [SaveFolder.downloads, SaveFolder.desktop]
        if let now, !folders.contains(now) { folders.append(now) }
        for f in folders {
            // Through the menu, not addItem(withTitle:): that one drops an earlier item of the same title.
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: f), action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: f)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.toolTip = WorkingFolder.display(f)
            item.representedObject = f
            menu?.addItem(item)
        }
        menu?.addItem(.separator())
        menu?.addItem(NSMenuItem(title: "Ask Each Time", action: nil, keyEquivalent: ""))
        menu?.addItem(NSMenuItem(title: "Other…", action: nil, keyEquivalent: ""))
        selectItem(at: now.flatMap { folders.firstIndex(of: $0) } ?? numberOfItems - 2)
    }

    @objc private func chosen() {
        if indexOfSelectedItem < numberOfItems - 1 {
            SaveFolder.current = selectedItem?.representedObject as? String
            return
        }
        reload()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = SaveFolder.current.map { URL(fileURLWithPath: $0) }
        let apply: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            MainActor.assumeIsolated {
                if r == .OK, let url = panel.url { SaveFolder.current = url.path; self?.reload() }
            }
        }
        if let w = window { panel.beginSheetModal(for: w, completionHandler: apply) } else { apply(panel.runModal()) }
    }
}
