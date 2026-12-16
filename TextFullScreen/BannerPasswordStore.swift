import Foundation
import Security

/// Keeps the password for Join Devices in the Keychain, on this device only, rather than in the
/// app's settings file.
nonisolated enum BannerPasswordStore {
    private static let service = "TextFullScreen banner password"

    /// Result of reading the saved password, distinguishing a missing item from a Keychain error
    /// (such as a locked keychain or a cancelled macOS access prompt) so failures never overwrite
    /// an existing saved password.
    enum LoadResult: Equatable, Sendable {
        case found(String)
        case notFound
        case failed(OSStatus)
    }

    /// On the Mac the data-protection keychain needs an app signed with an application
    /// identifier. The released Mac app is signed without one, so it falls back to the login
    /// keychain there.
    private static func query(dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "host",
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
        ]
        #if os(macOS)
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        #endif
        return query
    }

    private static var keychains: [Bool] {
        #if os(macOS)
        [true, false]
        #else
        [true]
        #endif
    }

    static func load() -> LoadResult {
        var firstError: OSStatus?
        for dataProtection in keychains {
            var query = query(dataProtection: dataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data {
                return .found(String(decoding: data, as: UTF8.self))
            }
            if status != errSecItemNotFound && status != errSecMissingEntitlement && firstError == nil {
                firstError = status
            }
        }
        if let firstError { return .failed(firstError) }
        return .notFound
    }

    /// Removes any saved password from the Keychain.
    static func delete() {
        for dataProtection in keychains {
            SecItemDelete(query(dataProtection: dataProtection) as CFDictionary)
        }
    }

    /// Saves the password, or removes it when empty. Returns true if the Keychain operation succeeded.
    @discardableResult
    static func save(_ password: String) -> Bool {
        delete()
        guard !password.isEmpty else { return true }
        for dataProtection in keychains {
            var item = query(dataProtection: dataProtection)
            item[kSecValueData as String] = Data(password.utf8)
            // kSecAttrAccessible applies to the data-protection keychain (iOS and signed Mac apps)
            if dataProtection {
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return true }
        }
        return false
    }
}
