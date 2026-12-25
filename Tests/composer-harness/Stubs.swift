// What the composer needs from files outside it, for the offscreen harness only.
import Foundation
struct ComposerDraft {
    var text = ""
    var attachments: [String] = []
    var quote: String?
}

/// The updater as the app menu names it (Menus.swift: Check for Updates…); the harness links no Sparkle (Updates.swift).
@MainActor final class Updates: NSObject {
    static let shared = Updates()
    @objc func check(_ sender: Any?) {}
}

/// The scheduler's clock, which the composer's Send Later pill reads (Sources/Later.swift, not compiled here).
@MainActor final class Later { static var now: () -> Date = { Date() } }
/// The wait after a limit's reset, which Send Later's «When the Limit Resets» adds (Sources/AutoResume.swift).
enum AutoResume { static let delay: TimeInterval = 9 }

/// The «/» list's source (Sources/SlashCatalog.swift reads the CLIs through the engines, not compiled here): empty, so
/// the composer's own paths run and the menu stays shut.
@MainActor final class SlashCatalog {
    static let shared = SlashCatalog()
    static let changed = Notification.Name("ambo.slash.changed")
    func ensure(_ p: Provider, folder: String) {}
    func menu(_ p: Provider, folder: String) -> [SlashEntry] { [] }
}

/// The one-shot run of the small model that names a chat (Sources/Usage.swift, not compiled here): the composer names none.
enum OneShot {
    struct Output: Sendable { var status: Int32; var stdout: Data }
    static func run(_ executable: String, _ arguments: [String], stdin: Data? = nil, environment: [String: String],
                    cwd: String = "", timeout: TimeInterval) -> Output? { nil }
}

/// SessionFiles.swift needs the whole app; ChatTitler only hands it a title's conversation to clear.
enum SessionFiles {
    nonisolated static func removeBrain(_ session: String) {}
    @MainActor static func forgetLater(_ provider: Provider, session: String) {}
}

/// As in RemoteWire.swift.
struct AddedFile: Codable, Sendable, Equatable { var at: Double, name: String }

/// The sidebar's order (Sources/CLI.swift, not compiled here): the search's pool asks for it.
extension Chat { static func sidebarOrder(_ all: [Chat]) -> [Chat] { all } }
