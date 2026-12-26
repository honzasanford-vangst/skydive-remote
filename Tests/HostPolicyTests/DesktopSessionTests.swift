import HostPolicy
import Testing

@Test func lockedMacExplainsHowToRetry() {
    #expect(DesktopSession.callRefusal(onConsole: 1, locked: 1)
            == "Your Mac is locked. Unlock it and call again.")
}

@Test func unlockedConsoleAcceptsCalls() {
    #expect(DesktopSession.callRefusal(onConsole: true, locked: false) == nil)
    #expect(DesktopSession.callRefusal(onConsole: 1, locked: nil) == nil)
}

@Test func unavailableDesktopIsNotReportedAsUnlocked() {
    #expect(DesktopSession.callRefusal(onConsole: false, locked: false) != nil)
    #expect(DesktopSession.callRefusal(onConsole: nil, locked: nil) != nil)
    #expect(DesktopSession.callRefusal(onConsole: true, locked: "unknown") != nil)
}
