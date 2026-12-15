/// Which peer addresses the Mac helper accepts, before any handshake: home-network only.
///
/// Allowed: 10/8, 172.16/12, 192.168/16 (private), 169.254/16 (link-local), 127/8 (loopback),
/// 100.64/10 (CGNAT, used by Tailscale), and IPv6 ::1, fe80::/10, fc00::/7 and IPv4-mapped
/// addresses in the allowed IPv4 ranges. Everything else is refused.
public enum AddressPolicy {
    public static func isAllowed(ipv4 b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (10, _), (127, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (169, 254): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    public static func isAllowed(ipv6 b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {
            return isAllowed(ipv4: Array(b[12..<16]))                     // ::ffff:a.b.c.d
        }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true } // ::1
        if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true }          // fe80::/10
        if (b[0] & 0xFE) == 0xFC { return true }                          // fc00::/7
        return false
    }
}
