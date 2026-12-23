import Foundation

/// Something that has come into the library for this account.
public struct OSMIngestUpdate: Sendable, Decodable, Equatable {
    /// The same in every place that reports it.
    public let eventId: String
    public let itemId: String
    public let name: String
    public let seriesName: String
    public let outcome: String

    enum CodingKeys: String, CodingKey {
        case eventId = "EventId"
        case itemId = "Id"
        case name = "Name"
        case seriesName = "SeriesName"
        case outcome = "Outcome"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eventId = try c.decode(String.self, forKey: .eventId)
        itemId = try c.decode(String.self, forKey: .itemId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        seriesName = try c.decodeIfPresent(String.self, forKey: .seriesName) ?? ""
        outcome = try c.decodeIfPresent(String.self, forKey: .outcome) ?? ""
    }
}

/// What has come in for an account's subscriptions and the series it watches.
public struct OSMIngestUpdates: Sendable, Decodable {
    public let items: [OSMIngestUpdate]
    /// Where to go on the next time.
    public let cursor: String
    public let hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case cursor = "Cursor"
        case hasMore = "HasMore"
    }
}

/// How far the server is with a resource it was asked to get.
public struct OSMAcquireStatus: Sendable, Decodable {
    public let isFinished: Bool
    public let isFailed: Bool
    public let error: String
    public let ingested: [OSMIngestUpdate]

    enum CodingKeys: String, CodingKey {
        case isFinished = "finished"
        case isFailed = "failed"
        case error
        case ingested = "ingest_items"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isFinished = try c.decode(Bool.self, forKey: .isFinished)
        isFailed = try c.decodeIfPresent(Bool.self, forKey: .isFailed) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
        ingested = try c.decodeIfPresent([OSMIngestUpdate].self, forKey: .ingested) ?? []
    }
}

public struct OSMAcquisition: Sendable, Decodable {
    /// The task to follow. Downloads of torrents have none.
    public let runId: Int?
    public let downloader: String?

    enum CodingKeys: String, CodingKey {
        case runId = "workflow_run_id"
        case downloader
    }
}

/// A resource the server is getting for this account.
public struct OSMAcquireRun: Sendable, Codable, Equatable, Identifiable {
    /// The server has given up on it by then.
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    public let id: Int
    public let title: String
    /// The `OSMDiscoveryItem` it is for.
    public let itemId: String
    public let started: Date

    public init(id: Int, item: OSMDiscoveryItem, started: Date = .now) {
        self.id = id
        self.title = item.title
        self.itemId = item.id
        self.started = started
    }

    public func isExpired(at date: Date = .now) -> Bool { date.timeIntervalSince(started) > Self.lifetime }
}

/// What one account on this device has to remember between two looks at the server.
public struct OSMIngestState: Sendable, Codable, Equatable {
    public var isEnabled = false
    /// `nil` until the server has said from where to count.
    public var cursor: String?
    public var runs: [OSMAcquireRun] = []
    private var seenEvents: [String] = []

    public init() {}

    /// Those not reported yet. A resource that was asked for also shows up in the updates.
    public mutating func unseen(_ updates: [OSMIngestUpdate]) -> [OSMIngestUpdate] {
        let new = updates.reduce(into: [OSMIngestUpdate]()) { new, update in
            if !seenEvents.contains(update.eventId), !new.contains(where: { $0.eventId == update.eventId }) { new.append(update) }
        }
        seenEvents = (seenEvents + new.map(\.eventId)).suffix(1000)
        return new
    }
}

public struct OSMIngestNotice: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let title: String
    public let message: String
    /// The item to open.
    public let itemId: String?
    public let isFailure: Bool

    public init(title: String, message: String, itemId: String? = nil, isFailure: Bool = false) {
        self.title = title
        self.message = message
        self.itemId = itemId
        self.isFailure = isFailure
    }

    /// One notice per series or movie, and a last one for the rest where there are many.
    public static func notices(for updates: [OSMIngestUpdate], limit: Int = 3) -> [OSMIngestNotice] {
        var keys: [String] = []
        var groups: [String: [OSMIngestUpdate]] = [:]
        for update in updates {
            let key = update.seriesName.isEmpty ? update.itemId : "\(update.seriesName)|\(update.outcome == "replaced")"
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(update)
        }
        // A rest of one is no shorter than its own notice.
        let shown = keys.count > limit + 1 ? limit : keys.count
        var notices = keys.prefix(shown).compactMap { groups[$0].flatMap(notice) }
        if shown < keys.count {
            notices.append(OSMIngestNotice(title: "还有 \(keys.count - shown) 部影视有更新", message: "可在首页的最新入库中查看"))
        }
        return notices
    }

    private static func notice(for updates: [OSMIngestUpdate]) -> OSMIngestNotice? {
        guard let first = updates.first else { return nil }
        // Several versions of one episode are still one episode.
        let count = Set(updates.map(\.itemId)).count
        let isReplaced = first.outcome == "replaced"
        guard !first.seriesName.isEmpty else {
            let title = isReplaced ? "洗版成功" : first.outcome == "version_added" ? "新增版本" : "已入库"
            return OSMIngestNotice(title: title, message: first.name, itemId: first.itemId)
        }
        return OSMIngestNotice(
            title: isReplaced ? "《\(first.seriesName)》洗版成功" : "《\(first.seriesName)》有更新",
            message: count > 1 ? "共 \(count) 集" : first.name,
            itemId: first.itemId
        )
    }
}
