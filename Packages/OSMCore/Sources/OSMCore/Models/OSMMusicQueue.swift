import Foundation

/// Which songs or music videos of a library make up a list, and in what order.
public struct OSMMusicTrackQuery: Sendable, Equatable {
    public var parentId: String
    public var tab: String
    public var key: String?
    public var albumKey: String?
    public var audioOnly: Bool
    public var tracksOnly: Bool
    public var sortBy: String
    public var sortOrder: String
    /// Keeps a random order the same from one page to the next.
    public var shuffleSeed: String?

    public init(
        parentId: String, tab: String, key: String? = nil, albumKey: String? = nil, audioOnly: Bool = false,
        tracksOnly: Bool = false, sortBy: String = "SortName", sortOrder: String = "Ascending", shuffleSeed: String? = nil
    ) {
        self.parentId = parentId
        self.tab = tab
        self.key = key
        self.albumKey = albumKey
        self.audioOnly = audioOnly
        self.tracksOnly = tracksOnly
        self.sortBy = sortBy
        self.sortOrder = sortOrder
        self.shuffleSeed = shuffleSeed
    }
}

/// What a list still has on the server after the items already loaded.
public struct OSMMusicListRest: Sendable, Equatable {
    /// The most the server returns at once.
    public static let pageSize = 200

    public let query: OSMMusicTrackQuery
    /// Counted as the server counts, including items that were left out here.
    public private(set) var nextStart: Int
    public private(set) var total: Int

    public init(query: OSMMusicTrackQuery, nextStart: Int, total: Int) {
        self.query = query
        self.nextStart = nextStart
        self.total = total
    }

    public var isEmpty: Bool { nextStart >= total }

    /// The list may have changed meanwhile. A page without anything ends it, whatever the total says.
    public mutating func received(_ count: Int, total: Int) {
        nextStart += count
        self.total = count == 0 ? nextStart : total
    }

    /// One of the items before `nextStart` has left the list, so all that follow have moved up.
    public mutating func removedLoadedItem() {
        nextStart = max(0, nextStart - 1)
        total = max(0, total - 1)
    }
}

/// The songs or music videos to play one after another: those loaded so far, and where the others come from.
public struct OSMMusicQueue: Sendable, Equatable {
    public private(set) var items: [OSMMediaItem] = []
    public private(set) var currentIndex = -1
    public private(set) var rest: OSMMusicListRest?
    /// Taken out by the user, so that a later page does not bring them back.
    private var removedIds: Set<String> = []

    public init() {}

    /// `list` may contain songs as well as music videos; only those of the same kind as `item` are played with it.
    public init(startingAt item: OSMMediaItem, in list: [OSMMediaItem], rest: OSMMusicListRest? = nil) {
        currentIndex = 0
        items = [item]
        guard list.contains(where: { $0.id == item.id }) else { return }
        items = []
        self.rest = rest
        append(list.filter { ($0.type == "Audio") == (item.type == "Audio") })
        currentIndex = items.firstIndex { $0.id == item.id } ?? 0
    }

    public var current: OSMMediaItem? { items.indices.contains(currentIndex) ? items[currentIndex] : nil }
    public var hasMore: Bool { rest?.isEmpty == false }
    /// Including what has not been loaded yet.
    public var totalCount: Int { items.count + (rest.map { max(0, $0.total - $0.nextStart) } ?? 0) }
    /// The next page is due well before the last loaded item starts.
    public var needsMore: Bool { hasMore && items.count - currentIndex <= 20 }

    private mutating func append(_ list: [OSMMediaItem]) {
        var known = Set(items.map(\.id)).union(removedIds)
        items += list.filter { known.insert($0.id).inserted }
    }

    public mutating func appendPage(_ page: OSMMusicTracksResponse) {
        rest?.received(page.items.count, total: page.totalRecordCount)
        let isAudio = items.first?.type == "Audio"
        append(page.items.filter { ($0.type == "Audio") == isAudio })
    }

    public mutating func select(_ index: Int) {
        if items.indices.contains(index) { currentIndex = index }
    }

