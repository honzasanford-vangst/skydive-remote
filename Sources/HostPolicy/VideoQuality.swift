/// Reduce immediately when the transport backs up, then allow a stable link to recover.
public struct VideoQuality {
    public var cellular = false
    private var limitedUntil = 0.0
    public init() {}
    public mutating func rate(now: Double, congested: Bool) -> Int {
        if congested { limitedUntil = now + 12 }
        return now < limitedUntil ? 650_000 : (cellular ? 1_250_000 : 2_500_000)
    }
}
