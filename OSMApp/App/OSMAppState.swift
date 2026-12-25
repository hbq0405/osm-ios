import Foundation
import Observation
import OSMCore
import OSMDesignSystem
import OSMPlayer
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
    public let tracks: OSMInitialTracks?
    public let startFromBeginning: Bool
    /// The list a music video was opened from.
    public let musicVideos: OSMMusicQueue?

    public init(
        item: OSMMediaItem, preferredSourceId: String? = nil, tracks: OSMInitialTracks? = nil,
        startFromBeginning: Bool = false, musicVideos: OSMMusicQueue? = nil
    ) {
        self.item = item
        self.preferredSourceId = preferredSourceId
        self.tracks = tracks
        self.startFromBeginning = startFromBeginning
        self.musicVideos = musicVideos
    }
}

enum OSMServerEditError: LocalizedError {
    case addressInUse
    case otherServer(String)

    var errorDescription: String? {
        switch self {
        case .addressInUse: return "已经保存过这个地址的服务器"
        case .otherServer(let name): return "这个地址是另一台服务器「\(name)」，请用「添加新服务器」登录"
        }
    }
}

/// The account may not be kept on this device, although something of it had been saved.
private struct OSMAccountNotKept: LocalizedError {
    var errorDescription: String? { "此账号不保存登录，请重新输入密码" }
}

public struct OSMActiveSession {
    public let id: UUID
    public var account: OSMSavedAccount
    public let user: OSMUser
    public let api: OSMAPIClient
    public let accessToken: String
    public var resolvedBaseURL: String
    public var isEphemeral: Bool
    /// "保存管理员账号", which an administrator has on the server for all clients.
    public var remembersAdmin = false
    /// Typed with "记住密码" on. Saved once the account may be kept.
    var password: String?

    /// Private accounts, and administrators unless they allow it, enter their password every time.
    var mayBeKept: Bool {
        !account.privateAccount && (!user.policy.isAdministrator || remembersAdmin)
    }

    var preferenceScope: OSMPreferenceScope {
        OSMPreferenceScope(serverId: account.serverId, serverEntry: account.serverEntry, userId: user.id)
    }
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
            statusNotice = nil
            refreshTarget = nil
            deletion = nil
            preferences = nil
            confirmedPreferences = nil
            preferencesError = nil
            preferencesTask = nil
            preferencesLocked = false
            ingestMonitor.stop()
            discoveryStates = [:]
            tabPaths = [:]
            unsentStops = [:]
            stopDeliveryTask?.cancel()
            stopDeliveryTask = nil
            if activeSession != nil { loadUnsentStops() }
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
        activeSession?.preferenceScope ?? .global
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
    public var addAccountSheetPresented = false
    public let musicPlayer = OSMMusicPlayerManager()
    /// Bumped after a playlist has been created, deleted or filled here.
    public private(set) var musicPlaylistsRevision = 0
    public var homeRefreshRevision: Int = 0
    /// Pages opened on each tab.
    var tabPaths: [OSMRootTab: NavigationPath] = [:]
    /// Ends of playbacks the server could not be told, by item. Kept until it has them.
    private(set) var unsentStops: [String: OSMUnsentStop] = [:]
    @ObservationIgnored private var stopDeliveryTask: Task<Void, Never>?
    let ingestMonitor: OSMIngestMonitor
    /// What was subscribed to or has come in since the lists showing it were loaded, by `OSMDiscoveryItem.id`.
    private var discoveryStates: [String: OSMDiscoveryState] = [:]
    /// Bumped when a resource asked for here has come in.
    public private(set) var discoveryRevision = 0
    /// Bumped once the server has committed a played / favorite / progress change.
    public private(set) var userStateRevision: Int = 0
    /// Bumped when only the server knows what has changed, as after playback.
    public private(set) var unknownStateRevision: Int = 0
    /// Changes confirmed by the server, in order, for screens to merge into their loaded items.
    public private(set) var userDataChanges: [OSMUserDataChange] = []
    /// Changes still in flight. Only overlaid while rendering, so a failure rolls back exactly.
    private var pendingUserDataChanges: [OSMUserDataChange] = []
    private var userDataTask: Task<Void, Never>?
    public var actionNotice: String?
    /// How a request to the server is coming along.
    var statusNotice: String?
    /// The item whose refresh is being asked about.
    var refreshTarget: OSMMediaItem?
    /// The deletion to be confirmed.
    var deletion: OSMDeletion?
    /// The item last deleted from here, for its page to close.
    private(set) var deletedItemId: String?
    private(set) var folderCoversRevision = 0
    private var isGeneratingCover = false
    public var authErrorMessage: String?
    public var lastServerEntry: String = ""
    public var rememberAccountDefault: Bool = true
    public var savePasswordDefault: Bool = false

