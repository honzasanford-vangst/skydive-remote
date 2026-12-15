import Network
import Testing
@testable import HostPolicy

@Suite struct PhoneMicRecoveryTests {
    @Test func restartsIntoPhoneMicWhenMacOSStopsPlaybackMidCall() {
        // Input switched to Phone Mic, engine stopped, Phone Mic still present.
        #expect(PhoneMicRecovery.decide(wanted: true, engineRunning: false, phoneMicDevice: 77, restartsSoFar: 0)
                == .restart(device: 77))
    }

    @Test func doesNothingWhileRunningOrWhenNotWanted() {
        #expect(PhoneMicRecovery.decide(wanted: true, engineRunning: true, phoneMicDevice: 77, restartsSoFar: 0)
                == .nothing)
        #expect(PhoneMicRecovery.decide(wanted: false, engineRunning: false, phoneMicDevice: 77, restartsSoFar: 0)
                == .nothing)
    }

    @Test func stopsAndReportsIfPhoneMicIsGone() {
        #expect(PhoneMicRecovery.decide(wanted: true, engineRunning: false, phoneMicDevice: nil, restartsSoFar: 0)
                == .stop(reason: PhoneMicRecovery.deviceGone))
    }

    @Test func givesUpAfterTheRestartLimit() {
        let limit = PhoneMicRecovery.maxRestartsPerCall
        #expect(PhoneMicRecovery.decide(wanted: true, engineRunning: false, phoneMicDevice: 77, restartsSoFar: limit - 1)
                == .restart(device: 77))
        #expect(PhoneMicRecovery.decide(wanted: true, engineRunning: false, phoneMicDevice: 77, restartsSoFar: limit)
                == .stop(reason: PhoneMicRecovery.tooManyRestarts))
    }

    @Test func neverPlaysUnlessTheOutputIsExactlyPhoneMic() {
        #expect(PhoneMicRecovery.isSafeToPlay(currentDevice: 77, phoneMicDevice: 77))
        #expect(!PhoneMicRecovery.isSafeToPlay(currentDevice: 83, phoneMicDevice: 77)) // e.g. the speakers
        #expect(!PhoneMicRecovery.isSafeToPlay(currentDevice: nil, phoneMicDevice: 77))
    }
}

@Suite struct NetworkErrorSummaryTests {
    @Test func categoriesAndCodesOnly() {
        #expect(NetworkErrorSummary.summary(.posix(.ECONNRESET)) == "posix \(POSIXErrorCode.ECONNRESET.rawValue)")
        #expect(NetworkErrorSummary.summary(.dns(-65_554)) == "dns -65554")
        #expect(NetworkErrorSummary.summary(.tls(-9_806)) == "tls -9806")
    }
}

@Suite struct RestartConfirmationTests {
    @Test func aRestartCountsOnlyIfRunningAndPullsRose() {
        #expect(PhoneMicRecovery.restartResumed(engineRunning: true, pullsBefore: 93, pullsAfter: 140))
        // The restart "succeeded", but Core Audio never pulled again.
        #expect(!PhoneMicRecovery.restartResumed(engineRunning: true, pullsBefore: 93, pullsAfter: 93))
        #expect(!PhoneMicRecovery.restartResumed(engineRunning: false, pullsBefore: 93, pullsAfter: 140))
    }

    @Test func oneMoreFreshAttemptThenGiveUp() {
        #expect(PhoneMicRecovery.afterRestart(resumed: true, retriesSoFar: 0) == .resumed)
        #expect(PhoneMicRecovery.afterRestart(resumed: false, retriesSoFar: 0) == .retry)
        #expect(PhoneMicRecovery.afterRestart(resumed: false, retriesSoFar: PhoneMicRecovery.maxUnconfirmedRetries)
                == .giveUp(reason: PhoneMicRecovery.notResumed))
        #expect(PhoneMicRecovery.afterRestart(resumed: true, retriesSoFar: 5) == .resumed)
    }
}

@Suite struct OutputOnlyTests {
    @Test func offOnlyWhenReadBackSaysOff() {
        #expect(OutputOnly.Report(setStatus: 0, readStatus: 0, inputEnabled: 0).inputIsOff)
        #expect(!OutputOnly.Report(setStatus: 0, readStatus: 0, inputEnabled: 1).inputIsOff)
        #expect(!OutputOnly.Report(setStatus: 0, readStatus: -10879, inputEnabled: nil).inputIsOff)
    }

    @Test func summariesAreFixedTextWithCodes() {
        #expect(OutputOnly.Report(setStatus: 0, readStatus: 0, inputEnabled: 0).summary == "input side off")
        #expect(OutputOnly.Report(setStatus: -10875, readStatus: 0, inputEnabled: 0).summary
                == "input side off (switching it off returned osstatus -10875)")
        #expect(OutputOnly.Report(setStatus: -10875, readStatus: 0, inputEnabled: 1).summary
                == "input side still on (switch-off osstatus -10875)")
        #expect(OutputOnly.Report(setStatus: 0, readStatus: -10879, inputEnabled: nil).summary
                == "input side unknown (read-back osstatus -10879, switch-off osstatus 0)")
    }
}
