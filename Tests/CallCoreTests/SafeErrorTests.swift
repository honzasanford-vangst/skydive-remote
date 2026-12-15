import Foundation
import Testing
@testable import CallCore

@Suite struct SafeErrorTests {
    private let secret = "SECRET-DETAIL /Users/someone/private.txt 192.168.1.20"

    @Test func knownDomainBecomesCategoryAndCode() {
        let error = NSError(domain: NSPOSIXErrorDomain, code: 54, userInfo: [NSLocalizedDescriptionKey: secret])
        #expect(SafeError.summary(error) == "posix 54")
    }

    @Test func screenCaptureDeclineKeepsItsMeaning() {
        let error = NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801,
                            userInfo: [NSLocalizedDescriptionKey: secret])
        #expect(SafeError.summary(error) == "screen-capture -3801 (permission declined)")
    }

    @Test func unknownDomainIsNotEchoed() {
        let error = NSError(domain: "com.example.\(secret)", code: 7, userInfo: [NSLocalizedDescriptionKey: secret])
        #expect(SafeError.summary(error) == "other 7")
    }

    @Test(arguments: [
        NSError(domain: NSOSStatusErrorDomain, code: -10_851, userInfo: [NSLocalizedDescriptionKey: "SECRET-DETAIL"]),
        NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSFilePathErrorKey: "/Users/someone/SECRET-DETAIL"]),
        NSError(domain: "com.apple.coreaudio.avfaudio", code: -50, userInfo: ["detail": "SECRET-DETAIL"]),
    ])
    func neverContainsDescriptionsOrUserInfo(_ error: NSError) {
        let text = SafeError.summary(error)
        #expect(!text.contains("SECRET"))
        #expect(!text.contains("/Users"))
        #expect(text.contains(String(error.code)))
    }

    @Test func swiftErrorsAreSummarisedWithoutTheirText() {
        struct Leaky: Error, CustomStringConvertible { var description: String { "SECRET-DETAIL" } }
        let text = SafeError.summary(Leaky())
        #expect(text.hasPrefix("other "))
        #expect(!text.contains("SECRET"))
    }

    @Test func phoneTextIsReducedToItsSize() {
        #expect(SafeError.receivedText(byteCount: 42) == "status message (42 bytes)")
        #expect(SafeError.receivedText(byteCount: -1) == "status message (0 bytes)")
    }
}
