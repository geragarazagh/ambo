// A chat whose file says «go on at 19:20» is the one thing Ambo sends to an agent by itself after a launch, and the agent works
// with every privacy permission the person gave Ambo. Any program of the same user can write a file into the chats folder,
// so the time counts only with Ambo's own mark beside it: an HMAC of the chat as written, under a key in the login keychain
// that macOS gives to this app alone (the item's access list names Ambo's signature). A file without it, or changed since by
// anyone else, opens as any chat; only its automatic continue is off, and Turn On is there (2026-12-23).
// Builds without a developer's signature have no identity the keychain could hold on to and would ask for a password at
// every rebuild: they take files as they are.
import CryptoKit
import Foundation
import Security

enum ChatSeal {
    private static let service = (Bundle.main.bundleIdentifier ?? "com.geragaraza.ambo") + ".seal"

    /// Read once, at the first chat with a continue armed: without one the keychain is never touched.
    private static let key: SymmetricKey? = {
        if TestBuild.on { return SymmetricKey(data: Data("test copies leave the keychain alone".utf8)) }
        let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "chats"]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let d = found as? Data, d.count == 32 { return SymmetricKey(data: d) }
        guard status == errSecItemNotFound else { Diag.log("seal.key", ["status": Int(status)]); return nil }
        let new = SymmetricKey(size: .bits256)
        let added = SecItemAdd(item.merging([kSecValueData: new.withUnsafeBytes { Data($0) }]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { Diag.log("seal.key", ["status": Int(added)]); return nil }
        return new
    }()

    private static var used: Bool { TestBuild.on || SigningTeam.own != nil }

    /// The chat as it is written: marked while a continue is armed, unmarked otherwise.
    static func sealed(_ c: Chat) -> Chat {
        var c = c
        c.seal = nil
        guard c.autoResume != nil, used, let key, let d = bytes(c) else { return c }
        c.seal = Data(HMAC<SHA256>.authenticationCode(for: d, using: key)).base64EncodedString()
        return c
    }

    /// The mark is there and is Ambo's, on this very content.
    static func holds(_ c: Chat) -> Bool {
        guard used else { return true }
        var bare = c
        bare.seal = nil
        guard let s = c.seal.flatMap({ Data(base64Encoded: $0) }), let key, let d = bytes(bare) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(s, authenticating: d, using: key)
    }

    /// The content as a reader of the file gets it: written and read once first, since dates lose their fractions on the way.
    private static func bytes(_ c: Chat) -> Data? {
        let r = JSONDecoder()
        r.dateDecodingStrategy = .iso8601
        guard let d = try? Store.encode(c), let again = try? r.decode(Chat.self, from: d) else { return nil }
        return try? Store.encode(again)
    }
}
