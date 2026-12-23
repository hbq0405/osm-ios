import Foundation

/// Where a title stands with the subscriptions of the server.
public enum OSMSubscriptionStatus: String, Sendable, Codable {
    case none = "NONE"
    case subscribed = "SUBSCRIBED"
    case wanted = "WANTED"
    case paused = "PAUSED"
    case requested = "REQUESTED"
    case pendingRelease = "PENDING_RELEASE"
    case ignored = "IGNORED"

    public var label: String? {
        switch self {
        case .none: nil
        case .subscribed: "已订阅"
        case .wanted: "待订阅"
        case .paused: "已暂停"
        case .requested: "待审核"
        case .pendingRelease: "未发行"
        case .ignored: "已忽略"
        }
    }
}

/// What the server knows about a title or season besides its TMDb data.
public struct OSMDiscoveryState: Sendable, Hashable {
    public var isInLibrary: Bool
    /// The library item to open. Missing when this account may not see it.
    public var mediaItemId: String?
    public var status: OSMSubscriptionStatus

    public init(isInLibrary: Bool = false, mediaItemId: String? = nil, status: OSMSubscriptionStatus = .none) {
        self.isInLibrary = isInLibrary
        self.mediaItemId = mediaItemId
        self.status = status
    }

    init(_ json: OSMJSONValue) {
        let itemId = json["media_item_id"].text
        self.init(
            isInLibrary: json["in_library"].isTrue,
            mediaItemId: itemId.isEmpty ? nil : itemId,
            status: OSMSubscriptionStatus(rawValue: json["subscription_status"].text) ?? .none
        )
    }

    public var label: String? { isInLibrary ? "已入库" : status.label }
    /// Whether "subscribe to everything missing" includes it.
    public var isMissing: Bool { !isInLibrary && status != .subscribed && status != .wanted }
}

/// A movie or series found on TMDb.
public struct OSMDiscoveryItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable, Codable {
        case movie, series

        public var label: String { self == .movie ? "电影" : "剧集" }
        /// The resource searches use TMDb's name for series.
        var resourceName: String { self == .movie ? "movie" : "tv" }
    }

    public var id: String { "\(kind.rawValue):\(tmdbId)" }

    public let tmdbId: String
    public let kind: Kind
    public let title: String
    public let overview: String
    public let posterPath: String
    /// Release of the movie or first episode, `yyyy-MM-dd`.
    public let date: String
    public let voteAverage: Double?
    public var state: OSMDiscoveryState

    public init(
        tmdbId: String, kind: Kind, title: String, overview: String = "", posterPath: String = "",
        date: String = "", voteAverage: Double? = nil, state: OSMDiscoveryState = .init()
    ) {
        self.tmdbId = tmdbId
        self.kind = kind
        self.title = title
        self.overview = overview
        self.posterPath = posterPath
        self.date = date
        self.voteAverage = voteAverage
        self.state = state
    }

    init?(_ json: OSMJSONValue, kind: Kind) {
        let id = json["id"].text
        guard !id.isEmpty else { return nil }
        self.init(
            tmdbId: id,
            kind: kind,
            title: json.first("title", "name", "original_title", "original_name") ?? "未命名",
            overview: json["overview"].text,
            posterPath: json["poster_path"].text,
            date: json.first("release_date", "first_air_date") ?? "",
            voteAverage: json["vote_average"].number.flatMap { $0 > 0 ? $0 : nil },
            state: OSMDiscoveryState(json)
        )
    }

    /// The same title for a movie or series of the library. `nil` without a TMDb ID.
    public init?(_ item: OSMMediaItem) {
        guard let kind: Kind = item.type == "Movie" ? .movie : item.type == "Series" ? .series : nil,
              let tmdbId = item.providerIds?["Tmdb"], !tmdbId.isEmpty else { return nil }
        let isInLibrary = !item.isMissing && !item.isVirtualItem
        self.init(
            tmdbId: tmdbId, kind: kind, title: item.name, overview: item.overview ?? "",
            date: String((item.premiereDate ?? "").prefix(10)), voteAverage: item.tmdbRating,
            state: .init(isInLibrary: isInLibrary, mediaItemId: isInLibrary ? item.id : nil)
        )
    }

    public var year: String { String(date.prefix(4)) }
}

public struct OSMDiscoverySeason: Sendable, Hashable, Identifiable {
    public var id: Int { number }

    public let number: Int
    public let name: String
    public let episodeCount: Int?
    public let airDate: String
    public let posterPath: String
    public var state: OSMDiscoveryState

    init?(_ json: OSMJSONValue) {
        // Specials are not subscribed to.
        guard let number = json["season_number"].int, number > 0 else { return nil }
        self.number = number
        name = json["name"].text.isEmpty ? "第 \(number) 季" : json["name"].text
        episodeCount = json["episode_count"].int
        airDate = json["air_date"].text
        posterPath = json["poster_path"].text
        state = OSMDiscoveryState(json)
    }
}

