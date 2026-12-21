import AVFoundation
import Combine
import Foundation
import MediaPlayer
import Observation
import OSMCore
#if os(iOS)
import UIKit
#endif

public enum OSMMusicPlayMode: String, CaseIterable, Sendable {
    case sequence
    case loop
    case repeatOne
    case shuffle

    public var label: String {
        switch self {
        case .sequence: return "顺序播放"
        case .loop: return "列表循环"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    public var icon: String {
        switch self {
        case .sequence: return "text.line.first.and.arrowtriangle.forward"
        case .loop: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    public var next: OSMMusicPlayMode {
        switch self {
        case .sequence: return .loop
        case .loop: return .repeatOne
        case .repeatOne: return .shuffle
        case .shuffle: return .sequence
        }
    }
}

/// Non-isolated bridge for `MPRemoteCommandCenter` so MediaRemote background callbacks
/// never trigger Swift 6 `@MainActor` executor assertions.
private final class OSMRemoteCommandBridge: NSObject, @unchecked Sendable {
    weak var manager: OSMMusicPlayerManager?

    init(manager: OSMMusicPlayerManager) {
        self.manager = manager
    }

    @objc func handlePlay(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak manager] in
            if manager?.isPlaying == false { manager?.togglePlayPause() }
        }
        return .success
    }

    @objc func handlePause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak manager] in
            manager?.pause()
        }
        return .success
    }

    @objc func handleTogglePlayPause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak manager] in
            manager?.togglePlayPause()
        }
        return .success
    }

    @objc func handleNextTrack(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak manager] in
            manager?.nextTrack()
        }
        return .success
    }

    @objc func handlePreviousTrack(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak manager] in
            manager?.previousTrack()
        }
        return .success
    }

    @objc func handleChangePlaybackPosition(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
            return .commandFailed
        }
        let target = posEvent.positionTime
        Task { @MainActor [weak manager] in
            manager?.seek(to: target)
        }
        return .success
    }
}

/// Global `@MainActor` native audio player for OSM Music libraries.
/// Uses `AVPlayer` with `AVAudioSession(.playback)` for background & Lock Screen playback,
/// pins OSM `User-Agent` & `X-Emby-Token` headers for 115 302 direct-play, falls back to
/// server FLAC transcoding for codecs unsupported by `AVPlayer` (DSD/APE/WMA/DTS/OGG),
/// reports listen history to OSM, and loads synced LRC lyrics.
@MainActor
@Observable
public final class OSMMusicPlayerManager {
    public private(set) var queue: [OSMMediaItem] = []
    public private(set) var currentIndex: Int = -1
    public private(set) var isPlaying: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var errorMessage: String?
    public var playMode: OSMMusicPlayMode = .sequence

    public private(set) var lyrics: OSMParsedLyrics = .empty
    public private(set) var isLoadingLyrics: Bool = false
    public private(set) var audioSpecText: String = ""

    public var currentTrack: OSMMediaItem? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    public var activeLyricIndex: Int? {
        lyrics.activeLineIndex(at: currentTime)
    }

    private struct MusicPlaybackContext {
        let loadID: UInt64
        let sessionID: UUID?
        let api: OSMAPIClient
        let track: OSMMediaItem
        let source: OSMMediaSource
        let playSessionId: String
        var hasReportedStart: Bool
        var usedFLACFallback: Bool
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusCancellable: AnyCancellable?
    private var endTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var remoteBridge: OSMRemoteCommandBridge?
    private var loadGeneration: UInt64 = 0
    private var activeContext: MusicPlaybackContext?
    private var lastProgressReportDate: Date = .distantPast
    private weak var appState: OSMAppState?

    public init() {}

    public func play(
        track: OSMMediaItem,
        in tracks: [OSMMediaItem],
        mode: OSMMusicPlayMode? = nil,
        appState: OSMAppState
    ) {
        self.appState = appState
        let audioItems = tracks.filter { $0.type == "Audio" }
        let finalQueue = audioItems.contains(where: { $0.id == track.id }) ? audioItems : [track]
        self.queue = finalQueue
        self.currentIndex = finalQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        if let mode {
            self.playMode = mode
        }
        configureRemoteCommandsIfNeeded()
        loadCurrentTrack()
    }

