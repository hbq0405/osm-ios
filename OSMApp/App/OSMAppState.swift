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

public struct OSMActiveSession {
    public let id: UUID
    public let account: OSMSavedAccount
    public let user: OSMUser
    public let api: OSMAPIClient
    public let accessToken: String
    public var resolvedBaseURL: String
    public let isEphemeral: Bool
}

@MainActor
@Observable
public final class OSMAppState {
    public let sessionStore: OSMSessionStore
    public let preferencesStore: OSMPlaybackPreferencesStore

    public private(set) var isBootstrapping = true
    public private(set) var activeSession: OSMActiveSession? {
        didSet {
            guard activeSession?.id != oldValue?.id else { return }
            OSMImagePipeline.scope = preferenceScope
            pendingUserDataChanges = []
            userDataChanges = []
            actionNotice = nil
        }
    }
    public private(set) var savedAccounts: [OSMSavedAccount] = []
    public private(set) var savedServers: [OSMSavedServer] = []

    public var sessionID: UUID? { activeSession?.id }
    public var activeAccount: OSMSavedAccount? { activeSession?.account }
    public var currentUser: OSMUser? { activeSession?.user }
    public var api: OSMAPIClient? { activeSession?.api }
    public var resolvedBaseURL: String { activeSession?.resolvedBaseURL ?? "" }
    public var accessToken: String { activeSession?.accessToken ?? "" }

    public var preferenceScope: OSMPreferenceScope {
        guard let session = activeSession else { return .global }
        return OSMPreferenceScope(
            serverId: session.account.serverId,
            serverEntry: session.account.serverEntry,
            userId: session.user.id
        )
    }

    public var selectedTab: OSMRootTab = .home
    public var searchPresented = false
    /// The video being played, on the player page or in Picture in Picture.
    public private(set) var videoPlayback: OSMVideoPlayback?
    /// The video whose player page is open.
    public var activePlayback: OSMVideoPlayback?
    public var activeWebBridge: OSMWebBridgeDestination?
    public var musicPlayerSheetPresented = false
    public var accountSwitcherPresented = false
    public var addAccountModalServerURL: String?
    public var addAccountModalUsername: String?
    public var addAccountSheetPresented = false
    public let musicPlayer = OSMMusicPlayerManager()
    public var homeRefreshRevision: Int = 0
    /// Bumped once the server has committed a played / favorite / progress change.
    public private(set) var userStateRevision: Int = 0
    /// Changes confirmed by the server, in order, for screens to merge into their loaded items.
    public private(set) var userDataChanges: [OSMUserDataChange] = []
    /// Changes still in flight. Only overlaid while rendering, so a failure rolls back exactly.
    private var pendingUserDataChanges: [OSMUserDataChange] = []
    private var userDataTask: Task<Void, Never>?
    public var actionNotice: String?
    public var authErrorMessage: String?
    public var lastServerEntry: String = ""
    public var rememberAccountDefault: Bool = true
    public var savePasswordDefault: Bool = false

    // Appearance & playback settings
    public var accentColor: Color = OSMTheme.emerald
    public var followServerAccent = true
    public var pureBlackMode = false
    public var skipMode: OSMSkipMode = .showButton

    private var sseTask: Task<Void, Never>?
    private var sessionTransitionNonce: UInt64 = 0

    public init(
        sessionStore: OSMSessionStore = OSMSessionStore(),
        preferencesStore: OSMPlaybackPreferencesStore = OSMPlaybackPreferencesStore()
    ) {
        self.sessionStore = sessionStore
        self.preferencesStore = preferencesStore
    }

