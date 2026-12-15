import Foundation

/// Call audio format in both directions: 16-bit signed mono PCM at 24 kHz, 20 ms per packet.
public enum CallAudio {
    public static let sampleRate: Double = 24_000
    public static let samplesPerPacket = 480
}

/// One 20 ms packet of call audio with a sequence number for ordering and loss detection.
public struct AudioPacket: Equatable, Sendable {
    public var sequence: UInt32
    public var samples: [Int16]

    public init(sequence: UInt32, samples: [Int16]) {
        self.sequence = sequence
        self.samples = samples
    }

    public func frame(_ kind: MessageKind) -> Frame {
        var out = Data(capacity: 4 + samples.count * 2)
        out.appendUInt32BE(sequence)
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            out.append(UInt8(truncatingIfNeeded: bits))
            out.append(UInt8(bits >> 8))
        }
        return Frame(kind: kind, payload: out)
    }

    public init(frame: Frame) throws {
        let p = frame.payload
        guard frame.kind == .audioUp || frame.kind == .audioDown,
              p.count >= 4, (p.count - 4) % 2 == 0 else { throw MessageError.truncated }
        sequence = p.readUInt32BE(at: p.startIndex)
        var out: [Int16] = []
        out.reserveCapacity((p.count - 4) / 2)
        var i = p.startIndex + 4
        while i < p.endIndex {
            out.append(Int16(bitPattern: UInt16(p[i]) | (UInt16(p[i + 1]) << 8)))
            i += 2
        }
        samples = out
    }
}

/// Splits a continuous sample stream into fixed 20 ms packets.
public struct AudioPacketizer: Sendable {
    private var pending: [Int16] = []
    private var nextSequence: UInt32 = 0

    public init() {}

    public mutating func push(_ samples: [Int16]) -> [AudioPacket] {
        pending.append(contentsOf: samples)
        var packets: [AudioPacket] = []
        while pending.count >= CallAudio.samplesPerPacket {
            packets.append(AudioPacket(sequence: nextSequence, samples: Array(pending.prefix(CallAudio.samplesPerPacket))))
            pending.removeFirst(CallAudio.samplesPerPacket)
            nextSequence &+= 1
        }
        return packets
    }
}

/// Smooths network jitter: holds a few packets, plays them in sequence order, fills gaps with
/// silence and drops packets that arrive too late to play.
public struct JitterBuffer: Sendable {
    public let targetDepth: Int
    public let maxDepth: Int
    private var packets: [UInt32: [Int16]] = [:]
    private var nextToPlay: UInt32?
    private var started = false

    public init(targetDepth: Int = 3, maxDepth: Int = 25) {
        self.targetDepth = targetDepth
        self.maxDepth = maxDepth
    }

    public var depth: Int { packets.count }

    public mutating func insert(_ packet: AudioPacket) {
        // Once playing, a packet older than the next one to play is too late to use.
        if started, let next = nextToPlay, Int32(bitPattern: packet.sequence &- next) < 0 { return }
        packets[packet.sequence] = packet.samples
        // If we fall far behind (e.g. after a stall), skip ahead to stay close to live.
        if packets.count > maxDepth, let newest = packets.keys.max() {
            let keepFrom = newest &- UInt32(targetDepth - 1)
            packets = packets.filter { Int32(bitPattern: $0.key &- keepFrom) >= 0 }
            nextToPlay = keepFrom
        }
    }

    /// The next 20 ms to play: real audio if present, otherwise silence.
    public mutating func pop() -> [Int16] {
        let silence = [Int16](repeating: 0, count: CallAudio.samplesPerPacket)
        if !started {
            guard packets.count >= targetDepth else { return silence }
            started = true
            nextToPlay = packets.keys.min() // (re)start at the oldest buffered packet
        }
        guard let next = nextToPlay else { return silence }
        nextToPlay = next &+ 1
        // Anything still buffered below the play point can no longer be played.
        packets = packets.filter { Int32(bitPattern: $0.key &- next) >= 0 }
        if let samples = packets.removeValue(forKey: next) { return samples }
        if packets.isEmpty { started = false } // underrun: rebuffer
        return silence
    }
}
