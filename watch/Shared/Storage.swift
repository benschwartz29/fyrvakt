import Foundation
import Security

/// The watch's device key lives in the Keychain (encrypted, this device only), shared with the
/// complications through the app group. Falls back to the app's own keychain if sharing isn't available.
enum CredentialStore {
    private static var service: String {
        #if os(macOS)
        // On the Mac, debug and release builds share one keychain: keep a test bridge's key apart.
        if Config.usingTestServer { return "com.instinct.bridge.watch.dev" }
        #endif
        #if PUBLIC_RELEASE
        return "fyrvakt.bridge.public"
        #else
        return "com.instinct.bridge.watch"
        #endif
    }
    private static let account = "device"

    private static func query(shared: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if shared { q[kSecAttrAccessGroup as String] = Config.appGroup }
        return q
    }

    static func save(_ creds: Credentials) throws {
        delete()
        let data = try JSONEncoder().encode(creds)
        for shared in [true, false] {
            var q = query(shared: shared)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
        }
        throw WatchAPIError.server("Couldn't save the watch key securely.")
    }

    static func load() -> Credentials? {
        for shared in [true, false] {
            var q = query(shared: shared)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
               let creds = try? JSONDecoder().decode(Credentials.self, from: data) {
                return creds
            }
        }
        return nil
    }

    static func delete() {
        SecItemDelete(query(shared: true) as CFDictionary)
        SecItemDelete(query(shared: false) as CFDictionary)
    }
}

/// Last glance, so complications can draw instantly (and offline). Contains no secrets.
enum GlanceCache {
    private static var defaults: UserDefaults { UserDefaults(suiteName: Config.appGroup) ?? .standard }
    private static let key = "glance"

    static func save(_ g: Glance) {
        defaults.set(try? WatchAPI.encoder.encode(g), forKey: key)
    }

    static func load() -> Glance? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? WatchAPI.decoder.decode(Glance.self, from: data)
    }

    static func clear() { defaults.removeObject(forKey: key) }
}
