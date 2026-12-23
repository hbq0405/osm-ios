import Foundation

// MARK: - Music Library Browse Models (matching OSM `/api/tv/Users/{uid}/Music`)

public struct OSMMusicArtistImage: Sendable, Codable, Equatable, Hashable {
    public let itemId: String
    public let tag: String
    public let index: Int

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case tag = "Tag"
        case index = "Index"
    }
}

public struct OSMMusicGroup: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let key: String
    public let kind: String
    public let name: String
    public let artist: String?
    public let artistKey: String?
    public let count: Int
    public let videoCount: Int
    public let category: String?
    public let sources: [String]?
    public let overview: String?
    public let releaseNotes: [String]?
    public let artworkHash: String?
    public let artistImage: OSMMusicArtistImage?
    public let representativeItemId: String?
    public let imageTags: [String: String]?
    public let primaryImageTag: String?
    public let parentKey: String?
    // Playlists only
    public let isOwner: Bool
    /// Whose playlist it is.
    public let ownerName: String?
    /// Whether it has the song that was asked about.
    public let included: Bool?

    public var id: String { "\(kind):\(key)" }

    public var audioCount: Int {
        max(0, count - videoCount)
    }

    public var displayName: String {
        guard kind == "albums" else { return name }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let category, !category.isEmpty else { return trimmed }
        if trimmed.hasSuffix(" - \(category)") || trimmed.hasSuffix("-\(category)") {
            return trimmed
        }
        return "\(trimmed) - \(category)"
    }

    enum CodingKeys: String, CodingKey {
        case key = "Key"
        case kind = "Kind"
        case name = "Name"
        case artist = "Artist"
        case artistKey = "ArtistKey"
        case count = "Count"
        case videoCount = "VideoCount"
        case category = "Category"
        case sources = "Sources"
        case overview = "Overview"
        case releaseNotes = "ReleaseNotes"
        case artworkHash = "ArtworkHash"
        case artistImage = "ArtistImage"
        case representativeItemId = "Id"
        case imageTags = "ImageTags"
        case primaryImageTag = "PrimaryImageTag"
        case parentKey = "ParentKey"
        case isOwner = "IsOwner"
        case ownerName = "OwnerName"
        case included = "Included"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decodeIfPresent(String.self, forKey: .key)
            ?? c.decodeIfPresent(String.self, forKey: .representativeItemId)
            ?? UUID().uuidString
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "albums"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        artistKey = try c.decodeIfPresent(String.self, forKey: .artistKey)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        videoCount = try c.decodeIfPresent(Int.self, forKey: .videoCount) ?? 0
        category = try c.decodeIfPresent(String.self, forKey: .category)
        sources = try c.decodeIfPresent([String].self, forKey: .sources)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        releaseNotes = try c.decodeIfPresent([String].self, forKey: .releaseNotes)
        artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        artistImage = try c.decodeIfPresent(OSMMusicArtistImage.self, forKey: .artistImage)
        representativeItemId = try c.decodeIfPresent(String.self, forKey: .representativeItemId)
        imageTags = try c.decodeIfPresent([String: String].self, forKey: .imageTags)
        primaryImageTag = try c.decodeIfPresent(String.self, forKey: .primaryImageTag)
        parentKey = try c.decodeIfPresent(String.self, forKey: .parentKey)
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner) ?? false
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName)
        included = try c.decodeIfPresent(Bool.self, forKey: .included)
    }
}

public struct OSMMusicRecommendedResponse: Sendable, Codable {
    public let latest: [OSMMusicGroup]
    public let recent: [OSMMediaItem]
    public let frequent: [OSMMediaItem]
    public let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case latest = "Latest"
        case recent = "Recent"
        case frequent = "Frequent"
        case totalRecordCount = "TotalRecordCount"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        latest = try c.decodeIfPresent([OSMMusicGroup].self, forKey: .latest) ?? []
        recent = try c.decodeIfPresent([OSMMediaItem].self, forKey: .recent) ?? []
        frequent = try c.decodeIfPresent([OSMMediaItem].self, forKey: .frequent) ?? []
        totalRecordCount = try c.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? 0
    }
}

