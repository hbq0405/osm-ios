import Foundation

/// Where the server can get a title from.
public enum OSMResourceSource: String, Sendable, CaseIterable, Identifiable {
    case sharedPool = "shared"
    case re0
    case channel
    case pt

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sharedPool: "共享池"
        case .re0: "re0"
        case .channel: "频道"
        case .pt: "PT"
        }
    }

    var path: String { "/api/tv/discover/\(rawValue)-resources" }

    /// Every source has its own names for the same things.
    func query(for item: OSMDiscoveryItem, season: Int?) -> [URLQueryItem] {
        let kind = item.kind.resourceName
        var query = [URLQueryItem(name: "tmdb_id", value: item.tmdbId)]
        switch self {
        case .sharedPool:
            query += [
                .init(name: "item_type", value: season == nil ? kind : "season"),
                .init(name: "q", value: item.title), .init(name: "limit", value: "100"),
            ]
        case .re0:
            query += [.init(name: "media_type", value: kind), .init(name: "require_complete", value: "false")]
            if let season { query.append(.init(name: "season", value: String(season))) }
        case .channel, .pt:
            query += [
                .init(name: "media_type", value: kind), .init(name: "q", value: item.title),
                .init(name: "year", value: item.year),
            ]
            if let season { query.append(.init(name: self == .pt ? "season" : "season_number", value: String(season))) }
        }
        return query
    }
}

/// One version of a title that the server can get.
public struct OSMCloudResource: Sendable, Identifiable, Hashable {
    public enum Tone: Sendable { case plain, good, info, warning }

    public struct Tag: Sendable, Hashable, Identifiable {
        public var id: String { text }
        public let text: String
        public let tone: Tone
    }

    public let id: String
    public let source: OSMResourceSource
    public let title: String
    /// A second title or a remark.
    public let detail: String
    public let tags: [Tag]
    /// Why the rules of the server would not have picked this torrent.
    public let rejection: String?
    /// What to know before getting it.
    public let warnings: [String]
    /// Sent back as it came.
    let raw: OSMJSONValue
    /// The season of a torrent.
    let season: Int?
}

public struct OSMResourceResults: Sendable {
    public let resources: [OSMCloudResource]
    /// Why this source is not in use on the server.
    public let disabledReason: String?

    init(_ json: OSMJSONValue, source: OSMResourceSource, season: Int?) {
        if json["enabled"] == .bool(false) {
            resources = []
            disabledReason = json.first("reason") ?? "服务器未启用此来源"
            return
        }
        disabledReason = nil
        let rows = json.rows
        switch source {
        case .sharedPool:
            resources = Self.sharedVersions(rows)
                // Only this source also returns other seasons.
                .filter { season == nil || $0.season == season }
                .enumerated().map { OSMCloudResource(shared: $1.raw, season: $1.season, index: $0) }
        case .pt:
            resources = rows.map(PTResource.init).sorted(by: PTResource.isBetter)
                .enumerated().map { OSMCloudResource($1, index: $0) }
        case .re0, .channel:
            resources = rows.enumerated().map { OSMCloudResource($1, source: source, index: $0) }
        }
    }

    // MARK: Shared pool

    private struct SharedVersion {
        let raw: OSMJSONValue
        let season: Int?
    }

    /// A row may stand for several versions, and each version may be offered by several sources.
    private static func sharedVersions(_ rows: [OSMJSONValue]) -> [SharedVersion] {
        rows.flatMap { row -> [SharedVersion] in
            guard !row["versions"].array.isEmpty else { return [SharedVersion(raw: row, season: row.sharedSeason)] }
            var keys: [String] = []
            var groups: [String: [OSMJSONValue]] = [:]
            for (index, version) in row["versions"].array.enumerated() {
                var version = version
                // The row is only a heading: never take over what identifies its files.
                for key in ["title", "name", "tmdb_id", "season_number", "pan_type", "release_year", "year", "poster_path"]
                where version[key].text.isEmpty && row[key] != .null {
                    version[key] = row[key]
                }
                let key = version.sharedVersionKey ?? "row:\(index)"
                if groups[key] == nil { keys.append(key) }
                groups[key, default: []].append(version)
            }
            return keys.map { key in
                let sources = groups[key] ?? []
                let sorted = sources.filter(\.isTransferable) + sources.filter { !$0.isTransferable }
                var best = sorted[0]
                let count = sorted.reduce(0) { $0 + max(1, $1["_shared_pool_source_count"].int ?? $1["source_count"].int ?? 1) }
                best["_shared_pool_source_count"] = .int(Int64(count))
                // What the server falls back to when the best one does not work.
                best["_shared_pool_alternative_sources"] = .array(Array(sorted.prefix(20)))
                return SharedVersion(raw: best, season: best.sharedSeason)
            }
        }
    }
}

