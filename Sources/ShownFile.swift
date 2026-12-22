// What a local file is to the person reading an answer: a picture, a sound, a film, a page, a text… One place decides
// it, for the transcript (TranscriptFiles.swift, TranscriptAudio.swift) and for what the phone may fetch
// (RemoteFiles.swift). By the system's own types, then by a look at the file where the name misleads: «.ts» is a
// transport stream or TypeScript, «.key» a Keynote document or a private key, an «.mp4» may hold only sound.
import AppKit
import AVFoundation
import PDFKit
import UniformTypeIdentifiers

struct ShownFile: Equatable {
    enum Kind: Equatable { case picture, audio, video, pdf, html, text, document, other }
    var kind: Kind
    /// A film's frame or a PDF's first page, in points, turned as shown.
    var size = CGSize.zero

    /// By the name alone.
    static func kind(byName path: String) -> Kind {
        guard let t = UTType(filenameExtension: (path as NSString).pathExtension), !t.identifier.hasPrefix("dyn.") else { return .other }
        if t.conforms(to: .image) { return .picture }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .audiovisualContent) { return .video }
        if t.conforms(to: .html) { return .html }
        if t.conforms(to: .rtf) || t.conforms(to: .rtfd) { return .document }
        if t.conforms(to: .threeDContent) { return .document }   // some (obj, usda) are text too
        if t.conforms(to: .text) || t.conforms(to: .json) || t.conforms(to: .yaml) { return .text }
        for d in [UTType.compositeContent, .spreadsheet, .presentation, .font] where t.conforms(to: d) { return .document }
        return .other
    }

    @MainActor private static var known: [String: ShownFile] = [:]

    /// The file as it is on disk, remembered for this version of it. Nil for what is not a file at all (a pipe, a
    /// device: opening one may wait for good) and for a file that is gone.
    @MainActor static func of(_ path: String, _ stamp: FileStamp?) -> ShownFile? {
        guard let stamp else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let folder = st.st_mode & S_IFMT == S_IFDIR
        guard folder || st.st_mode & S_IFMT == S_IFREG else { return nil }
        // Only in iCloud: reading its first bytes waits for the whole download, on the main thread. Shown by its name; a click
        // (Quick Look) fetches it, and it is looked at again at the next opening.
        if !folder, st.st_flags & UInt32(SF_DATALESS) != 0 { return ShownFile(kind: .other) }
        let key = "\(stamp)|\(path)"
        if let k = known[key] { return k }
        guard let found = look(path, kind(byName: path), folder: folder) else {
            // A film slow to say its size: a usual frame until it does. Remembered, and asked again off the main thread,
            // so the next render takes the answer: each render waited its half second again (a streaming answer froze
            // the window at every flush). Late again, the guess stays (dropped, the next render waited again); answered,
            // the views showing the file hear of it as of a change (FileWatch), and the film's frame follows.
            let guess = ShownFile(kind: .video, size: CGSize(width: 1280, height: 720))
            known[key] = guess
            Task.detached(priority: .utility) {
                guard let again = look(path, .video, folder: false) else { return }
                await MainActor.run {
                    guard known[key] == guess else { return }
                    known[key] = again
                    FileWatch.shared.tell(path)
                }
            }
            return guess
        }
        if known.count > 2000 { known = [:] }
        known[key] = found
        return found
    }

    /// Nil when a film did not say its size in time: asked again at the next look.
    private static func look(_ path: String, _ kind: Kind, folder: Bool) -> ShownFile? {
        if folder {   // an iWork package is a document, any other folder only a name
            let iwork = ["pages", "numbers", "key", "rtfd"].contains((path as NSString).pathExtension.lowercased())
            return ShownFile(kind: iwork ? .document : .other)
        }
        let url = URL(fileURLWithPath: path)
        switch kind {
        case .video:
            switch film(url) {
            case .frame(let size): return ShownFile(kind: .video, size: size)
            case .soundOnly: return ShownFile(kind: .audio)
            case .unplayable: return ShownFile(kind: isText(path) ? .text : .other)
            case .late: return nil
            }
        case .pdf:
            guard let d = PDFDocument(url: url), !d.isLocked, let s = d.page(at: 0).map(pageSize), s.width > 0, s.height > 0 else {
                return ShownFile(kind: .other)
            }
            return ShownFile(kind: .pdf, size: s)
        case .text: return ShownFile(kind: isText(path) ? .text : .other)
        case .document where (path as NSString).pathExtension.lowercased() == "key":
            return ShownFile(kind: head(path, 2) == Data("PK".utf8) ? .document : .other)
        default: return ShownFile(kind: kind)
        }
    }

    static func pageSize(_ p: PDFPage) -> CGSize {
        let b = p.bounds(for: .cropBox)
        return p.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
    }

    private static func head(_ path: String, _ n: Int) -> Data {
        guard let h = FileHandle(forReadingAtPath: path) else { return Data() }
        defer { try? h.close() }
        return (try? h.read(upToCount: n)) ?? Data()
    }

    /// Text holds no zero byte, unless it is UTF-16 with its mark.
    private static func isText(_ path: String) -> Bool {
        let d = head(path, 4096)
        return !d.contains(0) || d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF])
    }

    private enum Film { case frame(CGSize), soundOnly, unplayable, late }
    private final class Answer: @unchecked Sendable { var value = Film.unplayable; let done = DispatchSemaphore(value: 0) }   // safe: read after `done`

    /// Waited for (a few milliseconds for a local file), because the row's height must be known before the text is laid
    /// out; a slow disk is not waited for beyond a moment.
    private static func film(_ url: URL) -> Film {
        let a = Answer()
        Task.detached(priority: .userInitiated) {
            defer { a.done.signal() }
            // A film may name others' files and addresses to play from: none of them is asked.
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            guard let tracks = try? await asset.load(.tracks), !tracks.isEmpty else { return }
            guard let v = tracks.first(where: { $0.mediaType == .video }) else {
                if tracks.contains(where: { $0.mediaType == .audio }) { a.value = .soundOnly }
                return
            }
            guard let (size, turn) = try? await v.load(.naturalSize, .preferredTransform) else { return }
            let r = CGRect(origin: .zero, size: size).applying(turn)
            if r.width != 0, r.height != 0 { a.value = .frame(CGSize(width: abs(r.width), height: abs(r.height))) }
        }
        return a.done.wait(timeout: .now() + 0.5) == .success ? a.value : .late
    }

    /// The most of a text read for the column; the rest is in Quick Look.
    static let textLimit = 256 * 1024

    /// The text itself, its encoding guessed as TextEdit guesses it; a table of values set in even columns.
    static func text(_ path: String) -> String {
        var d = head(path, textLimit + 1)
        let cut = d.count > textLimit
        if cut, let end = d.lastIndex(of: 10) { d = d[..<end] }
        var s: String
        if let u = String(data: d, encoding: .utf8) { s = u } else {
            var found: NSString?
            _ = NSString.stringEncoding(for: d, encodingOptions: nil, convertedString: &found, usedLossyConversion: nil)
            s = (found as String?) ?? String(decoding: d, as: UTF8.self)
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "csv" || ext == "tsv" { s = columns(s, tab: ext == "tsv") }
        while s.last?.isNewline == true { s.removeLast() }
        return cut ? s + "\n…" : s
    }

    static func isTable(_ path: String) -> Bool { ["csv", "tsv"].contains((path as NSString).pathExtension.lowercased()) }

    /// Values in even columns for a monospaced font; the separator is a comma, or a semicolon where the first line has more of them.
    static func columns(_ s: String, tab: Bool) -> String {
        let first = s.prefix { !$0.isNewline }
        let sep: Character = tab ? "\t" : first.count(where: { $0 == ";" }) > first.count(where: { $0 == "," }) ? ";" : ","
        var rows: [[String]] = [[]], cell = "", quoted = false
        var it = s.makeIterator(), next = it.next()
        while let c = next {
            next = it.next()
            if quoted {
                if c != "\"" { cell.append(c.isNewline ? " " : c) } else if next == "\"" { cell.append(c); next = it.next() } else { quoted = false }
            } else if c == "\"", cell.isEmpty { quoted = true
            } else if c == sep { rows[rows.count - 1].append(cell); cell = ""
            } else if c.isNewline { rows[rows.count - 1].append(cell); cell = ""; rows.append([])
            } else { cell.append(c) }
        }
        if !cell.isEmpty || rows.last?.isEmpty == false { rows[rows.count - 1].append(cell) }
        // A cell longer than this makes no column: one long cell (or a stray quote that swallows the file) padded every
        // other row to its width, 205 KB became 416 MB.
        let widest = 60
        var widths: [Int] = []
        for r in rows { for (i, c) in r.enumerated() { if i < widths.count { widths[i] = max(widths[i], min(c.count, widest)) } else { widths.append(min(c.count, widest)) } } }
        return rows.map { r in
            r.enumerated().map { i, c in i == r.count - 1 ? c : c + String(repeating: " ", count: max(0, widths[i] - c.count) + 2) }.joined()
        }.joined(separator: "\n")
    }
}
