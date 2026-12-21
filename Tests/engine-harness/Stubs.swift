import Foundation
// Harness-only copy of the shell's Provider (Models.swift is owned by the shell helper).
enum Provider: String, Codable, Sendable, CaseIterable { case claude, gemini, codex }

/// Harness-only copy of ClaudeRegistry's root (ClaudeFiles.swift), which Compaction.swift reads settings.json from.
enum ClaudeRegistry {
    static var root: String {
        ProcessInfo.processInfo.environment["AMBO_CLAUDE_DIR"] ?? (NSHomeDirectory() + "/.claude")
    }
}

/// The app's test-copy flag (Sources/Models.swift, not compiled here): the harness is no app bundle, which is what lets
/// it point the engines at stand-ins (EngineBinary.readsStandIns).
enum TestBuild { static let on = false }