extension OSMCloudResource {
    /// The request that makes the server get this resource.
    func acquisition(for item: OSMDiscoveryItem, season: Int?) -> (path: String, query: [URLQueryItem], body: [String: OSMJSONValue]) {
        // Lets the server tell what has come into the library through this request.
        var watch = [
            URLQueryItem(name: "TmdbId", value: item.tmdbId),
            URLQueryItem(name: "MediaType", value: item.kind.rawValue),
        ]
        if let season { watch.append(.init(name: "SeasonNumber", value: String(season))) }
        let path = source.path + "/acquire"

        switch source {
        case .sharedPool:
            return (path, watch, ["source": raw.sharedSource])
        case .channel:
            return (path, watch, ["resource": raw])
        case .re0:
            var body: [String: OSMJSONValue] = [
                "slug": .string(raw.first("slug", "id") ?? ""), "title": .string(item.title),
                "tmdb_id": .string(item.tmdbId), "media_type": .string(item.kind.resourceName),
            ]
            if let season { body["season_number"] = .int(Int64(season)) }
            return (path, watch, body)
        case .pt:
            var body: [String: OSMJSONValue] = [
                "tmdb_id": .string(item.tmdbId), "media_type": .string(item.kind.resourceName),
                "media_title": .string(item.title), "poster_path": .string(item.posterPath), "release_date": .string(item.date),
            ]
            for key in [
                "site_key", "guid", "title", "subtitle", "labels", "download_url", "detail_url", "size_bytes",
                "seeders", "download_factor", "upload_factor", "published_at", "hit_and_run",
            ] where raw[key] != .null {
                body[key] = raw[key]
            }
            if let season = season ?? self.season, season >= 0 { body["season"] = .int(Int64(season)) }
            return (path, [], body)
        }
    }

    fileprivate init(shared raw: OSMJSONValue, season: Int?, index: Int) {
        var tags = TagList()
        if let season { tags.add(season == 0 ? "特别篇" : "第 \(season) 季", .info) }
        tags.add(raw.isTransferable ? "可转存" : "可秒传", .good)
        tags.addMedia(raw)
        if let count = raw["_shared_pool_source_count"].int, count > 1 { tags.add("共享源 \(count)", .info) }
        self.init(
            id: "shared-\(index)", source: .sharedPool, title: raw.first("title", "name") ?? "未命名资源", detail: "",
            tags: tags.items, rejection: nil, warnings: [], raw: raw, season: season
        )
    }

    fileprivate init(_ raw: OSMJSONValue, source: OSMResourceSource, index: Int) {
        var tags = TagList()
        var warnings: [String] = []
        if source == .re0 {
            let points = raw["unlock_points"].number ?? 0
            if raw["already_owned"].isTrue {
                tags.add("已解锁", .good)
            } else if points > 0 {
                let text = "\(Int(points.rounded(.up))) 积分"
                tags.add(text, .warning)
                warnings.append("将消耗服务器账号的 \(text)。")
            } else {
                tags.add("免费", .good)
            }
            tags.add(raw["_season_match_label"].text, .info)
            tags.add(raw["_completion_label"].text, .info)
        }
        tags.add(raw.panTypeLabel, .plain)
        tags.addMedia(raw)
        if source == .channel {
            tags.add(raw["source_channel"].text, .info)
            tags.add(String(raw["message_date"].text.prefix(10)), .plain)
        }
        self.init(
            id: "\(source.rawValue)-\(index)", source: source, title: raw.first("title", "name") ?? "未命名资源",
            detail: raw["remark"].text, tags: tags.items, rejection: nil, warnings: warnings, raw: raw, season: nil
        )
    }

