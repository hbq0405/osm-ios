import Foundation

public enum OSMSkipMode: Int, Sendable, Codable, CaseIterable {
    case showButton = 0
    case autoSkip = 1
    case disabled = 2

    public var label: String {
        switch self {
        case .showButton: return "显示跳过按钮"
        case .autoSkip: return "自动跳过"
        case .disabled: return "关闭"
        }
    }
}

public struct OSMPlaybackInfoResponse: Sendable, Codable, Equatable {
    public let mediaSources: [OSMMediaSource]
    public let playSessionId: String
    public let defaultAudioStreamIndex: Int?
    public let defaultSubtitleStreamIndex: Int?

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
        case defaultAudioStreamIndex = "DefaultAudioStreamIndex"
        case defaultSubtitleStreamIndex = "DefaultSubtitleStreamIndex"
    }
}

public struct OSMDanmakuComment: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(time)-\(mode)-\(text.hashValue)" }
    public let time: Double
    public let mode: Int
    public let color: Int
    public let text: String

    enum CodingKeys: String, CodingKey {
        case time = "t"
        case mode = "m"
        case color = "c"
        case text = "p"
        // Fallback Emby/OSM verbose keys
        case timeAlt = "time"
        case modeAlt = "mode"
        case colorAlt = "color"
        case textAlt = "text"
    }

    public init(time: Double, mode: Int = 1, color: Int = 0xFFFFFF, text: String) {
        self.time = time
        self.mode = mode
        self.color = color
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decodeIfPresent(Double.self, forKey: .time)
            ?? c.decodeIfPresent(Double.self, forKey: .timeAlt) ?? 0
        mode = try c.decodeIfPresent(Int.self, forKey: .mode)
            ?? c.decodeIfPresent(Int.self, forKey: .modeAlt) ?? 1
        color = try c.decodeIfPresent(Int.self, forKey: .color)
            ?? c.decodeIfPresent(Int.self, forKey: .colorAlt) ?? 0xFFFFFF
        text = try c.decodeIfPresent(String.self, forKey: .text)
            ?? c.decodeIfPresent(String.self, forKey: .textAlt) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(time, forKey: .time)
        try c.encode(mode, forKey: .mode)
        try c.encode(color, forKey: .color)
        try c.encode(text, forKey: .text)
    }
}

public struct OSMDanmakuResponse: Sendable, Codable, Equatable {
    public let enabled: Bool
    public let comments: [OSMDanmakuComment]

    enum CodingKeys: String, CodingKey {
        case enabled = "Enabled"
        case comments = "Comments"
        case items = "Items"
    }

    public init(enabled: Bool = true, comments: [OSMDanmakuComment] = []) {
        self.enabled = enabled
        self.comments = comments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        comments = try c.decodeIfPresent([OSMDanmakuComment].self, forKey: .comments)
            ?? c.decodeIfPresent([OSMDanmakuComment].self, forKey: .items)
            ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(comments, forKey: .comments)
    }
}

public struct OSMSubtitleTranslationCueInput: Sendable, Codable, Equatable {
    public let start: Int
    public let end: Int
    public let text: String

