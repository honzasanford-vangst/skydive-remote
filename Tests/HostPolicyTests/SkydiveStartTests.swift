import HostPolicy
import Testing

@Suite struct SkydiveStartTests {
    typealias Situation = SkydiveStart.Situation
    private let closed = Situation(hasPermission: true, skydivePid: nil, skydiveInFront: false, skydiveListening: false)
    private func open(pid: Int32 = 2, front: Bool = true, listening: Bool = false) -> Situation {
        Situation(hasPermission: true, skydivePid: pid, skydiveInFront: front, skydiveListening: listening)
    }

    /// Runs every 0.25 s from `from` to `to`, stopping when it finishes or gives up, and returns the
    /// actions other than `.wait`.
    private func run(_ start: inout SkydiveStart, _ situation: Situation, from: Double, to: Double) -> [SkydiveStart.Action] {
        var actions: [SkydiveStart.Action] = []
        for now in stride(from: from, through: to, by: 0.25) {
            let action = start.next(situation, now: now)
            if action != .wait { actions.append(action) }
            switch action {
            case .finished, .gaveUp: return actions
            default: break
            }
        }
        return actions
    }

    @Test func missingPermissionNeverQuitsSkydive() {
        var start = SkydiveStart()
        var situation = open()
        situation.hasPermission = false
        #expect(start.next(situation, now: 0) == .gaveUp(SkydiveStart.noPermission))
    }

    @Test func opensSkydiveAndLeavesVoiceAloneIfItStartsOn() {
        var start = SkydiveStart()
        #expect(run(&start, closed, from: 0, to: 2) == [.openSkydive, .openSkydive])
        #expect(start.next(open(), now: 2.25) == .wait)
        #expect(start.next(open(listening: true), now: 3) == .finished(note: nil))
    }

    @Test func pressesVoiceExactlyOnce() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        let actions = run(&start, open(), from: 2.25, to: 8)
        #expect(actions.first == .pressVoice)
        #expect(actions.filter { $0 == .pressVoice }.count == 1)
    }

    @Test func voiceConfirmedAfterThePress() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        #expect(run(&start, open(), from: 2.25, to: 5) == [.pressVoice])
        #expect(start.next(open(listening: true), now: 5.25) == .finished(note: nil))
    }

    @Test func unavailableMenuNeverTriggersAToggle() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        var pending = open()
        pending.skydiveListening = nil
        #expect(run(&start, pending, from: 2.25, to: 13) == [.gaveUp(SkydiveStart.unavailable)])
    }

    @Test func unconfirmedStartReportsFailureWithoutTogglingAgain() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        #expect(run(&start, open(), from: 2.25, to: 13)
                == [.pressVoice, .gaveUp(SkydiveStart.unconfirmed)])
    }

    @Test func openSkydiveIsQuitAndReopened() {
        var start = SkydiveStart()
        #expect(start.next(open(pid: 1, listening: true), now: 0) == .quitSkydive)
        #expect(start.next(open(pid: 1, listening: true), now: 0.25) == .wait)
        #expect(run(&start, closed, from: 0.5, to: 2.5) == [.openSkydive, .openSkydive])
    }

    @Test func refusedQuitKeepsItOpenAndSaysSo() {
        var start = SkydiveStart()
        #expect(run(&start, open(pid: 1, listening: true), from: 0, to: 5.25)
                == [.quitSkydive, .finished(note: SkydiveStart.stayedOpen)])
    }

    /// Do not launch twice if Skydive reopened itself.
    @Test func skydiveReopenedByItselfIsNotToggledAway() {
        var start = SkydiveStart()
        _ = start.next(open(pid: 1), now: 0)
        #expect(!run(&start, open(pid: 2), from: 0.25, to: 8).contains(.openSkydive))
    }

    @Test func directLaunchTimesOutAfterTwoOpens() {
        var start = SkydiveStart()
        #expect(run(&start, closed, from: 0, to: 12) == [.openSkydive, .openSkydive, .gaveUp(SkydiveStart.didNotOpen)])
    }

    @Test func opensImmediatelyAndWaitsForProcess() {
        var start = SkydiveStart()
        #expect(start.next(closed, now: 0) == .openSkydive)
        #expect(start.next(closed, now: 2) == .openSkydive)
        #expect(start.next(closed, now: 9) == .wait)
        #expect(start.next(open(), now: 9.5) == .wait)
        #expect(start.next(open(), now: 12) == .pressVoice)
    }

    @Test func startsVoiceOnceAfterSkydiveGainsFocus() {
        var start = SkydiveStart()
        #expect(start.next(closed, now: 0) == .openSkydive)
        #expect(start.next(open(front: false), now: 1) == .wait)
        #expect(start.next(open(front: false), now: 2) == .openSkydive)
        #expect(start.next(open(front: false), now: 2.25) == .wait)
        #expect(start.next(open(front: false), now: 4.75) == .bringSkydiveForward)
        #expect(start.next(open(front: false), now: 5) == .wait)
        #expect(start.next(open(), now: 5.25) == .pressVoice)
        #expect(start.next(open(listening: true), now: 5.5) == .finished(note: nil))
    }

    @Test func neverPressesVoiceWhileAnotherAppIsInFront() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        #expect(run(&start, open(front: false), from: 2.25, to: 10.25)
                == [.bringSkydiveForward, .gaveUp(SkydiveStart.notInFront)])
    }
}
