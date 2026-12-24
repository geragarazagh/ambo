// A file changed on disk is shown changed, as Finder shows it (a session redrew a /tmp picture at the
// same path, and Ambo kept the old one in the feed and in Quick Look until relaunch).
//
// FileStamp says which version of a file a picture was made from: modification time in ns, size and inode (an atomic
// save replaces the inode and may keep the size; a copy with -p keeps the time). FileWatch tells the views that draw a
// file when its stamp changes: the inline pictures and file chips of the transcript, the composer's chips, the Quick
// Look panel. Each registers its paths while it is in a window and drops them when it leaves; FileWatch keeps one
// FSEvents stream (Apple's file-system event API, file-level events, 0.2 s latency) over their parent folders, folders
// rather than files because an atomic save renames a new file over the old one. Events are filtered by folder on a
// queue of their own, so a busy folder elsewhere (a picture in the home folder hears all of ~/Library) costs the main
// thread nothing; only a hit reaches it, and then one stat per watched file in that folder. Every watched file is also
// re-checked when a window of the app becomes key or the app becomes active: volumes without FSEvents (network shares,
// some external disks) and anything the stream missed. A view that was off screen compares its own stamp when it comes
// back.
import AppKit
import CoreServices
import Synchronization

struct FileStamp: Hashable, Sendable, CustomStringConvertible {
    let mtimeNs: Int64
    let size: Int64
    let inode: UInt64

    /// nil for a file that is gone (or unreadable). The nanoseconds wrap instead of trapping: a file dated outside
    /// 1677...2262 (a network share or a mounted disk image can hold one) overflowed Int64 and crashed every view that
    /// drew it; the stamp only has to change when the file does.
    static func of(_ path: String) -> FileStamp? { FarDisk.ask(path, nil) { read(path) } }
    private static func read(_ path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(mtimeNs: Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec),
                         size: Int64(st.st_size), inode: UInt64(st.st_ino))
    }

    var description: String { "\(mtimeNs)-\(size)-\(inode)" }
}

/// What the window asks of a file on a network disk is asked aside and waited for half a second at most. A disk that went away
/// held the window for as long as the system waits, at every draw of a chat that shows one of its files. Until it answers, its
/// files are shown as gone; then their views look again.
enum FarDisk {
    private struct State { var mounts: [String] = [], read = Date.distantPast, silent: Set<String> = [] }
    private static let state = Mutex(State())
    private final class Answer<T>: @unchecked Sendable { var value: T?, late = false; let done = DispatchSemaphore(value: 0) }   // under `state`

    /// `unknown`: the answer for a disk that says nothing.
    static func ask<T: Sendable>(_ path: String, _ unknown: T, _ read: @escaping @Sendable () -> T) -> T {
        guard let disk = disk(of: path) else { return read() }
        if state.withLock({ $0.silent.contains(disk) }) { return unknown }
        let a = Answer<T>()
        DispatchQueue.global(qos: .userInitiated).async {
            let v = read()
            let late = state.withLock { s in a.value = v; if a.late { s.silent.remove(disk) }; return a.late }
            a.done.signal()
            if late { DispatchQueue.main.async { MainActor.assumeIsolated { FileWatch.shared.back(disk) } } }
        }
        _ = a.done.wait(timeout: .now() + 0.5)
        return state.withLock { s in
            if let v = a.value { return v }
            a.late = true
            s.silent.insert(disk)
            return unknown
        }
    }
    static func exists(_ path: String) -> Bool { ask(path, false) { FileManager.default.fileExists(atPath: path) } }

    /// The network disk a path is on, by the system's own list of mounts, which asks no disk anything.
    static func disk(of path: String) -> String? {
        state.withLock { s in
            // Read once for all the files of a chat.
            if Date().timeIntervalSince(s.read) > 2 { s.mounts = networkMounts(); s.read = Date() }
            return s.mounts.first { path.hasPrefix($0) }
        }
    }
    private static func networkMounts() -> [String] {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return [] }
        var all = Array(repeating: Darwin.statfs(), count: Int(n))
        let got = getfsstat(&all, n * Int32(MemoryLayout.stride(ofValue: all[0])), MNT_NOWAIT)
        return all.prefix(Int(max(0, got))).compactMap { m in
            guard m.f_flags & UInt32(MNT_LOCAL) == 0 else { return nil }
            var name = m.f_mntonname
            let at = withUnsafeBytes(of: &name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return at == "/" ? nil : at + "/"
        }
    }
}

@MainActor
final class FileWatch {
    static let shared = FileWatch()

    /// How long FSEvents gathers events before it delivers them: a picture written in several chunks arrives as one.
    static let latency: CFTimeInterval = 0.2
    /// A folder nobody shows any more is still watched this long, so scrolling a picture out and back in does not
    /// rebuild the stream each time.
    static let pruneAfter: TimeInterval = 15

