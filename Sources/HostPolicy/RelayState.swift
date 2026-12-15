import Foundation

/// What the Mac's waiting connection to the relay is doing, as shown in the ☎︎ menu.
public enum RelayStatus: Equatable, Sendable {
    case off
    case notSetUp
    case connecting
    case waiting
    case retrying(problem: String, inSeconds: Int)

    public var menuText: String {
        switch self {
        case .off: return "Away calls: off"
        case .notSetUp: return "Away calls: set up the relay first"
        case .connecting: return "Away calls: connecting to the relay…"
        case .waiting: return "Away calls: ready (waiting on the relay)"
        case .retrying(let problem, let seconds): return "Away calls: \(problem); retrying in \(seconds) s"
        }
    }
}

/// How long to wait before reconnecting to the relay after consecutive failures: 1, 2, 4 … 60 s.
public enum RelayBackoff {
    public static let maximum: TimeInterval = 60

    public static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 1 }
        return min(maximum, pow(2, Double(min(failures, 10)) - 1))
    }
}
