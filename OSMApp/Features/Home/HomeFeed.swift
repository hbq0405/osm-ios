import Observation
import OSMCore

/// Everything on the home page. Each section loads by itself: a slow or failing one never holds up the others,
/// and what is on screen stays until newer data has arrived.
@MainActor
@Observable
final class HomeFeed {
    struct Section {
        /// `nil` until loaded for the first time.
        fileprivate(set) var value: [OSMMediaItem]?
        fileprivate(set) var error: String?
        fileprivate var requestID = 0

        var items: [OSMMediaItem] { value ?? [] }
        /// Nothing to show, but not known to be empty: still loading, or the latest attempt failed.
        var isUnknown: Bool { items.isEmpty && (value == nil || error != nil) }
        fileprivate var needsLoad: Bool { isUnknown && (error != nil || requestID == 0) }
    }

    private(set) var recommendations = Section()
    private(set) var resume = Section()
    private(set) var libraries = Section()
    private(set) var latest: [String: Section] = [:]
    private var latestRunID = 0

    private static let maxParallelLatest = 3

    /// Recommendations, or what is being watched when there are none. `nil` while undecided.
    var heroItems: [OSMMediaItem]? {
        guard let items = recommendations.value, items.isEmpty else { return recommendations.value }
        if resume.value == nil && resume.error == nil { return nil }
        if resume.items.isEmpty && recommendations.error != nil { return nil }
        return Array(resume.items.prefix(5))
    }

    /// Libraries with a "latest" shelf, in the server's order.
    var latestLibraries: [OSMMediaItem] {
        libraries.items.prefix(6).filter {
            !["music", "boxsets", "photos"].contains($0.collectionType?.lowercased() ?? "")
        }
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
                let failed = latestLibraries.map(\.id).filter { latest[$0]?.needsLoad == true }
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
        guard runID == latestRunID, appState.sessionID == sessionID else { return }
        await loadLatest(latestLibraries.map(\.id), appState)
    }

    private func loadLatest(_ libraryIds: [String], _ appState: OSMAppState) async {
        let runID = latestRunID
        let sessionID = appState.sessionID
        var pending = libraryIds.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.maxParallelLatest {
                guard let id = pending.next() else { break }
                group.addTask { await self.loadLatest(id, appState) }
            }
            while await group.next() != nil {
                // A newer run, or another account, does not need the remaining ones.
                guard runID == latestRunID, appState.sessionID == sessionID, let id = pending.next() else { continue }
                group.addTask { await self.loadLatest(id, appState) }
            }
        }
    }

    func loadLatest(_ libraryId: String, _ appState: OSMAppState) async {
        await load(\.[latestIn: libraryId], appState) {
            try await $0.fetchLatestItems(parentId: libraryId, limit: 14)
        }
    }

    func apply(_ change: OSMUserDataChange) {
        if change.action == .hiddenFromResume {
            resume.value?.removeAll { $0.id == change.itemId }
        }
        resume.value = resume.value?.map { $0.applying(change) }
        for id in latest.keys {
            // Read first: reading `latest` inside the assignment to it is a fatal access conflict.
            let items = latest[id]?.value?.map { $0.applying(change) }
            latest[id]?.value = items
        }
    }

    private subscript(latestIn libraryId: String) -> Section {
        get { latest[libraryId] ?? Section() }
        set { latest[libraryId] = newValue }
    }

    private func load(
        _ section: ReferenceWritableKeyPath<HomeFeed, Section>,
        _ appState: OSMAppState,
        fetch: (OSMAPIClient) async throws -> [OSMMediaItem]
    ) async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        self[keyPath: section].requestID += 1
        self[keyPath: section].error = nil
        let requestID = self[keyPath: section].requestID

        var value: [OSMMediaItem]?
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