    public var isLoggedIn: Bool {
        activeSession != nil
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
        let nonce = nextTransitionNonce()
        isBootstrapping = true
        defer { isBootstrapping = false }

        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        lastServerEntry = await sessionStore.lastServerEntry()
        rememberAccountDefault = await sessionStore.rememberAccountPreference()
        savePasswordDefault = await sessionStore.savePasswordPreference()

        guard let restored = await sessionStore.activeAccount() else {
            skipMode = await preferencesStore.skipMode(scope: .global)
            return
        }

        do {
            let newSession = try await verifyAndBuildSession(
                account: restored.account,
                token: restored.token,
                isEphemeral: false
            )
            guard nonce == sessionTransitionNonce else { return }
            await commitSession(newSession, persistAsActive: true)
        } catch OSMAPIError.unauthorized {
            await sessionStore.clearToken(for: restored.account.id)
            savedAccounts = await sessionStore.savedAccounts()
            authErrorMessage = "登录凭证已过期，请重新登录"
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    public func login(
        serverEntry: String,
        username: String,
        password: String,
        keepSignedIn: Bool = true,
        savePassword: Bool = false,
        customServerName: String? = nil
    ) async throws {
        let nonce = nextTransitionNonce()
        authErrorMessage = nil
        let normalizedEntry = OSMURLNormalizer.normalizeBaseURL(serverEntry)
        let identity = await makeIdentity()
        let client = OSMAPIClient(serverEntry: normalizedEntry, identity: identity)
        let probed = try await client.probeAndRegister()
        let auth = try await client.authenticate(username: username, password: password)

        let me: OSMUser
        do {
            let fetchedMe = try await client.fetchCurrentUser()
            guard fetchedMe.id == auth.user.id else {
                throw OSMAPIError.forbidden("服务器返回的用户身份与登录响应不一致")
            }
            me = fetchedMe
        } catch let apiError as OSMAPIError {
            switch apiError {
            case .unauthorized, .forbidden, .untrustedRedirect:
                throw apiError
            default:
                me = auth.user
            }
        } catch let routeError as OSMServerRouteError {
            throw routeError
        } catch {
            me = auth.user
        }

        let effectiveServerId = probed.serverId.isEmpty ? (auth.serverId ?? me.serverId ?? "") : probed.serverId
        if !effectiveServerId.isEmpty,
           let userServerId = me.serverId,
           !userServerId.isEmpty,
           userServerId != effectiveServerId {
            throw OSMServerRouteError.serverIdentityMismatch(expected: effectiveServerId, actual: userServerId)
        }

        let resolvedEndpoint = (try? await client.currentEndpoint()) ?? normalizedEntry
        let trimmedCustomName = customServerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedServerName = (trimmedCustomName?.isEmpty == false ? trimmedCustomName! : probed.serverName)

        let account = OSMSavedAccount(
            serverEntry: normalizedEntry,
            serverId: effectiveServerId,
            serverName: resolvedServerName,
            userId: me.id,
            username: me.name,
            primaryImageTag: me.primaryImageTag,
            isAdministrator: me.policy.isAdministrator,
            canDiscover: me.tvPermissions?.canDiscover ?? false,
            hasMusicLibrary: me.hasMusicLibrary,
            privateAccount: me.privateAccount || (auth.privateAccount ?? false),
            lastUsedAt: Date()
        )

        guard nonce == sessionTransitionNonce else { return }

        try await sessionStore.save(
            account: account,
            token: auth.accessToken,
            password: (keepSignedIn && savePassword) ? password : nil,
            keepSignedIn: keepSignedIn,
            savePassword: keepSignedIn && savePassword
        )
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        if keepSignedIn {
            lastServerEntry = normalizedEntry
        }
        rememberAccountDefault = keepSignedIn
        savePasswordDefault = keepSignedIn && savePassword

        let newSession = OSMActiveSession(
            id: UUID(),
            account: account,
            user: me,
            api: client,
            accessToken: auth.accessToken,
            resolvedBaseURL: resolvedEndpoint,
            isEphemeral: !keepSignedIn
        )
        await commitSession(newSession, persistAsActive: keepSignedIn)
    }

    public func quickLogin(account: OSMSavedAccount) async throws {
        let nonce = nextTransitionNonce()
        authErrorMessage = nil

        if let token = await sessionStore.token(for: account), !token.isEmpty {
            do {
                let newSession = try await verifyAndBuildSession(
                    account: account,
                    token: token,
                    isEphemeral: false
                )
                guard nonce == sessionTransitionNonce else { return }
                await commitSession(newSession, persistAsActive: true)
                return
            } catch OSMAPIError.unauthorized {
                // Invalidate stale token for target account without disturbing the current active session.
                await sessionStore.clearToken(for: account.id)
                savedAccounts = await sessionStore.savedAccounts()
                if let password = await sessionStore.rememberedPassword(for: account), !password.isEmpty {
                    try await login(
                        serverEntry: account.serverEntry,
                        username: account.username,
                        password: password,
                        keepSignedIn: true,
                        savePassword: true,
                        customServerName: account.serverName
                    )
                    return
                }
                throw OSMAPIError.unauthorized("账号「\(account.username)」的登录凭证已过期，请重新输入密码登录")
            } catch {
                // Preserve current session intact on timeout, 403, server mismatch, or transport errors.
                throw error
            }
        }

        if let password = await sessionStore.rememberedPassword(for: account), !password.isEmpty {
            try await login(
                serverEntry: account.serverEntry,
                username: account.username,
                password: password,
                keepSignedIn: true,
                savePassword: true,
                customServerName: account.serverName
            )
            return
        }

        throw OSMAPIError.unauthorized("账号「\(account.username)」未保存有效凭证，请重新输入密码登录")
    }

    public func forgetAccount(_ account: OSMSavedAccount) async {
        await sessionStore.remove(accountId: account.id)
        savedAccounts = await sessionStore.savedAccounts()
    }

    public func removeSavedServer(_ server: OSMSavedServer) async {
        await sessionStore.removeServer(serverEntry: server.serverEntry)
        savedServers = await sessionStore.savedServers()
        savedAccounts = await sessionStore.savedAccounts()
    }

    public func presentAddAccount(forServer serverEntry: String? = nil, username: String? = nil) {
        addAccountModalServerURL = serverEntry
        addAccountModalUsername = username
        addAccountSheetPresented = true
    }

    public func switchAccount(to account: OSMSavedAccount) async throws {
        try await quickLogin(account: account)
    }

    public func logoutCurrent() async {
        _ = nextTransitionNonce()
        let previousSession = activeSession

        musicPlayer.stop()
        sseTask?.cancel()
        sseTask = nil
        let closedVideo = videoPlayback
        closeVideo()
        activeWebBridge = nil
        searchPresented = false
        musicPlayerSheetPresented = false
        activeSession = nil
        accentColor = OSMTheme.emerald
        selectedTab = .home

        if let prevAPI = previousSession?.api {
            await prevAPI.setEndpointChangeHandler(nil)
            // The token still has to be valid for the final position of a video that was playing.
            await closedVideo?.session.reportsDelivered()
            await prevAPI.logout()
        }
        if let prevAccount = previousSession?.account {
            if previousSession?.isEphemeral == false {
                lastServerEntry = prevAccount.serverEntry
                await sessionStore.setLastServerEntry(prevAccount.serverEntry)
            }
            await sessionStore.signOutCurrentSession(accountId: prevAccount.id)
        }
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
    }

    public func play(item: OSMMediaItem, sourceId: String? = nil, startFromBeginning: Bool = false) {
        if item.type == "Audio" {
            musicPlayer.play(track: item, in: [item], appState: self)
            return
        }
        musicPlayer.yieldToVideo()
        closeVideo()
        let playback = OSMVideoPlayback(
            launch: OSMPlaybackLaunch(item: item, preferredSourceId: sourceId, startFromBeginning: startFromBeginning),
            appState: self
        )
        videoPlayback = playback
        activePlayback = playback
    }

    /// Ends the video together with its page and its Picture in Picture window. `only` limits that to one playback.
    func closeVideo(_ only: OSMVideoPlayback? = nil) {
        guard let playback = videoPlayback, only == nil || only === playback else { return }
        videoPlayback = nil
        activePlayback = nil
        playback.close()
    }

    /// The player page cannot open over another sheet.
    func dismissSheets() {
        activeWebBridge = nil
        musicPlayerSheetPresented = false
        accountSwitcherPresented = false
        addAccountSheetPresented = false
    }

    // MARK: - User State

    public func displayed(_ item: OSMMediaItem) -> OSMMediaItem {
        pendingUserDataChanges.reduce(item) { $0.applying($1) }
    }

    /// Items for the Continue Watching shelf, hiding those being removed or marked as played.
    public func displayedResumeItems(_ items: [OSMMediaItem]) -> [OSMMediaItem] {
        items.filter { item in
            displayed(item).userData?.played != true
                && !pendingUserDataChanges.contains(.init(itemId: item.id, action: .hiddenFromResume))
        }
    }

    /// Shows the change immediately, then commits it to the server; on failure it is rolled back with a notice.
    public func updateUserData(of item: OSMMediaItem, _ action: OSMUserDataChange.Action) {
        guard let api, let sessionID else { return }
        let change = OSMUserDataChange(itemId: item.id, action: action)
        pendingUserDataChanges.append(change)
        let previous = userDataTask
        userDataTask = Task {
            await previous?.value
            guard self.sessionID == sessionID else { return }
            var failure: Error?
            do {
                switch action {
                case .played(let played): try await api.setPlayed(itemId: item.id, played: played)
                case .favorite(let isFavorite): try await api.setFavorite(itemId: item.id, isFavorite: isFavorite)
                case .hiddenFromResume: try await api.hideFromResume(itemId: item.id)
                }
            } catch {
                failure = error
            }
            guard self.sessionID == sessionID else { return }
            if let index = pendingUserDataChanges.firstIndex(of: change) {
                pendingUserDataChanges.remove(at: index)
            }
            if let failure {
                actionNotice = "「\(item.name)」操作失败，已恢复原状态：\(failure.localizedDescription)"
            } else {
                recordUserDataChange(change)
            }
        }
    }

    public func recordUserDataChange(_ change: OSMUserDataChange) {
        userDataChanges.append(change)
        userStateDidChange()
    }

    public func userStateDidChange() {
        userStateRevision += 1
        homeRefreshRevision += 1
    }

    /// "Play" from a poster: a series or season first asks the server which episode is next.
    public func playNext(of item: OSMMediaItem) {
        guard item.type == "Series" || item.type == "Season" else {
            play(item: item)
            return
        }
        guard let api, let sessionID else { return }
        let season = item.type == "Season" ? item.id : nil
        let seriesId = item.type == "Season" ? (item.seriesId ?? item.id) : item.id
        Task {
            do {
                var target = (try? await api.fetchPlaybackTarget(seriesId: seriesId, seasonId: season)) ?? nil
                // Same fallback as the detail page: an already watched or missing target means "first unwatched episode".
                if target == nil || target?.userData?.played == true {
                    var seasonId = season
                    if seasonId == nil {
                        seasonId = OSMSeriesPlayback.defaultSeasonId(target: nil, seasons: try await api.fetchSeasons(seriesId: seriesId))
                    }
                    if let seasonId {
                        let episodes = try await api.fetchEpisodes(seriesId: seriesId, seasonId: seasonId).items.filter(\.isPlayable)
                        target = episodes.first { $0.userData?.played != true } ?? target ?? episodes.first
                    }
                }
                guard self.sessionID == sessionID else { return }
                if let target, target.isPlayable {
                    play(item: target)
                } else {
                    actionNotice = "「\(item.name)」暂无可播放的剧集"
                }
            } catch {
                guard self.sessionID == sessionID else { return }
                actionNotice = "无法获取「\(item.name)」的播放目标：\(error.localizedDescription)"
            }
        }
    }

    public func playMusic(track: OSMMediaItem, in tracks: [OSMMediaItem], mode: OSMMusicPlayMode? = nil) {
        musicPlayer.play(track: track, in: tracks, mode: mode, appState: self)
    }

    public func musicArtworkURL(for group: OSMMusicGroup, maxWidth: Int = 400) -> URL? {
        guard !resolvedBaseURL.isEmpty else { return nil }
        return OSMPlaybackAddressResolver.musicGroupArtworkURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            group: group,
            maxWidth: maxWidth
        )
    }

    public func photoImageURL(photoId: Int, size: OSMPhotoImageSize = .small) -> URL? {
        guard !resolvedBaseURL.isEmpty, let uid = currentUser?.id ?? activeAccount?.userId else { return nil }
        return OSMPlaybackAddressResolver.photoImageURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            userId: uid,
            photoId: photoId,
            size: size
        )
    }

