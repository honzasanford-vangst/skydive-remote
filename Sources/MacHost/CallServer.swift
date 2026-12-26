import CallCore
import Foundation
import HostPolicy
import Network

/// Accepts one paired phone at a time, directly over TCP or through the relay.
///
/// - The listener accepts local-network connections only (`acceptLocalOnly`), and each peer must
///   also pass AddressPolicy (private, link-local, loopback, CGNAT/Tailscale).
/// - Unauthenticated connections are kept apart from the active call, at most 4 at once (a new
///   one evicts the oldest), each with a 10 s handshake deadline and a 64-byte message limit, so a
///   stranger can neither occupy the call slot nor make us buffer much.
/// - Nothing but the handshake is read or sent until the phone proves it holds the pairing key.
/// - A call ends on hang-up from either side, network loss, or 12 s without any frame.
///
/// Unchecked because `queue` guards all mutable state.
final class CallServer: @unchecked Sendable {
    enum State: Equatable {
        case stopped
        case listening(port: UInt16)
        case connected(peer: String)
    }

    static let maxPendingHandshakes = 4

    var onStateChange: ((State) -> Void)?
    var onLog: ((String) -> Void)?

    let queue = DispatchQueue(label: "call-server")
    private let port: NWEndpoint.Port
    private var pairing: PairingKey
    private var listener: NWListener?
    private var pending: [ObjectIdentifier: Call] = [:]
    private var pendingOrder = PendingHandshakes<ObjectIdentifier>(capacity: CallServer.maxPendingHandshakes)
    private var call: Call?
    private var recovery = CallRecovery()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var quality = VideoQuality()
    private var limited = false
    private var displayID: UInt32 = 0
    private var appOnly = false
    private var desktopTimer: DispatchSourceTimer?
    private var desktopGate = DesktopGate(deadline: 0)
    private var pingTimer: DispatchSourceTimer?

    private var capture: ScreenCapture?
    private var generation = UUID()
    private var encoder = VideoEncoder()
    private let phoneMic = PhoneMicOutput()
    private let inputSwitcher = InputSwitcher()
    /// Set while a call manages Skydive.
    private var skydive: SkydiveLauncher?
    /// Skydive, asked to quit after a call. The Mac's input is restored once it has closed.
    private var closingSkydive: pid_t?
    private var isListening = false
    private var audioPacketizer = AudioPacketizer()
    /// Capture start and stop are chained so a quick hang-up and redial can't overlap them.
    private var captureChain: Task<Void, Never>?
    /// Problems kept for the menu, so a later message can't hide an earlier one.
    private var problems = RecentMessages(capacity: 5)
    private var problemNumber = 0
    /// True while a test tone started Phone Mic playback outside a call.
    private var toneOwnsPhoneMic = false
    /// Counts test tones, so a finished tone's check never acts on a newer one.
    private var toneNumber = 0
    /// Limits audio-configuration log lines per playback session.
    private var configLogBudget = LogBudget(limit: 10)

    init(port: UInt16, pairing: PairingKey) {
        self.port = NWEndpoint.Port(rawValue: port)!
        self.pairing = pairing
        markCallActive(false) // clears a marker left by a crash
        phoneMic.onConfigurationChange = { [weak self] in
            self?.queue.async {
                guard let self else { return }
                if self.configLogBudget.allow() {
                    let s = self.phoneMic.snapshot()
                    self.log("Audio configuration changed (#\(s.configChanges)); playback engine \(s.engineRunning ? "still running" : "stopped by macOS")")
                }
                // Let a burst of changes (e.g. a device switch) settle before restarting.
                self.queue.asyncAfter(deadline: .now() + 0.25) { self.recoverPhoneMic() }
            }
        }

    }

