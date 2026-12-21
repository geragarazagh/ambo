// The Developer ID team this very process is signed by, read from its own signature. Compiled into the app and into its
// keep-awake helper (KeepAwakeHelper/main.swift): each talks only to a peer of the same team, so a fork signed by
// somebody else's team works as it is built, with no team written in the code. Nil in an ad hoc build: it has no team,
// and then there is nobody to trust (the app says so, the root helper refuses every connection).
import Foundation
import Security

enum SigningTeam {
    static let own: String? = {
        var code: SecCode?
        var still: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              // It goes into a requirement's text: letters and digits only, as Apple's team ids are.
              !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }()

    /// What a peer named `id` must be signed as.
    static func requirement(for id: String) -> String? {
        own.map { "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\($0)\"" }
    }
}
