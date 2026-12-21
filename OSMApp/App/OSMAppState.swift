import Foundation
import Observation
import OSMCore
import OSMDesignSystem
import SwiftUI

#if os(iOS)
import UIKit
#endif

public enum OSMRootTab: String, CaseIterable, Identifiable {
    case home
    case library
    case discover
    case manage

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "首页"
        case .library: return "媒体库"
        case .discover: return "探索"
        case .manage: return "我的"
        }
    }

    public var icon: String {
        switch self {
        case .home: return "sparkles.tv"
        case .library: return "square.stack.3d.up"
        case .discover: return "safari"
        case .manage: return "person.crop.circle"
        }
    }
}

public struct OSMWebBridgeDestination: Identifiable, Hashable {
    public let id = UUID()
    public let title: String
    public let path: String

    public init(title: String, path: String) {
        self.title = title
        self.path = path
    }
}

public struct OSMPlaybackLaunch: Identifiable, Equatable {
    public let id = UUID()
    public let item: OSMMediaItem
    public let preferredSourceId: String?
    public let startFromBeginning: Bool

    public init(item: OSMMediaItem, preferredSourceId: String? = nil, startFromBeginning: Bool = false) {
        self.item = item
        self.preferredSourceId = preferredSourceId
        self.startFromBeginning = startFromBeginning
    }
}

@MainActor
@Observable
public final class OSMAppState {
    public let sessionStore = OSMSessionStore()
    public let preferencesStore = OSMPlaybackPreferencesStore()

    public private(set) var isBootstrapping = true
    public private(set) var activeAccount: OSMSavedAccount?
    public private(set) var savedAccounts: [OSMSavedAccount] = []
    public private(set) var currentUser: OSMUser?
    public private(set) var api: OSMAPIClient?
    public private(set) var resolvedBaseURL: String = ""
    public private(set) var accessToken: String = ""

    public var selectedTab: OSMRootTab = .home
    public var searchPresented = false
    public var activePlayback: OSMPlaybackLaunch?
    public var activeWebBridge: OSMWebBridgeDestination?
    public var homeRefreshRevision: Int = 0
    public var authErrorMessage: String?

    // Appearance settings
    public var accentColor: Color = OSMTheme.emerald
    public var followServerAccent = true
    public var pureBlackMode = false
    public var preferredEngine: OSMPlaybackEngineChoice = .aether
    public var skipMode: OSMSkipMode = .showButton

    private var sseTask: Task<Void, Never>?

    public init() {}

    public var isLoggedIn: Bool {
        api != nil && currentUser != nil && !accessToken.isEmpty
    }

    public var isAdmin: Bool {
        currentUser?.policy.isAdministrator == true
    }

    public var canDiscover: Bool {
        currentUser?.tvPermissions?.canDiscover == true || isAdmin
    }

    public var visibleTabs: [OSMRootTab] {
        canDiscover ? [.home, .library, .discover, .manage] : [.home, .library, .manage]
    }

    public func bootstrap() async {
        isBootstrapping = true
        defer { isBootstrapping = false }

        preferredEngine = await preferencesStore.preferredEngine()
        skipMode = await preferencesStore.skipMode()
        savedAccounts = await sessionStore.savedAccounts()

        guard let restored = await sessionStore.activeAccount() else {
            return
        }
        await activateSession(account: restored.account, token: restored.token)
    }

    public func login(serverEntry: String, username: String, password: String) async throws {
        authErrorMessage = nil
        let identity = await makeIdentity()
        let client = OSMAPIClient(serverEntry: serverEntry, identity: identity)
        let probed = try await client.probeAndRegister()
        let auth = try await client.authenticate(username: username, password: password)
        let me = (try? await client.fetchCurrentUser()) ?? auth.user

        let account = OSMSavedAccount(
            serverEntry: serverEntry,
            serverId: probed.serverId,
            serverName: probed.serverName,
            userId: me.id,
            username: me.name,
            primaryImageTag: me.primaryImageTag,
            isAdministrator: me.policy.isAdministrator,
            canDiscover: me.tvPermissions?.canDiscover ?? false,
            hasMusicLibrary: me.hasMusicLibrary,
            privateAccount: me.privateAccount || (auth.privateAccount ?? false),
            lastUsedAt: Date()
        )
        try await sessionStore.save(account: account, token: auth.accessToken)
        savedAccounts = await sessionStore.savedAccounts()

        self.activeAccount = account
        self.currentUser = me
        self.api = client
        self.accessToken = auth.accessToken
        self.resolvedBaseURL = (try? await client.currentEndpoint()) ?? account.serverEntry

        await refreshAppearance()
        startHomeEventsSSE()
    }

