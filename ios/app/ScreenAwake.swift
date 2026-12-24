// The screen stays on while something runs that its going dark would hide or stop: a dictation, a file on its way. Several may at once.
import UIKit

@MainActor enum ScreenAwake {
    enum Reason { case dictation, sending, receiving }
    private static var reasons: Set<Reason> = []
    static func set(_ r: Reason, _ on: Bool) {
        if on { reasons.insert(r) } else { reasons.remove(r) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}