    /// Returns whether that was the current item. The one after it becomes current then, or the one before the last.
    public mutating func remove(at index: Int) -> Bool {
        guard items.indices.contains(index) else { return false }
        removedIds.insert(items.remove(at: index).id)
        guard index <= currentIndex else { return false }
        if index < currentIndex {
            currentIndex -= 1
            return false
        }
        currentIndex = min(currentIndex, items.count - 1)
        return true
    }

    /// `target` as SwiftUI gives it: the position before which the items go, counted before they are taken out.
    public mutating func move(from offsets: IndexSet, to target: Int) {
        let currentId = current?.id
        let moved = offsets.map { items[$0] }
        let insertion = target - offsets.count(in: 0..<target)
        for index in offsets.reversed() { items.remove(at: index) }
        items.insert(contentsOf: moved, at: insertion)
        currentIndex = items.firstIndex { $0.id == currentId } ?? currentIndex
    }

    /// A song has been taken out of a playlist on the server. It stays in this queue, but the pages still to come have
    /// moved up by one.
    public mutating func playlistLostItem(_ itemId: String, playlist key: String) {
        guard rest?.query.tab == "playlists", rest?.query.key == key, items.contains(where: { $0.id == itemId }) else { return }
        rest?.removedLoadedItem()
    }

    public mutating func playlistWasDeleted(_ key: String) {
        if rest?.query.tab == "playlists", rest?.query.key == key { rest = nil }
    }
}

/// Which parts of a song are heard where in its music video.
public struct OSMMusicVideoSync: Sendable, Equatable, Decodable {
    public struct Segment: Sendable, Equatable {
        public let songStart: TimeInterval
        public let songEnd: TimeInterval
        public let videoStart: TimeInterval

        public init(songStart: TimeInterval, songEnd: TimeInterval, videoStart: TimeInterval) {
            self.songStart = songStart
            self.songEnd = songEnd
            self.videoStart = videoStart
        }
    }

    public let segments: [Segment]
    /// The server is still fetching the files to compare. Ask again.
    public let isPending: Bool

    enum CodingKeys: String, CodingKey {
        case segments = "Segments"
        case pending = "Pending"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isPending = try c.decodeIfPresent(String.self, forKey: .pending) != nil
        segments = try (c.decodeIfPresent([[Double]].self, forKey: .segments) ?? []).compactMap {
            $0.count >= 3 && $0[1] > $0[0] ? Segment(songStart: $0[0], songEnd: $0[1], videoStart: $0[2]) : nil
        }
    }
}

public extension OSMMusicVideoSync {
    /// What the song has to do to be where the video is.
    enum Step: Sendable, Equatable {
        /// Too far off to get there by playing.
        case jump
        /// Ahead: stand still until the video has caught up.
        case wait
        /// Behind: play faster.
        case catchUp
        case inStep
    }

    /// `lag` is how many seconds the song is behind. It has to be closer to start being heard than to stay so.
    static func step(lag: TimeInterval, isAudible: Bool) -> Step {
        if abs(lag) <= (isAudible ? 0.3 : 0.1) { return .inStep }
        if lag < -0.5 || lag > 2.5 { return .jump }
        return lag < 0 ? .wait : .catchUp
    }
}

public extension [OSMMusicVideoSync.Segment] {
    /// Where the song is at this point of the video, or `nil` in an intro, a dialogue or anything else it has no part in.
    func songPosition(at videoPosition: TimeInterval) -> TimeInterval? {
        first { videoPosition >= $0.videoStart && videoPosition - $0.videoStart < $0.songEnd - $0.songStart }
            .map { $0.songStart + videoPosition - $0.videoStart }
    }

    /// Like `songPosition`, but outside the song where it comes in next.
    func upcomingSongPosition(at videoPosition: TimeInterval) -> TimeInterval? {
        songPosition(at: videoPosition)
            ?? filter { $0.videoStart > videoPosition }.min { $0.videoStart < $1.videoStart }?.songStart
    }
}
