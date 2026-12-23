import Observation
import OSMCore

/// Everything on the home page. Each section loads by itself: a slow or failing one never holds up the others,
/// and what is on screen stays until newer data has arrived.
@MainActor
@Observable
final class HomeFeed {
    /// Something in a "latest" shelf.
    enum LatestItem: Identifiable {
        case media(OSMMediaItem)
        case album(OSMMusicGroup)
        case photo(OSMPhotoAsset)

        var id: String {
            switch self {
            case .media(let item): item.id
            case .album(let album): "album-\(album.id)"
            case .photo(let photo): "photo-\(photo.id)"
            }
        }
    }

    struct Section<Item> {
        /// `nil` until loaded for the first time.
        fileprivate(set) var value: [Item]?
        fileprivate(set) var error: String?
        fileprivate var requestID = 0

        var items: [Item] { value ?? [] }
        /// Nothing to show, but not known to be empty: still loading, or the latest attempt failed.
        var isUnknown: Bool { items.isEmpty && (value == nil || error != nil) }
        var isLoadingFirst: Bool { value == nil && error == nil }
        fileprivate var needsLoad: Bool { isUnknown && (error != nil || requestID == 0) }
    }

    private(set) var recommendations = Section<OSMMediaItem>()
    private(set) var resume = Section<OSMMediaItem>()
    private(set) var libraries = Section<OSMMediaItem>()
    /// Libraries that may have a "latest" shelf, in the server's order and with those inside groups.
    /// Which of them do is up to the server: it has nothing for a library that is switched off there.
    private(set) var latestLibraries: [OSMMediaItem] = []
    private(set) var latest: [String: Section<LatestItem>] = [:]
    private var latestRunID = 0

    private static let maxParallelLatest = 3
    private static let shelfSize = 14

    /// Recommendations, or what is being watched when there are none. `nil` while undecided.
    var heroItems: [OSMMediaItem]? {
        guard let items = recommendations.value, items.isEmpty else { return recommendations.value }
        if resume.value == nil && resume.error == nil { return nil }
        if resume.items.isEmpty && recommendations.error != nil { return nil }
        return Array(resume.items.prefix(5))
    }

    /// Set when there is nothing to show at all.
    var totalFailure: String? {
        guard recommendations.items.isEmpty, resume.items.isEmpty, libraries.items.isEmpty,
              recommendations.error != nil, resume.error != nil else { return nil }
        return libraries.error
    }

    func load(_ appState: OSMAppState) async {
        async let recommendations: Void = loadRecommendations(appState)
        async let resume: Void = loadResume(appState)
        async let libraries: Void = loadLibraries(appState)
        _ = await (recommendations, resume, libraries)
    }

    /// Only what has not been loaded yet or has failed with nothing to show.
    func loadMissing(_ appState: OSMAppState) async {
        await withTaskGroup(of: Void.self) { group in
            if recommendations.needsLoad { group.addTask { await self.loadRecommendations(appState) } }
            if resume.needsLoad { group.addTask { await self.loadResume(appState) } }
            if libraries.needsLoad {
                group.addTask { await self.loadLibraries(appState) }
            } else {
                let failed = latestLibraries.filter { latest[$0.id]?.needsLoad == true }
                group.addTask { await self.loadLatest(failed, appState) }
            }
        }
    }

    func loadRecommendations(_ appState: OSMAppState) async {
        await load(\.recommendations, appState) { try await $0.fetchPersonalRecommendations(limit: 6) }
    }

    func loadResume(_ appState: OSMAppState) async {
        await load(\.resume, appState) { try await $0.fetchResumeItems(limit: 16) }
    }

    /// Libraries, then the latest items of each, a few at a time.
    func loadLibraries(_ appState: OSMAppState) async {
        latestRunID += 1
        let runID = latestRunID
        let sessionID = appState.sessionID
        await load(\.libraries, appState) { try await $0.fetchLibraryViews() }
        guard runID == latestRunID, appState.sessionID == sessionID, let api = appState.api else { return }
        let found = await Self.expandingGroups(libraries.items, api)
        guard runID == latestRunID, appState.sessionID == sessionID else { return }
        latestLibraries = found
        await loadLatest(found, appState)
    }

