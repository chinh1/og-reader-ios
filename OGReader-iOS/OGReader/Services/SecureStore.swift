import Foundation
import Security

/// Keychain wrapper with UserDefaults fallback so secrets persist cleanly even inside LiveContainer.
final class SecureStore {
    static let shared = SecureStore()
    private let service = "com.oasisreader.app.ios.secure"
    private let fallbackDefaults = UserDefaults.standard
    private let fallbackPrefix = "secure_fallback_"

    private init() {}

    func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return fallbackDefaults.string(forKey: fallbackPrefix + key)
    }

    func put(_ key: String, _ value: String?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)

        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else {
            fallbackDefaults.removeObject(forKey: fallbackPrefix + key)
            return
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            fallbackDefaults.set(value, forKey: fallbackPrefix + key)
        } else {
            fallbackDefaults.removeObject(forKey: fallbackPrefix + key)
        }
    }
}
