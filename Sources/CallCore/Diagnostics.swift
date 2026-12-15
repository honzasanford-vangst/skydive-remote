import Foundation

/// A short sine tone in call-audio format, for checking the Mac → Phone Mic path without a phone.
public enum TestTone {
    public static func samples(frequency: Double = 440,
                               seconds: Double = 1.5,
                               amplitude: Double = 0.3,
                               sampleRate: Double = CallAudio.sampleRate) -> [Int16] {
        let count = max(0, Int(seconds * sampleRate))
        let fade = min(count / 2, Int(0.01 * sampleRate)) // 10 ms fade in and out: no clicks
        let peak = max(0, min(1, amplitude)) * Double(Int16.max)
        return (0..<count).map { i in
            var gain = 1.0
            if fade > 0 {
                if i < fade { gain = Double(i) / Double(fade) }
                else if i >= count - fade { gain = Double(count - 1 - i) / Double(fade) }
            }
            let value = sin(2 * .pi * frequency * Double(i) / sampleRate) * peak * gain
            return Int16(value.rounded())
        }
    }
}

/// Counts what reached a playback path, without keeping any audio.
public struct AudioFlowStats: Equatable, Sendable {
    /// A packet counts as "with sound" if any sample exceeds this (about −50 dBFS).
    public static let soundThreshold: Int16 = 100

    public private(set) var packets = 0
    public private(set) var packetsWithSound = 0
    public private(set) var renderCalls = 0
    /// Render calls whose phone audio (not the test tone) had sound: shows the phone's voice
    /// actually leaves the jitter buffer, not just arrives.
    public private(set) var phoneRendersWithSound = 0

    public init() {}

    public mutating func recordPacket(_ samples: [Int16]) {
        packets += 1
        if samples.contains(where: { $0 > Self.soundThreshold || $0 < -Self.soundThreshold }) {
            packetsWithSound += 1
        }
    }

    public mutating func recordRender() { renderCalls += 1 }

    /// A render call that played the phone's audio (after the jitter buffer).
    public mutating func recordPhoneRender(_ samples: [Int16]) {
        renderCalls += 1
        if samples.contains(where: { $0 > Self.soundThreshold || $0 < -Self.soundThreshold }) {
            phoneRendersWithSound += 1
        }
    }
}

extension AudioFlowStats {
    /// One line of counts for logs and menus. Counts only: never samples or levels.
    public var summary: String {
        "packets \(packets) (\(packetsWithSound) with sound), pulls \(renderCalls) (\(phoneRendersWithSound) with phone sound)"
    }
}

/// Caps how many times a repeating event is logged, so a flapping device can't flood the log.
public struct LogBudget: Equatable, Sendable {
    public let limit: Int
    public private(set) var used = 0
    public private(set) var suppressed = 0

    public init(limit: Int) {
        precondition(limit > 0)
        self.limit = limit
    }

    /// True if this occurrence may be logged.
    public mutating func allow() -> Bool {
        if used < limit { used += 1; return true }
        suppressed += 1
        return false
    }

    public mutating func reset() { used = 0; suppressed = 0 }
}

/// The most recent distinct messages, newest last, so a later message can't hide an earlier
/// problem. Repeating a message moves it to the end instead of adding a copy.
public struct RecentMessages: Equatable, Sendable {
    public let capacity: Int
    public private(set) var items: [String] = []

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    public mutating func add(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        items.removeAll { $0 == trimmed }
        items.append(trimmed)
        if items.count > capacity { items.removeFirst(items.count - capacity) }
    }

    public mutating func removeAll() { items.removeAll() }
}
