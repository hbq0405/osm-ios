import CoreGraphics
import Foundation

// MARK: - Timeline preview thumbnails

/// Manifest of the server-generated timeline previews of one media source.
public struct OSMPreviewThumbnails: Sendable, Decodable, Equatable {
    public struct Frame: Sendable, Decodable, Equatable {
        public let positionTicks: Int64
        public let index: Int
        public let imageTag: String

        enum CodingKeys: String, CodingKey {
            case positionTicks = "PositionTicks"
            case index = "Index"
            case imageTag = "ImageTag"
        }
    }

    public let frames: [Frame]
    public let aspectRatio: Double?

    enum CodingKeys: String, CodingKey {
        case frames = "Thumbnails"
        case aspectRatio = "AspectRatio"
    }

    /// The frame closest to `seconds`. Frames arrive sorted by position.
    public func frame(at seconds: TimeInterval) -> Frame? {
        guard seconds.isFinite, !frames.isEmpty else { return nil }
        let ticks = Int64(max(0, seconds) * 10_000_000)
        var low = 0, high = frames.count - 1
        while low < high {
            let middle = (low + high) / 2
            if frames[middle].positionTicks < ticks { low = middle + 1 } else { high = middle }
        }
        let previous = frames[max(0, low - 1)]
        return ticks - previous.positionTicks <= abs(frames[low].positionTicks - ticks) ? previous : frames[low]
    }
}

// MARK: - Subtitle choice

/// What the user picked in the subtitle list, described so that it can be found again in another
/// episode or version, where stream indices differ.
public enum OSMSubtitleChoice: Sendable, Codable, Equatable {
    case off
    case translation
    case track(language: String?, label: String)
}

public enum OSMSubtitleSelection: Sendable, Equatable {
    case off
    case translation
    case stream(index: Int)
}

public extension OSMMediaSource {
    /// Subtitle to start with: the remembered choice where this source offers it, otherwise the server default.
    /// `nil` when the server has no default either.
    func initialSubtitle(choice: OSMSubtitleChoice?) -> OSMSubtitleSelection? {
        let canTranslate = subtitleTranslation?.key.isEmpty == false
        switch choice {
        case .off:
            return .off
        case .translation where canTranslate:
            return .translation
        case .track(let language, let label):
            let sameLanguage = subtitleStreams.filter { $0.language == language }
            if let match = sameLanguage.first(where: { $0.formattedLabel == label })
                ?? (language == nil ? nil : sameLanguage.first) {
                return .stream(index: match.index)
            }
        default:
            break
        }
        if let index = defaultSubtitleStreamIndex, index >= 0 { return .stream(index: index) }
        return canTranslate ? .translation : nil
    }
}

// MARK: - Up next

/// Decides when the "next episode" countdown shows and when it moves on by itself. Works in media time,
/// so pausing or buffering holds it.
public struct OSMUpNextCountdown: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case hidden
        /// Media seconds left. Without auto-skip it runs to the end of the file, whose end event moves on.
        case counting(TimeInterval)
        case advance
    }

    /// How long the credits play before auto-skip moves on.
    static let creditsDelay: TimeInterval = 10
    /// Shown this long before the end when there is no credits marker.
    static let fallbackWindow: TimeInterval = 15

    public private(set) var isCancelled = false
    private var creditsEntry: TimeInterval?

    public init() {}

    public mutating func cancel() { isCancelled = true }

    /// Restarts the auto-skip delay, so that seeking inside the credits never moves on immediately.
    public mutating func didSeek() { creditsEntry = nil }

    public mutating func update(
        position: TimeInterval,
        duration: TimeInterval,
        tail: OSMSkipRegion?,
        skipMode: OSMSkipMode
    ) -> Status {
        guard duration > 0 else { return .hidden }
        let credits = skipMode == .disabled ? nil : tail
        let windowStart = min(credits?.start ?? duration, max(duration / 2, duration - Self.fallbackWindow))
        guard position >= windowStart else {
            isCancelled = false
            creditsEntry = nil
            return .hidden
        }
        guard !isCancelled else { return .hidden }
        var deadline = duration
        if skipMode == .autoSkip, let credits, position >= credits.start {
            let entry = creditsEntry ?? position
            creditsEntry = entry
            deadline = min(duration, entry + Self.creditsDelay)
        }
        if position >= deadline, deadline < duration { return .advance }
        return .counting(max(0, deadline - position))
    }
}

// MARK: - Tap gestures

/// Turns raw taps into player actions: a double tap on a side seeks and every further tap adds to it, a double tap
/// in the middle toggles playback, a lone tap toggles the controls.
public struct OSMPlayerTapInterpreter: Sendable {
    public enum Zone: Sendable, Equatable { case left, center, right }
    public enum Action: Sendable, Equatable {
        /// Treat as a single tap unless another tap follows within `doubleTapInterval`.
        case awaitSecondTap
        case togglePlayback
        /// `count` taps in a row; each one is worth one seek step.
        case seek(forward: Bool, count: Int)
    }

