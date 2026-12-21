import Foundation

public struct OSMSystemResourceUsage: Sendable, Codable, Equatable {
    public let available: Bool
    public let cpuPercent: Double?
    public let memoryUsedBytes: Int64?
    public let memoryLimitBytes: Int64?
    public let memoryPercent: Double?
    public let uptimeSeconds: Int64?

    enum CodingKeys: String, CodingKey {
        case available
        case cpuPercent = "cpu_percent"
        case memoryUsedBytes = "memory_used_bytes"
        case memoryLimitBytes = "memory_limit_bytes"
        case memoryPercent = "memory_percent"
        case uptimeSeconds = "uptime_seconds"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        cpuPercent = try c.decodeIfPresent(Double.self, forKey: .cpuPercent)
        memoryUsedBytes = try c.decodeIfPresent(Int64.self, forKey: .memoryUsedBytes)
        memoryLimitBytes = try c.decodeIfPresent(Int64.self, forKey: .memoryLimitBytes)
        memoryPercent = try c.decodeIfPresent(Double.self, forKey: .memoryPercent)
        uptimeSeconds = try c.decodeIfPresent(Int64.self, forKey: .uptimeSeconds)
    }
}

public struct OSMSubscriptionOverview: Sendable, Codable, Equatable {
    public let totalCount: Int
    public let resolvingCount: Int
    public let washingCount: Int
    public let completedCount: Int

    enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case resolvingCount = "resolving_count"
        case washingCount = "washing_count"
        case completedCount = "completed_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? 0
        resolvingCount = try c.decodeIfPresent(Int.self, forKey: .resolvingCount) ?? 0
        washingCount = try c.decodeIfPresent(Int.self, forKey: .washingCount) ?? 0
        completedCount = try c.decodeIfPresent(Int.self, forKey: .completedCount) ?? 0
    }
}

public struct OSMActivePlaybackSession: Sendable, Codable, Equatable, Identifiable {
    public var id: String { sessionId ?? "\(userName ?? "user")-\(itemName ?? "item")" }
    public let sessionId: String?
    public let userName: String?
    public let clientName: String?
    public let deviceName: String?
    public let itemName: String?
    public let seriesName: String?
    public let deliveryMode: String?
    public let positionSeconds: Double?
    public let durationSeconds: Double?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case userName = "user_name"
        case clientName = "client_name"
        case deviceName = "device_name"
        case itemName = "item_name"
        case seriesName = "series_name"
        case deliveryMode = "delivery_mode"
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
    }
}