    // Appearance & playback settings
    public var accentColor: Color = OSMTheme.emerald
    public var pureBlackMode = false
    /// The account's preferences on the server, including changes on their way there. `nil` until read.
    public private(set) var preferences: OSMClientPreferences?
    /// Why the preferences could not be read the last time.
    public private(set) var preferencesError: String?
    private var confirmedPreferences: OSMClientPreferences? {
        didSet {
            // These decide what the server puts on the home page.
            let shelves: (OSMClientPreferences) -> [Bool] = {
                [$0.playback.hideWatchedLatest, $0.playback.showPlaceholderItems, $0.playback.showTotalEpisodeCount]
            }
            if let old = oldValue, let new = confirmedPreferences, shelves(old) != shelves(new) {
                homeRefreshRevision += 1
            }
        }
    }
    /// This device keeps the preferences as they were when locked, whatever changes in the account.
    public private(set) var preferencesLocked = false
    /// The latest change being saved, after all earlier ones.
    private var preferencesTask: Task<Void, Never>?
    private var preferencesRevision = 0

    private var sseTask: Task<Void, Never>?
    /// The session with a refresh on its way.
    private var pendingHomeRefresh: UUID?
    private var lastHomeRefresh: Date?
    private var sessionTransitionNonce: UInt64 = 0
    /// When the app went to the background.
    private var leftAt: Date?

    public init(
        sessionStore: OSMSessionStore = OSMSessionStore(),
        preferencesStore: OSMPlaybackPreferencesStore = OSMPlaybackPreferencesStore()
    ) {
        self.sessionStore = sessionStore
        self.preferencesStore = preferencesStore
        ingestMonitor = OSMIngestMonitor(store: preferencesStore)
        ingestMonitor.onIngested = { [weak self] run, updates in self?.didIngest(updates, for: run) }
    }

    public var isLoggedIn: Bool {
        activeSession != nil
    }

    public var isAdmin: Bool {
        currentUser?.policy.isAdministrator == true
    }

    public var canDiscover: Bool {
        hasDiscoveryAccess || isAdmin
    }

    /// Whether the server lets this account search TMDb, subscribe and get resources.
    var hasDiscoveryAccess: Bool {
        currentUser?.tvPermissions?.canDiscover == true
    }

    public var visibleTabs: [OSMRootTab] {
        canDiscover ? [.home, .library, .discover, .manage] : [.home, .library, .manage]
    }

