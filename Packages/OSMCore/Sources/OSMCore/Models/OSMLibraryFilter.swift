import Foundation

/// What a library is narrowed down to. Values of one kind widen the result, different kinds narrow it.
public struct OSMLibraryFilter: Sendable, Codable, Equatable {
    /// `IsUnplayed`, `IsPlayed` or `IsFavorite`; empty for everything.
    public var status = ""
    public var genres: Set<String> = []
    public var tags: Set<String> = []
    public var years: Set<String> = []

    public init() {}

    public var activeCount: Int {
        (status.isEmpty ? 0 : 1) + genres.count + tags.count + years.count
    }
}

/// The values a library can be filtered by, as listed by the server.
public struct OSMLibraryFacets: Sendable, Decodable, Equatable {
    public let genres: [String]
    public let tags: [String]
    /// Newest first.
    public let years: [String]

    enum CodingKeys: String, CodingKey {
        case genres = "Genres"
        case tags = "Tags"
        case years = "Years"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func values(_ key: CodingKeys) throws -> [String] {
            // The server splits its filter parameters at commas, so a value containing one never matches.
            try (c.decodeIfPresent([String].self, forKey: key) ?? []).filter { !$0.isEmpty && !$0.contains(",") }
        }
        genres = try values(.genres)
        tags = try values(.tags)
        years = try values(.years).sorted(by: >)
    }
}
