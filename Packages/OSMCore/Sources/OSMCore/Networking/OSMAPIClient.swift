import Foundation

public enum OSMAPIError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case unauthorized(String)
    case forbidden(String)
    case untrustedRedirect(String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)
    case transportError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "无效的请求地址：\(url)"
        case .unauthorized(let msg):
            return msg.isEmpty ? "登录已失效，请重新登录" : msg
        case .forbidden(let msg):
            return msg.isEmpty ? "当前账号没有权限执行该操作" : msg
        case .untrustedRedirect:
            return "服务器重定向到未核验的地址，已拦截以保护凭据安全"
        case .httpError(let code, let msg):
            return msg.isEmpty ? "服务器返回错误 (\(code))" : msg
        case .decodingError(let msg):
            return "数据解析失败：\(msg)"
        case .transportError(let msg):
            return msg
        }
    }
}

private struct OSMErrorDetailPayload: Decodable {
    let detail: String?
    let message: String?
}

/// Primary async/await API client for OSM.
/// Uses one unified `X-Emby-Token` header for both `/api/tv/*` media routes and `/api/*` admin routes,
/// pins a consistent `User-Agent` (required for 115 302 direct-play), and resolves Cloudflare dynamic ports
/// transparently through `OSMServerRouteResolver`.
public actor OSMAPIClient {
    public nonisolated let serverEntry: String
    public nonisolated let identity: OSMClientIdentity
    public private(set) var accessToken: String
    public private(set) var userId: String
    /// Sent along with every media request while the preferences are locked on this device.
    private var lockedPreferences: String?

    private let session: URLSession
    private let routeResolver: OSMServerRouteResolver
    private let redirectDelegate = OSMSameOriginRedirectDelegate()
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(
        serverEntry: String,
        identity: OSMClientIdentity,
        accessToken: String = "",
        userId: String = "",
        session: URLSession = .shared,
        routeResolver: OSMServerRouteResolver? = nil
    ) {
        let normalized = OSMURLNormalizer.normalizeBaseURL(serverEntry)
        self.serverEntry = normalized
        self.identity = identity
        self.accessToken = accessToken
        self.userId = userId
        self.session = session
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()

        if let routeResolver {
            self.routeResolver = routeResolver
        } else {
            let probeSession = session
            let probeIdentity = identity
            self.routeResolver = OSMServerRouteResolver { entry in
                try await Self.probeEntry(entry, session: probeSession, identity: probeIdentity)
            }
        }
    }

    public func setEndpointChangeHandler(_ handler: (@Sendable (String) -> Void)?) async {
        if let handler {
            await routeResolver.setEndpointChangeHandler { _, endpoint in
                handler(endpoint)
            }
        } else {
            await routeResolver.setEndpointChangeHandler(nil)
        }
    }

    public func updateSession(accessToken: String, userId: String, serverId: String? = nil) async {
        self.accessToken = accessToken
        self.userId = userId
        if let serverId, !serverId.isEmpty {
            await routeResolver.restore(entry: serverEntry, serverId: serverId)
        }
    }

    public func currentEndpoint() async throws -> String {
        try await routeResolver.endpoint(for: serverEntry)
    }

    @discardableResult
    public func invalidateEndpoint(failedTarget: String, force: Bool = false) async -> Bool {
        await routeResolver.invalidate(entry: serverEntry, failedTarget: failedTarget, force: force)
    }

    public var encodedUserPath: String {
        let encoded = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        return "/api/tv/Users/\(encoded)"
    }

    // MARK: - Server Probe & Cloudflare Redirect Resolution

    public static func probeEntry(
        _ entry: String,
        session: URLSession = .shared,
        identity: OSMClientIdentity
    ) async throws -> OSMProbedInstance {
        let normalized = OSMURLNormalizer.normalizeBaseURL(entry)
        guard let healthURL = URL(string: "\(normalized)/api/health") else {
            throw OSMServerRouteError.invalidEntryURL
        }

        let noRedirectDelegate = NoRedirectSessionDelegate()
        let probeSession = URLSession(configuration: session.configuration, delegate: noRedirectDelegate, delegateQueue: nil)
        defer { probeSession.invalidateAndCancel() }

        var healthReq = URLRequest(url: healthURL)
        healthReq.httpMethod = "GET"
        healthReq.timeoutInterval = 8
        for (k, v) in identity.headers() { healthReq.setValue(v, forHTTPHeaderField: k) }

        var resolvedBase = normalized
        do {
            let (_, resp) = try await probeSession.data(for: healthReq)
            if let http = resp as? HTTPURLResponse,
               (300...399).contains(http.statusCode),
               let location = http.value(forHTTPHeaderField: "Location") {
                resolvedBase = try OSMServerRouteResolver.validatedRedirectDestination(
                    entry: normalized,
                    location: location
                )
            }
        } catch let routeErr as OSMServerRouteError {
            throw routeErr
        } catch {
            // Fall through to public info check in case `/api/health` is behind a custom proxy.
        }

        guard let infoURL = URL(string: "\(resolvedBase)/api/tv/System/Info/Public") else {
            throw OSMServerRouteError.invalidEntryURL
        }
        var infoReq = URLRequest(url: infoURL)
        infoReq.httpMethod = "GET"
        infoReq.timeoutInterval = 8
        infoReq.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in identity.headers() { infoReq.setValue(v, forHTTPHeaderField: k) }

        let (data, resp) = try await probeSession.data(for: infoReq)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw OSMServerRouteError.probeFailed("无法连接到 OSM 媒体服务器，请核对地址")
        }
        let info = try JSONDecoder().decode(OSMServerPublicInfo.self, from: data)
        return OSMProbedInstance(
            address: resolvedBase,
            serverId: info.id,
            serverName: info.serverName,
            isOSM: info.isOSMServer
        )
    }

    public func probeAndRegister() async throws -> OSMProbedInstance {
        let instance = try await Self.probeEntry(serverEntry, session: session, identity: identity)
        try await routeResolver.register(entry: serverEntry, instance: instance)
        return instance
    }

    // MARK: - Auth

    public func authenticate(username: String, password: String) async throws -> OSMAuthResponse {
        struct LoginBody: Encodable {
            let Username: String
            let Pw: String
        }
        let response: OSMAuthResponse = try await request(
            method: "POST",
            path: "/api/tv/Users/AuthenticateByName",
            body: LoginBody(Username: username, Pw: password),
            authenticated: false
        )
        self.accessToken = response.accessToken
        self.userId = response.user.id
        if let sid = response.serverId ?? response.user.serverId {
            await routeResolver.restore(entry: serverEntry, serverId: sid)
        }
        return response
    }

    public func fetchCurrentUser() async throws -> OSMUser {
        try await request(method: "GET", path: "/api/tv/Users/Me")
    }

    public func fetchServerBranding() async throws -> OSMServerBranding {
        try await request(method: "GET", path: "/api/tv/System/Branding", authenticated: false)
    }

    // MARK: - Account Preferences

    /// Makes the server apply these preferences to this device only; `nil` goes back to those of the account.
    public func lockPreferences(_ preferences: OSMClientPreferences?) {
        lockedPreferences = preferences
            .flatMap { try? encoder.encode(OSMLockedPreferences($0.playback)) }
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private static let clientPreferencesPath = "/api/tv/Users/Me/ClientPreferences"

    public func fetchClientPreferences() async throws -> OSMClientPreferences {
        try await request(method: "GET", path: Self.clientPreferencesPath)
    }

    /// Changes one preference and returns all of them as the server has them afterwards.
    public func savePreference(_ change: OSMPreferenceChange) async throws -> OSMClientPreferences {
        switch change {
        case .skipMode(let value): return try await saveClientPreference("skip_mode", value.rawValue)
        case .showHomeLibraries(let value): return try await saveClientPreference("show_home_libraries", value)
        case .homeCarousel(let value): return try await saveClientPreference("home_carousel", value)
        case .cardSize(let value): return try await saveClientPreference("card_size", value.rawValue)
        case .prefersMusicVideoAudio(let value): return try await saveClientPreference("prefer_music_video_audio", value)
        case .audioPriority(let value): try await savePlaybackPreference("audio_lang_priority", value.isEmpty ? nil : value)
        case .subtitlePriority(let value): try await savePlaybackPreference("subtitle_priority", value.isEmpty ? nil : value)
        case .hideWatchedLatest(let value): try await savePlaybackPreference("hide_watched_latest", value)
        case .showPlaceholderItems(let value): try await savePlaybackPreference("show_placeholder_items", value)
        case .showTotalEpisodeCount(let value): try await savePlaybackPreference("show_total_episode_count", value)
        }
        return try await fetchClientPreferences()
    }

    /// The server leaves alone what is not sent. An explicit `null` returns to the server-wide setting.
    private func savePlaybackPreference<Value: Encodable>(_ key: String, _ value: Value?) async throws {
        try await requestNoContent(method: "POST", path: "/api/tv/Users/Me/PlaybackPreferences", body: [key: value])
    }

    /// These are saved as a whole, and the server resets what is missing. So everything it has just sent goes back,
    /// including what this app does not know. It refuses that if another client has saved something in between.
    private func saveClientPreference(_ key: String, _ value: Any & Sendable) async throws -> OSMClientPreferences {
        let path = Self.clientPreferencesPath
        var attemptsLeft = 3
        while true {
            attemptsLeft -= 1
            let current = try await sendRaw(method: "GET", path: path, query: [], bodyData: nil, authenticated: true)
            guard var values = try? JSONSerialization.jsonObject(with: current) as? [String: Any] else {
                throw OSMAPIError.decodingError("偏好设置格式无效")
            }
            values[key] = value
            let body = try JSONSerialization.data(withJSONObject: values)
            do {
                let saved = try await sendRaw(method: "PUT", path: path, query: [], bodyData: body, authenticated: true)
                return try decoder.decode(OSMClientPreferences.self, from: saved)
            } catch OSMAPIError.httpError(statusCode: 409, _) where attemptsLeft > 0 {
                continue
            } catch let error as DecodingError {
                throw OSMAPIError.decodingError(error.localizedDescription)
            }
        }
    }

    private struct ResumeLibraries: Decodable {
        let libraries: [OSMResumeLibrary]
    }

    public func fetchResumeLibraries() async throws -> [OSMResumeLibrary] {
        let response: ResumeLibraries = try await request(method: "GET", path: "/api/portal/resume-libraries")
        return response.libraries
    }

    /// Chooses whether a library takes part in Continue Watching. The server only takes the whole list.
    public func setResumeLibrary(id: Int, hidden: Bool) async throws -> [OSMResumeLibrary] {
        var hiddenIds = Set(try await fetchResumeLibraries().filter(\.hidden).map(\.id))
        if hidden { hiddenIds.insert(id) } else { hiddenIds.remove(id) }
        let response: ResumeLibraries = try await request(
            method: "PUT",
            path: "/api/portal/resume-libraries",
            body: ["hidden_library_ids": hiddenIds.sorted()]
        )
        return response.libraries
    }

    /// Calls `POST /api/tv/auth/browser-session` and returns any `Set-Cookie` cookies
    /// so an embedded `WKWebView` can open low-frequency OSM admin pages already signed in.
    public func issueBrowserSessionCookies() async throws -> [HTTPCookie] {
        try await issueBrowserSessionCookies(isRetryAfterRouteRefresh: false)
    }

    private func issueBrowserSessionCookies(isRetryAfterRouteRefresh: Bool) async throws -> [HTTPCookie] {
        let base = try await routeResolver.endpoint(for: serverEntry)
        guard let url = URL(string: "\(base)/api/tv/auth/browser-session") else {
            throw OSMAPIError.invalidURL("\(base)/api/tv/auth/browser-session")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        for (k, v) in identity.headers(token: accessToken) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, resp) = try await session.data(for: req, delegate: redirectDelegate)
            guard let http = resp as? HTTPURLResponse else {
                throw OSMAPIError.transportError("服务器响应无效")
            }
            if (300...399).contains(http.statusCode) {
                let location = http.value(forHTTPHeaderField: "Location") ?? ""
                if !isRetryAfterRouteRefresh,
                   serverEntry.lowercased().hasPrefix("https://"),
                   await routeResolver.invalidate(entry: serverEntry, failedTarget: base, force: true),
                   let refreshed = try? await routeResolver.endpoint(for: serverEntry),
                   refreshed != base {
                    return try await issueBrowserSessionCookies(isRetryAfterRouteRefresh: true)
                }
                throw OSMAPIError.untrustedRedirect(location)
            }
            if http.statusCode == 401 {
                let detail = (try? decoder.decode(OSMErrorDetailPayload.self, from: data))
                    .flatMap { $0.detail ?? $0.message } ?? ""
                throw OSMAPIError.unauthorized(detail)
            }
            if http.statusCode == 403 {
                let detail = (try? decoder.decode(OSMErrorDetailPayload.self, from: data))
                    .flatMap { $0.detail ?? $0.message } ?? ""
                throw OSMAPIError.forbidden(detail)
            }
            guard (200...299).contains(http.statusCode) else {
                throw OSMAPIError.httpError(statusCode: http.statusCode, message: "建立后台会话失败")
            }
            let headerFields = (http.allHeaderFields as? [String: String]) ?? [:]
            return HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        } catch let apiError as OSMAPIError {
            throw apiError
        } catch let routeError as OSMServerRouteError {
            throw routeError
        } catch {
            if !isRetryAfterRouteRefresh && base != serverEntry {
                await routeResolver.invalidate(entry: serverEntry, failedTarget: base, force: true)
                return try await issueBrowserSessionCookies(isRetryAfterRouteRefresh: true)
            }
            throw OSMAPIError.transportError(error.localizedDescription)
        }
    }

    public func logout() async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Logout")
        accessToken = ""
    }

    // MARK: - Home & Libraries

    public func fetchPersonalRecommendations(limit: Int = 8) async throws -> [OSMMediaItem] {
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "\(encodedUserPath)/Items/PersonalRecommendations",
            query: [
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "Overview,Genres,PrimaryImageAspectRatio")
            ]
        )
        return page.items
    }

    public func fetchResumeItems(limit: Int = 20) async throws -> [OSMMediaItem] {
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "\(encodedUserPath)/Items/Resume",
            query: [
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "Overview,MediaSources")
            ]
        )
        return page.items
    }

    public func fetchLibraryViews() async throws -> [OSMMediaItem] {
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "\(encodedUserPath)/Views"
        )
        return page.items
    }

    public func fetchLatestItems(parentId: String, limit: Int = 16) async throws -> [OSMMediaItem] {
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "\(encodedUserPath)/Items/Latest",
            query: [
                URLQueryItem(name: "ParentId", value: parentId),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "Overview,Genres")
            ]
        )
        return page.items
    }

    public func fetchLibraryItems(
        parentId: String? = nil,
        includeItemTypes: String? = nil,
        sortBy: String = "DateCreated",
        sortOrder: String = "Descending",
        filters: String? = nil,
        filter: OSMLibraryFilter = OSMLibraryFilter(),
        searchTerm: String? = nil,
        startIndex: Int = 0,
        limit: Int = 40,
        recursive: Bool = true
    ) async throws -> OSMItemsPage<OSMMediaItem> {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Recursive", value: recursive ? "true" : "false"),
            URLQueryItem(name: "Fields", value: "Overview,Genres,PrimaryImageAspectRatio")
        ]
        if let parentId, !parentId.isEmpty {
            query.append(URLQueryItem(name: "ParentId", value: parentId))
        }
        if let includeItemTypes, !includeItemTypes.isEmpty {
            query.append(URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes))
        }
        if let filters, !filters.isEmpty {
            query.append(URLQueryItem(name: "Filters", value: filters))
        } else if !filter.status.isEmpty {
            query.append(URLQueryItem(name: "Filters", value: filter.status))
        }
        for (name, values) in [("Genres", filter.genres), ("Tags", filter.tags), ("Years", filter.years)] where !values.isEmpty {
            query.append(URLQueryItem(name: name, value: values.sorted().joined(separator: ",")))
        }
        if let searchTerm, !searchTerm.isEmpty {
            query.append(URLQueryItem(name: "SearchTerm", value: searchTerm))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Items", query: query)
    }

    /// Genres and tags of a library.
    public func fetchLibraryFacets(parentId: String) async throws -> OSMLibraryFacets {
        try await request(
            method: "GET",
            path: "/api/tv/Items/Filters",
            query: [URLQueryItem(name: "ParentId", value: parentId)]
        )
    }

    /// Years of a library, newest first. Only the route without `/api/tv` lists them, and it is the slower
    /// one: it reads the metadata of every item.
    public func fetchLibraryYears(parentId: String) async throws -> [String] {
        let facets: OSMLibraryFacets = try await request(
            method: "GET",
            path: "/Items/Filters",
            query: [URLQueryItem(name: "ParentId", value: parentId)]
        )
        return facets.years
    }

    public func fetchLibraryFolders(
        libraryId: String,
        folderId: String? = nil,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        startIndex: Int = 0,
        limit: Int = 60
    ) async throws -> OSMItemsPage<OSMMediaItem> {
        let encodedLib = libraryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? libraryId
        var query: [URLQueryItem] = [
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview,Genres,PrimaryImageAspectRatio")
        ]
        if let folderId, !folderId.isEmpty {
            query.append(URLQueryItem(name: "FolderId", value: folderId))
        }
        return try await request(
            method: "GET",
            path: "\(encodedUserPath)/Libraries/\(encodedLib)/Folders",
            query: query
        )
    }

    // MARK: - Maintenance

    public func refreshMetadata(itemId: String, action: OSMMetadataRefresh) async throws -> OSMRefreshRequestResult {
        try await request(
            method: "POST", path: "/api/tv/Items/\(itemId)/Refresh", query: [URLQueryItem(name: "Action", value: action.rawValue)]
        )
    }

    public func fetchRefreshStatus(itemId: String, runId: Int) async throws -> OSMRefreshStatus {
        try await request(method: "GET", path: "/api/tv/Items/\(itemId)/Refresh/\(runId)")
    }

    /// Only for administrators.
    public func scanLibrary(id: String) async throws {
        try await requestNoContent(method: "POST", path: "/api/tv/Items/\(id)/Scan")
    }

    /// Makes a cover out of what is in the folder. Answered once it is done.
    public func generateFolderCover(libraryId: String, folderId: String) async throws {
        try await requestNoContent(
            method: "POST", path: "\(encodedUserPath)/Libraries/\(libraryId)/FolderCover",
            query: [URLQueryItem(name: "FolderId", value: folderId)]
        )
    }

    /// Deletes an item with everything in it, or with `sourceId` only that version of it. The server does so in the background.
    public func deleteItem(itemId: String, sourceId: String? = nil) async throws {
        var path = "/api/tv/Items/\(itemId)"
        if let sourceId {
            // Never the whole item instead.
            guard sourceId.hasPrefix("version-"), let version = Int(sourceId.dropFirst("version-".count)) else {
                throw OSMAPIError.invalidURL(sourceId)
            }
            path += "/Versions/\(version)"
        }
        try await requestNoContent(method: "DELETE", path: path)
    }

    // MARK: - Collections

    /// The collections a movie belongs to.
    public func fetchCollections(itemId: String) async throws -> [OSMMediaItem] {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET", path: "\(encodedUserPath)/Items/\(encoded)/Collections", query: [URLQueryItem(name: "Limit", value: "60")]
        )
        return page.items
    }

    /// The collections with movies in a library.
    public func fetchCollections(libraryId: String, startIndex: Int = 0, limit: Int = 60) async throws -> OSMItemsPage<OSMMediaItem> {
        let encoded = libraryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? libraryId
        return try await request(
            method: "GET",
            path: "\(encodedUserPath)/Libraries/\(encoded)/Collections",
            query: [
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit))
            ]
        )
    }

    // MARK: - Music Library

    public func fetchMusicRecommended(parentId: String, frequentLimit: Int = 12) async throws -> OSMMusicRecommendedResponse {
        try await request(
            method: "GET",
            path: "\(encodedUserPath)/Music",
            query: [
                URLQueryItem(name: "ParentId", value: parentId),
                URLQueryItem(name: "Tab", value: "recommended"),
                URLQueryItem(name: "FrequentLimit", value: String(frequentLimit))
            ]
        )
    }

    public func fetchMusicGroups(
        parentId: String,
        tab: String,
        key: String? = nil,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        startIndex: Int = 0,
        limit: Int = 60
    ) async throws -> OSMMusicGroupsResponse {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "ParentId", value: parentId),
            URLQueryItem(name: "Tab", value: tab),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit))
        ]
        if let key, !key.isEmpty {
            query.append(URLQueryItem(name: "Key", value: key))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Music", query: query)
    }

    public func fetchMusicTracks(
        _ list: OSMMusicTrackQuery, startIndex: Int = 0, limit: Int = OSMMusicListRest.pageSize
    ) async throws -> OSMMusicTracksResponse {
        // Playlists reach across libraries.
        var query = list.parentId.isEmpty ? [] : [URLQueryItem(name: "ParentId", value: list.parentId)]
        query += [
            URLQueryItem(name: "Tab", value: list.tab),
            URLQueryItem(name: "SortBy", value: list.sortBy),
            URLQueryItem(name: "SortOrder", value: list.sortOrder),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit))
        ]
        if let key = list.key, !key.isEmpty {
            query.append(URLQueryItem(name: "Key", value: key))
        }
        if let albumKey = list.albumKey, !albumKey.isEmpty {
            query.append(URLQueryItem(name: "AlbumKey", value: albumKey))
        }
        if list.audioOnly {
            query.append(URLQueryItem(name: "AudioOnly", value: "1"))
        }
        if list.tracksOnly {
            query.append(URLQueryItem(name: "Tracks", value: "1"))
        }
        if let shuffleSeed = list.shuffleSeed {
            query.append(URLQueryItem(name: "ShuffleSeed", value: shuffleSeed))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Music", query: query)
    }

    // MARK: - Music Playlists

    /// The account's own playlists and those shared with it. With `itemId`, each also tells whether it has that song.
    public func fetchMusicPlaylists(parentId: String? = nil, itemId: String? = nil) async throws -> [OSMMusicGroup] {
        var query = [URLQueryItem(name: "Tab", value: "playlists")]
        if let parentId { query.append(URLQueryItem(name: "ParentId", value: parentId)) }
        if let itemId { query.append(URLQueryItem(name: "ItemId", value: itemId)) }
        let response: OSMMusicGroupsResponse = try await request(method: "GET", path: "\(encodedUserPath)/Music", query: query)
        return response.playlists
    }

    /// Returns the existing playlist when there already is one of that name.
    public func createMusicPlaylist(name: String) async throws -> OSMMusicGroup {
        try await request(method: "POST", path: "\(encodedUserPath)/Music/Playlists", body: ["Name": name])
    }

    /// Only for its owner. The songs stay in the library.
    public func deleteMusicPlaylist(key: String) async throws {
        try await requestNoContent(method: "DELETE", path: "\(encodedUserPath)/Music/Playlists/\(key)")
    }

    public func addToMusicPlaylist(key: String, itemId: String) async throws {
        try await requestNoContent(method: "POST", path: "\(encodedUserPath)/Music/Playlists/\(key)/Items/\(itemId)")
    }

    public func removeFromMusicPlaylist(key: String, itemId: String) async throws {
        try await requestNoContent(method: "DELETE", path: "\(encodedUserPath)/Music/Playlists/\(key)/Items/\(itemId)")
    }

    // MARK: - Music Videos

    /// The song a music video belongs to, if the server knows it.
    public func fetchRelatedMusicTrack(videoId: String, title: String) async throws -> String? {
        struct Response: Decodable {
            let itemId: String?
            enum CodingKeys: String, CodingKey { case itemId = "ItemId" }
        }
        let response: Response = try await request(
            method: "GET", path: "\(encodedUserPath)/Music/RelatedTrack/\(videoId)", query: [URLQueryItem(name: "Title", value: title)]
        )
        return response.itemId
    }

    /// Which parts of the song are heard where in the music video. The first time the server compares the two files,
    /// which can take it more than a minute.
    public func fetchMusicVideoSync(
        trackId: String, videoId: String, title: String, audioSourceId: String, videoSourceId: String, audioStreamIndex: Int?
    ) async throws -> OSMMusicVideoSync {
        var query = [
            URLQueryItem(name: "Title", value: title),
            URLQueryItem(name: "AudioSourceId", value: audioSourceId),
            URLQueryItem(name: "VideoSourceId", value: videoSourceId)
        ]
        if let audioStreamIndex { query.append(URLQueryItem(name: "AudioStreamIndex", value: String(audioStreamIndex))) }
        return try await request(method: "GET", path: "\(encodedUserPath)/Music/VideoSync/\(trackId)/\(videoId)", query: query)
    }

    /// The `.lrc` file next to the song, else the lyrics embedded in it, else what the server finds online and saves as
    /// such a file. Empty when there is nothing anywhere.
    public func fetchMusicLyrics(itemId: String, mediaSourceId: String? = nil) async throws -> OSMMusicLyricsResponse {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        var query: [URLQueryItem] = []
        if let mediaSourceId, !mediaSourceId.isEmpty {
            query.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceId))
        }
        return try await request(method: "POST", path: "/api/tv/Music/\(encoded)/Lyrics", query: query)
    }

    // MARK: - Photos Library (`/api/tv/Users/{uid}/Photos*`)

    public static func numericLibraryId(from rawLibraryId: String) -> Int? {
        let cleaned = rawLibraryId.replacingOccurrences(of: "library-", with: "")
        return Int(cleaned)
    }

    private struct PhotoLibraries: Decodable {
        struct Library: Decodable {
            let id: Int
            let count: Int
        }
        let items: [Library]
    }

    /// How many photos each photo library has, by library id (`library-*`).
    public func fetchPhotoLibraryCounts() async throws -> [String: Int] {
        let page: PhotoLibraries = try await request(method: "GET", path: "\(encodedUserPath)/Photos/Libraries")
        return Dictionary(page.items.map { ("library-\($0.id)", $0.count) }, uniquingKeysWith: { first, _ in first })
    }

    public func fetchPhotos(
        libraryId: Int?,
        sort: String = "taken_at",
        order: String = "desc",
        start: Int = 0,
        limit: Int = 80,
        searchQuery: String? = nil,
        dateFrom: String? = nil,
        dateTo: String? = nil,
        personIds: [Int] = [],
        country: String? = nil,
        admin1: String? = nil,
        city: String? = nil,
        /// Nothing from libraries that are kept out of the latest media.
        latestOnly: Bool = false
    ) async throws -> OSMPhotosPageResponse {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "sort", value: sort),
            URLQueryItem(name: "order", value: order),
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let libraryId {
            query.append(URLQueryItem(name: "library_id", value: String(libraryId)))
        }
        if let q = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            query.append(URLQueryItem(name: "q", value: q))
        }
        if let dateFrom, !dateFrom.isEmpty {
            query.append(URLQueryItem(name: "date_from", value: dateFrom))
        }
        if let dateTo, !dateTo.isEmpty {
            query.append(URLQueryItem(name: "date_to", value: dateTo))
        }
        if !personIds.isEmpty {
            query.append(URLQueryItem(name: "person_ids", value: personIds.map(String.init).joined(separator: ",")))
        }
        if let country, !country.isEmpty {
            query.append(URLQueryItem(name: "country", value: country))
        }
        if let admin1, !admin1.isEmpty {
            query.append(URLQueryItem(name: "admin1", value: admin1))
        }
        if let city, !city.isEmpty {
            query.append(URLQueryItem(name: "city", value: city))
        }
        if latestOnly { query.append(URLQueryItem(name: "latest_only", value: "true")) }
        return try await request(method: "GET", path: "\(encodedUserPath)/Photos", query: query)
    }

    public func fetchPhotoDetail(photoId: Int) async throws -> OSMPhotoDetailResponse {
        try await request(method: "GET", path: "\(encodedUserPath)/Photos/\(photoId)")
    }

    /// The file as it is in the library.
    public func fetchPhotoFile(photoId: Int) async throws -> Data {
        try await sendRaw(
            method: "GET", path: "\(encodedUserPath)/Photos/\(photoId)/Image",
            query: [URLQueryItem(name: "size", value: OSMPhotoImageSize.original.rawValue)], bodyData: nil, authenticated: true
        )
    }

    public func fetchPhotoEnhanceStatus() async throws -> OSMPhotoEnhanceStatus {
        try await request(method: "GET", path: "\(encodedUserPath)/Photos/Enhance/Status")
    }

    /// The super-resolution model, about 5 MB.
    public func fetchPhotoUpscaleModel() async throws -> Data {
        try await sendRaw(method: "GET", path: "\(encodedUserPath)/Photos/Enhance/Models/sr", query: [], bodyData: nil, authenticated: true)
    }

    /// Has the server get that model from the internet. Answered once it is there. Only for administrators.
    public func installPhotoUpscaleModel() async throws -> OSMPhotoEnhanceStatus {
        try await request(method: "POST", path: "\(encodedUserPath)/Photos/Enhance/Download", body: ["component": "enhance_sr"])
    }

    /// Adds a JPEG to the library beside the photo it was made from, which is not touched. Returns the name of the new file.
    public func saveEnhancedCopy(photoId: Int, jpeg: Data) async throws -> String? {
        struct Copy: Decodable { let filename: String? }
        let data = try await sendRaw(
            method: "POST", path: "\(encodedUserPath)/Photos/\(photoId)/EnhancedCopy", query: [],
            bodyData: jpeg, contentType: "image/jpeg", authenticated: true
        )
        return (try? decoder.decode(Copy.self, from: data))?.filename
    }

    public func fetchPhotoTimeline(libraryId: Int?) async throws -> OSMPhotoTimelineResponse {
        var query: [URLQueryItem] = []
        if let libraryId {
            query.append(URLQueryItem(name: "library_id", value: String(libraryId)))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Photos/Timeline", query: query)
    }

    public func fetchPhotoPeople(libraryId: Int?) async throws -> OSMPhotoPeopleResponse {
        var query: [URLQueryItem] = []
        if let libraryId {
            query.append(URLQueryItem(name: "library_id", value: String(libraryId)))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Photos/People", query: query)
    }

    public func fetchPhotoPlaces(libraryId: Int?) async throws -> OSMPhotoPlacesResponse {
        var query: [URLQueryItem] = []
        if let libraryId {
            query.append(URLQueryItem(name: "library_id", value: String(libraryId)))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Photos/Places", query: query)
    }

    public func fetchFavoriteItems(startIndex: Int = 0, limit: Int = 40) async throws -> OSMItemsPage<OSMMediaItem> {
        try await fetchLibraryItems(
            sortBy: "DateCreated",
            sortOrder: "Descending",
            filters: "IsFavorite",
            startIndex: startIndex,
            limit: limit
        )
    }

    // MARK: - Detail, Seasons, Episodes & User Actions

    public func fetchItemDetail(itemId: String) async throws -> OSMMediaItem {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await request(
            method: "GET",
            path: "\(encodedUserPath)/Items/\(encoded)"
        )
    }

    /// The person as an item: name, portrait and biography (`overview`).
    public func fetchPerson(personId: String) async throws -> OSMMediaItem {
        let encoded = personId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? personId
        return try await request(method: "GET", path: "/api/tv/Persons/\(encoded)")
    }

    /// Works of a person in the visible libraries, in the order they were added; the server offers no other.
    public func fetchPersonItems(
        personId: String,
        includeItemTypes: String,
        startIndex: Int = 0,
        limit: Int
    ) async throws -> OSMItemsPage<OSMMediaItem> {
        let encoded = personId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? personId
        return try await request(
            method: "GET",
            path: "/api/tv/Persons/\(encoded)/Items",
            query: [
                URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes),
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit))
            ]
        )
    }

    public func fetchSeasons(seriesId: String) async throws -> [OSMMediaItem] {
        let encoded = seriesId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesId
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "/api/tv/Shows/\(encoded)/Seasons",
            query: [URLQueryItem(name: "UserId", value: userId)]
        )
        return page.items
    }

    public func fetchEpisodes(seriesId: String, seasonId: String? = nil, startIndex: Int = 0, limit: Int = 100) async throws -> OSMItemsPage<OSMMediaItem> {
        let encoded = seriesId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesId
        var query = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview,MediaSources")
        ]
        if let seasonId, !seasonId.isEmpty {
            query.append(URLQueryItem(name: "SeasonId", value: seasonId))
        }
        return try await request(method: "GET", path: "/api/tv/Shows/\(encoded)/Episodes", query: query)
    }

    /// Part of a season in episode order, from `anchorId` on if that is given, otherwise from `startIndex` on.
    /// Servers that do not know pages answer with the whole season.
    public func fetchEpisodePage(
        seriesId: String, seasonId: String, anchorId: String? = nil, startIndex: Int = 0, limit: Int = OSMEpisodePage.size
    ) async throws -> OSMEpisodePage {
        let encoded = seriesId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesId
        var query = [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "SeasonId", value: seasonId),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview,MediaSources")
        ]
        if let anchorId {
            query.append(URLQueryItem(name: "AnchorId", value: anchorId))
        } else {
            query.append(URLQueryItem(name: "StartIndex", value: String(startIndex)))
        }
        do {
            return OSMEpisodePage(try await request(method: "GET", path: "/api/tv/Shows/\(encoded)/EpisodePage", query: query))
        } catch OSMAPIError.httpError(statusCode: 404, _) {
            return OSMEpisodePage(try await fetchEpisodes(seriesId: seriesId, seasonId: seasonId, startIndex: startIndex))
        }
    }

    /// What to show of a season first: the part from `anchorId` on, without one the part with the first episode that
    /// has not been watched. A season short enough for one page always comes whole.
    public func fetchOpeningEpisodes(seriesId: String, seasonId: String, anchorId: String?) async throws -> OSMEpisodePage {
        guard let anchorId else {
            let first = try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId)
            var page = first
            while page.firstUnwatched == nil, page.hasLater {
                let next = try await fetchEpisodePage(
                    seriesId: seriesId, seasonId: seasonId, startIndex: page.end, limit: OSMEpisodePage.maximumSize
                )
                guard next.end > page.end else { break }
                page = next
            }
            return page.firstUnwatched == nil ? first : page
        }
        var page = try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId, anchorId: anchorId)
        if page.hasEarlier, page.total <= OSMEpisodePage.size {
            page.add(try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId, limit: page.start))
        }
        return page
    }

    /// The same part of the season again, with its current state.
    public func refetchEpisodes(_ page: OSMEpisodePage, seriesId: String, seasonId: String) async throws -> OSMEpisodePage {
        func part(from start: Int) async throws -> OSMEpisodePage {
            let limit = min(max(page.end - start, 1), OSMEpisodePage.maximumSize)
            return try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId, startIndex: start, limit: limit)
        }
        var result = try await part(from: page.start)
        while result.end < page.end, result.hasLater {
            let next = try await part(from: result.end)
            guard next.end > result.end else { break }
            result.add(next)
        }
        return result
    }

    /// The playable episode before `item`, going back into the season before but leaving specials alone.
    public func fetchPreviousEpisode(of item: OSMMediaItem) async throws -> OSMMediaItem? {
        guard let seriesId = item.seriesId, let seasonId = item.seasonId ?? item.parentId else { return nil }
        let page = try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId, anchorId: item.id, limit: 1)
        guard let index = page.items.firstIndex(where: { $0.id == item.id }) else { return nil }
        if let previous = page.items[..<index].last(where: \.isPlayable) { return previous }
        if let previous = try await lastPlayableEpisode(seriesId: seriesId, seasonId: seasonId, before: page.start) {
            return previous
        }
        guard let number = item.parentIndexNumber, number > 1,
              let season = try await fetchSeasons(seriesId: seriesId).last(where: { (1..<number).contains($0.indexNumber ?? 0) })
        else { return nil }
        let count = try await fetchEpisodePage(seriesId: seriesId, seasonId: season.id, limit: 1).total
        return try await lastPlayableEpisode(seriesId: seriesId, seasonId: season.id, before: count)
    }

    private func lastPlayableEpisode(seriesId: String, seasonId: String, before end: Int) async throws -> OSMMediaItem? {
        var end = end
        while end > 0 {
            let start = max(0, end - 10)
            let page = try await fetchEpisodePage(seriesId: seriesId, seasonId: seasonId, startIndex: start, limit: end - start)
            if let episode = page.items.last(where: \.isPlayable) { return episode }
            end = start
        }
        return nil
    }

    /// The episode the server recommends playing next for a series (in-progress first, otherwise the
    /// first playable one), optionally restricted to one season. `nil` when nothing is playable.
    public func fetchPlaybackTarget(seriesId: String, seasonId: String? = nil) async throws -> OSMMediaItem? {
        let encoded = seriesId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesId
        var query = [URLQueryItem(name: "Fields", value: "Id,SeasonId")]
        if let seasonId, !seasonId.isEmpty {
            query.append(URLQueryItem(name: "SeasonId", value: seasonId))
        }
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "/api/tv/Shows/\(encoded)/PlaybackTarget",
            query: query
        )
        return page.items.first
    }

    /// The next playable episode, continuing into the following season. `nil` after the last one.
    public func fetchNextEpisode(itemId: String) async throws -> OSMMediaItem? {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let page: OSMItemsPage<OSMMediaItem> = try await request(method: "GET", path: "/api/tv/Items/\(encoded)/NextEpisode")
        return page.items.first
    }

    public func fetchSimilarItems(itemId: String, limit: Int = 12) async throws -> [OSMMediaItem] {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let page: OSMItemsPage<OSMMediaItem> = try await request(
            method: "GET",
            path: "/api/tv/Items/\(encoded)/Similar",
            query: [URLQueryItem(name: "Limit", value: String(limit))]
        )
        return page.items
    }

    public func setFavorite(itemId: String, isFavorite: Bool) async throws {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        try await requestNoContent(
            method: isFavorite ? "POST" : "DELETE",
            path: "\(encodedUserPath)/FavoriteItems/\(encoded)"
        )
    }

    public func setPlayed(itemId: String, played: Bool) async throws {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        try await requestNoContent(
            method: played ? "POST" : "DELETE",
            path: "\(encodedUserPath)/PlayedItems/\(encoded)"
        )
    }

    public func hideFromResume(itemId: String) async throws {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        try await requestNoContent(
            method: "POST",
            path: "\(encodedUserPath)/Items/\(encoded)/HideFromResume"
        )
    }

    // MARK: - Playback, Danmaku & Progress Reporting

    public func fetchPlaybackInfo(itemId: String) async throws -> OSMPlaybackInfoResponse {
        try await fetchPlaybackInfo(itemId: itemId, playSessionId: nil)
    }

    /// `playSessionId` is for something that plays as part of a session already running.
    public func fetchPlaybackInfo(itemId: String, playSessionId: String?) async throws -> OSMPlaybackInfoResponse {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        var query = [URLQueryItem(name: "UserId", value: userId)]
        if let playSessionId { query.append(URLQueryItem(name: "PlaySessionId", value: playSessionId)) }
        return try await request(method: "POST", path: "/api/tv/Items/\(encoded)/PlaybackInfo", query: query)
    }

    /// Timeline previews of a media source, or `nil` when the server has not generated any (HTTP 204).
    public func fetchPreviewThumbnails(itemId: String, mediaSourceId: String) async throws -> OSMPreviewThumbnails? {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let data = try await sendRaw(
            method: "GET",
            path: "/api/tv/Items/\(encoded)/PreviewThumbnails",
            query: [URLQueryItem(name: "MediaSourceId", value: mediaSourceId)],
            bodyData: nil,
            authenticated: true
        )
        guard !data.isEmpty else { return nil }
        do {
            return try decoder.decode(OSMPreviewThumbnails.self, from: data)
        } catch {
            throw OSMAPIError.decodingError(error.localizedDescription)
        }
    }

    /// One of those previews as a JPEG.
    public func fetchPreviewThumbnail(itemId: String, mediaSourceId: String, frame: OSMPreviewThumbnails.Frame) async throws -> Data {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await sendRaw(
            method: "GET",
            path: "/api/tv/Items/\(encoded)/PreviewThumbnails/\(frame.index)",
            query: [
                URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
                URLQueryItem(name: "tag", value: frame.imageTag)
            ],
            bodyData: nil,
            authenticated: true
        )
    }

    /// The comments of the two minutes from `start` on. Asked for as this device's own choice, whatever the user's switch
    /// on the server says, which may not have been reached.
    public func fetchDanmaku(itemId: String, playSessionId: String, start: TimeInterval) async throws -> OSMDanmakuResponse {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await request(method: "GET", path: "/api/tv/Items/\(encoded)/Danmaku", query: [
            URLQueryItem(name: "start", value: String(Int(start * 1000))),
            URLQueryItem(name: "session", value: String(playSessionId.prefix(100))),
            URLQueryItem(name: "local", value: "true")
        ])
    }

    public func fetchDanmakuPreference() async throws -> OSMDanmakuPreference {
        try await request(method: "GET", path: "/api/tv/Users/Me/Danmaku")
    }

    public func setDanmakuEnabled(_ enabled: Bool) async throws {
        try await requestNoContent(method: "POST", path: "/api/tv/Users/Me/Danmaku", body: ["enabled": enabled])
    }

    public func requestSubtitleTranslation(
        itemId: String,
        mediaSourceId: String,
        playSessionId: String,
        payload: OSMSubtitleTranslationRequest
    ) async throws -> OSMSubtitleTranslationResponse {
        let encodedItem = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let encodedSource = mediaSourceId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? mediaSourceId
        var query: [URLQueryItem] = []
        if !playSessionId.isEmpty {
            query.append(URLQueryItem(name: "PlaySessionId", value: playSessionId))
        }
        return try await request(
            method: "POST",
            path: "/api/tv/Items/\(encodedItem)/\(encodedSource)/SubtitleTranslation",
            query: query,
            body: payload
        )
    }

    /// Chapters found since `revision`. Throws a 404 on servers that do not look for them during playback.
    public func fetchLiveChapters(itemId: String, mediaSourceId: String, revision: Int64) async throws -> OSMLiveChapters {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await request(
            method: "GET",
            path: "/api/tv/Items/\(encoded)/LiveChapters",
            query: [
                URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
                URLQueryItem(name: "rev", value: String(revision)),
                URLQueryItem(name: "wait", value: "0")
            ]
        )
    }

    /// The saved subtitle delays of a version in milliseconds by subtitle key. `translationKey` is needed for the
    /// translated subtitle only; the server answers 409 if that has changed.
    public func fetchSubtitleOffsets(itemId: String, mediaSourceId: String, translationKey: String?) async throws -> [String: Int] {
        struct Response: Decodable {
            let offsets: [String: Int]
            enum CodingKeys: String, CodingKey { case offsets = "Offsets" }
        }
        let response: Response = try await request(
            method: "GET",
            path: Self.subtitleOffsetsPath(itemId: itemId, mediaSourceId: mediaSourceId),
            query: translationKey.map { [URLQueryItem(name: "TranslationKey", value: $0)] } ?? []
        )
        return response.offsets
    }

    /// Saves a delay for everyone who plays this version with this subtitle.
    public func saveSubtitleOffset(
        itemId: String, mediaSourceId: String, subtitleKey: String, milliseconds: Int, translationKey: String?
    ) async throws {
        struct Body: Encodable {
            let subtitleKey: String
            let offsetMs: Int
            enum CodingKeys: String, CodingKey { case subtitleKey = "SubtitleKey", offsetMs = "OffsetMs" }
        }
        try await requestNoContent(
            method: "POST",
            path: Self.subtitleOffsetsPath(itemId: itemId, mediaSourceId: mediaSourceId),
            query: translationKey.map { [URLQueryItem(name: "TranslationKey", value: $0)] } ?? [],
            body: Body(subtitleKey: subtitleKey, offsetMs: milliseconds)
        )
    }

    private static func subtitleOffsetsPath(itemId: String, mediaSourceId: String) -> String {
        let encodedItem = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        let encodedSource = mediaSourceId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? mediaSourceId
        return "/api/tv/Items/\(encodedItem)/\(encodedSource)/SubtitleOffsets"
    }

    /// Asks for a converted stream. Without a stream address in the answer the original is to be played.
    public func requestTranscode(itemId: String, request payload: OSMTranscodeRequest) async throws -> OSMTranscodeResponse {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await request(method: "POST", path: "/api/tv/Items/\(encoded)/Transcode", body: payload)
    }

    public func stopTranscode(sessionId: String) async {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        _ = try? await requestNoContent(method: "DELETE", path: "/api/tv/Transcodes/\(encoded)")
    }

    public func reportPlaybackStarted(_ payload: OSMPlaybackReportPayload) async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing", body: payload)
    }

    public func reportPlaybackProgress(_ payload: OSMPlaybackReportPayload) async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing/Progress", body: payload)
    }

    /// `false` when the server could not be reached, so that it is worth trying again.
    @discardableResult
    public func reportPlaybackStopped(_ payload: OSMPlaybackReportPayload) async -> Bool {
        do {
            try await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing/Stopped", body: payload)
            return true
        } catch {
            return !Self.isWorthRetrying(error)
        }
    }

    /// Reports an earlier stop, unless the item has been played elsewhere since. `false` as above.
    public func deliver(_ stop: OSMUnsentStop) async -> Bool {
        struct Item: Decodable {
            struct UserData: Decodable { let LastPlayedDate: String? }
            let UserData: UserData?
        }
        do {
            let encoded = stop.payload.itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? stop.payload.itemId
            let item: Item = try await request(method: "GET", path: "\(encodedUserPath)/Items/\(encoded)")
            if stop.isOutdated(lastPlayed: item.UserData?.LastPlayedDate) { return true }
        } catch {
            return !Self.isWorthRetrying(error)
        }
        return await reportPlaybackStopped(stop.payload)
    }

    private static func isWorthRetrying(_ error: Error) -> Bool {
        switch error {
        case OSMAPIError.transportError, is OSMServerRouteError: true
        case OSMAPIError.httpError(let statusCode, _): statusCode >= 500
        default: false
        }
    }

    // MARK: - Discovery

    private static let discoverPath = "/api/tv/discover"

    public func fetchDiscoveryOptions(kind: OSMDiscoveryItem.Kind) async throws -> OSMDiscoveryOptions {
        try await request(
            method: "GET", path: "\(Self.discoverPath)/options",
            query: [URLQueryItem(name: "media_type", value: kind.rawValue)]
        )
    }

    public func fetchDiscoveryPage(_ filter: OSMDiscoveryFilter, page: Int) async throws -> OSMDiscoveryPage {
        let json: OSMJSONValue = try await request(
            method: "POST", path: "\(Self.discoverPath)/query/\(filter.kind.rawValue)", body: filter.payload(page: page)
        )
        return OSMDiscoveryPage(json, kind: filter.kind)
    }

    /// The results so far with the next page of each kind.
    public func searchDiscovery(_ term: String, continuing search: OSMDiscoverySearch) async throws -> OSMDiscoverySearch {
        let json: OSMJSONValue = try await request(method: "POST", path: "\(Self.discoverPath)/search", body: [
            "query": OSMJSONValue.string(term),
            "movie_page": .int(Int64(search.nextPage(of: .movie))),
            "series_page": .int(Int64(search.nextPage(of: .series))),
        ])
        var search = search
        search.accept(json)
        return search
    }

    public func fetchDiscoverySeries(tmdbId: String) async throws -> OSMDiscoverySeries {
        let encoded = tmdbId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tmdbId
        return try await request(method: "GET", path: "\(Self.discoverPath)/series/\(encoded)")
    }

    public func fetchDiscoveryCredits(of item: OSMDiscoveryItem) async throws -> OSMDiscoveryCredits {
        let encoded = item.tmdbId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? item.tmdbId
        return try await request(method: "GET", path: "\(Self.discoverPath)/media/\(item.kind.rawValue)/\(encoded)/credits")
    }

    public func fetchDiscoveryWorks(personId: String) async throws -> OSMDiscoveryPersonWorks {
        let encoded = personId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? personId
        return try await request(method: "GET", path: "\(Self.discoverPath)/person/\(encoded)/credits")
    }

    /// Subscribes to a movie, or to one season of a series.
    public func subscribe(to item: OSMDiscoveryItem, season: OSMDiscoverySeason? = nil) async throws {
        try await requestNoContent(
            method: "POST", path: "\(Self.discoverPath)/subscribe", body: item.subscription(season: season)
        )
    }

    public func fetchResources(
        from source: OSMResourceSource, for item: OSMDiscoveryItem, season: Int?
    ) async throws -> OSMResourceResults {
        let json: OSMJSONValue = try await request(
            method: "GET", path: source.path, query: source.query(for: item, season: season)
        )
        return OSMResourceResults(json, source: source, season: season)
    }

    /// Makes the server get a resource.
    public func acquire(_ resource: OSMCloudResource, for item: OSMDiscoveryItem, season: Int?) async throws -> OSMAcquisition {
        let acquisition = resource.acquisition(for: item, season: season)
        return try await request(
            method: "POST", path: acquisition.path, query: acquisition.query, body: acquisition.body
        )
    }

    public func fetchAcquireStatus(runId: Int) async throws -> OSMAcquireStatus {
        try await request(method: "GET", path: "\(Self.discoverPath)/acquire-status/\(runId)")
    }

    /// `cursor` is `nil` the first time: the server then only says from where to count.
    public func fetchIngestUpdates(after cursor: String?) async throws -> OSMIngestUpdates {
        try await request(
            method: "GET", path: "\(encodedUserPath)/IngestUpdates",
            query: cursor.map { [URLQueryItem(name: "After", value: $0)] } ?? []
        )
    }

    // MARK: - High-Frequency Admin Endpoints (Same `X-Emby-Token`)

    public func fetchSystemResourceUsage() async throws -> OSMSystemResourceUsage {
        try await request(method: "GET", path: "/api/system/resource-usage")
    }

    public func fetchSubscriptionOverview() async throws -> OSMSubscriptionOverview {
        try await request(method: "GET", path: "/api/subscriptions/overview")
    }

    // MARK: - Core HTTP Transport

    private func request<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        authenticated: Bool = true
    ) async throws -> Response {
        let data = try await sendRaw(method: method, path: path, query: query, bodyData: nil, authenticated: authenticated)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw OSMAPIError.decodingError(error.localizedDescription)
        }
    }

    private func request<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Body,
        authenticated: Bool = true
    ) async throws -> Response {
        let encoded = try encoder.encode(body)
        let data = try await sendRaw(method: method, path: path, query: query, bodyData: encoded, authenticated: authenticated)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw OSMAPIError.decodingError(error.localizedDescription)
        }
    }

    private func requestNoContent(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        authenticated: Bool = true
    ) async throws {
        _ = try await sendRaw(method: method, path: path, query: query, bodyData: nil, authenticated: authenticated)
    }

    private func requestNoContent<Body: Encodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Body,
        authenticated: Bool = true
    ) async throws {
        let encoded = try encoder.encode(body)
        _ = try await sendRaw(method: method, path: path, query: query, bodyData: encoded, authenticated: authenticated)
    }

    private func sendRaw(
        method: String,
        path: String,
        query: [URLQueryItem],
        bodyData: Data?,
        contentType: String = "application/json",
        authenticated: Bool,
        isRetryAfterRouteRefresh: Bool = false
    ) async throws -> Data {
        let base = try await routeResolver.endpoint(for: serverEntry)
        guard var components = URLComponents(string: base + path) else {
            throw OSMAPIError.invalidURL(base + path)
        }
        if !query.isEmpty {
            let existing = components.queryItems ?? []
            components.queryItems = existing + query
            // `URLComponents` leaves "+" as it is, which the server reads as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else {
            throw OSMAPIError.invalidURL(base + path)
        }

        var req = URLRequest(url: url)
        req.httpMethod = method
        if path.contains("/discover/"), path.contains("-resources") {
            req.timeoutInterval = 60
        } else if path.contains("/Music/VideoSync/") {
            // Answered once the server has compared the two files.
            req.timeoutInterval = 90
        } else if path.hasSuffix("/FolderCover") || path.hasSuffix("/EnhancedCopy") {
            req.timeoutInterval = 180
        } else if path.hasSuffix("/Photos/Enhance/Download") {
            req.timeoutInterval = 300
        } else if path.hasSuffix("/SubtitleTranslation") {
            req.timeoutInterval = 15
        } else {
            req.timeoutInterval = 30
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if bodyData != nil {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        for (k, v) in identity.headers(token: authenticated ? accessToken : nil) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if authenticated, path.hasPrefix("/api/tv/") {
            req.setValue(lockedPreferences, forHTTPHeaderField: "X-ETKN-Locked-Preferences")
        }

        do {
            let (data, resp) = try await session.data(for: req, delegate: redirectDelegate)
            guard let http = resp as? HTTPURLResponse else {
                throw OSMAPIError.transportError("服务器响应无效")
            }
            if (200...299).contains(http.statusCode) {
                return data
            }
            if (300...399).contains(http.statusCode) {
                let location = http.value(forHTTPHeaderField: "Location") ?? ""
                if !isRetryAfterRouteRefresh,
                   serverEntry.lowercased().hasPrefix("https://"),
                   await routeResolver.invalidate(entry: serverEntry, failedTarget: base, force: true),
                   let refreshed = try? await routeResolver.endpoint(for: serverEntry),
                   refreshed != base {
                    return try await sendRaw(
                        method: method,
                        path: path,
                        query: query,
                        bodyData: bodyData,
                        contentType: contentType,
                        authenticated: authenticated,
                        isRetryAfterRouteRefresh: true
                    )
                }
                throw OSMAPIError.untrustedRedirect(location)
            }
            let detail = (try? decoder.decode(OSMErrorDetailPayload.self, from: data))
                .flatMap { $0.detail ?? $0.message } ?? ""
            if http.statusCode == 401 {
                throw OSMAPIError.unauthorized(detail)
            }
            if http.statusCode == 403 {
                throw OSMAPIError.forbidden(detail)
            }
            throw OSMAPIError.httpError(statusCode: http.statusCode, message: detail)
        } catch let apiError as OSMAPIError {
            throw apiError
        } catch let routeError as OSMServerRouteError {
            throw routeError
        } catch {
            // If dynamic Cloudflare port changed, invalidate and retry once. A cancelled request says nothing about the route.
            if !isRetryAfterRouteRefresh && base != serverEntry && !Task.isCancelled {
                await routeResolver.invalidate(entry: serverEntry, failedTarget: base, force: true)
                // The server may be getting, saving or deleting it already, only its answer was lost.
                let isSentOnce = path.hasSuffix("-resources/acquire") || path.hasSuffix("/EnhancedCopy") || (method == "DELETE" && path.hasPrefix("/api/tv/Items/"))
                if isSentOnce, (error as? URLError)?.code != .cannotConnectToHost {
                    throw OSMAPIError.transportError(error.localizedDescription)
                }
                return try await sendRaw(
                    method: method,
                    path: path,
                    query: query,
                    bodyData: bodyData,
                    contentType: contentType,
                    authenticated: authenticated,
                    isRetryAfterRouteRefresh: true
                )
            }
            throw OSMAPIError.transportError(error.localizedDescription)
        }
    }
}

/// Shared URLSession task delegate enforcing strict same-origin redirects for credentialed requests
/// (authentication, API calls, browser-session issuance, and SSE).
/// Blocks cross-host redirects, port changes, and HTTPS-to-HTTP downgrades before credentials are sent.
public final class OSMSameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let sourceURL = task.originalRequest?.url ?? task.currentRequest?.url,
              let targetURL = request.url,
              OSMURLNormalizer.isTrustedSameOriginRedirect(from: sourceURL, to: targetURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
