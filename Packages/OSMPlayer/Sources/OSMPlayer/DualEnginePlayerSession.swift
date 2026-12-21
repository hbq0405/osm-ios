import Foundation
import Observation
import OSMCore
import SwiftUI

/// Unified `@MainActor @Observable` playback coordinator managing:
/// - Hot-swapping between **AetherEngine** (default VideoToolbox + native Dolby Vision/HDR + ISO)
///   and **MPVKit** (`libmpv` + `videotoolbox` + `libass` for complex anime ASS subtitles)
/// - 115 302 User-Agent pinning via `OSMClientIdentity`
/// - OSM chapter skip regions (Intro / Commercial / Credits / Preview) with auto-skip & button modes
/// - `etkn-tv` per-season audio track ordinal locking
/// - Server playback start / progress / stop reporting + next-episode prewarming
@MainActor
@Observable
public final class DualEnginePlayerSession {
    public private(set) var activeEngine: OSMPlaybackEngineChoice = .aether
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

    public private(set) var chapterLayout = OSMChapterLayout(intro: nil, commercials: [], tail: nil)
    public private(set) var activeSkipRegion: OSMSkipRegion?
    public private(set) var skipToastMessage: String?

    public private(set) var danmakuComments: [OSMDanmakuComment] = []
    public var danmakuConfig = OSMDanmakuConfig()
    public var skipMode: OSMSkipMode = .showButton
    public var subtitleScale: Double = 1.0
    public var subtitleOffsetSeconds: TimeInterval = 0

    public let aetherBackend: AetherPlayerBackend?
    public let mpvBackend: MPVPlayerBackend

    private var api: OSMAPIClient?
    private var prefs: OSMPlaybackPreferencesStore?
    private var lastLoadedRequest: OSMPlaybackLoadRequest?
    private var lastProgressReportDate: Date = .distantPast
    private var autoSkippedKeys: Set<String> = []

    public init() {
        self.aetherBackend = try? AetherPlayerBackend()
        self.mpvBackend = MPVPlayerBackend()
        wireCallbacks()
    }

    private func wireCallbacks() {
        aetherBackend?.onStatusChange = { [weak self] newStatus in
            guard let self, self.activeEngine == .aether else { return }
            self.handleStatusUpdate(newStatus)
        }
        aetherBackend?.onTimeChange = { [weak self] time, dur in
            guard let self, self.activeEngine == .aether else { return }
            self.handleTimeUpdate(time: time, duration: dur)
        }
        aetherBackend?.onDiagnosticsChange = { [weak self] diag in
            guard let self, self.activeEngine == .aether else { return }
            self.diagnostics = diag
        }
        aetherBackend?.onTracksChange = { [weak self] audios, activeA, subs, activeS in
            guard let self, self.activeEngine == .aether else { return }
            self.audioTracks = audios
            self.activeAudioTrackId = activeA
            self.subtitleTracks = subs
            self.activeSubtitleTrackId = activeS
        }
        aetherBackend?.onSubtitleCuesChange = { [weak self] cues in
            guard let self, self.activeEngine == .aether else { return }
            self.subtitleCues = cues
        }

        mpvBackend.onStatusChange = { [weak self] newStatus in
            guard let self, self.activeEngine == .mpv else { return }
            self.handleStatusUpdate(newStatus)
        }
        mpvBackend.onTimeChange = { [weak self] time, dur in
            guard let self, self.activeEngine == .mpv else { return }
            self.handleTimeUpdate(time: time, duration: dur)
        }
        mpvBackend.onDiagnosticsChange = { [weak self] diag in
            guard let self, self.activeEngine == .mpv else { return }
            self.diagnostics = diag
        }
        mpvBackend.onTracksChange = { [weak self] audios, activeA, subs, activeS in
            guard let self, self.activeEngine == .mpv else { return }
            self.audioTracks = audios
            self.activeAudioTrackId = activeA
            self.subtitleTracks = subs
            self.activeSubtitleTrackId = activeS
        }
    }

    // MARK: - Load & Lifecycle