    /// Replaces groups with their libraries.
    private static func expandingGroups(_ entries: [OSMMediaItem], _ api: OSMAPIClient) async -> [OSMMediaItem] {
        let members = await withTaskGroup(of: (String, [OSMMediaItem]?).self) { group -> [String: [OSMMediaItem]] in
            for entry in entries where entry.id.hasPrefix("library-group-") {
                group.addTask {
                    (entry.id, try? await api.fetchLibraryItems(
                        parentId: entry.id, sortBy: "SortName", sortOrder: "Ascending", limit: 100, recursive: false
                    ).items)
                }
            }
            var members: [String: [OSMMediaItem]] = [:]
            for await (id, found) in group { members[id] = found }
            return members
        }
        var known: Set<String> = []
        // The server also knows the latest items of a whole group.
        return entries.flatMap { members[$0.id] ?? [$0] }.filter { known.insert($0.id).inserted }
    }

    private func loadLatest(_ libraries: [OSMMediaItem], _ appState: OSMAppState) async {
        let runID = latestRunID
        let sessionID = appState.sessionID
        var pending = libraries.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.maxParallelLatest {
                guard let library = pending.next() else { break }
                group.addTask { await self.loadLatest(library, appState) }
            }
            while await group.next() != nil {
                // A newer run, or another account, does not need the remaining ones.
                guard runID == latestRunID, appState.sessionID == sessionID, let library = pending.next() else { continue }
                group.addTask { await self.loadLatest(library, appState) }
            }
        }
    }

    func loadLatest(_ library: OSMMediaItem, _ appState: OSMAppState) async {
        await load(\.[latestIn: library.id], appState) { api in
            switch library.collectionType?.lowercased() {
            case "photos":
                guard let id = OSMAPIClient.numericLibraryId(from: library.id) else { return [] }
                return try await api.fetchPhotos(libraryId: id, sort: "created_at", limit: Self.shelfSize, latestOnly: true)
                    .items.map(LatestItem.photo)
            case "music":
                // Songs only tell whether the library is switched on: a shelf of them would be one album over and over.
                guard try await !api.fetchLatestItems(parentId: library.id, limit: 1).isEmpty else { return [] }
                return try await api.fetchMusicGroups(
                    parentId: library.id, tab: "albums", sortBy: "DateCreated", sortOrder: "Descending", limit: Self.shelfSize
                ).items.map(LatestItem.album)
            default:
                return try await api.fetchLatestItems(parentId: library.id, limit: Self.shelfSize).map(LatestItem.media)
            }
        }
    }

    func apply(_ change: OSMUserDataChange) {
        if change.action == .hiddenFromResume {
            resume.value?.removeAll { $0.id == change.itemId }
        }
        resume.value = resume.value?.map { $0.applying(change) }
        for id in latest.keys {
            // Read first: reading `latest` inside the assignment to it is a fatal access conflict.
            let items = latest[id]?.value?.map { item in
                if case .media(let media) = item { LatestItem.media(media.applying(change)) } else { item }
            }
            latest[id]?.value = items
        }
    }

    private subscript(latestIn libraryId: String) -> Section<LatestItem> {
        get { latest[libraryId] ?? Section() }
        set { latest[libraryId] = newValue }
    }

    private func load<Item>(
        _ section: ReferenceWritableKeyPath<HomeFeed, Section<Item>>,
        _ appState: OSMAppState,
        fetch: (OSMAPIClient) async throws -> [Item]
    ) async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        self[keyPath: section].requestID += 1
        self[keyPath: section].error = nil
        let requestID = self[keyPath: section].requestID

        var value: [Item]?
        var failure: String?
        do {
            value = try await fetch(api)
        } catch {
            failure = error.localizedDescription
        }
        // Only the newest request of the current account counts.
        guard self[keyPath: section].requestID == requestID, appState.sessionID == sessionID else { return }
        if let value { self[keyPath: section].value = value }
        self[keyPath: section].error = failure
    }
}
