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

/// Persists multi-server / multi-account sessions (metadata in UserDefaults, tokens and optional
/// user-opted-in remembered credentials in Keychain).
public actor OSMSessionStore {
    private let defaultsKeyAccounts = "osm.ios.savedAccounts.v1"
    private let defaultsKeyServers = "osm.ios.savedServers.v1"
    private let defaultsKeyActive = "osm.ios.activeAccountId.v1"
    private let defaultsKeyDeviceId = "osm.ios.deviceId.v1"
    private let defaultsKeyLastServer = "osm.ios.lastServerEntry.v1"
    private let defaultsKeyRememberAccount = "osm.ios.rememberAccount.v1"

    private let defaults: UserDefaults
    private let secrets: OSMSecretStorage

    public init(defaults: UserDefaults = .standard, secrets: OSMSecretStorage = OSMKeychainStorage()) {
        self.defaults = defaults
        self.secrets = secrets
    }

    private func passwordKey(for accountId: String) -> String {
        "\(accountId)::password"
    }

    public func deviceId() -> String {
        if let existing = defaults.string(forKey: defaultsKeyDeviceId), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        defaults.set(generated, forKey: defaultsKeyDeviceId)
        return generated
    }

    public func lastServerEntry() -> String {
        if let saved = defaults.string(forKey: defaultsKeyLastServer), !saved.isEmpty {
            return saved
        }
        return savedAccounts().first?.serverEntry ?? ""
    }

    public func setLastServerEntry(_ serverEntry: String) {
        let trimmed = serverEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            defaults.set(trimmed, forKey: defaultsKeyLastServer)
        }
    }

    public func rememberAccountPreference() -> Bool {
        if defaults.object(forKey: defaultsKeyRememberAccount) == nil {
            return true
        }
        return defaults.bool(forKey: defaultsKeyRememberAccount)
    }

    public func setRememberAccountPreference(_ remember: Bool) {
        defaults.set(remember, forKey: defaultsKeyRememberAccount)
    }

    public func savedServers() -> [OSMSavedServer] {
        var list: [OSMSavedServer] = []
        if let data = defaults.data(forKey: defaultsKeyServers),
           let decoded = try? JSONDecoder().decode([OSMSavedServer].self, from: data) {
            list = decoded
        }
        // Backfill any server present in savedAccounts but not yet in savedServers
        var seen = Set(list.map(\.id))
        for acc in savedAccounts() {
            let server = OSMSavedServer(
                serverEntry: acc.serverEntry,
                serverId: acc.serverId,
                serverName: acc.serverName,
                lastUsedAt: acc.lastUsedAt
            )
            if !seen.contains(server.id) {
                list.append(server)
                seen.insert(server.id)
            }
        }
        return list.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    public func saveServer(_ server: OSMSavedServer) {
        var list = savedServers().filter { $0.id != server.id }
        list.insert(server, at: 0)
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKeyServers)
        }
    }

    public func removeServer(serverEntry: String) {
        let normalized = OSMURLNormalizer.normalizeBaseURL(serverEntry).lowercased()
        let remainingServers = savedServers().filter { $0.id != normalized }
        if let data = try? JSONEncoder().encode(remainingServers) {
            defaults.set(data, forKey: defaultsKeyServers)
        }
        // Also remove remembered accounts under that server
        let toRemove = savedAccounts().filter { $0.serverEntry.lowercased() == normalized }
        for acc in toRemove {
            remove(accountId: acc.id)
        }
    }

    public func savedAccounts() -> [OSMSavedAccount] {
        guard let data = defaults.data(forKey: defaultsKeyAccounts),
              let decoded = try? JSONDecoder().decode([OSMSavedAccount].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    public func activeAccount() -> (account: OSMSavedAccount, token: String)? {
        guard let activeId = defaults.string(forKey: defaultsKeyActive), !activeId.isEmpty else {
            return nil
        }
        let accounts = savedAccounts()
        guard let target = accounts.first(where: { $0.id == activeId }),
              let token = secrets.load(forKey: target.id),
              !token.isEmpty else {
            return nil
        }
        return (target, token)
    }

    public func token(for account: OSMSavedAccount) -> String? {
        secrets.load(forKey: account.id)
    }

    public func rememberedPassword(for account: OSMSavedAccount) -> String? {
        secrets.load(forKey: passwordKey(for: account.id))
    }

    public func save(
        account: OSMSavedAccount,
        token: String,
        password: String? = nil,
        rememberAccount: Bool = true
    ) throws {
        try secrets.save(secret: token, forKey: account.id)
        setLastServerEntry(account.serverEntry)
        setRememberAccountPreference(rememberAccount)
        saveServer(OSMSavedServer(
            serverEntry: account.serverEntry,
            serverId: account.serverId,
            serverName: account.serverName,
            lastUsedAt: account.lastUsedAt
        ))

        if rememberAccount {
            if let password {
                try secrets.save(secret: password, forKey: passwordKey(for: account.id))
            }
            var list = savedAccounts().filter { $0.id != account.id }
            list.insert(account, at: 0)
            let data = try JSONEncoder().encode(list)
            defaults.set(data, forKey: defaultsKeyAccounts)
            defaults.set(account.id, forKey: defaultsKeyActive)
        } else {
            secrets.delete(forKey: passwordKey(for: account.id))
            // Keep active session entry only while signed in; logout clears it completely.
            var list = savedAccounts().filter { $0.id != account.id }
            list.insert(account, at: 0)
            let data = try JSONEncoder().encode(list)
            defaults.set(data, forKey: defaultsKeyAccounts)
            defaults.set(account.id, forKey: defaultsKeyActive)
        }
    }

    public func setActive(accountId: String) {
        defaults.set(accountId, forKey: defaultsKeyActive)
    }

    /// Signs out the current session while keeping the last server address and (if the user
    /// chose "记住账号") preserving the remembered account for one-tap re-login on the login page.
    public func signOutCurrentSession(accountId: String) {
        secrets.delete(forKey: accountId)
        if defaults.string(forKey: defaultsKeyActive) == accountId {
            defaults.removeObject(forKey: defaultsKeyActive)
        }
        // If no remembered password was saved for this account, remove it from quick-login list.
        if secrets.load(forKey: passwordKey(for: accountId)) == nil {
            let list = savedAccounts().filter { $0.id != accountId }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: defaultsKeyAccounts)
            }
        }
    }

    public func remove(accountId: String) {
        secrets.delete(forKey: accountId)
        secrets.delete(forKey: passwordKey(for: accountId))
        let list = savedAccounts().filter { $0.id != accountId }
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKeyAccounts)
        }
        if defaults.string(forKey: defaultsKeyActive) == accountId {
            defaults.removeObject(forKey: defaultsKeyActive)
        }
    }
}
