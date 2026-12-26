import AVFoundation
import Network
import CallCore
import Foundation
import Observation

/// Owns one call: connection, video display and two-way audio.
@MainActor @Observable
final class CallModel {
    var host = UserDefaults.standard.string(forKey: "host") ?? ""
    var port = UserDefaults.standard.string(forKey: "port") ?? "47900"
    var pairingCode = PhoneKeychain.loadCode() ?? ""
    /// Used when the home address doesn't answer (away from home). Optional.
    var relayAddress = UserDefaults.standard.string(forKey: "relayAddress") ?? ""
    var relayToken = PhoneKeychain.loadRelayToken() ?? ""
    var status = "Not connected"
    /// Recent messages during a call, so a later one (e.g. about Skydive) can't hide an audio problem.
    var messages = RecentMessages(capacity: 3)
    var isInCall = false
    private(set) var unlockDeadline: Date?
    @ObservationIgnored private var unlockTask: Task<Void, Never>?
    private var audioStarted = false
    private var suspendedForUnlock = false

    var saved = SavedMac.all
    var editing = false
    var selected: UUID?
    var name = ""
    var muted = false {
        didSet {
            audio.muted.withLock { [muted] in $0 = muted }
            if muted { level = 0 }
        }
    }
    var level = 0.0
    var constrained = false
    var reconnectUntil: Date?
    private var recoveryKey: PairingKey?
    private var recoveryEnabled = false
    private var retry: Task<Void, Never>?
    private var expiration: Task<Void, Never>?
    let live = CallActivity()
    @ObservationIgnored lazy var pip = PictureInPicture(layer: videoLayer.layer)

    init() {
        if let first = saved.first {
            select(saved.first { $0.id.uuidString == UserDefaults.standard.string(forKey: "selectedMac") } ?? first)
        } else if canCall {
            name = host.isEmpty ? "My Mac" : host
            save()
        }
    }

    func select(_ mac: SavedMac?) {
        selected = mac?.id
        name = mac?.name ?? ""
        host = mac?.host ?? ""
        port = mac?.port ?? "47900"
        relayAddress = mac?.relay ?? ""
        let credentials = mac.flatMap { PhoneKeychain.credentials($0.account) }
        pairingCode = credentials?.code ?? ""
        relayToken = credentials?.token ?? ""
        UserDefaults.standard.set(selected?.uuidString, forKey: "selectedMac")
        status = "Not connected"
    }

    @discardableResult
    func save() -> Bool {
        guard canCall else { return false }
        if name.isEmpty { name = host.isEmpty ? "My Mac" : host }
        let mac = SavedMac(id: selected ?? UUID(), name: name, host: host, port: port, relay: relayAddress)
        let credentials = Credentials(code: pairingCode, token: relayToken)
        guard PhoneKeychain.store(credentials, account: mac.account) else {
            status = "Couldn’t save credentials in Keychain."
            return false
        }
        selected = mac.id
        saved.removeAll { $0.id == mac.id }
        saved.insert(mac, at: 0)
        SavedMac.all = saved
        UserDefaults.standard.set(mac.id.uuidString, forKey: "selectedMac")
        PhoneKeychain.deleteCode()
        PhoneKeychain.saveRelayToken("")
        for key in ["host", "port", "relayAddress"] { UserDefaults.standard.removeObject(forKey: key) }
        status = "Not connected"
        return true
    }

    func forgetPairing() {
        guard let mac = saved.first(where: { $0.id == selected }) else { return }
        PhoneKeychain.delete(mac.account)
        saved.removeAll { $0.id == mac.id }
        SavedMac.all = saved
        select(saved.first)
    }

    private func control(_ value: String) {
        connection?.send(Frame(kind: .status, payload: Data(value.utf8)))
    }

