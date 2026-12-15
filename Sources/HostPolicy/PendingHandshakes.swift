/// Unauthenticated connections waiting to finish the handshake, capped in number.
///
/// When full, a new connection evicts the **oldest** pending one instead of being refused. A
/// stranger who keeps the slots busy then only delays your phone if they open connections faster
/// than your phone completes its handshake (normally well under a second), rather than locking it
/// out for the full 10 s handshake deadline.
public struct PendingHandshakes<ID: Hashable> {
    public let capacity: Int
    private var order: [ID] = []

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    public var count: Int { order.count }

    public func contains(_ id: ID) -> Bool { order.contains(id) }

    /// Adds `id`; returns the evicted oldest ID if the set was full.
    public mutating func insert(_ id: ID) -> ID? {
        guard !order.contains(id) else { return nil }
        var evicted: ID?
        if order.count >= capacity { evicted = order.removeFirst() }
        order.append(id)
        return evicted
    }

    /// Returns true if `id` was pending.
    @discardableResult
    public mutating func remove(_ id: ID) -> Bool {
        guard let index = order.firstIndex(of: id) else { return false }
        order.remove(at: index)
        return true
    }

    /// Empties the set; returns what was pending, oldest first.
    public mutating func removeAll() -> [ID] {
        defer { order.removeAll() }
        return order
    }
}
