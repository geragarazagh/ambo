// The home screen's Quick Actions (a long press on Ambo's icon on the iPhone and iPad): the same items as the Mac's Dock
// menu (../Sources/NewChatActions.swift). New Chat is static, in Info.plist (project.yml), so
// it is there before the app first runs; the providers' items are dynamic, set each time the Mac's welcome brings the
// models in the user's order, since only the Mac knows them. An action opens the app straight on a new chat, on the item's
// provider; before the phone has heard from the Mac the action waits (pending) and lands once the app is up.
import SwiftUI
import UIKit

@MainActor enum QuickActions {
    /// An action that came before the app's model was ready (a cold launch from the icon).
    private static var pending: String?
    /// The app's model takes the actions; set once the window is up, which also takes a pending one.
    static var handler: (@MainActor (String) -> Bool)? {
        didSet {
            guard let h = handler, let p = pending else { return }
            pending = nil
            _ = h(p)
        }
    }

    @discardableResult static func perform(_ type: String) -> Bool {
        guard NewChatActions.isNewChat(type) else { return false }
        if let h = handler { return h(type) }
        pending = type
        return true
    }

    /// The providers' items for the models the Mac offers now, in the user's order. New Chat is the static one in Info.plist.
    static func publish(_ models: [RemoteModel]) {
        let items = NewChatActions.items(models.map { ($0.id, $0.provider) }).dropFirst()
        UIApplication.shared.shortcutItems = items.map {
            UIApplicationShortcutItem(type: $0.type, localizedTitle: $0.title, localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: $0.symbol), userInfo: nil)
        }
    }
}

/// Where iOS hands a Quick Action over: at a cold launch with the scene's connection options, else to the scene's
/// delegate (Apple's «Add Home Screen quick actions»). SwiftUI keeps its own window; this delegate takes the action.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { QuickActions.perform(item.type) }
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(QuickActions.perform(shortcutItem.type))
    }
}
