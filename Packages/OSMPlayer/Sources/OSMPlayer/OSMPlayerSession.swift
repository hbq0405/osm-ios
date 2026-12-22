import Foundation
import Observation
import OSMCore
import SwiftUI

/// Unified `@MainActor @Observable` playback coordinator powered by **AetherEngine**
/// (VideoToolbox HW decode + native Dolby Vision/HDR + Dolby Atmos + Blu-ray ISO).
///
/// Manages:
/// - 115 302 User-Agent pinning via `OSMClientIdentity`
/// - OSM chapter skip regions (Intro / Commercial / Credits / Preview) with auto-skip & button modes
/// - `etkn-tv` per-season audio track ordinal locking
/// - Live subtitle translation + danmaku overlay coordination
/// - Server playback start / progress / stop reporting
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

    public private(set) var chapterLayout = OSMChapterLayout(intro: nil, commercials: [], tail: nil)
    public private(set) var activeSkipRegion: OSMSkipRegion?
    public private(set) var skipToastMessage: String?

    public private(set) var danmakuComments: [OSMDanmakuComment] = []
    public var danmakuConfig = OSMDanmakuConfig()
    public var skipMode: OSMSkipMode = .showButton
    public var subtitleScale: Double = 1.0
    public var subtitleOffsetSeconds: TimeInterval = 0
    /// Called after a `Stopped` report has been delivered, i.e. once the server knows the final position.
    public var onStopReported: (@MainActor () -> Void)?

    public let aetherBackend: AetherPlayerBackend?

    private struct ActiveReportContext: Sendable {
        let loadID: UInt64
        let itemId: String
        let mediaSourceId: String
        let playSessionId: String
        let api: any OSMPlaybackSessionAPI
        var hasReportedStart: Bool
    }

    private let backend: (any OSMPlayerBackendProtocol)?
    private let subtitleTranslation = OSMSubtitleTranslationController()
    private var prefs: OSMPlaybackPreferencesStore?
    private var preferenceScope: OSMPreferenceScope = .global
    private var activeReportContext: ActiveReportContext?
    private var loadGeneration: UInt64 = 0
    private var danmakuTask: Task<Void, Never>?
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
        backend?.onVideoSizeChange = { [weak self] size in
            guard let self, size.width > 0, size.height > 0 else { return }
            self.videoPresentationSize = size
        }
    }

    // MARK: - Load & Lifecycle

    public func open(
        item: OSMMediaItem,
        api: any OSMPlaybackSessionAPI,
        prefs: OSMPlaybackPreferencesStore,
        preferenceScope: OSMPreferenceScope = .global,
        preferredSourceId: String? = nil,
        startFromBeginning: Bool = false
    ) async {
        // Consume any prior session synchronously and fire its Stopped report without blocking the new open.
        stopAndReportNonBlocking()

        loadGeneration &+= 1
        let gen = loadGeneration

        self.prefs = prefs
        self.preferenceScope = preferenceScope
        self.item = item
        self.sources = []
        self.activeSource = nil
        self.playSessionId = ""
        self.currentTime = 0
        self.duration = 0
        self.status = .loading
        self.diagnostics = OSMPlayerDiagnostics()
        self.autoSkippedKeys = []
        self.danmakuComments = []
        self.subtitleCues = []
        self.subtitleOffsetSeconds = 0
        self.activeSkipRegion = nil
        self.subtitleTranslation.reset()

        guard let backend else {
            self.status = .failed("播放器硬解引擎初始化失败")
            return
        }

        let resolvedSkipMode = await prefs.skipMode(scope: preferenceScope)
        guard self.loadGeneration == gen, !Task.isCancelled else { return }
        self.skipMode = resolvedSkipMode

        do {
            let playbackInfo = try await api.fetchPlaybackInfo(itemId: item.id)
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            guard let source = playbackInfo.mediaSources.first(where: { $0.id == preferredSourceId })
                    ?? playbackInfo.mediaSources.first else {
                self.status = .failed("没有可播放版本")
                return
            }

            let endpoint = try await api.currentEndpoint()
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            let token = await api.accessToken
            let userId = await api.userId
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            let streamURL = try OSMPlaybackAddressResolver.resolveStreamURL(
                source: source,
                serverBaseURL: endpoint,
                token: token,
                userId: userId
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
            let externalSubs: [OSMExternalSubtitleRequest] = source.subtitleStreams
                .filter(\.isExternal)
                .compactMap { stream in
                    guard let raw = stream.deliveryUrl,
                          let subURL = try? OSMPlaybackAddressResolver.resolveSubtitleURL(
                            rawPath: raw,
                            serverBaseURL: endpoint,
                            token: token
                          ) else { return nil }
                    return OSMExternalSubtitleRequest(url: subURL, title: stream.formattedLabel, language: stream.language)
                }

            let startPos = startFromBeginning ? 0 : item.resumePositionSeconds
            // Origin-isolated headers: external ISO targets receive only non-sensitive User-Agent.
            let headers = OSMPlaybackAddressResolver.mediaRequestHeaders(
                for: streamURL,
                serverBaseURL: endpoint,
                identity: api.identity,
                token: token
            )
            let translationPlan = source.subtitleTranslation
            let hasDefaultSubtitle = (source.defaultSubtitleStreamIndex ?? -1) >= 0
            let autoEnableTranslation = (translationPlan != nil && !(translationPlan?.key.isEmpty ?? true) && !hasDefaultSubtitle)
            if autoEnableTranslation, let savedOffsetMs = translationPlan?.subtitleOffsetMs {
                self.subtitleOffsetSeconds = Double(savedOffsetMs) / 1000.0
            }

            self.sources = playbackInfo.mediaSources
            self.playSessionId = playbackInfo.playSessionId
            self.activeSource = source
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
                initialAudioStreamIndex: audioPick.streamIndex,
                initialSubtitleTrackId: autoEnableTranslation ? nil : source.defaultSubtitleStreamIndex,
                suppressNativeSubtitles: autoEnableTranslation,
                blurayPlaylist: source.blurayPlaylist,
                externalSubtitles: externalSubs
            )

            let chapters = source.chapters ?? item.chapters ?? []
            let approxDuration = Double(source.runTimeTicks ?? item.runTimeTicks ?? 0) / 10_000_000.0
            self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: approxDuration)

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

            // Fetch danmaku in background gated by the same load generation
            self.danmakuTask?.cancel()
            let danmakuItemId = item.id
            let danmakuSessionId = playbackInfo.playSessionId
            self.danmakuTask = Task { [weak self] in
                guard let resp = try? await api.fetchDanmaku(itemId: danmakuItemId, playSessionId: danmakuSessionId),
                      !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == gen, !Task.isCancelled else { return }
                    self.danmakuComments = resp.comments
                }
            }

            try await backend.load(request)

            // Verify this load has not been superseded or stopped while backend was preparing.
            guard self.loadGeneration == gen, !Task.isCancelled else {
                backend.stop()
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
            await reportStart(context: context, positionSeconds: startPos)
        } catch is CancellationError {
            // Navigation or retry superseded this load; do not surface as failure.
        } catch {
            guard self.loadGeneration == gen, !Task.isCancelled else { return }
            self.status = .failed(error.localizedDescription)
        }
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        backend?.togglePlayPause()
    }

    public func seek(to seconds: TimeInterval) async {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = clamped
        subtitleTranslation.notifySeek(to: clamped)
        await backend?.seek(to: clamped)
    }

    public func seekRelative(_ delta: TimeInterval) async {
        await seek(to: currentTime + delta)
    }

    public func setRate(_ rate: Float) {
        playbackRate = rate
        backend?.setRate(rate)
    }

    public func selectAudioTrack(id: Int) {
        backend?.selectAudioTrack(id: id)
        // Save per-season audio ordinal lock (`etkn-tv` behavior), partitioned by account scope
        if let item, let seriesId = item.seriesId, let season = item.parentIndexNumber,
           let ordinal = audioTracks.firstIndex(where: { $0.id == id }),
           let prefs {
            let scope = preferenceScope
            Task { await prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season, scope: scope) }
        }
    }

    public func enableSubtitleTranslation() {
        guard subtitleTranslation.isAvailable else { return }
        backend?.selectSubtitleTrack(id: nil)
        activeSubtitleTrackId = nil
        subtitleTranslation.setEnabled(true)
        subtitleTranslation.updatePlaybackPosition(currentTime: currentTime, offsetSeconds: subtitleOffsetSeconds)
    }

    public func selectSubtitleTrack(id: Int?) {
        subtitleTranslation.setEnabled(false)
        backend?.selectSubtitleTrack(id: id)
    }

    public func adjustSubtitleOffset(deltaSeconds: TimeInterval) {
        subtitleOffsetSeconds += deltaSeconds
        subtitleTranslation.notifyOffsetChanged(subtitleOffsetSeconds)
    }

    public func setSubtitleScale(_ scale: Double) {
        subtitleScale = max(0.6, min(1.8, scale))
    }

    public func skipActiveSegment() async {
        guard let region = activeSkipRegion else { return }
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

    /// Synchronously consumes the active playback session and sends at most one `Stopped` report
    /// in the background so UI dismissal or reopening another stream is never blocked by network latency.
    public func stopAndReportNonBlocking() {
        guard let pending = consumeActiveSessionAndStop() else { return }
        let onStopReported = onStopReported
        Task {
            await pending.api.reportPlaybackStopped(pending.payload)
            onStopReported?()
        }
    }

    /// Synchronously consumes the active playback session before any `await`, guaranteeing
    /// at-most-once `Stopped` reporting only for sessions that actually reported `Started`.
    public func stopAndReport() async {
        guard let pending = consumeActiveSessionAndStop() else { return }
        await pending.api.reportPlaybackStopped(pending.payload)
    }

    private func consumeActiveSessionAndStop() -> (api: any OSMPlaybackSessionAPI, payload: OSMPlaybackReportPayload)? {
        // Invalidate any in-flight open/danmaku work before touching state.
        loadGeneration &+= 1
        danmakuTask?.cancel()
        danmakuTask = nil

        let consumed = activeReportContext
        activeReportContext = nil

        let pos = currentTime
        let reportedAudio = activeAudioTrackId
        let reportedSubtitle: Int? = isSubtitleTranslationActive ? -2 : activeSubtitleTrackId

        subtitleTranslation.reset()
        backend?.stop()
        status = .idle
        activeSkipRegion = nil
        subtitleCues = []
        sources = []
        activeSource = nil
        playSessionId = ""
        currentTime = 0
        duration = 0
        danmakuComments = []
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
            subtitleStreamIndex: reportedSubtitle
        )
        return (consumed.api, payload)
    }

    // MARK: - Internal State Updates & Progress Reporting

    private func handleStatusUpdate(_ newStatus: OSMPlaybackStatus) {
        if newStatus == .ended {
            // Consume session synchronously so subsequent view dismissal cannot emit a duplicate Stopped report.
            stopAndReportNonBlocking()
            status = .ended
            return
        }
        guard activeReportContext != nil || status == .loading else {
            return
        }
        status = newStatus
        if newStatus == .paused {
            Task { await reportProgress(force: true) }
        }
    }

    private func handleTimeUpdate(time: TimeInterval, duration: TimeInterval) {
        guard activeReportContext != nil || status == .loading else { return }
        self.currentTime = time
        if duration > 0 && abs(duration - self.duration) > 0.5 {
            self.duration = duration
            if let source = activeSource {
                let chapters = source.chapters ?? item?.chapters ?? []
                self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: duration)
            }
        }

        subtitleTranslation.updatePlaybackPosition(
            currentTime: time,
            offsetSeconds: subtitleOffsetSeconds
        )

        // Evaluate Intro / Commercial / Credits / Preview skip region
        if skipMode != .disabled, duration > 0 {
            let segment = chapterLayout.activeSegment(at: time, duration: duration)
            self.activeSkipRegion = segment
            if skipMode == .autoSkip, let segment, segment.kind != .credits && segment.kind != .preview {
                let key = "\(segment.kind.rawValue)-\(Int(segment.start))"
                if !autoSkippedKeys.contains(key) {
                    autoSkippedKeys.insert(key)
                    Task { await self.skipActiveSegment() }
                }
            }
        } else {
            self.activeSkipRegion = nil
        }

        // Report progress every 10 seconds while playing
        if status.isPlaying, Date().timeIntervalSince(lastProgressReportDate) >= 10 {
            Task { await reportProgress(force: false) }
        }
    }

    private func reportStart(context: ActiveReportContext, positionSeconds: TimeInterval) async {
        guard !context.playSessionId.isEmpty else { return }
        lastProgressReportDate = Date()
        await context.api.reportPlaybackStarted(
            OSMPlaybackReportPayload(
                itemId: context.itemId,
                mediaSourceId: context.mediaSourceId,
                playSessionId: context.playSessionId,
                positionSeconds: positionSeconds,
                isPaused: false,
                audioStreamIndex: activeAudioTrackId,
                subtitleStreamIndex: isSubtitleTranslationActive ? -2 : activeSubtitleTrackId
            )
        )
    }

    private func reportProgress(force: Bool) async {
        guard let context = activeReportContext,
              context.hasReportedStart,
              !context.playSessionId.isEmpty else { return }
        if !force && Date().timeIntervalSince(lastProgressReportDate) < 9 { return }
        lastProgressReportDate = Date()
        await context.api.reportPlaybackProgress(
            OSMPlaybackReportPayload(
                itemId: context.itemId,
                mediaSourceId: context.mediaSourceId,
                playSessionId: context.playSessionId,
                positionSeconds: currentTime,
                isPaused: !status.isPlaying,
                audioStreamIndex: activeAudioTrackId,
                subtitleStreamIndex: isSubtitleTranslationActive ? -2 : activeSubtitleTrackId
            )
        )
    }
}
