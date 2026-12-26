import HostPolicy
import Testing

@Suite struct SkydiveStartTests {
    typealias Situation = SkydiveStart.Situation
    private let closed = Situation(hasPermission: true, chatGPTRunning: true, skydivePid: nil, skydiveInFront: false, skydiveListening: false)
    private func open(pid: Int32 = 2, front: Bool = true, listening: Bool = false) -> Situation {
        Situation(hasPermission: true, chatGPTRunning: true, skydivePid: pid, skydiveInFront: front, skydiveListening: listening)
    }

    /// Runs every 0.25 s from `from` to `to`, stopping when it finishes or gives up, and returns the
    /// actions other than `.wait`.
    private func run(_ start: inout SkydiveStart, _ situation: Situation, from: Double, to: Double) -> [SkydiveStart.Action] {
        var actions: [SkydiveStart.Action] = []
        for now in stride(from: from, through: to, by: 0.25) {
            let action = start.next(situation, now: now)
            if action != .wait { actions.append(action) }
            switch action {
            case .finished, .finishedUnconfirmed, .gaveUp: return actions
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
        #expect(run(&start, closed, from: 0, to: 2) == [.pressOpenShortcut])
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

    /// The normal case in a call: press once and finish quietly.
    @Test func unknownVoicePressesOnceAndFinishes() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        #expect(run(&start, open(), from: 2.25, to: 10)
                == [.pressVoice, .finishedUnconfirmed])
    }

    @Test func openSkydiveIsQuitAndReopened() {
        var start = SkydiveStart()
        #expect(start.next(open(pid: 1, listening: true), now: 0) == .quitSkydive)
        #expect(start.next(open(pid: 1, listening: true), now: 0.25) == .wait)
        #expect(run(&start, closed, from: 0.5, to: 2) == [.pressOpenShortcut])
    }

    @Test func refusedQuitKeepsItOpenAndSaysSo() {
        var start = SkydiveStart()
        #expect(run(&start, open(pid: 1, listening: true), from: 0, to: 5.25)
                == [.quitSkydive, .finished(note: SkydiveStart.stayedOpen)])
    }

    /// Pressing the shortcut while Skydive is open would minimise it.
    @Test func skydiveReopenedByItselfIsNotToggledAway() {
        var start = SkydiveStart()
        _ = start.next(open(pid: 1), now: 0)
        #expect(!run(&start, open(pid: 2), from: 0.25, to: 8).contains(.pressOpenShortcut))
    }

    @Test func directLaunchReopensEvenIfChatGPTIsClosed() {
        var start = SkydiveStart(directLaunch: true)
        var nothing = closed
        nothing.chatGPTRunning = false
        #expect(start.next(nothing, now: 0) == .openDirectly)
        #expect(start.next(open(front: false), now: 1.75) == .wait)
        #expect(start.next(open(front: false), now: 2) == .openDirectly)
        #expect(start.next(open(listening: true), now: 2.25) == .finished(note: nil))
    }

    @Test func directLaunchStopsAfterTwoAttempts() {
        var start = SkydiveStart(directLaunch: true)
        let actions = run(&start, closed, from: 0, to: 12)
        #expect(actions.count == 3)
        #expect(actions.prefix(2) == [.openDirectly, .openDirectly])
        guard case .gaveUp = actions.last else { Issue.record("Expected a launch timeout"); return }
    }

    @Test func shortcutThatOpensNothingGivesUp() {
        var start = SkydiveStart()
        #expect(run(&start, closed, from: 0, to: 12) == [.pressOpenShortcut, .gaveUp(SkydiveStart.didNotOpen)])
    }

    @Test func opensChatGPTFirstAndRetriesTheShortcutOnce() {
        var start = SkydiveStart()
        var nothing = closed
        nothing.chatGPTRunning = false
        #expect(run(&start, nothing, from: 0, to: 2) == [.openChatGPT])
        #expect(run(&start, closed, from: 2.25, to: 17)
                == [.pressOpenShortcut, .pressOpenShortcut, .gaveUp(SkydiveStart.didNotOpen)])
    }

    @Test func chatGPTThatNeverOpensGivesUp() {
        var start = SkydiveStart()
        var nothing = closed
        nothing.chatGPTRunning = false
        #expect(run(&start, nothing, from: 0, to: 20) == [.openChatGPT, .gaveUp(SkydiveStart.chatGPTDidNotOpen)])
    }

    @Test func neverPressesVoiceWhileAnotherAppIsInFront() {
        var start = SkydiveStart()
        _ = run(&start, closed, from: 0, to: 2)
        #expect(run(&start, open(front: false), from: 2.25, to: 10.25)
                == [.bringSkydiveForward, .gaveUp(SkydiveStart.notInFront)])
    }
}
