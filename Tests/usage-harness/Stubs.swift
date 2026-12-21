// What TestShot.swift asks of the app and the harness does not compile (Rewind.swift, App.swift): the rewind ring off
// and no main window, so TestWindow's display pass does what it does in an app with rewind off.
import AppKit

@MainActor final class Rewind {
    static var armed: Bool { false }
    static let shared = Rewind()
    func changed() {}
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    final class Main { var window: NSWindow? }
    var main: Main? { nil }
}

/// SessionFiles.swift needs the whole app; ChatTitler only hands it a title's conversation to clear.
enum SessionFiles {
    nonisolated static func removeBrain(_ session: String) {}
    @MainActor static func forgetLater(_ provider: Provider, session: String) {}
}
