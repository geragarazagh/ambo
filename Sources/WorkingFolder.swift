import Foundation

/// The folder chats run in (Settings ▸ General ▸ Working folder; the welcome window asks for it on a first launch): the
/// models read and write files there, and paths in work steps are shown relative to it. A chat keeps the folder of its
/// first turn (Chat.folder), so a resumed session finds its transcript where the CLI left it.
enum WorkingFolder {
    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "workingFolder"
    /// What was chosen, also while it is gone (a disk unplugged, a project renamed): a chat then says so and starts nothing.
    /// Falling back to the home folder ran agents, which ask for nothing, over the whole of it. Never chosen: the home folder.
    static var current: String {
        get {
            UserDefaults.standard.string(forKey: defaultsKey) ?? NSHomeDirectory()
        }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set((newValue as NSString).standardizingPath, forKey: defaultsKey) }
    }

    /// Whether a folder was ever chosen (the welcome window asks once).
    static var chosen: Bool { UserDefaults.standard.string(forKey: defaultsKey) != nil }

    // nosemgrep (the name of a settings key, not a secret)
    static let recentKey = "recentFolders"
    /// Folders chats were given (Folder in the composer's + menu, `ambo-cli chat-folder`), newest first, the ones still there.
    static var recent: [String] { (UserDefaults.standard.stringArray(forKey: recentKey) ?? []).filter { isFolder($0) } }
    static func used(_ p: String) {
        let path = (p as NSString).standardizingPath
        // nosemgrep (a setting of the app, not sensitive data)
        UserDefaults.standard.set(Array(([path] + (UserDefaults.standard.stringArray(forKey: recentKey) ?? []).filter { $0 != path }).prefix(12)), forKey: recentKey)
    }
    /// What the Folder menus offer: the working folder, then the recent ones; with each its name, longer where two are alike
    /// («app», «Merum/app»).
    static func choices(with own: String? = nil) -> [(path: String, name: String)] {
        var paths = [current]
        for p in (own.map { [$0] } ?? []) + recent where !paths.contains(p) { paths.append(p) }
        let last = paths.map { ($0 as NSString).lastPathComponent }
        return paths.map { p in
            let n = (p as NSString).lastPathComponent
            guard last.filter({ $0 == n }).count > 1 else { return (p, n) }
            return (p, ((p as NSString).deletingLastPathComponent as NSString).lastPathComponent + "/" + n)
        }
    }

    /// On a network disk that says nothing (asleep, or gone) it is taken as there: refused, a chat went to work in another folder.
    static func isFolder(_ p: String) -> Bool {
        FarDisk.ask(p, true) {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
        }
    }

    /// As a reader writes it: «~/Projects», «~», «/Volumes/Work».
    static func display(_ p: String) -> String {
        let home = NSHomeDirectory()
        if p == home { return "~" }
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}
