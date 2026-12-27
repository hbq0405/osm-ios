import Foundation

public struct OSMItemsPage<T: Codable & Sendable>: Sendable, Codable {
    public let items: [T]
    public let totalRecordCount: Int
    public let startIndex: Int
    public let nextStartIndex: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
        case startIndex = "StartIndex"
        case nextStartIndex = "NextStartIndex"
    }

    public init(items: [T], totalRecordCount: Int? = nil, startIndex: Int = 0, nextStartIndex: Int? = nil) {
        self.items = items
        self.totalRecordCount = totalRecordCount ?? items.count
        self.startIndex = startIndex
        self.nextStartIndex = nextStartIndex
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let decoded = try? container.decodeIfPresent([T].self, forKey: .items) {
            self.items = decoded
            self.totalRecordCount = try container.decodeIfPresent(Int.self, forKey: .totalRecordCount) ?? decoded.count
            self.startIndex = try container.decodeIfPresent(Int.self, forKey: .startIndex) ?? 0
            self.nextStartIndex = try container.decodeIfPresent(Int.self, forKey: .nextStartIndex)
            return
        }
        let single = try decoder.singleValueContainer()
        let rawArray = try single.decode([T].self)
        self.items = rawArray
        self.totalRecordCount = rawArray.count
        self.startIndex = 0
        self.nextStartIndex = nil
    }
}

public struct OSMUserData: Sendable, Codable, Equatable, Hashable {
    public let playbackPositionTicks: Int64
    public let playCount: Int
    public let isFavorite: Bool
    public let played: Bool
    public let playedPercentage: Double?
    public let unplayedItemCount: Int?

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case playCount = "PlayCount"
        case isFavorite = "IsFavorite"
        case played = "Played"
        case playedPercentage = "PlayedPercentage"
        case unplayedItemCount = "UnplayedItemCount"
    }

    public init(
        playbackPositionTicks: Int64 = 0,
        playCount: Int = 0,
        isFavorite: Bool = false,
        played: Bool = false,
        playedPercentage: Double? = nil,
        unplayedItemCount: Int? = nil
    ) {
        self.playbackPositionTicks = playbackPositionTicks
        self.playCount = playCount
        self.isFavorite = isFavorite
        self.played = played
        self.playedPercentage = playedPercentage
        self.unplayedItemCount = unplayedItemCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playbackPositionTicks = try c.decodeIfPresent(Int64.self, forKey: .playbackPositionTicks) ?? 0
        playCount = try c.decodeIfPresent(Int.self, forKey: .playCount) ?? 0
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        played = try c.decodeIfPresent(Bool.self, forKey: .played) ?? false
        playedPercentage = try c.decodeIfPresent(Double.self, forKey: .playedPercentage)
        unplayedItemCount = try c.decodeIfPresent(Int.self, forKey: .unplayedItemCount)
    }
}

public struct OSMNamedRef: Sendable, Codable, Equatable, Hashable {
    public let name: String
    public let id: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case id = "Id"
    }
}

public struct OSMPersonCredit: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String { rawId ?? "\(name)::\(role ?? type ?? "")" }

    public let rawId: String?
    public let name: String
    public let role: String?
    public let type: String?
    public let primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case rawId = "Id"
        case name = "Name"
        case role = "Role"
        case type = "Type"
        case primaryImageTag = "PrimaryImageTag"
    }
}

public struct OSMChapterMarker: Sendable, Codable, Equatable, Hashable {
    public let name: String?
    public let markerType: String?
    public let chapterIndex: Int?
    public let startPositionTicks: Int64?
    public let imageTag: String?
    public let imagePath: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case markerType = "MarkerType"
        case chapterIndex = "ChapterIndex"
        case startPositionTicks = "StartPositionTicks"
        case imageTag = "ImageTag"
        case imagePath = "ImagePath"
    }

    public init(
        name: String? = nil,
        markerType: String? = nil,
        chapterIndex: Int? = nil,
        startPositionTicks: Int64? = nil,
        imageTag: String? = nil,
        imagePath: String? = nil
    ) {
        self.name = name
        self.markerType = markerType
        self.chapterIndex = chapterIndex
        self.startPositionTicks = startPositionTicks
        self.imageTag = imageTag
        self.imagePath = imagePath
    }
}

