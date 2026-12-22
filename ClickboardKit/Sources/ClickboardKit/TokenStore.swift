import Foundation
import Security
import Synchronization

/// Saves the tokens that Macs hand out when the phone pairs with them.
public protocol TokenStore: Sendable {
    func token(for server: UUID) -> String?
    func save(_ token: String, for server: UUID)
    func removeToken(for server: UUID)
}

/// Keeps tokens in the keychain, readable only while the device is unlocked.
public struct KeychainTokenStore: TokenStore {
    private let service: String

    public init(service: String = "Clickboard pairing") {
        self.service = service
    }

    public func token(for server: UUID) -> String? {
        var query = baseQuery(for: server)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String, for server: UUID) {
        removeToken(for: server)
        var query = baseQuery(for: server)
        query[kSecValueData as String] = Data(token.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    public func removeToken(for server: UUID) {
        SecItemDelete(baseQuery(for: server) as CFDictionary)
    }

    private func baseQuery(for server: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server.uuidString,
        ]
    }
}

/// Keeps tokens in memory, for tests and previews.
public final class InMemoryTokenStore: TokenStore {
    private let tokens = Mutex<[UUID: String]>([:])

    public init() {}

    public func token(for server: UUID) -> String? {
        tokens.withLock { $0[server] }
    }

    public func save(_ token: String, for server: UUID) {
        tokens.withLock { $0[server] = token }
    }

    public func removeToken(for server: UUID) {
        _ = tokens.withLock { $0.removeValue(forKey: server) }
    }
}
