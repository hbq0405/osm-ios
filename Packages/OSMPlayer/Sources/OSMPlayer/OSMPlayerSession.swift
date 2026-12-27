import Foundation
import ImageIO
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
/// - Picture quality: the original, or a stream converted by the server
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

    public private(set) var quality: OSMPlaybackQuality = .auto
    /// `nil` while the original plays.
    public private(set) var transcode: OSMActiveTranscode?

    public private(set) var audioTracks: [OSMPlayerTrack] = []
    public private(set) var activeAudioTrackId: Int?
    public private(set) var subtitleTracks: [OSMPlayerTrack] = []
    public private(set) var activeSubtitleTrackId: Int?
    public private(set) var subtitleCues: [OSMRenderedSubtitleCue] = []
    /// Set while an ASS subtitle track is running.
    public private(set) var assScript: OSMASSScript?
    public private(set) var videoPresentationSize: CGSize = .zero
    /// Share of the video's height that is picture. Below 1 for a wide film stored with black bars above and below it.
    public internal(set) var pictureHeight: CGFloat = 1
    @ObservationIgnored private var pictureHeightSourceId: String?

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
    public private(set) var toastMessage: String?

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
    /// Set while a disc image plays.
    public private(set) var disc: OSMDisc?
    /// A title of the disc other than the film or episode itself, which is all the server knows: tracks, chapters,
    /// danmaku and the position to resume at belong to that one and stay as they were.
    @ObservationIgnored private var bonusTitleId: Int?
    @ObservationIgnored private var featureTracks: OSMInitialTracks?
    public let danmaku = OSMDanmaku()
    /// The song in place of a music video's own sound.
    public let musicAudio = OSMMusicVideoAudio()
    /// The music videos that play one after another, if the current one was opened from such a list.
    public private(set) var musicVideos: OSMMusicQueue?
    public private(set) var skipMode: OSMSkipMode = .showButton
    public private(set) var subtitleScale: Double = 1.0
    public private(set) var usesOriginalSubtitleStyle = true
    /// The delay in use: the saved one, or what is being tried out.
    public private(set) var subtitleOffsetSeconds: TimeInterval = 0
    private var subtitleOffsets = OSMSubtitleOffsets()
    /// The subtitle `subtitleOffsetSeconds` is meant for.
    private var offsetSubtitle: OSMSubtitleSelection = .off
    /// Position of the audio track chosen for the whole season.
    public private(set) var lockedAudioOrdinal: Int?
    /// Called after a `Stopped` report has been delivered, i.e. once the server knows the final position,
    /// or with the report when the server could not be reached.
    public var onStopReported: (@MainActor (_ unsent: OSMPlaybackReportPayload?) -> Void)?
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
    /// The server ends a conversion nobody has asked anything of for two minutes.
    private static let transcodePatience: TimeInterval = 100
    private static let restorePatience: TimeInterval = 20
    private static let liveChaptersInterval: TimeInterval = 15
    /// How long before its end an episode gives way to the next one while that has to replace it in place.
    private static let inPlaceLead: TimeInterval = 1

    private let backend: (any OSMPlayerBackendProtocol)?
    private let subtitleTranslation = OSMSubtitleTranslationController()
    private var environment: Environment?
    private var openTask: Task<Void, Never>?
    private var requestedSourceId: String?
    private var requestedTracks: OSMInitialTracks?
    private var pausedSince: Date?
    /// Latest position per item played in this session: the server may not have committed it yet when the
    /// user comes back to that episode.
    private var positions: [String: TimeInterval] = [:]
    private var backendStatus: OSMPlaybackStatus = .idle
    private var backendLoadGeneration: UInt64 = 0
    private var seekTarget: TimeInterval?
    /// When the clock last ticked. It only does so ten times a second.
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var isBoosted = false
    private var nextLookup: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var liveChaptersTask: Task<Void, Never>?
    /// Replaces the chapters the source came with.
    private var liveChapters: [OSMChapterMarker]?
    private var trackChangesAfterRestore: [() -> Void] = []
    private var seekGeneration: UInt64 = 0
    private var externalSubtitleStreams: [OSMMediaStream] = []
    private var upNext = OSMUpNextCountdown()
    private var prepared: PreparedPlayback?
    private var hasPreparedNext = false
    private var reportTask: Task<Void, Never>?
    private var pendingReports = 0
    private var activeReportContext: ActiveReportContext?
    private var loadGeneration: UInt64 = 0
    private var lastProgressReportDate: Date = .distantPast
    private var autoSkipHistory = OSMAutoSkipHistory()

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
        subtitleMayHaveChanged()
    }

    private func wireCallbacks() {
        subtitleTranslation.onStateChange = { [weak self] in
            self?.syncSubtitleTranslationState()
        }

        musicAudio.setVideoVolume = { [weak self] in self?.backend?.setVolume($0) }
        musicAudio.clock = { [weak self] in
            guard let self else { return .init(time: 0, rate: 1, isPlaying: false) }
            let rate = isBoosted ? 2 : playbackRate
            // The picture starts to move a moment after playback is said to be on.
            let isPlaying = status.isPlaying && seekTarget == nil && !isRestoring && lastTick != nil
            let sinceTick = isPlaying ? min(0.3, Date().timeIntervalSince(lastTick ?? Date())) : 0
            return .init(time: currentTime + sinceTick * Double(rate), rate: rate, isPlaying: isPlaying)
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
            // A converted stream only knows what the server put into it; `open` lists the tracks of the source.
            guard let self, self.transcode == nil else { return }
            self.audioTracks = audios.map { self.labeledLikeServer($0, in: self.activeSource?.audioStreams) }
            self.activeAudioTrackId = activeA
            self.subtitleTracks = subs.map { self.labeledLikeServer($0, in: self.activeSource?.subtitleStreams) }
            if self.isSubtitleTranslationActive {
                if activeS != nil {
                    self.backend?.selectSubtitleTrack(id: nil)
                }
                self.activeSubtitleTrackId = nil
            } else {
                self.activeSubtitleTrackId = activeS
            }
            self.subtitleMayHaveChanged()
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
        backend?.onDiscChange = { [weak self] disc in
            guard let self else { return }
            var disc = disc
            disc.featureTitleId = self.bonusTitleId == nil ? disc.activeTitleId : self.disc?.featureTitleId
            if self.disc != disc { self.disc = disc }
        }
    }

    // MARK: - Load & Lifecycle

    public func start(
        item: OSMMediaItem,
        api: any OSMPlaybackSessionAPI,
        prefs: OSMPlaybackPreferencesStore,
        preferenceScope: OSMPreferenceScope = .global,
        preferredSourceId: String? = nil,
        tracks: OSMInitialTracks? = nil,
        startFromBeginning: Bool = false,
        /// By item, where the server's positions are out of date.
        knownPositions: [String: TimeInterval] = [:],
        musicVideos: OSMMusicQueue? = nil,
        prefersMusicAudio: Bool = false
    ) {
        positions = knownPositions
        self.musicVideos = musicVideos
        musicAudio.isWanted = prefersMusicAudio
        environment = Environment(api: api, prefs: prefs, scope: preferenceScope)
        Task { await danmaku.prepare(api: api, prefs: prefs, scope: preferenceScope) }
        launch(item, sourceId: preferredSourceId, startPosition: startFromBeginning ? 0 : nil, tracks: tracks)
    }

    /// Opens the current item again after a failure, where it stopped.
    public func retry() {
        guard let item else { return }
        let isRunning = activeReportContext != nil
        launch(
            item, sourceId: requestedSourceId, startPosition: isRunning ? currentTime : bonusTitleId == nil ? positions[item.id] : 0,
            tracks: isRunning ? nil : requestedTracks, bonusTitleId: bonusTitleId
        )
    }

    public func replay() {
        guard let item else { return }
        launch(item, sourceId: requestedSourceId, startPosition: 0)
    }

    /// Continues in another version of the same item from the current position.
    public func switchSource(to sourceId: String) {
        guard let item, sourceId != activeSource?.id || activeReportContext == nil else { return }
        launch(item, sourceId: sourceId, startPosition: activeReportContext == nil ? positions[item.id] : reportedPosition)
    }

    /// Plays another title of the disc from its start, or the film or episode itself from where it was left.
    public func playDiscTitle(_ id: Int) {
        guard let item, let disc, id != disc.activeTitleId || activeReportContext == nil else { return }
        if bonusTitleId == nil, activeReportContext != nil {
            featureTracks = OSMInitialTracks(audio: activeAudioTrackId, subtitle: currentSubtitle)
        }
        let isFeature = id == disc.featureTitleId
        launch(
            item, sourceId: activeSource?.id ?? requestedSourceId, startPosition: nil,
            tracks: isFeature ? featureTracks : nil, bonusTitleId: isFeature ? nil : id
        )
    }

    public func seek(to chapter: OSMDisc.Chapter) {
        guard activeReportContext != nil, !isRestoring, let backend, !backend.needsRestore else { return }
        subtitleTranslation.notifySeek(to: chapter.start)
        // Where a chapter starts on the engine's clock depends on how the disc is decoded, which only the engine knows.
        backend.seek(toDiscChapter: chapter.id)
    }

    /// Replaces the current item in place. Leaving an episode during its credits counts as having finished it.
    public func play(_ episode: OSMMediaItem) {
        let finished = upNextSeconds != nil || chapterLayout.tail.map { currentTime >= $0.start } == true
        stopAndReportNonBlocking(completed: finished, forNextItem: true)
        launchNeighbor(episode)
    }

    /// Episodes go on where they were left, music videos always start over.
    private func launchNeighbor(_ item: OSMMediaItem) {
        launch(item, sourceId: nil, startPosition: musicVideos == nil ? nil : 0)
    }

    /// Plays the current item in another quality from the current position on. Also holds for the episodes that
    /// follow, but not for the next title that is opened.
    public func setQuality(_ quality: OSMPlaybackQuality) {
        // Picking the same one again is worth another try if the server refused it.
        guard quality != self.quality || (quality.isTranscoded && transcode == nil) else { return }
        // A conversion that is still being asked for has to be called off as well.
        let isAskingForConversion = status == .loading && bonusTitleId == nil
            && activeSource.map { Self.converts($0, at: self.quality) } == true
        self.quality = quality
        let isConverted = quality.isTranscoded
            || (bonusTitleId == nil && activeSource.map { Self.converts($0, at: quality) } == true)
        if isConverted || transcode != nil || isAskingForConversion { reopen() }
    }

    /// Whether the server is asked for a conversion from the start. Automatic quality leaves that to the server, which
    /// advises it for its own files outside the home network.
    private static func converts(_ source: OSMMediaSource, at quality: OSMPlaybackQuality) -> Bool {
        quality.isTranscoded || (quality == .auto && source.preferAutoTranscode && !source.isISO)
    }

    /// Loads the current version again where it is, keeping the tracks that are not given.
    private func reopen(
        at position: TimeInterval? = nil, audio: Int? = nil, subtitle: OSMSubtitleSelection? = nil, after failure: String? = nil
    ) {
        guard let item else { return }
        let isRunning = activeReportContext != nil
        let tracks = isRunning
            ? OSMInitialTracks(audio: audio ?? activeAudioTrackId, subtitle: subtitle ?? currentSubtitle)
            : requestedTracks
        launch(
            item,
            sourceId: activeSource?.id ?? requestedSourceId,
            startPosition: position ?? (isRunning ? currentTime : bonusTitleId == nil ? positions[item.id] : 0),
            tracks: tracks,
            bonusTitleId: bonusTitleId,
            failure: failure
        )
    }

    private var currentSubtitle: OSMSubtitleSelection {
        if isSubtitleTranslationActive { return .translation }
        return reportedSubtitleIndex.map { .stream(index: $0) } ?? .off
    }

    /// Whether the server has given up the running conversion during a long pause.
    private var hasTranscodeExpired: Bool {
        guard transcode != nil, status == .paused, let pausedSince else { return false }
        return Date().timeIntervalSince(pausedSince) > Self.transcodePatience
    }

    /// `failure` is why the original does not play, to have the server convert it instead.
    private func launch(
        _ item: OSMMediaItem, sourceId: String?, startPosition: TimeInterval?, tracks: OSMInitialTracks? = nil,
        bonusTitleId: Int? = nil, failure: String? = nil
    ) {
        openTask?.cancel()
        requestedTracks = tracks
        // Consume any prior session synchronously and fire its Stopped report without blocking the new open.
        stopAndReportNonBlocking(forNextItem: true)
        self.bonusTitleId = bonusTitleId
        status = .loading
        openTask = Task {
            let endBackgroundTime = Self.beginBackgroundTime()
            defer { endBackgroundTime() }
            await open(item: item, preferredSourceId: sourceId, startPosition: startPosition, tracks: tracks, failure: failure)
        }
    }

    private func open(
        item: OSMMediaItem, preferredSourceId: String?, startPosition: TimeInterval?, tracks: OSMInitialTracks?, failure: String?
    ) async {
        guard let environment, !Task.isCancelled else { return }
        let api = environment.api
        let prefs = environment.prefs
        let preferenceScope = environment.scope

        loadGeneration &+= 1
        let gen = loadGeneration

        let bonusTitleId = bonusTitleId
        var startPos = startPosition ?? 0
        if bonusTitleId == nil {
            startPos = startPosition ?? positions[item.id] ?? item.resumePositionSeconds
            positions[item.id] = startPos
            disc = nil
        }
        let isSameItem = self.item?.id == item.id
        self.item = item
        self.requestedSourceId = preferredSourceId
        self.sources = []
        self.activeSource = nil
        self.playSessionId = ""
        self.currentTime = startPos
        self.duration = bonusTitleId == nil ? item.durationSeconds : 0
        self.status = .loading
        self.diagnostics = OSMPlayerDiagnostics()
        self.autoSkipHistory = OSMAutoSkipHistory()
        self.liveChapters = nil
        danmaku.end()
        self.subtitleCues = []
        self.subtitleOffsetSeconds = 0
        self.subtitleOffsets = OSMSubtitleOffsets()
        self.offsetSubtitle = .off
        self.lockedAudioOrdinal = nil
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
            if pictureHeightSourceId != source.id {
                pictureHeightSourceId = source.id
                pictureHeight = 1
            }
            let approxDuration = bonusTitleId == nil
                ? Double(source.runTimeTicks ?? item.runTimeTicks ?? 0) / 10_000_000.0
                : disc?.titles.first { $0.id == bonusTitleId }?.duration ?? 0
            // Another version may be shorter than the position carried over.
            if approxDuration > 1 { startPos = min(startPos, approxDuration - 1) }

            let endpoint = try await api.currentEndpoint()
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            let token = await api.accessToken
            let userId = await api.userId
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            var (streamURL, headers) = try Self.stream(
                for: source, endpoint: endpoint, token: token, userId: userId, identity: api.identity
            )

            // Track numbers mean nothing in a version that had to stand in for the chosen one.
            let tracks = preferredSourceId == nil || preferredSourceId == source.id ? tracks : nil

            // Resolve per-season audio ordinal lock (`etkn-tv` contract), partitioned by account scope.
            let audioPick = await prefs.resolveAudioStreamIndex(
                source: source,
                seriesId: item.seriesId,
                seasonNumber: item.parentIndexNumber,
                scope: preferenceScope
            )
            if bonusTitleId == nil, let seriesId = item.seriesId, let season = item.parentIndexNumber {
                self.lockedAudioOrdinal = await prefs.lockedAudioOrdinal(
                    seriesId: seriesId, seasonNumber: season, scope: preferenceScope
                )
            }
            guard self.loadGeneration == gen, !Task.isCancelled else { return }

            // Collect external sidecar subtitles from OSM MediaStreams
            var externalSubs: [OSMExternalSubtitleRequest] = []
            var externalStreams: [OSMMediaStream] = []
            for stream in source.subtitleStreams where stream.isExternal && bonusTitleId == nil {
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

            let translationPlan = bonusTitleId == nil ? source.subtitleTranslation : nil
            let audioIndex = tracks?.audio ?? (bonusTitleId == nil ? audioPick.streamIndex : nil)
            let subtitle = tracks?.subtitle ?? (bonusTitleId == nil ? source.initialSubtitle(choice: subtitleChoice) : .off)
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
            self.subtitleOffsets = bonusTitleId == nil ? OSMSubtitleOffsets(source: source) : OSMSubtitleOffsets()
            self.offsetSubtitle = subtitle ?? .off
            self.subtitleOffsetSeconds = savedSubtitleOffset

            // The server only converts the film itself.
            if bonusTitleId == nil, failure != nil || Self.converts(source, at: quality) {
                let isNetworkLimited = failure == nil && !quality.isTranscoded
                let embedded = source.subtitleStreams.first { !$0.isExternal && .stream(index: $0.index) == subtitle }
                // The previous conversion may have to make room first, which its `Stopped` report does.
                await reportTask?.value
                guard self.loadGeneration == gen, !Task.isCancelled else { return }
                var refusal: String?
                do {
                    let request = OSMTranscodeRequest(
                        mediaSourceId: source.id,
                        playSessionId: playbackInfo.playSessionId,
                        quality: quality,
                        positionSeconds: startPos,
                        audioStreamIndex: audioIndex,
                        embeddedSubtitleIndex: embedded?.index,
                        networkLimited: isNetworkLimited ? source : nil
                    )
                    // On its own, so that a conversion that is no longer wanted is known and can be ended.
                    let answer = try await Task { try await api.requestTranscode(itemId: item.id, request: request) }.value
                    if let sessionId = answer.sessionId, let path = answer.directStreamUrl {
                        guard self.loadGeneration == gen, !Task.isCancelled else {
                            enqueueReport { await api.stopTranscode(sessionId: sessionId) }
                            return
                        }
                        self.transcode = OSMActiveTranscode(
                            sessionId: sessionId,
                            method: answer.method ?? "",
                            subtitleIndex: embedded?.index,
                            burnsSubtitle: embedded?.isBitmapSubtitle == true,
                            reason: request.reason,
                            output: answer.mediaSource
                        )
                        (streamURL, headers) = try Self.stream(
                            for: OSMMediaSource(id: source.id, directStreamUrl: path),
                            endpoint: endpoint, token: token, userId: userId, identity: api.identity
                        )
                    } else if answer.assistanceAllowed == false {
                        refusal = "服务器没有开启转码，正在播放原画。可在网页后台的媒体库设置中开启"
                    } else {
                        refusal = "原片不高于所选画质，直接播放原画"
                    }
                } catch {
                    if transcode != nil { throw error }
                    refusal = "无法转码，正在播放原画：\(error.localizedDescription)"
                }
                guard self.loadGeneration == gen, !Task.isCancelled else { return }
                if transcode != nil {
                    if failure != nil {
                        showToast("本机无法播放原画，已改用服务器转码", seconds: 5)
                    } else if isNetworkLimited, !isSameItem {
                        // Not again after a seek or another track, which also open the stream anew.
                        showToast("外网自动转码中，可在画质菜单切换原画", seconds: 4)
                    }
                    audioTracks = source.audioStreams.map {
                        OSMPlayerTrack(id: $0.index, title: $0.formattedLabel, language: $0.language, codec: $0.codec)
                    }
                    activeAudioTrackId = audioIndex
                    subtitleTracks = source.subtitleStreams.compactMap { stream in
                        let ordinal = externalStreams.firstIndex { $0.index == stream.index }
                        guard ordinal != nil || !stream.isExternal else { return nil }
                        return OSMPlayerTrack(
                            id: ordinal.map { AetherPlayerBackend.externalSubtitleTrackIDBase + $0 } ?? stream.index,
                            title: stream.formattedLabel,
                            language: stream.language,
                            codec: stream.codec,
                            isExternal: stream.isExternal
                        )
                    }
                    activeSubtitleTrackId = initialSubtitleTrackId
                } else if let failure {
                    failToOpen(failure)
                    return
                } else if let refusal {
                    showToast(refusal, seconds: 5)
                }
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
                initialAudioStreamIndex: audioIndex,
                initialSubtitleTrackId: initialSubtitleTrackId,
                suppressNativeSubtitles: autoEnableTranslation || subtitle == .off,
                blurayPlaylist: transcode == nil ? source.blurayPlaylist : nil,
                discTitleId: bonusTitleId,
                externalSubtitles: externalSubs,
                isTranscoded: transcode != nil
            )

            self.duration = approxDuration
            updateChapterLayout()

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

            if bonusTitleId == nil { danmaku.begin(itemId: item.id, playSessionId: playbackInfo.playSessionId) }

            backendLoadGeneration = gen
            backend.setVolume(1)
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
            reportStart(context: context)
            // Whatever the backend reported while loading was held back.
            if backendStatus != .idle { handleStatusUpdate(backendStatus) }
            guard bonusTitleId == nil else { return }
            if tracks?.audio == nil, audioPick.lockedOrdinalMissing, let lockedAudioOrdinal {
                showToast("本集没有第 \(lockedAudioOrdinal + 1) 条音轨，已改用默认音轨", seconds: 5)
            }
            if item.musicVideo == true, let api = api as? OSMAPIClient {
                musicAudio.begin(.init(
                    itemId: item.id, title: item.name, source: source, playSessionId: playbackInfo.playSessionId,
                    audioStreamIndex: audioIndex, api: api
                ))
            }
            followLiveChapters(itemId: item.id, mediaSourceId: source.id, api: api)

            let previews = try? await api.fetchPreviewThumbnails(itemId: item.id, mediaSourceId: source.id)
            guard self.loadGeneration == gen else { return }
            self.previewThumbnails = previews ?? nil
        } catch is CancellationError {
            // Navigation or retry superseded this load; do not surface as failure.
        } catch {
            guard self.loadGeneration == gen, !Task.isCancelled else { return }
            if backendLoadGeneration == gen, canConvertInstead {
                reopen(after: error.localizedDescription)
            } else {
                failToOpen(error.localizedDescription)
            }
        }
    }

    /// Automatic quality leaves an original this device fails to play to the server. That cannot convert disc images.
    private var canConvertInstead: Bool {
        quality == .auto && transcode == nil && activeSource?.isISO == false
    }

    private func failToOpen(_ message: String) {
        // The previous item may still be running, see `replacesItemInPlace`.
        backend?.stop()
        status = .failed(message)
    }

    /// Keeps the app from being suspended while it prepares playback in the background, until the result is called.
    static func beginBackgroundTime() -> () -> Void {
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
        if let index = musicVideos?.items.firstIndex(where: { $0.id == item.id }) {
            musicVideos?.select(index)
            if index > 0 { previousEpisode = musicVideos?.items[index - 1] }
            nextEpisode = nextMusicVideo ?? .loading
            nextLookup = Task { await lookUpNext(of: item) }
            return
        }
        guard item.type == "Episode" else { return }
        nextEpisode = .loading
        nextLookup = Task { await lookUpNext(of: item) }
        Task { await lookUpPrevious(of: item) }
    }

    /// `nil` when that depends on a page of the list that has not been loaded.
    private var nextMusicVideo: OSMNextEpisodeState? {
        guard let musicVideos else { return .some(.none) }
        let next = musicVideos.currentIndex + 1
        if musicVideos.items.indices.contains(next) { return .available(musicVideos.items[next]) }
        return musicVideos.hasMore ? nil : .some(.none)
    }

    private func lookUpNext(of item: OSMMediaItem) async {
        guard let api = environment?.api, self.item?.id == item.id else { return }
        if let musicVideos {
            if musicVideos.needsMore, let rest = musicVideos.rest, let api = api as? OSMAPIClient {
                let page = try? await api.fetchMusicTracks(rest.query, startIndex: rest.nextStart)
                // Another video may have asked for the same page meanwhile.
                if let page, self.musicVideos?.rest == rest { self.musicVideos?.appendPage(page) }
            }
            if self.item?.id == item.id { nextEpisode = nextMusicVideo ?? .failed }
            return
        }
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
        guard let api = environment?.api, let previous = try? await api.fetchPreviousEpisode(of: item),
              self.item?.id == item.id else { return }
        previousEpisode = previous
    }

    // MARK: - Chapters

    private func updateChapterLayout() {
        guard bonusTitleId == nil else { return }
        let chapters = liveChapters ?? activeSource?.chapters ?? item?.chapters ?? []
        let layout = OSMChapterLayout.resolve(chapters: chapters, duration: duration)
        if chapterLayout != layout { chapterLayout = layout }
    }

    /// Asks for commercials the server finds only while the video is playing.
    private func followLiveChapters(itemId: String, mediaSourceId: String, api: any OSMPlaybackSessionAPI) {
        let gen = loadGeneration
        liveChaptersTask?.cancel()
        liveChaptersTask = Task {
            var revision: Int64 = 0
            while !Task.isCancelled {
                if status.isPlaying {
                    do {
                        let live = try await api.fetchLiveChapters(itemId: itemId, mediaSourceId: mediaSourceId, revision: revision)
                        guard loadGeneration == gen, !Task.isCancelled else { return }
                        if live.isChanged, let chapters = live.chapters {
                            liveChapters = chapters
                            updateChapterLayout()
                        }
                        // The server starts counting again when it restarts.
                        revision = live.revision < revision ? 0 : live.revision
                    } catch OSMAPIError.httpError(statusCode: 404, _) {
                        return
                    } catch {
                        // Next time.
                    }
                }
                try? await Task.sleep(for: .seconds(Self.liveChaptersInterval))
            }
        }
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
        if bonusTitleId != nil, let feature = disc?.featureTitleId {
            playDiscTitle(feature)
            showToast("已回到正片", seconds: 2.5)
            return
        }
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
        launchNeighbor(episode)
    }

    private func updateUpNext() {
        guard status.isPlaying, bonusTitleId == nil else { return }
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
            // Music videos follow each other without being announced.
            if musicVideos == nil, upNextSeconds != seconds { upNextSeconds = seconds }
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
        guard !source.isISO, !Self.converts(source, at: quality),
              let stream = try? Self.stream(for: source, endpoint: endpoint, token: token, userId: userId, identity: api.identity) else { return }
        await backend.prewarm(url: stream.url, httpHeaders: stream.headers)
    }

    // MARK: - Transport Controls

    public func togglePlayPause() {
        if hasTranscodeExpired {
            reopen()
        } else if isRestoring {
            playsAfterRestore.toggle()
        } else if backend?.needsRestore == true {
            restoreAfterBackground(thenPlay: true)
        } else {
            backend?.togglePlayPause()
        }
    }

    public func play() {
        guard !hasTranscodeExpired else {
            reopen()
            return
        }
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
        guard activeReportContext != nil, !isRestoring, !hasTranscodeExpired, let backend, backend.needsRestore else { return }
        isRestoring = true
        playsAfterRestore = thenPlay
        trackChangesAfterRestore = []
        let gen = loadGeneration
        restoreTask = Task {
            let endBackgroundTime = Self.beginBackgroundTime()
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
        guard !hasTranscodeExpired else {
            reopen(at: clamped)
            return
        }
        seekGeneration &+= 1
        let generation = seekGeneration
        seekTarget = clamped
        lastTick = nil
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
        launch(item, sourceId: requestedSourceId, startPosition: target, bonusTitleId: bonusTitleId)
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
        isBoosted = active
        backend?.setRate(active ? 2 : playbackRate)
    }

    public func previewStill(at seconds: TimeInterval) async -> CGImage? {
        await aetherBackend?.scrubStill(at: seconds)
    }

    /// The server's preview closest to `seconds`.
    func serverPreview(at seconds: TimeInterval) async -> CGImage? {
        guard let api = environment?.api, let item, let activeSource, let frame = previewThumbnails?.frame(at: seconds),
              let data = try? await api.fetchPreviewThumbnail(itemId: item.id, mediaSourceId: activeSource.id, frame: frame),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public func endPreview() {
        Task { await aetherBackend?.releaseScrubStills() }
    }

    /// The engine knows no tracks while it rebuilds the video.
    private func changeTrack(_ change: @escaping () -> Void) {
        if isRestoring { trackChangesAfterRestore.append(change) } else { change() }
    }

    /// Chooses an audio track, for an episode also for the rest of its season.
    public func selectAudioTrack(id: Int) {
        musicAudio.deselect()
        // Save per-season audio ordinal lock (`etkn-tv` behavior), partitioned by account scope
        if bonusTitleId == nil, let item, let seriesId = item.seriesId, let season = item.parentIndexNumber,
           let ordinal = audioTracks.firstIndex(where: { $0.id == id }),
           let environment {
            lockedAudioOrdinal = ordinal
            Task {
                await environment.prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season, scope: environment.scope)
            }
        }
        changeAudioTrack(id: id)
    }

    /// Forgets the audio track chosen for the season and goes back to the user's default.
    public func unlockAudioTrack() {
        guard let item, let activeSource, let seriesId = item.seriesId, let season = item.parentIndexNumber,
              let environment else { return }
        lockedAudioOrdinal = nil
        let gen = loadGeneration
        Task {
            await environment.prefs.clearAudioOrdinalLock(seriesId: seriesId, seasonNumber: season, scope: environment.scope)
            let pick = await environment.prefs.resolveAudioStreamIndex(
                source: activeSource, seriesId: seriesId, seasonNumber: season, scope: environment.scope
            )
            guard loadGeneration == gen, let id = pick.streamIndex, id != activeAudioTrackId,
                  audioTracks.contains(where: { $0.id == id }) else { return }
            changeAudioTrack(id: id)
        }
    }

    private func changeAudioTrack(id: Int) {
        if transcode == nil {
            changeTrack { [backend] in backend?.selectAudioTrack(id: id) }
        } else if id != activeAudioTrackId {
            reopen(audio: id)
        }
    }

    public func enableSubtitleTranslation() {
        guard subtitleTranslation.isAvailable else { return }
        if let transcode, !transcode.covers(embeddedSubtitle: nil) {
            rememberSubtitle(.translation)
            reopen(subtitle: .translation)
            return
        }
        changeTrack { [backend] in backend?.selectSubtitleTrack(id: nil) }
        activeSubtitleTrackId = nil
        rememberSubtitle(.translation)
        subtitleTranslation.setEnabled(true)
        subtitleTranslation.updatePlaybackPosition(currentTime: currentTime, offsetSeconds: subtitleOffsetSeconds)
    }

    public func selectSubtitleTrack(id: Int?) {
        subtitleTranslation.setEnabled(false)
        rememberSubtitle(id: id)
        if let transcode {
            let embedded = id.flatMap { $0 < AetherPlayerBackend.externalSubtitleTrackIDBase ? $0 : nil }
            activeSubtitleTrackId = id
            subtitleMayHaveChanged()
            guard transcode.covers(embeddedSubtitle: embedded) else {
                reopen()
                return
            }
        }
        changeTrack { [backend] in backend?.selectSubtitleTrack(id: id) }
    }

    /// The engine only knows the name in the file; the server has a cleaned-up one.
    private func labeledLikeServer(_ track: OSMPlayerTrack, in streams: [OSMMediaStream]?) -> OSMPlayerTrack {
        guard bonusTitleId == nil, !track.isExternal,
              let stream = streams?.first(where: { !$0.isExternal && $0.index == track.id })
        else { return track }
        return OSMPlayerTrack(id: track.id, title: stream.formattedLabel, language: track.language, codec: track.codec)
    }

    private func rememberSubtitle(id: Int?) {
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
        guard bonusTitleId == nil, let item, let environment else { return }
        Task {
            await environment.prefs.setSubtitleChoice(choice, titleId: item.seriesId ?? item.id, scope: environment.scope)
        }
    }

    // MARK: - Subtitle Delay

    /// Whether the subtitle is on and drawn here rather than by the server as part of a converted stream.
    public var canAdjustSubtitleOffset: Bool {
        guard currentSubtitle != .off else { return false }
        guard transcode != nil, let activeSubtitleTrackId else { return true }
        return activeSubtitleTrackId >= AetherPlayerBackend.externalSubtitleTrackIDBase
    }

    /// Whether the server can keep the delay of the current subtitle.
    public var canSaveSubtitleOffset: Bool { subtitleOffsets.key(for: currentSubtitle) != nil }
    public var hasUnsavedSubtitleOffset: Bool { abs(subtitleOffsetSeconds - savedSubtitleOffset) > 0.0005 }

    private var savedSubtitleOffset: TimeInterval { Double(subtitleOffsets.milliseconds(for: offsetSubtitle)) / 1000 }

    /// Every subtitle has a delay of its own. Turning subtitles off leaves it alone: the engine also does that for a
    /// moment while it rebuilds the video.
    private func subtitleMayHaveChanged() {
        let subtitle = currentSubtitle
        guard subtitle != .off, subtitle != offsetSubtitle else { return }
        offsetSubtitle = subtitle
        setSubtitleOffset(savedSubtitleOffset)
    }

    private func setSubtitleOffset(_ seconds: TimeInterval) {
        guard seconds != subtitleOffsetSeconds else { return }
        subtitleOffsetSeconds = seconds
        subtitleTranslation.notifyOffsetChanged(seconds)
    }

    /// Tries out another delay. It lasts until the end of playback unless it is saved.
    public func adjustSubtitleOffset(deltaSeconds: TimeInterval) {
        let range = OSMSubtitleOffsets.range
        let milliseconds = Int(((subtitleOffsetSeconds + deltaSeconds) * 1000).rounded())
        setSubtitleOffset(Double(min(max(milliseconds, range.lowerBound), range.upperBound)) / 1000)
    }

    /// Goes back to the saved delay.
    public func discardSubtitleOffset() {
        setSubtitleOffset(savedSubtitleOffset)
    }

    /// Saves the current delay for everyone who plays this version with this subtitle.
    public func saveSubtitleOffset() async throws {
        let subtitle = currentSubtitle
        guard let api = environment?.api, let item, let source = activeSource,
              let key = subtitleOffsets.key(for: subtitle) else { return }
        let gen = loadGeneration
        let milliseconds = Int((subtitleOffsetSeconds * 1000).rounded())
        do {
            try await api.saveSubtitleOffset(
                itemId: item.id, mediaSourceId: source.id, subtitleKey: key, milliseconds: milliseconds,
                translationKey: subtitle == .translation ? source.subtitleTranslation?.key : nil
            )
            guard loadGeneration == gen else { return }
            subtitleOffsets.update([key: milliseconds])
        } catch OSMAPIError.httpError(statusCode: 409, let message) {
            // The subtitle is no longer the one this delay was meant for. Learn what there is now for another try.
            if loadGeneration == gen {
                discardSubtitleOffset()
                if let latest = try? await api.fetchPlaybackInfo(itemId: item.id).mediaSources.first(where: { $0.id == source.id }),
                   loadGeneration == gen {
                    subtitleOffsets = OSMSubtitleOffsets(source: latest, replacing: source)
                    discardSubtitleOffset()
                }
            }
            throw OSMAPIError.httpError(statusCode: 409, message: message)
        }
    }

    /// Takes over delays that were saved elsewhere in the meantime.
    public func refreshSubtitleOffsets() async {
        guard !subtitleOffsets.isEmpty, let api = environment?.api, let item, let source = activeSource else { return }
        let gen = loadGeneration
        let translationKey = currentSubtitle == .translation ? source.subtitleTranslation?.key : nil
        guard let latest = try? await api.fetchSubtitleOffsets(
            itemId: item.id, mediaSourceId: source.id, translationKey: translationKey
        ), loadGeneration == gen else { return }
        let isTryingOut = hasUnsavedSubtitleOffset
        subtitleOffsets.update(latest)
        if !isTryingOut { discardSubtitleOffset() }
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
        showToast(region.noticeLabel, seconds: 2.5)
        activeSkipRegion = nil
    }

    private func showToast(_ message: String, seconds: Double) {
        toastMessage = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.toastMessage == message { self?.toastMessage = nil }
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
        let unusedTranscode = transcode?.sessionId
        guard let pending = consumeActiveSessionAndStop(completed: completed, forNextItem: forNextItem) else {
            // Without a `Stopped` report to end it.
            if let unusedTranscode, let api = environment?.api {
                enqueueReport { await api.stopTranscode(sessionId: unusedTranscode) }
            }
            return
        }
        let onStopReported = onStopReported
        enqueueReport {
            let isDelivered = await pending.api.reportPlaybackStopped(pending.payload)
            await onStopReported?(isDelivered ? nil : pending.payload)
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
        musicAudio.end()
        restoreTask?.cancel()
        restoreTask = nil
        liveChaptersTask?.cancel()
        liveChaptersTask = nil
        isRestoring = false

        let pos = reportedPosition
        if let consumed, bonusTitleId == nil {
            positions[consumed.itemId] = completed || (duration > 0 && pos >= duration * 0.9) ? 0 : pos
        }
        seekGeneration &+= 1
        seekTarget = nil
        upNextSeconds = nil
        let reportedAudio = reportedAudioIndex
        let reportedSubtitle = bonusTitleId == nil ? reportedSubtitleIndex : nil

        transcode = nil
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
        autoSkipHistory = OSMAutoSkipHistory()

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
        if case .failed(let message) = newStatus, canConvertInstead {
            reopen(after: message)
            return
        }
        let changed = status != newStatus
        status = newStatus
        if changed {
            pausedSince = newStatus == .paused ? Date() : nil
            lastTick = nil
            musicAudio.update()
        }
        if newStatus == .paused, changed {
            reportProgress()
        }
    }

    private func handleTimeUpdate(time: TimeInterval, duration: TimeInterval) {
        guard activeReportContext != nil else { return }
        if duration > 0 && abs(duration - self.duration) > 0.5 {
            self.duration = duration
            updateChapterLayout()
        }

        // Until a seek lands, the clock still ticks at the old position.
        guard seekTarget == nil else { return }
        if status.isPlaying, time != currentTime { lastTick = Date() }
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
                if autoSkipHistory.shouldSkip(segment, at: time) {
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

    private var reportedPosition: TimeInterval {
        bonusTitleId == nil ? currentTime : item.flatMap { positions[$0.id] } ?? 0
    }

    private var reportedAudioIndex: Int? { bonusTitleId == nil ? activeAudioTrackId : nil }

    /// The server's stream index: external subtitles carry an engine-specific track id.
    private var reportedSubtitleIndex: Int? {
        if isSubtitleTranslationActive { return -2 }
        guard let id = activeSubtitleTrackId else { return nil }
        let ordinal = id - AetherPlayerBackend.externalSubtitleTrackIDBase
        return externalSubtitleStreams.indices.contains(ordinal) ? externalSubtitleStreams[ordinal].index : id
    }

    private func reportStart(context: ActiveReportContext) {
        guard !context.playSessionId.isEmpty else { return }
        lastProgressReportDate = Date()
        let payload = OSMPlaybackReportPayload(
            itemId: context.itemId,
            mediaSourceId: context.mediaSourceId,
            playSessionId: context.playSessionId,
            positionSeconds: reportedPosition,
            isPaused: false,
            audioStreamIndex: reportedAudioIndex,
            subtitleStreamIndex: bonusTitleId == nil ? reportedSubtitleIndex : nil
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
            positionSeconds: reportedPosition,
            isPaused: !status.isPlaying,
            audioStreamIndex: reportedAudioIndex,
            subtitleStreamIndex: bonusTitleId == nil ? reportedSubtitleIndex : nil
        )
        enqueueReport { await context.api.reportPlaybackProgress(payload) }
    }
}