    private func recover() {
        if reconnectUntil == nil {
            reconnectUntil = Date().addingTimeInterval(Remote.recoverySeconds)
            live.update("Reconnecting")
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Remote.recoverySeconds)) } catch { return }
                self?.connection?.close(sendBye: true)
                self?.ended("Reconnect timed out")
            }
        }
        connection = nil
        audio.onMicPacket = nil
        audio.onInterrupted = nil
        audio.onProblem = nil
        audio.stop()
        audioStarted = false
        level = 0
        videoLayer.flush()
        pip.stop()
        isInCall = false
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.call()
        }
    }

    private func cancelRetry() {
        retry?.cancel()
        expiration?.cancel()
        reconnectUntil = nil
    }

    private func waitForUnlock() {
        guard unlockDeadline == nil else { return }
        unlockDeadline = Date().addingTimeInterval(DesktopStatus.timeout)
        unlockTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(DesktopStatus.timeout)) } catch { return }
            self?.expireWait()
        }
    }

    private func expireWait() {
        connection?.close(sendBye: true)
        ended(DesktopStatus.expired)
    }

    private func clearWait() {
        unlockTask?.cancel()
        unlockTask = nil
        unlockDeadline = nil
        suspendedForUnlock = false
    }

    // iOS may suspend the socket while Sill is in front. Disconnect deliberately
    // and authenticate afresh on return, without extending the original deadline.
    func leaveForUnlock() {
        guard unlockDeadline != nil, !suspendedForUnlock else { return }
        suspendedForUnlock = true
        connection?.close(sendBye: true)
        connection = nil
    }

    func returnFromUnlock() {
        guard let deadline = unlockDeadline, suspendedForUnlock else { return }
        guard deadline > Date() else { expireWait(); return }
        suspendedForUnlock = false
        isInCall = false
        call()
        if connection == nil { clearWait() }
    }

    /// From tapping Call Mac until the call is up or has failed.
    var isCalling = false

    let videoLayer = AVSampleBufferDisplayLayerBox()
    @ObservationIgnored private var connection: CallConnection?
    @ObservationIgnored private let audio = CallAudioIO()
    /// The Mac's latest message, until anything else arrives. One sent right before hanging up says why.
    @ObservationIgnored private var lastWords: String?

    /// The home address is tried this long before falling back to the relay.
    private static let homeTimeout: TimeInterval = 4

    private var hasHome: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty && (UInt16(port) ?? 0) > 0 }
    private var relayConfig: RelayConfig? {
        relayAddress.isEmpty ? nil : try? RelayConfig(address: relayAddress, token: relayToken)
    }

    var canCall: Bool { (hasHome || relayConfig != nil) && (try? PairingKey(code: pairingCode)) != nil }

    /// Shown under the relay fields while they're being filled in.
    var relayProblem: String? {
        guard !relayAddress.isEmpty else { return nil }
        do {
            _ = try RelayConfig(address: relayAddress, token: relayToken)
            return nil
        } catch RelayConfigError.badToken {
            return "The access token is 16 or more letters, digits, - _ . or ~."
        } catch RelayConfigError.insecureAddress {
            return "The relay address must use wss:// (secure)."
        } catch {
            return "Enter the relay's address, e.g. relay.example.com."
        }
    }

    func call() {
        guard connection == nil else { return }
        guard let key = try? PairingKey(code: pairingCode) else {
            status = "Check the pairing code."
            return
        }
        var links: [(CallLink, TimeInterval)] = []
        let relay = relayConfig
        if hasHome, let portNumber = UInt16(port) {
            let host = self.host.trimmingCharacters(in: .whitespaces)
            links.append((.direct(host: host, port: portNumber),
                          relay == nil ? HandshakeLimits.handshakeTimeout : Self.homeTimeout))
        }
        if let relay {
            links.append((.relay(relay, role: .phone, meetingID: Relay.meetingID(for: key)),
                          HandshakeLimits.handshakeTimeout))
        }
        guard !links.isEmpty else { return }
        status = "Calling…"
        isCalling = true
        attempt(links[...], key: recoveryKey ?? key)
    }

    /// Tries each route in order; a route that fails before the call is up moves on to the next.
    /// `refusal` is kept from an earlier route, because a wrong code fails everywhere and the last
    /// route's message wouldn't say so.
    private func attempt(_ routes: ArraySlice<(CallLink, TimeInterval)>, key: PairingKey, refusal: String? = nil) {
        guard let (link, timeout) = routes.first else { return }
        let rest = routes.dropFirst()
        if link.kind == .relay && routes.startIndex > 0 {
            status = "Not at home: calling through the relay…"
        }
        let connection = CallConnection(link: link, pairing: key, answerTimeout: timeout)
        connection.resume = reconnectUntil != nil
        connection.link.connection.pathUpdateHandler = { [weak self, weak connection] path in
            DispatchQueue.main.async {
                guard let self, let connection, self.connection === connection else { return }
                self.control(path.isExpensive ? Remote.cellular : Remote.wifi)
            }
        }
        // DispatchQueue.main keeps frames in arrival order (video must stay in order).
        // Anything late from a cancelled or earlier call is ignored.
        let ifCurrent: @Sendable (@escaping @MainActor (CallModel) -> Void) -> Void = { [weak self, weak connection] action in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let connection, self.connection === connection else { return }
                    action(self)
                }
            }
        }
        connection.onReady = { ifCurrent { $0.connected() } }
        connection.onFrame = { frame in ifCurrent { $0.handle(frame) } }
        connection.onClosed = { reason, codeRefused in
            ifCurrent { model in
                let refusal = codeRefused ? reason : refusal
                if !model.isInCall && !rest.isEmpty {
                    model.attempt(rest, key: key, refusal: refusal)
                } else if model.recoveryEnabled && !codeRefused {
                    model.recover()
                } else {
                    model.ended(model.isInCall ? reason : refusal ?? reason)
                }
            }
        }
        self.connection = connection
        connection.start()
    }

    func hangUp() {
        connection?.close(sendBye: true)
        ended(reconnectUntil != nil ? "Stopped reconnecting. An unreachable Mac will end the session after its timeout."
            : isInCall ? "You hung up" : "Call cancelled")
    }

    private func connected() {
        control(connection?.link.connection.currentPath?.isExpensive == true ? Remote.cellular : Remote.wifi)
        isInCall = true
        isCalling = false
        lastWords = nil
        messages.removeAll()
        status = connection?.link.kind == .relay ? "Connected through the relay" : "Connected"
    }

    private func startAudioIfNeeded() {
        guard !audioStarted, unlockDeadline == nil else { return }
        audioStarted = true
        // Sent straight from the audio thread; CallConnection serialises sends on its own queue.
        let connection = self.connection
        audio.onMicPacket = { [weak self, weak connection] packet in
            if packet.sequence % 4 == 0 {
                let peak = packet.samples.reduce(0) { max($0, abs(Int($1))) }
                DispatchQueue.main.async {
                    guard let self, let connection, self.connection === connection, !self.muted else { return }
                    self.level = min(1, Double(peak) / 9000)
                }
            }
            connection?.send(packet.frame(.audioUp))
        }
        audio.onProblem = { [weak self] message in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(message) } }
        }
        audio.onInterrupted = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.connection?.close(sendBye: true)
                    self?.ended("Call ended: the iPhone's audio was interrupted (e.g. a phone call)")
                }
            }
        }
        do {
            try audio.start()
        } catch {
            show("Audio unavailable: \(error.localizedDescription)")
        }
    }

    private func handle(_ frame: Frame) {
        let lastWords = self.lastWords
        self.lastWords = nil
        switch frame.kind {
        case .video:
            startAudioIfNeeded()
            if let packet = try? VideoPacket(frame: frame) { videoLayer.enqueue(packet) }
        case .audioDown:
            startAudioIfNeeded()
            if let packet = try? AudioPacket(frame: frame) { audio.play(packet) }
        case .status:
            let text = String(decoding: frame.payload, as: UTF8.self)
            if text == Remote.recoveryAccepted { recoveryEnabled = true; return }
            if text == Remote.constrained || text == Remote.normal {
                constrained = text == Remote.constrained
                return
            }
            if text == DesktopStatus.locked {
                waitForUnlock()
                return
            }
            if text == DesktopStatus.ready {
                if let deadline = unlockDeadline, deadline <= Date() { expireWait(); return }
                clearWait()
                cancelRetry()
                if UserDefaults.standard.bool(forKey: "recoverCalls"), recoveryKey == nil {
                    let key = PairingKey.generate()
                    recoveryKey = key
                    control(Remote.recoveryRequest + key.code)
                }
                live.start()
                startAudioIfNeeded()
                return
            }
            self.lastWords = text
            show(text)
        case .bye:
            connection?.close(sendBye: false)
            ended(lastWords ?? "The Mac hung up")
        case .audioUp, .ping:
            break // only the phone sends audioUp; pings are handled by the connection
        }
    }

    private func show(_ message: String) {
        status = message
        messages.add(message)
    }

    private func ended(_ reason: String) {
        guard connection != nil || isInCall || unlockDeadline != nil || reconnectUntil != nil else { return }
        cancelRetry()
        recoveryEnabled = false
        recoveryKey = nil
        constrained = false
        level = 0
        live.end()
        pip.stop()
        clearWait()
        audioStarted = false
        audio.onMicPacket = nil
        audio.onProblem = nil
        audio.onInterrupted = nil
        audio.stop()
        muted = false
        connection = nil
        videoLayer.flush()
        isInCall = false
        isCalling = false
        status = reason
    }
}