    public func open(
        item: OSMMediaItem,
        api: OSMAPIClient,
        prefs: OSMPlaybackPreferencesStore,
        preferredSourceId: String? = nil,
        startFromBeginning: Bool = false
    ) async {
        await stopAndReport()

        self.api = api
        self.prefs = prefs
        self.item = item
        self.status = .loading
        self.autoSkippedKeys = []
        self.danmakuComments = []
        self.subtitleCues = []
        self.activeSkipRegion = nil

        let chosenEngine = await prefs.preferredEngine()
        self.activeEngine = (chosenEngine == .aether && aetherBackend == nil) ? .mpv : chosenEngine
        self.skipMode = await prefs.skipMode()

        do {
            let playbackInfo = try await api.fetchPlaybackInfo(itemId: item.id)
            self.sources = playbackInfo.mediaSources
            self.playSessionId = playbackInfo.playSessionId

            guard let source = playbackInfo.mediaSources.first(where: { $0.id == preferredSourceId })
                    ?? playbackInfo.mediaSources.first else {
                self.status = .failed("没有可播放版本")
                return
            }
            self.activeSource = source

            let endpoint = try await api.currentEndpoint()
            let token = await api.accessToken
            let userId = await api.userId
            let streamURL = try OSMPlaybackAddressResolver.resolveStreamURL(
                source: source,
                serverBaseURL: endpoint,
                token: token,
                userId: userId
            )

            // Resolve per-season audio ordinal lock (`etkn-tv` contract)
            let audioPick = await prefs.resolveAudioStreamIndex(
                source: source,
                seriesId: item.seriesId,
                seasonNumber: item.parentIndexNumber
            )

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
            let headers = api.identity.headers(token: token)
            let request = OSMPlaybackLoadRequest(
                url: streamURL,
                httpHeaders: headers,
                userAgent: api.identity.userAgent,
                startPosition: startPos,
                initialAudioStreamIndex: audioPick.streamIndex,
                initialSubtitleTrackId: source.defaultSubtitleStreamIndex,
                blurayPlaylist: source.blurayPlaylist,
                externalSubtitles: externalSubs
            )
            self.lastLoadedRequest = request

            let chapters = source.chapters ?? item.chapters ?? []
            let approxDuration = Double(source.runTimeTicks ?? item.runTimeTicks ?? 0) / 10_000_000.0
            self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: approxDuration)

            // Fetch danmaku in background without delaying first frame
            Task { [weak self] in
                if let resp = try? await api.fetchDanmaku(itemId: item.id, playSessionId: playbackInfo.playSessionId) {
                    await MainActor.run {
                        self?.danmakuComments = resp.comments
                    }
                }
            }

            try await startActiveEngine(with: request)
            await reportStart()
        } catch is CancellationError {
            // Navigation superseded this load; do not surface as failure.
        } catch {
            self.status = .failed(error.localizedDescription)
        }
    }

    private func startActiveEngine(with request: OSMPlaybackLoadRequest) async throws {
        switch activeEngine {
        case .aether, .hls:
            mpvBackend.stop()
            guard let aether = aetherBackend else {
                activeEngine = .mpv
                mpvBackend.load(request)
                return
            }
            try await aether.load(request)
        case .mpv:
            aetherBackend?.stop()
            subtitleCues = []
            mpvBackend.load(request)
        }
    }

    /// Hot-switches between AetherEngine and MPVKit while preserving the exact current timestamp.
    public func switchEngine(to target: OSMPlaybackEngineChoice) async {
        guard target != activeEngine, let baseReq = lastLoadedRequest else { return }
        let resumeAt = currentTime
        aetherBackend?.stop()
        mpvBackend.stop()
        activeEngine = target
        status = .loading

        if let prefs {
            await prefs.setPreferredEngine(target)
        }

        let updated = OSMPlaybackLoadRequest(
            url: baseReq.url,
            httpHeaders: baseReq.httpHeaders,
            userAgent: baseReq.userAgent,
            startPosition: resumeAt,
            initialAudioStreamIndex: activeAudioTrackId ?? baseReq.initialAudioStreamIndex,
            initialSubtitleTrackId: activeSubtitleTrackId ?? baseReq.initialSubtitleTrackId,
            blurayPlaylist: baseReq.blurayPlaylist,
            externalSubtitles: baseReq.externalSubtitles
        )
        self.lastLoadedRequest = updated
        do {
            try await startActiveEngine(with: updated)
        } catch is CancellationError {
            return
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        switch activeEngine {
        case .aether, .hls: aetherBackend?.togglePlayPause()
        case .mpv: mpvBackend.togglePlayPause()
        }
    }

    public func seek(to seconds: TimeInterval) async {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = clamped
        switch activeEngine {
        case .aether, .hls: await aetherBackend?.seek(to: clamped)
        case .mpv: mpvBackend.seek(to: clamped)
        }
    }

    public func seekRelative(_ delta: TimeInterval) async {
        await seek(to: currentTime + delta)
    }

    public func setRate(_ rate: Float) {
        playbackRate = rate
        switch activeEngine {
        case .aether, .hls: aetherBackend?.setRate(rate)
        case .mpv: mpvBackend.setRate(rate)
        }
    }

    public func selectAudioTrack(id: Int) {
        switch activeEngine {
        case .aether, .hls: aetherBackend?.selectAudioTrack(id: id)
        case .mpv: mpvBackend.selectAudioTrack(id: id)
        }
        // Save per-season audio ordinal lock (`etkn-tv` behavior)
        if let item, let seriesId = item.seriesId, let season = item.parentIndexNumber,
           let ordinal = audioTracks.firstIndex(where: { $0.id == id }),
           let prefs {
            Task { await prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season) }
        }
    }

    public func selectSubtitleTrack(id: Int?) {
        switch activeEngine {
        case .aether, .hls: aetherBackend?.selectSubtitleTrack(id: id)
        case .mpv: mpvBackend.selectSubtitleTrack(id: id)
        }
    }

    public func adjustSubtitleOffset(deltaSeconds: TimeInterval) {
        subtitleOffsetSeconds += deltaSeconds
        if activeEngine == .mpv {
            mpvBackend.setSubtitleDelay(subtitleOffsetSeconds)
        }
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

    public func stopAndReport() async {
        let itemToReport = item
        let sourceToReport = activeSource
        let sessionId = playSessionId
        let pos = currentTime
        let apiClient = api

        aetherBackend?.stop()
        mpvBackend.stop()
        status = .idle
        activeSkipRegion = nil
        subtitleCues = []

        if let apiClient, let itemToReport, let sourceToReport, !sessionId.isEmpty {
            await apiClient.reportPlaybackStopped(
                OSMPlaybackReportPayload(
                    itemId: itemToReport.id,
                    mediaSourceId: sourceToReport.id,
                    playSessionId: sessionId,
                    positionSeconds: pos,
                    isPaused: true,
                    audioStreamIndex: activeAudioTrackId,
                    subtitleStreamIndex: activeSubtitleTrackId
                )
            )
        }
    }

    // MARK: - Internal State Updates & Progress Reporting

    private func handleStatusUpdate(_ newStatus: OSMPlaybackStatus) {
        status = newStatus
        if newStatus == .paused {
            Task { await reportProgress(force: true) }
        } else if newStatus == .ended {
            Task { await stopAndReport() }
        }
    }

    private func handleTimeUpdate(time: TimeInterval, duration: TimeInterval) {
        self.currentTime = time
        if duration > 0 && abs(duration - self.duration) > 0.5 {
            self.duration = duration
            if let source = activeSource {
                let chapters = source.chapters ?? item?.chapters ?? []
                self.chapterLayout = OSMChapterLayout.resolve(chapters: chapters, duration: duration)
            }
        }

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

    private func reportStart() async {
        guard let api, let item, let source = activeSource, !playSessionId.isEmpty else { return }
        lastProgressReportDate = Date()
        await api.reportPlaybackStarted(
            OSMPlaybackReportPayload(
                itemId: item.id,
                mediaSourceId: source.id,
                playSessionId: playSessionId,
                positionSeconds: currentTime,
                isPaused: false,
                audioStreamIndex: activeAudioTrackId,
                subtitleStreamIndex: activeSubtitleTrackId
            )
        )
    }

    private func reportProgress(force: Bool) async {
        guard let api, let item, let source = activeSource, !playSessionId.isEmpty else { return }
        if !force && Date().timeIntervalSince(lastProgressReportDate) < 9 { return }
        lastProgressReportDate = Date()
        await api.reportPlaybackProgress(
            OSMPlaybackReportPayload(
                itemId: item.id,
                mediaSourceId: source.id,
                playSessionId: playSessionId,
                positionSeconds: currentTime,
                isPaused: !status.isPlaying,
                audioStreamIndex: activeAudioTrackId,
                subtitleStreamIndex: activeSubtitleTrackId
            )
        )
    }
}