    func start() throws {
        let parameters = CallLink.tcpParameters()
        // Away calls don't use this listener: they arrive over the Mac's own relay connection.
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters, on: port)
        listener.service = NWListener.Service(type: Remote.service)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isListening = true
                self.publishCallState()
            case .failed(let error):
                // Asynchronous failures (e.g. the port is in use) land here, so show them in the menu too.
                self.isListening = false
                self.problem("Listener failed (\(NetworkErrorSummary.summary(error))); calls from home can't connect. Quit and reopen the helper.")
                self.publishCallState()
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// Ends any call (telling the phone), drops pending handshakes and stops listening.
    /// Waits until done, so it's safe to call while the app quits.
    func stopAndWait() {
        queue.sync {
            self.endCall(reason: "the Mac helper quit", notifyPhone: true)
            self.finishClosingSkydive()
            self.dropPending()
            self.listener?.cancel()
            self.listener = nil
            self.isListening = false
            self.publishCallState()
        }
    }

    var active: Bool { queue.sync { call != nil } }

    private func dropPending() {
        for id in pendingOrder.removeAll() { pending.removeValue(forKey: id)?.close(sendBye: false) }
    }

    /// Puts the Mac's input back if a crash or failed restore left it on Phone Mic. Call at launch,
    /// before start().
    func restoreInputAfterCrash() { queue.sync { self.restoreInput() } }

    /// The menu setting. Turning it off during a call restores the input at once; turning it on
    /// applies from the next call.
    func setInputSwitching(_ on: Bool) {
        queue.async {
            InputSwitcher.isEnabled = on
            if !on { self.restoreInput() }
        }
    }

    /// Call on `queue`.
    private func restoreInput() {
        switch inputSwitcher.restore() {
        case .unchanged: break
        case .changed: log("Mac input restored")
        case .failed(let message): problem(message)
        }
    }

    func hangUpFromUI() { queue.async { self.endCall(reason: "hung up on the Mac", notifyPhone: true) } }

