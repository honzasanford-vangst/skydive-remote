import Foundation
import Testing
@testable import CallCore

@Suite struct LivenessTests {
    @Test func expiresOnlyAfterTimeoutOfSilence() {
        let start = Date(timeIntervalSince1970: 1_000)
        var monitor = LivenessMonitor(timeout: 12, now: start)
        #expect(!monitor.isExpired(at: start.addingTimeInterval(12)))
        #expect(monitor.isExpired(at: start.addingTimeInterval(12.1)))
        monitor.heard(at: start.addingTimeInterval(10))
        #expect(!monitor.isExpired(at: start.addingTimeInterval(20)))
        #expect(monitor.isExpired(at: start.addingTimeInterval(22.5)))
    }

    @Test func anOutOfOrderTimestampDoesNotRewindTheClock() {
        let start = Date(timeIntervalSince1970: 1_000)
        var monitor = LivenessMonitor(timeout: 12, now: start)
        monitor.heard(at: start.addingTimeInterval(10))
        monitor.heard(at: start.addingTimeInterval(5))
        #expect(monitor.lastHeard == start.addingTimeInterval(10))
    }

    @Test func pingIntervalLeavesRoomForMissedPings() {
        // At least three pings fit inside the timeout, so one or two lost pings don't end a call.
        #expect(Liveness.timeout / Liveness.pingInterval >= 3)
    }

    @Test func onlyAPhoneThatMissedAPingCanBeReplaced() {
        let start = Date(timeIntervalSince1970: 1_000)
        let monitor = LivenessMonitor(now: start)
        #expect(monitor.silence(at: start.addingTimeInterval(5)) == 5)
        #expect(Liveness.replaceAfter > Liveness.pingInterval)
        #expect(Liveness.replaceAfter < Liveness.timeout)
    }
}

@Suite struct RevocationTests {
    @Test func aPhoneWithTheOldKeyIsRefusedAfterRevoke() throws {
        let old = PairingKey.generate()
        let new = PairingKey.generate()
        var phone = ClientHandshake(pairing: old)
        var mac = ServerHandshake(pairing: new) // Mac now only knows the new key
        let serverHello = try mac.receive(clientHello: phone.clientHello())
        #expect(throws: HandshakeError.proofMismatch) { try phone.receive(serverHello: serverHello) }
    }

    @Test func aChannelFromBeforeRevokeCannotTalkToANewSession() throws {
        let old = PairingKey.generate()
        var (oldPhone, _) = try handshake(client: old, server: old)
        let new = PairingKey.generate()
        var (_, newMac) = try handshake(client: new, server: new)
        let sealed = try oldPhone.seal(Frame(kind: .status, payload: Data("hi".utf8)))
        #expect(throws: ChannelError.openFailed) { try newMac.open(sealed) }
    }
}
