import Foundation
import Security

/// Generic-password items under one service name. Values are small blobs the app owns:
/// the signed-in session and the preview password.
enum Keychain {
    struct Failure: Error, LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            "The keychain refused the change (status \(status))."
        }
    }

    private static func identity(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KJConfig.keychainService,
            kSecAttrAccount as String: account
        ]
    }

    static func read(_ account: String) -> Data? {
        var query = identity(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess else { return nil }
        return found as? Data
    }

    /// The keychain answered that nothing is stored under the account. False when it would not
    /// answer at all (locked, interrupted), which `read` cannot tell from an empty account.
    static func isMissing(_ account: String) -> Bool {
        SecItemCopyMatching(identity(account) as CFDictionary, nil) == errSecItemNotFound
    }

    /// Replaces whatever is stored under the account. An existing item is updated in place, in one
    /// call, so a failed write leaves the previous value rather than an empty account. (After a
    /// refresh the previous value carries a refresh token the server has already retired, so that
    /// case still ends in sign-in; a first sign-in and a code check no longer pass through empty.)
    static func write(_ data: Data, account: String) throws {
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(identity(account) as CFDictionary, changes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure(status: updated) }
        var item = identity(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func delete(_ account: String) {
        _ = SecItemDelete(identity(account) as CFDictionary)
    }
}
