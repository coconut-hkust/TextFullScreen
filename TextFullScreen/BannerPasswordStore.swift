import Foundation
import Security

/// Keeps the password for banners this device hosts in the Keychain, on this device only, rather
/// than in the app's settings file.
nonisolated enum BannerPasswordStore {
    private static let service = "TextFullScreen banner password"

    /// On the Mac the data-protection keychain needs an app signed with an application
    /// identifier. The released Mac app is signed without one, so it falls back to the login
    /// keychain there.
    private static func query(dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "host",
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

    static func load() -> String {
        for dataProtection in keychains {
            var query = query(dataProtection: dataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data {
                return String(decoding: data, as: UTF8.self)
            }
        }
        return ""
    }

    /// Saves the password, or removes it when empty.
    static func save(_ password: String) {
        for dataProtection in keychains {
            SecItemDelete(query(dataProtection: dataProtection) as CFDictionary)
        }
        guard !password.isEmpty else { return }
        for dataProtection in keychains {
            var item = query(dataProtection: dataProtection)
            item[kSecValueData as String] = Data(password.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return }
        }
    }
}
