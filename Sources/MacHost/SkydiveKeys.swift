import AppKit
import ApplicationServices

/// Finds Skydive and uses its Session menu for voice. HostPolicy.SkydiveStart decides when.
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

    private static let space: CGKeyCode = 49

    /// ⌃Space, Skydive's default shortcut. It works from any app.
    static func pressOpenSkydive() { press(space, flags: .maskControl) }

    private static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func title(_ element: AXUIElement) -> String? {
        attribute(element, kAXTitleAttribute) as? String
    }

    /// nil means the menu is not ready. Never send a toggle in that case.
    static func voiceActive(_ app: NSRunningApplication, startIfOff: Bool = false) -> Bool? {
        let target = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(target, 0.15)
        guard let bar = attribute(target, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let session = children(bar as! AXUIElement).first(where: { title($0) == "Session" }),
              let menu = children(session).first else { return nil }
        let items = children(menu)
        if items.contains(where: { title($0) == "Stop Voice" }) { return true }
        guard let start = items.first(where: { title($0) == "Start Voice" }),
              attribute(start, kAXEnabledAttribute) as? Bool == true else { return nil }
        if startIfOff && app.isActive && title(start) == "Start Voice" {
            let result = AXUIElementPerformAction(start, kAXPressAction as CFString)
            AppDelegate.logger.notice("Skydive Start Voice accessibility result: \(result.rawValue)")
        }
        return false
    }
}