/// Chapters as the server knows them by now: it may still find commercials while a video plays.
public struct OSMLiveChapters: Sendable, Decodable, Equatable {
    public let revision: Int64
    public let isChanged: Bool
    public let chapters: [OSMChapterMarker]?

    enum CodingKeys: String, CodingKey {
        case revision = "Revision"
        case isChanged = "Changed"
        case chapters = "Chapters"
    }
}

public struct OSMSubtitleTranslationPlan: Sendable, Codable, Equatable, Hashable {
    public let key: String
    public let sourceIndex: Int?
    public let sourceOrdinal: Int?
    public let mode: String?
    public let target: String?
    public let isBitmap: Bool
    public let label: String?
    public let subtitleOffsetKey: String?
    public let subtitleOffsetMs: Int?

    enum CodingKeys: String, CodingKey {
        case key = "Key"
        case sourceIndex = "SourceIndex"
        case sourceOrdinal = "SourceOrdinal"
        case mode = "Mode"
        case target = "Target"
        case isBitmap = "IsBitmap"
        case label = "Label"
        case subtitleOffsetKey = "SubtitleOffsetKey"
        case subtitleOffsetMs = "SubtitleOffsetMs"
    }

    public init(
        key: String,
        sourceIndex: Int? = nil,
        sourceOrdinal: Int? = nil,
        mode: String? = nil,
        target: String? = nil,
        isBitmap: Bool = false,
        label: String? = nil,
        subtitleOffsetKey: String? = nil,
        subtitleOffsetMs: Int? = nil
    ) {
        self.key = key
        self.sourceIndex = sourceIndex
        self.sourceOrdinal = sourceOrdinal
        self.mode = mode
        self.target = target
        self.isBitmap = isBitmap
        self.label = label
        self.subtitleOffsetKey = subtitleOffsetKey
        self.subtitleOffsetMs = subtitleOffsetMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        sourceIndex = try c.decodeIfPresent(Int.self, forKey: .sourceIndex)
        sourceOrdinal = try c.decodeIfPresent(Int.self, forKey: .sourceOrdinal)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        isBitmap = try c.decodeIfPresent(Bool.self, forKey: .isBitmap) ?? false
        label = try c.decodeIfPresent(String.self, forKey: .label)
        subtitleOffsetKey = try c.decodeIfPresent(String.self, forKey: .subtitleOffsetKey)
        subtitleOffsetMs = try c.decodeIfPresent(Int.self, forKey: .subtitleOffsetMs)
    }

    public var isConvertMode: Bool {
        mode == "convert"
    }

    public var displayLabel: String {
        if let label, !label.isEmpty { return label }
        let modeText = isConvertMode ? "繁简转换" : "实时翻译"
        let targetText = target == "cht" ? "繁中" : "简中"
        return "\(modeText)（\(targetText)）"
    }
}

