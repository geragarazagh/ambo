// The shared data contract: a chat's provider, a message's role, and a message as the store keeps
// it and the transcript shows it.
import Foundation

/// The CLI a chat runs on: Claude Code, Antigravity (Gemini) and Codex (these three, each easy to
/// connect for other people).
/// In the order of their names on screen (Antigravity, Claude Code, Codex): every list of providers takes this order, so
/// none is put forward; only an order the person sets themselves (Settings ▸ Models) goes before it.
enum Provider: String, Codable, Sendable, CaseIterable { case gemini, claude, codex }
enum Role: String, Codable, Sendable { case user, assistant }
/// What an assistant message is besides prose (nil): a piece of the model's thinking, or one tool call it made. Both
/// are kept in the chat file between the prose they came with, so the transcript shows the work as it happened
/// (any step can be opened, read, copied and quoted). Readers of the chat files that want only
/// what was said skip every message whose kind is set.
enum MessageKind: String, Codable, Sendable { case thinking, tool }
struct Message: Codable, Identifiable, Sendable {
    var id: UUID
    var role: Role
    var text: String            // Markdown for assistant; plain text for user; the thinking text for kind .thinking
    var attachments: [String]   // absolute file paths (user messages only)
    var quote: String?          // quoted assistant fragment the user replied to
    var date: Date              // when it began (a thinking piece's duration runs to the next message's date)
    var kind: MessageKind? = nil
    var tool: ToolStep? = nil   // set when kind == .tool
    /// Seconds the whole turn took, on the turn's last message (the transcript's «Worked for» line).
    var worked: Double? = nil
    /// Sent by the app itself, not typed (the resume after a usage limit): shown in the secondary colour. On an assistant
    /// message: what a command the CLI ran by itself printed («/usage», «/context»; Slash.swift), not the
    /// model's words, shown in the secondary colour too. Older builds show it as a plain answer.
    var auto: Bool? = nil
    /// On the user's message that starts a turn: the model (the picker's id) and provider it was sent to, so the transcript can
    /// say where the model changed (ModelLine). nil on steers, on the app's own
    /// messages from before the field existed and in older files, which decode unchanged.
    var model: String? = nil
    var provider: Provider? = nil
    /// The quiet mark where the provider compacted the conversation (Compaction.swift), on an empty assistant message:
    /// the tokens before, 0 when not reported. Older builds decode it as an empty answer.
    var compacted: Int? = nil
    /// A dictated message as the model gets it: `text` with the marks of Dictation.swift. nil: as `text`.
    var heard: String? = nil
    /// The device the model takes the user to be writing from since this message («iPhone», «iPad»); nil: the Mac. The model is told
    /// only when it changes (WrittenOn).
    var device: String? = nil
}

/// The model has to know where the user reads its answer: a page, a file or a window it opens on the Mac is not seen by one who writes
/// from the iPhone (his choice 2026-12-24).
enum WrittenOn {
    /// The command line's message, which says nothing of where the user is: as the chat has it when it goes (QueuedMessage.device).
    static let unsaid = ""
    /// `forgotten`: what the model reads now may hold no note of before (a compaction, a new session).
    static func note(_ device: String?, before: String?, forgotten: Bool) -> String? {
        guard device != before || forgotten && device != nil else { return nil }
        guard let device else { return "(Written at the Mac again.)" }
        return "(Written on the user's \(device), in Ambo there, not at the Mac: what is opened on the Mac's screen is not seen. Give a web page as a link, and a file in the answer itself: ![name](/absolute/path) for a picture, a sound or a film, [name](/absolute/path) for any other.)"
    }
}

extension Message {
    /// The model's whole answer to a background notice (a helper finished, a task's output came) when it has nothing to
    /// say: Claude Code's own words for that. Such a reply is never shown, stored as the chat's preview or counted as a
    /// turn («No response requested.» over and over in the chats and the sidebar).
    static let quietReply = "No response requested."
    static func isQuiet(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) == quietReply }
    var isQuietReply: Bool { role == .assistant && kind == nil && Message.isQuiet(text) }
}

/// A test copy of the app (`TEST=1 ./build`: Info.plist AmboTestBuild). It marks itself so it is never taken for
/// the real app: «TEST — » before every title, an orange outline round the composer; it runs only on its own data
/// (AMBO_DATA_DIR) and asks the real CLIs nothing unless told (a message typed into a test window that looked like
/// the real app once ran a real Claude turn).
enum TestBuild {
    static let on = Bundle.main.object(forInfoDictionaryKey: "AmboTestBuild") as? Bool == true
    static let prefix = "TEST — "
    /// A test's own switch (AMBO_…): a released app takes none from whoever opens it.
    static func env(_ name: String) -> String? { on ? ProcessInfo.processInfo.environment[name] : nil }
    static func mark(_ title: String) -> String { on ? prefix + title : title }
}
