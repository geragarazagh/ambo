// Files from the phone that come in parts (RemoteWire.swift, `upload` with `index`): written as they arrive, so a long film never sits
// whole in memory, and kept for a day by the phone's own id for the file, so one cut off by a lost link goes on from where it stopped.
import Foundation

@MainActor enum RemoteParts {
    private final class Part {
        let device: UUID, name: String, size: Int, url: URL
        /// Bytes taken from the link; the writer is a little behind.
        var have = 0
        var handle: FileHandle?
        /// All of it written.
        var whole = false
        /// The connection it comes over: a link that died unseen may still hold pieces, which are no longer taken.
        weak var owner: RemoteSession?
        var touched = Date()
        init(device: UUID, name: String, size: Int, url: URL) { self.device = device; self.name = name; self.size = size; self.url = url }
    }
    enum Reply { case more(from: Int), whole, failed }

    private static var parts: [UUID: Part] = [:]
    private static let folder = Store.root.appendingPathComponent("remote/parts", isDirectory: true)
    private nonisolated static let writer = DispatchQueue(label: "ambo.remote.parts", qos: .userInitiated)
    private static let kept: TimeInterval = 24 * 3600

    /// What an earlier run left: the list of them went with it.
    static func sweep() {
        guard !swept else { return }   // the listener made anew in the same run: its parts are still wanted
        swept = true
        try? FileManager.default.removeItem(at: folder)
    }
    private static var swept = false

    /// Those nobody came back for; at every phone's hello.
    static func purge() { for (id, p) in parts where Date().timeIntervalSince(p.touched) > kept { _ = p; drop(id) } }

    static func begin(_ id: UUID, name: String, size: Int, device: UUID, by s: RemoteSession, reply: @escaping @MainActor (Reply) -> Void) {
        if let p = parts[id], p.device == device, p.size == size, p.name == name {
            p.owner = s
            p.touched = Date()
            // After the pieces already taken are written, so a disk that refused one of them is known.
            writer.async { DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let p = parts[id] else { reply(.failed); return }
                reply(p.whole ? .whole : .more(from: p.have))
            } } }
            return
        }
        drop(id)
        guard !(TestBuild.on && name.hasPrefix("FAIL-")) else { reply(.failed); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(id.uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let h = try? FileHandle(forWritingTo: url) else { reply(.failed); return }
        let p = Part(device: device, name: name, size: size, url: url)
        p.handle = h
        p.owner = s
        parts[id] = p
        if size == 0 { try? h.close(); p.handle = nil; p.whole = true; reply(.whole) } else { reply(.more(from: 0)) }
    }

    /// A piece of the file now coming over `s`. `reply` only at its end, or when it could not be written.
    static func take(_ d: Data, for id: UUID, from s: RemoteSession, reply: @escaping @MainActor (Reply) -> Void) {
        guard let p = parts[id], p.owner === s, !p.whole, let h = p.handle, !d.isEmpty else { return }
        p.have += d.count
        p.touched = Date()
        let last = p.have >= p.size, over = p.have > p.size
        let handle = h   // written on `writer` alone from here on
        writer.async {
            let ok = !over && (try? handle.write(contentsOf: d)) != nil && (!last || (try? handle.close()) != nil)
            guard last || !ok else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let p = parts[id], p.handle === h else { return }
                    if ok { p.whole = true; p.handle = nil; reply(.whole) } else { drop(id); reply(.failed) }
                }
            }
        }
    }

    static func drop(_ id: UUID) {
        guard let p = parts.removeValue(forKey: id) else { return }
        let handle = p.handle
        let url = p.url
        writer.async { try? handle?.close(); try? FileManager.default.removeItem(at: url) }
    }

    static func has(_ id: UUID, of device: UUID?) -> Bool { parts[id].map { $0.whole && $0.device == device } ?? false }

    /// Its place among the pasted files, under its own name, once its message has come.
    static func settle(_ id: UUID) -> String? {
        guard let p = parts[id], p.whole, let path = RemoteSession.place(name: p.name, { try FileManager.default.moveItem(at: p.url, to: $0) }) else { return nil }
        parts[id] = nil
        return path
    }
}
