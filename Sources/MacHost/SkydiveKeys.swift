import AppKit
import CoreGraphics

/// Finds Skydive and presses its two documented shortcuts. HostPolicy.SkydiveStart decides when.
///
/// Posting key events needs the user to grant this helper Accessibility in System Settings. The
/// helper only checks it (CGPreflightPostEventAccess) and never prompts for or changes it.
enum SkydiveKeys {
    /// The ChatGPT app, identified by its install location (system or user Applications folder);
    /// its bundle ID is read at run time.
    static let chatGPTAppPaths = [
        "/Applications/ChatGPT.app",
        (NSHomeDirectory() as NSString).appendingPathComponent("Applications/ChatGPT.app"),
    ]

    /// Skydive runs as its own app (not documented, so an update could change it).
    static let skydiveBundleID = "com.openai.sky.dive"

    static var runningSkydive: NSRunningApplication? { running(skydiveBundleID) }

    static var runningChatGPT: NSRunningApplication? {
        chatGPTAppPaths.lazy.compactMap { Bundle(path: $0)?.bundleIdentifier }.first.flatMap(running)
    }

    private static func running(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    private static let dKey: CGKeyCode = 2
    private static let space: CGKeyCode = 49

    /// ⌃Space, Skydive's default shortcut. It works from any app.
    static func pressOpenSkydive() { press(space, flags: .maskControl) }

    /// ⌘D. Reaches the front app, so only use it while Skydive is in front.
    static func pressVoice() { press(dKey, flags: .maskCommand) }

    private static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }
}
