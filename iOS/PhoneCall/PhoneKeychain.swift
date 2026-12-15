import Foundation
import Security

/// Keeps secrets on this iPhone only (Keychain, this device, after first unlock): the pairing code
/// and the relay's access token.
enum PhoneKeychain {
    private static let service = "phone-desktop-assistant"
    private static let pairingAccount = "pairing-code"
    private static let relayTokenAccount = "relay-token"

    static func loadCode() -> String? { load(pairingAccount) }
    static func saveCode(_ code: String) { save(code, pairingAccount) }
    static func deleteCode() { delete(pairingAccount) }

    static func loadRelayToken() -> String? { load(relayTokenAccount) }
    static func saveRelayToken(_ token: String) {
        if token.isEmpty { delete(relayTokenAccount) } else { save(token, relayTokenAccount) }
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func load(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }

    private static func save(_ value: String, _ account: String) {
        delete(account)
        var query = query(account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }
}
