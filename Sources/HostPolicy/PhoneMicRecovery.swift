/// What to do when macOS reconfigures audio under the Phone Mic playback engine.
///
/// Selecting Phone Mic as the Mac's input changes the engine's configuration. AVAudioEngine stops
/// itself when that happens and leaves restarting to the app.
///
/// Rules:
/// - Only act while playback is wanted (a call or a test tone) and the engine has stopped.
/// - Restart only into the Phone Mic device, and only after confirming the output unit points at
///   it. If Phone Mic is gone or the unit can't be pointed back at it, stop and report: the phone's
///   voice must never fall back to the speakers.
/// - Give up after a few restarts in one call, so a flapping device can't loop.
public enum PhoneMicRecovery {
    public static let maxRestartsPerCall = 5

    public enum Action: Equatable, Sendable {
        case nothing
        case restart(device: UInt32)
        case stop(reason: String)
    }

    public static let deviceGone =
        "Phone Mic playback stopped: the Phone Mic device is no longer available."
    public static let tooManyRestarts =
        "Phone Mic playback stopped: macOS kept stopping it, so it wasn't restarted again."

    public static func decide(wanted: Bool, engineRunning: Bool, phoneMicDevice: UInt32?,
                              restartsSoFar: Int) -> Action {
        guard wanted, !engineRunning else { return .nothing }
        guard let device = phoneMicDevice else { return .stop(reason: deviceGone) }
        guard restartsSoFar < maxRestartsPerCall else { return .stop(reason: tooManyRestarts) }
        return .restart(device: device)
    }

    /// True only if the output unit's current device is exactly Phone Mic.
    public static func isSafeToPlay(currentDevice: UInt32?, phoneMicDevice: UInt32) -> Bool {
        currentDevice == phoneMicDevice
    }

    // MARK: Confirming a restart

    /// A restart can report success while Core Audio never pulls audio again. So a restart only counts
    /// once the engine is running and pulls have increased.
    public static let restartCheckDelay = 0.5
    /// After an unconfirmed restart, at most this many more attempts with a fresh engine.
    public static let maxUnconfirmedRetries = 1

    public static let notResumed =
        "Phone Mic playback stopped: a restart didn't resume audio."

    public enum RestartCheck: Equatable, Sendable {
        case resumed
        case retry
        case giveUp(reason: String)
    }

    public static func restartResumed(engineRunning: Bool, pullsBefore: Int, pullsAfter: Int) -> Bool {
        engineRunning && pullsAfter > pullsBefore
    }

    public static func afterRestart(resumed: Bool, retriesSoFar: Int) -> RestartCheck {
        if resumed { return .resumed }
        return retriesSoFar < maxUnconfirmedRetries ? .retry : .giveUp(reason: notResumed)
    }
}
