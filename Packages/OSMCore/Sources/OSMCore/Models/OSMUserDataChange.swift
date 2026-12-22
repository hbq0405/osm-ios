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