    public func selectQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadCurrentTrack()
    }

    public func togglePlayPause() {
        guard let player, activeContext != nil else {
            if currentTrack != nil { loadCurrentTrack() }
            return
        }
        if isPlaying {
            pause()
        } else {
            activateAudioSession()
            player.play()
            isPlaying = true
            updateNowPlayingInfo()
        }
    }

    public func pause() {
        player?.pause()
        isPlaying = false
        updateNowPlayingInfo()
        Task { await reportProgress(force: true) }
    }

    public func stop() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        artworkTask?.cancel()
        artworkTask = nil

        consumeActiveContextAndReportStopped(positionSeconds: currentTime)
        teardownPlayer()

        queue = []
        currentIndex = -1
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        errorMessage = nil
        lyrics = .empty
        audioSpecText = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    public func nextTrack(fromCompletion: Bool = false) {
        guard !queue.isEmpty else { return }
        if fromCompletion && playMode == .repeatOne {
            seek(to: 0)
            activateAudioSession()
            player?.play()
            isPlaying = true
            updateNowPlayingInfo()
            return
        }
        if playMode == .shuffle && queue.count > 1 {
            var next = Int.random(in: 0..<queue.count)
            if next == currentIndex {
                next = (currentIndex + 1) % queue.count
            }
            currentIndex = next
            loadCurrentTrack()
            return
        }
        let candidate = currentIndex + 1
        if candidate < queue.count {
            currentIndex = candidate
            loadCurrentTrack()
        } else if playMode == .loop {
            currentIndex = 0
            loadCurrentTrack()
        } else {
            // Reached end of sequential queue: report playback stopped once and consume active context.
            let finalPos = duration > 0 ? duration : currentTime
            currentTime = finalPos
            isPlaying = false
            consumeActiveContextAndReportStopped(positionSeconds: finalPos)
            updateNowPlayingInfo()
        }
    }

