import CryptoKit
import Foundation

/// Rules shared by the Mac helper, the iPhone app and the relay server for calls from away.
///
/// Both apps open a WebSocket to `<relay>/meet` with these headers:
///
///   X-Relay-Version: 1
///   X-Relay-Token:   the relay's access token (set when the relay was deployed)
///   X-Relay-Meeting: meeting ID, derived one-way from the pairing key
///   X-Relay-Role:    "mac" (waits) or "phone" (joins a waiting Mac)
///
/// The relay pairs one Mac and one phone per meeting, sends the Mac the text message "joined",
/// then copies binary messages both ways. The CallCore handshake and encryption run inside, so
/// the relay only ever handles ciphertext.
public enum Relay {
    public static let version = "1"
    public static let path = "/meet"
    public static let joinedMessage = "joined"

    public enum Header {
        public static let version = "X-Relay-Version"
        public static let token = "X-Relay-Token"
        public static let meeting = "X-Relay-Meeting"
        public static let role = "X-Relay-Role"
    }

    public enum Role: String, Sendable, CaseIterable {
        case mac
        case phone
    }

    /// 64 lowercase hex characters. One-way: the relay can't recover the pairing key from it, and
    /// a new pairing (revoke) gives a new meeting ID.
    public static func meetingID(for pairing: PairingKey) -> String {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: pairing.symmetricKey, salt: Data(),
                                         info: Data("skydive-remote relay meeting v1".utf8),
                                         outputByteCount: 32)
        return key.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    /// Headers for one connection, in a stable order.
    public static func headers(role: Role, meetingID: String, token: String) -> [(String, String)] {
        [(Header.version, version), (Header.token, token), (Header.meeting, meetingID), (Header.role, role.rawValue)]
    }
}

public enum RelayConfigError: Error, Equatable {
    case badAddress
    case insecureAddress
    case badToken
}

/// A relay address and access token, checked before use.
public struct RelayConfig: Equatable, Sendable {
    public static let tokenLengths = 16...256

    public let url: URL
    public let token: String

    /// `address` may be "relay.example.com", "wss://relay.example.com" or a full URL ending in
    /// /meet. Plain ws:// is accepted only for loopback (local tests).
    public init(address: String, token: String) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = trimmed.contains("://") ? trimmed : "wss://" + trimmed
        guard var components = URLComponents(string: withScheme),
              let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil, components.user == nil
        else { throw RelayConfigError.badAddress }
        switch components.scheme?.lowercased() {
        case "wss", "https": components.scheme = "wss"
        case "ws", "http":
            guard ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) else {
                throw RelayConfigError.insecureAddress
            }
            components.scheme = "ws"
        default: throw RelayConfigError.badAddress
        }
        if components.path.isEmpty || components.path == "/" { components.path = Relay.path }
        guard components.path == Relay.path, let url = components.url else { throw RelayConfigError.badAddress }

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        guard Self.tokenLengths.contains(token.count),
              token.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else { throw RelayConfigError.badToken }

        self.url = url
        self.token = token
    }

    /// Short text for settings screens; never includes the token.
    public var displayAddress: String { url.host ?? url.absoluteString }
}
