import Foundation
import Observation
import OSMCore

/// Tells what has come into the library for the signed-in account while the app is in the foreground:
/// its subscriptions and the series it watches where that is switched on, and the resources it asked for here.
@MainActor
@Observable
final class OSMIngestMonitor {
    private(set) var notices: [OSMIngestNotice] = []
    private(set) var isEnabled = false

    /// Called when a resource that was asked for has come in.
    @ObservationIgnored var onIngested: ((OSMAcquireRun, [OSMIngestUpdate]) -> Void)?

    @ObservationIgnored private let store: OSMPlaybackPreferencesStore
    @ObservationIgnored private var api: OSMAPIClient?
    @ObservationIgnored private var scope = OSMPreferenceScope.global
    @ObservationIgnored private var state = OSMIngestState() {
        didSet { if isEnabled != state.isEnabled { isEnabled = state.isEnabled } }
    }
    @ObservationIgnored private var savingTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isInForeground = true
    @ObservationIgnored private var isChecking = false
    /// Something has changed on the server while it was being asked.
    @ObservationIgnored private var hasNews = false
    @ObservationIgnored private var lastCheck: Date?

    /// The server also announces changes that have nothing to do with this account.
    private static let shortestInterval: TimeInterval = 30

    init(store: OSMPlaybackPreferencesStore) {
        self.store = store
    }

    func start(api: OSMAPIClient, scope: OSMPreferenceScope) async {
        stop()
        self.api = api
        self.scope = scope
        await savingTask?.value
        let stored = await store.ingestState(scope: scope)
        guard self.api === api else { return }
        state = stored
        checkRepeatedly()
    }

    /// Nothing of the account may show up from here on.
    func stop() {
        task?.cancel()
        task = nil
        api = nil
        state = OSMIngestState()
        notices = []
        lastCheck = nil
    }

    func setEnabled(_ isEnabled: Bool) {
        state.isEnabled = isEnabled
        // Starts from now, not from when it was on the last time.
        state.cursor = nil
        if !isEnabled { notices = [] }
        save()
        checkRepeatedly()
    }

    func track(_ run: OSMAcquireRun) {
        guard api != nil else { return }
        state.runs.removeAll { $0.id == run.id }
        state.runs.append(run)
        save()
        checkRepeatedly(after: 5)
    }

    func setForeground(_ isInForeground: Bool) {
        guard isInForeground != self.isInForeground else { return }
        self.isInForeground = isInForeground
        checkRepeatedly()
    }

    /// Something in the library has changed.
    func libraryDidChange() {
        guard state.isEnabled || !state.runs.isEmpty else { return }
        if isChecking {
            hasNews = true
        } else {
            let elapsed = lastCheck.map { Date.now.timeIntervalSince($0) } ?? .infinity
            checkRepeatedly(after: max(0, Self.shortestInterval - elapsed))
        }
    }

    func dismiss(_ notice: OSMIngestNotice) {
        notices.removeAll { $0.id == notice.id }
    }

    // MARK: - Asking the Server

    private func checkRepeatedly(after delay: TimeInterval = 0) {
        task?.cancel()
        task = nil
        guard isInForeground, let api, state.isEnabled || !state.runs.isEmpty else { return }
        task = Task { [weak self] in
            var delay = delay
            while true {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let next = await self?.check(api), !Task.isCancelled else { return }
                delay = next
            }
        }
    }

    /// Returns when to look again, or `nil` when there is nothing left to look for.
    private func check(_ api: OSMAPIClient) async -> TimeInterval? {
        isChecking = true
        hasNews = false
        lastCheck = .now
        defer { if !Task.isCancelled { isChecking = false } }
        await checkRuns(api)
        guard !Task.isCancelled else { return nil }
        if state.isEnabled { await checkUpdates(api) }
        guard !Task.isCancelled else { return nil }

        if hasNews { return Self.shortestInterval }
        if state.runs.contains(where: { $0.started.timeIntervalSinceNow > -600 }) { return 15 }
        if !state.runs.isEmpty { return 60 }
        return state.isEnabled ? 300 : nil
    }

    private func checkRuns(_ api: OSMAPIClient) async {
        for run in state.runs {
            if run.isExpired() {
                state.runs.removeAll { $0.id == run.id }
                save()
                continue
            }
            // The rest would fail as well.
            guard let status = try? await api.fetchAcquireStatus(runId: run.id), !Task.isCancelled else { return }
            let new = state.unseen(status.ingested)
            if status.isFinished { state.runs.removeAll { $0.id == run.id } }
            guard status.isFinished || !new.isEmpty else { continue }
            save()
            notices += OSMIngestNotice.notices(for: new)
            if !status.ingested.isEmpty { onIngested?(run, status.ingested) }
            if status.isFinished, status.isFailed {
                let reason = status.error.isEmpty ? run.title : "\(run.title)：\(status.error)"
                notices.append(OSMIngestNotice(title: "资源获取失败", message: reason, isFailure: true))
            }
        }
    }

    private func checkUpdates(_ api: OSMAPIClient) async {
        var new: [OSMIngestUpdate] = []
        // The server returns 100 at a time. More than a few pages go on the next time.
        for _ in 0..<5 {
            do {
                let updates = try await api.fetchIngestUpdates(after: state.cursor)
                guard !Task.isCancelled else { return }
                new += state.unseen(updates.items)
                state.cursor = updates.cursor
                save()
                if !updates.hasMore { break }
            } catch OSMAPIError.httpError(statusCode: 400, _) where state.cursor != nil && !Task.isCancelled {
                // The cursor means nothing to this server any more, as after it was set up again: start from now.
                state.cursor = nil
                save()
            } catch {
                break
            }
        }
        guard !Task.isCancelled else { return }
        notices += OSMIngestNotice.notices(for: new)
    }

    private func save() {
        savingTask = Task { [store, scope, state, savingTask] in
            await savingTask?.value
            await store.setIngestState(state, scope: scope)
        }
    }
}