    public func photoFaceThumbURL(faceId: Int) -> URL? {
        guard !resolvedBaseURL.isEmpty, let uid = currentUser?.id ?? activeAccount?.userId else { return nil }
        return OSMPlaybackAddressResolver.photoFaceThumbURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            userId: uid,
            faceId: faceId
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

    func personImageURL(for person: OSMPersonCredit, maxWidth: Int) -> URL? {
        guard !resolvedBaseURL.isEmpty else { return nil }
        return OSMPlaybackAddressResolver.personImageURL(
            serverBaseURL: resolvedBaseURL,
            token: accessToken,
            person: person,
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

    public func updateSkipMode(_ mode: OSMSkipMode) {
        skipMode = mode
        let scope = preferenceScope
        Task { await preferencesStore.setSkipMode(mode, scope: scope) }
    }

    // MARK: - Private

    private func nextTransitionNonce() -> UInt64 {
        sessionTransitionNonce &+= 1
        return sessionTransitionNonce
    }

    private func verifyAndBuildSession(
        account: OSMSavedAccount,
        token: String,
        isEphemeral: Bool
    ) async throws -> OSMActiveSession {
        let identity = await makeIdentity()
        let client = OSMAPIClient(
            serverEntry: account.serverEntry,
            identity: identity,
            accessToken: token,
            userId: account.userId
        )
        await client.updateSession(accessToken: token, userId: account.userId, serverId: account.serverId)

        let me = try await client.fetchCurrentUser()
        guard me.id == account.userId else {
            throw OSMAPIError.forbidden("账号身份核验不一致，已中止切换")
        }
        if !account.serverId.isEmpty,
           let actualServerId = me.serverId,
           !actualServerId.isEmpty,
           actualServerId != account.serverId {
            throw OSMServerRouteError.serverIdentityMismatch(expected: account.serverId, actual: actualServerId)
        }

        let endpoint = try await client.currentEndpoint()
        let updatedAccount = OSMSavedAccount(
            serverEntry: account.serverEntry,
            serverId: account.serverId.isEmpty ? (me.serverId ?? "") : account.serverId,
            serverName: account.serverName,
            userId: me.id,
            username: me.name,
            primaryImageTag: me.primaryImageTag,
            isAdministrator: me.policy.isAdministrator,
            canDiscover: me.tvPermissions?.canDiscover ?? false,
            hasMusicLibrary: me.hasMusicLibrary,
            privateAccount: me.privateAccount,
            lastUsedAt: Date()
        )
        return OSMActiveSession(
            id: UUID(),
            account: updatedAccount,
            user: me,
            api: client,
            accessToken: token,
            resolvedBaseURL: endpoint,
            isEphemeral: isEphemeral
        )
    }

    private func commitSession(_ newSession: OSMActiveSession, persistAsActive: Bool) async {
        let previousAPI = activeSession?.api

        // Tear down previous session surfaces and background work cleanly.
        musicPlayer.stop()
        sseTask?.cancel()
        sseTask = nil
        closeVideo()
        activeWebBridge = nil
        searchPresented = false
        musicPlayerSheetPresented = false

        if let previousAPI {
            await previousAPI.setEndpointChangeHandler(nil)
        }

        // Atomic swap: UI, API, user, token, and resolvedBaseURL now come from one verified snapshot.
        self.activeSession = newSession
        self.authErrorMessage = nil

        let boundSessionId = newSession.id
        await newSession.api.setEndpointChangeHandler { [weak self] newEndpoint in
            Task { @MainActor [weak self] in
                guard let self, var current = self.activeSession, current.id == boundSessionId else { return }
                if current.resolvedBaseURL != newEndpoint {
                    current.resolvedBaseURL = newEndpoint
                    self.activeSession = current
                }
            }
        }

        if !visibleTabs.contains(selectedTab) {
            selectedTab = .home
        }

        if persistAsActive && !newSession.isEphemeral {
            await sessionStore.updateAccountMetadataIfPersisted(newSession.account)
            await sessionStore.setActive(accountId: newSession.account.id)
        }
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        if !newSession.isEphemeral {
            lastServerEntry = newSession.account.serverEntry
        }

        skipMode = await preferencesStore.skipMode(scope: preferenceScope)
        homeRefreshRevision += 1

        await refreshAppearance(for: boundSessionId)
        startHomeEventsSSE(for: boundSessionId)
    }

    private func refreshAppearance(for expectedSessionId: UUID) async {
        guard followServerAccent,
              let session = activeSession,
              session.id == expectedSessionId else {
            if activeSession?.id == expectedSessionId {
                accentColor = OSMTheme.emerald
            }
            return
        }
        let appearance = try? await session.api.fetchServerAppearance()
        guard activeSession?.id == expectedSessionId else { return }
        if let hex = appearance?.themeColor, !hex.isEmpty {
            accentColor = OSMTheme.color(fromHex: hex)
        } else {
            accentColor = OSMTheme.emerald
        }
    }

    private func startHomeEventsSSE(for expectedSessionId: UUID) {
        sseTask?.cancel()
        guard let session = activeSession, session.id == expectedSessionId else { return }
        let stream = OSMHomeEventsStream(api: session.api)
        let accountId = session.account.id
        sseTask = Task { [weak self] in
            for await event in stream.events() {
                guard let self, !Task.isCancelled, self.activeSession?.id == expectedSessionId else { break }
                switch event {
                case .home:
                    self.homeRefreshRevision += 1
                case .items:
                    self.homeRefreshRevision += 1
                case .authExpired:
                    await self.sessionStore.clearToken(for: accountId)
                    guard self.activeSession?.id == expectedSessionId else { break }
                    self.musicPlayer.stop()
                    self.closeVideo()
                    self.activeWebBridge = nil
                    self.searchPresented = false
                    self.musicPlayerSheetPresented = false
                    self.authErrorMessage = "登录已失效，请重新登录"
                    self.activeSession = nil
                    self.savedAccounts = await self.sessionStore.savedAccounts()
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
