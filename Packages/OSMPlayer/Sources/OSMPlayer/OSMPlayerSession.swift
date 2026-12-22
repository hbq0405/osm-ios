import Foundation
import Observation
import OSMCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Unified `@MainActor @Observable` playback coordinator powered by **AetherEngine**
/// (VideoToolbox HW decode + native Dolby Vision/HDR + Dolby Atmos + Blu-ray ISO).
///
/// Manages:
/// - 115 302 User-Agent pinning via `OSMClientIdentity`
/// - OSM chapter skip regions (Intro / Commercial / Credits / Preview) with auto-skip & button modes
/// - `etkn-tv` per-season audio track ordinal locking
/// - Live subtitle translation + danmaku overlay coordination
/// - Server playback start / progress / stop reporting
/// - Continuous playback: previous / next episode, up-next countdown, and version switching in place
@MainActor
@Observable
public final class OSMPlayerSession {
    public private(set) var status: OSMPlaybackStatus = .idle
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var playbackRate: Float = 1.0
    public private(set) var diagnostics = OSMPlayerDiagnostics()

    public private(set) var item: OSMMediaItem?
    public private(set) var sources: [OSMMediaSource] = []
    public private(set) var activeSource: OSMMediaSource?
    public private(set) var playSessionId: String = ""

    public private(set) var audioTracks: [OSMPlayerTrack] = []
    public private(set) var activeAudioTrackId: Int?
    public private(set) var subtitleTracks: [OSMPlayerTrack] = []
    public private(set) var activeSubtitleTrackId: Int?
    public private(set) var subtitleCues: [OSMRenderedSubtitleCue] = []
    /// Set while an ASS subtitle track is running.
    public private(set) var assScript: OSMASSScript?
    public private(set) var videoPresentationSize: CGSize = .zero

    public private(set) var subtitleTranslationPlan: OSMSubtitleTranslationPlan?
    public private(set) var isSubtitleTranslationAvailable: Bool = false
    public private(set) var isSubtitleTranslationActive: Bool = false
    public private(set) var subtitleTranslationLabel: String?
    public private(set) var subtitleTranslationNotice: String?
    public private(set) var subtitleTranslationCueCount: Int = 0
    public private(set) var subtitleTranslationComplete: Bool = false
    public private(set) var translatedSubtitleCues: [OSMRenderedSubtitleCue] = []

    public var displayedSubtitleCues: [OSMRenderedSubtitleCue] {
        isSubtitleTranslationActive ? translatedSubtitleCues : subtitleCues
    }

    /// The script to draw the subtitles with, or `nil` when they are to be shown as plain text.
    public var originalSubtitleStyle: OSMASSScript? {
        usesOriginalSubtitleStyle && !isSubtitleTranslationActive ? assScript : nil
    }

    public private(set) var chapterLayout = OSMChapterLayout(intro: nil, commercials: [], tail: nil)
    public private(set) var activeSkipRegion: OSMSkipRegion?
    public private(set) var skipToastMessage: String?

    public private(set) var nextEpisode: OSMNextEpisodeState = .none
    public private(set) var previousEpisode: OSMMediaItem?
    /// Seconds until the next episode starts, while its countdown is offered.
    public private(set) var upNextSeconds: Int?
    public private(set) var previewThumbnails: OSMPreviewThumbnails?
    /// Keeps the countdown from moving on under the user's finger.
    public private(set) var isScrubbing = false
    /// The video is being rebuilt after the engine released it in the background. Playback counts as paused meanwhile.
    public private(set) var isRestoring = false
    /// What the play button was last set to during that rebuild.
    public private(set) var playsAfterRestore = false

    public private(set) var airPlayPicture: OSMAirPlayPicture = .followsSound
    public let danmaku = OSMDanmaku()
    public private(set) var skipMode: OSMSkipMode = .showButton
    public private(set) var subtitleScale: Double = 1.0
    public private(set) var usesOriginalSubtitleStyle = true
    public var subtitleOffsetSeconds: TimeInterval = 0
    /// Called after a `Stopped` report has been delivered, i.e. once the server knows the final position.
    public var onStopReported: (@MainActor () -> Void)?
    /// Called when an item has ended and no other one follows by itself.
    public var onFinished: (@MainActor () -> Void)?

    public let aetherBackend: AetherPlayerBackend?

    private struct ActiveReportContext: Sendable {
        let loadID: UInt64
        let itemId: String
        let mediaSourceId: String
        let playSessionId: String
        let api: any OSMPlaybackSessionAPI
        var hasReportedStart: Bool
    }

    /// Everything needed to open another item, version or retry without going back to the presenting view.
    private struct Environment {
        let api: any OSMPlaybackSessionAPI
        let prefs: OSMPlaybackPreferencesStore
        let scope: OSMPreferenceScope
    }

    private struct PreparedPlayback {
        let itemId: String
        let info: OSMPlaybackInfoResponse
    }

