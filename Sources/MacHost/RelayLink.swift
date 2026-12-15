import CallCore
import Foundation
import HostPolicy
import Network

/// Keeps one outbound WebSocket to the relay, waiting for the phone, while Away Calls is on.
/// When the relay says a phone joined, the connection is handed to CallServer as a new call and a
/// fresh waiting connection is opened. Runs on CallServer's queue, so the handed-over connection
/// delivers its events where the call expects them.
final class RelayLink {
    var onJoined: ((CallLink) -> Void)?
    var onStatus: ((RelayStatus) -> Void)?

    private let queue: DispatchQueue
    private var config: RelayConfig?
    private var meetingID: String?
    private var current: CallLink?
    private var failures = 0
    /// Bumped on every new connection or stop, so late events from an old one are ignored.
    private var generation = 0
    private var retry: DispatchWorkItem?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func start(config: RelayConfig, pairing: PairingKey) {
        queue.async {
            self.config = config
            self.meetingID = Relay.meetingID(for: pairing)
            self.failures = 0
            self.connect()
        }
    }

    func stop(status: RelayStatus = .off) {
        queue.async {
            self.generation += 1
            self.retry?.cancel()
            self.retry = nil
            self.current?.cancel()
            self.current = nil
            self.config = nil
            self.publish(status)
        }
    }

    private func connect() {
        dispatchPrecondition(condition: .onQueue(queue))
        generation += 1
        retry?.cancel()
        current?.cancel()
        guard let config, let meetingID else { return }
        let thisGeneration = generation
        let link = CallLink.relay(config, role: .mac, meetingID: meetingID)
        current = link
        publish(.connecting)
        link.connection.stateUpdateHandler = { [weak self] state in
            guard let self, thisGeneration == self.generation else { return }
            switch state {
            case .ready:
                self.failures = 0
                self.publish(.waiting)
                self.listen(link, thisGeneration)
            case .waiting(let error), .failed(let error):
                self.scheduleRetry(problem: NetworkErrorSummary.summary(error))
            default:
                break
            }
        }
        link.start(queue: queue)
    }

    private func listen(_ link: CallLink, _ thisGeneration: Int) {
        link.receive { [weak self] read in
            guard let self, thisGeneration == self.generation else { return }
            if read.text == Relay.joinedMessage {
                self.current = nil
                self.generation += 1
                self.onJoined?(link)
                self.connect()
            } else if read.isClosed {
                self.scheduleRetry(problem: read.error.map(NetworkErrorSummary.summary) ?? "the relay closed the connection")
            } else {
                self.listen(link, thisGeneration)
            }
        }
    }

    private func scheduleRetry(problem: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        current?.cancel()
        current = nil
        generation += 1
        failures += 1
        let delay = RelayBackoff.delay(afterFailures: failures)
        publish(.retrying(problem: problem, inSeconds: Int(delay)))
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func publish(_ status: RelayStatus) {
        let handler = onStatus
        DispatchQueue.main.async { handler?(status) }
    }
}

/// Where the relay settings live: the address in user defaults, the access token in the login
/// Keychain, and the Away Calls switch in user defaults (off by default).
enum RelaySettings {
    private static let tokenAccount = "relay-token"

    static var address: String {
        get { UserDefaults.standard.string(forKey: "relayAddress") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "relayAddress") }
    }

    static var awayCallsOn: Bool {
        get { UserDefaults.standard.bool(forKey: "awayCalls") }
        set { UserDefaults.standard.set(newValue, forKey: "awayCalls") }
    }

    static func config() -> RelayConfig? {
        guard !address.isEmpty, let token = loadToken() else { return nil }
        return try? RelayConfig(address: address, token: token)
    }

    static func loadToken() -> String? {
        (try? Keychain.load(tokenAccount)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func saveToken(_ token: String) throws { try Keychain.save(Data(token.utf8), tokenAccount) }
}
