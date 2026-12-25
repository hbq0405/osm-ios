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

/// iOS / macOS Keychain storage for OSM access tokens and optional user-opted-in credentials.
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

/// Persists multi-server / multi-account sessions (metadata in UserDefaults, access tokens
/// and optional opt-in passwords in Keychain).
///
/// Session persistence semantics:
/// - `keepSignedIn == true`: persists access token in Keychain + account metadata + active account ID.
///   Raw passwords are NOT saved by default unless `savePassword == true` is explicitly opted in.
/// - `keepSignedIn == false` (ephemeral session): persists neither token nor password nor active ID;
///   relaunching the app will never restore this session.
/// - `mayKeep == false` (private accounts, and administrators unless they allow it): the same whatever has been
///   chosen, but the server's address and the choice itself stay for the next login.
public actor OSMSessionStore {
    private let defaultsKeyAccounts = "osm.ios.savedAccounts.v1"
    private let defaultsKeyServers = "osm.ios.savedServers.v1"
    private let defaultsKeyActive = "osm.ios.activeAccountId.v1"
    private let defaultsKeyDeviceId = "osm.ios.deviceId.v1"
    private let defaultsKeyLastServer = "osm.ios.lastServerEntry.v1"
    private let defaultsKeyRememberAccount = "osm.ios.rememberAccount.v1"
    private let defaultsKeySavePassword = "osm.ios.savePassword.v1"

    private let defaults: UserDefaults
    private let secrets: OSMSecretStorage

    public init(defaults: UserDefaults = .standard, secrets: OSMSecretStorage = OSMKeychainStorage()) {
        self.defaults = defaults
        self.secrets = secrets
    }

    public init(suiteName: String?, secrets: OSMSecretStorage = OSMKeychainStorage()) {
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            self.defaults = custom
        } else {
            self.defaults = .standard
        }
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

    public func savePasswordPreference() -> Bool {
        if defaults.object(forKey: defaultsKeySavePassword) == nil {
            return false
        }
        return defaults.bool(forKey: defaultsKeySavePassword)
    }

    public func setSavePasswordPreference(_ save: Bool) {
        defaults.set(save, forKey: defaultsKeySavePassword)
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

    /// Gives a server another address or name, taking its accounts and their credentials along.
    public func updateServer(_ old: OSMSavedServer, to new: OSMSavedServer) throws {
        let servers = savedServers().map { $0.id == old.id ? new : $0 }
        let accounts = savedAccounts()
        let moving = accounts.filter { $0.serverEntry.lowercased() == old.id }
        // Everything is in its new place before anything is removed from the old one.
        for account in moving {
            let moved = account.moved(to: new)
            if let token = token(for: account) { try secrets.save(secret: token, forKey: moved.id) }
            if let password = rememberedPassword(for: account) {
                try secrets.save(secret: password, forKey: passwordKey(for: moved.id))
            }
        }
        let updated = accounts.map { moving.contains($0) ? $0.moved(to: new) : $0 }
        defaults.set(try JSONEncoder().encode(updated), forKey: defaultsKeyAccounts)
        defaults.set(try JSONEncoder().encode(servers), forKey: defaultsKeyServers)
        if OSMURLNormalizer.normalizeBaseURL(lastServerEntry()).lowercased() == old.id { setLastServerEntry(new.serverEntry) }
        for account in moving where new.id != old.id {
            if defaults.string(forKey: defaultsKeyActive) == account.id { setActive(accountId: account.moved(to: new).id) }
            secrets.delete(forKey: account.id)
            secrets.delete(forKey: passwordKey(for: account.id))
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
        keepSignedIn: Bool = true,
        savePassword: Bool = false,
        mayKeep: Bool = true
    ) throws {
        setRememberAccountPreference(keepSignedIn)
        setSavePasswordPreference(keepSignedIn && savePassword)

        if keepSignedIn {
            setLastServerEntry(account.serverEntry)
            saveServer(OSMSavedServer(
                serverEntry: account.serverEntry,
                serverId: account.serverId,
                serverName: account.serverName,
                lastUsedAt: account.lastUsedAt
            ))
        }
        if keepSignedIn && mayKeep {
            try secrets.save(secret: token, forKey: account.id)
            if savePassword, let password, !password.isEmpty {
                try secrets.save(secret: password, forKey: passwordKey(for: account.id))
            } else {
                secrets.delete(forKey: passwordKey(for: account.id))
            }
            var list = savedAccounts().filter { $0.id != account.id }
            list.insert(account, at: 0)
            let data = try JSONEncoder().encode(list)
            defaults.set(data, forKey: defaultsKeyAccounts)
            defaults.set(account.id, forKey: defaultsKeyActive)
        } else {
            // Ephemeral session: do not persist token, password, saved account, or active session ID.
            secrets.delete(forKey: account.id)
            secrets.delete(forKey: passwordKey(for: account.id))
            let list = savedAccounts().filter { $0.id != account.id }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: defaultsKeyAccounts)
            }
            defaults.removeObject(forKey: defaultsKeyActive)
        }
    }

    /// Updates persisted metadata for an already-remembered account (no-op for ephemeral accounts).
    public func updateAccountMetadataIfPersisted(_ account: OSMSavedAccount) {
        let existing = savedAccounts()
        guard existing.contains(where: { $0.id == account.id }) else { return }
        var list = existing.filter { $0.id != account.id }
        list.insert(account, at: 0)
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKeyAccounts)
        }
        saveServer(OSMSavedServer(
            serverEntry: account.serverEntry,
            serverId: account.serverId,
            serverName: account.serverName,
            lastUsedAt: account.lastUsedAt
        ))
    }

    public func setActive(accountId: String) {
        defaults.set(accountId, forKey: defaultsKeyActive)
    }

    /// Clears an expired or revoked access token (e.g. after 401) without deleting the account record
    /// so the UI can guide the user to re-authenticate cleanly.
    public func clearToken(for accountId: String) {
        secrets.delete(forKey: accountId)
        if defaults.string(forKey: defaultsKeyActive) == accountId {
            defaults.removeObject(forKey: defaultsKeyActive)
        }
    }

    /// Signs out the current session while keeping the last server address and (if the user
    /// explicitly opted into "记住密码") preserving the account for one-tap re-login on the login page.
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

    /// Removes what versions up to 0.3.2 have saved of private accounts.
    public func removePrivateAccounts() {
        for account in savedAccounts() where account.privateAccount { remove(accountId: account.id) }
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
