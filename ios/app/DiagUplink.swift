// The phone's diagnostics go to the Mac, where agents read them (Diag.swift, top; 2026-12-13): while the Mac is reached,
// every 2 s the lines written since the last answered batch go as one `diag` frame, and the cursor (diag/uplink.json:
// which day file and how far into it) moves only when the Mac answers `diagged`. Lines written while the Mac is away
// stay in the phone's own day files (seven days) and go when it is reached again. One batch is out at a time; a Mac
// that never answers (one older than the frame) gets it again only on the next connection.
import Foundation

@MainActor
final class DiagUplink {
    /// How far the Mac has the phone's log: the day file and the byte after its last line taken.
    struct Cursor: Codable, Equatable, Sendable {
        var file: String
        var offset: Int
    }

    struct Batch: Sendable {
        var lines: [String]
        var end: Cursor
    }

    /// The bytes of lines one frame carries at most: a week's backlog goes in a few seconds of frames, none of them a
    /// burden for the socket or the Mac's main thread.
    nonisolated static let batchBytes = 192 * 1024
    nonisolated static let every: Duration = .seconds(2)

    private var loop: Task<Void, Never>?
    private var out: (req: UUID, end: Cursor)?
    /// Diag.logged when a look at the files found nothing to send: until it moves there is nothing new, and the files are
    /// not read again (review2 M5: the 2-second tick read them every time, the phone idle or not).
    private var idleAt: Int?

    /// The Mac is reached: offer what it has not got, now and every 2 s.
    func live(send: @escaping @MainActor (Frame) -> Void) {
        loop?.cancel()
        out = nil
        idleAt = nil
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.offer(send)
                try? await Task.sleep(for: Self.every)
            }
        }
    }

    /// The Mac is gone: what was out unanswered is offered again on the next connection.
    func lost() {
        loop?.cancel()
        loop = nil
        out = nil
    }

    /// The Mac has the batch `req`: the cursor moves past it, and the next goes at once (a backlog drains quickly).
    func answered(_ req: UUID, send: @escaping @MainActor (Frame) -> Void) {
        guard let o = out, o.req == req else { return }
        out = nil
        Self.save(o.end)
        Task { await offer(send) }
    }

    private func offer(_ send: @escaping @MainActor (Frame) -> Void) async {
        guard out == nil, let dir = Diag.dir else { return }
        // Read before the flush below: a line logged after it moves the count, so it is looked for on the next tick.
        let logged = Diag.logged
        guard logged != idleAt else { return }
        // Off the main thread: the buffer is written out first, so the batch holds everything logged until now.
        let batch = await Task.detached(priority: .utility) { () -> Batch? in
            Diag.flush()
            return Self.pending(in: dir, from: Self.load(dir))
        }.value
        idleAt = batch == nil ? logged : nil
        guard out == nil, let batch, loop != nil else { return }
        let req = UUID()
        out = (req, batch.end)
        var f = Frame(.diag)
        f.req = req
        f.lines = batch.lines
        send(f)
    }

    // MARK: files

    private nonisolated static func cursorURL(_ dir: URL) -> URL { dir.appendingPathComponent("uplink.json") }

    private nonisolated static func load(_ dir: URL) -> Cursor? {
        (try? Data(contentsOf: cursorURL(dir))).flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
    }

    private static func save(_ c: Cursor) {
        guard let dir = Diag.dir, let d = try? JSONEncoder().encode(c) else { return }
        try? d.write(to: cursorURL(dir), options: .atomic)
    }

    /// The whole lines after `from`, across the day files in order, up to `batchBytes` (at least one line, however
    /// long); nil when there is nothing new. A cursor whose day file was rotated away starts at the next file.
    /// Not private: Tests/diag-harness reads day files with it.
    nonisolated static func pending(in dir: URL, from: Cursor?) -> Batch? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") && $0.count == 16 }
            .sorted()
        var lines: [String] = []
        var size = 0
        var end = from
        for (n, name) in names.enumerated() {
            guard from.map({ name >= $0.file }) ?? true else { continue }
            let start = from.flatMap { $0.file == name ? $0.offset : nil } ?? 0
            guard let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent(name)) else { continue }
            defer { try? h.close() }
            // A little more than the room left, so the line that crosses the limit is seen whole (and taken when it is
            // the first).
            let want = batchBytes - size + 64 * 1024
            guard (try? h.seek(toOffset: UInt64(start))) != nil, let data = try? h.read(upToCount: want), !data.isEmpty
            else { continue }
            var at = 0
            // Whole lines only: the last one may still be being written.
            while let nl = data[at...].firstIndex(of: 0x0A) {
                let line = data[at..<nl]
                if size > 0, size + line.count > batchBytes { break }
                if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
                size += line.count + 1
                at = nl + 1
            }
            // No line end in a whole read: not a line Diag writes (they are a few KB). Passed over, so it cannot hold
            // the log back; its pieces reach the Mac as text that is not JSON, which the Mac skips.
            if at == 0, data.count == want { at = want }
            // A file of an earlier day read to its end, whose tail has no line end: the app was ended in the middle of a
            // write (Diag writes whole lines, and a new day's go to a new file), so nothing will ever finish it. Passed
            // over, or it held back every later day for good (review2 M5).
            if n < names.count - 1, at < data.count, data.count < want { at = data.count }
            if at > 0 { end = Cursor(file: name, offset: start + at) }
            // Stop at a line cut by the read or still being written, a file read only in part, or a full batch: the next
            // file must not be taken before this one's rest.
            if size >= batchBytes || at < data.count || data.count == want { break }
        }
        // A batch of no lines still goes when the cursor moved (past a broken stretch), so it is not read again.
        guard let end, end != from else { return nil }
        return Batch(lines: lines, end: end)
    }
}
