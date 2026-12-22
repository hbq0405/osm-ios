import AetherEngine
import CoreGraphics
import Foundation
import OSMCore

public enum OSMPlaybackStatus: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case buffering
    case ended
    case failed(String)

    public var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .loading, .buffering: return true
        default: return false
        }
    }
}

public struct OSMPlayerTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let language: String?
    public let codec: String?
    public let isExternal: Bool

    public init(id: Int, title: String, language: String? = nil, codec: String? = nil, isExternal: Bool = false) {
        self.id = id
        self.title = title
        self.language = language
        self.codec = codec
        self.isExternal = isExternal
    }
}

public struct OSMRenderedSubtitleCue: Identifiable, Sendable {
    public enum Content: Sendable {
        case text(String)
        /// An event of the running `OSMASSScript`, see `OSMASSLine`.
        case ass(String)
        case bitmap(CGImage, position: CGRect, canvasSize: CGSize)
    }

    public let id: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let content: Content

    public init(id: String, startTime: TimeInterval, endTime: TimeInterval, content: Content) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.content = content
    }
}

/// What the events of an ASS subtitle track refer to.
public struct OSMASSScript: Sendable {
    /// Changes with the contents, which are too large to be compared.
    let id = UUID()
    let trackId: Int
    /// Script info and styles.
    let header: String
    /// Fonts that come with the file.
    let fonts: [FontAttachment]
}

/// Where the picture is while an AirPlay receiver plays the sound.
public enum OSMAirPlayPicture: Equatable, Sendable {
    /// Not on AirPlay, or the receiver gets the picture as well.
    case followsSound
    /// Only this device can show it.
    case staysHere
    /// Would move to the receiver if the user confirms that it has a screen.
    case canMove
}

public struct OSMPlayerDiagnostics: Equatable, Sendable {
    public enum DecodeMode: Equatable, Sendable {
        case unknown
        case hardware
        case software
    }

    public var videoDecoder: String = ""
    public var audioDecoder: String = ""
    public var dynamicRange: String = "SDR"
    public var sourceDynamicRange: String = ""
    public var container: String = ""

    public var decodeMode: DecodeMode {
        let trimmed = videoDecoder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unknown }
        let lower = trimmed.lowercased()
        if lower.contains("(sw)") || lower.contains("software") || lower.contains("dav1d") || lower.contains("libavcodec") || lower.contains("ffmpeg") {
            return .software
        }
        if lower.contains("videotoolbox") || lower.contains("(hw)") || lower.contains("hardware") {
            return .hardware
        }
        return .unknown
    }

    public var isHardwareAccelerated: Bool {
        decodeMode == .hardware
    }

    public var displayVideoDecoder: String {
        let trimmed = videoDecoder.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "待检测" : trimmed
    }

    public var shortDecodeBadge: String {
        switch decodeMode {
        case .hardware: return "硬解"
        case .software: return "软解"
        case .unknown: return "待检测"
        }
    }

    public init() {}
}

/// Abstract backend interface for `OSMPlayerSession` (implemented by `AetherPlayerBackend` in production
/// and mockable in unit tests).
@MainActor
public protocol OSMPlayerBackendProtocol: AnyObject {
    var onStatusChange: ((OSMPlaybackStatus) -> Void)? { get set }
    var onTimeChange: ((TimeInterval, TimeInterval) -> Void)? { get set }
    var onDiagnosticsChange: ((OSMPlayerDiagnostics) -> Void)? { get set }
    var onTracksChange: (([OSMPlayerTrack], Int?, [OSMPlayerTrack], Int?) -> Void)? { get set }
    var onSubtitleCuesChange: (([OSMRenderedSubtitleCue]) -> Void)? { get set }
    /// The script of the active subtitle track, `nil` unless that is an ASS one.
    var onASSScriptChange: ((OSMASSScript?) -> Void)? { get set }
    var onVideoSizeChange: ((CGSize) -> Void)? { get set }
    var onAirPlayPictureChange: ((OSMAirPlayPicture) -> Void)? { get set }

