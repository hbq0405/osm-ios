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

    public func fetchServerAppearance() async throws -> OSMServerAppearance {
        try await request(method: "GET", path: "/api/tv/System/Appearance")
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
        parentId: String,
        tab: String,
        key: String? = nil,
        albumKey: String? = nil,
        audioOnly: Bool = false,
        tracksOnly: Bool = false,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        startIndex: Int = 0,
        limit: Int = 100
    ) async throws -> OSMMusicTracksResponse {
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
        if let albumKey, !albumKey.isEmpty {
            query.append(URLQueryItem(name: "AlbumKey", value: albumKey))
        }
        if audioOnly {
            query.append(URLQueryItem(name: "AudioOnly", value: "1"))
        }
        if tracksOnly {
            query.append(URLQueryItem(name: "Tracks", value: "1"))
        }
        return try await request(method: "GET", path: "\(encodedUserPath)/Music", query: query)
    }

    public func fetchMusicLyrics(itemId: String, mediaSourceId: String? = nil) async throws -> OSMMusicLyricsResponse {
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        var query: [URLQueryItem] = []
        if let mediaSourceId, !mediaSourceId.isEmpty {
            query.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceId))
        }
        return try await request(method: "GET", path: "/api/tv/Music/\(encoded)/Lyrics", query: query)
    }

    // MARK: - Photos Library (`/api/tv/Users/{uid}/Photos*`)

    public static func numericLibraryId(from rawLibraryId: String) -> Int? {
        let cleaned = rawLibraryId.replacingOccurrences(of: "library-", with: "")
        return Int(cleaned)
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
        city: String? = nil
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
        return try await request(method: "GET", path: "\(encodedUserPath)/Photos", query: query)
    }

    public func fetchPhotoDetail(photoId: Int) async throws -> OSMPhotoDetailResponse {
        try await request(method: "GET", path: "\(encodedUserPath)/Photos/\(photoId)")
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
        limit: Int = 42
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
        let encoded = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        return try await request(
            method: "POST",
            path: "/api/tv/Items/\(encoded)/PlaybackInfo",
            query: [URLQueryItem(name: "UserId", value: userId)]
        )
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

    public func reportPlaybackStarted(_ payload: OSMPlaybackReportPayload) async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing", body: payload)
    }

    public func reportPlaybackProgress(_ payload: OSMPlaybackReportPayload) async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing/Progress", body: payload)
    }

    public func reportPlaybackStopped(_ payload: OSMPlaybackReportPayload) async {
        _ = try? await requestNoContent(method: "POST", path: "/api/tv/Sessions/Playing/Stopped", body: payload)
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
        if path.contains("/discover/pt-resources") {
            req.timeoutInterval = 60
        } else if path.hasSuffix("/SubtitleTranslation") {
            req.timeoutInterval = 15
        } else {
            req.timeoutInterval = 30
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if bodyData != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        for (k, v) in identity.headers(token: authenticated ? accessToken : nil) {
            req.setValue(v, forHTTPHeaderField: k)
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
                return try await sendRaw(
                    method: method,
                    path: path,
                    query: query,
                    bodyData: bodyData,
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

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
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