    /// Revoke: from the moment this returns, only the new key is accepted. The current call and
    /// any half-open handshakes (which were started with the old key) end.
    func replacePairing(_ key: PairingKey) {
        queue.sync {
            self.pairing = key
            self.call?.sendStatus("Pairing was revoked on the Mac.")
            self.endCall(reason: "pairing revoked", notifyPhone: true)
            self.dropPending()
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard PeerFilter.isAllowed(connection.endpoint) else {
            log("Rejected a connection from a non-local address")
            connection.cancel()
            return
        }
        begin(CallLink(kind: .direct, connection: connection))
    }

    /// A phone that joined through the relay. Its address is the relay's, so AddressPolicy doesn't
    /// apply; the relay's access token and the pairing-key handshake gate it instead.
    func acceptRelayed(_ link: CallLink) {
        queue.async {
            self.log("A phone joined through the relay")
            self.begin(link)
        }
    }

    private func begin(_ link: CallLink) {
        dispatchPrecondition(condition: .onQueue(queue))
        let candidate = Call(link: link, pairing: pairing, queue: queue)
        candidate.availableResumeKey = { [weak self] in self?.recovery.key }
        let id = ObjectIdentifier(candidate)
        if let evicted = pendingOrder.insert(id) {
            log("Too many unfinished handshakes: dropped the oldest")
            pending.removeValue(forKey: evicted)?.close(sendBye: false)
        }
        candidate.onReady = { [weak self, weak candidate] in
            guard let self, let candidate else { return }
            self.pending[id] = nil
            self.pendingOrder.remove(id)
            self.promote(candidate)
        }
        candidate.onFrame = { [weak self, weak candidate] frame in
            guard let self, let candidate, self.call === candidate else { return }
            self.handle(frame)
        }
        candidate.onCaughtUp = { [weak self, weak candidate] in
            guard let self, let candidate, self.call === candidate, self.recovery.deadline == nil else { return }
            self.updateQuality(congested: true)
            self.encoder.resendLastImage()
        }
        candidate.onClosed = { [weak self, weak candidate] reason in
            guard let self, let candidate else { return }
            if self.pending.removeValue(forKey: id) != nil {
                self.pendingOrder.remove(id)
                self.log("Handshake ended: \(reason)")
            } else if self.call === candidate {
                self.lostLink(reason)
            }
        }
        pending[id] = candidate
        candidate.start()
    }

    private func promote(_ verified: Call) {
        if let key = verified.resuming {
            let paused = recovery.deadline != nil
            guard let old = call, desktopGate.running,
                  recovery.resume(key, now: now, unlocked: DesktopSession.unlocked) else {
                verified.close(sendBye: true)
                return
            }
            old.close(sendBye: false)
            if !paused { stopMedia() }
            desktopTimer?.cancel()
            pingTimer?.cancel()
        } else if recovery.deadline != nil {
            verified.sendStatus("The Mac is waiting for a reconnect.")
            verified.close(sendBye: true)
            return
        }
        // The same phone calling back after losing its connection, before the old call timed out.
        if verified.resuming == nil, let call, call.silence > Liveness.replaceAfter {
            endCall(reason: "replaced by a new call", notifyPhone: false)
        }
        guard call == nil || verified.resuming != nil else {
            log("Rejected a second verified phone while a call is active")
            verified.sendStatus("The Mac is already in a call.")
            verified.close(sendBye: true)
            return
        }
        if verified.resuming == nil {
            displayID = UInt32(clamping: UserDefaults.standard.integer(forKey: ScreenCapture.displayKey))
            appOnly = UserDefaults.standard.bool(forKey: ScreenCapture.appOnlyKey)
            quality = VideoQuality()
            limited = false
        }
        call = verified
        updateQuality(congested: false)
        closingSkydive = nil
        markCallActive(true)
        publishCallState()
        log("Phone connected and verified") // address shown in the menu only, not logged
        startPings()
        desktopGate = DesktopGate(deadline: ProcessInfo.processInfo.systemUptime + DesktopStatus.timeout)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        desktopTimer = timer
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self, weak verified] in
            guard let self, let verified, self.call === verified else { return }
            self.checkDesktop(verified, initial: false)
        }
        timer.resume()
        if verified.resuming != nil && !DesktopSession.unlocked {
            endCall(reason: DesktopStatus.relocked, notifyPhone: true)
            return
        }
        checkDesktop(verified, initial: true)
    }

    private func checkDesktop(_ verified: Call, initial: Bool) {
        if recovery.expired(now: now) {
            endCall(reason: "Reconnect timed out", notifyPhone: false)
            return
        }
        switch desktopGate.check(unlocked: DesktopSession.unlocked, now: ProcessInfo.processInfo.systemUptime) {
        case .wait:
            if initial { verified.sendStatus(DesktopStatus.locked) }
        case .start:
            verified.sendStatus(DesktopStatus.ready)
            startMedia(verified)
        case .keepRunning: break
        case .expire, .end:
            let message = desktopGate.running ? DesktopStatus.relocked : DesktopStatus.expired
            verified.sendStatus(message)
            endCall(reason: message, notifyPhone: true)
        }
    }

    private func startMedia(_ verified: Call) {
        let priorPID = appOnly ? SkydiveKeys.runningSkydive?.processIdentifier : nil
        toneOwnsPhoneMic = false // the call keeps playback running after any tone
        do {
            try phoneMic.start()
            log("Phone Mic playback started; \(phoneMic.outputOnly?.summary ?? "input side not checked (no output unit)")")
            // Only once playback works: otherwise switching would just silence the Mac's microphone.
            if verified.resuming == nil {
                switch inputSwitcher.callStarted() {
                case .unchanged:
                    startSkydive(for: verified)
                case .changed:
                    log("Mac input switched to Phone Mic for the call")
                    startSkydive(for: verified)
                case .failed(let message):
                    problem(message)
                    verified.sendStatus(message)
                }
            }
        } catch {
            let message = PhoneMicError.safeText(error)
            problem(message)
            verified.sendStatus(message)
        }
        // New capture and encoder per connection. An old desktop frame must never
        // appear in a subsequent call with a different sharing choice.
        let token = UUID()
        generation = token
        let capture = ScreenCapture()
        self.capture = capture
        encoder = VideoEncoder()
        updateQuality(congested: false)
        encoder.onPacket = { [weak self] packet in
            self?.queue.async {
                guard let self, self.generation == token, self.desktopGate.running else { return }
                self.call?.sendVideo(packet)
            }
        }
        capture.onVideo = { [encoder] image, time in encoder.encode(image, time: time) }
        capture.onAudio = { [weak self] samples in
            self?.queue.async {
                guard let self, self.generation == token, self.desktopGate.running, let call = self.call else { return }
                for packet in self.audioPacketizer.push(samples) { call.sendAudio(packet) }
            }
        }
        capture.onStopped = { [weak self] error in
            self?.queue.async {
                guard let self, self.generation == token else { return }
                self.problem("Screen capture stopped (\(error.map { SafeError.summary($0) } ?? "no error"))")
                self.call?.sendStatus("Call ended: the Mac's screen capture stopped.")
                self.endCall(reason: "screen capture stopped", notifyPhone: true)
            }
        }
        let previous = captureChain
        let replacing = verified.resuming == nil && skydive != nil ? priorPID : nil
        captureChain = Task { [weak self, displayID, appOnly] in
            await previous?.value
            do {
                try Task.checkCancellation()
                try await capture.start(displayID: displayID, appOnly: appOnly, replacing: replacing)
            } catch is CancellationError {
                return
            } catch {
                let message: String
                switch error {
                case CaptureError.noSkydive: message = "Skydive isn’t available. No desktop was shared."
                case CaptureError.noDisplay: message = "Display unavailable. Choose another display on the Mac and call again."
                default: message = "Screen capture unavailable (\(SafeError.summary(error)))"
                }
                self?.queue.async {
                    guard let self, self.generation == token else { return }
                    self.problem(message)
                    self.call?.sendStatus(message)
                }
            }
        }
    }

    /// Opens Skydive with voice on. Called only once the Mac's input is settled, so Skydive never
    /// starts on the Mac's own microphone. Problems are reported; the call carries on.
    private func startSkydive(for verified: Call) {
        guard SkydiveLauncher.isEnabled else { return }
        let skydive = SkydiveLauncher()
        self.skydive = skydive
        log("Opening Skydive for the call")
        skydive.start { [weak self, weak verified] report in
            self?.queue.async {
                guard let self, let verified, self.call === verified else { return }
                switch report {
                case .ready(let note):
                    self.log("Skydive Session menu confirms voice is active")
                    if let note {
                        self.problem(note)
                        verified.sendStatus(note)
                    }
                case .failed(let why):
                    self.problem(why)
                    verified.sendStatus(why)
                }
            }
        }
    }

    /// Closes Skydive if this call used it, then restores the Mac's input, in that order, so Skydive
    /// can't keep listening through the Mac's own microphone.
    private func closeSkydiveAndRestoreInput() {
        let usage = skydive?.end() ?? .untouched
        skydive = nil
        guard usage != .untouched else { return restoreInput() }
        if let pid = SkydiveLauncher.askToQuit() {
            closingSkydive = pid
            waitForSkydiveToClose(pid, warnAt: .now() + 5)
        } else {
            restoreInput()
            if usage == .opening { closeLateSkydive(until: .now() + 10) }
        }
    }

    /// Waits without blocking the queue. While Skydive stays open, the input stays on Phone Mic, which
    /// is silent between calls.
    private func waitForSkydiveToClose(_ pid: pid_t, warnAt: DispatchTime?) {
        guard call == nil, closingSkydive == pid else { return }
        guard SkydiveLauncher.isRunning(pid) else {
            closingSkydive = nil
            log("Skydive closed")
            return restoreInput()
        }
        var warnAt = warnAt
        if let time = warnAt, .now() >= time {
            warnAt = nil
            problem("Skydive didn't quit after the call. Close it on the Mac"
                + (inputSwitcher.needsRestore ? " to get your usual microphone back." : "."))
        }
        queue.asyncAfter(deadline: .now() + (warnAt == nil ? 2 : 0.1)) {
            self.waitForSkydiveToClose(pid, warnAt: warnAt)
        }
    }

    /// The call ended just after launch was requested, so Skydive may still appear.
    private func closeLateSkydive(until deadline: DispatchTime) {
        guard call == nil, closingSkydive == nil, .now() < deadline else { return }
        if let pid = SkydiveLauncher.askToQuit() {
            closingSkydive = pid
            waitForSkydiveToClose(pid, warnAt: .now() + 5)
        } else {
            queue.asyncAfter(deadline: .now() + 0.25) { self.closeLateSkydive(until: deadline) }
        }
    }

    /// When the helper quits: waits up to 2 s for Skydive, then restores the input either way.
    private func finishClosingSkydive() {
        if let pid = closingSkydive {
            closingSkydive = nil
            for _ in 0..<40 where SkydiveLauncher.isRunning(pid) { usleep(50_000) }
        }
        restoreInput()
    }

    private func updateQuality(congested: Bool) {
        let rate = quality.rate(now: ProcessInfo.processInfo.systemUptime, congested: congested)
        encoder.setRate(rate)
        let reduced = rate == 650_000
        if reduced != limited {
            limited = reduced
            call?.sendStatus(reduced ? Remote.constrained : Remote.normal)
        }
    }

    private func lostLink(_ reason: String) {
        guard desktopGate.running, DesktopSession.unlocked, recovery.pause(now: now) else {
            endCall(reason: reason, notifyPhone: false)
            return
        }
        call?.close(sendBye: false)
        pingTimer?.cancel()
        stopMedia()
        DispatchQueue.main.async { self.onStateChange?(.connected(peer: "Waiting for reconnect")) }
        // Keep the lock monitor and Phone Mic selection until the grace period ends.
    }

    /// The single place a call ends: stops capture, audio and pings, and resets the indicator.
    private func endCall(reason: String, notifyPhone: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let ending = call else { return }
        desktopTimer?.cancel()
        desktopTimer = nil
        recovery = CallRecovery()
        desktopGate = DesktopGate(deadline: 0)
        call = nil
        ending.close(sendBye: notifyPhone)
        pingTimer?.cancel()
        pingTimer = nil
        stopMedia()
        markCallActive(false)
        closeSkydiveAndRestoreInput()
        log("Call ended: \(reason)")
        publishCallState()
    }

    private func stopMedia() {
        logPlaybackSummary("media stopped")
        phoneMic.stop()
        generation = UUID()
        guard let capture else { return }
        self.capture = nil
        captureChain?.cancel()
        let encoder = self.encoder
        let previous = captureChain
        captureChain = Task {
            await previous?.value
            await capture.stop()
            encoder.stop()
        }
        audioPacketizer = AudioPacketizer()
    }

    private func startPings() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Liveness.pingInterval, repeating: Liveness.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self, let call = self.call else { return }
            self.updateQuality(congested: call.congested)
            if call.isSilentTooLong {
                self.lostLink("Phone stopped responding")
            } else {
                call.send(Frame(kind: .ping))
            }
        }
        timer.resume()
        pingTimer = timer
    }

    private func handle(_ frame: Frame) {
        switch frame.kind {
        case .audioUp:
            guard desktopGate.running else { return }
            if let packet = try? AudioPacket(frame: frame) { phoneMic.receive(packet) }
        case .bye:
            endCall(reason: "the phone hung up", notifyPhone: false)
        case .status:
            let value = String(decoding: frame.payload, as: UTF8.self)
            if value.hasPrefix(Remote.recoveryRequest), desktopGate.running,
               let key = try? PairingKey(code: String(value.dropFirst(Remote.recoveryRequest.count))) {
                recovery.enable(key)
                call?.sendStatus(Remote.recoveryAccepted)
                return
            }
            if value == Remote.cellular || value == Remote.wifi {
                quality.cellular = value == Remote.cellular
                updateQuality(congested: false)
                return
            }
            // Phone text is never logged: only that it arrived and its size.
            log("Phone sent a \(SafeError.receivedText(byteCount: frame.payload.count))")
        case .ping:
            break // liveness is tracked by Call on every frame
        case .video, .audioDown:
            break // only the Mac sends these
        }
    }

    /// Call on `queue`.
    private func publishCallState() {
        let state: State = if let call { .connected(peer: call.peerDescription) }
            else if isListening { .listening(port: port.rawValue) }
            else { .stopped }
        DispatchQueue.main.async { self.onStateChange?(state) }
    }

    /// Read by the install scripts, so they don't interrupt a call.
    private func markCallActive(_ active: Bool) { UserDefaults.standard.set(active, forKey: "callActive") }

    /// Keeps a problem found outside the server for the menu.
    func reportProblem(_ message: String) { queue.async { self.problem(message) } }

    private func log(_ message: String) {
        DispatchQueue.main.async { self.onLog?(message) }
    }

    /// Logs and keeps the message for the menu. Call on `queue`.
    private func problem(_ message: String) {
        // Numbered for the whole helper run (never reset), so each line can be tied to one test.
        problemNumber += 1
        let numbered = "#\(problemNumber) \(message)"
        problems.add(numbered)
        log(numbered)
    }

    /// One bounded summary line per playback session: counts only. Call on `queue`, before stop().
    private func logPlaybackSummary(_ when: String) {
        let s = phoneMic.snapshot()
        guard s.isRunning || s.stats.packets > 0 || s.stats.renderCalls > 0 else { return }
        var line = "Phone Mic summary (\(when)): \(s.stats.summary); config changes \(s.configChanges), restarts \(s.restarts), engine \(s.engineRunning ? "running" : "stopped")"
        if configLogBudget.suppressed > 0 { line += "; \(configLogBudget.suppressed) more config-change lines suppressed" }
        log(line)
        configLogBudget.reset()
    }

    /// Call on `queue`, after macOS reconfigured audio.
    private func recoverPhoneMic() {
        handle(phoneMic.recoverIfStopped())
    }

    /// Call on `queue`. A restart is only reported as working once pulls resume.
    private func handle(_ recovery: PhoneMicOutput.Recovery) {
        switch recovery {
        case .notNeeded:
            break
        case .restarted:
            let restartNumber = phoneMic.restarts
            let pullsBefore = phoneMic.snapshot().stats.renderCalls
            log("Phone Mic playback restart \(restartNumber) started on a fresh engine (output confirmed as Phone Mic); checking that audio resumes")
            queue.asyncAfter(deadline: .now() + PhoneMicRecovery.restartCheckDelay) {
                self.checkRestart(number: restartNumber, pullsBefore: pullsBefore)
            }
        case .stopped(let reason):
            problem(reason)
            logPlaybackSummary("recovery stopped playback")
            phoneMic.stop()
            toneOwnsPhoneMic = false
            call?.sendStatus(reason)
        }
    }

    /// Call on `queue`. Skips if playback was stopped or restarted again since.
    private func checkRestart(number: Int, pullsBefore: Int) {
        guard phoneMic.isRunning, phoneMic.restarts == number else { return }
        let s = phoneMic.snapshot()
        let resumed = PhoneMicRecovery.restartResumed(engineRunning: s.engineRunning, pullsBefore: pullsBefore,
                                                      pullsAfter: s.stats.renderCalls)
        let pullsLine = "pulls \(pullsBefore) → \(s.stats.renderCalls), engine \(s.engineRunning ? "running" : "stopped")"
        switch PhoneMicRecovery.afterRestart(resumed: resumed, retriesSoFar: phoneMic.unconfirmedRetries) {
        case .resumed:
            // Each later, independent failure gets its own retry; the per-call restart cap still applies.
            phoneMic.unconfirmedRetries = 0
            problem("Phone Mic playback restarted and audio resumed (restart \(number); \(pullsLine))")
        case .retry:
            phoneMic.unconfirmedRetries += 1
            problem("Phone Mic restart \(number) didn't resume audio (\(pullsLine)); trying once more on a fresh engine")
            handle(phoneMic.restartNow())
        case .giveUp(let reason):
            log("Phone Mic restart \(number) didn't resume audio (\(pullsLine))")
            handle(.stopped(reason))
        }
    }

    // MARK: Diagnostics

    /// Plays a 1.5 s tone into Phone Mic through the same node as the phone's voice. Works with or
    /// without a call; outside a call, playback stops again shortly after the tone.
    func playTestTone(result: (@Sendable (String) -> Void)? = nil) {
        queue.async {
            if result != nil && self.call != nil {
                result?("End the call to test Phone Mic.")
                return
            }
            if !self.phoneMic.isRunning {
                do {
                    try self.phoneMic.start()
                    self.toneOwnsPhoneMic = true
                    self.log("Phone Mic playback started for the test tone; \(self.phoneMic.outputOnly?.summary ?? "input side not checked (no output unit)")")
                } catch {
                    self.problem("Test tone: \(PhoneMicError.safeText(error))")
                    result?(PhoneMicError.safeText(error))
                    return
                }
            }
            let tone = TestTone.samples()
            self.phoneMic.playTone(tone)
            self.toneNumber += 1
            let thisTone = self.toneNumber
            self.log("Test tone playing into Phone Mic")
            let seconds = Double(tone.count) / CallAudio.sampleRate + 0.5
            self.queue.asyncAfter(deadline: .now() + seconds) {
                // A newer tone replaced this one; its own check will run later.
                guard thisTone == self.toneNumber else { result?("A newer test replaced this one."); return }
                let snapshot = self.phoneMic.snapshot()
                let passed = snapshot.engineRunning && snapshot.stats.renderCalls > 0 && snapshot.toneSamplesLeft == 0
                result?(passed ? "✓ Core Audio played the test tone into Phone Mic." : "Phone Mic didn’t finish the tone. Check the audio driver.")
                let left = self.phoneMic.snapshot().toneSamplesLeft
                if left > 0 { self.problem("Test tone: Core Audio didn't pull all of it (\(left) samples left)") }
                if self.toneOwnsPhoneMic && self.call == nil {
                    self.logPlaybackSummary("test tone finished")
                    self.phoneMic.stop()
                    self.toneOwnsPhoneMic = false
                }
            }
        }
    }

    /// Short lines for the menu. Counts only; no audio, keys or addresses.
    func diagnostics() -> [String] {
        queue.sync {
            let s = phoneMic.snapshot()
            var lines = [
                "Phone Mic playback: \(s.isRunning ? (s.engineRunning ? "running" : "STOPPED (engine not running)") : "off")",
                "Phone audio packets: \(s.stats.packets) (\(s.stats.packetsWithSound) with sound)",
                "Core Audio pulls: \(s.stats.renderCalls) (\(s.stats.phoneRendersWithSound) with phone sound)",
            ]
            if s.configChanges > 0 { lines.append("Audio configuration changes: \(s.configChanges)") }
            if s.restarts > 0 { lines.append("Playback restarts: \(s.restarts)") }
            if s.isRunning, let report = phoneMic.outputOnly { lines.append("Output only: \(report.summary)") }
            lines += problems.items.map { "⚠︎ \($0)" }
            return lines
        }
    }
}

