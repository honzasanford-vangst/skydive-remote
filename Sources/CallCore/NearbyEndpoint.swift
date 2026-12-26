import Foundation
import Network

/// Bonjour advertises a DNS name, while a saved profile may use a numeric address.
public struct NearbyEndpoint: Sendable {
    public let host: String
    public let port: Int
    private let addresses: Set<String>

    public init(host: String, port: Int, addresses: [Data]) {
        self.host = host
        self.port = port
        self.addresses = Set(addresses.compactMap(Self.numericAddress))
    }

    public func matches(host saved: String, port savedPort: String) -> Bool {
        guard port > 0, Int(savedPort) == port else { return false }
        let name = Self.normalize(saved)
        guard !name.isEmpty else { return false }
        let dnsName = Self.normalize(host)
        return name == dnsName || (!name.contains(".") && name + ".local" == dnsName)
            || addresses.contains(name)
    }

    /// A Tailscale DNS label is only a hint. Verify the local helper with
    /// the pairing key before attributing its advertisement to this profile.
    public func isTailscaleCandidate(for saved: String, port savedPort: String) -> Bool {
        let labels = Self.normalize(saved).split(separator: ".", omittingEmptySubsequences: false)
        guard port > 0, Int(savedPort) == port, labels.count == 4,
              !labels[0].isEmpty, !labels[1].isEmpty, labels[2] == "ts", labels[3] == "net" else { return false }
        return Self.normalize(host) == labels[0] + ".local"
    }

    private static func normalize(_ value: String) -> String {
        var name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if let address = IPv6Address(name) { return address.debugDescription }
        return name
    }

    private static func numericAddress(_ bytes: Data) -> String? {
        guard bytes.count >= MemoryLayout<sockaddr>.size, bytes.count <= MemoryLayout<sockaddr_storage>.size else {
            return nil
        }
        var storage = sockaddr_storage()
        _ = withUnsafeMutableBytes(of: &storage) { bytes.copyBytes(to: $0) }
        guard storage.ss_len == bytes.count else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(bytes.count), &buffer, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        return normalize(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}
