import HostPolicy
import Testing

@Test func waitsUntilUnlockedAndStartsOnce() {
    var gate = DesktopGate(deadline: 120)
    #expect(gate.check(unlocked: false, now: 0) == .wait)
    #expect(!gate.running)
    #expect(gate.check(unlocked: true, now: 119) == .start)
    #expect(gate.check(unlocked: true, now: 121) == .keepRunning)
    #expect(gate.check(unlocked: false, now: 122) == .end)
}

@Test func lateUnlockCannotStartCall() {
    var gate = DesktopGate(deadline: 120)
    #expect(gate.check(unlocked: true, now: 120) == .expire)
    #expect(!gate.running)
}

@Test func unlockedDesktopStartsImmediately() {
    var gate = DesktopGate(deadline: 120)
    #expect(gate.check(unlocked: true, now: 0) == .start)
    #expect(gate.check(unlocked: false, now: 1) == .end)
}
