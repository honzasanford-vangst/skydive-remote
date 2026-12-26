import CoreGraphics
import Foundation

enum DesktopSession {
    static var unlocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              (session[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue == true
        else { return false }
        // macOS omits the lock flag on an unlocked desktop.
        guard let value = session["CGSSessionScreenIsLocked"] else { return true }
        return (value as? NSNumber)?.boolValue == false
    }
}
