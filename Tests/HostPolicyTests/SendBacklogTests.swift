import HostPolicy
import Testing

@Suite struct SendBacklogTests {
    @Test func dropsMediaUntilMostOfTheBacklogIsSent() {
        var backlog = SendBacklog()
        backlog.queued(SendBacklog.high)
        #expect(!backlog.isCongested)
        backlog.queued(1)
        #expect(backlog.isCongested)
        var caughtUp = backlog.sent(SendBacklog.high - SendBacklog.low)
        #expect(!caughtUp)
        #expect(backlog.isCongested)
        caughtUp = backlog.sent(2)
        #expect(caughtUp)
        #expect(!backlog.isCongested)
    }

    @Test func aFastLinkNeverReportsCatchingUp() {
        var backlog = SendBacklog()
        backlog.queued(1_000)
        let caughtUp = backlog.sent(1_000)
        #expect(!caughtUp)
        #expect(backlog.bytes == 0)
    }
}
