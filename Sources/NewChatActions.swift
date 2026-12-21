// The Dock menu's items on the Mac (AppDelegate.applicationDockMenu) and the home screen's Quick Actions on the iPhone
// and iPad (ios/app/QuickActions.swift): one list, compiled by both apps, so all three devices offer the same items
// (kept plain and short; the reference is
// Terminal's Dock menu: New Window, New Window with Profile, New Command…).
//
// New Chat first, the chat File ▸ New Chat opens (on the last model used). Then, while the picker shows models of two or
// more providers, one new chat per provider, on that provider's first model in the user's order (Settings ▸ Models), as
// Terminal offers a window per profile; with one provider such an item would only repeat New Chat. Never more than
// four: iOS shows four of an app's Quick Actions at most (Apple's HIG, «Home Screen quick actions»), and there are
// three providers.
import Foundation

struct NewChatAction: Equatable, Sendable {
    /// The Quick Action's type (UIApplicationShortcutItem.type); on the Mac the menu item's identifier.
    var type: String
    var title: String
    /// The provider whose first model the chat starts on; nil: New Chat's own model.
    var provider: String?
    /// The model that is today (the Mac starts on it; the phone, which may learn the models later, goes by `provider`).
    var model: String?
    /// The Quick Action's SF Symbol (a Dock menu has no icons, as Terminal's and Safari's).
    var symbol: String
}

enum NewChatActions {
    static let newChat = "New Chat"
    /// New Chat's type; a provider's is this plus «.» and the provider («…new-chat.gemini»).
    static let newChatType = "com.geragaraza.ambo.new-chat"
    /// Apple's compose glyph, the one the phone's own New Chat button and Messages' «New Message» carry.
    static let newChatSymbol = "square.and.pencil"
    /// A new conversation, told from New Chat's compose glyph.
    static let providerSymbol = "plus.bubble"
    /// iOS shows at most four of an app's Quick Actions.
    static let most = 4

    /// The providers as the app names them (the picker's sections, Settings ▸ Models), by the raw value chats store.
    static func providerName(_ raw: String) -> String {
        switch raw {
        case "claude": return "Claude"
        case "gemini": return "Antigravity"
        case "codex": return "Codex"
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    /// The items for the picker's models in the user's order: (model id, provider raw value).
    static func items(_ models: [(id: String, provider: String)]) -> [NewChatAction] {
        var out = [NewChatAction(type: newChatType, title: newChat, provider: nil, model: nil, symbol: newChatSymbol)]
        var firsts: [(provider: String, model: String)] = []
        for m in models where !firsts.contains(where: { $0.provider == m.provider }) { firsts.append((m.provider, m.id)) }
        guard firsts.count > 1 else { return out }
        for f in firsts.prefix(most - 1) {
            out.append(NewChatAction(type: newChatType + "." + f.provider, title: "New " + providerName(f.provider) + " Chat",
                                     provider: f.provider, model: f.model, symbol: providerSymbol))
        }
        return out
    }

    /// The provider a Quick Action's type names; nil for New Chat's own (and for a type that is not Ambo's).
    static func provider(ofType type: String) -> String? {
        guard type.hasPrefix(newChatType + ".") else { return nil }
        let p = String(type.dropFirst(newChatType.count + 1))
        return p.isEmpty ? nil : p
    }

    /// The type is one of these items' (New Chat's or a provider's).
    static func isNewChat(_ type: String) -> Bool { type == newChatType || provider(ofType: type) != nil }
}
