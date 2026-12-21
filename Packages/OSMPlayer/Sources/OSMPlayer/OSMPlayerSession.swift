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

    public let aetherBackend: AetherPlayerBackend?

    private let subtitleTranslation = OSMSubtitleTranslationController()
    private var api: OSMAPIClient?
    private var prefs: OSMPlaybackPreferencesStore?
    private var lastProgressReportDate: Date = .distantPast
    private var autoSkippedKeys: Set<String> = []

    public init() {
        self.aetherBackend = try? AetherPlayerBackend()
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

        aetherBackend?.onStatusChange = { [weak self] newStatus in
            self?.handleStatusUpdate(newStatus)
        }
        aetherBackend?.onTimeChange = { [weak self] time, dur in
            self?.handleTimeUpdate(time: time, duration: dur)
        }
        aetherBackend?.onDiagnosticsChange = { [weak self] diag in
            self?.diagnostics = diag
        }
        aetherBackend?.onTracksChange = { [weak self] audios, activeA, subs, activeS in
            guard let self else { return }
            self.audioTracks = audios
            self.activeAudioTrackId = activeA
            self.subtitleTracks = subs
            if self.isSubtitleTranslationActive {
                if activeS != nil {
                    self.aetherBackend?.selectSubtitleTrack(id: nil)
                }
                self.activeSubtitleTrackId = nil
            } else {
                self.activeSubtitleTrackId = activeS
            }
        }
        aetherBackend?.onSubtitleCuesChange = { [weak self] cues in
            self?.subtitleCues = cues
        }
        aetherBackend?.onVideoSizeChange = { [weak self] size in
            guard let self, size.width > 0, size.height > 0 else { return }
            self.videoPresentationSize = size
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
        self.subtitleOffsetSeconds = 0
        self.activeSkipRegion = nil
        self.subtitleTranslation.reset()

        guard let aether = aetherBackend else {
            self.status = .failed("播放器硬解引擎初始化失败")
            return
        }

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
            if let v = source.videoStream, let w = v.width, let h = v.height, w > 0, h > 0 {
                self.videoPresentationSize = CGSize(width: CGFloat(w), height: CGFloat(h))
            } else {
                self.videoPresentationSize = .zero
            }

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
            let translationPlan = source.subtitleTranslation
            let hasDefaultSubtitle = (source.defaultSubtitleStreamIndex ?? -1) >= 0
            let autoEnableTranslation = (translationPlan != nil && !(translationPlan?.key.isEmpty ?? true) && !hasDefaultSubtitle)
            if autoEnableTranslation, let savedOffsetMs = translationPlan?.subtitleOffsetMs {
                self.subtitleOffsetSeconds = Double(savedOffsetMs) / 1000.0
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

            // Attach live subtitle translation so server starts preparing the initial window in parallel with video buffering
            self.subtitleTranslation.attach(
                api: api,
                itemId: item.id,
                mediaSourceId: source.id,
                playSessionId: playbackInfo.playSessionId,
                plan: translationPlan,
                autoEnable: autoEnableTranslation,
                initialPositionSeconds: startPos,
                initialOffsetSeconds: self.subtitleOffsetSeconds
            )

            // Fetch danmaku in background without delaying first frame
            Task { [weak self] in
                if let resp = try? await api.fetchDanmaku(itemId: item.id, playSessionId: playbackInfo.playSessionId) {
                    await MainActor.run {
                        self?.danmakuComments = resp.comments
                    }
                }
            }

            try await aether.load(request)
            await reportStart()
        } catch is CancellationError {
            // Navigation superseded this load; do not surface as failure.
        } catch {
            self.status = .failed(error.localizedDescription)
        }
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        aetherBackend?.togglePlayPause()
    }

    public func seek(to seconds: TimeInterval) async {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = clamped
        subtitleTranslation.notifySeek(to: clamped)
        await aetherBackend?.seek(to: clamped)
    }

    public func seekRelative(_ delta: TimeInterval) async {
        await seek(to: currentTime + delta)
    }

    public func setRate(_ rate: Float) {
        playbackRate = rate
        aetherBackend?.setRate(rate)
    }

    public func selectAudioTrack(id: Int) {
        aetherBackend?.selectAudioTrack(id: id)
        // Save per-season audio ordinal lock (`etkn-tv` behavior)
        if let item, let seriesId = item.seriesId, let season = item.parentIndexNumber,
           let ordinal = audioTracks.firstIndex(where: { $0.id == id }),
           let prefs {
            Task { await prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season) }
        }
    }

    public func enableSubtitleTranslation() {
        guard subtitleTranslation.isAvailable else { return }
        aetherBackend?.selectSubtitleTrack(id: nil)
        activeSubtitleTrackId = nil
        subtitleTranslation.setEnabled(true)
        subtitleTranslation.updatePlaybackPosition(currentTime: currentTime, offsetSeconds: subtitleOffsetSeconds)
    }

    public func selectSubtitleTrack(id: Int?) {
        subtitleTranslation.setEnabled(false)
        aetherBackend?.selectSubtitleTrack(id: id)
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

    public func stopAndReport() async {
        let itemToReport = item
        let sourceToReport = activeSource
        let sessionId = playSessionId
        let pos = currentTime
        let apiClient = api
        let reportedAudio = activeAudioTrackId
        let reportedSubtitle: Int? = isSubtitleTranslationActive ? -2 : activeSubtitleTrackId

        subtitleTranslation.reset()
        aetherBackend?.stop()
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
                    audioStreamIndex: reportedAudio,
                    subtitleStreamIndex: reportedSubtitle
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
                subtitleStreamIndex: isSubtitleTranslationActive ? -2 : activeSubtitleTrackId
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
                subtitleStreamIndex: isSubtitleTranslationActive ? -2 : activeSubtitleTrackId
            )
        )
    }
}
