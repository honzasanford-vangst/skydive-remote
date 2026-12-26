import CallCore
import Foundation
import Testing

@Test func nearbyMatchesResolvedAddressesAndDNSNamesOnlyOnSamePort() {
    var v4 = sockaddr_in()
    v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    v4.sin_family = sa_family_t(AF_INET)
    inet_pton(AF_INET, "192.0.2.10", &v4.sin_addr)
    var v6 = sockaddr_in6()
    v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    v6.sin6_family = sa_family_t(AF_INET6)
    inet_pton(AF_INET6, "fd00::1", &v6.sin6_addr)
    let endpoint = NearbyEndpoint(host: "StudioMac.local.", port: 47900,
        addresses: [withUnsafeBytes(of: v4) { Data($0) }, withUnsafeBytes(of: v6) { Data($0) }, Data()])
    for host in ["studiomac", "STUDIOMAC.local", " StudioMac.local. ", "192.0.2.10", "[fd00:0:0:0::1]"] {
        #expect(endpoint.matches(host: host, port: "47900"))
        #expect(!endpoint.matches(host: host, port: "47901"))
    }
    for host in ["", "other.local", "192.0.2.11", "fd00::2"] {
        #expect(!endpoint.matches(host: host, port: "47900"))
    }
}

@Test func tailscaleAliasRequiresSameMachineLabelAndPort() {
    let local = NearbyEndpoint(host: "StudioMac.local.", port: 47900, addresses: [])
    let vpn = "studiomac.example.ts.net"
    #expect(local.isTailscaleCandidate(for: vpn, port: "47900"))
    #expect(!local.matches(host: vpn, port: "47900"))
    #expect(!local.isTailscaleCandidate(for: vpn, port: "47901"))
    #expect(!local.isTailscaleCandidate(for: "other.example.ts.net", port: "47900"))
    #expect(!local.isTailscaleCandidate(for: "studiomac.example.org", port: "47900"))
}