    fileprivate init(_ torrent: PTResource, index: Int) {
        let raw = torrent.raw, meta = torrent.meta
        let title = raw["title"].text, subtitle = raw["subtitle"].text
        var tags = TagList()
        tags.add(raw.first("site_name", "site_key") ?? "PT", .info)
        tags.add(torrent.episodeLabel, .info)
        if let level = torrent.washingLevel { tags.add("洗版 P\(level)", .warning) }
        if let promotion = torrent.promotion { tags.add(promotion, .good) }
        if torrent.isHitAndRun { tags.add("H&R", .warning) }
        tags.add("做种 \(torrent.seeders)", torrent.seeders >= 5 ? .good : .warning)
        tags.add(raw.sizeLabel, .plain)
        for key in ["resolution", "dynamic_range", "source", "video_codec", "audio_codec"] { tags.add(meta[key].text, .plain) }
        if meta["has_chinese_audio"].isTrue { tags.add("国语", .good) }
        if meta["has_special_sub"].isTrue {
            tags.add("特效字幕", .good)
        } else if meta["has_chinese_sub"].isTrue {
            tags.add("中字", .good)
        }
        tags.add(meta["release_group"].text, .plain)
        // The Chinese subtitle is easier to read than the name of the torrent.
        let leadsWithSubtitle = subtitle.count >= 4
        self.init(
            id: "pt-\(index)", source: .pt,
            title: leadsWithSubtitle ? subtitle : title.isEmpty ? "未命名种子" : title,
            detail: leadsWithSubtitle && title != subtitle ? title : "",
            tags: tags.items,
            rejection: torrent.isPassed ? nil : torrent.rejection,
            warnings: torrent.isHitAndRun ? ["此种子有 H&R 考核，请先确认站点的保种要求。"] : [],
            raw: raw, season: meta["season"].int
        )
    }

    private struct TagList {
        private(set) var items: [Tag] = []

        mutating func add(_ text: String, _ tone: Tone) {
            guard !text.isEmpty, items.count < 12, !items.contains(where: { $0.text == text }) else { return }
            items.append(Tag(text: text, tone: tone))
        }

        mutating func addMedia(_ raw: OSMJSONValue) {
            add(raw.sizeLabel, .plain)
            add(raw.summary("video_resolution", "resolution", "resolution_display"), .plain)
            let effect = raw.summary("effect", "effect_key", "effect_display", "hdr_type", "dynamic_range")
            if effect.uppercased() != "SDR" { add(effect, .plain) }
            add(raw.summary("video_codec", "codec"), .plain)
            add(raw.episodeProgress, .info)
            if raw["quality"].text != "[]" { add(raw["quality"].text, .plain) }
            for label in raw["tag_labels"].array { add(label.text, .plain) }
            if raw["is_clean_version"].isTrue { add("纯净版", .warning) }
        }
    }
}

/// A torrent with what the server makes of it.
private struct PTResource {
    let raw: OSMJSONValue
    let meta: OSMJSONValue
    let isPassed: Bool
    let rejection: String
    let score: Int
    let washingLevel: Int?

    init(_ json: OSMJSONValue) {
        raw = json["item"] == .null ? json : json["item"]
        meta = json["meta"]
        isPassed = json["passed"] != .bool(false)
        rejection = json.first("reject_reason") ?? "不符合筛选规则"
        score = json["score"].int ?? 0
        washingLevel = json["washing_level"].int.flatMap { $0 > 0 ? $0 : nil }
    }

    var seeders: Int { raw["seeders"].int ?? 0 }
    var isHitAndRun: Bool { raw["hit_and_run"].isTrue }

    var promotion: String? {
        guard let factor = raw["download_factor"].number, factor < 1 else { return nil }
        if factor > 0 { return "下载 \(Int((factor * 100).rounded()))%" }
        return (raw["upload_factor"].number ?? 1) >= 2 ? "2X 免费" : "免费"
    }

