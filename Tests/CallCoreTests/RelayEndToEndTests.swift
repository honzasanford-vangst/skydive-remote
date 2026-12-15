import Foundation
import Network
import Testing
@testable import CallCore

/// Runs only when RELAY_TEST_URL and RELAY_TEST_TOKEN point at a relay started for the test,
/// e.g. on 127.0.0.1. Checks the Swift WebSocket links and the Node relay agree end to end.
@Suite struct RelayEndToEndTests {
    static let url = ProcessInfo.processInfo.environment["RELAY_TEST_URL"]
    static let token = ProcessInfo.processInfo.environment["RELAY_TEST_TOKEN"]

    /// Collects reads from a link on its queue and hands them out in order.
    final class Reader: @unchecked Sendable {
        let link: CallLink
        let queue: DispatchQueue
        private var reads: [CallLink.Read] = []
        private var waiter: CheckedContinuation<CallLink.Read, Error>?
        private var settled = false

        init(_ link: CallLink, queue: DispatchQueue) { self.link = link; self.queue = queue }

        func ready() async throws {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                link.connection.stateUpdateHandler = { state in
                    guard !self.settled else { return }
                    switch state {
                    case .ready: self.settled = true; done.resume(); self.pump()
                    case .failed(let error), .waiting(let error): self.settled = true; done.resume(throwing: error)
                    default: break
                    }
                }
                link.start(queue: queue)
            }
        }

        private func pump() {
            link.receive { read in
                if let waiter = self.waiter { self.waiter = nil; waiter.resume(returning: read) } else { self.reads.append(read) }
                if !read.isClosed { self.pump() }
            }
        }

        func next() async throws -> CallLink.Read {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if !self.reads.isEmpty { continuation.resume(returning: self.reads.removeFirst()) }
                    else { self.waiter = continuation }
                }
            }
        }

        func send(_ bytes: Data) { link.send(bytes) { _ in } }

        /// Reads binary messages until one complete framed blob is available.
        func nextBlob(_ deframer: inout StreamDeframer) async throws -> Data {
            while true {
                if let blob = try deframer.next() { return blob }
                let read = try await next()
                if read.isClosed { throw HandshakeError.malformed }
                if let bytes = read.bytes { deframer.append(bytes) }
            }
        }
    }

    @Test(.enabled(if: url != nil && token != nil))
    func macAndPhoneHandshakeThroughTheRelay() async throws {
        let config = try RelayConfig(address: Self.url!, token: Self.token!)
        let key = PairingKey.generate()
        let meeting = Relay.meetingID(for: key)

        let mac = Reader(.relay(config, role: .mac, meetingID: meeting), queue: DispatchQueue(label: "mac"))
        try await mac.ready()
        try await Task.sleep(for: .milliseconds(100))
        let phone = Reader(.relay(config, role: .phone, meetingID: meeting), queue: DispatchQueue(label: "phone"))
        try await phone.ready()

        let joined = try await mac.next()
        #expect(joined.text == Relay.joinedMessage)

        var client = ClientHandshake(pairing: key)
        var server = ServerHandshake(pairing: key)
        var macDeframer = StreamDeframer()
        var phoneDeframer = StreamDeframer()

        phone.send(try StreamFraming.encode(client.clientHello()))
        let hello = try await mac.nextBlob(&macDeframer)
        mac.send(try StreamFraming.encode(try server.receive(clientHello: hello)))
        let serverHello = try await phone.nextBlob(&phoneDeframer)
        let (proof, phoneChannelStart) = try client.receive(serverHello: serverHello)
        var phoneChannel = phoneChannelStart
        phone.send(try StreamFraming.encode(proof))
        var macChannel = try server.receive(clientProof: try await mac.nextBlob(&macDeframer))

        let frame = Frame(kind: .status, payload: Data("hello through the relay".utf8))
        phone.send(try StreamFraming.encode(try phoneChannel.seal(frame)))
        #expect(try macChannel.open(try await mac.nextBlob(&macDeframer)) == frame)

        let big = Frame(kind: .video, payload: Data(repeating: 7, count: 300_000))
        mac.send(try StreamFraming.encode(try macChannel.seal(big)))
        #expect(try phoneChannel.open(try await phone.nextBlob(&phoneDeframer)) == big)

        phone.link.finish(queue: phone.queue)
        var closed = false
        for _ in 0..<5 where !closed { closed = try await mac.next().isClosed }
        #expect(closed)
        mac.link.cancel()
    }
}
