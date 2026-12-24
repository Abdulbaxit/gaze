import AppKit
import CoreGraphics
import notify

/// Reads whether the screen is locked. The notifications only *suggest* a change (anyone can post
/// them); the session dictionary is the real answer, so every decision checks it.
enum LockState {
    /// Locks the screen the same way ⌃⌘Q does.
    static func lockNow() {
        typealias LockNow = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(symbol, to: LockNow.self)()
        } else {
            Log.info("couldn't lock from Gaze; use ⌃⌘Q")
        }
    }

    static var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// True when the lock screen's password field is on screen (not dimmed or asleep).
    /// nil when macOS doesn't say.
    static var isLockUIShowing: Bool? {
        var token: Int32 = 0
        guard notify_register_check("com.apple.sessionagent.screenLockUIIsShowing", &token) == NOTIFY_STATUS_OK
        else { return nil }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return nil }
        return state != 0
    }

    /// Seconds since any key, click, trackpad or mouse input, including input at the lock screen.
    static var secondsSinceInput: Double {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }

    static var secondsSinceKeyDown: Double {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }
}
