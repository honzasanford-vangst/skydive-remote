import CallCore
import Foundation
import HostPolicy
import Testing

@Test func onlyActiveCapabilityCanResumeBeforeDeadline() {
    var policy = CallRecovery()
    let key = PairingKey.generate()
    #expect(policy.pause(now: 10) == false)
    policy.enable(key)
    #expect(policy.pause(now: 10) == true)
    #expect(policy.pause(now: 15) == true)
    #expect(policy.deadline == 25)
    #expect(policy.resume(.generate(), now: 16, unlocked: true) == false)
    #expect(policy.resume(key, now: 16, unlocked: false) == false)
    #expect(policy.resume(key, now: 25, unlocked: true) == false)
    #expect(policy.expired(now: 26))
}

@Test func reconnectCanBeatDisconnectAndHangupInvalidatesCapability() {
    var policy = CallRecovery()
    let key = PairingKey.generate()
    policy.enable(key)
    #expect(policy.resume(key, now: 1, unlocked: true) == true)
    #expect(policy.pause(now: 2) == true)
    #expect(policy.resume(key, now: 16, unlocked: true) == true)
    #expect(policy.deadline == nil)
    policy = CallRecovery()
    #expect(policy.resume(key, now: 17, unlocked: true) == false)
}

@Test func congestionOverridesPathAndRecoversAfterStablePeriod() {
    var quality = VideoQuality()
    #expect(quality.rate(now: 0, congested: false) == 2_500_000)
    quality.cellular = true
    #expect(quality.rate(now: 1, congested: false) == 1_250_000)
    #expect(quality.rate(now: 2, congested: true) == 650_000)
    #expect(quality.rate(now: 10, congested: true) == 650_000)
    #expect(quality.rate(now: 21, congested: false) == 650_000)
    #expect(quality.rate(now: 22, congested: false) == 1_250_000)
}

@Test func invitationRoundTripAndUntrustedScannerInput() throws {
    let code = PairingKey.generate().code
    let invite = try #require(PairingInvitation(host: "Mac-2.local", port: 47900, code: code))
    let scan = String(decoding: try invite.data, as: UTF8.self)
    #expect(PairingInvitation(scan: scan) == invite)
    for invalid in ["mac.example.com", ".local", "../mac.local", "a.b.local", "bad:123.local"] {
        #expect(PairingInvitation(scan: scan.replacingOccurrences(of: "Mac-2.local", with: invalid)) == nil)
    }
    #expect(PairingInvitation(scan: scan.replacingOccurrences(of: code, with: "invalid")) == nil)
    #expect(PairingInvitation(scan: scan.replacingOccurrences(of: "47900", with: "0")) == nil)
    #expect(PairingInvitation(scan: String(repeating: " ", count: 512) + scan) == nil)
}
