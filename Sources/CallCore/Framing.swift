import Foundation

/// Length-prefixed framing for a byte stream: each blob is sent as a 4-byte big-endian length
/// followed by the blob. Used for both handshake messages and sealed frames.
public enum FramingError: Error, Equatable {
    case frameTooLarge(Int)
}

public enum StreamFraming {
    /// Upper bound for one blob; a keyframe at modest bitrate fits comfortably.
    public static let maxBlobSize = 4 * 1024 * 1024

    public static func encode(_ blob: Data) throws -> Data {
        guard blob.count <= maxBlobSize else { throw FramingError.frameTooLarge(blob.count) }
        var out = Data(capacity: 4 + blob.count)
        out.appendUInt32BE(UInt32(blob.count))
        out.append(blob)
        return out
    }
}

/// Accumulates bytes from a stream and yields complete blobs, however the bytes were split.
public struct StreamDeframer: Sendable {
    private var buffer = Data()
    /// Largest blob accepted. Kept tiny before authentication (handshake messages are under 64
    /// bytes) so an unauthenticated peer can't make us buffer megabytes.
    public var maxBlobSize: Int

    public init(maxBlobSize: Int = StreamFraming.maxBlobSize) {
        self.maxBlobSize = maxBlobSize
    }

    public mutating func append(_ bytes: Data) {
        buffer.append(bytes)
    }

    /// Returns the next complete blob, or nil if more bytes are needed.
    public mutating func next() throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = Int(buffer.readUInt32BE(at: buffer.startIndex))
        guard length <= maxBlobSize else { throw FramingError.frameTooLarge(length) }
        guard buffer.count >= 4 + length else { return nil }
        let start = buffer.startIndex + 4
        let blob = Data(buffer[start..<start + length])
        buffer = Data(buffer[(start + length)...])
        return blob
    }
}

extension Data {
    mutating func appendUInt32BE(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                            UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
    }

    mutating func appendUInt64BE(_ value: UInt64) {
        appendUInt32BE(UInt32(value >> 32))
        appendUInt32BE(UInt32(truncatingIfNeeded: value))
    }

    func readUInt32BE(at index: Index) -> UInt32 {
        (UInt32(self[index]) << 24) | (UInt32(self[index + 1]) << 16)
            | (UInt32(self[index + 2]) << 8) | UInt32(self[index + 3])
    }

    func readUInt64BE(at index: Index) -> UInt64 {
        (UInt64(readUInt32BE(at: index)) << 32) | UInt64(readUInt32BE(at: index + 4))
    }
}
