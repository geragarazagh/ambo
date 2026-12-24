// What the user wrote and the Mac does not have yet, kept on disk (2026-12-17): the drafts of every chat, and the messages
// on their way. Before, both lived in memory: iOS ending the suspended app took every draft, and a message sent into a
// link that had just died left the field and was gone, with nothing saying so.
//
// A sent message is an `Outgoing` until the Mac answers `sent` to its id. The link lost meanwhile, it goes again by itself on
// the next connection under the same id, and the Mac takes an id once (RemoteServer.taken), so it arrives exactly once.
// The Mac's refusal (a file not saved) puts it back in its field with the reason; of a chat that is gone, in New Chat's.
// It goes only to the Mac it was written to: paired with another meanwhile, it waits over its field as that other Mac's.
import Foundation

struct Outgoing: Codable, Identifiable, Equatable {
    let id: UUID
    var route: Route
    var draft: Draft
    var model: String
    var effort: String
    /// New Chat's folder on the Mac; nil: its working folder.
    var folder: String?
    /// The Mac it was written to, by its certificate's pin; nil: kept by a build before 2026-12-20.
    var mac: String?
    /// It went out to the Mac and no answer came yet, so the agent may have it: Edit would make two of it.
    var transmitted: Bool?
    /// The first message of the New Chat this one was written after: it waits for that chat and goes into it.
    var follows: UUID?
    /// Taken back after it went out: it waits for the Mac to say whether it came (RemoteWire.swift, `takeBack`).
    var cancel: Bool?
}

enum Outbox {
    /// Application Support, not Caches: iOS empties Caches when it likes, and these are the only copies.
    nonisolated static let folder: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static var file: URL { folder.appendingPathComponent("unsent.json") }

    private struct Kept: Codable {
        var drafts: [Entry]
        var outgoing: [Outgoing]
        struct Entry: Codable { var route: Route; var draft: Draft }
    }

    static func load() -> (drafts: [Route: Draft], outgoing: [Outgoing]) {
        guard FileManager.default.fileExists(atPath: file.path) else { sweep(spoken); return ([:], []) }
        // Behind the lock, perhaps (started before the first unlock): nothing is written over it until it is read (again()).
        guard let d = try? Data(contentsOf: file) else { unread = true; return ([:], []) }
        unread = false
        guard let k = try? JSONDecoder().decode(Kept.self, from: d) else {
            // Set aside with its files, not deleted: these are the only copies of what was written.
            setAside = true
            try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("unread-\(Int(Date().timeIntervalSince1970)).json"))
            return ([:], [])
        }
        var drafts: [Route: Draft] = [:]
        for e in k.drafts { drafts[e.route] = e.draft }
        sweep(k.drafts.flatMap(\.draft.attachments) + k.outgoing.flatMap(\.draft.attachments) + spoken)
        return (drafts, k.outgoing)
    }

    /// The files of messages that wait for their dictation.
    private static var spoken: [Attachment] { Spoken.all().flatMap { $0.draft?.attachments ?? [] } }
    /// A list was set aside in this run; the Model says so once.
    nonisolated(unsafe) static var setAside = false

    /// The list was there at launch and could not be read: `save` would have deleted or replaced it.
    nonisolated(unsafe) private static var unread = false

    /// Read once more when the app is in front (so the device is unlocked); nil when there is nothing owed. A file that still
    /// cannot be read is set aside, as a damaged one.
    @MainActor static func again() -> (drafts: [Route: Draft], outgoing: [Outgoing])? {
        guard unread else { return nil }
        let k = load()
        if unread {
            unread = false
            setAside = true
            try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("unread-\(Int(Date().timeIntervalSince1970)).json"))
        }
        return k
    }

    /// False when it could not be written.
    @discardableResult @MainActor static func save(drafts: [Route: Draft], outgoing: [Outgoing]) -> Bool {
        guard !unread else { return false }
        let kept = drafts.filter { !$0.value.isEmpty }
        guard !kept.isEmpty || !outgoing.isEmpty else { try? FileManager.default.removeItem(at: file); return true }
        let k = Kept(drafts: kept.map { .init(route: $0.key, draft: $0.value) }, outgoing: outgoing)
        // Readable after the first unlock, as the token: the app may be woken behind the lock screen.
        do {
            // nosemgrep (the app must reach the unsent words behind the lock screen after the first unlock, so the file is protected until first user authentication, not completely)
            try JSONEncoder().encode(k).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            failing = false
            return true
        } catch {
            // The only copy of unsent words: a full disk is told once, until a save works again (keep() saves on every change).
            Diag.log("outbox.error", ["why": error.localizedDescription])
            if !failing { failing = true; trouble?() }
            return false
        }
    }

    /// Told when the list could not be written (the Model shows it as a notice).
    @MainActor static var trouble: (@MainActor () -> Void)?
    @MainActor private static var failing = false

    /// Copies no draft and no message names any more (an app ended between the two) go at launch. A list set aside as
    /// unreadable stays, with every folder whose name appears in its bytes: it could not be decoded, so what it names is
    /// found as text, and the next launch's sweep took both, the only copies of what was written.
    private static func sweep(_ used: [Attachment]) {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let setAside = items.filter { $0.lastPathComponent.hasPrefix("unread-") }
        let named = setAside.compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }
        let keep = Set(used.map { $0.url.deletingLastPathComponent().lastPathComponent })
        for u in items where u.lastPathComponent != file.lastPathComponent && !keep.contains(u.lastPathComponent)
            && !setAside.contains(u) && !named.contains(where: { $0.contains(u.lastPathComponent) }) {
            try? FileManager.default.removeItem(at: u)
        }
    }
}
