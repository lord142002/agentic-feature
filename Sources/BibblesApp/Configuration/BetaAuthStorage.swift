import Auth
import Foundation
import LocalAuthentication
import Security

/// Noninteractive beta session storage. Never unlocks the login Keychain or
/// asks the user to authorize an old build's item; never falls back to plaintext.
struct BetaAuthStorage: AuthLocalStorage {
    let service: String
    var keychain: any BetaKeychainAccess = SystemBetaKeychain()

    func query(key: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecUseAuthenticationContext as String: context]
    }

    func retrieve(key: String) throws -> Data? {
        var query = query(key: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = keychain.read(query)
        switch status {
        case errSecSuccess: return data
        case errSecItemNotFound, errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            // No usable session: show sign-in instead of a Keychain dialog.
            return nil
        default: throw StorageError(status: status)
        }
    }

    func store(key: String, value: Data) throws {
        let base = query(key: key)
        var attributes = base
        attributes[kSecValueData as String] = value
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = keychain.add(attributes)
        if status == errSecDuplicateItem {
            // Update only our scoped item. Never delete another build's session
            // to work around its ACL, and report persistence failures to Auth.
            try check(keychain.update(base, value: value))
        } else {
            try check(status)
        }
    }

    func remove(key: String) throws {
        let status = keychain.remove(query(key: key))
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw StorageError(status: status) }
    }

    struct StorageError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Bibbles couldn't securely save or access this beta's sign-in session. Unlock your login Keychain and try signing in again."
        }
    }
}

protocol BetaKeychainAccess: Sendable {
    func read(_ query: [String: Any]) -> (OSStatus, Data?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], value: Data) -> OSStatus
    func remove(_ query: [String: Any]) -> OSStatus
}

private struct SystemBetaKeychain: BetaKeychainAccess {
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }
    func update(_ query: [String: Any], value: Data) -> OSStatus {
        SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
    }
    func remove(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}
