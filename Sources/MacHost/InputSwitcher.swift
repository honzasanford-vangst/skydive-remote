import CoreAudio
import Foundation
import HostPolicy

/// Makes Phone Mic the Mac's input during a call and puts the previous input back afterwards.
/// InputSwitching decides; this reads and sets the system input. Call everything on CallServer's
/// queue. Messages never name a device: names are personal, and identifiers can hold a Bluetooth
/// address.
struct InputSwitcher {
    enum Outcome: Equatable {
        case unchanged
        case changed
        /// Safe to show in the menu, the log and on the phone.
        case failed(String)
    }

    private static let savedKey = "inputBeforeCall"
    private static let enabledKey = "switchInputDuringCalls"

    /// The menu setting, on by default.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Saved before switching and removed only once the restore is settled, so a crash or a failed
    /// restore can still be put right at the next call end or launch.
    private var saved: String? {
        get { UserDefaults.standard.string(forKey: Self.savedKey) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: Self.savedKey) }
    }

    /// True while the earlier input still has to be put back.
    var needsRestore: Bool { saved != nil }

    func callStarted() -> Outcome {
        guard Self.isEnabled else { return .unchanged }
        guard let device = AudioDevices.find(named: PhoneMicOutput.deviceName),
              let phoneMic = AudioDevices.uid(of: device)
        else { return .failed("Couldn't switch the Mac's input: Phone Mic wasn't found.") }

        switch InputSwitching.beforeCall(current: AudioDevices.defaultInput().flatMap(AudioDevices.uid), phoneMic: phoneMic) {
        case .alreadySelected:
            return .unchanged
        case .switchInput(let remember):
            saved = remember
            let status = AudioDevices.setDefaultInput(device)
            guard status == noErr else {
                return .failed("Couldn't switch the Mac's input to Phone Mic (code \(status)). Select it in Sound settings.")
            }
            return .changed
        }
    }

    /// After a call, when the setting is turned off during one, and at launch (after a crash).
    func restore() -> Outcome {
        guard let remembered = saved else { return .unchanged }
        guard let currentDevice = AudioDevices.defaultInput(), let current = AudioDevices.uid(of: currentDevice) else {
            return .failed("Couldn't read the Mac's input to restore it. Check it in Sound settings.")
        }
        let phoneMic = AudioDevices.find(named: PhoneMicOutput.deviceName).flatMap(AudioDevices.uid)
        // Keyed by identifier; only devices that can be an input.
        var inputs: [String: AudioDeviceID] = [:]
        for id in AudioDevices.inputs() { if let uid = AudioDevices.uid(of: id) { inputs[uid] = id } }
        let builtIn = inputs.first { AudioDevices.isBuiltIn($0.value) }?.key

        switch InputSwitching.afterCall(current: current, phoneMic: phoneMic, remembered: remembered,
                                        available: Set(inputs.keys), builtIn: builtIn) {
        case .leaveAlone:
            saved = nil
            return .unchanged
        case .select(let uid):
            guard let device = inputs[uid] else {
                return .failed("Couldn't restore the Mac's input. Choose a microphone in Sound settings.")
            }
            let status = AudioDevices.setDefaultInput(device)
            guard status == noErr else {
                return .failed("Couldn't restore the Mac's input (code \(status)). Choose a microphone in Sound settings.")
            }
            saved = nil
            return .changed
        case .noMicrophone:
            return .failed("The Mac's input is still Phone Mic: your earlier microphone isn't connected.")
        }
    }
}
