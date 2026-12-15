import AVFoundation
import CallCore
import CoreAudio
import Foundation
import HostPolicy
import os

/// Plays the phone's microphone into the "Phone Mic" loopback device. Skydive hears it while
/// Phone Mic is the Mac's input (see InputSwitcher). If the device isn't installed, nothing plays:
/// we never fall back to the speakers.
///
/// Diagnostics: a test tone can be played through the same node, and counters record how many
/// phone packets arrived (and how many had sound) and how often Core Audio pulled audio. No audio
/// is stored or logged.
final class PhoneMicOutput {
    static let deviceName = "Phone Mic"

    /// A new engine is built for every start and restart: once macOS has stopped an engine, starting
    /// it again can fail or never pull audio. Touched only on the owner's queue.
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var configObserver: NSObjectProtocol?
    private let jitter = OSAllocatedUnfairLock(initialState: JitterState())
    private(set) var isRunning = false
    /// Set when macOS reconfigured audio under the engine (e.g. the input device changed).
    private let configChanges = OSAllocatedUnfairLock(initialState: 0)
    /// Called (on any thread) after macOS reconfigures audio; the owner then calls
    /// `recoverIfStopped()` on its own queue. AVAudioEngine stops itself on such a change.
    var onConfigurationChange: (() -> Void)?
    private(set) var restarts = 0
    /// Restarts that didn't resume audio and were retried; see PhoneMicRecovery.afterRestart.
    var unconfirmedRetries = 0
    /// Whether the last engine's output unit had its input side off (see HostPolicy.OutputOnly).
    private(set) var outputOnly: OutputOnly.Report?

    enum Recovery: Equatable {
        case notNeeded
        case restarted
        case stopped(String)
    }

    struct JitterState {
        var buffer = JitterBuffer()
        var leftover: [Int16] = []
        /// Test-tone samples still to play; while any remain they replace the phone's audio.
        var tone: [Int16] = []
        var stats = AudioFlowStats()
    }

    struct Snapshot {
        var isRunning: Bool
        var engineRunning: Bool
        var stats: AudioFlowStats
        var toneSamplesLeft: Int
        var configChanges: Int
        var restarts: Int
    }

    func start() throws {
        guard !isRunning else { return }
        guard let device = AudioDevices.find(named: Self.deviceName) else {
            throw PhoneMicError.deviceMissing
        }
        try buildEngineAndStart(device: device)
        isRunning = true
    }

    func receive(_ packet: AudioPacket) {
        jitter.withLock { state in
            state.stats.recordPacket(packet.samples)
            state.buffer.insert(packet)
        }
    }

    /// Plays these samples (call-audio format) through the same node as the phone's voice.
    func playTone(_ samples: [Int16]) {
        jitter.withLock { $0.tone = samples }
    }

    func snapshot() -> Snapshot {
        let state = jitter.withLock { ($0.stats, $0.tone.count) }
        return Snapshot(isRunning: isRunning, engineRunning: engine?.isRunning ?? false, stats: state.0,
                        toneSamplesLeft: state.1, configChanges: configChanges.withLock { $0 },
                        restarts: restarts)
    }

    /// After a configuration change: restarts playback into Phone Mic, on a fresh engine, if macOS
    /// stopped it. On `.stopped`, nothing is playing and the caller must call `stop()` (after
    /// reading any counters it wants). `.restarted` means started, not yet confirmed: the caller
    /// checks that pulls resume. Never plays anywhere but Phone Mic. Call on the owner's queue.
    func recoverIfStopped() -> Recovery {
        let action = PhoneMicRecovery.decide(
            wanted: isRunning, engineRunning: engine?.isRunning ?? false,
            phoneMicDevice: AudioDevices.find(named: Self.deviceName),
            restartsSoFar: restarts)
        switch action {
        case .nothing:
            return .notNeeded
        case .stop(let reason):
            tearDownEngine()
            return .stopped(reason)
        case .restart(let device):
            return restart(device: device)
        }
    }