    private struct Owner {
        weak var object: AnyObject?
        var paths: [String]
        let changed: @MainActor (String) -> Void
    }

    private struct Entry {
        let dir: String           // the folder's key: its real path, lower-cased (APFS ignores case)
        var stamp: FileStamp?
        var owners: Set<ObjectIdentifier>
    }

    private var owners: [ObjectIdentifier: Owner] = [:]
    private var entries: [String: Entry] = [:]
    private var byDir: [String: Set<String>] = [:]
    /// Real paths of the folders, by key, as FSEvents takes them.
    private var dirPaths: [String: String] = [:]
    private var stream: FSEventStreamRef?
    private var streamDirs: Set<String> = []
    private var rebuildScheduled = false
    private var pruneTimer: Timer?
    /// The folders' keys, read on the event queue.
    private static let watched = Mutex<Set<String>>([])
    private static let queue = DispatchQueue(label: "ambo.filewatch", qos: .utility)

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FileWatch.shared.recheckAll(reason: "key") }
        }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FileWatch.shared.recheckAll(reason: "active") }
        }
    }

    /// Paths watched now (the harness reads it).
    var watchedPaths: Int { entries.count }

    /// `owner` shows these files: `changed` runs on the main thread with the path, as given here, each time one of them
    /// changes, appears or goes. A second call replaces the owner's paths. Held weakly: an owner that is gone is
    /// forgotten.
    func watch(_ paths: [String], by owner: AnyObject, changed: @escaping @MainActor (String) -> Void) {
        let id = ObjectIdentifier(owner)
        if owners[id] != nil { unwatch(owner) }
        guard !paths.isEmpty else { return }
        owners[id] = Owner(object: owner, paths: paths, changed: changed)
        var newDir = false
        for p in paths {
            if entries[p] != nil { entries[p]?.owners.insert(id); continue }
            // On a network disk nothing is asked here: one that went away held the window for as long as the system waits, at every
            // chat opened and every frame for a phone. Its events do not come anyway; `recheckAll` reads it off the main thread.
            let far = FarDisk.disk(of: p) != nil
            guard let (key, real) = far ? Self.farFolder(of: p) : Self.folder(of: p) else { continue }
            entries[p] = Entry(dir: key, stamp: far ? nil : FileStamp.of(p), owners: [id])
            if far {
                DispatchQueue.global(qos: .utility).async {
                    let stamp = FileStamp.of(p)
                    // The first reading is no change.
                    DispatchQueue.main.async { MainActor.assumeIsolated { FileWatch.shared.entries[p]?.stamp = stamp } }
                }
                byDir[key, default: []].insert(p)
                continue
            }
            byDir[key, default: []].insert(p)
            if dirPaths[key] == nil { dirPaths[key] = real }
            if !streamDirs.contains(key) { newDir = true }
        }
        if newDir { scheduleRebuild() }
    }

    func unwatch(_ owner: AnyObject) {
        drop(ObjectIdentifier(owner))
    }

    private func drop(_ id: ObjectIdentifier) {
        guard let o = owners.removeValue(forKey: id) else { return }
        for p in o.paths {
            guard var e = entries[p] else { continue }
            e.owners.remove(id)
            if e.owners.isEmpty {
                entries[p] = nil
                byDir[e.dir]?.remove(p)
                if byDir[e.dir]?.isEmpty == true { byDir[e.dir] = nil; schedulePrune() }
            } else {
                entries[p] = e
            }
        }
    }

    private static func farFolder(of path: String) -> (String, String)? {
        let dir = (path as NSString).deletingLastPathComponent
        return (dir.lowercased(), dir)
    }
    /// A network disk answers again: its files were shown as gone.
    fileprivate func back(_ disk: String) { for p in Array(entries.keys) where p.hasPrefix(disk) { tell(p) } }

    /// The folder's key and real path: /tmp and /var resolve to /private/…, as FSEvents reports them.
    private static func folder(of path: String) -> (String, String)? {
        let dir = (path as NSString).deletingLastPathComponent
        guard !dir.isEmpty, let real = realpath(dir, nil) else { return nil }
        defer { free(real) }
        let s = String(cString: real)
        return (s.lowercased(), s)
    }

    // MARK: - Checking

    /// Re-reads the stamps of the watched files in these folders (nil: all) and tells the owners of each that changed.
    func recheck(dirs: Set<String>?, reason: String) {
        let paths: [String] = dirs.map { $0.flatMap { byDir[$0] ?? [] } } ?? Array(entries.keys)
        apply(paths.map { ($0, FileStamp.of($0)) }, reason: reason)
    }

    private func apply(_ stamps: [(String, FileStamp?)], reason: String) {
        var changed = 0
        for (p, now) in stamps {
            guard var e = entries[p] else { continue }
            guard now != e.stamp else { continue }
            e.stamp = now
            entries[p] = e
            changed += 1
            Diag.log("file.change", ["path": p, "reason": reason, "stamp": now?.description ?? "gone"])
            for id in e.owners {
                guard let o = owners[id] else { continue }
                if o.object == nil { drop(id); continue }
                o.changed(p)
            }
        }
        if changed > 0 && reason != "event" { Diag.log("file.recheck", ["reason": reason, "paths": stamps.count, "changed": changed]) }
    }

    /// Read off the main thread: a file on a network share that went away held every change of window for as long as the system waits.
    /// Folder by folder: one that does not answer holds only its own files. Asked again while a folder is being read, it is read once more.
    func recheckAll(reason: String) {
        for dir in byDir.keys { recheckAside(dir, reason: reason) }
    }

    private func recheckAside(_ dir: String, reason: String) {
        guard reading[dir] == nil else { reading[dir] = true; return }
        guard let paths = byDir[dir], !paths.isEmpty else { return }
        reading[dir] = false
        let before = paths.map { ($0, entries[$0]?.stamp) }
        DispatchQueue.global(qos: .userInitiated).async {
            let read = before.map { ($0.0, $0.1, FileStamp.of($0.0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let me = FileWatch.shared
                    // A stamp an event brought meanwhile is the newer one.
                    me.apply(read.filter { me.entries[$0.0]?.stamp == $0.1 }.map { ($0.0, $0.2) }, reason: reason)
                    if me.reading.removeValue(forKey: dir) == true { me.recheckAside(dir, reason: reason) }
                }
            }
        }
    }
    /// The folders being read; true: asked for once more meanwhile.
    private var reading: [String: Bool] = [:]

    /// Tells the owners of `path` it changed when only what is known of it did (a film's size learned late, ShownFile).
    func tell(_ path: String) {
        guard let e = entries[path] else { return }
        for id in e.owners {
            guard let o = owners[id] else { continue }
            if o.object == nil { drop(id); continue }
            o.changed(path)
        }
    }

    // MARK: - The stream

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        // One rebuild for every row that a load or a scroll attaches in the same pass.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let me = FileWatch.shared
                me.rebuildScheduled = false
                me.rebuild(pruning: false)
            }
        }
    }

    private func schedulePrune() {
        guard pruneTimer == nil else { return }
        let t = Timer(timeInterval: Self.pruneAfter, repeats: false) { _ in
            MainActor.assumeIsolated {
                let me = FileWatch.shared
                me.pruneTimer = nil
                // Owners that went away without unwatching (a view freed in its window) are dropped here too.
                for (id, o) in me.owners where o.object == nil { me.drop(id) }
                if Set(me.byDir.keys) != me.streamDirs { me.rebuild(pruning: true) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
    }

    /// A new folder keeps the ones nobody shows now in the stream (they go at the next prune); a prune drops them.
    private func rebuild(pruning: Bool) {
        let wanted = Set(byDir.keys)
        let dirs = pruning ? wanted : wanted.union(streamDirs)
        for k in dirPaths.keys where !dirs.contains(k) { dirPaths[k] = nil }
        guard dirs != streamDirs || (stream == nil && !dirs.isEmpty) else { return }
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        streamDirs = dirs
        Self.watched.withLock { $0 = dirs }
        Diag.log("file.watch", ["dirs": dirs.count, "paths": entries.count])
        guard !dirs.isEmpty else { return }
        let paths = dirs.compactMap { dirPaths[$0] } as CFArray
        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
                                             kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, Self.callback, &ctx, paths,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency, flags)
        else { return }
        FSEventStreamSetDispatchQueue(s, Self.queue)
        FSEventStreamStart(s)
        stream = s
        // Whatever changed while no stream covered the folders.
        recheckAll(reason: "watch")
    }

    /// On the stream's queue: keeps only events in watched folders and hands their folders to the main thread.
    private static let callback: FSEventStreamCallback = { _, _, count, eventPaths, eventFlags, _ in
        guard let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] else { return }
        let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                                             kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
        let watched = FileWatch.watched.withLock { $0 }
        var hits = Set<String>()
        var all = false
        for i in 0..<min(count, paths.count) {
            if eventFlags[i] & rescan != 0 { all = true; continue }
            let p = paths[i].lowercased()
            let dir = (p as NSString).deletingLastPathComponent
            if watched.contains(dir) { hits.insert(dir) }
            if watched.contains(p) { hits.insert(p) }   // the folder itself went or came back
        }
        guard all || !hits.isEmpty else { return }
        let found = hits
        DispatchQueue.main.async {
            MainActor.assumeIsolated { FileWatch.shared.recheck(dirs: all ? nil : found, reason: "event") }
        }
    }
}
