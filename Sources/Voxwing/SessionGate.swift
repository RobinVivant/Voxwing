import AppKit
import CoreGraphics

/// Power, active login session and screen authentication are independent.
/// Missing or inconclusive console state never authorizes a background action.
struct SessionGate {
    var sleeping = false
    var signedOutOfConsole = false
    var screenLock = false

    static func canUseConsole(_ state: [String: Any]?) -> Bool {
        guard let state, state["kCGSSessionOnConsoleKey"] as? Bool == true,
              state["kCGSessionLoginDoneKey"] as? Bool == true else { return false }
        return state["CGSSessionScreenIsLocked"] as? Bool != true
    }

    var blocked: Bool {
        sleeping || signedOutOfConsole || screenLock
            || !Self.canUseConsole(CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    mutating func receive(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: signedOutOfConsole = true
        case NSWorkspace.sessionDidBecomeActiveNotification: signedOutOfConsole = false
        case .init("com.apple.screenIsLocked"): screenLock = true
        case .init("com.apple.screenIsUnlocked"): screenLock = false
        default: break
        }
    }
}
