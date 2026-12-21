import Foundation

// The Dock menu's and Quick Actions' items (Sources/NewChatActions.swift): New Chat alone while
// the picker shows one provider; then a new chat per provider in the picker's order, on that provider's first model;
// never more than iOS's four; each type read back to its provider; the providers named as the picker names them.
extension Harness {
    func checkNewChat1213() {
        let titles = { (a: [NewChatAction]) in a.map(\.title) }
        check("new chat: one provider, New Chat alone",
              titles(NewChatActions.items([("opus", "claude"), ("sonnet", "claude")])), ["New Chat"])
        check("new chat: no models, New Chat alone", titles(NewChatActions.items([])), ["New Chat"])
        let two = NewChatActions.items([("gemini-neon", "gemini"), ("opus", "claude"), ("gemini-carbon", "gemini"), ("sonnet", "claude")])
        check("new chat: two providers in his order", titles(two), ["New Chat", "New Antigravity Chat", "New Claude Chat"])
        check("new chat: each on its provider's first model", two.map { $0.model ?? "-" }, ["-", "gemini-neon", "opus"])
        check("new chat: New Chat keeps the last used model", two[0].provider == nil && two[0].model == nil, true)
        check("new chat: symbols", two.map(\.symbol), ["square.and.pencil", "plus.bubble", "plus.bubble"])
        let three = NewChatActions.items([("opus", "claude"), ("gpt-5.5", "codex"), ("gemini-neon", "gemini")])
        check("new chat: three providers", titles(three), ["New Chat", "New Claude Chat", "New Codex Chat", "New Antigravity Chat"])
        let four = NewChatActions.items([("a", "claude"), ("b", "codex"), ("c", "gemini"), ("d", "other")])
        check("new chat: at most four (iOS)", four.count, 4)
        check("new chat: types unique", Set(three.map(\.type)).count, three.count)
        check("new chat: type to provider", three.map { NewChatActions.provider(ofType: $0.type) ?? "-" }, ["-", "claude", "codex", "gemini"])
        check("new chat: every type is ours", three.allSatisfy { NewChatActions.isNewChat($0.type) }, true)
        check("new chat: another type is not", NewChatActions.isNewChat("com.example.other") || NewChatActions.isNewChat("com.geragaraza.ambo.new-chat."), false)
        check("new chat: picker names", [Provider.claude, .gemini, .codex].map { Catalog.name(of: $0) }, ["Claude", "Antigravity", "Codex"])
    }
}
