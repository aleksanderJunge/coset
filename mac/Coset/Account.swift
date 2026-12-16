import CryptoKit
import Foundation
import Security

extension Data {
    var web64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init(web64 value: String, size: Int) throws {
        var encoded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded += "=" }
        guard let data = Data(base64Encoded: encoded), data.count == size, data.web64 == value else {
            throw CosetError("Coset couldn’t verify the key for this project.")
        }
        self = data
    }
}

/// One local account per macOS login. A lost activation reply can be retried
/// with the same seed. The seed never crosses the network or enters preferences.
struct Account: Codable {
    private let seed: Data
    var username = ""
    var pendingKey = ""
    var pendingName = ""

    init() {
        seed = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    private func derive(_ purpose: String) -> Data {
        HKDF<SHA256>
            .deriveKey(
                inputKeyMaterial: SymmetricKey(data: seed),
                salt: Data("Coset account v2".utf8), info: Data(purpose.utf8),
                outputByteCount: 32
            )
            .withUnsafeBytes { Data($0) }
    }
    var token: String { derive("authenticate").web64 }
    func ticket(_ room: String) -> String { derive("folder/" + room).web64 }
    private var agreement: Curve25519.KeyAgreement.PrivateKey {
        get throws { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: derive("box")) }
    }
    var publicKey: String { get throws { try agreement.publicKey.rawRepresentation.web64 } }

    static func canonical(_ input: String) -> String {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return s.hasPrefix("@") ? String(s.dropFirst()) : s
    }
    static func valid(_ name: String) -> Bool {
        name.range(of: "^[a-z][a-z0-9_]{2,23}$", options: .regularExpression) != nil
    }
    private func context(_ room: String, owner: String, recipient: String) -> Data {
        Data("Coset/project/v2/\(room)/\(owner)/\(recipient)".utf8)
    }
    // HPKE authenticated mode binds each envelope to the owner, recipient and room.
    func seal(_ key: Data, room: String, for target: String, publicKey: String) throws -> String {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(web64: publicKey, size: 32))
        var sender = try HPKE.Sender(
            recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly,
            info: context(room, owner: username, recipient: target), authenticatedBy: agreement)
        let data = try sender.seal(key)
        return (sender.encapsulatedKey + data).web64
    }
    func unseal(_ reply: JSON, room: String) throws -> Data {
        guard reply.str("id") == room, !reply.str("owner").isEmpty else {
            throw CosetError("Unexpected project identity.")
        }
        let data = try Data(web64: reply.str("sealed"), size: 80)
        let owner = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: Data(web64: reply.str("public"), size: 32))
        var recipient = try HPKE.Recipient(
            privateKey: agreement, ciphersuite: .Curve25519_SHA256_ChachaPoly,
            info: context(room, owner: reply.str("owner"), recipient: username),
            encapsulatedKey: Data(data.prefix(32)), authenticatedBy: owner)
        let key = try recipient.open(Data(data.dropFirst(32)))
        let check = try Replica().call(["op": "roomID", "key": key.web64])
        guard check.str("room") == room else { throw CosetError("Project key mismatch.") }
        return key
    }
}

/// The app saves the pending registration first, then replaces it after the
/// server has committed. Tests use an isolated in-memory wallet.
enum AccountStore {
    #if COSET_QA
        private static var testAccount: Account?
        static func read() throws -> Account? { testAccount }
        static func save(_ account: Account) throws { testAccount = account }
    #else
        private static var query: [String: Any] {
            // The nightly is a separate app but connects to the same Coset
            // account. Keychain still controls access for this executable.
            #if COSET_NIGHTLY
                let bundle = "studio.coset.editor"
            #else
                let bundle = Bundle.main.bundleIdentifier ?? "studio.coset.local"
            #endif
            return [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: bundle + ".account.v2",
                kSecAttrAccount as String: "coset.petitnau.com",
                kSecAttrSynchronizable as String: false,
            ]
        }
        static func read() throws -> Account? {
            var item: CFTypeRef?
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = item as? Data else {
                throw CosetError("Unlock your login Keychain and allow Coset to read your account, then try again.")
            }
            return try JSONDecoder().decode(Account.self, from: data)
        }
        static func save(_ account: Account) throws {
            let data = try JSONEncoder().encode(account)
            var attrs = query
            attrs[kSecAttrLabel as String] = "Coset · Account"
            attrs[kSecValueData as String] = data
            var result = SecItemAdd(attrs as CFDictionary, nil)
            if result == errSecDuplicateItem {
                guard let prior = try read(), prior.token == account.token,
                    prior.username.isEmpty || prior.username == account.username
                else {
                    throw CosetError("This Mac already has a different Coset account.")
                }
                result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            }
            guard result == errSecSuccess, let check = try read(),
                check.token == account.token, check.username == account.username,
                check.pendingKey == account.pendingKey
            else {
                throw CosetError("Your account couldn’t be saved to your login Keychain.")
            }
        }
    #endif

    /// A one-time activation may be preloaded from a secure pipe on this Mac.
    static func provision() throws {
        guard isatty(STDIN_FILENO) == 0, let value = readLine(),
            value.range(of: "^COSET(-[A-HJ-NP-Z2-9]{5}){6}$", options: .regularExpression) != nil
        else {
            throw CosetError("Expected a single activation key on standard input.")
        }
        var a = try read() ?? Account()
        guard a.username.isEmpty && (a.pendingKey.isEmpty || a.pendingKey == value) else {
            throw CosetError("Coset already has an account or a different activation key on this Mac.")
        }
        a.pendingKey = value
        try save(a)
    }
}
