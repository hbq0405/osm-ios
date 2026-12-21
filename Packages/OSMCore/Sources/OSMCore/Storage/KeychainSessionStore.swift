import Foundation
import Security

public protocol OSMSecretStorage: Sendable {
    func save(secret: String, forKey key: String) throws
    func load(forKey key: String) -> String?
    func delete(forKey key: String)
}

public enum OSMKeychainError: LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "钥匙串操作失败 (\(status))"
        }
    }
}

/// iOS / macOS Keychain storage for OSM access tokens (passwords are never persisted).
public final class OSMKeychainStorage: OSMSecretStorage {
    private let service: String

    public init(service: String = "com.onestopmedia.osm.ios.tokens") {
        self.service = service
    }

    public func save(secret: String, forKey key: String) throws {
        let data = Data(secret.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw OSMKeychainError.unexpectedStatus(status)
        }
    }

    public func load(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func delete(forKey key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Persists multi-server / multi-account sessions (metadata in UserDefaults, tokens in Keychain).
public actor OSMSessionStore {
    private let defaultsKeyAccounts = "osm.ios.savedAccounts.v1"
    private let defaultsKeyActive = "osm.ios.activeAccountId.v1"
    private let defaultsKeyDeviceId = "osm.ios.deviceId.v1"

    private let defaults: UserDefaults
    private let secrets: OSMSecretStorage

    public init(defaults: UserDefaults = .standard, secrets: OSMSecretStorage = OSMKeychainStorage()) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public func deviceId() -> String {
        if let existing = defaults.string(forKey: defaultsKeyDeviceId), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: defaultsKeyDeviceId)
        return generated
    }

    public func savedAccounts() -> [OSMSavedAccount] {
        guard let data = defaults.data(forKey: defaultsKeyAccounts),
              let decoded = try? JSONDecoder().decode([OSMSavedAccount].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    public func activeAccount() -> (account: OSMSavedAccount, token: String)? {
        let accounts = savedAccounts()
        let activeId = defaults.string(forKey: defaultsKeyActive)
        let target = accounts.first { $0.id == activeId } ?? accounts.first
        guard let target, let token = secrets.load(forKey: target.id), !token.isEmpty else {
            return nil
        }
        return (target, token)
    }

    public func token(for account: OSMSavedAccount) -> String? {
        secrets.load(forKey: account.id)
    }

    public func save(account: OSMSavedAccount, token: String) throws {
        try secrets.save(secret: token, forKey: account.id)
        var list = savedAccounts().filter { $0.id != account.id }
        list.insert(account, at: 0)
        let data = try JSONEncoder().encode(list)
        defaults.set(data, forKey: defaultsKeyAccounts)
        defaults.set(account.id, forKey: defaultsKeyActive)
    }

    public func setActive(accountId: String) {
        defaults.set(accountId, forKey: defaultsKeyActive)
    }

    public func remove(accountId: String) {
        secrets.delete(forKey: accountId)
        let list = savedAccounts().filter { $0.id != accountId }
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKeyAccounts)
        }
        if defaults.string(forKey: defaultsKeyActive) == accountId {
            defaults.set(list.first?.id, forKey: defaultsKeyActive)
        }
    }
}
