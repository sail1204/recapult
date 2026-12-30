import Foundation
import Security

/// Stores cloud API keys in the macOS Keychain.
///
/// Earlier builds kept keys in UserDefaults as plain text. A key found there is
/// moved into the Keychain the first time it is read.
enum APIKeyStore {
    private static let service = "com.recapult.Recapult.api-keys"

    static func key(for account: String) -> String {
        if let stored = read(account) { return stored }
        guard let legacy = UserDefaults.standard.string(forKey: account), !legacy.isEmpty else { return "" }
        // The plain-text copy is removed only once the Keychain has the key.
        save(legacy, for: account)
        return legacy
    }

    @discardableResult
    static func save(_ key: String, for account: String) -> Bool {
        let value = Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: value] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData] = value
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        UserDefaults.standard.removeObject(forKey: account)
        return true
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: account)
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func read(_ account: String) -> String? {
        var request = query(account)
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
