// Each provider its own colour, the same everywhere usage is shown: limit bars, chart series, model rows. Apple's own
// system colours (chosen over the companies' brand colours, Anthropic's clay #D97757 and Gemini's #3186FF, which look generic
// next to Apple's own, tested under a blue and an orange accent):
// systemOrange for Claude, systemBlue for Gemini; a provider added later takes the system
// colour of its maker's identity (ChatGPT: systemGreen). They adapt to dark and light by themselves. With an orange
// accent Claude shares the accent's colour; every bar sits under its provider's name, so colour alone means
// nothing.
// Codex: systemGreen, as the rule above already named for OpenAI (ChatGPT's own mark was green
// for years), and the one system colour that reads apart from both orange and blue on the bars and in the stacked
// chart: purple and indigo sit next to blue, yellow next to orange. For red-green colour blindness green sits close
// to orange; the name above each bar and the chart's order (Antigravity, Claude, Codex) still tell them apart.
import AppKit
import SwiftUI

enum ProviderColors {
    static func ns(_ p: Provider) -> NSColor {
        switch p {
        case .claude: .systemOrange
        case .gemini: .systemBlue
        case .codex: .systemGreen
        }
    }

    static func color(_ p: Provider) -> Color { Color(nsColor: ns(p)) }

    /// Where the tokens were spent: the CLI, not the model's maker (Claude Opus through Antigravity is Antigravity's).
    static func name(_ p: Provider) -> String {
        switch p {
        case .claude: "Claude"
        case .gemini: "Antigravity"
        case .codex: "Codex"
        }
    }

    /// The providers usage shows, in Provider's own order: Antigravity and Claude always (their rows wait with dashes before the
    /// first figures), Codex only while it is installed and signed in (CodexCLI), so nobody without it sees its rows.
    @MainActor static var shown: [Provider] {
        Provider.allCases.filter { $0 != .codex || (CodexCLI.installed && CodexCLI.signedIn == true) }
    }

    /// The providers whose tokens and dollars are counted from local logs (UsageHistory): Antigravity and Claude. Codex
    /// writes its sessions to ~/.codex/sessions, but their token lines could not be read from a real session yet (no
    /// sign-in), so Codex has no row there rather than a zero that would be false.
    static let counted: [Provider] = [.gemini, .claude]
}
