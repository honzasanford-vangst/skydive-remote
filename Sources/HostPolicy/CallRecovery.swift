import CallCore
import Foundation

/// The capability belongs to one authenticated call. A reconnect can beat TCP failure
/// detection, but a late proof must never revive a finished call.
public struct CallRecovery: Sendable {
    public private(set) var key: PairingKey?
    public private(set) var deadline: Double?
    public init() {}

    public mutating func enable(_ key: PairingKey) {
        guard deadline == nil else { return }
        self.key = key
    }

    public mutating func pause(now: Double) -> Bool {
        guard key != nil else { return false }
        if deadline == nil { deadline = now + Remote.recoverySeconds }
        return true
    }

    public func expired(now: Double) -> Bool { deadline.map { now >= $0 } ?? false }

    public mutating func resume(_ candidate: PairingKey, now: Double, unlocked: Bool) -> Bool {
        guard unlocked, key == candidate, !expired(now: now) else { return false }
        deadline = nil
        return true
    }
}
