import UIKit

/// The touch under a finished action (his word 2026-12-20: a seasoning, not under every button): a light tap where a press is
/// the whole of it (Copy, Share, Send, Stop), the system's «success» where the result comes a moment later (a chat copied, a
/// picture saved). Menus, switches, swipes and the keyboard already have the system's own. Nothing is felt where the person
/// turned System Haptics off.
@MainActor enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func done() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}
