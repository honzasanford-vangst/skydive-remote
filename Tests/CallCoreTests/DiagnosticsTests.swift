import Testing
@testable import CallCore

@Suite struct TestToneTests {
    @Test func lengthAndLevelMatchTheRequest() {
        let tone = TestTone.samples(frequency: 440, seconds: 1.5, amplitude: 0.3)
        #expect(tone.count == Int(1.5 * CallAudio.sampleRate))
        let peak = tone.map { abs(Int($0)) }.max() ?? 0
        #expect(peak > 9_000 && peak <= Int(0.3 * Double(Int16.max)) + 1)
    }

    @Test func fadesInAndOutWithoutAClick() {
        let tone = TestTone.samples(seconds: 0.5)
        #expect(tone.first == 0)
        #expect(abs(Int(tone.last ?? 99)) <= 1)
    }

    @Test func isAudibleThroughTheFlowCounter() {
        var stats = AudioFlowStats()
        var packetizer = AudioPacketizer()
        for packet in packetizer.push(TestTone.samples(seconds: 0.2)) { stats.recordPacket(packet.samples) }
        #expect(stats.packets == 10)                // 0.2 s = 10 × 20 ms packets
        #expect(stats.packetsWithSound == 10)
    }

    @Test func clampsOddInputs() {
        #expect(TestTone.samples(seconds: 0).isEmpty)
        #expect(TestTone.samples(seconds: -1).isEmpty)
        let loud = TestTone.samples(seconds: 0.1, amplitude: 5)
        #expect(loud.allSatisfy { $0 != Int16.min })
    }
}

@Suite struct AudioFlowStatsTests {
    @Test func silenceIsCountedButNotAsSound() {
        var stats = AudioFlowStats()
        stats.recordPacket([Int16](repeating: 0, count: 480))
        stats.recordPacket([Int16](repeating: 50, count: 480))     // below the threshold
        stats.recordPacket([0, 0, -2_000, 0])
        stats.recordRender()
        #expect(stats.packets == 3)
        #expect(stats.packetsWithSound == 1)
        #expect(stats.renderCalls == 1)
    }

    @Test func phoneRendersWithSoundCountOnlyAudibleOutput() {
        var stats = AudioFlowStats()
        stats.recordPhoneRender([Int16](repeating: 0, count: 512))   // jitter buffer gave silence
        stats.recordPhoneRender([0, 3_000, -3_000])                  // the phone's voice came out
        stats.recordRender()                                          // a tone render
        #expect(stats.renderCalls == 3)
        #expect(stats.phoneRendersWithSound == 1)
    }

    @Test func jitterBufferPassesThePhonesSoundThrough() {
        // Packets with sound, in order, come out of the jitter buffer with sound once it has started.
        var buffer = JitterBuffer()
        var packetizer = AudioPacketizer()
        for packet in packetizer.push(TestTone.samples(seconds: 0.2)) { buffer.insert(packet) }
        var stats = AudioFlowStats()
        for _ in 0..<10 { stats.recordPhoneRender(buffer.pop()) }
        #expect(stats.phoneRendersWithSound >= 5)
    }
}

@Suite struct LoggingHelpersTests {
    @Test func summaryHasCountsOnly() {
        var stats = AudioFlowStats()
        stats.recordPacket([0, 2_000])
        stats.recordPhoneRender([0, 2_000])
        #expect(stats.summary == "packets 1 (1 with sound), pulls 1 (1 with phone sound)")
        #expect(!stats.summary.contains("2000"))
    }

    @Test func budgetStopsAtTheLimitAndCountsTheRest() {
        var budget = LogBudget(limit: 2)
        let results = (0..<4).map { _ in budget.allow() }
        #expect(results == [true, true, false, false])
        #expect(budget.suppressed == 2)
        budget.reset()
        let afterReset = budget.allow()
        #expect(afterReset)
        #expect(budget.suppressed == 0)
    }
}

@Suite struct RecentMessagesTests {
    @Test func aLaterMessageDoesNotHideAnEarlierProblem() {
        var messages = RecentMessages(capacity: 4)
        messages.add("Couldn't start audio output to Phone Mic.")
        messages.add("Skydive didn't open.")
        #expect(messages.items == ["Couldn't start audio output to Phone Mic.", "Skydive didn't open."])
    }

    @Test func repeatsMoveToTheEndAndOldestDropsWhenFull() {
        var messages = RecentMessages(capacity: 2)
        messages.add("a")
        messages.add("b")
        messages.add("a")
        #expect(messages.items == ["b", "a"])
        messages.add("c")
        #expect(messages.items == ["a", "c"])
    }

    @Test func blankMessagesAreIgnored() {
        var messages = RecentMessages(capacity: 2)
        messages.add("  \n")
        #expect(messages.items.isEmpty)
    }
}
