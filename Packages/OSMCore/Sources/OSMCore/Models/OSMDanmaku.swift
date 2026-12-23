import Foundation

public struct OSMDanmakuComment: Sendable, Decodable, Hashable {
    /// Seconds from the start of the video.
    public let time: TimeInterval
    /// 1 moves across the picture, 4 stands at the bottom, 5 at the top.
    public let mode: Int
    public let color: Int
    public let text: String

    enum CodingKeys: String, CodingKey { case time, mode, color, text }

    public init(time: TimeInterval, mode: Int = 1, color: Int = 0xFFFFFF, text: String) {
        self.time = time
        self.mode = mode
        self.color = color
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time) / 1000
        mode = try c.decodeIfPresent(Int.self, forKey: .mode) ?? 1
        color = try c.decodeIfPresent(Int.self, forKey: .color) ?? 0xFFFFFF
        text = try c.decode(String.self, forKey: .text)
    }

    /// Whether the comment is among the `density` share that is shown. Always the same ones, so that seeking back or
    /// turning the device does not bring up others.
    public func isShown(density: Double) -> Bool {
        guard density < 1 else { return true }
        var hash: UInt32 = 2_166_136_261
        for byte in "\(Int(time * 1000))\(text)".utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Double(hash % 1000) < density * 1000
    }
}

/// The comments of two minutes of a video.
public struct OSMDanmakuResponse: Sendable, Decodable, Equatable {
    public enum Status: String, Sendable {
        case ready, busy, unavailable, unmatched, stale, disabled
    }

    public let status: Status
    public let comments: [OSMDanmakuComment]

    enum CodingKeys: String, CodingKey { case status, comments }

    public init(status: Status, comments: [OSMDanmakuComment] = []) {
        self.status = status
        self.comments = comments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = Status(rawValue: try c.decode(String.self, forKey: .status)) ?? .unavailable
        comments = try c.decodeIfPresent([OSMDanmakuComment].self, forKey: .comments) ?? []
    }
}

/// The user's danmaku switch on the server. How danmaku look is not kept there for each user.
public struct OSMDanmakuPreference: Sendable, Decodable, Equatable {
    public let enabled: Bool
    /// Whether the server offers danmaku at all.
    public let isAvailable: Bool

    enum CodingKeys: String, CodingKey { case enabled, state }
    enum StateKeys: String, CodingKey { case available = "Available" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        let state = try? c.nestedContainer(keyedBy: StateKeys.self, forKey: .state)
        isAvailable = try state?.decodeIfPresent(Bool.self, forKey: .available) ?? true
    }
}

/// How danmaku look, kept on this device.
public struct OSMDanmakuSettings: Sendable, Codable, Equatable {
    public static let fontSizes = 12.0...40.0
    public static let opacities = 0.1...1.0
    public static let densities = 0.1...1.0
    public static let areas = 0.25...1.0
    public static let speeds = 0.5...2.0

    public var fontSize: Double = 20
    public var opacity: Double = 0.85
    /// The share of the comments that is shown.
    public var density: Double = 1
    /// The share of the screen, from the top, that they may cover.
    public var area: Double = 0.5
    public var speed: Double = 1
    /// In the accent color instead of the colors the comments came with.
    public var usesThemeColor = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = try c.decode(Double.self, forKey: .fontSize)
        opacity = try c.decode(Double.self, forKey: .opacity)
        density = try c.decode(Double.self, forKey: .density)
        area = try c.decode(Double.self, forKey: .area)
        speed = try c.decode(Double.self, forKey: .speed)
        // Missing in settings saved by earlier versions, which would otherwise be lost as a whole.
        usesThemeColor = try c.decodeIfPresent(Bool.self, forKey: .usesThemeColor) ?? false
    }

    /// Seconds of video for which a comment is on screen.
    public var displayTime: TimeInterval { 8 / speed }
}

/// The comments of a video as far as they have been loaded.
public struct OSMDanmakuTimeline: Sendable {
    /// The server hands out the comments in windows of this length.
    public static let windowLength: TimeInterval = 120
    static let preload: TimeInterval = 40

    public private(set) var comments: [OSMDanmakuComment] = []
    private var loaded: Set<Int> = []

    public init() {}

    /// The start of the window to load next: the one at `time`, or the one after it when that is near.
    public func missingWindow(at time: TimeInterval, duration: TimeInterval) -> TimeInterval? {
        let current = Int(max(0, time) / Self.windowLength)
        if !loaded.contains(current) { return Double(current) * Self.windowLength }
        let end = Double(current + 1) * Self.windowLength
        guard time > end - Self.preload, end < duration, !loaded.contains(current + 1) else { return nil }
        return end
    }

    public mutating func insert(_ new: [OSMDanmakuComment], windowStart: TimeInterval) {
        guard loaded.insert(Int(windowStart / Self.windowLength)).inserted else { return }
        // Each window starts with the last seconds of the one before it.
        let known = Set(comments)
        comments = (comments + new.filter { !known.contains($0) }).sorted { $0.time < $1.time }
    }

    /// The comments later than `start` and not later than `end`.
    public func comments(after start: TimeInterval, through end: TimeInterval) -> ArraySlice<OSMDanmakuComment> {
        guard start < end else { return [] }
        return comments[firstIndex(after: start)..<firstIndex(after: end)]
    }

    private func firstIndex(after time: TimeInterval) -> Int {
        var low = 0, high = comments.count
        while low < high {
            let middle = (low + high) / 2
            if comments[middle].time > time { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// The danmaku switch as this device knows it. It stays unsynced until the server has taken it.
public struct OSMDanmakuSwitch: Sendable, Codable, Equatable {
    public var isOn: Bool
    public var isSynced: Bool

    public init(isOn: Bool = false, isSynced: Bool = true) {
        self.isOn = isOn
        self.isSynced = isSynced
    }
}