    private static let prewarmLead: TimeInterval = 120
    private static let restorePatience: TimeInterval = 20
    /// How long before its end an episode gives way to the next one while that has to replace it in place.
    private static let inPlaceLead: TimeInterval = 1

    private let backend: (any OSMPlayerBackendProtocol)?
    private let subtitleTranslation = OSMSubtitleTranslationController()
    private var environment: Environment?
    private var openTask: Task<Void, Never>?
    private var requestedSourceId: String?
    /// Latest position per item played in this session: the server may not have committed it yet when the
    /// user comes back to that episode.
    private var positions: [String: TimeInterval] = [:]
    private var backendStatus: OSMPlaybackStatus = .idle
    private var backendLoadGeneration: UInt64 = 0
    private var seekTarget: TimeInterval?
    private var nextLookup: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var trackChangesAfterRestore: [() -> Void] = []
    private var seekGeneration: UInt64 = 0
    private var externalSubtitleStreams: [OSMMediaStream] = []
    private var upNext = OSMUpNextCountdown()
    private var prepared: PreparedPlayback?
    private var hasPreparedNext = false
    private var seasonEpisodes: [OSMMediaItem] = []
    private var reportTask: Task<Void, Never>?
    private var pendingReports = 0
    private var activeReportContext: ActiveReportContext?
    private var loadGeneration: UInt64 = 0
    private var lastProgressReportDate: Date = .distantPast
    private var autoSkippedKeys: Set<String> = []

    public init() {
        let aether = try? AetherPlayerBackend()
        self.aetherBackend = aether
        self.backend = aether
        wireCallbacks()
    }

    public init(backend: (any OSMPlayerBackendProtocol)?) {
        self.aetherBackend = backend as? AetherPlayerBackend
        self.backend = backend
        wireCallbacks()
    }

    private func syncSubtitleTranslationState() {
        subtitleTranslationPlan = subtitleTranslation.plan
        isSubtitleTranslationAvailable = subtitleTranslation.isAvailable
        isSubtitleTranslationActive = subtitleTranslation.isActive
        subtitleTranslationLabel = subtitleTranslation.label
        subtitleTranslationNotice = subtitleTranslation.statusNotice
        subtitleTranslationCueCount = subtitleTranslation.cueCount
        subtitleTranslationComplete = subtitleTranslation.isComplete
        translatedSubtitleCues = subtitleTranslation.renderedCues
    }

    private func wireCallbacks() {
        subtitleTranslation.onStateChange = { [weak self] in
            self?.syncSubtitleTranslationState()
        }

        backend?.onStatusChange = { [weak self] newStatus in
            self?.handleStatusUpdate(newStatus)
        }
        backend?.onTimeChange = { [weak self] time, dur in
            self?.handleTimeUpdate(time: time, duration: dur)
        }
        backend?.onDiagnosticsChange = { [weak self] diag in
            self?.diagnostics = diag
        }
        backend?.onTracksChange = { [weak self] audios, activeA, subs, activeS in
            guard let self else { return }
            self.audioTracks = audios
            self.activeAudioTrackId = activeA
            self.subtitleTracks = subs
            if self.isSubtitleTranslationActive {
                if activeS != nil {
                    self.backend?.selectSubtitleTrack(id: nil)
                }
                self.activeSubtitleTrackId = nil
            } else {
                self.activeSubtitleTrackId = activeS
            }
        }
        backend?.onSubtitleCuesChange = { [weak self] cues in
            self?.subtitleCues = cues
        }
        backend?.onASSScriptChange = { [weak self] script in
            self?.assScript = script
        }
        backend?.onVideoSizeChange = { [weak self] size in
            guard let self, size.width > 0, size.height > 0 else { return }
            self.videoPresentationSize = size
        }
        backend?.onAirPlayPictureChange = { [weak self] picture in
            self?.airPlayPicture = picture
        }
    }

    // MARK: - Load & Lifecycle

    public func start(
        item: OSMMediaItem,
        api: any OSMPlaybackSessionAPI,
        prefs: OSMPlaybackPreferencesStore,
        preferenceScope: OSMPreferenceScope = .global,
        preferredSourceId: String? = nil,
        startFromBeginning: Bool = false
    ) {
        environment = Environment(api: api, prefs: prefs, scope: preferenceScope)
        Task { await danmaku.prepare(api: api, prefs: prefs, scope: preferenceScope) }
        launch(item, sourceId: preferredSourceId, startPosition: startFromBeginning ? 0 : nil)
    }

    /// Opens the current item again after a failure, where it stopped.
    public func retry() {
        guard let item else { return }
        launch(item, sourceId: requestedSourceId, startPosition: activeReportContext == nil ? positions[item.id] : currentTime)
    }

    public func replay() {
        guard let item else { return }
        launch(item, sourceId: requestedSourceId, startPosition: 0)
    }

    /// Continues in another version of the same item from the current position.
    public func switchSource(to sourceId: String) {
        guard let item, sourceId != activeSource?.id || activeReportContext == nil else { return }
        launch(item, sourceId: sourceId, startPosition: activeReportContext == nil ? positions[item.id] : currentTime)
    }