public struct OSMMediaStream: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String { "\(type ?? "stream")-\(index)" }

    public let index: Int
    public let type: String?
    public let codec: String?
    public let displayTitle: String?
    public let title: String?
    public let language: String?
    public let profile: String?
    public let width: Int?
    public let height: Int?
    public let bitDepth: Int?
    public let bitRate: Int64?
    public let channels: Int?
    public let sampleRate: Int?
    public let videoRange: String?
    public let videoRangeType: String?
    public let frameRate: Double?
    public let isDefault: Bool
    public let isExternal: Bool
    public let isForced: Bool
    public let deliveryUrl: String?
    public let generatedSubtitleId: String?
    public let subtitleOffsetKey: String?
    public let subtitleOffsetMs: Int?

    enum CodingKeys: String, CodingKey {
        case index = "Index"
        case type = "Type"
        case codec = "Codec"
        case displayTitle = "DisplayTitle"
        case title = "Title"
        case language = "Language"
        case profile = "Profile"
        case width = "Width"
        case height = "Height"
        case bitDepth = "BitDepth"
        case bitRate = "BitRate"
        case channels = "Channels"
        case sampleRate = "SampleRate"
        case videoRange = "VideoRange"
        case videoRangeType = "VideoRangeType"
        case frameRate = "RealFrameRate"
        case isDefault = "IsDefault"
        case isExternal = "IsExternal"
        case isForced = "IsForced"
        case deliveryUrl = "DeliveryUrl"
        case generatedSubtitleId = "GeneratedSubtitleId"
        case subtitleOffsetKey = "SubtitleOffsetKey"
        case subtitleOffsetMs = "SubtitleOffsetMs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        displayTitle = try c.decodeIfPresent(String.self, forKey: .displayTitle)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        bitRate = try c.decodeIfPresent(Int64.self, forKey: .bitRate)
        channels = try c.decodeIfPresent(Int.self, forKey: .channels)
        sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
        videoRange = try c.decodeIfPresent(String.self, forKey: .videoRange)
        videoRangeType = try c.decodeIfPresent(String.self, forKey: .videoRangeType)
        frameRate = Self.frameRate(in: c)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        isExternal = try c.decodeIfPresent(Bool.self, forKey: .isExternal) ?? false
        isForced = try c.decodeIfPresent(Bool.self, forKey: .isForced) ?? false
        deliveryUrl = try c.decodeIfPresent(String.self, forKey: .deliveryUrl)
        generatedSubtitleId = try c.decodeIfPresent(String.self, forKey: .generatedSubtitleId)
        subtitleOffsetKey = try c.decodeIfPresent(String.self, forKey: .subtitleOffsetKey)
        subtitleOffsetMs = try c.decodeIfPresent(Int.self, forKey: .subtitleOffsetMs)
    }

    /// Depending on how the file was analyzed this is a number or a text such as "24000/1001".
    private static func frameRate(in container: KeyedDecodingContainer<CodingKeys>) -> Double? {
        let rate: Double?
        if let number = try? container.decode(Double.self, forKey: .frameRate) {
            rate = number
        } else if let text = try? container.decode(String.self, forKey: .frameRate) {
            let parts = text.split(separator: "/").map { Double($0) ?? 0 }
            rate = parts.count == 2 ? parts[0] / parts[1] : parts.first
        } else {
            rate = nil
        }
        return rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public var isBitmapSubtitle: Bool {
        let lower = (codec ?? "").lowercased()
        return lower.contains("pgs") || lower.contains("dvdsub") || lower.contains("dvbsub")
            || lower.contains("dvd_subtitle") || lower.contains("dvb_subtitle")
    }

    public var isASSSubtitle: Bool {
        let lower = (codec ?? "").lowercased()
        return lower == "ass" || lower == "ssa"
    }

    public var formattedLabel: String {
        // Only the title of a subtitle says what sets it apart, such as effects or the dub it goes with.
        if type?.lowercased() == "subtitle", let title, !title.isEmpty { return title }
        if let displayTitle, !displayTitle.isEmpty { return displayTitle }
        var parts: [String] = []
        if let title, !title.isEmpty { parts.append(title) }
        if let language, !language.isEmpty { parts.append(language.uppercased()) }
        if let codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if let channels, channels > 0 { parts.append("\(channels)ch") }
        return parts.isEmpty ? "轨道 #\(index)" : parts.joined(separator: " · ")
    }
}

