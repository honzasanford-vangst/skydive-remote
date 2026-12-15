import CallCore
import Foundation
import Testing
@testable import HostPolicy

@Suite struct AddressPolicyTests {
    @Test(arguments: [
        [10, 0, 0, 5], [172, 16, 0, 1], [172, 31, 255, 254], [192, 168, 1, 20],
        [169, 254, 3, 4], [127, 0, 0, 1], [100, 64, 0, 1], [100, 127, 255, 255],
    ] as [[UInt8]])
    func allowsHomeAndLinkLocalIPv4(_ address: [UInt8]) {
        #expect(AddressPolicy.isAllowed(ipv4: address))
    }

    @Test(arguments: [
        [8, 8, 8, 8], [172, 15, 0, 1], [172, 32, 0, 1], [192, 169, 0, 1],
        [100, 63, 255, 255], [100, 128, 0, 1], [1, 1, 1, 1], [0, 0, 0, 0],
    ] as [[UInt8]])
    func refusesPublicIPv4(_ address: [UInt8]) {
        #expect(!AddressPolicy.isAllowed(ipv4: address))
    }

    @Test func refusesMalformedLengths() {
        #expect(!AddressPolicy.isAllowed(ipv4: [192, 168, 1]))
        #expect(!AddressPolicy.isAllowed(ipv6: [UInt8](repeating: 0, count: 15)))
    }

    private func v6(_ prefix: [UInt8], last: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 16)
        for (i, x) in prefix.enumerated() { b[i] = x }
        for (i, x) in last.enumerated() { b[16 - last.count + i] = x }
        return b
    }

    @Test func ipv6Rules() {
        #expect(AddressPolicy.isAllowed(ipv6: v6([], last: [1])))              // ::1
        #expect(AddressPolicy.isAllowed(ipv6: v6([0xFE, 0x80])))               // fe80::
        #expect(AddressPolicy.isAllowed(ipv6: v6([0xFE, 0xBF])))               // fe80::/10 upper
        #expect(AddressPolicy.isAllowed(ipv6: v6([0xFD, 0x12])))               // ULA fd..
        #expect(AddressPolicy.isAllowed(ipv6: v6([0xFC, 0x00])))               // ULA fc..
        #expect(!AddressPolicy.isAllowed(ipv6: v6([0xFE, 0xC0])))              // fec0 (old site-local)
        #expect(!AddressPolicy.isAllowed(ipv6: v6([0x20, 0x01, 0x0D, 0xB8]))) // global
        #expect(!AddressPolicy.isAllowed(ipv6: v6([])))                        // ::
    }

    @Test func ipv4MappedFollowsIPv4Rules() {
        let mappedPrivate: [UInt8] = [0,0,0,0, 0,0,0,0, 0,0,0xFF,0xFF, 192,168,1,20]
        let mappedPublic: [UInt8] = [0,0,0,0, 0,0,0,0, 0,0,0xFF,0xFF, 8,8,8,8]
        #expect(AddressPolicy.isAllowed(ipv6: mappedPrivate))
        #expect(!AddressPolicy.isAllowed(ipv6: mappedPublic))
    }
}

@Suite struct PendingHandshakesTests {
    @Test func evictsOldestWhenFull() {
        var pending = PendingHandshakes<Int>(capacity: 3)
        let first = [pending.insert(1), pending.insert(2), pending.insert(3)]
        #expect(first == [nil, nil, nil])
        let evicted = pending.insert(4)   // a newcomer (e.g. your phone) always gets a slot
        #expect(evicted == 1)
        #expect(pending.count == 3)
        #expect(!pending.contains(1))
        let next = pending.insert(5)
        #expect(next == 2)
    }

    @Test func removeFreesASlotAndDuplicatesAreIgnored() {
        var pending = PendingHandshakes<Int>(capacity: 2)
        _ = pending.insert(1)
        _ = pending.insert(2)
        let removed = pending.remove(1)
        let removedAgain = pending.remove(1)
        #expect(removed && !removedAgain)
        let a = pending.insert(3)
        let duplicate = pending.insert(3)
        #expect(a == nil && duplicate == nil)
        #expect(pending.count == 2)
    }

    @Test func removeAllReturnsOldestFirst() {
        var pending = PendingHandshakes<Int>(capacity: 4)
        for i in [7, 8, 9] { _ = pending.insert(i) }
        let all = pending.removeAll()
        #expect(all == [7, 8, 9])
        #expect(pending.count == 0)
    }
}
