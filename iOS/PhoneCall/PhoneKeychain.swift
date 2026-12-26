import Foundation
import Security

struct Credentials: Codable, Equatable {
    let code: String
    let token: String
}

/// Keeps secrets on this iPhone only (Keychain, this device, after first unlock): the pairing code
/// and the relay's access token.
enum PhoneKeychain {
    private static let service = "phone-desktop-assistant"
    private static let pairingAccount = "pairing-code"
    private static let relayTokenAccount = "relay-token"

    static func loadCode() -> String? { load(pairingAccount) }
    static func credentials(_ account: String) -> Credentials? {
        guard let value = load(account) else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: Data(value.utf8))
    }

    static func store(_ value: Credentials, account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        save(String(decoding: data, as: UTF8.self), account)
        return credentials(account) == value
    }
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

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }

    private static func save(_ value: String, _ account: String) {
        let update = [kSecValueData as String: Data(value.utf8)]
        guard SecItemUpdate(query(account) as CFDictionary, update as CFDictionary) == errSecItemNotFound else { return }
        var query = query(account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }
}
