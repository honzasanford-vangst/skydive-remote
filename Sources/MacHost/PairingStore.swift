import CallCore

/// Keeps the pairing key in the login Keychain.
enum PairingStore {
    private static let account = "pairing-key"

    static func loadOrCreate() throws -> PairingKey {
        if let data = try Keychain.load(account) { return try PairingKey(bytes: data) }
        let key = PairingKey.generate()
        try replace(with: key)
        return key
    }

    static func replace(with key: PairingKey) throws { try Keychain.save(key.bytes, account) }
}
