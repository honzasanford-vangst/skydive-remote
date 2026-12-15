import Foundation

/// Log-safe summaries of errors and untrusted text: a fixed category plus a numeric code, never
/// the system's own description, user-info, paths or anything a peer sent.
public enum SafeError {
    /// Fixed category words for known error domains. Unknown domains become "other", so a
    /// domain string itself is never logged.
    static let categories: [String: String] = [
        NSPOSIXErrorDomain: "posix",
        NSOSStatusErrorDomain: "osstatus",
        NSCocoaErrorDomain: "cocoa",
        "com.apple.ScreenCaptureKit.SCStreamErrorDomain": "screen-capture",
        "com.apple.coreaudio.avfaudio": "audio-engine",
    ]

    /// Known codes with a fixed meaning worth keeping for diagnosis.
    static let knownCodes: [String: [Int: String]] = [
        "screen-capture": [-3801: "permission declined"],
    ]

    /// e.g. "screen-capture -3801 (permission declined)", "posix 54", "other 3".
    public static func summary(_ error: Error) -> String {
        let ns = error as NSError
        let category = categories[ns.domain] ?? "other"
        var text = "\(category) \(ns.code)"
        if let meaning = knownCodes[category]?[ns.code] { text += " (\(meaning))" }
        return text
    }

    /// For text received from the phone: only its size is logged.
    public static func receivedText(byteCount: Int) -> String {
        "status message (\(max(0, byteCount)) bytes)"
    }
}