    /// Whether a load should replace the running item instead of following a `stop()`: with a gap in between, Picture in
    /// Picture closes and iOS refuses to start the next item in the background.
    var replacesItemInPlace: Bool { get }
    func load(_ request: OSMPlaybackLoadRequest) async throws
    func play()
    func pause()
    func togglePlayPause()
    func stop()
    func setRate(_ rate: Float)
    func seek(to seconds: TimeInterval) async
    func selectAudioTrack(id: Int)
    func selectSubtitleTrack(id: Int?)
    /// Whether the video was released in the background and has to be rebuilt before it can play again.
    var needsRestore: Bool { get }
    /// Rebuilds a released video, paused at the same position. Status, clock and tracks stay silent until it is back.
    func restoreAfterBackground() async throws
    /// Lets a restore finish without a picture while the app is still in the background, for its sound.
    var restoresInBackground: Bool { get set }
    /// Fetches the opening bytes of a stream that will be loaded later with the same URL and headers.
    func prewarm(url: URL, httpHeaders: [String: String]) async
}

/// Abstract API interface for `OSMPlayerSession` playback lifecycle and reporting
/// (conformed to by `OSMAPIClient` in production and injectable in unit tests).
public protocol OSMPlaybackSessionAPI: Sendable {
    var identity: OSMClientIdentity { get }
    var accessToken: String { get async }
    var userId: String { get async }
    func currentEndpoint() async throws -> String
    func fetchPlaybackInfo(itemId: String) async throws -> OSMPlaybackInfoResponse
    func fetchNextEpisode(itemId: String) async throws -> OSMMediaItem?
    func fetchSeasons(seriesId: String) async throws -> [OSMMediaItem]
    func fetchEpisodes(seriesId: String, seasonId: String?, startIndex: Int, limit: Int) async throws -> OSMItemsPage<OSMMediaItem>
    func fetchPreviewThumbnails(itemId: String, mediaSourceId: String) async throws -> OSMPreviewThumbnails?
    func fetchDanmaku(itemId: String, playSessionId: String, start: TimeInterval) async throws -> OSMDanmakuResponse
    func fetchDanmakuPreference() async throws -> OSMDanmakuPreference
    func setDanmakuEnabled(_ enabled: Bool) async throws
    func reportPlaybackStarted(_ payload: OSMPlaybackReportPayload) async
    func reportPlaybackProgress(_ payload: OSMPlaybackReportPayload) async
    func reportPlaybackStopped(_ payload: OSMPlaybackReportPayload) async
}

extension OSMAPIClient: OSMPlaybackSessionAPI {}

public enum OSMNextEpisodeState: Equatable, Sendable {
    case none
    case loading
    case available(OSMMediaItem)
    case failed

    public var episode: OSMMediaItem? {
        if case .available(let episode) = self { return episode }
        return nil
    }
}

public struct OSMExternalSubtitleRequest: Sendable, Equatable {
    public let url: URL
    public let title: String
    public let language: String?

    public init(url: URL, title: String, language: String? = nil) {
        self.url = url
        self.title = title
        self.language = language
    }
}

public struct OSMPlaybackLoadRequest: Sendable {
    public let url: URL
    public let httpHeaders: [String: String]
    public let userAgent: String
    public internal(set) var startPosition: TimeInterval
    public let rate: Float
    public internal(set) var initialAudioStreamIndex: Int?
    public internal(set) var initialSubtitleTrackId: Int?
    public internal(set) var suppressNativeSubtitles: Bool
    public let blurayPlaylist: Int?
    public let externalSubtitles: [OSMExternalSubtitleRequest]

    public init(
        url: URL,
        httpHeaders: [String: String],
        userAgent: String,
        startPosition: TimeInterval = 0,
        rate: Float = 1,
        initialAudioStreamIndex: Int? = nil,
        initialSubtitleTrackId: Int? = nil,
        suppressNativeSubtitles: Bool = false,
        blurayPlaylist: Int? = nil,
        externalSubtitles: [OSMExternalSubtitleRequest] = []
    ) {
        self.url = url
        self.httpHeaders = httpHeaders
        self.userAgent = userAgent
        self.startPosition = startPosition
        self.rate = rate
        self.initialAudioStreamIndex = initialAudioStreamIndex
        self.initialSubtitleTrackId = initialSubtitleTrackId
        self.suppressNativeSubtitles = suppressNativeSubtitles
        self.blurayPlaylist = blurayPlaylist
        self.externalSubtitles = externalSubtitles
    }
}
