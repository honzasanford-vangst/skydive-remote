import Foundation
import Testing
@testable import CallCore

@Suite struct PairingTests {
    @Test func codeRoundTripsAndToleratesFormatting() throws {
        let key = PairingKey.generate()
        #expect(try PairingKey(code: key.code) == key)
        let sloppy = key.code.lowercased().replacingOccurrences(of: "-", with: " ")
        #expect(try PairingKey(code: sloppy) == key)
    }

    @Test func typoIsCaughtByChecksum() throws {
        let key = try PairingKey(bytes: Data(repeating: 0xAB, count: 32))
        var chars = Array(key.code)
        let i = chars.firstIndex { $0 != "-" }!
        chars[i] = chars[i] == "Z" ? "Y" : "Z"
        #expect(throws: (any Error).self) { try PairingKey(code: String(chars)) }
    }
}

/// Runs a full handshake between two in-memory peers.
func handshake(client clientKey: PairingKey, server serverKey: PairingKey) throws -> (SecureChannel, SecureChannel) {
    var client = ClientHandshake(pairing: clientKey)
    var server = ServerHandshake(pairing: serverKey)
    let serverHello = try server.receive(clientHello: client.clientHello())
    let (proof, clientChannel) = try client.receive(serverHello: serverHello)
    let serverChannel = try server.receive(clientProof: proof)
    return (clientChannel, serverChannel)
}

@Suite struct SecureChannelTests {
    @Test func framesFlowBothWaysAfterHandshake() throws {
        let key = PairingKey.generate()
        var (phone, mac) = try handshake(client: key, server: key)

        let up = AudioPacket(sequence: 1, samples: [1, -1, 300]).frame(.audioUp)
        #expect(try mac.open(phone.seal(up)) == up)
        let down = Frame(kind: .status, payload: Data("connected".utf8))
        #expect(try phone.open(mac.seal(down)) == down)
        #expect(try mac.open(phone.seal(Frame(kind: .ping))) == Frame(kind: .ping))
    }

    @Test func wrongPairingKeyFailsBeforeAnyChannelExists() throws {
        var client = ClientHandshake(pairing: .generate())
        var server = ServerHandshake(pairing: .generate())
        let serverHello = try server.receive(clientHello: client.clientHello())
        #expect(throws: HandshakeError.proofMismatch) { try client.receive(serverHello: serverHello) }
    }

    @Test func serverRejectsForgedClientProof() throws {
        let key = PairingKey.generate()
        let client = ClientHandshake(pairing: key)
        var server = ServerHandshake(pairing: key)
        _ = try server.receive(clientHello: client.clientHello())
        #expect(throws: HandshakeError.proofMismatch) { try server.receive(clientProof: Data(count: 32)) }
        // A failed proof leaves nothing pending, so it can't be retried on the same handshake.
        #expect(throws: HandshakeError.wrongState) { try server.receive(clientProof: Data(count: 32)) }
    }

    @Test func rejectsUnknownVersion() throws {
        var server = ServerHandshake(pairing: .generate())
        var hello = Data([99])
        hello.append(Data(count: 32))
        #expect(throws: HandshakeError.unsupportedVersion(99)) { try server.receive(clientHello: hello) }
    }

    @Test func tamperedFrameFails() throws {
        let key = PairingKey.generate()
        var (phone, mac) = try handshake(client: key, server: key)
        var sealed = try phone.seal(Frame(kind: .status, payload: Data("hi".utf8)))
        sealed[sealed.startIndex] ^= 0x01
        #expect(throws: ChannelError.openFailed) { try mac.open(sealed) }
    }

    @Test func replayedAndReorderedFramesFail() throws {
        let key = PairingKey.generate()
        var (phone, mac) = try handshake(client: key, server: key)
        let first = try phone.seal(Frame(kind: .status, payload: Data("1".utf8)))
        let second = try phone.seal(Frame(kind: .status, payload: Data("2".utf8)))

        // Reordered: the second frame can't open where the first is expected.
        var reorderedMac = mac
        #expect(throws: ChannelError.openFailed) { try reorderedMac.open(second) }

        _ = try mac.open(first)
        #expect(throws: ChannelError.openFailed) { try mac.open(first) } // replay
        #expect(try mac.open(second).payload == Data("2".utf8))
    }

    @Test func directionsUseDifferentKeys() throws {
        let key = PairingKey.generate()
        var (phone, _) = try handshake(client: key, server: key)
        var phoneCopy = phone
        // A frame the phone sealed can't be opened by the phone's own receive side (reflection).
        let sealed = try phone.seal(Frame(kind: .bye))
        #expect(throws: ChannelError.openFailed) { try phoneCopy.open(sealed) }
    }

    @Test func eachCallGetsFreshKeys() throws {
        let key = PairingKey.generate()
        var (phoneA, _) = try handshake(client: key, server: key)
        var (_, macB) = try handshake(client: key, server: key)
        let sealed = try phoneA.seal(Frame(kind: .bye))
        #expect(throws: ChannelError.openFailed) { try macB.open(sealed) }
    }
}
