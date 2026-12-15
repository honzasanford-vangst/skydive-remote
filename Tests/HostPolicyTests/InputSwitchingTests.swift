import HostPolicy
import Testing

@Suite struct InputSwitchingTests {
    private let phoneMic = "phone-mic"
    private let inputs: Set<String> = ["phone-mic", "built-in", "headset"]

    private func after(current: String?, phoneMic: String? = "phone-mic", remembered: String?,
                       available: Set<String>? = nil, builtIn: String? = "built-in") -> InputSwitching.AfterCall {
        InputSwitching.afterCall(current: current, phoneMic: phoneMic, remembered: remembered,
                                 available: available ?? inputs, builtIn: builtIn)
    }

    @Test func callSwitchesAndRemembersTheCurrentInput() {
        #expect(InputSwitching.beforeCall(current: "headset", phoneMic: phoneMic) == .switchInput(remember: "headset"))
    }

    @Test func alreadyOnPhoneMicChangesNothing() {
        #expect(InputSwitching.beforeCall(current: phoneMic, phoneMic: phoneMic) == .alreadySelected)
        #expect(after(current: phoneMic, remembered: nil) == .leaveAlone)
    }

    @Test func endRestoresTheRememberedInput() {
        #expect(after(current: phoneMic, remembered: "headset") == .select("headset"))
    }

    @Test func choiceMadeDuringTheCallWins() {
        #expect(after(current: "built-in", remembered: "headset") == .leaveAlone)
    }

    @Test func missingRememberedInputFallsBackToBuiltIn() {
        #expect(after(current: phoneMic, remembered: "headset", available: [phoneMic, "built-in"]) == .select("built-in"))
    }

    @Test func noMicrophoneLeftIsReported() {
        #expect(after(current: phoneMic, remembered: "headset", available: [phoneMic], builtIn: nil) == .noMicrophone)
    }

    @Test func phoneMicUninstalledLeavesTheInputAlone() {
        #expect(after(current: "built-in", phoneMic: nil, remembered: "headset") == .leaveAlone)
    }

    /// A failed restore leaves Phone Mic selected with the original still saved. The next call must
    /// not replace it, and its end must restore the original.
    @Test func leftoverSavedInputSurvivesTheNextCall() {
        #expect(InputSwitching.beforeCall(current: phoneMic, phoneMic: phoneMic) == .alreadySelected)
        #expect(after(current: phoneMic, remembered: "headset") == .select("headset"))
    }
}
