import AVFoundation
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
    /// From tapping Call Mac until the call is up or has failed.
    var isCalling = false

    let videoLayer = AVSampleBufferDisplayLayerBox()
    @ObservationIgnored private var connection: CallConnection?
    @ObservationIgnored private let audio = CallAudioIO()
    /// The Mac's latest message, until anything else arrives. One sent right before hanging up says why.
    @ObservationIgnored private var lastWords: String?

    /// The home address is tried this long before falling back to the relay.
    private static let homeTimeout: TimeInterval = 4

    private var hasHome: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty && UInt16(port) != nil }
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
        UserDefaults.standard.set(host, forKey: "host")
        UserDefaults.standard.set(port, forKey: "port")
        UserDefaults.standard.set(relayAddress, forKey: "relayAddress")
        PhoneKeychain.saveRelayToken(relayToken)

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
        attempt(links[...], key: key)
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
        ended(isInCall ? "You hung up" : "Call cancelled")
    }

    /// The pairing code is kept on this iPhone after the first successful call; this removes it.
    func forgetPairing() {
        PhoneKeychain.deleteCode()
        pairingCode = ""
        status = "Pairing code removed from this iPhone"
    }

    private func connected() {
        // The code proved correct, so remember it for next time.
        PhoneKeychain.saveCode(pairingCode)
        isInCall = true
        isCalling = false
        lastWords = nil
        messages.removeAll()
        status = connection?.link.kind == .relay ? "Connected through the relay" : "Connected"
        // Sent straight from the audio thread; CallConnection serialises sends on its own queue.
        let connection = self.connection
        audio.onMicPacket = { [weak connection] packet in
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
            if let packet = try? VideoPacket(frame: frame) { videoLayer.enqueue(packet) }
        case .audioDown:
            if let packet = try? AudioPacket(frame: frame) { audio.play(packet) }
        case .status:
            let text = String(decoding: frame.payload, as: UTF8.self)
            self.lastWords = text
            show(text)
        case .bye:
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
        guard connection != nil || isInCall else { return }
        audio.onMicPacket = nil
        audio.onProblem = nil
        audio.onInterrupted = nil
        audio.stop()
        connection = nil
        videoLayer.flush()
        isInCall = false
        isCalling = false
        status = reason
    }
}
