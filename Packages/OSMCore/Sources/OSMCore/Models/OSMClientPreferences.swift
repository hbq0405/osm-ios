import Foundation

/// The account's preferences as the server keeps them, shared with the profile page of the web client and all other
/// clients. Only what this app makes use of.
public struct OSMClientPreferences: Sendable, Equatable, Codable {
    public internal(set) var skipMode: OSMSkipMode
    public internal(set) var showHomeLibraries: Bool
    public internal(set) var homeCarousel: Bool
    public internal(set) var cardSize: OSMCardSize
    /// Music videos play the sound of the song where the server has it.
    public internal(set) var prefersMusicVideoAudio: Bool
    /// Empty for the default color.
    public let themeColor: String
    public internal(set) var playback: Playback

    public struct Playback: Sendable, Equatable, Codable {
        /// Codes in order of preference; empty to follow the server-wide setting.
        public internal(set) var audioPriority: [String]
        public internal(set) var subtitlePriority: [String]
        public let globalAudioPriority: [String]
        public let globalSubtitlePriority: [String]
        public internal(set) var hideWatchedLatest: Bool
        public internal(set) var showPlaceholderItems: Bool
        public internal(set) var showTotalEpisodeCount: Bool

        private struct Priorities: Codable {
            let audio: [String]?
            let subtitle: [String]?

            enum CodingKeys: String, CodingKey {
                case audio = "audio_lang_priority"
                case subtitle = "subtitle_priority"
            }
        }

        enum CodingKeys: String, CodingKey {
            case personal = "preferences"
            case global = "global_preferences"
            case hideWatchedLatest = "hide_watched_latest"
            case showPlaceholderItems = "show_placeholder_items"
            case showTotalEpisodeCount = "show_total_episode_count"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let personal = try c.decode(Priorities.self, forKey: .personal)
            let global = try c.decode(Priorities.self, forKey: .global)
            audioPriority = personal.audio ?? []
            subtitlePriority = personal.subtitle ?? []
            globalAudioPriority = global.audio ?? []
            globalSubtitlePriority = global.subtitle ?? []
            hideWatchedLatest = try c.decodeIfPresent(Bool.self, forKey: .hideWatchedLatest) ?? false
            showPlaceholderItems = try c.decodeIfPresent(Bool.self, forKey: .showPlaceholderItems) ?? false
            showTotalEpisodeCount = try c.decodeIfPresent(Bool.self, forKey: .showTotalEpisodeCount) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(Priorities(audio: audioPriority, subtitle: subtitlePriority), forKey: .personal)
            try c.encode(Priorities(audio: globalAudioPriority, subtitle: globalSubtitlePriority), forKey: .global)
            try c.encode(hideWatchedLatest, forKey: .hideWatchedLatest)
            try c.encode(showPlaceholderItems, forKey: .showPlaceholderItems)
            try c.encode(showTotalEpisodeCount, forKey: .showTotalEpisodeCount)
        }
    }

    enum CodingKeys: String, CodingKey {
        case skipMode = "skip_mode"
        case showHomeLibraries = "show_home_libraries"
        case homeCarousel = "home_carousel"
        case cardSize = "card_size"
        case prefersMusicVideoAudio = "prefer_music_video_audio"
        case themeColor = "theme_color"
        case playback = "playback_preferences"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        skipMode = try c.decodeIfPresent(Int.self, forKey: .skipMode).flatMap(OSMSkipMode.init) ?? .showButton
        showHomeLibraries = try c.decodeIfPresent(Bool.self, forKey: .showHomeLibraries) ?? true
        homeCarousel = try c.decodeIfPresent(Bool.self, forKey: .homeCarousel) ?? true
        cardSize = try c.decodeIfPresent(Int.self, forKey: .cardSize).flatMap(OSMCardSize.init) ?? .medium
        prefersMusicVideoAudio = try c.decodeIfPresent(Bool.self, forKey: .prefersMusicVideoAudio) ?? false
        themeColor = try c.decodeIfPresent(String.self, forKey: .themeColor) ?? ""
        playback = try c.decode(Playback.self, forKey: .playback)
    }

