import Foundation
import Security

/// The optional hosted service restricts creation, not joining. Only a host
/// needs an owner key. No personal token is stored in the repository or app.
enum RelayAccess {
    static let endpoint = "wss://coset.petitnau.com/sync"
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "studio.coset.editor.create-room",
        kSecAttrAccount as String: "coset.petitnau.com",
    ]
    static func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
            let value = String(data: data, encoding: .utf8), !value.isEmpty
        else {
            throw CosetError("The relay creation key could not be read from Keychain.")
        }
        return value
    }

    /// Provision from a secure pipe on the operator's Mac. Never pass a secret
    /// via process arguments, print it, or overwrite an existing credential.
    static func provision() throws {
        guard isatty(STDIN_FILENO) == 0, let line = readLine(),
            line.utf8.count == 64, line.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else {
            throw CosetError("Expected the relay key on standard input.")
        }
        if let prior = try read() {
            guard prior == line else {
                throw CosetError("Another Coset relay key is already installed. No changes were made.")
            }
            return
        }
        var attrs = query
        attrs[kSecAttrLabel as String] = "Coset · Create rooms at coset.petitnau.com"
        attrs[kSecValueData as String] = Data(line.utf8)
        attrs[kSecAttrSynchronizable as String] = false
        let result = SecItemAdd(attrs as CFDictionary, nil)
        guard result == errSecSuccess, try read() == line else {
            throw CosetError("Could not verify the new Keychain entry.")
        }
    }
}