public struct OSMDiscoverySeries: Sendable, Decodable {
    public let overview: String
    public let posterPath: String
    public let seasons: [OSMDiscoverySeason]

    public init(from decoder: Decoder) throws {
        let json = try OSMJSONValue(from: decoder)
        overview = json["overview"].text
        posterPath = json["poster_path"].text
        seasons = json["seasons"].array.compactMap(OSMDiscoverySeason.init).sorted { $0.number < $1.number }
    }
}

/// Somebody in the cast of a title found on TMDb.
public struct OSMDiscoveryPerson: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let character: String
    public let profilePath: String

    init?(_ json: OSMJSONValue) {
        id = json["id"].text
        name = json["name"].text
        character = json["character"].text
        profilePath = json["profile_path"].text
        if id.isEmpty || name.isEmpty { return nil }
    }
}

public struct OSMDiscoveryCredits: Sendable, Decodable {
    public let cast: [OSMDiscoveryPerson]
    public let backdropPath: String
    public let overview: String

    public init(from decoder: Decoder) throws {
        let json = try OSMJSONValue(from: decoder)
        // Somebody with two roles is listed twice.
        var known: Set<String> = []
        cast = json["cast"].array.compactMap(OSMDiscoveryPerson.init).filter { known.insert($0.id).inserted }
        backdropPath = json["backdrop_path"].text
        overview = json["overview"].text
    }
}

/// What somebody has played in, movies and series together.
public struct OSMDiscoveryPersonWorks: Sendable, Decodable {
    public let biography: String
    public let profilePath: String
    public let works: [OSMDiscoveryItem]

    public init(from decoder: Decoder) throws {
        let json = try OSMJSONValue(from: decoder)
        biography = json["person"]["biography"].text
        profilePath = json["person"]["profile_path"].text
        works = json["works"].array.compactMap {
            OSMDiscoveryItem($0, kind: $0["media_type"].text == "movie" ? .movie : .series)
        }
    }
}

/// One page of titles of one kind.
public struct OSMDiscoveryPage: Sendable {
    /// The server takes no page beyond this one.
    static let lastPage = 500

    public let items: [OSMDiscoveryItem]
    public let page: Int
    public let totalPages: Int

    init(_ json: OSMJSONValue, kind: OSMDiscoveryItem.Kind) {
        items = json["results"].array.compactMap { OSMDiscoveryItem($0, kind: kind) }
        page = json["page"].int ?? 1
        totalPages = min(json["total_pages"].int ?? 1, Self.lastPage)
    }

    public var hasMore: Bool { page < totalPages }
}

/// Search results of both kinds. Each has its own pages, and one may fail while the other goes on.
public struct OSMDiscoverySearch: Sendable {
    public private(set) var items: [OSMDiscoveryItem] = []
    private var pages: [OSMDiscoveryItem.Kind: OSMDiscoveryPage] = [:]
    private var errors: [OSMDiscoveryItem.Kind: String] = [:]

    public init() {}

    /// The page to ask for next, 0 for none.
    public func nextPage(of kind: OSMDiscoveryItem.Kind) -> Int {
        guard let page = pages[kind] else { return 1 }
        return page.hasMore ? page.page + 1 : 0
    }

    public var hasMore: Bool { OSMDiscoveryItem.Kind.allCases.contains { nextPage(of: $0) > 0 } }
    public var error: String? {
        errors.isEmpty ? nil : OSMDiscoveryItem.Kind.allCases.compactMap { errors[$0] }.joined(separator: "；")
    }

    public mutating func accept(_ json: OSMJSONValue) {
        var batches: [[OSMDiscoveryItem]] = []
        for kind in OSMDiscoveryItem.Kind.allCases {
            let source = json["sources"][kind.rawValue]
            guard source != .null else { continue }
            errors[kind] = nil
            if source["error"] != .null {
                errors[kind] = source["error"].text
                continue
            }
            let page = OSMDiscoveryPage(source, kind: kind)
            pages[kind] = page
            batches.append(page.items)
        }
        // Movies and series take turns, so the best match of either is near the top.
        var known = Set(items.map(\.id))
        for index in 0..<(batches.map(\.count).max() ?? 0) {
            for batch in batches where index < batch.count && known.insert(batch[index].id).inserted {
                items.append(batch[index])
            }
        }
    }
}

public struct OSMDiscoveryOption: Sendable, Hashable, Identifiable {
    public var id: String { value }
    public let label: String
    public let value: String
}

public struct OSMDiscoveryOptions: Sendable, Decodable {
    public let genres: [OSMDiscoveryOption]
    public let countries: [OSMDiscoveryOption]
    public let languages: [OSMDiscoveryOption]
    /// Studios of movies, the channels and services of series.
    public let studios: [OSMDiscoveryOption]
    /// Age ratings.
    public let certifications: [OSMDiscoveryOption]

