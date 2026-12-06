import Foundation
import Security

/// Persists the 16-key session pool per bike in the Keychain, so a known dash
/// can reconnect silently (reply GENERATE_KEYS to HELLO) without the
/// "add device" prompt every ignition cycle - same idea as the Android app.
enum KeyStore {
    private static let service = "KTMNav.keypool"

    static func save(pool: [[UInt8]], for bike: UUID) {
        let data = Data(pool.flatMap { $0 })
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: bike.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(for bike: UUID) -> [[UInt8]]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: bike.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, data.count == 16 * 16 else { return nil }
        let bytes = [UInt8](data)
        return (0..<16).map { Array(bytes[($0 * 16)..<($0 * 16 + 16)]) }
    }

    static func delete(for bike: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: bike.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
