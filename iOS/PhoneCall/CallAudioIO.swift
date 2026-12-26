import AVFoundation
import CallCore
import os

/// Two-way call audio on the iPhone. Uses the system's voice processing (echo cancellation),
/// as a phone call does, so the Mac's audio playing from the speaker isn't sent back to the Mac.
final class CallAudioIO: @unchecked Sendable {
    let muted = OSAllocatedUnfairLock(initialState: false)
    var onMicPacket: ((AudioPacket) -> Void)?
    /// Called if the system interrupts call audio (e.g. a phone call); the call then ends.
    var onInterrupted: (() -> Void)?
    /// Reports a microphone problem once per call instead of silently dropping audio.
    var onProblem: ((String) -> Void)?
    private var reportedProblem = false
    private var observers: [NSObjectProtocol] = []

    /// A fresh engine is built for every start and restart. Main thread only.
    private var engine: AVAudioEngine?
    private var restarts = 0
    private static let maxRestartsPerCall = 10
    private let playback = OSAllocatedUnfairLock(initialState: PlaybackState())
    private var packetizer = AudioPacketizer()
    private let callFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CallAudio.sampleRate,
                                           channels: 1, interleaved: true)!

    struct PlaybackState {
        var buffer = JitterBuffer()
        var leftover: [Int16] = []
    }

    /// Call on the main thread, like stop().
    func start() throws {
        observe(AVAudioSession.interruptionNotification) { audio, note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { audio.onInterrupted?() }
        }
        // iOS stops the engine when the audio hardware changes, e.g. when AirPods connect.
        observe(.AVAudioEngineConfigurationChange) { audio, _ in audio.restartIfStopped() }
        observe(AVAudioSession.mediaServicesWereResetNotification) { audio, _ in audio.restart() }
        do {
            try startEngine()
        } catch {
            stop()
            throw error
        }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @Sendable (CallAudioIO, Notification) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            if let self { action(self, note) }
        })
    }

    private func restartIfStopped() {
        guard let engine, !engine.isRunning else { return }
        restart()
    }

    /// Rebuilds the audio with the new hardware's format. Tries again shortly if it isn't ready yet.
    private func restart(attemptsLeft: Int = 3) {
        guard !observers.isEmpty else { return } // the call has ended
        guard restarts < Self.maxRestartsPerCall else {
            onProblem?("Audio stopped: the iPhone's audio device kept changing. Hang up and call again.")
            return
        }
        restarts += 1
        stopEngine()
        do {
            try startEngine()
        } catch {
            guard attemptsLeft > 1 else {
                onProblem?("Audio stopped after the audio device changed. Hang up and call again.")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.engine?.isRunning != true else { return }
                self.restart(attemptsLeft: attemptsLeft - 1)
            }
        }
    }

    private func startEngine() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        try session.setActive(true)

        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)

        // Mic → 24 kHz mono Int16 → 20 ms packets → Mac.
        let micFormat = input.outputFormat(forBus: 0)
        if AVAudioApplication.shared.recordPermission == .denied {
            report("The Mac can't hear you: allow Microphone for Call Mac in the iPhone's Settings.")
        } else if micFormat.sampleRate > 0, let converter = AVAudioConverter(from: micFormat, to: callFormat) {
            input.installTap(onBus: 0, bufferSize: 1024, format: micFormat) { [weak self] buffer, _ in
                self?.sendMic(buffer, converter)
            }
        } else {
            report("Microphone format not supported (\(Int(micFormat.sampleRate)) Hz, \(micFormat.channelCount) ch)")
        }

        // Mac audio (Skydive's voice) → jitter buffer → speaker.
        let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallAudio.sampleRate,
                                       channels: 1, interleaved: false)!
        let playback = self.playback
        let source = AVAudioSourceNode(format: playFormat) { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let needed = Int(frameCount)
            let samples: [Int16] = playback.withLock { state in
                while state.leftover.count < needed { state.leftover += state.buffer.pop() }
                let chunk = Array(state.leftover.prefix(needed))
                state.leftover.removeFirst(needed)
                return chunk
            }
            for i in 0..<needed { out[i] = Float(samples[i]) / 32768 }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playFormat)
        try engine.start()
    }

    func play(_ packet: AudioPacket) {
        playback.withLock { $0.buffer.insert(packet) }
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// Safe to call repeatedly; leaves nothing behind for the next call.
    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        stopEngine()
        playback.withLock { $0 = PlaybackState() }
        packetizer = AudioPacketizer()
        restarts = 0
        reportedProblem = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func sendMic(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) {
        if muted.withLock({ $0 }) {
            packetizer = AudioPacketizer()
            return
        }
        let ratio = callFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: callFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.int16ChannelData else {
            report("Microphone audio couldn't be converted: \(error?.localizedDescription ?? "no data")")
            return
        }
        let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
        for packet in packetizer.push(samples) { onMicPacket?(packet) }
    }

    private func report(_ message: String) {
        guard !reportedProblem else { return }
        reportedProblem = true
        onProblem?(message)
    }
}