    /// Replaces the engine with a fresh one now (used when a restart didn't resume audio).
    func restartNow() -> Recovery {
        guard isRunning else { return .notNeeded }
        guard restarts < PhoneMicRecovery.maxRestartsPerCall else {
            tearDownEngine()
            return .stopped(PhoneMicRecovery.tooManyRestarts)
        }
        guard let device = AudioDevices.find(named: Self.deviceName) else {
            tearDownEngine()
            return .stopped(PhoneMicRecovery.deviceGone)
        }
        return restart(device: device)
    }

    private func restart(device: AudioDeviceID) -> Recovery {
        restarts += 1
        tearDownEngine()
        do {
            try buildEngineAndStart(device: device)
            return .restarted
        } catch {
            return .stopped("Phone Mic playback stopped: restart failed. \(PhoneMicError.safeText(error))")
        }
    }

    /// Safe to call repeatedly. Discards the engine and clears all state.
    func stop() {
        tearDownEngine()
        jitter.withLock { $0 = JitterState() }
        configChanges.withLock { $0 = 0 }
        restarts = 0
        unconfirmedRetries = 0
        isRunning = false
    }

    // MARK: Engine lifetime

    /// Builds a new engine pointed at Phone Mic (confirmed), attaches a new source node and starts
    /// it. On any failure the new engine is discarded and nothing plays.
    private func buildEngineAndStart(device: AudioDeviceID) throws {
        let engine = AVAudioEngine()
        outputOnly = Self.switchOffInput(engine)
        try Self.point(engine, at: device)

        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallAudio.sampleRate,
                                   channels: 1, interleaved: false)!
        let jitter = self.jitter
        let source = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let needed = Int(frameCount)
            let samples: [Int16] = jitter.withLock { state in
                if !state.tone.isEmpty {
                    state.stats.recordRender()
                    var chunk = Array(state.tone.prefix(needed))
                    state.tone.removeFirst(chunk.count)
                    if chunk.count < needed { chunk += [Int16](repeating: 0, count: needed - chunk.count) }
                    return chunk
                }
                while state.leftover.count < needed { state.leftover += state.buffer.pop() }
                let chunk = Array(state.leftover.prefix(needed))
                state.leftover.removeFirst(needed)
                state.stats.recordPhoneRender(chunk)
                return chunk
            }
            for i in 0..<needed { out[i] = Float(samples[i]) / 32768 }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        let changes = configChanges
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            changes.withLock { $0 += 1 }
            self?.onConfigurationChange?()
        }
        self.engine = engine
        self.source = source
        self.configObserver = observer
        do {
            try engine.start()
        } catch {
            tearDownEngine()
            throw PhoneMicError.engineStart(code: SafeError.summary(error))
        }
    }

    private func tearDownEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if let engine {
            engine.stop()
            if let source { engine.detach(source) }
            engine.reset()
        }
        source = nil
        engine = nil
    }

    /// Switches the output unit's input side (element 1) off before a device is chosen, then reads it
    /// back. Must run before the engine is prepared or started. Never throws: see OutputOnly.
    private static func switchOffInput(_ engine: AVAudioEngine) -> OutputOnly.Report? {
        guard let unit = engine.outputNode.audioUnit else { return nil }
        let size = UInt32(MemoryLayout<UInt32>.size)
        var off: UInt32 = 0
        let setStatus = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                             &off, size)
        var enabled: UInt32 = 1
        var readSize = size
        let readStatus = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                              &enabled, &readSize)
        return OutputOnly.Report(setStatus: setStatus, readStatus: readStatus,
                                 inputEnabled: readStatus == noErr ? enabled : nil)
    }

    /// Points the engine's output unit at `device` and reads it back, so audio can't go to the
    /// default output (the speakers) instead. Each failure has its own reason and numeric code.
    private static func point(_ engine: AVAudioEngine, at device: AudioDeviceID) throws {
        guard let unit = engine.outputNode.audioUnit else { throw PhoneMicError.noOutputUnit }
        var deviceID = device
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let setStatus = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                             &deviceID, size)
        guard setStatus == noErr else { throw PhoneMicError.setDeviceFailed(status: setStatus) }
        var current = AudioDeviceID(0)
        var currentSize = size
        let getStatus = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                             &current, &currentSize)
        let readBack: AudioDeviceID? = getStatus == noErr ? current : nil
        guard PhoneMicRecovery.isSafeToPlay(currentDevice: readBack, phoneMicDevice: device) else {
            throw PhoneMicError.outputNotPhoneMic(readStatus: getStatus,
                                                  isDefaultOutput: readBack != nil && readBack == AudioDevices.defaultOutput())
        }
    }
}

