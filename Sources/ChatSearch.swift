// Where a search finds a chat (SearchWords.swift says what is looked for). A chat is found when one of its messages, with
// the title, holds every word: words scattered over a long chat's hundred messages would find nearly every long chat. A
// message is what it says and the files that went with it: the names of the files sent with it and the paths of the
// files the model wrote, edited, moved or deleted. So the chat a document was sent to, or the one that changed a file,
// is found by the file's name, which is often all a person has. Commands and what they printed are not searched, nor
// files only read: nearly every chat has read the same ones.
import Foundation

enum ChatSearch {
    struct Hit: Equatable {
        /// The message; nil when the title or the unsent text alone holds the words.
        var message: UUID?
        /// What it says there: its text, or the file's name; nil when only the title holds the words.
        var text: String?
        /// The text is a file's name or path, shown as it is.
        var file = false
    }

    /// The newest message that holds the words, what was said before what was thought or done; then the unsent text, the title.
    static func hit(_ words: SearchWords, title: String, draft: String?, messages: [Message]) -> Hit? {
        guard !words.isEmpty else { return nil }
        let left = words.missing(from: title)
        // The title holds them all: a message that does too still says more than the title.
        let wanted = left.isEmpty ? words.words : left
        for m in messages.reversed() where m.kind == nil && !m.isQuietReply { if let h = hit(wanted, m) { return h } }
        for m in messages.reversed() where m.kind != nil { if let h = hit(wanted, m) { return h } }
        if let draft, holds(draft, wanted) { return Hit(message: nil, text: draft) }
        return left.isEmpty ? Hit() : nil
    }

    /// Whether the chat is found, without saying where: from the title on, the first message that will do.
    static func found(_ words: SearchWords, title: String, draft: String?, messages: ArraySlice<Message>) -> Bool {
        guard !words.isEmpty else { return false }
        let left = words.missing(from: title)
        return left.isEmpty || draft.map { holds($0, left) } ?? false || messages.contains { !$0.isQuietReply && hit(left, $0) != nil }
    }

    private static func hit(_ words: [String], _ m: Message) -> Hit? {
        let files = names(m)
        if files.isEmpty { return holds(m.text, words) ? Hit(message: m.id, text: m.text) : nil }
        let left = words.filter { !has(m.text, $0) }
        if left.isEmpty { return Hit(message: m.id, text: m.text) }
        guard left.allSatisfy({ w in files.contains { has($0, w) } }) else { return nil }
        // The file that holds the words the text does not; what was done to it stands before it («Edited Sources/App.swift»).
        return Hit(message: m.id, text: files.first { f in left.contains { has(f, $0) } }.map { (m.tool.map { $0.verb + " " } ?? "") + $0 }, file: true)
    }

    private static func names(_ m: Message) -> [String] {
        if let t = m.tool { return ["Wrote", "Edited", "Moved", "Deleted"].contains(t.verb) && !t.detail.isEmpty ? [t.detail] : [] }
        return m.attachments.map { ($0 as NSString).lastPathComponent }
    }

    private static func has(_ text: String, _ word: String) -> Bool { text.range(of: word, options: SearchWords.options) != nil }
    private static func holds(_ text: String, _ words: [String]) -> Bool { words.allSatisfy { has(text, $0) } }

    /// The answers kept while the same words stay in the search field. The list asks about every chat again at every
    /// change of any chat, up to ten times a second while a model writes; only the messages come since the last
    /// asking, and the last one, which may still grow, are read again.
    struct Memo {
        private struct Seen { var title: String, draft: String?, count: Int, last: UUID?, found: Bool }
        private var words = SearchWords("")
        private var seen: [UUID: Seen] = [:]

        mutating func found(_ w: SearchWords, chat: UUID, title: String, draft: String?, messages: [Message]) -> Bool {
            if w != words { words = w; seen = [:] }
            var from = 0
            if let s = seen[chat], s.title == title, s.draft == draft, s.count <= messages.count,
               s.count == 0 || messages[s.count - 1].id == s.last {
                if s.found { return true }
                from = max(0, s.count - 1)
            }
            let yes = ChatSearch.found(w, title: title, draft: draft, messages: messages[from...])
            seen[chat] = Seen(title: title, draft: draft, count: messages.count, last: messages.last?.id, found: yes)
            return yes
        }
    }
}

/// Every past chat, for one search over all of them: the list's, those in Recently Deleted, the sessions no chat holds
/// (PastSessions.swift), each part in its own order. The sidebar, a phone and `ambo-cli search` look through the same one.
struct ChatPool: Sendable {
    var chats: [Chat], deleted: [Chat], sessions: [Chat]
    var all: [Chat] { chats + deleted + sessions }
}

/// What a search found in each part.
struct ChatsFound: Sendable, Equatable {
    var chats: [UUID] = [], deleted: [UUID] = [], sessions: [UUID] = []
}

/// The search run aside: every chat's whole text is read, tens of megabytes, and the window must not wait for that.
actor ChatFinder {
    private var memo = ChatSearch.Memo()
    func find(_ words: SearchWords, in pool: ChatPool) -> ChatsFound {
        func found(_ list: [Chat]) -> [UUID] {
            list.compactMap { memo.found(words, chat: $0.id, title: $0.title, draft: $0.draft?.searched, messages: $0.messages) ? $0.id : nil }
        }
        return ChatsFound(chats: found(pool.chats), deleted: found(pool.deleted), sessions: found(pool.sessions))
    }
}

extension Store {
    var pool: ChatPool {
        ChatPool(chats: Chat.sidebarOrder(Array(chats.values)), deleted: Chat.sidebarOrder(Array(deleted.values)), sessions: sessionOrder.compactMap { sessions[$0] })
    }
}
