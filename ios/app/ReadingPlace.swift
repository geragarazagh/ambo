// Where a chat opens. Left scrolled up, it opens there again, whatever was answered since; left at its end, at the beginning
// of the answer that came meanwhile, when that does not fit the screen, else at its end (the owner's word 2026-12-26; the Mac's
// rule: Sources/AnswerStart.swift, WindowPane.loadTranscript).
import Foundation

/// The line under the bar, where the reader left the chat: a row and how far down it, so another width or text size finds it too.
struct FeedSpot: Codable, Equatable {
    var row: String
    var down: Double
    /// The row before the answer being written, when the place is inside one: its rows are «streaming-…» until it is a message.
    var after: String? = nil
    var left = Date()

    /// The row among those the chat has now.
    func index(in rows: [FeedRow]) -> Int? {
        guard row.hasPrefix(Self.live) else { return rows.firstIndex { $0.id == row } }
        let from: Int
        if let after { guard let i = rows.firstIndex(where: { $0.id == after }) else { return nil }; from = i + 1 } else { from = 0 }
        // The same piece of the first answer after that row, finished since or not.
        let piece = row.dropFirst(Self.live.count - 1)
        return rows[from...].firstIndex { $0.id.hasSuffix(piece) }
    }
    static let live = "streaming-"
}

/// The answer an opened chat begins at: its message, once for each opening.
struct FeedStart: Equatable {
    let chat: UUID
    let message: UUID
    let count: Int

    /// The message the last turn's answer begins at, as the Mac's AnswerStart finds it: the first prose after the turn's last call of
    /// a tool, or its last prose when none follows; what the model wrote on the way («Let me look at the build…») is not it.
    static func message(in c: OpenChat) -> UUID? {
        let asked = c.messages.lastIndex { $0.role == "user" }
        let turn = c.messages[(asked.map { $0 + 1 } ?? 0)...].filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let worked = Set(c.runs.filter { $0.steps.contains { !$0.thinking } }.map(\.after))
        // A run stands after the message it names: what follows the last one that worked is the answer.
        if let last = turn.lastIndex(where: { worked.contains($0.id) }) { return last + 1 < turn.count ? turn[last + 1].id : turn.last?.id }
        return turn.first?.id
    }
}

/// The places left, kept over a launch: iOS ends an app in the background without a word. The sixty left last.
@MainActor final class ReadingPlaces {
    // nosemgrep (the name of a settings key, not a secret)
    private static let key = "readingPlaces", most = 60
    private var spots: [UUID: FeedSpot]

    init() {
        spots = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([UUID: FeedSpot].self, from: $0) } ?? [:]
    }

    subscript(_ chat: UUID) -> FeedSpot? {
        get { spots[chat] }
        set {
            guard spots[chat]?.row != newValue?.row || spots[chat]?.down != newValue?.down else { return }
            spots[chat] = newValue
            if spots.count > Self.most, let old = spots.min(by: { $0.value.left < $1.value.left })?.key { spots[old] = nil }
            // nosemgrep (row numbers of the places left, no text of a chat)
            if let d = try? JSONEncoder().encode(spots) { UserDefaults.standard.set(d, forKey: Self.key) }
        }
    }
}
