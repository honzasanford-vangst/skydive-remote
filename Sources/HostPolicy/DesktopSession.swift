import Foundation

public enum DesktopSession {
    /// An unlocked session can omit the lock flag. A missing console or an
    /// unexpected flag means we cannot confirm the desktop is available.
    public static func callRefusal(onConsole: Any?, locked: Any?) -> String? {
        let unavailable = "Your Mac’s desktop is unavailable. Sign in and call again."
        guard (onConsole as? NSNumber)?.boolValue == true else { return unavailable }
        guard let locked else { return nil }
        guard let flag = locked as? NSNumber else { return unavailable }
        return flag.boolValue ? "Your Mac is locked. Unlock it and call again." : nil
    }
}
