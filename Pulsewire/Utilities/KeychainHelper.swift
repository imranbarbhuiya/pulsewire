import Foundation
import Security

final class KeychainHelper: Sendable {
    static let shared = KeychainHelper()
    private let service = "Pulsewire"

    func store(key: String, value: String) throws {
        try store(key: key, value: value, accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }

    /// Stores a value with an explicit device-only accessibility policy.
    /// Receiver management tokens use `WhenUnlocked` because they are only
    /// needed while the owner is actively managing the receiver.
    func store(key: String, value: String, accessibility: CFString) throws {
        let query = query(key)
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrAccessible as String] = accessibility
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func retrieve(key: String) throws -> String? {
        var item = query(key)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return value
    }

    func delete(key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw KeychainError(status: status) }
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "Keychain is unavailable (\(status)). Unlock your device and try again." }
}
