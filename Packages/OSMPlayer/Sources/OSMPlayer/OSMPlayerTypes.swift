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

public struct OSMPlayerDiagnostics: Equatable, Sendable {
    public var videoDecoder: String = "VideoToolbox (HW)"
    public var audioDecoder: String = ""
    public var dynamicRange: String = "SDR"
    public var sourceDynamicRange: String = ""
    public var container: String = ""
    public var isHardwareAccelerated: Bool {
        let lower = videoDecoder.lowercased()
        if lower.contains("(sw)") || lower.contains("software") || lower.contains("dav1d") || lower.contains("libavcodec") {
            return false
        }
        return true
    }

    public init() {}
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
    public let startPosition: TimeInterval
    public let initialAudioStreamIndex: Int?
    public let initialSubtitleTrackId: Int?
    public let suppressNativeSubtitles: Bool
    public let blurayPlaylist: Int?
    public let externalSubtitles: [OSMExternalSubtitleRequest]

    public init(
        url: URL,
        httpHeaders: [String: String],
        userAgent: String,
        startPosition: TimeInterval = 0,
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
        self.initialAudioStreamIndex = initialAudioStreamIndex
        self.initialSubtitleTrackId = initialSubtitleTrackId
        self.suppressNativeSubtitles = suppressNativeSubtitles
        self.blurayPlaylist = blurayPlaylist
        self.externalSubtitles = externalSubtitles
    }
}
