// What the Share extension sends, kept in the app group's folder from the tap on Send until the Mac says it has it: the
// files and text, and the chat they are meant for. What is left there (the Mac not reached, the sheet swiped away, the
// extension ended) the app takes on its next activation and sends under the same id (AmboModel.takeShared), which the Mac
// takes once.
import Foundation
import UniformTypeIdentifiers

struct SharedItem: Codable, Sendable {
    var chat: UUID?      // nil: a new chat
    var text: String
    var files: [URL]
    /// The message's id, the same from the sheet and from the app; nil: left by a build before 2026-12-20.
    var req: UUID?
    /// The Mac it was shared to (PairingPayload.pin).
    var mac: String?
    /// The sheet sent it out: the Mac may have it.
    var transmitted: Bool?
}

/// A shared item's name with its file's extension. «Screen Recording 10.15.32» ends in no extension: what stands after its last dot
/// is one only when the system knows it as a file's type.
enum SharedName {
    static func of(_ name: String, file: URL) -> String {
        let ext = (name as NSString).pathExtension
        let known = !ext.isEmpty && (ext.lowercased() == file.pathExtension.lowercased() || UTType(filenameExtension: ext).map { !$0.isDynamic } ?? false)
        return known || file.pathExtension.isEmpty ? name : name + "." + file.pathExtension
    }
}

enum ShareInbox {
    static var folder: URL { Vault.container.appendingPathComponent("Inbox", isDirectory: true) }

    /// A fresh folder for one share's files.
    static func slot() -> URL {
        let u = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Written again under its id, it replaces itself.
    @discardableResult static func put(_ item: SharedItem) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(item) else { return false }
        return (try? d.write(to: file(item.req ?? UUID()), options: .atomic)) != nil
    }

    /// The app has not taken it yet.
    static func holds(_ req: UUID) -> Bool { FileManager.default.fileExists(atPath: file(req).path) }

    static func remove(_ req: UUID) { try? FileManager.default.removeItem(at: file(req)) }

    private static func file(_ req: UUID) -> URL { folder.appendingPathComponent(req.uuidString + ".json") }

    static func take() -> [SharedItem] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return names.filter { $0.pathExtension == "json" }.compactMap { u in
            defer { try? fm.removeItem(at: u) }
            return (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(SharedItem.self, from: $0) }
        }
    }
}
