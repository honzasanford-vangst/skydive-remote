import Foundation
import Testing
@testable import CallCore

@Suite struct RelayTests {
    let token = "abcdefghijklmnop0123"

    @Test func meetingIDIsStableHexAndPerKey() throws {
        let a = try PairingKey(bytes: Data(repeating: 1, count: 32))
        let b = try PairingKey(bytes: Data(repeating: 2, count: 32))
        let id = Relay.meetingID(for: a)
        #expect(id.count == 64)
        #expect(id.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(id == Relay.meetingID(for: a))
        #expect(id != Relay.meetingID(for: b))
    }

    @Test func meetingIDDoesNotContainTheKey() throws {
        let key = try PairingKey(bytes: Data(repeating: 0xAB, count: 32))
        #expect(!Relay.meetingID(for: key).contains("abab"))
    }

    @Test func headersCarryRoleMeetingTokenAndVersion() {
        let headers = Relay.headers(role: .phone, meetingID: "m", token: token)
        #expect(headers.map(\.0) == ["X-Relay-Version", "X-Relay-Token", "X-Relay-Meeting", "X-Relay-Role"])
        #expect(headers.map(\.1) == ["1", token, "m", "phone"])
    }

    @Test func bareHostBecomesSecureMeetURL() throws {
        let config = try RelayConfig(address: " relay.example.com ", token: token)
        #expect(config.url.absoluteString == "wss://relay.example.com/meet")
        #expect(config.displayAddress == "relay.example.com")
    }

    @Test func httpsAndExplicitPathAreAccepted() throws {
        #expect(try RelayConfig(address: "https://r.example.com", token: token).url.absoluteString == "wss://r.example.com/meet")
        #expect(try RelayConfig(address: "wss://r.example.com:8443/meet", token: token).url.absoluteString == "wss://r.example.com:8443/meet")
    }

    @Test func plainWebSocketOnlyForLoopback() throws {
        #expect(try RelayConfig(address: "ws://127.0.0.1:9000", token: token).url.absoluteString == "ws://127.0.0.1:9000/meet")
        #expect(throws: RelayConfigError.insecureAddress) { try RelayConfig(address: "ws://relay.example.com", token: token) }
    }

    @Test func rejectsBadAddresses() {
        for address in ["", "wss://", "ftp://relay.example.com", "wss://relay.example.com/other",
                        "wss://relay.example.com/meet?x=1", "wss://user@relay.example.com"] {
            #expect(throws: RelayConfigError.badAddress) { try RelayConfig(address: address, token: token) }
        }
    }

    @Test func rejectsBadTokens() {
        for bad in ["short", String(repeating: "a", count: 257), "has space in it 12345", "quote\"in-token-12345"] {
            #expect(throws: RelayConfigError.badToken) { try RelayConfig(address: "relay.example.com", token: bad) }
        }
    }
}
