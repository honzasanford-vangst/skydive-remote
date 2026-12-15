import Foundation

/// Tracks when we last heard from the other side; a call ends once it's been silent too long.
public struct LivenessMonitor: Sendable {
    public let timeout: TimeInterval
    public private(set) var lastHeard: Date

    public init(timeout: TimeInterval = Liveness.timeout, now: Date = Date()) {
        self.timeout = timeout
        self.lastHeard = now
    }

    public mutating func heard(at now: Date = Date()) {
        if now > lastHeard { lastHeard = now }
    }

    public func silence(at now: Date = Date()) -> TimeInterval { now.timeIntervalSince(lastHeard) }

    public func isExpired(at now: Date = Date()) -> Bool {
        silence(at: now) > timeout
    }
}