    public static let doubleTapInterval: TimeInterval = 0.3
    public static let streakInterval: TimeInterval = 0.7

    private var last: (zone: Zone, time: TimeInterval)?
    private var streak = 0

    public init() {}

    public mutating func tap(_ zone: Zone, at time: TimeInterval) -> Action {
        let interval = streak > 0 ? Self.streakInterval : Self.doubleTapInterval
        let repeated = last.map { $0.zone == zone && time - $0.time <= interval } ?? false
        last = (zone, time)
        guard repeated else {
            streak = 0
            return .awaitSecondTap
        }
        if zone == .center {
            last = nil
            return .togglePlayback
        }
        streak += 1
        return .seek(forward: zone == .right, count: streak)
    }
}

// MARK: - Subtitle placement

/// The strip of the screen two lines of text subtitles need, and where buttons fit next to it.
public struct OSMSubtitleStrip: Sendable, Equatable {
    public let top: CGFloat
    public let bottom: CGFloat
    private let containerHeight: CGFloat

    /// - Parameters:
    ///   - picture: The picture at its original size.
    ///   - bottomPadding: Room to leave at the bottom of the screen.
    ///   - scale: The user's subtitle size.
    public init(container: CGSize, picture: CGRect, bottomPadding: CGFloat, scale: Double) {
        let height = 8 + 54 * scale
        containerHeight = container.height
        if container.height > container.width {
            // Right below the picture.
            top = min(picture.maxY + 8, max(16, container.height - max(bottomPadding, 44) - 60))
        } else {
            top = container.height - max(bottomPadding, 24) - height
        }
        bottom = top + height
    }

    /// Distance from the bottom of the screen for something `height` tall: `preferred` if it fits below the subtitles,
    /// otherwise above them.
    public func clearance(height: CGFloat, preferred: CGFloat) -> CGFloat {
        containerHeight - preferred - height >= bottom ? preferred : containerHeight - top + 6
    }
}

// MARK: - Picture zoom

/// Geometry of zooming a picture that is fitted into its container. Scale 1 is the whole picture; offsets are scroll
/// offsets into the container scaled up by the same factor.
public struct OSMVideoZoomGeometry: Sendable, Equatable {
    public let container: CGSize
    /// The picture at scale 1.
    public let fitted: CGRect

    public init(container: CGSize, video: CGSize) {
        self.container = container
        let video = video.width > 0 && video.height > 0 ? video : CGSize(width: 16, height: 9)
        let scale = max(0, min(container.width / video.width, container.height / video.height))
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        fitted = CGRect(
            x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
            width: size.width, height: size.height
        )
    }

    /// The scale at which the picture just covers the container.
    public var fillScale: CGFloat {
        guard fitted.width > 0, fitted.height > 0 else { return 1 }
        return max(1, container.width / fitted.width, container.height / fitted.height)
    }

    public var maximumScale: CGFloat { max(5, fillScale) }

    /// Extra scroll room on both sides of each axis. Negative values keep the bars beside the picture out of reach; an
    /// axis the picture does not cover has no room at all, which keeps it centred.
    public func inset(scale: CGFloat) -> CGSize {
        CGSize(
            width: -min(fitted.minX * scale, container.width * (scale - 1) / 2),
            height: -min(fitted.minY * scale, container.height * (scale - 1) / 2)
        )
    }

    /// The offset that shows `center`, a point in the picture in 0...1, as close to the middle as the edges allow.
    public func offset(center: CGPoint, scale: CGFloat) -> CGPoint {
        let inset = inset(scale: scale)
        func clamped(_ value: CGFloat, _ inset: CGFloat, _ length: CGFloat) -> CGFloat {
            min(max(value, -inset), length * (scale - 1) + inset)
        }
        return CGPoint(
            x: clamped((fitted.minX + center.x * fitted.width) * scale - container.width / 2, inset.width, container.width),
            y: clamped((fitted.minY + center.y * fitted.height) * scale - container.height / 2, inset.height, container.height)
        )
    }

    /// The point of the picture in the middle of the container.
    public func center(offset: CGPoint, scale: CGFloat) -> CGPoint {
        guard scale > 0, fitted.width > 0, fitted.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: ((offset.x + container.width / 2) / scale - fitted.minX) / fitted.width,
            y: ((offset.y + container.height / 2) / scale - fitted.minY) / fitted.height
        )
    }

    public func pictureRect(offset: CGPoint, scale: CGFloat) -> CGRect {
        CGRect(
            x: fitted.minX * scale - offset.x, y: fitted.minY * scale - offset.y,
            width: fitted.width * scale, height: fitted.height * scale
        )
    }

    /// Where a pinch settles: close to the original size or to filling the screen counts as meant.
    public func settledScale(_ scale: CGFloat) -> CGFloat {
        if scale < 1.04 { return 1 }
        if abs(scale / fillScale - 1) < 0.05 { return fillScale }
        return min(scale, maximumScale)
    }
}