/// Applies AddressPolicy to a Network framework endpoint.
enum PeerFilter {
    static func isAllowed(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return AddressPolicy.isAllowed(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address): return AddressPolicy.isAllowed(ipv6: [UInt8](address.rawValue))
        default: return false
        }
    }
}

/// One phone connection: handshake (small limits, deadline), then sealed frames both ways.
final class Call {
    private enum Phase {
        case awaitingHello(ServerHandshake)
        case awaitingProof(ServerHandshake)
        case ready(SecureChannel)
        case closed
    }

    var availableResumeKey: (() -> PairingKey?)?
    private(set) var resuming: PairingKey?
    var congested: Bool { backlog.isCongested }
    var onReady: (() -> Void)?
    var onFrame: ((Frame) -> Void)?
    var onClosed: ((String) -> Void)?
    /// The link caught up after audio and video were dropped.
    var onCaughtUp: (() -> Void)?

    private let link: CallLink
    private let queue: DispatchQueue
    private var phase: Phase
    private var deframer = StreamDeframer(maxBlobSize: HandshakeLimits.maxHandshakeBlob)
    private var backlog = SendBacklog()
    private var waitingForKeyframe = false
    private var liveness = LivenessMonitor()

    var peerDescription: String { link.kind == .relay ? "via relay" : "\(link.connection.endpoint)" }
    var isSilentTooLong: Bool { liveness.isExpired() }
    var silence: TimeInterval { liveness.silence() }

