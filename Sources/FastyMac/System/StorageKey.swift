import CryptoKit
import Foundation
import Security

/// The key that encrypts Fasty's memory file and task list (MEMORY_AND_PLAN_REVIEW: "stored
/// encrypted on the Mac"). Made once, kept in the Keychain, never leaves this Mac. Nil if the
/// Keychain refuses: then memory lasts only until Fasty quits. The bench reads it (never makes
/// one) for the repeat rate over the sealed task list.
public enum MemoryKey {
    static let account = "memory-key"
    static let service = "dev.fasty.Fasty"

    /// The key, made and stored the first time.
    public static func load() -> SymmetricKey? {
        if let k = read() { return k }
        guard lookup().status == errSecItemNotFound else { return nil }
        let k = SymmetricKey(size: .bits256)
        let data = k.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: account, kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? k : nil
    }

    /// The key if one is stored; never makes one.
    public static func read() -> SymmetricKey? {
        let (status, data) = lookup()
        guard status == errSecSuccess, let d = data, d.count == 32 else { return nil }
        return SymmetricKey(data: d)
    }

    /// This process shows no Keychain question from here on: an item it may not read without one
    /// is not read. For a run with nobody at the Mac.
    public static func neverAsk() { _ = SecKeychainSetUserInteractionAllowed(false) }

    private static func lookup() -> (status: OSStatus, data: Data?) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        let found = SecItemCopyMatching(query as CFDictionary, &out)
        return (found, out as? Data)
    }
}
