import Foundation
import Network

/// One call's byte pipe: a direct TCP connection (home network) or a WebSocket through the relay
/// (away). Both carry the same length-prefixed stream, so the handshake and encryption code above
/// doesn't care which one it is.
public final class CallLink: @unchecked Sendable {
    public enum Kind: Sendable { case direct, relay }

    /// What one read delivered. A read can carry bytes and also report the end of the link.
    public struct Read: Sendable {
        public var bytes: Data?
        public var text: String?
        public var isClosed = false
        public var error: NWError?
    }

    public let kind: Kind
    public let connection: NWConnection
    private var started = false

    public init(kind: Kind, connection: NWConnection) {
        self.kind = kind
        self.connection = connection
    }

    /// Direct TCP with fast keepalive, as used on the home network.
    public static func direct(host: String, port: UInt16) -> CallLink {
        CallLink(kind: .direct, connection: NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: tcpParameters()))
    }

    /// A WebSocket to the relay, carrying the relay headers for this role and meeting.
    public static func relay(_ config: RelayConfig, role: Relay.Role, meetingID: String) -> CallLink {
        let tls: NWProtocolTLS.Options? = config.url.scheme == "wss" ? NWProtocolTLS.Options() : nil
        let parameters = NWParameters(tls: tls, tcp: tcpOptions())
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = StreamFraming.maxBlobSize + 64
        webSocket.setAdditionalHeaders(Relay.headers(role: role, meetingID: meetingID, token: config.token))
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        return CallLink(kind: .relay, connection: NWConnection(to: .url(config.url), using: parameters))
    }

    public static func tcpParameters() -> NWParameters {
        NWParameters(tls: nil, tcp: tcpOptions())
    }

    static func tcpOptions() -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        return tcp
    }

    /// Starts the connection once; later calls do nothing (a relay link is started before the
    /// call takes it over).
    public func start(queue: DispatchQueue) {
        guard !started else { return }
        started = true
        connection.start(queue: queue)
    }

    public func send(_ bytes: Data, completion: @escaping @Sendable (NWError?) -> Void) {
        switch kind {
        case .direct:
            connection.send(content: bytes, completion: .contentProcessed(completion))
        case .relay:
            let context = NWConnection.ContentContext(
                identifier: "call", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
            connection.send(content: bytes, contentContext: context, isComplete: true,
                            completion: .contentProcessed(completion))
        }
    }

    /// Reads once; call again from the handler for the next read.
    public func receive(_ handler: @escaping @Sendable (Read) -> Void) {
        switch kind {
        case .direct:
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, isComplete, error in
                handler(Read(bytes: data, isClosed: isComplete || error != nil, error: error))
            }
        case .relay:
            connection.receiveMessage { data, context, _, error in
                var read = Read(error: error)
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata
                switch metadata?.opcode {
                case .binary?: read.bytes = data
                case .text?: read.text = data.flatMap { String(data: $0, encoding: .utf8) }
                case .close?: read.isClosed = true
                default: break
                }
                if error != nil || context?.isFinal == true { read.isClosed = true }
                handler(read)
            }
        }
    }

    /// Ends the link after anything already queued has been sent, then cancels.
    public func finish(queue: DispatchQueue) {
        let connection = self.connection
        switch kind {
        case .direct:
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        case .relay:
            let close = NWProtocolWebSocket.Metadata(opcode: .close)
            close.closeCode = .protocolCode(.normalClosure)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [close])
            connection.send(content: nil, contentContext: context, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
        queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
    }

    public func cancel() { connection.cancel() }
}