    init(link: CallLink, pairing: PairingKey, queue: DispatchQueue) {
        self.link = link
        self.queue = queue
        self.phase = .awaitingHello(ServerHandshake(pairing: pairing))
    }

    func start() {
        link.connection.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.fail("network error (\(NetworkErrorSummary.summary(error)))") }
            if case .cancelled = state { self?.fail("cancelled") }
        }
        link.start(queue: queue)
        queue.asyncAfter(deadline: .now() + HandshakeLimits.handshakeTimeout) { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .awaitingHello, .awaitingProof: self.fail("handshake timeout")
            case .ready, .closed: break
            }
        }
        receive()
    }

    /// Sends a short message for the phone to show.
    func sendStatus(_ text: String) { send(Frame(kind: .status, payload: Data(text.utf8))) }

    func send(_ frame: Frame) {
        guard case .ready(var channel) = phase else { return }
        do {
            let sealed = try channel.seal(frame)
            phase = .ready(channel)
            write(try StreamFraming.encode(sealed))
        } catch {
            fail("send failed (\(type(of: error)))")
        }
    }

    func sendVideo(_ packet: VideoPacket) {
        if backlog.isCongested { waitingForKeyframe = true; return }
        if waitingForKeyframe && !packet.isKeyframe { return }
        waitingForKeyframe = false
        send(packet.frame)
    }

    func sendAudio(_ packet: AudioPacket) {
        if !backlog.isCongested { send(packet.frame(.audioDown)) }
    }

    /// Closes without calling onClosed (the owner already knows).
    func close(sendBye: Bool) {
        if case .closed = phase { return }
        if sendBye {
            send(Frame(kind: .bye))
            // Let the bye reach the phone before the connection is torn down.
            link.finish(queue: queue)
        } else {
            link.cancel()
        }
        phase = .closed
    }

    private func write(_ bytes: Data) {
        backlog.queued(bytes.count)
        link.send(bytes) { [weak self] error in
            guard let self else { return }
            let caughtUp = self.backlog.sent(bytes.count)
            if let error {
                self.fail("write failed (\(NetworkErrorSummary.summary(error)))")
            } else if caughtUp {
                self.onCaughtUp?()
            }
        }
    }

    private func receive() {
        link.receive { [weak self] read in
            guard let self else { return }
            if case .closed = self.phase { return }
            if let data = read.bytes { self.deframer.append(data) }
            do {
                while let blob = try self.deframer.next() { try self.handle(blob) }
            } catch {
                self.fail("protocol error (\(type(of: error)))")
                return
            }
            if let error = read.error { self.fail("receive failed (\(NetworkErrorSummary.summary(error)))"); return }
            if read.isClosed { self.fail("phone closed the connection"); return }
            self.receive()
        }
    }

    private func handle(_ blob: Data) throws {
        switch phase {
        case .awaitingHello(var handshake):
            if blob == Remote.resumeMarker {
                guard resuming == nil, let key = availableResumeKey?() else { throw HandshakeError.wrongState }
                resuming = key
                phase = .awaitingHello(ServerHandshake(pairing: key))
                return
            }
            let serverHello = try handshake.receive(clientHello: blob)
            phase = .awaitingProof(handshake)
            write(try StreamFraming.encode(serverHello))
        case .awaitingProof(var handshake):
            let channel = try handshake.receive(clientProof: blob)
            phase = .ready(channel)
            deframer.maxBlobSize = StreamFraming.maxBlobSize
            liveness.heard()
            onReady?()
        case .ready(var channel):
            let frame = try channel.open(blob)
            phase = .ready(channel)
            liveness.heard()
            onFrame?(frame)
        case .closed:
            break
        }
    }

    private func fail(_ reason: String) {
        if case .closed = phase { return }
        phase = .closed
        link.cancel()
        onClosed?(reason)
    }
}