    /// Replaces the current item in place. Leaving an episode during its credits counts as having finished it.
    public func play(_ episode: OSMMediaItem) {
        let finished = upNextSeconds != nil || chapterLayout.tail.map { currentTime >= $0.start } == true
        stopAndReportNonBlocking(completed: finished, forNextItem: true)
        launch(episode, sourceId: nil, startPosition: nil)
    }

    private func launch(_ item: OSMMediaItem, sourceId: String?, startPosition: TimeInterval?) {
        openTask?.cancel()
        // Consume any prior session synchronously and fire its Stopped report without blocking the new open.
        stopAndReportNonBlocking(forNextItem: true)
        status = .loading
        openTask = Task {
            let endBackgroundTime = beginBackgroundTime()
            defer { endBackgroundTime() }
            await open(item: item, preferredSourceId: sourceId, startPosition: startPosition)
        }
    }

    private func open(item: OSMMediaItem, preferredSourceId: String?, startPosition: TimeInterval?) async {
        guard let environment, !Task.isCancelled else { return }
        let api = environment.api
        let prefs = environment.prefs
        let preferenceScope = environment.scope

        loadGeneration &+= 1
        let gen = loadGeneration

        var startPos = startPosition ?? positions[item.id] ?? item.resumePositionSeconds
        positions[item.id] = startPos
        let isSameItem = self.item?.id == item.id
        self.item = item
        self.requestedSourceId = preferredSourceId
        self.sources = []
        self.activeSource = nil
        self.playSessionId = ""
        self.currentTime = startPos
        self.duration = item.durationSeconds
        self.status = .loading
        self.diagnostics = OSMPlayerDiagnostics()
        self.autoSkippedKeys = []
        danmaku.end()
        self.subtitleCues = []
        self.subtitleOffsetSeconds = 0
        self.activeSkipRegion = nil
        self.chapterLayout = OSMChapterLayout()
        self.subtitleTranslation.reset()
        self.previewThumbnails = nil
        self.upNext = OSMUpNextCountdown()
        self.hasPreparedNext = false
        let prepared = self.prepared
        self.prepared = nil

        guard let backend else {
            self.status = .failed("播放器硬解引擎初始化失败")
            return
        }

        let resolvedSkipMode = await prefs.skipMode(scope: preferenceScope)
        guard self.loadGeneration == gen, !Task.isCancelled else { return }
        self.skipMode = resolvedSkipMode
        self.playbackRate = await prefs.playbackRate(scope: preferenceScope)
        self.subtitleScale = await prefs.subtitleScale(scope: preferenceScope)
        self.usesOriginalSubtitleStyle = await prefs.usesOriginalSubtitleStyle(scope: preferenceScope)
        let subtitleChoice = await prefs.subtitleChoice(titleId: item.seriesId ?? item.id, scope: preferenceScope)
        guard self.loadGeneration == gen, !Task.isCancelled else { return }
        if !isSameItem || nextEpisode.episode == nil {
            lookUpNeighbors(of: item)
        }

        do {
            let playbackInfo: OSMPlaybackInfoResponse
            if let prepared, prepared.itemId == item.id {
                playbackInfo = prepared.info
            } else {
                playbackInfo = try await api.fetchPlaybackInfo(itemId: item.id)
            }
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            guard let source = playbackInfo.mediaSources.first(where: { $0.id == preferredSourceId })
                    ?? playbackInfo.mediaSources.first else {
                self.failToOpen("没有可播放版本")
                return
            }
            // Known before anything can fail, so that another version can still be picked then.
            self.sources = playbackInfo.mediaSources
            self.activeSource = source
            let approxDuration = Double(source.runTimeTicks ?? item.runTimeTicks ?? 0) / 10_000_000.0
            // Another version may be shorter than the position carried over.
            if approxDuration > 1 { startPos = min(startPos, approxDuration - 1) }

            let endpoint = try await api.currentEndpoint()
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            let token = await api.accessToken
            let userId = await api.userId
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            let (streamURL, headers) = try Self.stream(
                for: source, endpoint: endpoint, token: token, userId: userId, identity: api.identity
            )

            // Resolve per-season audio ordinal lock (`etkn-tv` contract), partitioned by account scope.
            let audioPick = await prefs.resolveAudioStreamIndex(
                source: source,
                seriesId: item.seriesId,
                seasonNumber: item.parentIndexNumber,
                scope: preferenceScope
            )
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            // Collect external sidecar subtitles from OSM MediaStreams
            var externalSubs: [OSMExternalSubtitleRequest] = []
            var externalStreams: [OSMMediaStream] = []
            for stream in source.subtitleStreams where stream.isExternal {
                guard let raw = stream.deliveryUrl,
                      let subURL = try? OSMPlaybackAddressResolver.resolveSubtitleURL(
                        rawPath: raw,
                        serverBaseURL: endpoint,
                        token: token
                      ) else { continue }
                externalSubs.append(OSMExternalSubtitleRequest(url: subURL, title: stream.formattedLabel, language: stream.language))
                externalStreams.append(stream)
            }
            self.externalSubtitleStreams = externalStreams

            let translationPlan = source.subtitleTranslation
            let subtitle = source.initialSubtitle(choice: subtitleChoice)
            let autoEnableTranslation = subtitle == .translation
            var initialSubtitleTrackId: Int?
            if case .stream(let index) = subtitle {
                // The engine numbers external subtitles by their order in the load request.
                if let ordinal = externalStreams.firstIndex(where: { $0.index == index }) {
                    initialSubtitleTrackId = AetherPlayerBackend.externalSubtitleTrackIDBase + ordinal
                } else if !source.subtitleStreams.contains(where: { $0.index == index && $0.isExternal }) {
                    initialSubtitleTrackId = index
                }
            }
            if autoEnableTranslation, let savedOffsetMs = translationPlan?.subtitleOffsetMs {
                self.subtitleOffsetSeconds = Double(savedOffsetMs) / 1000.0
            }

            self.playSessionId = playbackInfo.playSessionId
            if let v = source.videoStream, let w = v.width, let h = v.height, w > 0, h > 0 {
                self.videoPresentationSize = CGSize(width: CGFloat(w), height: CGFloat(h))
            } else {
                self.videoPresentationSize = .zero
            }

            let request = OSMPlaybackLoadRequest(
                url: streamURL,
                httpHeaders: headers,
                userAgent: api.identity.userAgent,
                startPosition: startPos,
                rate: playbackRate,
                initialAudioStreamIndex: audioPick.streamIndex,
                initialSubtitleTrackId: initialSubtitleTrackId,
                suppressNativeSubtitles: autoEnableTranslation || subtitle == .off,
                blurayPlaylist: source.blurayPlaylist,
                externalSubtitles: externalSubs
            )

            let chapters = source.chapters ?? item.chapters ?? []
            self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: approxDuration)
            self.duration = approxDuration

            // Attach live subtitle translation when using a concrete OSMAPIClient
            if let concreteAPI = api as? OSMAPIClient {
                self.subtitleTranslation.attach(
                    api: concreteAPI,
                    itemId: item.id,
                    mediaSourceId: source.id,
                    playSessionId: playbackInfo.playSessionId,
                    plan: translationPlan,
                    autoEnable: autoEnableTranslation,
                    initialPositionSeconds: startPos,
                    initialOffsetSeconds: self.subtitleOffsetSeconds
                )
            }

            danmaku.begin(itemId: item.id, playSessionId: playbackInfo.playSessionId)

            backendLoadGeneration = gen
            try await backend.load(request)

            // Verify this load has not been superseded or stopped while backend was preparing.
            guard self.loadGeneration == gen, !Task.isCancelled else {
                // A newer load already owns the backend: stopping here would kill it.
                if backendLoadGeneration == gen { backend.stop() }
                return
            }

            let context = ActiveReportContext(
                loadID: gen,
                itemId: item.id,
                mediaSourceId: source.id,
                playSessionId: playbackInfo.playSessionId,
                api: api,
                hasReportedStart: true
            )
            self.activeReportContext = context
            self.currentTime = startPos
            // The speed may have been changed while loading.
            if playbackRate != request.rate { backend.setRate(playbackRate) }
            reportStart(context: context, positionSeconds: startPos)
            // Whatever the backend reported while loading was held back.
            if backendStatus != .idle { handleStatusUpdate(backendStatus) }

            let previews = try? await api.fetchPreviewThumbnails(itemId: item.id, mediaSourceId: source.id)
            guard self.loadGeneration == gen else { return }
            self.previewThumbnails = previews ?? nil
        } catch is CancellationError {
            // Navigation or retry superseded this load; do not surface as failure.
        } catch {
            guard self.loadGeneration == gen, !Task.isCancelled else { return }
            failToOpen(error.localizedDescription)
        }
    }

    private func failToOpen(_ message: String) {
        // The previous item may still be running, see `replacesItemInPlace`.
        backend?.stop()
        status = .failed(message)
    }

    /// Keeps the app from being suspended while it prepares playback in the background, until the result is called.
    private func beginBackgroundTime() -> () -> Void {
        #if canImport(UIKit)
        var identifier = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor @Sendable () -> Void = {
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
        identifier = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        return end
        #else
        return {}
        #endif
    }

    /// The next episode must be prewarmed with exactly the URL and headers it is loaded with later.
    private static func stream(
        for source: OSMMediaSource,
        endpoint: String,
        token: String,
        userId: String,
        identity: OSMClientIdentity
    ) throws -> (url: URL, headers: [String: String]) {
        let url = try OSMPlaybackAddressResolver.resolveStreamURL(
            source: source,
            serverBaseURL: endpoint,
            token: token,
            userId: userId
        )
        // Origin-isolated headers: external ISO targets receive only non-sensitive User-Agent.
        let headers = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: url,
            serverBaseURL: endpoint,
            identity: identity,
            token: token
        )
        return (url, headers)
    }

    // MARK: - Continuous Playback

    private func lookUpNeighbors(of item: OSMMediaItem) {
        previousEpisode = nil
        nextEpisode = .none
        guard item.type == "Episode" else { return }
        nextEpisode = .loading
        nextLookup = Task { await lookUpNext(of: item) }
        Task { await lookUpPrevious(of: item) }
    }

    private func lookUpNext(of item: OSMMediaItem) async {
        guard let api = environment?.api, self.item?.id == item.id else { return }
        nextEpisode = .loading
        let result: OSMNextEpisodeState
        do {
            result = try await api.fetchNextEpisode(itemId: item.id).map { .available($0) } ?? .none
        } catch {
            result = .failed
        }
        guard self.item?.id == item.id else { return }
        nextEpisode = result
    }

    private func lookUpPrevious(of item: OSMMediaItem) async {
        guard let api = environment?.api, let seriesId = item.seriesId,
              let seasonId = item.seasonId ?? item.parentId else { return }
        if !seasonEpisodes.contains(where: { $0.id == item.id }) {
            guard let page = try? await api.fetchEpisodes(seriesId: seriesId, seasonId: seasonId, startIndex: 0, limit: 100),
                  self.item?.id == item.id else { return }
            seasonEpisodes = page.items
        }
        guard let index = seasonEpisodes.firstIndex(where: { $0.id == item.id }) else { return }
        if let previous = seasonEpisodes[..<index].last(where: \.isPlayable) {
            previousEpisode = previous
            return
        }
        // First episode of a season: the last one of the season before, leaving specials alone.
        guard let number = item.parentIndexNumber, number > 1,
              let seasons = try? await api.fetchSeasons(seriesId: seriesId),
              let season = seasons.last(where: { (1..<number).contains($0.indexNumber ?? 0) }),
              let page = try? await api.fetchEpisodes(seriesId: seriesId, seasonId: season.id, startIndex: 0, limit: 100),
              self.item?.id == item.id else { return }
        previousEpisode = page.items.last(where: \.isPlayable)
    }

    public func cancelUpNext() {
        upNext.cancel()
        upNextSeconds = nil
    }

    /// Looks the next episode up again after a failure and plays it.
    public func retryNextEpisode() {
        upNext = OSMUpNextCountdown()
        let gen = loadGeneration
        Task { await advance(generation: gen) }
    }

    /// Ends the current item as watched, then moves on unless the user cancelled that.
    private func finish() {
        let continues = !upNext.isCancelled && nextEpisode != .none
        stopAndReportNonBlocking(completed: true, forNextItem: continues)
        status = .ended
        guard continues else {
            onFinished?()
            return
        }
        let gen = loadGeneration
        Task { await advance(generation: gen) }
    }

    private func advance(generation gen: UInt64) async {
        guard let item, loadGeneration == gen else { return }
        if nextEpisode == .loading { await nextLookup?.value }
        if nextEpisode == .failed { await lookUpNext(of: item) }
        guard loadGeneration == gen else { return }
        guard let episode = nextEpisode.episode else {
            backend?.stop()
            onFinished?()
            return
        }
        launch(episode, sourceId: nil, startPosition: nil)
    }

    private func updateUpNext() {
        guard status.isPlaying else { return }
        if !hasPreparedNext, nextEpisode != .loading, duration > 0, currentTime >= (chapterLayout.tail?.start ?? duration) - Self.prewarmLead {
            hasPreparedNext = true
            Task { await prepareNext() }
        }
        guard !isScrubbing else { return }
        guard nextEpisode.episode != nil else {
            if upNextSeconds != nil { upNextSeconds = nil }
            return
        }
        switch upNext.update(position: currentTime, duration: duration, tail: chapterLayout.tail, skipMode: skipMode) {
        case .hidden:
            if upNextSeconds != nil { upNextSeconds = nil }
        case .counting(let remaining) where remaining < Self.inPlaceLead && backend?.replacesItemInPlace == true:
            finish()
        case .counting(let remaining):
            let seconds = Int((remaining / Double(max(0.5, playbackRate))).rounded(.up))
            if upNextSeconds != seconds { upNextSeconds = seconds }
        case .advance:
            finish()
        }
    }

    /// Resolves the next episode's stream ahead of time and warms its first bytes.
    private func prepareNext() async {
        guard let api = environment?.api, let item, let backend else { return }
        if nextEpisode == .failed { await lookUpNext(of: item) }
        guard let episode = nextEpisode.episode,
              let info = try? await api.fetchPlaybackInfo(itemId: episode.id),
              let source = info.mediaSources.first,
              let endpoint = try? await api.currentEndpoint() else { return }
        let token = await api.accessToken
        let userId = await api.userId
        guard self.item?.id == item.id, activeReportContext != nil else { return }
        prepared = PreparedPlayback(itemId: episode.id, info: info)
        guard !source.isISO,
              let stream = try? Self.stream(for: source, endpoint: endpoint, token: token, userId: userId, identity: api.identity) else { return }
        await backend.prewarm(url: stream.url, httpHeaders: stream.headers)
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        if isRestoring {
            playsAfterRestore.toggle()
        } else if backend?.needsRestore == true {
            restoreAfterBackground(thenPlay: true)
        } else {
            backend?.togglePlayPause()
        }
    }

    public func play() {
        guard isRestoring || backend?.needsRestore == true else {
            backend?.play()
            return
        }
        // From the lock screen, say: the sound is wanted now, the picture can wait.
        if AetherPlayerBackend.isAppInBackground { backend?.restoresInBackground = true }
        playsAfterRestore = true
        restoreAfterBackground(thenPlay: true)
    }

    public func pause() {
        if isRestoring { playsAfterRestore = false } else { backend?.pause() }
    }

    /// Brings back a video the engine released while the app was in the background: paused where it was, or playing if
    /// the user asks for that before it is ready. Does nothing when nothing was released.
    public func restoreAfterBackground(thenPlay: Bool = false) {
        guard activeReportContext != nil, !isRestoring, let backend, backend.needsRestore else { return }
        isRestoring = true
        playsAfterRestore = thenPlay
        trackChangesAfterRestore = []
        let gen = loadGeneration
        restoreTask = Task {
            let endBackgroundTime = beginBackgroundTime()
            defer { endBackgroundTime() }
            do {
                // Again if the user leaves during the seek for long enough to have the video released once more.
                repeat {
                    // The engine keeps reconnecting for minutes. Offer a retry long before that; if the video does come
                    // back after all, its status replaces the failure. Time spent outside the app does not count.
                    let patience = Task {
                        var waited: TimeInterval = 0
                        while waited < Self.restorePatience {
                            try await Task.sleep(for: .seconds(1))
                            waited = AetherPlayerBackend.isAppActive ? waited + 1 : 0
                        }
                        if loadGeneration == gen { status = .failed("服务器没有响应") }
                    }
                    defer { patience.cancel() }
                    try await backend.restoreAfterBackground()
                    patience.cancel()
                    guard loadGeneration == gen else { return }
                    // First of all: changing the audio track rebuilds the video again, from where it is by then.
                    while !backend.needsRestore, let target = seekTarget {
                        await backend.seek(to: target)
                        guard loadGeneration == gen else { return }
                        if seekTarget == target, !backend.needsRestore { seekTarget = nil }
                    }
                } while backend.needsRestore
                isRestoring = false
                for change in trackChangesAfterRestore { change() }
                // The speed belongs to the loaded item, see `load`.
                if playbackRate != 1 { backend.setRate(playbackRate) }
                if playsAfterRestore { backend.play() }
            } catch {
                guard loadGeneration == gen else { return }
                isRestoring = false
                seekTarget = nil
                status = .failed(error.localizedDescription)
            }
        }
    }

    public func seek(to seconds: TimeInterval) async {
        guard activeReportContext != nil else { return }
        // Parking exactly on the last frame would neither play on nor count as ended.
        let clamped = max(0, min(seconds, duration > 1 ? duration - 1 : seconds))
        seekGeneration &+= 1
        let generation = seekGeneration
        seekTarget = clamped
        currentTime = clamped
        upNext.didSeek()
        upNextSeconds = nil
        subtitleTranslation.notifySeek(to: clamped)
        // Carried out once the video is back.
        restoreAfterBackground()
        guard !isRestoring else { return }
        await backend?.seek(to: clamped)
        if seekGeneration == generation { seekTarget = nil }
    }

    /// Whether the current item has finished loading and accepts seeks.
    public var canSeek: Bool { activeReportContext != nil }

    public func beginScrubbing() {
        isScrubbing = true
    }

    /// Ends a drag at its target; `nil` discards it.
    public func endScrubbing(at target: TimeInterval?) {
        isScrubbing = false
        guard activeReportContext != nil, backendStatus == .ended else {
            if let target { Task { await seek(to: target) } }
            return
        }
        // Playback ran out during the drag. The engine cannot seek any more, only load again.
        guard let item, let target, target < duration - 1 else {
            finish()
            return
        }
        currentTime = target
        launch(item, sourceId: requestedSourceId, startPosition: target)
    }

    public func seekRelative(_ delta: TimeInterval) async {
        await seek(to: currentTime + delta)
    }

    public func setRate(_ rate: Float) {
        playbackRate = rate
        backend?.setRate(rate)
        if let environment {
            Task { await environment.prefs.setPlaybackRate(rate, scope: environment.scope) }
        }
    }

    /// Temporary 2x speed while the finger is held down; the chosen speed is kept.
    public func setSpeedBoost(_ active: Bool) {
        backend?.setRate(active ? 2 : playbackRate)
    }

    public func previewStill(at seconds: TimeInterval) async -> CGImage? {
        await aetherBackend?.scrubStill(at: seconds)
    }

    public func endPreview() {
        Task { await aetherBackend?.releaseScrubStills() }
    }

    /// The engine knows no tracks while it rebuilds the video.
    private func changeTrack(_ change: @escaping () -> Void) {
        if isRestoring { trackChangesAfterRestore.append(change) } else { change() }
    }

    public func selectAudioTrack(id: Int) {
        changeTrack { [backend] in backend?.selectAudioTrack(id: id) }
        // Save per-season audio ordinal lock (`etkn-tv` behavior), partitioned by account scope
        if let item, let seriesId = item.seriesId, let season = item.parentIndexNumber,
           let ordinal = audioTracks.firstIndex(where: { $0.id == id }),
           let environment {
            Task {
                await environment.prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season, scope: environment.scope)
            }
        }
    }

    public func enableSubtitleTranslation() {
        guard subtitleTranslation.isAvailable else { return }
        changeTrack { [backend] in backend?.selectSubtitleTrack(id: nil) }
        activeSubtitleTrackId = nil
        rememberSubtitle(.translation)
        subtitleTranslation.setEnabled(true)
        subtitleTranslation.updatePlaybackPosition(currentTime: currentTime, offsetSeconds: subtitleOffsetSeconds)
    }

    public func selectSubtitleTrack(id: Int?) {
        subtitleTranslation.setEnabled(false)
        changeTrack { [backend] in backend?.selectSubtitleTrack(id: id) }
        guard let id, id >= 0 else {
            rememberSubtitle(.off)
            return
        }
        let ordinal = id - AetherPlayerBackend.externalSubtitleTrackIDBase
        let stream = externalSubtitleStreams.indices.contains(ordinal)
            ? externalSubtitleStreams[ordinal]
            : activeSource?.subtitleStreams.first { !$0.isExternal && $0.index == id }
        if let stream {
            rememberSubtitle(.track(language: stream.language, label: stream.formattedLabel))
        }
    }

    private func rememberSubtitle(_ choice: OSMSubtitleChoice) {
        guard let item, let environment else { return }
        Task {
            await environment.prefs.setSubtitleChoice(choice, titleId: item.seriesId ?? item.id, scope: environment.scope)
        }
    }

    public func adjustSubtitleOffset(deltaSeconds: TimeInterval) {
        subtitleOffsetSeconds += deltaSeconds
        subtitleTranslation.notifyOffsetChanged(subtitleOffsetSeconds)
    }

    public func setSubtitleScale(_ scale: Double) {
        subtitleScale = max(0.6, min(1.8, scale))
        if let environment {
            let scale = subtitleScale
            Task { await environment.prefs.setSubtitleScale(scale, scope: environment.scope) }
        }
    }

    public func setUsesOriginalSubtitleStyle(_ usesOriginal: Bool) {
        usesOriginalSubtitleStyle = usesOriginal
        if let environment {
            Task { await environment.prefs.setUsesOriginalSubtitleStyle(usesOriginal, scope: environment.scope) }
        }
    }

    public func skipActiveSegment() async {
        guard let region = activeSkipRegion else { return }
        if region.end >= duration {
            finish()
            return
        }
        await seek(to: region.end)
        skipToastMessage = region.noticeLabel
        activeSkipRegion = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            await MainActor.run {
                if self?.skipToastMessage == region.noticeLabel {
                    self?.skipToastMessage = nil
                }
            }
        }
    }

    /// Ends the session for good, e.g. when the player is dismissed.
    public func stop() {
        openTask?.cancel()
        openTask = nil
        stopAndReportNonBlocking()
    }

    /// Returns once every report so far has been delivered.
    public func reportsDelivered() async {
        await reportTask?.value
    }

    /// Synchronously consumes the active playback session and sends at most one `Stopped` report
    /// in the background so UI dismissal or opening another stream is never blocked by network latency.
    private func stopAndReportNonBlocking(completed: Bool = false, forNextItem: Bool = false) {
        guard let pending = consumeActiveSessionAndStop(completed: completed, forNextItem: forNextItem) else { return }
        let onStopReported = onStopReported
        enqueueReport {
            await pending.api.reportPlaybackStopped(pending.payload)
            await onStopReported?()
        }
    }

    /// Delivers reports one after another, so that a slow `Stopped` of the previous episode can neither arrive
    /// after the next one has started nor be overtaken by a late progress report.
    private func enqueueReport(_ send: @escaping @Sendable () async -> Void) {
        let previous = reportTask
        pendingReports += 1
        reportTask = Task {
            await previous?.value
            await send()
            pendingReports -= 1
        }
    }

    private func consumeActiveSessionAndStop(
        completed: Bool, forNextItem: Bool
    ) -> (api: any OSMPlaybackSessionAPI, payload: OSMPlaybackReportPayload)? {
        // Invalidate any in-flight open work before touching state.
        loadGeneration &+= 1

        let consumed = activeReportContext
        activeReportContext = nil
        restoreTask?.cancel()
        restoreTask = nil
        isRestoring = false

        let pos = currentTime
        if let consumed {
            positions[consumed.itemId] = completed || (duration > 0 && pos >= duration * 0.9) ? 0 : pos
        }
        seekGeneration &+= 1
        seekTarget = nil
        upNextSeconds = nil
        let reportedAudio = activeAudioTrackId
        let reportedSubtitle = reportedSubtitleIndex

        subtitleTranslation.reset()
        if !(forNextItem && backend?.replacesItemInPlace == true) { backend?.stop() }
        status = .idle
        activeSkipRegion = nil
        subtitleCues = []
        sources = []
        activeSource = nil
        playSessionId = ""
        currentTime = 0
        duration = 0
        danmaku.end()
        autoSkippedKeys = []

        guard let consumed, consumed.hasReportedStart, !consumed.playSessionId.isEmpty else {
            return nil
        }

        let payload = OSMPlaybackReportPayload(
            itemId: consumed.itemId,
            mediaSourceId: consumed.mediaSourceId,
            playSessionId: consumed.playSessionId,
            positionSeconds: pos,
            isPaused: true,
            audioStreamIndex: reportedAudio,
            subtitleStreamIndex: reportedSubtitle,
            playedToCompletion: completed ? true : nil
        )
        return (consumed.api, payload)
    }

    // MARK: - Internal State Updates & Progress Reporting

    private func handleStatusUpdate(_ newStatus: OSMPlaybackStatus) {
        backendStatus = newStatus
        // Without an active item these are leftovers of the previous one, or progress of a load still running.
        guard activeReportContext != nil else { return }
        if newStatus == .ended {
            if !isScrubbing { finish() }
            return
        }
        let changed = status != newStatus
        status = newStatus
        if newStatus == .paused, changed {
            reportProgress()
        }
    }

    private func handleTimeUpdate(time: TimeInterval, duration: TimeInterval) {
        guard activeReportContext != nil else { return }
        if duration > 0 && abs(duration - self.duration) > 0.5 {
            self.duration = duration
            if let source = activeSource {
                let chapters = source.chapters ?? item?.chapters ?? []
                self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: duration)
            }
        }

        // Until a seek lands, the clock still ticks at the old position.
        guard seekTarget == nil else { return }
        self.currentTime = time

        subtitleTranslation.updatePlaybackPosition(
            currentTime: time,
            offsetSeconds: subtitleOffsetSeconds
        )

        // Evaluate Intro / Commercial / Credits / Preview skip region
        if skipMode != .disabled, duration > 0 {
            let segment = chapterLayout.activeSegment(at: time, duration: duration)
            if activeSkipRegion != segment { activeSkipRegion = segment }
            if skipMode == .autoSkip, let segment, segment.kind != .credits && segment.kind != .preview {
                let key = "\(segment.kind.rawValue)-\(Int(segment.start))"
                if !autoSkippedKeys.contains(key) {
                    autoSkippedKeys.insert(key)
                    Task { await self.skipActiveSegment() }
                }
            }
        } else if activeSkipRegion != nil {
            self.activeSkipRegion = nil
        }

        // Report progress every 10 seconds while playing
        if status.isPlaying, pendingReports == 0, Date().timeIntervalSince(lastProgressReportDate) >= 10 {
            reportProgress()
        }

        updateUpNext()
    }

    /// The server's stream index: external subtitles carry an engine-specific track id.
    private var reportedSubtitleIndex: Int? {
        if isSubtitleTranslationActive { return -2 }
        guard let id = activeSubtitleTrackId else { return nil }
        let ordinal = id - AetherPlayerBackend.externalSubtitleTrackIDBase
        return externalSubtitleStreams.indices.contains(ordinal) ? externalSubtitleStreams[ordinal].index : id
    }

    private func reportStart(context: ActiveReportContext, positionSeconds: TimeInterval) {
        guard !context.playSessionId.isEmpty else { return }
        lastProgressReportDate = Date()
        let payload = OSMPlaybackReportPayload(
            itemId: context.itemId,
            mediaSourceId: context.mediaSourceId,
            playSessionId: context.playSessionId,
            positionSeconds: positionSeconds,
            isPaused: false,
            audioStreamIndex: activeAudioTrackId,
            subtitleStreamIndex: reportedSubtitleIndex
        )
        enqueueReport { await context.api.reportPlaybackStarted(payload) }
    }

    private func reportProgress() {
        guard let context = activeReportContext,
              context.hasReportedStart,
              !context.playSessionId.isEmpty else { return }
        lastProgressReportDate = Date()
        let payload = OSMPlaybackReportPayload(
            itemId: context.itemId,
            mediaSourceId: context.mediaSourceId,
            playSessionId: context.playSessionId,
            positionSeconds: currentTime,
            isPaused: !status.isPlaying,
            audioStreamIndex: activeAudioTrackId,
            subtitleStreamIndex: reportedSubtitleIndex
        )
        enqueueReport { await context.api.reportPlaybackProgress(payload) }
    }
}
