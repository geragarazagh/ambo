// Where a waiting answer begins. A chat opened at its end, always, so an answer longer than the window was met at its last
// lines, and the reader scrolled up through all of it to find its first ones. Now a chat with an answer not read yet opens
// at that answer's beginning when the answer does not fit the window; one that fits, and every chat already read, opens as
// before (WindowPane.swift, TranscriptView.showAnswerStart). The beginning is the turn's final answer's, not the first
// word the model wrote on the way («Let me look at the build…»): Copy Chat draws that line already
// (ChatMarkdown.interimNarration). Foundation only: Tests/answer-harness.
import Foundation

enum AnswerStart {
    /// The message the last turn's answer begins at; nil when nothing was said since the user's last message.
    static func message(in messages: [Message]) -> UUID? {
        let asked = messages.lastIndex { $0.role == .user } ?? -1
        let turn = Array(messages[(asked + 1)...])
        let onTheWay = ChatMarkdown.interimNarration(turn)
        return turn.first { m in
            m.kind == nil && m.compacted == nil && !m.isQuietReply && !onTheWay.contains(m.id)
                && !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }?.id
    }
}
