import Foundation
import Testing
@testable import CallCore

@Suite struct AudioTests {
    @Test func packetRoundTripsIncludingExtremes() throws {
        let packet = AudioPacket(sequence: 0xDEADBEEF, samples: [.min, -1, 0, 1, .max])
        #expect(try AudioPacket(frame: packet.frame(.audioDown)) == packet)
    }

    @Test func oddPayloadIsRejected() {
        #expect(throws: MessageError.truncated) {
            try AudioPacket(frame: Frame(kind: .audioUp, payload: Data([0, 0, 0, 1, 5])))
        }
    }

    @Test func packetizerEmitsFixedSizeSequencedPackets() {
        var packetizer = AudioPacketizer()
        #expect(packetizer.push([Int16](repeating: 1, count: 300)).isEmpty)
        let packets = packetizer.push([Int16](repeating: 2, count: 700))
        #expect(packets.map(\.sequence) == [0, 1])
        #expect(packets.allSatisfy { $0.samples.count == CallAudio.samplesPerPacket })
        #expect(packets[0].samples.first == 1 && packets[0].samples.last == 2)
    }

    private func packet(_ seq: UInt32) -> AudioPacket {
        AudioPacket(sequence: seq, samples: [Int16](repeating: Int16(seq), count: CallAudio.samplesPerPacket))
    }

    @Test func jitterBufferWaitsThenPlaysInOrder() {
        var buffer = JitterBuffer(targetDepth: 3)
        buffer.insert(packet(11))
        buffer.insert(packet(10))
        #expect(buffer.pop().allSatisfy { $0 == 0 }) // still buffering
        buffer.insert(packet(12))
        #expect(buffer.pop().first == 10)
        #expect(buffer.pop().first == 11)
        #expect(buffer.pop().first == 12)
    }

    @Test func jitterBufferFillsGapsWithSilenceAndDropsLatePackets() {
        var buffer = JitterBuffer(targetDepth: 2)
        buffer.insert(packet(0))
        buffer.insert(packet(2))
        #expect(buffer.pop().first == 0)
        #expect(buffer.pop().allSatisfy { $0 == 0 }) // 1 missing
        buffer.insert(packet(1))                      // too late now
        #expect(buffer.pop().first == 2)
        #expect(buffer.depth == 0)
    }

    @Test func jitterBufferSkipsAheadWhenFarBehind() {
        var buffer = JitterBuffer(targetDepth: 3, maxDepth: 10)
        for seq in UInt32(0)..<20 { buffer.insert(packet(seq)) }
        #expect(buffer.depth <= 10)
        // Plays from close to live (the last few packets), not from the start of the backlog.
        #expect((buffer.pop().first ?? 0) >= 16)
    }

    @Test func jitterBufferRebuffersAfterUnderrunAtNewPackets() {
        var buffer = JitterBuffer(targetDepth: 2)
        buffer.insert(packet(0)); buffer.insert(packet(1))
        _ = buffer.pop(); _ = buffer.pop()
        _ = buffer.pop() // underrun
        buffer.insert(packet(50)); buffer.insert(packet(51))
        #expect(buffer.pop().first == 50)
    }
}