enum PhoneMicError: Error, CustomStringConvertible {
    case deviceMissing
    case noOutputUnit
    case setDeviceFailed(status: OSStatus)
    case outputNotPhoneMic(readStatus: OSStatus, isDefaultOutput: Bool)
    case engineStart(code: String)

    var description: String {
        let name = PhoneMicOutput.deviceName
        switch self {
        case .deviceMissing:
            return "The \"\(name)\" audio device isn't installed, so the phone's voice can't reach Skydive."
        case .noOutputUnit:
            return "Couldn't start audio output to \(name) (no output unit)."
        case .setDeviceFailed(let status):
            return "Couldn't start audio output to \(name) (selecting the device failed: osstatus \(status))."
        case .outputNotPhoneMic(let readStatus, let isDefaultOutput):
            let target = readStatus != noErr ? "read-back failed: osstatus \(readStatus)"
                : isDefaultOutput ? "output stayed on the default output" : "output is another device"
            return "Couldn't start audio output to \(name) (\(target)); nothing was played elsewhere."
        case .engineStart(let code):
            return "Couldn't start audio output to \(name) (engine start failed: \(code))."
        }
    }

    /// Text for the menu, the phone and the log: our own fixed messages (with numeric codes only)
    /// as they are, anything else as a fixed sentence with a category and code only.
    static func safeText(_ error: Error) -> String {
        if let known = error as? PhoneMicError { return known.description }
        return "Couldn't start audio output to \(PhoneMicOutput.deviceName) (\(SafeError.summary(error)))."
    }
}

/// Finds Core Audio devices, and reads and sets the Mac's default input.
enum AudioDevices {
    /// The system's default output device ID, or nil. Used only to describe a failure.
    static func defaultOutput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) }

    static func defaultInput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }

    /// Changes the Mac's input (System Settings > Sound > Input) and waits briefly for macOS to
    /// apply it, so a success code means it really changed. Never touches the output.
    static func setDefaultInput(_ device: AudioDeviceID) -> OSStatus {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = device
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                UInt32(MemoryLayout<AudioDeviceID>.size), &id)
        guard status == noErr else { return status }
        for _ in 0..<15 {
            if defaultInput() == device { return noErr }
            usleep(20_000)
        }
        return kAudioHardwareUnspecifiedError
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown
        else { return nil }
        return id
    }

    /// The output device with this name.
    static func find(named name: String) -> AudioDeviceID? {
        all().first { deviceName($0) == name && hasStreams($0, scope: kAudioObjectPropertyScopeOutput) }
    }

    static func inputs() -> [AudioDeviceID] { all().filter { hasStreams($0, scope: kAudioObjectPropertyScopeInput) } }

    private static func all() -> [AudioDeviceID] { objects(kAudioHardwarePropertyDevices) }

    /// A list-valued property of the audio system: devices, or apps using audio.
    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    /// The device's identifier, which stays the same across restarts. Can contain a Bluetooth
    /// address, so never log it.
    static func uid(of id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

    static func isBuiltIn(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr
            && transport == kAudioDeviceTransportTypeBuiltIn
    }

    /// Whether an app whose bundle identifier starts with `bundlePrefix` is using any audio input.
    /// Says nothing about what it hears, and needs no permission.
    static func isUsingInput(bundlePrefix: String) -> Bool {
        objects(kAudioHardwarePropertyProcessObjectList).contains { id in
            guard string(id, kAudioProcessPropertyBundleID)?.hasPrefix(bundlePrefix) == true else { return false }
            var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr && running != 0
        }
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? { string(id, kAudioObjectPropertyName) }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }
}