    public init(start: Int, end: Int, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct OSMSubtitleTranslationRequest: Sendable, Codable, Equatable {
    public let key: String
    public let position: Int
    public let cues: [OSMSubtitleTranslationCueInput]
    public let serverExtract: Bool

    enum CodingKeys: String, CodingKey {
        case key
        case position
        case cues
        case serverExtract = "server_extract"
    }

    public init(
        key: String,
        position: Int,
        cues: [OSMSubtitleTranslationCueInput] = [],
        serverExtract: Bool = true
    ) {
        self.key = key
        self.position = max(0, min(position, 604_800_000))
        self.cues = cues
        self.serverExtract = serverExtract
    }
}

public struct OSMSubtitleTranslatedCue: Sendable, Codable, Equatable {
    public let start: Int
    public let end: Int
    public let text: String
    public let source: String?

    public init(start: Int, end: Int, text: String, source: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.source = source
    }
}

public struct OSMSubtitleTranslationResponse: Sendable, Codable, Equatable {
    public let enabled: Bool
    public let key: String?
    public let complete: Bool
    public let cues: [OSMSubtitleTranslatedCue]
    public let sourceIndex: Int?
    public let sourceOrdinal: Int?
    public let mode: String?
    public let target: String?
    public let isBitmap: Bool

    enum CodingKeys: String, CodingKey {
        case enabled = "Enabled"
        case key = "Key"
        case complete = "Complete"
        case cues = "Cues"
        case sourceIndex = "SourceIndex"
        case sourceOrdinal = "SourceOrdinal"
        case mode = "Mode"
        case target = "Target"
        case isBitmap = "IsBitmap"
    }

    public init(
        enabled: Bool,
        key: String? = nil,
        complete: Bool = false,
        cues: [OSMSubtitleTranslatedCue] = [],
        sourceIndex: Int? = nil,
        sourceOrdinal: Int? = nil,
        mode: String? = nil,
        target: String? = nil,
        isBitmap: Bool = false
    ) {
        self.enabled = enabled
        self.key = key
        self.complete = complete
        self.cues = cues
        self.sourceIndex = sourceIndex
        self.sourceOrdinal = sourceOrdinal
        self.mode = mode
        self.target = target
        self.isBitmap = isBitmap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        key = try c.decodeIfPresent(String.self, forKey: .key)
        complete = try c.decodeIfPresent(Bool.self, forKey: .complete) ?? false
        cues = try c.decodeIfPresent([OSMSubtitleTranslatedCue].self, forKey: .cues) ?? []
        sourceIndex = try c.decodeIfPresent(Int.self, forKey: .sourceIndex)
        sourceOrdinal = try c.decodeIfPresent(Int.self, forKey: .sourceOrdinal)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        isBitmap = try c.decodeIfPresent(Bool.self, forKey: .isBitmap) ?? false
    }
}

public struct OSMPlaybackReportPayload: Sendable, Codable {
    public let itemId: String
    public let mediaSourceId: String
    public let playSessionId: String
    public let positionTicks: Int64
    public let isPaused: Bool
    public let audioStreamIndex: Int?
    public let subtitleStreamIndex: Int?
    public let playedToCompletion: Bool?

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case isPaused = "IsPaused"
        case audioStreamIndex = "AudioStreamIndex"
        case subtitleStreamIndex = "SubtitleStreamIndex"
        case playedToCompletion = "PlayedToCompletion"
    }

    public init(
        itemId: String,
        mediaSourceId: String,
        playSessionId: String,
        positionSeconds: TimeInterval,
        isPaused: Bool,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        playedToCompletion: Bool? = nil
    ) {
        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.playSessionId = playSessionId
        self.positionTicks = Int64(max(0, positionSeconds) * 10_000_000.0)
        self.isPaused = isPaused
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
        self.playedToCompletion = playedToCompletion
    }
}

// MARK: - OSM Chapter / Intro / Commercial / Preview Skip Layout (ported from playback.js)

public enum OSMSkipSegmentKind: String, Sendable, Equatable {
    case intro
    case commercial
    case credits
    case preview
}

public struct OSMSkipRegion: Sendable, Equatable {
    public let kind: OSMSkipSegmentKind
    public let label: String
    public let start: TimeInterval
    public let end: TimeInterval

    public init(kind: OSMSkipSegmentKind, label: String, start: TimeInterval, end: TimeInterval) {
        self.kind = kind
        self.label = label
        self.start = start
        self.end = end
    }

    public var actionLabel: String {
        switch kind {
        case .intro: return "跳过片头"
        case .commercial: return "跳过广告"
        case .credits: return "跳过片尾"
        case .preview: return "跳过下集预告"
        }
    }

    public var noticeLabel: String {
        switch kind {
        case .intro: return "已跳过片头"
        case .commercial: return "已跳过广告"
        case .credits: return "已跳过片尾"
        case .preview: return "已跳过下集预告"
        }
    }
}

public struct OSMChapterLayout: Sendable, Equatable {
    public let intro: OSMSkipRegion?
    public let commercials: [OSMSkipRegion]
    public let tail: OSMSkipRegion?

    public init(intro: OSMSkipRegion? = nil, commercials: [OSMSkipRegion] = [], tail: OSMSkipRegion? = nil) {
        self.intro = intro
        self.commercials = commercials
        self.tail = tail
    }

    private static let adjacentMergeGap: TimeInterval = 5
    private static let previewAdMaxGap: TimeInterval = 150
    private static let previewAdChainGap: TimeInterval = 20
    private static let previewAdMinRatio: Double = 0.55

    public var allRegions: [OSMSkipRegion] {
        var result: [OSMSkipRegion] = []
        if let intro { result.append(intro) }
        result.append(contentsOf: commercials)
        if let tail { result.append(tail) }
        return result.sorted { $0.start < $1.start }
    }

    public func activeSegment(at position: TimeInterval, duration: TimeInterval) -> OSMSkipRegion? {
        guard position >= 0, position < duration, duration > 0 else { return nil }
        if let intro, position >= intro.start, position < intro.end {
            return intro
        }
        for ad in commercials where position >= ad.start && position < ad.end {
            return ad
        }
        if let tail, position >= tail.start {
            return tail
        }
        return nil
    }

