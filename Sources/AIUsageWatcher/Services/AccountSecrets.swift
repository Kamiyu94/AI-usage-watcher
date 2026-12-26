import Foundation
import Security

/// Only for the legacy, user-supplied setting. New logins stay in WebKit or the CLI.
protocol AccountSecrets {
    func read(_ key: AccountID) throws -> String
    func write(_ value: String?, for key: AccountID) throws
}

struct KeychainSecrets: AccountSecrets {
    private func query(_ key: AccountID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.krislu.AIUsageWatcher.account",
         kSecAttrAccount as String: key.id]
    }

    func read(_ key: AccountID) throws -> String {
        var attributes = query(key)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return value
    }

    func write(_ value: String?, for key: AccountID) throws {
        let q = query(key)
        var status: OSStatus
        if let value, !value.isEmpty {
            let data = [kSecValueData as String: Data(value.utf8)]
            status = SecItemUpdate(q as CFDictionary, data as CFDictionary)
            if status == errSecItemNotFound {
                var added = q.merging(data) { _, new in new }
                added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(added as CFDictionary, nil)
            }
        } else {
            status = SecItemDelete(q as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