    public func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 4 {
            seek(to: 0)
            return
        }
        if playMode == .shuffle && queue.count > 1 {
            currentIndex = (currentIndex - 1 + queue.count) % queue.count
            loadCurrentTrack()
            return
        }
        let candidate = currentIndex - 1
        if candidate >= 0 {
            currentIndex = candidate
            loadCurrentTrack()
        } else if playMode == .loop {
            currentIndex = queue.count - 1
            loadCurrentTrack()
        } else {
            seek(to: 0)
        }
    }

    public func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlayingInfo()
    }

    public func cyclePlayMode() {
        playMode = playMode.next
    }

    // MARK: - Loading & Playback

    private func consumeActiveContextAndReportStopped(positionSeconds: TimeInterval) {
        guard let ctx = activeContext else { return }
        activeContext = nil
        guard ctx.hasReportedStart, !ctx.playSessionId.isEmpty else { return }
        let payload = OSMPlaybackReportPayload(
            itemId: ctx.track.id,
            mediaSourceId: ctx.source.id,
            playSessionId: ctx.playSessionId,
            positionSeconds: positionSeconds,
            isPaused: true
        )
        Task {
            await ctx.api.reportPlaybackStopped(payload)
        }
    }

    private func loadCurrentTrack() {
        loadGeneration &+= 1
        let gen = loadGeneration

        loadTask?.cancel()
        loadTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        artworkTask?.cancel()
        artworkTask = nil

        // Report previous track stopped synchronously consuming its snapshot before loading the next one.
        consumeActiveContextAndReportStopped(positionSeconds: currentTime)
        teardownPlayer()

        guard let track = currentTrack,
              let appState,
              let api = appState.api else { return }
        let expectedSessionId = appState.sessionID

        isLoading = true
        isPlaying = false
        errorMessage = nil
        currentTime = 0
        duration = track.durationSeconds
        lyrics = .empty
        audioSpecText = ""

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await api.fetchPlaybackInfo(itemId: track.id)
                guard !Task.isCancelled,
                      self.loadGeneration == gen,
                      self.appState?.sessionID == expectedSessionId else { return }

                guard let source = info.mediaSources.first else {
                    self.isLoading = false
                    self.errorMessage = "没有可播放的音频版本"
                    return
                }
                self.audioSpecText = Self.formatAudioSpecs(source: source)

                let needsFLAC = Self.requiresFLACTranscode(source: source)
                let endpoint = try await api.currentEndpoint()
                let token = await api.accessToken
                let userId = await api.userId
                guard !Task.isCancelled,
                      self.loadGeneration == gen,
                      self.appState?.sessionID == expectedSessionId else { return }

                let streamURL = try OSMPlaybackAddressResolver.audioStreamURL(
                    serverBaseURL: endpoint,
                    token: token,
                    userId: userId,
                    itemId: track.id,
                    source: source,
                    playSessionId: info.playSessionId,
                    forceFLAC: needsFLAC
                )
                let headers = OSMPlaybackAddressResolver.mediaRequestHeaders(
                    for: streamURL,
                    serverBaseURL: endpoint,
                    identity: api.identity,
                    token: token
                )
                guard !Task.isCancelled,
                      self.loadGeneration == gen,
                      self.appState?.sessionID == expectedSessionId else { return }

                let context = MusicPlaybackContext(
                    loadID: gen,
                    sessionID: expectedSessionId,
                    api: api,
                    track: track,
                    source: source,
                    playSessionId: info.playSessionId,
                    hasReportedStart: true,
                    usedFLACFallback: needsFLAC
                )
                self.activeContext = context

                self.startAVPlayer(url: streamURL, headers: headers, context: context)
                self.loadLyrics(api: api, itemId: track.id, sourceId: source.id, loadID: gen)
                self.loadNowPlayingArtwork(appState: appState, track: track, loadID: gen, sessionID: expectedSessionId)

                self.lastProgressReportDate = Date()
                await api.reportPlaybackStarted(
                    OSMPlaybackReportPayload(
                        itemId: track.id,
                        mediaSourceId: source.id,
                        playSessionId: info.playSessionId,
                        positionSeconds: 0,
                        isPaused: false
                    )
                )
            } catch is CancellationError {
                return
            } catch {
                guard self.loadGeneration == gen, self.appState?.sessionID == expectedSessionId else { return }
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func startAVPlayer(url: URL, headers: [String: String], context: MusicPlaybackContext) {
        guard self.loadGeneration == context.loadID,
              self.appState?.sessionID == context.sessionID else { return }

        teardownPlayer()
        activateAudioSession()
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let playerItem = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: playerItem)
        avPlayer.automaticallyWaitsToMinimizeStalling = true

        self.player = avPlayer

        // Use Combine publisher + receive(on: DispatchQueue.main) so KVO background callbacks
        // never violate Swift 6 @MainActor isolation assertions.
        statusCancellable = playerItem.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak playerItem] status in
                guard let self,
                      let playerItem,
                      self.loadGeneration == context.loadID,
                      self.player?.currentItem === playerItem else { return }
                switch status {
                case .readyToPlay:
                    self.isLoading = false
                    let dur = playerItem.duration.seconds
                    if dur.isFinite, dur > 0 {
                        self.duration = dur
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.handleAVPlayerFailure(context: context)
                default:
                    break
                }
            }

        timeObserver = Self.addPeriodicObserver(to: avPlayer) { [weak self] sec in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == context.loadID else { return }
                if sec.isFinite, sec >= 0 {
                    self.currentTime = sec
                }
                if let itemDur = self.player?.currentItem?.duration.seconds, itemDur.isFinite, itemDur > 0 {
                    self.duration = itemDur
                }
                let ratePlaying = (self.player?.rate ?? 0) > 0.01
                if ratePlaying != self.isPlaying {
                    self.isPlaying = ratePlaying
                    self.updateNowPlayingInfo()
                }
                if self.isPlaying && Date().timeIntervalSince(self.lastProgressReportDate) >= 10 {
                    Task { await self.reportProgress(force: false) }
                }
            }
        }

        // Stay attached to `playerItem` across repeatOne cycles until track changes or teardown cancels it.
        endTask = Task { [weak self, weak playerItem] in
            guard let playerItem else { return }
            for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: playerItem) {
                guard let self,
                      !Task.isCancelled,
                      self.loadGeneration == context.loadID,
                      self.player?.currentItem === playerItem else { break }
                self.nextTrack(fromCompletion: true)
                if self.player?.currentItem !== playerItem {
                    break
                }
            }
        }

        avPlayer.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    private nonisolated static func addPeriodicObserver(
        to avPlayer: AVPlayer,
        onTick: @escaping @Sendable (Double) -> Void
    ) -> Any {
        let interval = CMTime(seconds: 0.4, preferredTimescale: 600)
        return avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { cmTime in
            onTick(cmTime.seconds)
        }
    }

    private func handleAVPlayerFailure(context: MusicPlaybackContext) {
        guard self.loadGeneration == context.loadID,
              self.appState?.sessionID == context.sessionID else { return }

        if !context.usedFLACFallback {
            var fallbackContext = context
            fallbackContext.usedFLACFallback = true
            self.activeContext = fallbackContext

            teardownPlayer()
            isLoading = true
            isPlaying = false

            // Track FLAC fallback inside the same cancellable `loadTask` so track skips, stop(),
            // or account switches always cancel and invalidate it cleanly.
            loadTask?.cancel()
            loadTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let endpoint = try await fallbackContext.api.currentEndpoint()
                    let token = await fallbackContext.api.accessToken
                    let userId = await fallbackContext.api.userId
                    guard !Task.isCancelled,
                          self.loadGeneration == fallbackContext.loadID,
                          self.appState?.sessionID == fallbackContext.sessionID else { return }

                    let flacURL = try OSMPlaybackAddressResolver.audioStreamURL(
                        serverBaseURL: endpoint,
                        token: token,
                        userId: userId,
                        itemId: fallbackContext.track.id,
                        source: fallbackContext.source,
                        playSessionId: fallbackContext.playSessionId,
                        forceFLAC: true
                    )
                    let headers = OSMPlaybackAddressResolver.mediaRequestHeaders(
                        for: flacURL,
                        serverBaseURL: endpoint,
                        identity: fallbackContext.api.identity,
                        token: token
                    )
                    guard !Task.isCancelled,
                          self.loadGeneration == fallbackContext.loadID,
                          self.appState?.sessionID == fallbackContext.sessionID else { return }

                    self.startAVPlayer(url: flacURL, headers: headers, context: fallbackContext)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.loadGeneration == fallbackContext.loadID,
                          self.appState?.sessionID == fallbackContext.sessionID else { return }
                    self.isLoading = false
                    self.isPlaying = false
                    self.errorMessage = "音频播放失败，请重试"
                }
            }
        } else {
            isLoading = false
            isPlaying = false
            errorMessage = "音频加载失败，请重试"
        }
    }

    private func teardownPlayer() {
        if let obs = timeObserver, let player {
            player.removeTimeObserver(obs)
        }
        timeObserver = nil
        endTask?.cancel()
        endTask = nil
        statusCancellable?.cancel()
        statusCancellable = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    private func loadLyrics(api: OSMAPIClient, itemId: String, sourceId: String, loadID: UInt64) {
        lyricsTask?.cancel()
        isLoadingLyrics = true
        lyrics = .empty
        lyricsTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    if let self, self.loadGeneration == loadID {
                        self.isLoadingLyrics = false
                    }
                }
            }
            guard let resp = try? await api.fetchMusicLyrics(itemId: itemId, mediaSourceId: sourceId),
                  !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == loadID else { return }
                self.lyrics = OSMParsedLyrics.parse(resp.text)
            }
        }
    }

    private func reportProgress(force: Bool) async {
        guard let ctx = activeContext, ctx.hasReportedStart, !ctx.playSessionId.isEmpty else {
            return
        }
        if !force && Date().timeIntervalSince(lastProgressReportDate) < 9 { return }
        lastProgressReportDate = Date()
        await ctx.api.reportPlaybackProgress(
            OSMPlaybackReportPayload(
                itemId: ctx.track.id,
                mediaSourceId: ctx.source.id,
                playSessionId: ctx.playSessionId,
                positionSeconds: currentTime,
                isPaused: !isPlaying
            )
        )
    }

    // MARK: - Audio Session & Lock Screen Now Playing

    private func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        #endif
    }

    private func configureRemoteCommandsIfNeeded() {
        guard remoteBridge == nil else { return }
        let bridge = OSMRemoteCommandBridge(manager: self)
        self.remoteBridge = bridge
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handlePlay(_:)))

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handlePause(_:)))

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handleTogglePlayPause(_:)))

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handleNextTrack(_:)))

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handlePreviousTrack(_:)))

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget(bridge, action: #selector(OSMRemoteCommandBridge.handleChangePlaybackPosition(_:)))
    }

    private func updateNowPlayingInfo(artwork: MPMediaItemArtwork? = nil) {
        guard let track = currentTrack else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = track.name
        info[MPMediaItemPropertyArtist] = track.artists?.joined(separator: " / ") ?? track.albumArtist ?? ""
        info[MPMediaItemPropertyAlbumTitle] = track.album ?? ""
        info[MPMediaItemPropertyPlaybackDuration] = duration.isFinite ? duration : 0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime.isFinite ? currentTime : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadNowPlayingArtwork(appState: OSMAppState, track: OSMMediaItem, loadID: UInt64, sessionID: UUID?) {
        #if os(iOS)
        guard let url = appState.imageURL(for: track, type: "Primary", maxWidth: 600) else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = UIImage(data: data),
                  image.size.width > 0, image.size.height > 0 else { return }
            let artwork = Self.makeMediaArtwork(from: image)
            await MainActor.run {
                guard let self,
                      self.loadGeneration == loadID,
                      self.appState?.sessionID == sessionID else { return }
                self.updateNowPlayingInfo(artwork: artwork)
            }
        }
        #endif
    }

    #if os(iOS)
    /// Constructed in a `nonisolated` context so MediaPlayer's background XPC thread can safely
    /// invoke the image provider block without hitting Swift 6 `@MainActor` assertions.
    private nonisolated static func makeMediaArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    #endif

    private static func requiresFLACTranscode(source: OSMMediaSource) -> Bool {
        let codec = (source.audioStreams.first?.codec ?? "").lowercased()
        let container = (source.container ?? "").lowercased()
        if codec.hasPrefix("dsd_") || ["dff", "dsdiff", "dsf"].contains(container) {
            return true
        }
        let unsupported = ["dts", "ape", "wmav1", "wmav2", "wmapro", "wmalossless", "vorbis", "opus", "wavpack", "wv"]
        return unsupported.contains(codec) || ["ape", "wma", "ogg", "opus", "wv"].contains(container)
    }

    private static func formatAudioSpecs(source: OSMMediaSource) -> String {
        let stream = source.audioStreams.first
        let rawCodec = (stream?.codec ?? source.container ?? "").uppercased()
        let codec = rawCodec == "STRM" ? "" : rawCodec
        var parts: [String] = []
        if !codec.isEmpty { parts.append(codec) }
        if let bd = stream?.bitDepth, bd > 0 { parts.append("\(bd)bit") }
        if let sr = stream?.sampleRate, sr > 0 {
            let khz = Double(sr) / 1000.0
            parts.append(khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))kHz" : String(format: "%.1fkHz", khz))
        } else if let br = stream?.bitRate ?? source.bitrate, br > 0 {
            parts.append("\(Int(round(Double(br) / 1000.0))) kbps")
        }
        return parts.joined(separator: " · ")
    }
}
