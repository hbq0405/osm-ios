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