    public static func resolve(chapters: [OSMChapterMarker], duration: TimeInterval) -> OSMChapterLayout {
        guard duration.isFinite, duration > 0 else {
            return OSMChapterLayout(intro: nil, commercials: [], tail: nil)
        }
        struct RawMarker {
            let type: String
            let time: TimeInterval
            let rawName: String
        }
        let validTypes: Set<String> = ["IntroStart", "IntroEnd", "CreditsStart", "CommercialStart", "CommercialEnd"]
        let markers: [RawMarker] = chapters.compactMap { chapter in
            guard let type = chapter.markerType, validTypes.contains(type),
                  let ticks = chapter.startPositionTicks else { return nil }
            let sec = Double(ticks) / 10_000_000.0
            guard sec.isFinite, sec >= 0 else { return nil }
            return RawMarker(type: type, time: sec, rawName: (chapter.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }

        var points: [String: TimeInterval] = [:]
        for m in markers where m.type != "CommercialStart" && m.type != "CommercialEnd" {
            points[m.type] = m.time
        }

        var intro: OSMSkipRegion?
        if let s = points["IntroStart"], let e = points["IntroEnd"], s >= 0, e > s, e < duration {
            intro = OSMSkipRegion(kind: .intro, label: "片头", start: s, end: e)
        }

        // Pair commercials
        let commercialMarkers = markers
            .filter { $0.type == "CommercialStart" || $0.type == "CommercialEnd" }
            .sorted { lhs, rhs in
                if lhs.time != rhs.time { return lhs.time < rhs.time }
                return lhs.type == "CommercialStart" && rhs.type != "CommercialStart"
            }

        var rawAds: [OSMSkipRegion] = []
        var adStart: TimeInterval = -1
        for m in commercialMarkers {
            if m.type == "CommercialStart" {
                adStart = m.time
            } else if m.type == "CommercialEnd", adStart >= 0, m.time > adStart, m.time < duration {
                rawAds.append(OSMSkipRegion(kind: .commercial, label: "广告", start: adStart, end: m.time))
                adStart = -1
            }
        }

        // Merge adjacent commercials
        var commercials: [OSMSkipRegion] = []
        for ad in rawAds {
            if let last = commercials.last, ad.start <= last.end + adjacentMergeGap {
                commercials[commercials.count - 1] = OSMSkipRegion(
                    kind: .commercial,
                    label: "广告",
                    start: last.start,
                    end: max(last.end, ad.end)
                )
            } else {
                commercials.append(ad)
            }
        }

        let creditsIsPreview = markers.first { $0.type == "CreditsStart" }?.rawName == "下集预告"
        var tail: OSMSkipRegion?
        if let cs = points["CreditsStart"], cs >= 0, cs < duration {
            tail = OSMSkipRegion(
                kind: creditsIsPreview ? .preview : .credits,
                label: creditsIsPreview ? "下集预告" : "片尾",
                start: cs,
                end: duration
            )
        }

        // Merge commercials adjacent to Intro
        if var curIntro = intro, !commercials.isEmpty {
            var changed = true
            while changed {
                changed = false
                var remaining: [OSMSkipRegion] = []
                for ad in commercials {
                    let beforeIntro = ad.end <= curIntro.start + adjacentMergeGap
                        && curIntro.start - ad.end <= adjacentMergeGap
                        && ad.start < curIntro.start
                    let afterIntro = ad.start >= curIntro.start
                        && ad.start <= curIntro.end + adjacentMergeGap
                        && (tail == nil || ad.end < tail!.start)
                    if beforeIntro || afterIntro {
                        curIntro = OSMSkipRegion(
                            kind: .intro,
                            label: "片头",
                            start: min(curIntro.start, ad.start),
                            end: max(curIntro.end, ad.end)
                        )
                        changed = true
                    } else {
                        remaining.append(ad)
                    }
                }
                commercials = remaining
            }
            intro = curIntro
        }

        // Merge trailing commercials near Credits into Preview
        if let curTail = tail, !commercials.isEmpty {
            let minPreviewStart = max(duration * previewAdMinRatio, intro.map { $0.end + 30 } ?? 0)
            var previewStart: TimeInterval?
            while let candidate = commercials.last {
                if candidate.start < minPreviewStart { break }
                if let currentPreview = previewStart {
                    if candidate.end <= currentPreview + 5 && currentPreview - candidate.end <= previewAdChainGap {
                        previewStart = candidate.start
                        commercials.removeLast()
                        continue
                    }
                    break
                } else {
                    let gap = curTail.start - candidate.end
                    if candidate.end <= curTail.start + 15 && gap <= previewAdMaxGap {
                        previewStart = candidate.start
                        commercials.removeLast()
                        continue
                    }
                    break
                }
            }
            if let previewStart {
                tail = OSMSkipRegion(kind: .preview, label: "下集预告", start: previewStart, end: duration)
            }
        }

        return OSMChapterLayout(intro: intro, commercials: commercials, tail: tail)
    }
}