    public func bootstrap() async {
        let nonce = nextTransitionNonce()
        isBootstrapping = true
        defer { isBootstrapping = false }

        await sessionStore.clearPrivateCredentials()
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        lastServerEntry = await sessionStore.lastServerEntry()
        rememberAccountDefault = await sessionStore.rememberAccountPreference()
        savePasswordDefault = await sessionStore.savePasswordPreference()

        guard let restored = await sessionStore.activeAccount() else {
            return
        }

        do {
            let newSession = try await restoreSession(account: restored.account, token: restored.token)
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
        customServerName: String? = nil,
        isPasswordTyped: Bool = true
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

        var newSession = OSMActiveSession(
            id: UUID(),
            account: account,
            user: me,
            api: client,
            accessToken: auth.accessToken,
            resolvedBaseURL: resolvedEndpoint,
            isEphemeral: !keepSignedIn
        )
        newSession.password = (keepSignedIn && savePassword && !account.privateAccount) ? password : nil
        if me.policy.isAdministrator, !account.privateAccount {
            newSession.remembersAdmin = (try? await client.fetchRemembersAdmin()) ?? false
        }
        if !newSession.mayBeKept {
            newSession.isEphemeral = true
            if !isPasswordTyped {
                await discard(newSession)
                throw OSMAPIError.unauthorized(OSMAccountNotKept().localizedDescription)
            }
        }

        guard nonce == sessionTransitionNonce else { return }

        try await sessionStore.save(
            account: account,
            token: auth.accessToken,
            password: newSession.password,
            keepSignedIn: keepSignedIn,
            savePassword: keepSignedIn && savePassword,
            mayKeep: newSession.mayBeKept
        )
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        if keepSignedIn {
            lastServerEntry = normalizedEntry
        }
        rememberAccountDefault = keepSignedIn
        savePasswordDefault = keepSignedIn && savePassword

        await commitSession(newSession, persistAsActive: !newSession.isEphemeral)
    }

    public func quickLogin(account: OSMSavedAccount) async throws {
        let nonce = nextTransitionNonce()
        authErrorMessage = nil

        if let token = await sessionStore.token(for: account), !token.isEmpty {
            do {
                let newSession = try await restoreSession(account: account, token: token)
                guard nonce == sessionTransitionNonce else { return }
                await commitSession(newSession, persistAsActive: true)
                return
            } catch let error as OSMAccountNotKept {
                // Leads to the password field.
                throw OSMAPIError.unauthorized(error.localizedDescription)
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
                        customServerName: account.serverName,
                        isPasswordTyped: false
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
                customServerName: account.serverName,
                isPasswordTyped: false
            )
            return
        }

        throw OSMAPIError.unauthorized("账号「\(account.username)」未保存有效凭证，请重新输入密码登录")
    }

    /// Signs in to a saved account that has nothing saved to sign in with.
    func login(to account: OSMSavedAccount, password: String) async throws {
        try await login(
            serverEntry: account.serverEntry,
            username: account.username,
            password: password,
            keepSignedIn: true,
            savePassword: savePasswordDefault,
            customServerName: account.serverName
        )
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

    /// Changes a saved server's address or name. Its accounts stay signed in, so a new address has to lead to the same server.
    public func updateServer(_ server: OSMSavedServer, entry: String, name: String) async throws {
        let entry = OSMURLNormalizer.normalizeBaseURL(entry)
        var serverId = server.serverId
        if entry != server.serverEntry {
            guard !savedServers.contains(where: { $0.id == entry.lowercased() && $0.id != server.id }) else {
                throw OSMServerEditError.addressInUse
            }
            let probed = try await OSMAPIClient(serverEntry: entry, identity: await makeIdentity()).probeAndRegister()
            guard serverId.isEmpty || probed.serverId == serverId else { throw OSMServerEditError.otherServer(probed.serverName) }
            serverId = probed.serverId
        }
        let updated = OSMSavedServer(serverEntry: entry, serverId: serverId, serverName: name, lastUsedAt: server.lastUsedAt)

        let nonce = nextTransitionNonce()
        var movedSession: OSMActiveSession?
        if let current = activeSession, current.account.serverEntry.lowercased() == server.id, entry != server.serverEntry {
            // Tried out before anything is saved.
            movedSession = try await verifyAndBuildSession(
                account: current.account.moved(to: updated), token: current.accessToken, isEphemeral: current.isEphemeral
            )
            movedSession?.remembersAdmin = current.remembersAdmin
            movedSession?.password = current.password
        }
        guard nonce == sessionTransitionNonce else { return }
        try await sessionStore.updateServer(server, to: updated)
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
        lastServerEntry = await sessionStore.lastServerEntry()
        guard nonce == sessionTransitionNonce else { return }
        if let movedSession {
            await commitSession(movedSession, persistAsActive: !movedSession.isEphemeral)
        } else if let account = activeSession?.account, account.serverEntry.lowercased() == server.id {
            activeSession?.account = account.moved(to: updated)
        }
    }

    public func presentAddAccount(forServer serverEntry: String? = nil) {
        addAccountModalServerURL = serverEntry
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
            await sessionStore.clearToken(for: prevAccount.id)
        }
        savedAccounts = await sessionStore.savedAccounts()
        savedServers = await sessionStore.savedServers()
    }

    public func play(
        item: OSMMediaItem, sourceId: String? = nil, tracks: OSMInitialTracks? = nil, startFromBeginning: Bool = false,
        musicVideos: OSMMusicQueue? = nil
    ) {
        if item.type == "Audio" {
            musicPlayer.play(track: item, in: [item], appState: self)
            return
        }
        musicPlayer.yieldToVideo()
        closeVideo()
        let playback = OSMVideoPlayback(
            launch: OSMPlaybackLaunch(
                item: item, preferredSourceId: sourceId, tracks: tracks, startFromBeginning: startFromBeginning,
                musicVideos: musicVideos
            ),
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
        userStateRevision += 1
        homeRefreshRevision += 1
    }

    public func userStateDidChange() {
        unknownStateRevision += 1
        userStateRevision += 1
        homeRefreshRevision += 1
    }

    // MARK: - Unsent Playback Reports

    /// `scope` is the account that was playing, which may no longer be the current one.
    func keepUnsentStop(_ stop: OSMUnsentStop, scope: OSMPreferenceScope) {
        guard scope == preferenceScope else {
            Task {
                var stops = await preferencesStore.unsentStops(scope: scope)
                stops[stop.payload.itemId] = stop
                await preferencesStore.setUnsentStops(stops, scope: scope)
            }
            return
        }
        unsentStops[stop.payload.itemId] = stop
        saveUnsentStops()
        deliverUnsentStops()
    }

    private func loadUnsentStops() {
        let sessionID = sessionID
        let scope = preferenceScope
        Task {
            let stops = await preferencesStore.unsentStops(scope: scope)
            guard self.sessionID == sessionID, !stops.isEmpty else { return }
            unsentStops.merge(stops) { new, _ in new }
            deliverUnsentStops()
        }
    }

    private func saveUnsentStops() {
        let stops = unsentStops
        let scope = preferenceScope
        Task { await preferencesStore.setUnsentStops(stops, scope: scope) }
    }

    /// Tries until the server has them all.
    private func deliverUnsentStops() {
        guard stopDeliveryTask == nil, let api else { return }
        stopDeliveryTask = Task {
            while !unsentStops.isEmpty {
                for (itemId, stop) in unsentStops {
                    let isDone = await api.deliver(stop)
                    guard !Task.isCancelled else { return }
                    guard isDone else { break }
                    // Played again in the meantime, there may be a newer one.
                    if unsentStops[itemId]?.date == stop.date { unsentStops[itemId] = nil }
                    saveUnsentStops()
                    userStateDidChange()
                }
                guard !unsentStops.isEmpty else { break }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
            }
            stopDeliveryTask = nil
        }
    }

    // MARK: - Maintenance

    func refreshMetadata(of item: OSMMediaItem, _ action: OSMMetadataRefresh) {
        maintain("刷新") { api, sessionID in
            let result = try await api.refreshMetadata(itemId: item.id, action: action)
            guard self.sessionID == sessionID else { return }
            guard result.submitted else {
                self.statusNotice = result.reason == "task_already_running" ? "已有刷新任务正在进行，请稍后再试" : "「\(item.name)」没有需要刷新的内容"
                return
            }
            self.statusNotice = "「\(item.name)」开始刷新，完成后会提示"
            if let runId = result.runId {
                guard let status = await self.refreshResult(itemId: item.id, runId: runId, api: api, sessionID: sessionID) else { return }
                switch status {
                case "succeeded": self.statusNotice = "「\(item.name)」已刷新"
                case "partial": self.actionNotice = "「\(item.name)」只刷新了一部分"
                case "cancelled": self.actionNotice = "「\(item.name)」的刷新已取消"
                default: self.actionNotice = "「\(item.name)」刷新失败"
                }
            }
            self.userStateDidChange()
        }
    }

    /// `nil` when it cannot be told: the account has changed, or the server does not answer or takes very long.
    private func refreshResult(itemId: String, runId: Int, api: OSMAPIClient, sessionID: UUID) async -> String? {
        for _ in 0..<200 {
            try? await Task.sleep(for: .seconds(3))
            guard self.sessionID == sessionID else { return nil }
            if let status = try? await api.fetchRefreshStatus(itemId: itemId, runId: runId), status.finished {
                return self.sessionID == sessionID ? status.status : nil
            }
        }
        return nil
    }

    func scan(_ library: OSMMediaItem) {
        maintain("扫描") { api, sessionID in
            try await api.scanLibrary(id: library.id)
            guard self.sessionID == sessionID else { return }
            self.statusNotice = "已提交「\(library.name)」的扫描任务"
        }
    }

    func generateCover(of folder: OSMMediaItem, in library: OSMMediaItem) {
        guard !isGeneratingCover else {
            statusNotice = "正在生成另一个封面，请稍候"
            return
        }
        isGeneratingCover = true
        statusNotice = "正在生成「\(folder.name)」的封面…"
        maintain("生成封面") { api, sessionID in
            defer { self.isGeneratingCover = false }
            try await api.generateFolderCover(libraryId: library.id, folderId: folder.id)
            guard self.sessionID == sessionID else { return }
            self.statusNotice = "「\(folder.name)」的封面已生成"
            self.folderCoversRevision += 1
        }
    }

    /// Reads the item first: lists do not say which versions there are.
    func requestDeletion(of item: OSMMediaItem) {
        maintain("删除") { api, sessionID in
            let detail = try await api.fetchItemDetail(itemId: item.id)
            guard self.sessionID == sessionID else { return }
            self.deletion = OSMDeletion(item: detail)
        }
    }

    func delete(_ deletion: OSMDeletion) {
        maintain("删除") { api, sessionID in
            do {
                try await api.deleteItem(itemId: deletion.item.id, sourceId: deletion.version?.id)
            } catch OSMAPIError.transportError {
                // The server may have deleted it all the same.
                guard self.sessionID == sessionID else { return }
                self.actionNotice = "没有收到服务器的答复，「\(deletion.item.name)」可能已删除，请刷新确认"
                self.userStateDidChange()
                return
            }
            guard self.sessionID == sessionID else { return }
            self.statusNotice = "已提交「\(deletion.item.name)」的删除任务"
            if deletion.version == nil { self.deletedItemId = deletion.item.id }
            // Done in the background, usually by then.
            try? await Task.sleep(for: .seconds(3))
            guard self.sessionID == sessionID else { return }
            self.userStateDidChange()
        }
    }

    private func maintain(_ name: String, _ action: @escaping (OSMAPIClient, UUID) async throws -> Void) {
        guard let api, let sessionID else { return }
        Task {
            do {
                try await action(api, sessionID)
            } catch {
                guard self.sessionID == sessionID else { return }
                statusNotice = nil
                actionNotice = "\(name)失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Discovery

    func displayed(_ item: OSMDiscoveryItem) -> OSMDiscoveryItem {
        guard let state = discoveryStates[item.id] else { return item }
        var item = item
        item.state = state
        return item
    }

    /// Fresh from the server, these already have their latest state.
    func didLoad(_ items: [OSMDiscoveryItem]) {
        for item in items { discoveryStates[item.id] = nil }
    }

    func didSubscribe(to item: OSMDiscoveryItem) {
        var state = displayed(item).state
        state.status = .wanted
        discoveryStates[item.id] = state
    }

    /// Opens a page of the library on the home tab, from wherever a notice was tapped.
    func openOnHome(itemId: String) {
        dismissSheets()
        searchPresented = false
        selectedTab = .home
        tabPaths[.home, default: NavigationPath()].append(OSMDiscoveryRoute.library(itemId: itemId))
    }

    /// Opens a tab, or goes back to its first page when it is the open one, as in the system's apps.
    func select(_ tab: OSMRootTab) {
        if selectedTab == tab { tabPaths[tab] = NavigationPath() }
        selectedTab = tab
    }

    private func didIngest(_ updates: [OSMIngestUpdate], for run: OSMAcquireRun) {
        guard let api, let sessionID, let update = updates.first else { return }
        Task {
            // Of a series only episodes come in.
            let itemId = update.seriesName.isEmpty
                ? update.itemId
                : (try? await api.fetchItemDetail(itemId: update.itemId))?.seriesId
            guard self.sessionID == sessionID else { return }
            var state = discoveryStates[run.itemId] ?? OSMDiscoveryState()
            state.isInLibrary = true
            state.mediaItemId = itemId ?? state.mediaItemId
            discoveryStates[run.itemId] = state
            discoveryRevision += 1
        }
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
                        let page = try await api.fetchOpeningEpisodes(seriesId: seriesId, seasonId: seasonId, anchorId: nil)
                        target = page.firstUnwatched ?? target ?? page.items.first(where: \.isPlayable)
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

    public func playMusic(
        track: OSMMediaItem, in tracks: [OSMMediaItem], rest: OSMMusicListRest? = nil, mode: OSMMusicPlayMode? = nil
    ) {
        musicPlayer.play(track: track, in: tracks, rest: rest, mode: mode, appState: self)
    }

    /// Plays a music video and then the ones after it. `rest` is what the list still has on the server after `videos`.
    public func playMusicVideo(_ video: OSMMediaItem, in videos: [OSMMediaItem], rest: OSMMusicListRest? = nil) {
        play(item: video, musicVideos: OSMMusicQueue(startingAt: video, in: videos, rest: rest))
    }

    // MARK: - Music Playlists

    public func createMusicPlaylist(name: String) async throws -> OSMMusicGroup {
        guard let api else { throw OSMAPIError.unauthorized("请先登录") }
        let playlist = try await api.createMusicPlaylist(name: name)
        musicPlaylistsRevision += 1
        return playlist
    }

    public func deleteMusicPlaylist(_ playlist: OSMMusicGroup) async throws {
        guard let api else { return }
        try await api.deleteMusicPlaylist(key: playlist.key)
        musicPlayer.playlistWasDeleted(playlist.key)
        musicPlaylistsRevision += 1
    }

    public func setMusicPlaylist(_ playlist: OSMMusicGroup, contains track: OSMMediaItem, _ isIncluded: Bool) async throws {
        guard let api else { return }
        if isIncluded {
            try await api.addToMusicPlaylist(key: playlist.key, itemId: track.id)
        } else {
            try await api.removeFromMusicPlaylist(key: playlist.key, itemId: track.id)
            musicPlayer.playlistLostItem(track.id, playlist: playlist.key)
        }
        musicPlaylistsRevision += 1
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

    /// The width of a poster, or the narrowest one of a grid, in the card size chosen by the user.
    func posterWidth(_ width: CGFloat) -> CGFloat {
        width * (preferences?.cardSize ?? .medium).scale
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

    /// A picture of TMDb by its path, by way of the server.
    func discoveryImageURL(_ path: String, tmdbSize: String = "w342", maxWidth: Int = 360) -> URL? {
        guard !resolvedBaseURL.isEmpty else { return nil }
        return OSMPlaybackAddressResolver.tmdbProxyImageURL(
            serverBaseURL: resolvedBaseURL, path: path, tmdbSize: tmdbSize, maxWidth: maxWidth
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

    // MARK: - Account Preferences

    /// An account that is not kept is signed out when the app was left for more than a minute, as iOS may keep the app
    /// running for days. Something still playing means that it has not been left.
    func appDidChangeForeground(_ isForeground: Bool) {
        guard isForeground else {
            leftAt = Date()
            return
        }
        guard let leftAt else { return }
        self.leftAt = nil
        guard let activeSession, !activeSession.mayBeKept else { return }
        guard Date().timeIntervalSince(leftAt) > 60,
              videoPlayback?.session.status.isPlaying != true, !musicPlayer.isPlaying else {
            Task { await refreshRemembersAdmin() }
            return
        }
        dismissSheets()
        Task { await logoutCurrent() }
    }

    /// Reads "保存管理员账号" again. Switched on or off elsewhere, it applies to this device as well.
    func refreshRemembersAdmin() async {
        guard let session = activeSession, session.user.policy.isAdministrator, !session.account.privateAccount,
              let remembers = try? await session.api.fetchRemembersAdmin(),
              // Changed here in the meantime, the answer is out of date.
              sessionID == session.id, activeSession?.remembersAdmin == session.remembersAdmin else { return }
        activeSession?.remembersAdmin = remembers
        if !remembers {
            await stopKeepingAccount()
        } else if activeSession?.isEphemeral == true, rememberAccountDefault {
            try? await keepAccount()
        }
    }

    /// Lets an administrator choose for all clients whether they stay signed in. Applies to this device right away.
    func setRemembersAdmin(_ remembers: Bool) async {
        guard let session = activeSession else { return }
        do {
            let saved = try await session.api.saveRemembersAdmin(remembers)
            guard sessionID == session.id else { return }
            activeSession?.remembersAdmin = saved
            guard saved else {
                await stopKeepingAccount()
                return
            }
            try await keepAccount()
        } catch {
            guard sessionID == session.id else { return }
            actionNotice = "「保存管理员账号」未能保存：\(error.localizedDescription)"
        }
    }

    /// Saves what the account was signed in with, as if it had been allowed from the start.
    private func keepAccount() async throws {
        guard let session = activeSession else { return }
        try await sessionStore.save(
            account: session.account, token: session.accessToken, password: session.password,
            keepSignedIn: true, savePassword: savePasswordDefault
        )
        savedAccounts = await sessionStore.savedAccounts()
        rememberAccountDefault = true
        guard sessionID == session.id else { return }
        activeSession?.isEphemeral = false
    }

    private func stopKeepingAccount() async {
        guard let account = activeSession?.account else { return }
        activeSession?.isEphemeral = true
        await sessionStore.clearCredentials(for: account.id)
    }

    /// Picks up what has been changed in the web client or on another device.
    public func refreshPreferences() async {
        guard let session = activeSession, preferencesTask == nil, !preferencesLocked else { return }
        let revision = preferencesRevision
        var loaded: OSMClientPreferences?
        var failure: String?
        do {
            loaded = try await session.api.fetchClientPreferences()
        } catch {
            failure = error.localizedDescription
        }
        // What was read before a change made here in the meantime is out of date.
        guard sessionID == session.id, revision == preferencesRevision else { return }
        preferencesError = failure
        if let loaded {
            await confirmPreferences(loaded)
        } else if preferences == nil {
            accentColor = OSMTheme.emerald
        }
    }

    /// Shows the change immediately, then saves it for all of the account's devices; on failure it is taken back.
    public func updatePreference(_ change: OSMPreferenceChange) {
        guard let session = activeSession, let current = preferences, !preferencesLocked else { return }
        preferences = current.applying(change)
        preferencesRevision += 1
        let revision = preferencesRevision
        let previous = preferencesTask
        preferencesTask = Task {
            await previous?.value
            guard sessionID == session.id else { return }
            var saved: OSMClientPreferences?
            do {
                saved = try await session.api.savePreference(change)
            } catch {
                guard sessionID == session.id else { return }
                actionNotice = "偏好设置未能保存，已恢复原状态：\(error.localizedDescription)"
            }
            guard sessionID == session.id else { return }
            confirmedPreferences = saved ?? confirmedPreferences
            // Later changes are not part of this answer yet.
            guard revision == preferencesRevision, let confirmed = confirmedPreferences else { return }
            preferencesTask = nil
            await confirmPreferences(confirmed)
        }
    }

    /// Keeps the current preferences on this device, or follows the account again.
    public func setPreferencesLocked(_ locked: Bool) async {
        await preferencesTask?.value
        guard let session = activeSession, locked != preferencesLocked,
              let snapshot = confirmedPreferences else { return }
        preferencesLocked = locked
        // An answer still on its way would replace the snapshot.
        preferencesRevision += 1
        await preferencesStore.setLockedPreferences(locked ? snapshot : nil, scope: session.preferenceScope)
        await session.api.lockPreferences(locked ? snapshot : nil)
        if !locked, sessionID == session.id {
            await refreshPreferences()
        }
    }

    private func confirmPreferences(_ confirmed: OSMClientPreferences) async {
        confirmedPreferences = confirmed
        preferences = confirmed
        accentColor = OSMTheme.color(fromHex: confirmed.themeColor)
        // Where the player reads it.
        await preferencesStore.setSkipMode(confirmed.skipMode, scope: preferenceScope)
    }

    // MARK: - Private

    private func nextTransitionNonce() -> UInt64 {
        sessionTransitionNonce &+= 1
        return sessionTransitionNonce
    }

    /// Signs in with what has been saved, unless the account may not be kept any more.
    private func restoreSession(account: OSMSavedAccount, token: String) async throws -> OSMActiveSession {
        var session = try await verifyAndBuildSession(account: account, token: token, isEphemeral: false)
        if session.user.policy.isAdministrator, !session.account.privateAccount {
            session.remembersAdmin = try await session.api.fetchRemembersAdmin()
        }
        guard session.mayBeKept else {
            await discard(session)
            throw OSMAccountNotKept()
        }
        return session
    }

    private func discard(_ session: OSMActiveSession) async {
        await sessionStore.clearCredentials(for: session.account.id)
        await session.api.logout()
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

        // Before the first page asks for anything.
        let locked = await preferencesStore.lockedPreferences(scope: newSession.preferenceScope)
        await newSession.api.lockPreferences(locked)

        // Atomic swap: UI, API, user, token, and resolvedBaseURL now come from one verified snapshot.
        self.activeSession = newSession
        self.authErrorMessage = nil
        if let locked {
            preferencesLocked = true
            await confirmPreferences(locked)
        }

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

        await refreshPreferences()
        startHomeEventsSSE(for: boundSessionId)
        guard activeSession?.id == boundSessionId else { return }
        await ingestMonitor.start(api: newSession.api, scope: preferenceScope)
    }

    /// Refreshes at most every 30 seconds: a scan and the playback progress announce every single change.
    private func homeDidChange(in sessionID: UUID) {
        guard pendingHomeRefresh != sessionID else { return }
        pendingHomeRefresh = sessionID
        let elapsed = lastHomeRefresh.map { Date.now.timeIntervalSince($0) } ?? .infinity
        Task {
            try? await Task.sleep(for: .seconds(max(2, 30 - elapsed)))
            guard self.sessionID == sessionID else { return }
            pendingHomeRefresh = nil
            // Closing the player refreshes as well.
            guard videoPlayback == nil else { return }
            lastHomeRefresh = .now
            homeRefreshRevision += 1
        }
    }

    private func startHomeEventsSSE(for expectedSessionId: UUID) {
        sseTask?.cancel()
        guard let session = activeSession, session.id == expectedSessionId else { return }
        let stream = OSMHomeEventsStream(api: session.api)
        let accountId = session.account.id
        sseTask = Task { [weak self] in
            var lastRevision: String?
            for await event in stream.events() {
                guard let self, !Task.isCancelled, self.activeSession?.id == expectedSessionId else { break }
                switch event {
                case .home(let revision):
                    // Every connection starts with the current revision.
                    defer { lastRevision = revision }
                    guard let lastRevision, lastRevision != revision else { continue }
                    self.homeDidChange(in: expectedSessionId)
                    self.ingestMonitor.libraryDidChange()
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

    /// `MARKETING_VERSION` in project.yml.
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private func makeIdentity() async -> OSMClientIdentity {
        let deviceId = await sessionStore.deviceId()
        #if os(iOS)
        let deviceName = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        let deviceName = "Mac"
        #endif
        return OSMClientIdentity(appVersion: Self.appVersion, deviceId: deviceId, deviceName: deviceName)
    }
}
