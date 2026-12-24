import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Security

/// Types your saved password into the lock screen and presses Return.
///
/// Safety rules, taken from the projects studied:
/// - Keys go straight to the lock screen's own process (loginwindow) with `postToPid`, never to the
///   system-wide event stream, so a key can't land in another app if the screen unlocks mid-way
///   (Glance's approach).
/// - If Accessibility can say which field has focus, it must be loginwindow's secure password field,
///   with loginwindow's Apple signature checked (lieolon/face_unloc's approach).
/// - The screen must still be locked before every key. The field is cleared first, because the key
///   that woke the screen may have typed a letter into it.
/// - Typing waits while you're typing yourself, and never starts with a modifier key held.
enum PasswordTyper {
    enum Outcome: Equatable {
        case submitted
        case skipped(String)
    }

    /// Both halves of the Accessibility permission: reading the focused field, and sending keys.
    /// They can disagree: after a signing change `AXIsProcessTrusted` still said yes while macOS
    /// silently dropped every key Gaze sent, so sending keys is checked on its own.
    static var isTrusted: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    static var trustDescription: String {
        "accessibility: read \(AXIsProcessTrusted()), send keys \(CGPreflightPostEventAccess())"
    }

    static func promptForAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        _ = CGRequestPostEventAccess()
    }

    private static let interval: TimeInterval = 0.012

    /// Blocking; call off the main thread.
    static func typeIntoLockScreen() -> Outcome {
        guard isTrusted else { return .skipped("Accessibility is off for Gaze") }
        guard LockState.isLocked else { return .skipped("already unlocked") }
        guard let loginWindow = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow")
            .first?.processIdentifier, isAppleLoginWindow(pid: loginWindow)
        else { return .skipped("lock screen process not found") }

        // Make sure the password field is up. The display may still be dimmed, and about 5 seconds
        // after your last touch the lock screen folds the field away, leaving only your picture;
        // keys sent then go nowhere. A Shift tap counts as a touch and brings the field back.
        postShiftTap()
        let start = Date()
        var tappedAgain = false
        while LockState.isLockUIShowing == false {
            let waited = Date().timeIntervalSince(start)
            if waited > 3 { return .skipped("password field didn't appear") }
            if waited > 1, !tappedAgain { postShiftTap(); tappedAgain = true }   // the display may have been asleep
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.3)   // the field slides back in, and is reset as it shows

        // Don't fight you: wait until you've stopped typing and let go of modifier keys.
        let calmDeadline = Date().addingTimeInterval(2)
        while LockState.secondsSinceKeyDown < 0.8 || !heldModifiers().isEmpty {
            if Date() > calmDeadline { return .skipped("you were typing") }
            Thread.sleep(forTimeInterval: 0.05)
        }

        if let problem = focusProblem() { return .skipped(problem) }

        guard var secret = Keychain.load(.password, silently: true) else { return .skipped("no saved password") }
        defer { secret.resetBytes(in: 0..<secret.count) }
        guard let password = String(data: secret, encoding: .utf8), !password.isEmpty else {
            return .skipped("saved password unreadable")
        }

        let source = CGEventSource(stateID: .hidSystemState)
        func stillLocked() -> Bool { LockState.isLocked }
        /// A key press; with ⌘ it's wrapped in a real ⌘ down/up, which some fields need, and ⌘ is always released.
        func post(_ code: CGKeyCode, flags: CGEventFlags = []) {
            let command = flags.contains(.maskCommand)
            if command, let commandDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: true) {
                commandDown.flags = .maskCommand
                commandDown.postToPid(loginWindow)
                Thread.sleep(forTimeInterval: interval)
            }
            defer {
                if command, let commandUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false) {
                    commandUp.flags = []
                    commandUp.postToPid(loginWindow)
                    Thread.sleep(forTimeInterval: interval)
                }
            }
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return }
            down.flags = flags
            up.flags = flags
            down.postToPid(loginWindow)
            Thread.sleep(forTimeInterval: interval)
            up.postToPid(loginWindow)
            Thread.sleep(forTimeInterval: interval)
        }

        // Clear the field: ⌘→ to the end, then ⌘⌫ deletes back to the start. Both keys sit in the same
        // place on every keyboard layout.
        guard stillLocked() else { return .skipped("unlocked before typing") }
        post(CGKeyCode(kVK_RightArrow), flags: .maskCommand)
        post(CGKeyCode(kVK_Delete), flags: .maskCommand)

        // One character per event: batching long strings is where other apps lost characters.
        for character in password {
            guard stillLocked() else { return .skipped("unlocked while typing") }
            var units = Array(String(character).utf16)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return .skipped("couldn't create key events")
            }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            down.postToPid(loginWindow)
            Thread.sleep(forTimeInterval: 0.004)
            up.postToPid(loginWindow)
            Thread.sleep(forTimeInterval: interval)
            for i in units.indices { units[i] = 0 }
        }

        Thread.sleep(forTimeInterval: 0.05)
        guard stillLocked() else { return .skipped("unlocked before Return") }
        post(CGKeyCode(kVK_Return))
        return .submitted
    }

    // MARK: - Checks

    /// nil when it's safe to type. Accessibility can't always see the lock screen's focus; when it
    /// can't, `postToPid` alone still keeps the keys inside loginwindow.
    private static func focusProblem() -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.35)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        guard isAppleLoginWindow(pid: pid) else {
            return "focus is in another app (pid \(pid)), not the lock screen"
        }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        if let subrole = subrole as? String, subrole != (kAXSecureTextFieldSubrole as String) {
            return "focus isn't the password field (\(subrole))"
        }
        return nil
    }

    private static let loginWindowRequirement: SecRequirement? = {
        var requirement: SecRequirement?
        let text = "anchor apple and identifier \"com.apple.loginwindow\"" as CFString
        return SecRequirementCreateWithString(text, [], &requirement) == errSecSuccess ? requirement : nil
    }()

    /// The process is Apple's own loginwindow, checked by its code signature.
    static func isAppleLoginWindow(pid: pid_t) -> Bool {
        guard pid > 0, let requirement = loginWindowRequirement else { return false }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func heldModifiers() -> CGEventFlags {
        CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
    }

    /// Shift wakes the display without typing anything.
    private static func postShiftTap() {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Shift), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Shift), keyDown: false) else { return }
        down.type = .flagsChanged
        down.flags = .maskShift
        up.type = .flagsChanged
        up.flags = []
        down.post(tap: .cghidEventTap)
        usleep(20_000)
        up.post(tap: .cghidEventTap)
    }
}
