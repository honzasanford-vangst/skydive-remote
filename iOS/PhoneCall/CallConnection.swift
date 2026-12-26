import CallCore
import Foundation
import Network

/// Phone side of the connection: handshake first; media only after the Mac proves it holds the
/// same pairing key (and the phone proves it too).
final class CallConnection: @unchecked Sendable {
    var onReady: (() -> Void)?
    var onFrame: ((Frame) -> Void)?
    /// `codeRefused`: the other side answered, but with a different pairing code.
    var onClosed: ((_ reason: String, _ codeRefused: Bool) -> Void)?

    private enum Phase {
        case awaitingServerHello(ClientHandshake)
        case ready(SecureChannel)
        case closed
    }

    let link: CallLink
    private let queue = DispatchQueue(label: "call-connection")
    private var phase: Phase
    private var deframer = StreamDeframer(maxBlobSize: HandshakeLimits.maxHandshakeBlob)
    private var liveness = LivenessMonitor()
    private var pingTimer: DispatchSourceTimer?

    /// How long to wait for the Mac's answer before giving up on this route.
    var resume = false
    private let verifyOnly: Bool
    private let answerTimeout: TimeInterval

    init(link: CallLink, pairing: PairingKey, answerTimeout: TimeInterval = HandshakeLimits.handshakeTimeout,
         verifyOnly: Bool = false) {
        self.verifyOnly = verifyOnly
        self.link = link
        self.answerTimeout = answerTimeout
        phase = .awaitingServerHello(ClientHandshake(pairing: pairing))
    }

    private var routeName: String { link.kind == .relay ? "the relay" : "the Mac" }

    func start() {
        link.connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if case .awaitingServerHello(let handshake) = self.phase {
                    if self.resume { self.write(Remote.resumeMarker) }
                    self.write(handshake.clientHello())
                }
            case .failed(let error): self.fail("Couldn't connect to \(self.routeName): \(error.localizedDescription)")
            case .waiting(let error): self.fail("Can't reach \(self.routeName): \(error.localizedDescription)")
            default: break
            }
        }
        link.start(queue: queue)
        queue.asyncAfter(deadline: .now() + answerTimeout) { [weak self] in
            guard let self, case .awaitingServerHello = self.phase else { return }
            self.fail(self.link.kind == .relay
                ? "The Mac didn't answer through the relay. Check that Away Calls is on."
                : "The Mac didn't answer. Check the address and that the helper is running.")
        }
        receive()
    }

    func send(_ frame: Frame) {
        queue.async {
            guard case .ready(var channel) = self.phase else { return }
            do {
                let sealed = try channel.seal(frame)
                self.phase = .ready(channel)
                self.write(sealed)
            } catch {
                self.fail("Send failed: \(error)")
            }
        }
    }

    /// Closes without calling onClosed (the caller already knows).
    func close(sendBye: Bool) {
        if sendBye { send(Frame(kind: .bye)) }
        queue.async {
            self.stopPings()
            self.phase = .closed
            // Close after the bye so it reaches the Mac, then tear down.
            self.link.finish(queue: self.queue)
        }
    }

    private func startPings() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Liveness.pingInterval, repeating: Liveness.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.liveness.isExpired() {
                self.fail("Lost the Mac: nothing received for \(Int(Liveness.timeout)) s")
            } else {
                self.send(Frame(kind: .ping))
            }
        }
        timer.resume()
        pingTimer = timer
    }

    private func stopPings() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func write(_ blob: Data) {
        guard let framed = try? StreamFraming.encode(blob) else { return }
        link.send(framed) { [weak self] error in
            if let error { self?.fail("Send failed: \(error.localizedDescription)") }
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
                if case .awaitingServerHello = self.phase {
                    self.fail("The Mac refused the call. Check the pairing code.", codeRefused: true)
                } else {
                    self.fail("The call's data was damaged (\(error)).")
                }
                return
            }
            if case .closed = self.phase { return }
            if let error = read.error { self.fail("Connection lost: \(error.localizedDescription)"); return }
            if read.isClosed { self.fail("The Mac closed the connection"); return }
            self.receive()
        }
    }

    private func handle(_ blob: Data) throws {
        switch phase {
        case .awaitingServerHello(var handshake):
            let (proof, channel) = try handshake.receive(serverHello: blob)
            // A presence check authenticates the Mac but never sends the client
            // proof that would promote the connection to a call on the helper.
            if verifyOnly {
                phase = .closed
                link.cancel()
                onReady?()
                return
            }
            write(proof)
            phase = .ready(channel)
            deframer.maxBlobSize = StreamFraming.maxBlobSize
            liveness.heard()
            startPings()
            onReady?()
        case .ready(var channel):
            let frame = try channel.open(blob)
            phase = .ready(channel)
            liveness.heard()
            if frame.kind != .ping { onFrame?(frame) }
        case .closed:
            break
        }
    }

    private func fail(_ reason: String, codeRefused: Bool = false) {
        if case .closed = phase { return }
        stopPings()
        phase = .closed
        link.cancel()
        onClosed?(reason, codeRefused)
    }
}