    var episodeLabel: String {
        var text = ""
        if let season = meta["season"].int {
            text = String(format: "S%02d", season)
            if let end = meta["season_end"].int, end > season { text += String(format: "-S%02d", end) }
        }
        if let episode = meta["episode_start"].int {
            text += String(format: "E%02d", episode)
            if let end = meta["episode_end"].int, end > episode { text += String(format: "-E%02d", end) }
        } else if meta["is_complete_season"].isTrue {
            text += " 全季"
        } else if meta["is_season_pack"].isTrue {
            text += " 季包"
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func isBetter(_ a: PTResource, _ b: PTResource) -> Bool {
        if a.isPassed != b.isPassed { return a.isPassed }
        let washing = (a.washingLevel ?? .max, b.washingLevel ?? .max)
        if washing.0 != washing.1 { return washing.0 < washing.1 }
        if a.seeders != b.seeders { return a.seeders > b.seeders }
        return a.score > b.score
    }
}

private extension OSMJSONValue {
    var rows: [OSMJSONValue] {
        for key in ["items", "results", "resources", "data"] {
            if case .array(let rows) = self[key] { return rows }
            if case .object = self[key] { return self[key].rows }
        }
        return []
    }

    /// Resources carry some of their data in nested summaries, a few of them as text.
    func summary(_ keys: String...) -> String {
        var containers = [self]
        for key in ["version_summary", "summary_json", "media_signature_json", "rapid_meta_json"] {
            containers.append(self[key].parsed)
        }
        for container in containers {
            for key in keys {
                let text = container[key].text
                if !text.isEmpty, text.lowercased() != "unknown", text != "未知", text != "[]" { return text }
            }
        }
        return ""
    }

    var parsed: OSMJSONValue {
        guard case .string(let text) = self else { return self }
        return (try? JSONDecoder().decode(OSMJSONValue.self, from: Data(text.utf8))) ?? .null
    }

    var sizeLabel: String {
        if let text = first("share_size", "size_text") { return text }
        for key in ["total_size", "size", "file_size", "size_bytes"] {
            // `size` is already text in some.
            guard let bytes = self[key].number else {
                if !self[key].text.isEmpty { return self[key].text }
                continue
            }
            if bytes > 0, bytes < 1e18 {
                let formatter = ByteCountFormatter()
                formatter.countStyle = .binary
                return formatter.string(fromByteCount: Int64(bytes))
            }
        }
        return ""
    }

    var episodeProgress: String {
        let text = self["progress_text"].text.replacingOccurrences(of: " ", with: "")
        if text.range(of: #"^\d+/\d+$"#, options: .regularExpression) != nil { return "\(text) 集" }
        if let current = self["progress_current"].int ?? self["episode_available"].int,
           let total = self["progress_total"].int ?? self["episode_total"].int, total > 0 {
            return "\(current)/\(total) 集"
        }
        return ""
    }

    var panTypeLabel: String {
        let type = self["pan_type"].text
        switch type.lowercased() {
        case "", "115": return "115 网盘"
        case "magnet": return "磁力"
        default: return type.uppercased()
        }
    }

    // MARK: Shared pool

    /// Whether it can be copied from a share. Otherwise the server adds it by its checksum.
    var isTransferable: Bool {
        if self["share_transfer_available"].isTrue || self["has_valid_share_channel"].isTrue { return true }
        if first("preferred_transfer_mode", "transfer_mode")?.lowercased() == "share" { return true }
        let status = first("share_channel_status") ?? self["share_channel"].first("status")
            ?? self["logical_season_share_channel"].first("status")
        return status?.lowercased() == "valid"
    }

    var sharedSeason: Int? {
        if let season = self["season_number"].int { return season }
        let title = first("title", "name") ?? ""
        guard let match = title.firstMatch(of: /(?i)(?:第\s*|\bS|Season\s*)(\d{1,3})(?:\s*季|\b)/) else { return nil }
        return Int(match.1)
    }

    /// The same resource with what identifies its files on the top level.
    var sharedSource: OSMJSONValue {
        var source = self
        for key in ["logical_group_id", "content_version_key", "best_asset_map"]
        where source[key] == .null && self["logical_group"][key] != .null {
            source[key] = self["logical_group"][key]
        }
        if case .string = source["best_asset_map"] {
            let map = source["best_asset_map"].parsed
            source["best_asset_map"] = map == .null ? .object([:]) : map
        }
        return source
    }

    /// Equal for the same files from different sources.
    var sharedVersionKey: String? {
        let source = sharedSource
        for key in ["logical_group_id", "content_version_key"] where !source[key].text.isEmpty {
            return "\(key):\(source[key].text.uppercased())"
        }
        if let hash = source.first("sha1", "file_sha1") { return "sha1:\(hash.uppercased())" }
        let episodes = source["best_asset_map"].object.compactMap { episode, asset in
            asset.first("sha1", "file_sha1").map { "\(episode):\($0.uppercased())" }
        }
        if !episodes.isEmpty { return "episodes:" + episodes.sorted().joined(separator: "|") }
        return source.first("source_id", "source_ref_id", "id", "hub_id").map { "source:\($0.uppercased())" }
    }
}