public struct OSMMusicGroupsResponse: Sendable, Codable {
    public let items: [OSMMusicGroup]
    public let playlists: [OSMMusicGroup]
    public let artist: OSMMusicGroup?
    public let videos: [OSMMediaItem]
    public let title: String?
    public let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case playlists = "Playlists"
        case artist = "Artist"
        case videos = "Videos"
        case title = "Title"
        case totalRecordCount = "TotalRecordCount"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([OSMMusicGroup].self, forKey: .items) ?? []
        playlists = try c.decodeIfPresent([OSMMusicGroup].self, forKey: .playlists) ?? []
        artist = try c.decodeIfPresent(OSMMusicGroup.self, forKey: .artist)
        videos = try c.decodeIfPresent([OSMMediaItem].self, forKey: .videos) ?? []
        title = try c.decodeIfPresent(String.self, forKey: .title)
        totalRecordCount = try c.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? (items.count + playlists.count)
    }
}

public struct OSMMusicTracksResponse: Sendable, Codable {
    public let items: [OSMMediaItem]
    public let folders: [OSMMusicGroup]
    public let album: OSMMusicGroup?
    public let playlist: OSMMusicGroup?
    public let videos: [OSMMediaItem]
    public let title: String?
    public let parentKey: String?
    public let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case folders = "Folders"
        case album = "Album"
        case playlist = "Playlist"
        case videos = "Videos"
        case title = "Title"
        case parentKey = "ParentKey"
        case totalRecordCount = "TotalRecordCount"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([OSMMediaItem].self, forKey: .items) ?? []
        folders = try c.decodeIfPresent([OSMMusicGroup].self, forKey: .folders) ?? []
        album = try c.decodeIfPresent(OSMMusicGroup.self, forKey: .album)
        playlist = try c.decodeIfPresent(OSMMusicGroup.self, forKey: .playlist)
        videos = try c.decodeIfPresent([OSMMediaItem].self, forKey: .videos) ?? []
        title = try c.decodeIfPresent(String.self, forKey: .title)
        parentKey = try c.decodeIfPresent(String.self, forKey: .parentKey)
        totalRecordCount = try c.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? items.count
    }
}

public struct OSMMusicLyricsResponse: Sendable, Codable {
    public let text: String?
}

public struct OSMLyricLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let startTime: TimeInterval?
    public let text: String

    public init(id: Int, startTime: TimeInterval?, text: String) {
        self.id = id
        self.startTime = startTime
        self.text = text
    }
}

public struct OSMParsedLyrics: Equatable, Sendable {
    public let synced: Bool
    public let lines: [OSMLyricLine]

    public static let empty = OSMParsedLyrics(synced: false, lines: [])

    public static func parse(_ raw: String?) -> OSMParsedLyrics {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .empty
        }
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        let regex = try? NSRegularExpression(pattern: pattern)

        var timed: [(TimeInterval, String)] = []
        var plain: [String] = []

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let nsLine = line as NSString
            let matches = regex?.matches(in: line, range: NSRange(location: 0, length: nsLine.length)) ?? []
            if matches.isEmpty {
                // Skip LRC metadata tags like [ar:...] [ti:...]
                if line.hasPrefix("[") && line.hasSuffix("]") && line.contains(":") {
                    continue
                }
                plain.append(line)
            } else {
                var text = line
                for match in matches.reversed() {
                    if let range = Range(match.range, in: text) {
                        text.removeSubrange(range)
                    }
                }
                let cleaned = text.trimmingCharacters(in: .whitespaces)
                for match in matches {
                    let minVal = Double(nsLine.substring(with: match.range(at: 1))) ?? 0
                    let secVal = Double(nsLine.substring(with: match.range(at: 2))) ?? 0
                    var fracVal: Double = 0
                    if match.range(at: 3).location != NSNotFound {
                        let fracStr = nsLine.substring(with: match.range(at: 3))
                        let denom = pow(10.0, Double(fracStr.count))
                        fracVal = (Double(fracStr) ?? 0) / denom
                    }
                    timed.append((minVal * 60 + secVal + fracVal, cleaned))
                }
            }
        }

        if !timed.isEmpty {
            timed.sort { $0.0 < $1.0 }
            let lines = timed.enumerated().map { idx, entry in
                OSMLyricLine(id: idx, startTime: entry.0, text: entry.1)
            }
            return OSMParsedLyrics(synced: true, lines: lines)
        }

        let lines = plain.enumerated().map { idx, text in
            OSMLyricLine(id: idx, startTime: nil, text: text)
        }
        return OSMParsedLyrics(synced: false, lines: lines)
    }

    public func activeLineIndex(at seconds: TimeInterval) -> Int? {
        guard synced, !lines.isEmpty else { return nil }
        var active: Int?
        for (idx, line) in lines.enumerated() {
            guard let start = line.startTime else { continue }
            if start <= seconds + 0.15 {
                active = idx
            } else {
                break
            }
        }
        return active
    }
}