public struct OSMMediaSource: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let path: String?
    public let directStreamUrl: String?
    public let container: String?
    public let size: Int64?
    public let bitrate: Int64?
    public let runTimeTicks: Int64?
    public let blurayPlaylist: Int?
    public let supportsDirectPlay: Bool
    public let supportsDirectStream: Bool
    public let mediaStreams: [OSMMediaStream]
    public let defaultAudioStreamIndex: Int?
    public let defaultSubtitleStreamIndex: Int?
    public let chapters: [OSMChapterMarker]?
    public let subtitleTranslation: OSMSubtitleTranslationPlan?
    /// Set by the server for its own files when this device is outside the home network and the original is above the
    /// limits below: automatic quality should then ask for a conversion right away.
    public let preferAutoTranscode: Bool
    public let autoTranscodeReason: String?
    /// In bits per second.
    public let autoTranscodeBitrate: Int?
    public let autoTranscodeWidth: Int?
    public let autoTranscodeHeight: Int?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case path = "Path"
        case directStreamUrl = "DirectStreamUrl"
        case container = "Container"
        case size = "Size"
        case bitrate = "Bitrate"
        case runTimeTicks = "RunTimeTicks"
        case blurayPlaylist = "BlurayPlaylist"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case mediaStreams = "MediaStreams"
        case defaultAudioStreamIndex = "DefaultAudioStreamIndex"
        case defaultSubtitleStreamIndex = "DefaultSubtitleStreamIndex"
        case chapters = "Chapters"
        case subtitleTranslation = "SubtitleTranslation"
        case preferAutoTranscode = "PreferAutoTranscode"
        case autoTranscodeReason = "AutoTranscodeReason"
        case autoTranscodeBitrate = "AutoTranscodeBitrate"
        case autoTranscodeWidth = "AutoTranscodeWidth"
        case autoTranscodeHeight = "AutoTranscodeHeight"
    }

    public init(
        id: String,
        name: String? = nil,
        path: String? = nil,
        directStreamUrl: String? = nil,
        container: String? = nil,
        size: Int64? = nil,
        bitrate: Int64? = nil,
        runTimeTicks: Int64? = nil,
        blurayPlaylist: Int? = nil,
        supportsDirectPlay: Bool = true,
        supportsDirectStream: Bool = true,
        mediaStreams: [OSMMediaStream] = [],
        defaultAudioStreamIndex: Int? = nil,
        defaultSubtitleStreamIndex: Int? = nil,
        chapters: [OSMChapterMarker]? = nil,
        subtitleTranslation: OSMSubtitleTranslationPlan? = nil,
        preferAutoTranscode: Bool = false,
        autoTranscodeReason: String? = nil,
        autoTranscodeBitrate: Int? = nil,
        autoTranscodeWidth: Int? = nil,
        autoTranscodeHeight: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.directStreamUrl = directStreamUrl
        self.container = container
        self.size = size
        self.bitrate = bitrate
        self.runTimeTicks = runTimeTicks
        self.blurayPlaylist = blurayPlaylist
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.mediaStreams = mediaStreams
        self.defaultAudioStreamIndex = defaultAudioStreamIndex
        self.defaultSubtitleStreamIndex = defaultSubtitleStreamIndex
        self.chapters = chapters
        self.subtitleTranslation = subtitleTranslation
        self.preferAutoTranscode = preferAutoTranscode
        self.autoTranscodeReason = autoTranscodeReason
        self.autoTranscodeBitrate = autoTranscodeBitrate
        self.autoTranscodeWidth = autoTranscodeWidth
        self.autoTranscodeHeight = autoTranscodeHeight
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        directStreamUrl = try c.decodeIfPresent(String.self, forKey: .directStreamUrl)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        bitrate = try c.decodeIfPresent(Int64.self, forKey: .bitrate)
        runTimeTicks = try c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        blurayPlaylist = try c.decodeIfPresent(Int.self, forKey: .blurayPlaylist)
        supportsDirectPlay = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectPlay) ?? true
        supportsDirectStream = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectStream) ?? true
        mediaStreams = try c.decodeIfPresent([OSMMediaStream].self, forKey: .mediaStreams) ?? []
        defaultAudioStreamIndex = try c.decodeIfPresent(Int.self, forKey: .defaultAudioStreamIndex)
        defaultSubtitleStreamIndex = try c.decodeIfPresent(Int.self, forKey: .defaultSubtitleStreamIndex)
        chapters = try c.decodeIfPresent([OSMChapterMarker].self, forKey: .chapters)
        subtitleTranslation = try c.decodeIfPresent(OSMSubtitleTranslationPlan.self, forKey: .subtitleTranslation)
        preferAutoTranscode = try c.decodeIfPresent(Bool.self, forKey: .preferAutoTranscode) ?? false
        autoTranscodeReason = try c.decodeIfPresent(String.self, forKey: .autoTranscodeReason)
        autoTranscodeBitrate = try c.decodeIfPresent(Int.self, forKey: .autoTranscodeBitrate)
        autoTranscodeWidth = try c.decodeIfPresent(Int.self, forKey: .autoTranscodeWidth)
        autoTranscodeHeight = try c.decodeIfPresent(Int.self, forKey: .autoTranscodeHeight)
    }

    public var videoStream: OSMMediaStream? {
        mediaStreams.first { $0.type?.lowercased() == "video" }
    }

    public var audioStreams: [OSMMediaStream] {
        mediaStreams.filter { $0.type?.lowercased() == "audio" }
    }

    public var subtitleStreams: [OSMMediaStream] {
        mediaStreams.filter { $0.type?.lowercased() == "subtitle" }
    }

    /// Whether this is a song in a format `AVPlayer` cannot play (DSD/APE/WMA/DTS/OGG).
    public var needsAudioConversion: Bool {
        let codec = (audioStreams.first?.codec ?? "").lowercased()
        let container = (container ?? "").lowercased()
        if codec.hasPrefix("dsd_") || ["dff", "dsdiff", "dsf"].contains(container) { return true }
        let unsupported = ["dts", "ape", "wmav1", "wmav2", "wmapro", "wmalossless", "vorbis", "opus", "wavpack", "wv"]
        return unsupported.contains(codec) || ["ape", "wma", "ogg", "opus", "wv"].contains(container)
    }

    public var isISO: Bool {
        if container?.lowercased() == "iso" { return true }
        return (path ?? "").lowercased().contains(".iso")
    }
}

