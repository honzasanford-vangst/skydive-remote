import AppKit
import ApplicationServices

/// Only inspect the Session menu of the local Skydive process.
enum SkydiveKeys {
    static let appURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/skydive/Skydive.app")
    static let skydiveBundleID = "com.openai.sky.dive"

    static var runningSkydive: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: skydiveBundleID)
            .first { !$0.isTerminated }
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
