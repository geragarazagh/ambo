// What the Share extension sends, kept in the app group's folder from the tap on Send until the Mac says it has it: the
// files and text, and the chat they are meant for. What is left there (the Mac not reached, the sheet swiped away, the
// extension ended) the app takes on its next activation and sends under the same id (AmboModel.takeShared), which the Mac
// takes once.
import Foundation
import ImageIO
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

/// A picture the Mac's model may not read (HEIC, TIFF) as a JPEG, off the main thread. `most`: pixels on its longer side; decoded
/// whole, a 48-megapixel photo took more memory than iOS gives a Share sheet. The app itself has room and takes it whole.
enum JPEGCopy {
    static func write(_ source: URL, to jpg: URL, most: Int? = nil) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            var how: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true]
            if let most { how[kCGImageSourceThumbnailMaxPixelSize] = most }
            guard let src = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(src, 0, how as CFDictionary),
                  let dest = CGImageDestinationCreateWithURL(jpg as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(dest)
        }.value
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

    /// What waits, each with its record, which the app deletes once the share stands in its own saved list.
    static func waiting() -> [(record: URL, item: SharedItem)] {   // the oldest first
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var out: [(at: Date, record: URL, item: SharedItem)] = []
        for u in names where u.pathExtension == "json" {
            guard let d = try? Data(contentsOf: u) else { continue }
            guard var item = try? JSONDecoder().decode(SharedItem.self, from: d) else {
                // Set aside for the week sweep() gives: the only copy of what was shared.
                let aside = u.appendingPathExtension("unread")
                try? fm.moveItem(at: u, to: aside)
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: aside.path)   // its week begins now
                continue
            }
            // By their place in the folder: whole paths name nothing once the system has moved the container (a restore).
            item.files = item.files.map { f in
                folder.appendingPathComponent(f.deletingLastPathComponent().lastPathComponent).appendingPathComponent(f.lastPathComponent)
            }
            let at = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append((at ?? .distantPast, u, item))
        }
        // As they were shared.
        return out.sorted { $0.at < $1.at }.map { ($0.record, $0.item) }
    }

    /// The app has it: the record, then its files.
    static func finish(_ w: (record: URL, item: SharedItem)) {
        try? FileManager.default.removeItem(at: w.record)
        if let slot = w.item.files.first?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: slot) }
    }

    /// Folders no record names, a week after the last change in them: the sheet was swiped away before Send, and iOS tells nobody.
    static func sweep() {
        let fm = FileManager.default
        let named = Set(waiting().flatMap { $0.item.files.map { $0.deletingLastPathComponent().lastPathComponent } })
        let all = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // A record that could not be read names its files all the same: they stay as long as it does.
        let aside = all.filter { $0.pathExtension == "unread" }.compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }
        for u in all where u.pathExtension != "json" && !named.contains(u.lastPathComponent) && !aside.contains(where: { $0.contains(u.lastPathComponent) }) {
            guard let at = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  at < Date().addingTimeInterval(-7 * 86_400) else { continue }
            try? fm.removeItem(at: u)
        }
    }
}
