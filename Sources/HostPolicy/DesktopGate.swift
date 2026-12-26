/// Only a verified caller enters this gate. Never resume an active call after a lock.
public struct DesktopGate: Sendable {
    public enum Action: Equatable, Sendable { case wait, start, keepRunning, expire, end }
    private let deadline: Double
    public private(set) var running = false

    public init(deadline: Double) { self.deadline = deadline }

    public mutating func check(unlocked: Bool, now: Double) -> Action {
        if running { return unlocked ? .keepRunning : .end }
        guard now < deadline else { return .expire }
        guard unlocked else { return .wait }
        running = true
        return .start
    }
}