public struct OSMMediaItem: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let sortName: String?
    public let originalTitle: String?
    public let type: String
    public let mediaType: String?
    public let collectionType: String?
    public let sourceType: String?
    public let isFolder: Bool
    public let isMissing: Bool
    public let isVirtualItem: Bool
    public let isUnaired: Bool
    public let locationType: String?
    public let overview: String?
    public let taglines: [String]?
    public let productionYear: Int?
    public let premiereDate: String?
    public let runTimeTicks: Int64?
    public let communityRating: Double?
    public let doubanRating: Double?
    public let tmdbRating: Double?
    public let imdbRating: Double?
    public let criticRating: Int?
    public let officialRating: String?
    public let customRating: String?
    public let genres: [String]?
    public let tags: [String]?
    public let studios: [OSMNamedRef]?
    public let networks: [String]?
    public let companies: [String]?
    public let seriesId: String?
    public let seriesName: String?
    public let seasonId: String?
    public let parentId: String?
    public let indexNumber: Int?
    public let parentIndexNumber: Int?
    public let childCount: Int?
    public let recursiveItemCount: Int?
    public let imageTags: [String: String]?
    public let primaryImageTag: String?
    public let backdropImageTags: [String]?
    public let parentBackdropItemId: String?
    public let parentBackdropImageTags: [String]?
    /// The series of an episode, when it has a title logo.
    public let parentLogoItemId: String?
    public let parentLogoImageTag: String?
    /// The server's setting; only item details carry it.
    public let useLogoAsTitle: Bool?
    public let people: [OSMPersonCredit]?
    public let chapters: [OSMChapterMarker]?
    public let mediaSources: [OSMMediaSource]?
    public internal(set) var userData: OSMUserData?
    public let artists: [String]?
    public let album: String?
    public let albumArtist: String?
    public let artworkHash: String?
    public let musicVideo: Bool?
    public let providerIds: [String: String]?
    /// Of a title that is listed although it is not in the library, e.g. "待订阅".
    public let subscriptionStatus: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case sortName = "SortName"
        case originalTitle = "OriginalTitle"
        case type = "Type"
        case mediaType = "MediaType"
        case collectionType = "CollectionType"
        case sourceType = "SourceType"
        case isFolder = "IsFolder"
        case isMissing = "IsMissing"
        case isVirtualItem = "IsVirtualItem"
        case isUnaired = "IsUnaired"
        case locationType = "LocationType"
        case overview = "Overview"
        case taglines = "Taglines"
        case productionYear = "ProductionYear"
        case premiereDate = "PremiereDate"
        case runTimeTicks = "RunTimeTicks"
        case communityRating = "CommunityRating"
        case doubanRating = "DoubanRating"
        case tmdbRating = "TMDbRating"
        // Not `ImdbRating`: for Emby clients the server puts the score of any source there.
        case imdbRating = "IMDbRating"
        case criticRating = "CriticRating"
        case officialRating = "OfficialRating"
        case customRating = "CustomRating"
        case genres = "Genres"
        case tags = "Tags"
        case studios = "Studios"
        case networks = "Networks"
        case companies = "Companies"
        case seriesId = "SeriesId"
        case seriesName = "SeriesName"
        case seasonId = "SeasonId"
        case parentId = "ParentId"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case childCount = "ChildCount"
        case recursiveItemCount = "RecursiveItemCount"
        case imageTags = "ImageTags"
        case primaryImageTag = "PrimaryImageTag"
        case backdropImageTags = "BackdropImageTags"
        case parentBackdropItemId = "ParentBackdropItemId"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case parentLogoItemId = "ParentLogoItemId"
        case parentLogoImageTag = "ParentLogoImageTag"
        case useLogoAsTitle = "UseLogoAsTitle"
        case people = "People"
        case chapters = "Chapters"
        case mediaSources = "MediaSources"
        case userData = "UserData"
        case artists = "Artists"
        case album = "Album"
        case albumArtist = "AlbumArtist"
        case artworkHash = "ArtworkHash"
        case musicVideo = "MusicVideo"
        case providerIds = "ProviderIds"
        case subscriptionStatus = "SubscriptionStatus"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        subscriptionStatus = try c.decodeIfPresent(String.self, forKey: .subscriptionStatus).flatMap { $0.isEmpty ? nil : $0 }
        let fullName = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
        // The server adds the status to the name for clients that do not show it.
        let suffix = subscriptionStatus.map { " · \($0)" } ?? ""
        name = !suffix.isEmpty && fullName.hasSuffix(suffix) ? String(fullName.dropLast(suffix.count)) : fullName
        sortName = try c.decodeIfPresent(String.self, forKey: .sortName)
        originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "Video"
        mediaType = try c.decodeIfPresent(String.self, forKey: .mediaType)
        collectionType = try c.decodeIfPresent(String.self, forKey: .collectionType)
        sourceType = try c.decodeIfPresent(String.self, forKey: .sourceType)
        isFolder = try c.decodeIfPresent(Bool.self, forKey: .isFolder) ?? false
        isMissing = try c.decodeIfPresent(Bool.self, forKey: .isMissing) ?? false
        isVirtualItem = try c.decodeIfPresent(Bool.self, forKey: .isVirtualItem) ?? false
        isUnaired = try c.decodeIfPresent(Bool.self, forKey: .isUnaired) ?? false
        locationType = try c.decodeIfPresent(String.self, forKey: .locationType)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        taglines = try c.decodeIfPresent([String].self, forKey: .taglines)
        productionYear = try c.decodeIfPresent(Int.self, forKey: .productionYear)
        premiereDate = try c.decodeIfPresent(String.self, forKey: .premiereDate)
        runTimeTicks = try c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        communityRating = try c.decodeIfPresent(Double.self, forKey: .communityRating)
        doubanRating = try c.decodeIfPresent(Double.self, forKey: .doubanRating)
        tmdbRating = try c.decodeIfPresent(Double.self, forKey: .tmdbRating)
        imdbRating = try c.decodeIfPresent(Double.self, forKey: .imdbRating)
        criticRating = try c.decodeIfPresent(Int.self, forKey: .criticRating)
        officialRating = try c.decodeIfPresent(String.self, forKey: .officialRating)
        customRating = try c.decodeIfPresent(String.self, forKey: .customRating)
        genres = try c.decodeIfPresent([String].self, forKey: .genres)
        tags = try c.decodeIfPresent([String].self, forKey: .tags)
        studios = try c.decodeIfPresent([OSMNamedRef].self, forKey: .studios)
        networks = try c.decodeIfPresent([String].self, forKey: .networks)
        companies = try c.decodeIfPresent([String].self, forKey: .companies)
        seriesId = try c.decodeIfPresent(String.self, forKey: .seriesId)
        seriesName = try c.decodeIfPresent(String.self, forKey: .seriesName)
        seasonId = try c.decodeIfPresent(String.self, forKey: .seasonId)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        indexNumber = try c.decodeIfPresent(Int.self, forKey: .indexNumber)
        parentIndexNumber = try c.decodeIfPresent(Int.self, forKey: .parentIndexNumber)
        childCount = try c.decodeIfPresent(Int.self, forKey: .childCount)
        recursiveItemCount = try c.decodeIfPresent(Int.self, forKey: .recursiveItemCount)
        imageTags = try c.decodeIfPresent([String: String].self, forKey: .imageTags)
        primaryImageTag = try c.decodeIfPresent(String.self, forKey: .primaryImageTag)
        backdropImageTags = try c.decodeIfPresent([String].self, forKey: .backdropImageTags)
        parentBackdropItemId = try c.decodeIfPresent(String.self, forKey: .parentBackdropItemId)
        parentBackdropImageTags = try c.decodeIfPresent([String].self, forKey: .parentBackdropImageTags)
        parentLogoItemId = try c.decodeIfPresent(String.self, forKey: .parentLogoItemId)
        parentLogoImageTag = try c.decodeIfPresent(String.self, forKey: .parentLogoImageTag)
        useLogoAsTitle = try c.decodeIfPresent(Bool.self, forKey: .useLogoAsTitle)
        people = try c.decodeIfPresent([OSMPersonCredit].self, forKey: .people)
        chapters = try c.decodeIfPresent([OSMChapterMarker].self, forKey: .chapters)
        mediaSources = try c.decodeIfPresent([OSMMediaSource].self, forKey: .mediaSources)
        userData = try c.decodeIfPresent(OSMUserData.self, forKey: .userData)
        artists = try c.decodeIfPresent([String].self, forKey: .artists)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist)
        artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        musicVideo = try c.decodeIfPresent(Bool.self, forKey: .musicVideo)
        providerIds = try c.decodeIfPresent([String: String].self, forKey: .providerIds)
    }

    public var isPlayable: Bool {
        let nonPlayableTypes: Set<String> = ["Series", "Season", "Person", "BoxSet", "CollectionFolder", "Folder"]
        return !isFolder && !nonPlayableTypes.contains(type)
            && !isMissing && !isVirtualItem && !isUnaired && locationType != "Virtual"
    }

    public var resumePositionSeconds: TimeInterval {
        max(0, Double(userData?.playbackPositionTicks ?? 0) / 10_000_000.0)
    }

    public var durationSeconds: TimeInterval {
        max(0, Double(runTimeTicks ?? mediaSources?.first?.runTimeTicks ?? 0) / 10_000_000.0)
    }

    public var playbackProgressFraction: Double {
        if let pct = userData?.playedPercentage, pct.isFinite {
            return min(1, max(0, pct / 100.0))
        }
        guard durationSeconds > 0 else { return 0 }
        return min(1, max(0, resumePositionSeconds / durationSeconds))
    }

    public var episodeCodeLabel: String? {
        guard type == "Episode", let ep = indexNumber else { return nil }
        if let season = parentIndexNumber {
            return String(format: "S%02dE%02d", season, ep)
        }
        return "第 \(ep) 集"
    }

    /// The scores there are. `communityRating` is left out: it does not say where it comes from.
    public var ratings: [OSMRating] {
        var result: [OSMRating] = []
        for (source, score) in [(OSMRating.Source.douban, doubanRating), (.imdb, imdbRating), (.tmdb, tmdbRating)] {
            if let score, score > 0 { result.append(OSMRating(source: source, text: String(format: "%.1f", score))) }
        }
        if let criticRating, (0...100).contains(criticRating) {
            result.append(OSMRating(source: criticRating < 60 ? .rottenTomato : .freshTomato, text: "\(criticRating)%"))
        }
        return result
    }
}

public struct OSMRating: Sendable, Equatable {
    public enum Source: Sendable {
        case douban, imdb, tmdb, freshTomato, rottenTomato

        public var label: String {
            switch self {
            case .douban: return "豆瓣"
            case .imdb: return "IMDb"
            case .tmdb: return "TMDb"
            case .freshTomato, .rottenTomato: return "烂番茄"
            }
        }
    }

    public let source: Source
    public let text: String
}
