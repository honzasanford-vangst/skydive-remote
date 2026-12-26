import Foundation

public enum Remote {
    public static let service = "_skydive-call._tcp"
    public static let resumeMarker = Data([0x52])
    public static let recoverySeconds: TimeInterval = 15
    public static let recoveryRequest = "remote/recover/"
    public static let recoveryAccepted = "remote/recovering-enabled"
    public static let constrained = "remote/constrained"
    public static let normal = "remote/normal"
    public static let cellular = "remote/cellular"
    public static let wifi = "remote/wifi"
}

/// Only local host names can be imported by the scanner. Relay settings stay separate.
public struct PairingInvitation: Codable, Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public let code: String

    public init?(host: String, port: UInt16, code: String) {
        guard host.hasSuffix(".local"), (1...63).contains(host.count - 6),
              host.dropLast(6).utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 }),
              port > 0, let key = try? PairingKey(code: code) else { return nil }
        self.host = host
        self.port = port
        self.code = key.code
    }

    public var data: Data { get throws { try JSONEncoder().encode(self) } }

    public init?(scan: String) {
        guard scan.utf8.count < 512,
              let value = try? JSONDecoder().decode(Self.self, from: Data(scan.utf8)) else { return nil }
        self.init(host: value.host, port: value.port, code: value.code)
    }
}
