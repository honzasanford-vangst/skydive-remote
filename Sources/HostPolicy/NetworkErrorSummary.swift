import Network

/// Log-safe summary of a Network framework error: a fixed category and a numeric code only.
public enum NetworkErrorSummary {
    public static func summary(_ error: NWError) -> String {
        switch error {
        case .posix(let code): return "posix \(code.rawValue)"
        case .dns(let code): return "dns \(code)"
        case .tls(let status): return "tls \(status)"
        // Other cases (e.g. Wi-Fi Aware on newer SDKs) are reported by category only.
        default: return "network other"
        }
    }
}
