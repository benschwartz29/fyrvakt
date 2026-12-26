import Foundation
import Security

/// Stores the device token in the iOS Keychain: encrypted, never in backups, never leaves this iPhone.
enum Keychain {
    private static let service = "com.instinct.bridge"
    private static let account = "device"

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Couldn't save to the Keychain (\(status))." }
    }

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(_ credentials: Credentials) throws {
        delete()
        var query = baseQuery
        query[kSecValueData as String] = try JSONEncoder().encode(credentials)
        // Readable after first unlock so background refresh works; "ThisDeviceOnly" keeps it out of backups.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func load() -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
