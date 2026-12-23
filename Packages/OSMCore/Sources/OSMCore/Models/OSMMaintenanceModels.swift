import Foundation

/// What the server is to look up again for an item and everything in it.
public enum OSMMetadataRefresh: String, Sendable, CaseIterable {
    case missing = "missing_metadata"
    case metadata = "replace_metadata"
    case images = "replace_images"
    case everything = "replace_metadata_images"

    public var label: String {
        switch self {
        case .missing: return "补全缺失的元数据"
        case .metadata: return "替换全部元数据"
        case .images: return "只替换图片"
        case .everything: return "替换元数据和图片"
        }
    }
}

/// The server's answer to a request for a refresh.
public struct OSMRefreshRequestResult: Sendable, Decodable {
    public let submitted: Bool
    public let reason: String?
    /// `nil` when there is nothing to wait for.
    public let runId: Int?

    enum CodingKeys: String, CodingKey {
        case submitted
        case reason
        case runId = "RefreshRunId"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        submitted = try c.decodeIfPresent(Bool.self, forKey: .submitted) ?? false
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        runId = try c.decodeIfPresent(Int.self, forKey: .runId)
    }
}

public struct OSMRefreshStatus: Sendable, Decodable {
    /// "succeeded", "partial", "cancelled" or "failed" once finished.
    public let status: String
    public let finished: Bool
}
