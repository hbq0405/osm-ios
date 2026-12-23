import Foundation

/// A single user-state action (played / favorite / remove from resume) targeting one item.
public struct OSMUserDataChange: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case played(Bool)
        case favorite(Bool)
        case hiddenFromResume
    }

    public let itemId: String
    public let action: Action

    public init(itemId: String, action: Action) {
        self.itemId = itemId
        self.action = action
    }
}

public extension OSMUserDataChange {
    /// Whether a list showing `items` has to ask the server again. Otherwise `applying` gives the same result.
    func needsReload(of items: [OSMMediaItem], sortBy: String, filter: OSMLibraryFilter) -> Bool {
        switch action {
        case .favorite:
            return filter.status == "IsFavorite"
        case .played:
            // The number of unwatched episodes of a series is not known here when one of them changes.
            return ["IsPlayed", "IsUnplayed"].contains(filter.status) || sortBy == "DatePlayed"
                || !items.contains { $0.id == itemId }
        case .hiddenFromResume:
            return sortBy == "DatePlayed"
        }
    }
}

public extension OSMMediaItem {
    /// Local result of a change. Played state cascades from a series or season to its children,
    /// matching the server.
    func applying(_ change: OSMUserDataChange) -> OSMMediaItem {
        let old = userData ?? OSMUserData()
        var copy = self
        switch change.action {
        case .played(let played):
            guard [id, seriesId, seasonId].contains(change.itemId) else { return self }
            copy.userData = OSMUserData(
                playCount: old.playCount,
                isFavorite: old.isFavorite,
                played: played,
                unplayedItemCount: old.unplayedItemCount.map { played ? 0 : (recursiveItemCount ?? $0) }
            )
        case .favorite(let isFavorite):
            guard id == change.itemId else { return self }
            copy.userData = OSMUserData(
                playbackPositionTicks: old.playbackPositionTicks,
                playCount: old.playCount,
                isFavorite: isFavorite,
                played: old.played,
                playedPercentage: old.playedPercentage,
                unplayedItemCount: old.unplayedItemCount
            )
        case .hiddenFromResume:
            guard id == change.itemId else { return self }
            copy.userData = OSMUserData(
                playCount: old.playCount,
                isFavorite: old.isFavorite,
                played: old.played,
                unplayedItemCount: old.unplayedItemCount
            )
        }
        return copy
    }

    /// The server only accepts state changes for physical library entries (`item-*`).
    var supportsPlayedState: Bool {
        id.hasPrefix("item-") && ["Movie", "Series", "Season", "Episode", "Video"].contains(type)
    }

    var supportsFavorite: Bool {
        supportsPlayedState || (id.hasPrefix("item-") && type == "Audio")
    }
}

/// The loaded part of a season. Grows in both directions.
public struct OSMEpisodePage: Sendable, Equatable {
    public static let size = 40
    /// The most the server hands out at once.
    static let maximumSize = 80

    public var items: [OSMMediaItem] = []
    /// Positions in the season. The server may leave out episodes in between, so these are not a count of `items`.
    public private(set) var start = 0
    public private(set) var end = 0
    public private(set) var total = 0

    public init() {}

    public init(_ page: OSMItemsPage<OSMMediaItem>) {
        items = page.items
        start = page.startIndex
        end = page.nextStartIndex ?? page.startIndex + page.items.count
        total = max(page.totalRecordCount, end)
    }

    public var hasEarlier: Bool { start > 0 }
    public var hasLater: Bool { end < total }

    public var firstUnwatched: OSMMediaItem? {
        items.first { $0.isPlayable && $0.userData?.played != true }
    }

    /// Adds a neighbouring page on the side it belongs to.
    public mutating func add(_ page: OSMEpisodePage) {
        let known = Set(items.map(\.id))
        let new = page.items.filter { !known.contains($0.id) }
        if page.start < start {
            items = new + items
            start = page.start
        } else {
            items += new
        }
        end = max(end, page.end)
        total = page.total
    }
}

public extension Array where Element: Identifiable {
    /// Silently refreshes a paginated list from a re-fetch of its already loaded range, keeping
    /// existing items in place so the scroll position stays valid:
    /// - known items are updated;
    /// - items the server dropped (e.g. no longer matching the filter) are removed;
    /// - items merely pushed past the re-fetched range are kept unless it reached the end of the list,
    ///   and new ones are left to pagination or an explicit reload.
    func refreshed(with latest: [Element], reachedEnd: Bool) -> [Element] {
        let latestById = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let lastKnown = lastIndex(where: { latestById[$0.id] != nil }) else { return latest }
        return enumerated().compactMap { index, item in
            latestById[item.id] ?? (!reachedEnd && index > lastKnown ? item : nil)
        }
    }
}

public enum OSMSeriesPlayback {
    /// Season to open by default. `PlaybackTarget` falls back to the very first episode when nothing is
    /// in progress, so an already watched target means "find the first unfinished season" instead.
    public static func defaultSeasonId(target: OSMMediaItem?, seasons: [OSMMediaItem]) -> String? {
        if let target, target.userData?.played != true,
           let seasonId = target.seasonId ?? target.parentId,
           seasons.contains(where: { $0.id == seasonId }) {
            return seasonId
        }
        let unfinished = seasons.first { $0.indexNumber != 0 && $0.userData?.played != true }
        return (unfinished ?? seasons.first)?.id
    }
}