    public init(from decoder: Decoder) throws {
        let json = try OSMJSONValue(from: decoder)
        func options(_ key: String) -> [OSMDiscoveryOption] {
            json[key].array.compactMap {
                let value = $0["value"].text
                return value.isEmpty ? nil : OSMDiscoveryOption(label: $0["label"].text, value: value)
            }
        }
        genres = options("genres")
        countries = options("countries")
        languages = options("languages")
        studios = options("studios")
        certifications = options("ratings")
    }
}

/// Years of release, one or a decade.
public struct OSMDiscoveryPeriod: Sendable, Hashable, Identifiable {
    public var id: String { label }
    public let label: String
    let from: Int?
    let to: Int

    /// The last few years one by one, then decades.
    public static func choices(currentYear: Int) -> [OSMDiscoveryPeriod] {
        let years = (0..<5).map { currentYear - $0 }.map { Self(label: "\($0) 年", from: $0, to: $0) }
        let decades = stride(from: currentYear / 10 * 10, through: 1960, by: -10).map {
            Self(label: "\($0) 年代", from: $0, to: $0 + 9)
        }
        return years + decades + [Self(label: "1960 年以前", from: nil, to: 1959)]
    }
}

public struct OSMDiscoveryFilter: Sendable, Hashable {
    public enum Sort: String, Sendable, CaseIterable {
        case popularity, date, rating

        public var label: String {
            switch self {
            case .popularity: "热度"
            case .date: "上映日期"
            case .rating: "评分"
            }
        }
    }

    public var kind = OSMDiscoveryItem.Kind.movie
    public var sort = Sort.popularity
    public var genre: OSMDiscoveryOption?
    public var country: OSMDiscoveryOption?
    public var language: OSMDiscoveryOption?
    public var period: OSMDiscoveryPeriod?
    public var minimumRating: Int?
    public var certification: OSMDiscoveryOption?
    public var studio: OSMDiscoveryOption?
    public var hidesLibraryItems = false

    public init() {}

    /// How many of the conditions on the filter page are set.
    public var conditionCount: Int {
        [genre, country, language, certification, studio].compactMap { $0 }.count
            + (period == nil ? 0 : 1) + (minimumRating == nil ? 0 : 1)
    }

    public mutating func switchKind(to kind: OSMDiscoveryItem.Kind) {
        guard kind != self.kind else { return }
        self.kind = kind
        // The other kind has other numbers for genres, and channels instead of studios.
        genre = nil
        studio = nil
    }

    /// Only the conditions of the filter page. Kind, order and the library switch stay.
    public mutating func clearConditions() {
        let old = self
        self = Self()
        (kind, sort, hidesLibraryItems) = (old.kind, old.sort, old.hidesLibraryItems)
    }

    func payload(page: Int) -> [String: OSMJSONValue] {
        let sortKey = switch sort {
        case .popularity: "popularity.desc"
        case .date: kind == .movie ? "primary_release_date.desc" : "first_air_date.desc"
        case .rating: "vote_average.desc"
        }
        var body: [String: OSMJSONValue] = [
            "page": .int(Int64(page)), "sort_by": .string(sortKey), "hide_in_library": .bool(hidesLibraryItems),
        ]
        if let genre { body["with_genres"] = .string(genre.value) }
        if let country { body["with_origin_country"] = .string(country.value) }
        if let language { body["with_original_language"] = .string(language.value) }
        if let period {
            if let from = period.from { body["release_date_gte"] = .string("\(from)-01-01") }
            body["release_date_lte"] = .string("\(period.to)-12-31")
        }
        if let minimumRating { body["vote_average_gte"] = .int(Int64(minimumRating)) }
        if let certification { body["rating"] = .string(certification.value) }
        if let studio { body["studios"] = .array([.string(studio.value)]) }
        return body
    }
}

extension OSMDiscoveryItem {
    /// Subscribes to a movie, or to one season of a series.
    func subscription(season: OSMDiscoverySeason?) -> [String: OSMJSONValue] {
        var body: [String: OSMJSONValue] = [
            "tmdb_id": .string(tmdbId),
            "entity_type": .string(season == nil ? "movie" : "season"),
            "name": .string(season.map { "\(title) 第 \($0.number) 季" } ?? title),
            "poster_path": .string(season.map(\.posterPath).flatMap { $0.isEmpty ? nil : $0 } ?? posterPath),
            "release_date": .string(season.map(\.airDate).flatMap { $0.isEmpty ? nil : $0 } ?? date),
            "first_air_date": .string(kind == .series ? date : ""),
            "priority": .int(50),
        ]
        if let season { body["season_number"] = .int(Int64(season.number)) }
        return body
    }
}

extension OSMJSONValue {
    /// The first of these fields with any text.
    func first(_ keys: String...) -> String? {
        keys.lazy.map { self[$0].text }.first { !$0.isEmpty }
    }
}
