import Foundation

/// How close a face must be to yours. Higher is stricter: fewer false unlocks, more "not recognized".
enum Strictness: String, CaseIterable, Identifiable {
    case relaxed, normal, strict

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relaxed: "Relaxed"
        case .normal: "Normal"
        case .strict: "Strict"
        }
    }

    /// SFace cosine similarity a frame must reach against your closest enrolled sample.
    /// OpenCV's published same-person cut-off for SFace is 0.363; these sit well above it,
    /// because a false match here unlocks the Mac.
    var threshold: Float {
        switch self {
        case .relaxed: 0.52
        case .normal: 0.60
        case .strict: 0.68
        }
    }
}

/// How firm the trackpad taps are.
enum HapticStrength: String, CaseIterable, Identifiable {
    case gentle, normal, strong
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gentle: "Gentle"
        case .normal: "Normal"
        case .strong: "Strong"
        }
    }
}

enum Settings {
    private static var d: UserDefaults { .standard }

    static var unlockEnabled: Bool {
        get { d.object(forKey: "unlockEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "unlockEnabled") }
    }

    static var requireBlink: Bool {
        get { d.object(forKey: "requireBlink") as? Bool ?? false }   // off: you asked for face alone
        set { d.set(newValue, forKey: "requireBlink") }
    }

    /// Watch with the camera while locked, and unlock when you come back without touching anything.
    static var autoScan: Bool {
        get { d.object(forKey: "autoScan") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoScan") }
    }

    /// After an unlock, keep looks of you it hasn't seen (glasses, low light) to recognize you better.
    static var learn: Bool {
        get { d.object(forKey: "learn") as? Bool ?? true }
        set { d.set(newValue, forKey: "learn") }
    }

    /// Light your face from the screen when the camera sees only darkness.
    static var lightInDark: Bool {
        get { d.object(forKey: "lightInDark") as? Bool ?? true }
        set { d.set(newValue, forKey: "lightInDark") }
    }

    /// Apple Pay's chime when you're recognized.
    static var sounds: Bool {
        get { d.object(forKey: "sounds") as? Bool ?? true }
        set { d.set(newValue, forKey: "sounds") }
    }

    /// The sound when you're recognized, and when you're not ("None" for silence). See `Sounds.choices`.
    static var soundName: String {
        get { d.string(forKey: "soundName") ?? Sounds.applePay }
        set { d.set(newValue, forKey: "soundName") }
    }

    static var failSoundName: String {
        get { d.string(forKey: "failSoundName") ?? Sounds.none }
        set { d.set(newValue, forKey: "failSoundName") }
    }

    /// 0…1.
    static var soundVolume: Double {
        get { d.object(forKey: "soundVolume") as? Double ?? 0.6 }
        set { d.set(newValue, forKey: "soundVolume") }
    }

    static var haptics: Bool {
        get { d.object(forKey: "haptics") as? Bool ?? true }
        set { d.set(newValue, forKey: "haptics") }
    }

    static var hapticStrength: HapticStrength {
        get { HapticStrength(rawValue: d.string(forKey: "hapticStrength") ?? "") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "hapticStrength") }
    }

    static var showLockScreenPopup: Bool {
        get { d.object(forKey: "showLockScreenPopup") as? Bool ?? true }
        set { d.set(newValue, forKey: "showLockScreenPopup") }
    }

    static var strictness: Strictness {
        get { Strictness(rawValue: d.string(forKey: "strictness") ?? "") ?? .normal }
        set { d.set(newValue.rawValue, forKey: "strictness") }
    }
}