    public func switchAccount(to account: OSMSavedAccount) async {
        guard let token = await sessionStore.token(for: account) else { return }
        await sessionStore.setActive(accountId: account.id)
        await activateSession(account: account, token: token)
    }

    public func logoutCurrent() async {
        sseTask?.cancel()
        sseTask = nil
        if let api {
            await api.logout()
        }
        if let activeAccount {
            await sessionStore.remove(accountId: activeAccount.id)
        }
        savedAccounts = await sessionStore.savedAccounts()
        activeAccount = nil
        currentUser = nil
        api = nil
        accessToken = ""
        resolvedBaseURL = ""
    }

    public func play(item: OSMMediaItem, sourceId: String? = nil, startFromBeginning: Bool = false) {
        activePlayback = OSMPlaybackLaunch(
            item: item,
            preferredSourceId: sourceId,
            startFromBeginning: startFromBeginning
        )
    }

    public func imageURL(for item: OSMMediaItem, type: String = "Primary", maxWidth: Int = 480) -> URL? {
        guard !resolvedBaseURL.isEmpty else { return nil }
        return OSMPlaybackAddressResolver.imageURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            item: item,
            type: type,
            maxWidth: maxWidth
        )
    }

    public func userAvatarURL() -> URL? {
        guard let user = currentUser, !resolvedBaseURL.isEmpty else { return nil }
        return OSMPlaybackAddressResolver.userAvatarURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            userId: user.id,
            imageTag: user.primaryImageTag
        )
    }

    public func updatePreferredEngine(_ choice: OSMPlaybackEngineChoice) {
        preferredEngine = choice
        Task { await preferencesStore.setPreferredEngine(choice) }
    }

    public func updateSkipMode(_ mode: OSMSkipMode) {
        skipMode = mode
        Task { await preferencesStore.setSkipMode(mode) }
    }

    // MARK: - Private

    private func activateSession(account: OSMSavedAccount, token: String) async {
        let identity = await makeIdentity()
        let client = OSMAPIClient(
            serverEntry: account.serverEntry,
            identity: identity,
            accessToken: token,
            userId: account.userId
        )
        await client.updateSession(accessToken: token, userId: account.userId, serverId: account.serverId)

        do {
            let me = try await client.fetchCurrentUser()
            self.activeAccount = account
            self.currentUser = me
            self.api = client
            self.accessToken = token
            self.resolvedBaseURL = (try? await client.currentEndpoint()) ?? account.serverEntry
            await refreshAppearance()
            startHomeEventsSSE()
        } catch OSMAPIError.unauthorized {
            authErrorMessage = "登录凭证已过期，请重新登录"
            self.api = nil
            self.currentUser = nil
            self.accessToken = ""
        } catch {
            // Keep session in offline/degraded mode so user can retry without losing account.
            self.activeAccount = account
            self.api = client
            self.accessToken = token
            self.resolvedBaseURL = account.serverEntry
            authErrorMessage = error.localizedDescription
        }
    }

    private func refreshAppearance() async {
        guard followServerAccent, let api else {
            accentColor = OSMTheme.emerald
            return
        }
        if let appearance = try? await api.fetchServerAppearance(),
           let hex = appearance.themeColor, !hex.isEmpty {
            accentColor = OSMTheme.color(fromHex: hex)
        } else {
            accentColor = OSMTheme.emerald
        }
    }

    private func startHomeEventsSSE() {
        sseTask?.cancel()
        guard let api else { return }
        let stream = OSMHomeEventsStream(api: api)
        sseTask = Task { [weak self] in
            for await event in stream.events() {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .home:
                    self.homeRefreshRevision += 1
                case .items:
                    self.homeRefreshRevision += 1
                case .authExpired:
                    self.authErrorMessage = "登录已失效，请重新登录"
                    self.api = nil
                    self.currentUser = nil
                    self.accessToken = ""
                }
            }
        }
    }

    private func makeIdentity() async -> OSMClientIdentity {
        let deviceId = await sessionStore.deviceId()
        #if os(iOS)
        let deviceName = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        let deviceName = "Mac"
        #endif
        return OSMClientIdentity(deviceId: deviceId, deviceName: deviceName)
    }
}
