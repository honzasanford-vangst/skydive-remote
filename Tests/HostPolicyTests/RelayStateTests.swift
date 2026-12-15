import Testing
@testable import HostPolicy

@Suite struct RelayStateTests {
    @Test func backoffDoublesUpToAMinute() {
        #expect(RelayBackoff.delay(afterFailures: 0) == 1)
        #expect(RelayBackoff.delay(afterFailures: 1) == 1)
        #expect(RelayBackoff.delay(afterFailures: 2) == 2)
        #expect(RelayBackoff.delay(afterFailures: 3) == 4)
        #expect(RelayBackoff.delay(afterFailures: 7) == 60)
        #expect(RelayBackoff.delay(afterFailures: 1000) == 60)
    }

    @Test func menuTextNeverShowsAddressesOrTokens() {
        #expect(RelayStatus.waiting.menuText == "Away calls: ready (waiting on the relay)")
        #expect(RelayStatus.retrying(problem: "network posix 61", inSeconds: 4).menuText
                == "Away calls: network posix 61; retrying in 4 s")
        #expect(RelayStatus.off.menuText == "Away calls: off")
    }
}
