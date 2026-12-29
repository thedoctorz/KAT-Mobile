import Foundation
import CryptoKit
import Security

/// At-rest encryption for the saved session, matching the Android app's "session stored encrypted
/// (AES-GCM, key in the Keystore)". The symmetric key is generated once and held in the iOS
/// Keychain (device-only, available after first unlock), so the key never leaves the device and the
/// session files on disk are ciphertext.
enum Vault {
    private static let account = "kat.session.key.v1"
    private static let service = "io.karazajac.katmobile"

    /// Encrypt `plaintext`; the returned blob is the AES-GCM combined box (nonce + ciphertext + tag).
    static func seal(_ plaintext: Data) -> Data? {
        guard let key = key() else { return nil }
        return try? AES.GCM.seal(plaintext, using: key).combined
    }

    /// Decrypt a blob produced by `seal`.
    static func open(_ box: Data) -> Data? {
        guard let key = key(), let sealed = try? AES.GCM.SealedBox(combined: box) else { return nil }
        return try? AES.GCM.open(sealed, using: key)
    }

    // MARK: Keychain-held key

    private static func key() -> SymmetricKey? {
        if let existing = load() { return existing }
        let fresh = SymmetricKey(size: .bits256)
        return store(fresh) ? fresh : nil
    }

    private static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func load() -> SymmetricKey? {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return SymmetricKey(data: data)
    }

    private static func store(_ key: SymmetricKey) -> Bool {
        let raw = key.withUnsafeBytes { Data($0) }
        var q = baseQuery()
        q[kSecValueData as String] = raw
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(q as CFDictionary)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
