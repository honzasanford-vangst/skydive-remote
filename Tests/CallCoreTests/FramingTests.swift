import Foundation
import Testing
@testable import CallCore

@Suite struct FramingTests {
    @Test func roundTripsAcrossArbitrarySplits() throws {
        let blobs = [Data("hello".utf8), Data(), Data(repeating: 7, count: 10_000)]
        var stream = Data()
        for blob in blobs { stream.append(try StreamFraming.encode(blob)) }

        var deframer = StreamDeframer()
        var received: [Data] = []
        var index = stream.startIndex
        var chunk = 1
        while index < stream.endIndex {
            let end = min(index + chunk, stream.endIndex)
            deframer.append(Data(stream[index..<end]))
            while let blob = try deframer.next() { received.append(blob) }
            index = end
            chunk = chunk % 7 + 1
        }
        #expect(received == blobs)
    }

    @Test func rejectsOversizeOnEncode() {
        let big = Data(count: StreamFraming.maxBlobSize + 1)
        #expect(throws: FramingError.frameTooLarge(big.count)) { try StreamFraming.encode(big) }
    }

    @Test func preAuthLimitRejectsLargeBlobFromHeaderAlone() {
        var deframer = StreamDeframer(maxBlobSize: HandshakeLimits.maxHandshakeBlob)
        var header = Data()
        header.appendUInt32BE(1000)
        deframer.append(header) // only 4 bytes: rejected before any payload is buffered
        #expect(throws: FramingError.frameTooLarge(1000)) { try deframer.next() }
    }

    @Test func handshakeMessagesFitThePreAuthLimit() throws {
        let key = PairingKey.generate()
        var client = ClientHandshake(pairing: key)
        var server = ServerHandshake(pairing: key)
        let hello = client.clientHello()
        let serverHello = try server.receive(clientHello: hello)
        let (proof, _) = try client.receive(serverHello: serverHello)
        for blob in [hello, serverHello, proof] {
            #expect(blob.count <= HandshakeLimits.maxHandshakeBlob)
        }
    }

    @Test func rejectsOversizeLengthPrefixOnDecode() {
        var deframer = StreamDeframer()
        var header = Data()
        header.appendUInt32BE(UInt32(StreamFraming.maxBlobSize + 1))
        deframer.append(header)
        #expect(throws: FramingError.frameTooLarge(StreamFraming.maxBlobSize + 1)) { try deframer.next() }
    }
}

@Suite struct MessageTests {
    @Test func videoPacketRoundTrips() throws {
        let packet = VideoPacket(isKeyframe: true, presentationMicros: 123_456_789,
                                 parameterSets: [Data([0x67, 1, 2]), Data([0x68, 3])],
                                 avccData: Data([0, 0, 0, 2, 0x65, 9]))
        #expect(try VideoPacket(frame: packet.frame) == packet)
        let delta = VideoPacket(isKeyframe: false, presentationMicros: 5, parameterSets: [], avccData: Data([1]))
        #expect(try VideoPacket(frame: delta.frame) == delta)
    }

    @Test func truncatedVideoIsRejected() {
        #expect(throws: MessageError.truncated) {
            try VideoPacket(frame: Frame(kind: .video, payload: Data([1, 0, 0])))
        }
    }

    @Test func unknownKindIsRejected() {
        #expect(throws: MessageError.unknownKind(0xEE)) { try Frame.parse(Data([0xEE])) }
    }
}
