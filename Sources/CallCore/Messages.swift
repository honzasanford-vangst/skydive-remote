import Foundation

/// What a decrypted frame carries.
public enum MessageKind: UInt8, Sendable, CaseIterable {
    case video = 0x10        // Mac → phone: H.264 access unit
    case audioDown = 0x11    // Mac → phone: system audio (Skydive's voice)
    case audioUp = 0x12      // phone → Mac: phone microphone
    case status = 0x21       // either way: short UTF-8 status text
    case ping = 0x22         // either way: liveness, sent every few seconds
    case bye = 0x2F          // either way: hang up
}

/// Liveness: each side sends a ping this often and hangs up if it hears nothing for the timeout.
public enum Liveness {
    public static let pingInterval: TimeInterval = 3
    public static let timeout: TimeInterval = 12
    /// A phone silent this long has probably dropped, so a new call may replace it.
    public static let replaceAfter: TimeInterval = 4
}

/// Size limits that apply before and after authentication.
public enum HandshakeLimits {
    public static let maxHandshakeBlob = 64
    public static let handshakeTimeout: TimeInterval = 10
}

public struct Frame: Equatable, Sendable {
    public let kind: MessageKind
    public let payload: Data

    public init(kind: MessageKind, payload: Data = Data()) {
        self.kind = kind
        self.payload = payload
    }

    public func serialized() -> Data {
        var out = Data([kind.rawValue])
        out.append(payload)
        return out
    }

    public static func parse(_ bytes: Data) throws -> Frame {
        guard let first = bytes.first else { throw MessageError.empty }
        guard let kind = MessageKind(rawValue: first) else { throw MessageError.unknownKind(first) }
        return Frame(kind: kind, payload: Data(bytes.dropFirst()))
    }
}

public enum MessageError: Error, Equatable {
    case empty
    case unknownKind(UInt8)
    case truncated
}

/// One H.264 access unit in AVCC form (length-prefixed NAL units).
/// Keyframes carry the SPS and PPS so the phone can (re)build its decoder at any keyframe.
public struct VideoPacket: Equatable, Sendable {
    public var isKeyframe: Bool
    public var presentationMicros: UInt64
    public var parameterSets: [Data]
    public var avccData: Data

    public init(isKeyframe: Bool, presentationMicros: UInt64, parameterSets: [Data], avccData: Data) {
        self.isKeyframe = isKeyframe
        self.presentationMicros = presentationMicros
        self.parameterSets = parameterSets
        self.avccData = avccData
    }

    // Layout: flags(1) · micros(8) · setCount(1) · [len(4) · set]* · avcc
    public var frame: Frame {
        var out = Data([isKeyframe ? 1 : 0])
        out.appendUInt64BE(presentationMicros)
        out.append(UInt8(parameterSets.count))
        for set in parameterSets {
            out.appendUInt32BE(UInt32(set.count))
            out.append(set)
        }
        out.append(avccData)
        return Frame(kind: .video, payload: out)
    }

    public init(frame: Frame) throws {
        let p = frame.payload
        guard frame.kind == .video, p.count >= 10 else { throw MessageError.truncated }
        var i = p.startIndex
        isKeyframe = p[i] == 1
        i += 1
        presentationMicros = p.readUInt64BE(at: i)
        i += 8
        let setCount = Int(p[i])
        i += 1
        var sets: [Data] = []
        for _ in 0..<setCount {
            guard p.endIndex - i >= 4 else { throw MessageError.truncated }
            let length = Int(p.readUInt32BE(at: i))
            i += 4
            guard p.endIndex - i >= length else { throw MessageError.truncated }
            sets.append(Data(p[i..<i + length]))
            i += length
        }
        parameterSets = sets
        avccData = Data(p[i...])
    }
}

/// Sent over the authenticated status channel. Older phones display these verbatim.
public enum DesktopStatus {
    public static let locked = "Mac locked. Unlock in Sill within two minutes."
    public static let ready = "Mac unlocked. Starting call."
    public static let expired = "Call ended. The Mac stayed locked for two minutes."
    public static let relocked = "Call ended because the Mac locked."
    public static let timeout: TimeInterval = 120
}
