import Foundation
import OpenDirectory
import Security

/// Gaze's two secrets live in your login keychain: your Mac password and your face template.
/// Only Gaze's own signature can read them without a prompt (the keychain's per-app access list).
enum Keychain {
    enum Item: String {
        case password = "mac-password"
        case face = "face-template"

        var label: String {
            switch self {
            case .password: "Gaze – Mac password"
            case .face: "Gaze – face template"
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let status: OSStatus
        var description: String {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        }
    }

    private static let service = "io.github.abdulbaxit.gaze"

    private static func baseQuery(_ item: Item) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
        ]
    }

    static func save(_ data: Data, as item: Item) throws {
        SecItemDelete(baseQuery(item) as CFDictionary)
        var add = baseQuery(item)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = item.label
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// Reads an item. With `silently`, the keychain is never allowed to show a prompt: behind the
    /// lock screen nobody could answer it, so a prompt would only hang the unlock.
    static func load(_ item: Item, silently: Bool = false) -> Data? {
        var query = baseQuery(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if silently { SecKeychainSetUserInteractionAllowed(false) }
        defer { if silently { SecKeychainSetUserInteractionAllowed(true) } }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess && status != errSecItemNotFound {
            Log.info("keychain read \(item.rawValue) failed: \(Failure(status: status))")
        }
        return status == errSecSuccess ? result as? Data : nil
    }

    /// Whether Gaze can actually read the item's contents without a prompt. An item saved by a build
    /// signed differently is listed but can't be read.
    static func canRead(_ item: Item) -> Bool {
        guard var data = load(item, silently: true) else { return false }
        data.resetBytes(in: 0..<data.count)
        return true
    }

    static func has(_ item: Item) -> Bool {
        var query = baseQuery(item)
        query[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ item: Item) {
        SecItemDelete(baseQuery(item) as CFDictionary)
    }

    /// Checks `password` against your macOS account before Gaze saves it, so a typo can't be saved
    /// and then typed into the lock screen over and over.
    static func isMacPassword(_ password: String) -> Bool {
        do {
            let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes))
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
            try record.verifyPassword(password)
            return true
        } catch {
            return false
        }
    }
}
