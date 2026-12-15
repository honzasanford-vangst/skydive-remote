import CryptoKit
import Foundation

/// The 256-bit secret shared by the Mac and one paired phone. Created on the Mac, shown once as a
/// code, entered (or pasted) on the phone, then kept in each device's Keychain.
public struct PairingKey: Equatable, Sendable {
    public let bytes: Data

    public init(bytes: Data) throws {
        guard bytes.count == 32 else { throw PairingError.wrongLength(bytes.count) }
        self.bytes = bytes
    }

    public static func generate() -> PairingKey {
        let key = SymmetricKey(size: .bits256)
        // Force-try is safe: a 256-bit key is always 32 bytes.
        return try! PairingKey(bytes: key.withUnsafeBytes { Data($0) })
    }

    var symmetricKey: SymmetricKey { SymmetricKey(data: bytes) }

    // MARK: Human-readable code

    /// Crockford base32 (no I, L, O, U), grouped in fours, with a 2-character checksum at the end.
    public var code: String {
        let body = Base32.encode(bytes)
        let check = Base32.encode(Data(SHA256.hash(data: bytes).prefix(2))).prefix(2)
        let all = body + check
        return stride(from: 0, to: all.count, by: 4).map { offset in
            let start = all.index(all.startIndex, offsetBy: offset)
            let end = all.index(start, offsetBy: min(4, all.count - offset))
            return String(all[start..<end])
        }.joined(separator: "-")
    }

    public init(code: String) throws {
        let cleaned = Base32.normalize(code)
        guard cleaned.count == 54 else { throw PairingError.badCode }
        let body = String(cleaned.prefix(52))
        let check = String(cleaned.suffix(2))
        guard let decoded = Base32.decode(body), decoded.count == 32 else { throw PairingError.badCode }
        let expected = Base32.encode(Data(SHA256.hash(data: decoded).prefix(2))).prefix(2)
        guard check == expected else { throw PairingError.checksumMismatch }
        try self.init(bytes: decoded)
    }
}

public enum PairingError: Error, Equatable {
    case wrongLength(Int)
    case badCode
    case checksumMismatch
}

enum Base32 {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func encode(_ data: Data) -> String {
        var out = ""
        var buffer = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }

    static func decode(_ text: String) -> Data? {
        var out = Data()
        var buffer = 0, bits = 0
        for char in text {
            guard let value = alphabet.firstIndex(of: char) else { return nil }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                out.append(UInt8((buffer >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return out
    }

    /// Upper-cases, drops separators and maps look-alikes (O→0, I/L→1) as Crockford allows.
    static func normalize(_ text: String) -> String {
        String(text.uppercased().compactMap { char -> Character? in
            switch char {
            case "-", " ", "\n", "\t": return nil
            case "O": return "0"
            case "I", "L": return "1"
            default: return char
            }
        })
    }
}
