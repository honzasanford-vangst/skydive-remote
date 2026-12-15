/// Keeps a slow link close to live. Once too much is waiting to be sent, audio and video are
/// dropped until most of it has gone; video then restarts with a fresh keyframe.
public struct SendBacklog: Sendable {
    public static let high = 1_000_000
    public static let low = 250_000

    public private(set) var bytes = 0
    /// True while audio and video should be dropped.
    public private(set) var isCongested = false

    public init() {}

    public mutating func queued(_ count: Int) {
        bytes += count
        if bytes > Self.high { isCongested = true }
    }

    /// Returns true when the link has just caught up.
    public mutating func sent(_ count: Int) -> Bool {
        bytes -= count
        guard isCongested, bytes < Self.low else { return false }
        isCongested = false
        return true
    }
}
