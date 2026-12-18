import Foundation
import Security

/// 凭据存储。优先 Keychain，失败时降级到 UserDefaults（模拟器/无签名环境）。
struct CredentialStore {
    private static let service = "com.dylan.longbridgeisland"
    private static let account = "lb-token"

    static func save(_ creds: LBCredentials) {
        guard let data = try? JSONEncoder().encode(creds) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)

        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attrs as CFDictionary, nil)

        if status != errSecSuccess {
            UserDefaults.standard.set(data, forKey: "lb-token-fallback")
        }
    }

    static func load() -> LBCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let creds = try? JSONDecoder().decode(LBCredentials.self, from: data) {
            return creds
        }
        if let data = UserDefaults.standard.data(forKey: "lb-token-fallback"),
           let creds = try? JSONDecoder().decode(LBCredentials.self, from: data) {
            return creds
        }
        return nil
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "lb-token-fallback")
    }
}
