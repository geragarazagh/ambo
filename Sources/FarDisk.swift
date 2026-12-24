import Darwin
import Foundation
import Synchronization

/// What the window asks of a file on a network disk is asked aside and waited for half a second at most. A disk that went away
/// held the window for as long as the system waits, at every draw of a chat that shows one of its files. Until it answers, its
/// files are shown as gone; then their views look again.
enum FarDisk {
    /// A disk that said nothing answers again; `disk` in its userInfo.
    static let back = Notification.Name("ambo.fardisk.back")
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
            if late { NotificationCenter.default.post(name: back, object: nil, userInfo: ["disk": disk]) }
        }
        _ = a.done.wait(timeout: .now() + 0.5)
        return state.withLock { s in
            if let v = a.value { return v }
            a.late = true
            s.silent.insert(disk)
            return unknown
        }
    }
    /// `unknown`: true where a wrong «gone» would stop the person (Send, with a disk that is only slow to wake).
    static func exists(_ path: String, unknown: Bool = false) -> Bool { ask(path, unknown) { FileManager.default.fileExists(atPath: path) } }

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
