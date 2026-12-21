// What the phone keeps between launches, shared by the app and its Share extension through the app group: the
// pairing payload (how to find and trust the Mac), the token the Mac gave at pairing (in the Keychain), the address
// that worked last, and the chat list as last seen (for the Share sheet's chooser). Nothing else: every setting and
// every chat lives on the Mac (RemoteWire.swift, top).
import Foundation
import Security

enum Vault {
    static let group = "group.com.geragaraza.ambo"

    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    /// The app group's folder: files the Share extension hands to the app.
    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.temporaryDirectory
    }

    static var payload: PairingPayload? {
        get {
            guard let d = defaults.data(forKey: "pairing") else { return nil }
            return try? Frame.decoder.decode(PairingPayload.self, from: d)
        }
        set {
            if let p = newValue, let d = try? Frame.encoder.encode(p) { defaults.set(d, forKey: "pairing") }
            else { defaults.removeObject(forKey: "pairing") }
        }
    }

    /// The host (an address) that completed TLS with the right pin last time; tried first next time.
    static var lastHost: String? {
        get { defaults.string(forKey: "lastHost") }
        set { defaults.set(newValue, forKey: "lastHost") }
    }

    struct CachedChat: Codable, Sendable, Identifiable, Equatable {
        var id: UUID
        var title: String
        var updated: Date?   // nil: kept by a build before 2026-12-17
    }

    static var chats: [CachedChat] {
        get {
            guard let d = defaults.data(forKey: "chats") else { return [] }
            return (try? JSONDecoder().decode([CachedChat].self, from: d)) ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "chats") }
    }

    // MARK: token, in the Keychain (the app group doubles as the Keychain access group, so the extension reads it)

    private static let service = "com.geragaraza.ambo"
    // nosemgrep (the keychain item's name, not a secret)
    private static let account = "token"

    /// The Keychain's answer to the last read of the token, for the diagnostics log: «no token» and «may not read it» are
    /// different faults, and both end in the pairing code being tried again.
    nonisolated(unsafe) private(set) static var tokenStatus: OSStatus = errSecSuccess

    static var token: String? {
        get {
            let v = read(account: account)
            tokenStatus = lastStatus
            return v
        }
        set { write(newValue, account: account); if newValue != nil { tokenStatus = lastStatus } }
    }
    nonisolated(unsafe) private static var lastStatus: OSStatus = errSecSuccess

    private static func read(account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        lastStatus = SecItemCopyMatching(q as CFDictionary, &out)
        guard lastStatus == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func write(_ value: String?, account: String) {
        SecItemDelete(base(account) as CFDictionary)
        guard let value else { return }
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        // nosemgrep (the app must reach the pairing token behind the lock screen after the first unlock, so it is kept readable after first unlock, without a fresh sign-in)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        // nosemgrep (the app must reach the pairing token behind the lock screen after the first unlock, so it is kept readable after first unlock, without a fresh sign-in)
        lastStatus = SecItemAdd(q as CFDictionary, nil)
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: group]
    }

    /// A new pairing replaces the old one whole: the old token belongs to the old payload's Mac.
    /// What it replaced, put back when the Mac refuses the new code: an expired code opened by chance took a good pairing
    /// away for nothing (2026-12-17). Kept on disk until the new Mac lets the phone in: one that never answers, and the app
    /// ended meanwhile, left neither pairing.
    private struct Before: Codable { var payload: PairingPayload; var host: String? }
    private static var before: (payload: PairingPayload, token: String, host: String?)? {
        get {
            guard let t = read(account: accountBefore), let d = defaults.data(forKey: "pairingBefore"),
                  let b = try? Frame.decoder.decode(Before.self, from: d) else { return nil }
            return (b.payload, t, b.host)
        }
        set {
            write(newValue?.token, account: accountBefore)
            if let b = newValue, let d = try? Frame.encoder.encode(Before(payload: b.payload, host: b.host)) { defaults.set(d, forKey: "pairingBefore") }
            else { defaults.removeObject(forKey: "pairingBefore") }
        }
    }
    // nosemgrep (the keychain item's name, not a secret)
    private static let accountBefore = "token before"

    /// The new Mac let the phone in: the pairing before it is done with.
    static func settle() { if defaults.data(forKey: "pairingBefore") != nil { before = nil } }

    /// The Mac forgotten (Forget This Mac): its token, address and the titles kept for the Share sheet.
    static func forget() {
        before = nil
        payload = nil
        token = nil
        lastHost = nil
        chats = []
    }

    /// The new code was refused: the pairing before it is back. False when there was none.
    static func restore() -> Bool {
        guard let b = before else { return false }
        before = nil
        payload = b.payload
        token = b.token
        lastHost = b.host
        return true
    }

    static func pair(with p: PairingPayload) {
        if let old = payload, let t = token { before = (old, t, lastHost) }
        payload = p
        token = nil
        lastHost = nil
    }
}