    public func applying(_ change: OSMPreferenceChange) -> OSMClientPreferences {
        var result = self
        switch change {
        case .skipMode(let value): result.skipMode = value
        case .showHomeLibraries(let value): result.showHomeLibraries = value
        case .homeCarousel(let value): result.homeCarousel = value
        case .cardSize(let value): result.cardSize = value
        case .prefersMusicVideoAudio(let value): result.prefersMusicVideoAudio = value
        case .audioPriority(let value): result.playback.audioPriority = value
        case .subtitlePriority(let value): result.playback.subtitlePriority = value
        case .hideWatchedLatest(let value): result.playback.hideWatchedLatest = value
        case .showPlaceholderItems(let value): result.playback.showPlaceholderItems = value
        case .showTotalEpisodeCount(let value): result.playback.showTotalEpisodeCount = value
        }
        return result
    }
}

/// What the server applies instead of the account's own settings while the preferences are locked on this device.
struct OSMLockedPreferences: Encodable {
    let audio: [String]
    let subtitle: [String]
    let hideWatchedLatest: Bool

    init(_ playback: OSMClientPreferences.Playback) {
        audio = playback.audioPriority.isEmpty ? playback.globalAudioPriority : playback.audioPriority
        subtitle = playback.subtitlePriority.isEmpty ? playback.globalSubtitlePriority : playback.subtitlePriority
        hideWatchedLatest = playback.hideWatchedLatest
    }

    enum CodingKeys: String, CodingKey {
        case audio = "audio_lang_priority"
        case subtitle = "subtitle_priority"
        case hideWatchedLatest = "hide_watched_latest"
    }
}

public enum OSMPreferenceChange: Sendable, Equatable {
    case skipMode(OSMSkipMode)
    case showHomeLibraries(Bool)
    case homeCarousel(Bool)
    case cardSize(OSMCardSize)
    case prefersMusicVideoAudio(Bool)
    /// Empty to follow the server-wide setting again.
    case audioPriority([String])
    case subtitlePriority([String])
    case hideWatchedLatest(Bool)
    case showPlaceholderItems(Bool)
    case showTotalEpisodeCount(Bool)
}

public enum OSMCardSize: Int, Sendable, Codable, CaseIterable {
    case tiny, small, medium, large, huge

    public var label: String {
        switch self {
        case .tiny: return "极小"
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        case .huge: return "极大"
        }
    }

    /// The steps of the web client, relative to its default size.
    public var scale: Double {
        switch self {
        case .tiny: return 0.67
        case .small: return 0.84
        case .medium: return 1
        case .large: return 1.16
        case .huge: return 1.33
        }
    }
}

/// An audio language or a kind of subtitles that can be preferred.
public struct OSMTrackPreference: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String

    public static let audio: [OSMTrackPreference] = [
        .init(id: "chi", label: "国语"), .init(id: "yue", label: "粤语"), .init(id: "original", label: "原语言"),
        .init(id: "eng", label: "英语"), .init(id: "jpn", label: "日语"), .init(id: "kor", label: "韩语")
    ]

    public static let subtitle: [OSMTrackPreference] = [
        .init(id: "effect", label: "特效字幕"), .init(id: "chs", label: "简体中文"), .init(id: "cht", label: "繁体中文"),
        .init(id: "chs_eng", label: "简英双语"), .init(id: "cht_eng", label: "繁英双语"),
        .init(id: "chs_jpn", label: "简日双语"), .init(id: "cht_jpn", label: "繁日双语"),
        .init(id: "chs_kor", label: "简韩双语"), .init(id: "cht_kor", label: "繁韩双语"),
        .init(id: "original", label: "原语言"), .init(id: "eng", label: "英文"), .init(id: "jpn", label: "日文"),
        .init(id: "kor", label: "韩文")
    ]
}

public extension [OSMTrackPreference] {
    func label(for id: String) -> String {
        first { $0.id == id }?.label ?? id
    }

    /// In the words of the web client, e.g. "国语 → 原语言 · 全局".
    func summary(personal: [String], global: [String]) -> String {
        let codes = personal.isEmpty ? global : personal
        let text = codes.isEmpty ? "未设置" : codes.map(label(for:)).joined(separator: " → ")
        return personal.isEmpty ? text + " · 全局" : text
    }
}

/// A library that can be left out of Continue Watching.
public struct OSMResumeLibrary: Sendable, Equatable, Identifiable, Decodable {
    public let id: Int
    public let name: String
    public let hidden: Bool
}
