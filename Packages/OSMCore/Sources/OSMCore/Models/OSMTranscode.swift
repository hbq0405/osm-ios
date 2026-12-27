import Foundation

/// The picture quality picked in the player, with the same choices as on the web.
public struct OSMPlaybackQuality: Sendable, Hashable, Identifiable {
    public let width: Int
    public let height: Int
    /// 0 for automatic, -1 for the original.
    public let megabits: Int

    /// The original, converted by the server only if this device cannot play it.
    public static let auto = OSMPlaybackQuality(width: 0, height: 0, megabits: 0)
    public static let original = OSMPlaybackQuality(width: 0, height: 0, megabits: -1)

    public static let all: [OSMPlaybackQuality] = [.auto, .original] + [
        (3840, 2160, 80), (3840, 2160, 40),
        (1920, 1080, 20), (1920, 1080, 12), (1920, 1080, 8), (1920, 1080, 4),
        (1280, 720, 2), (1280, 720, 1)
    ].map { OSMPlaybackQuality(width: $0.0, height: $0.1, megabits: $0.2) }

    public var id: Self { self }
    public var isTranscoded: Bool { megabits > 0 }

    public var label: String {
        switch megabits {
        case 0: return "自动"
        case ..<0: return "原画"
        default: return "\(resolution) · \(megabits) Mbps"
        }
    }

    public var shortLabel: String {
        isTranscoded ? "\(resolution) \(megabits)M" : label
    }

    private var resolution: String { height == 2160 ? "4K" : "\(height)p" }
}

public struct OSMTranscodeRequest: Sendable, Encodable, Equatable {
    public enum Reason: String, Sendable, Encodable {
        case userBitrate = "user_bitrate"
        case decoderError = "decoder_error"
        case networkLimit = "network_limit"
    }

    struct Capability: Encodable, Equatable {
        let width: Int
        let height: Int
        let frameRate: Int

        enum CodingKeys: String, CodingKey {
            case width = "Width"
            case height = "Height"
            case frameRate = "FrameRate"
        }
    }

    let mediaSourceId: String
    let playSessionId: String
    public let reason: Reason
    let bitrate: Int
    let maxWidth: Int
    let maxHeight: Int
    let positionTicks: Int64
    let audioStreamIndex: Int
    let subtitleIndex: Int
    /// Every device that runs this app decodes H.264 up to here in hardware.
    let h264 = [Capability(width: 3840, height: 2160, frameRate: 60)]

    enum CodingKeys: String, CodingKey {
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case reason = "Reason"
        case bitrate = "Bitrate"
        case maxWidth = "MaxWidth"
        case maxHeight = "MaxHeight"
        case positionTicks = "PositionTicks"
        case audioStreamIndex = "AudioStreamIndex"
        case subtitleIndex = "SubtitleIndex"
        case h264 = "H264"
    }

    /// Anything but a quality with a bitrate asks for the one set on the server, for a video that failed to play.
    /// `networkLimited` is the source instead if the server advised to convert it, within the limits it gave.
    public init(
        mediaSourceId: String,
        playSessionId: String,
        quality: OSMPlaybackQuality,
        positionSeconds: TimeInterval,
        audioStreamIndex: Int?,
        embeddedSubtitleIndex: Int?,
        networkLimited: OSMMediaSource? = nil
    ) {
        self.mediaSourceId = mediaSourceId
        self.playSessionId = playSessionId
        if let networkLimited {
            self.reason = .networkLimit
            self.bitrate = max(0, networkLimited.autoTranscodeBitrate ?? 0)
            self.maxWidth = max(0, networkLimited.autoTranscodeWidth ?? 0)
            self.maxHeight = max(0, networkLimited.autoTranscodeHeight ?? 0)
        } else {
            self.reason = quality.isTranscoded ? .userBitrate : .decoderError
            self.bitrate = max(0, quality.megabits) * 1_000_000
            self.maxWidth = quality.width
            self.maxHeight = quality.height
        }
        self.positionTicks = Int64(max(0, positionSeconds) * 10_000_000)
        self.audioStreamIndex = audioStreamIndex ?? -1
        self.subtitleIndex = embeddedSubtitleIndex ?? -1
    }
}

public struct OSMTranscodeResponse: Sendable, Decodable, Equatable {
    public let sessionId: String?
    public let directStreamUrl: String?
    /// The hardware encoder in use, e.g. `QSV`.
    public let method: String?
    /// `false` when transcoding is switched off on the server.
    public let assistanceAllowed: Bool?
    /// What the converted stream consists of, under the stream numbers of the original.
    public let mediaSource: OSMMediaSource?

    enum CodingKeys: String, CodingKey {
        case sessionId = "SessionId"
        case directStreamUrl = "DirectStreamUrl"
        case method = "Method"
        case assistanceAllowed = "AssistanceAllowed"
        case mediaSource = "MediaSource"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        directStreamUrl = try c.decodeIfPresent(String.self, forKey: .directStreamUrl)
        method = try c.decodeIfPresent(String.self, forKey: .method)
        assistanceAllowed = try c.decodeIfPresent(Bool.self, forKey: .assistanceAllowed)
        // Only shown to the user: nothing in there may keep the stream from playing.
        mediaSource = try? c.decodeIfPresent(OSMMediaSource.self, forKey: .mediaSource)
    }
}
