import AVFoundation
import Combine
import Foundation
import MediaPlayer
import Observation
import OSMCore
import OSMPlayer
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

/// Global `@MainActor` native audio player for OSM Music libraries.
/// Uses `AVPlayer` with `AVAudioSession(.playback)` for background & Lock Screen playback,
/// pins OSM `User-Agent` & `X-Emby-Token` headers for 115 302 direct-play, falls back to
/// server FLAC transcoding for codecs unsupported by `AVPlayer` (DSD/APE/WMA/DTS/OGG),
/// reports listen history to OSM, and loads synced LRC lyrics.
@MainActor
@Observable
public final class OSMMusicPlayerManager: OSMNowPlayingOwner {
    public private(set) var queue = OSMMusicQueue()
    public private(set) var isPlaying: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var errorMessage: String?
    public var playMode: OSMMusicPlayMode = .sequence

    public private(set) var lyrics: OSMParsedLyrics = .empty
    public private(set) var isLoadingLyrics: Bool = false
    public private(set) var lyricsError: String?
    public private(set) var audioSpecText: String = ""

    public var currentTrack: OSMMediaItem? { queue.current }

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
    /// Where the current song starts once it is loaded.
    private var resumePosition: TimeInterval = 0
    /// Loads further pages of the queue.
    private var queueTask: Task<Void, Never>?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var loadGeneration: UInt64 = 0
    private var activeContext: MusicPlaybackContext?
    private var lastProgressReportDate: Date = .distantPast
    private weak var appState: OSMAppState?

    /// Random order picks from what is loaded, so it loads this many songs of a list ahead.
    private static let shufflePool = 1000

    public init() {}

    /// `rest` is what the list still has on the server after `tracks`.
    public func play(
        track: OSMMediaItem,
        in tracks: [OSMMediaItem],
        rest: OSMMusicListRest? = nil,
        mode: OSMMusicPlayMode? = nil,
        appState: OSMAppState
    ) {
        self.appState = appState
        queueTask?.cancel()
        queueTask = nil
        queue = OSMMusicQueue(startingAt: track, in: tracks, rest: rest)
        resumePosition = 0
        if let mode {
            self.playMode = mode
        }
        loadCurrentTrack()
    }

    // MARK: - Queue

    public func selectQueueIndex(_ index: Int) {
        guard queue.items.indices.contains(index) else { return }
        queue.select(index)
        resumePosition = 0
        loadCurrentTrack()
    }

    /// Without the current song playback goes on with the one after it, or stays paused there.
    public func removeFromQueue(at index: Int) {
        let wasPlaying = isPlaying || isLoading
        let wasLast = index == queue.items.count - 1
        guard queue.remove(at: index) else {
            loadMoreIfNeeded()
            return
        }
        guard !queue.items.isEmpty else {
            stop()
            return
        }
        if wasLast, playMode == .loop { queue.select(0) }
        if wasPlaying, !wasLast || playMode == .loop || playMode == .shuffle {
            loadCurrentTrack()
        } else {
            resetForCurrentTrack()
            updateNowPlayingInfo()
        }
    }

    public func moveInQueue(from offsets: IndexSet, to target: Int) {
        queue.move(from: offsets, to: target)
        loadMoreIfNeeded()
    }

    func playlistLostItem(_ itemId: String, playlist key: String) { queue.playlistLostItem(itemId, playlist: key) }
    func playlistWasDeleted(_ key: String) { queue.playlistWasDeleted(key) }

    /// `force` is for the queue on screen, which shows more of the list than playback needs yet.
    public func loadMoreIfNeeded(force: Bool = false) {
        guard queueTask == nil, let appState, let api = appState.api else { return }
        func isNeeded() -> Bool {
            queue.needsMore || (playMode == .shuffle && queue.hasMore && queue.items.count < Self.shufflePool)
        }
        guard isNeeded() || (force && queue.hasMore) else { return }
        let sessionID = appState.sessionID
        queueTask = Task {
            repeat {
                guard let rest = queue.rest,
                      let page = try? await api.fetchMusicTracks(rest.query, startIndex: rest.nextStart),
                      !Task.isCancelled, appState.sessionID == sessionID else { break }
                // A song has been taken out of the playlist meanwhile: this page starts one too late.
                if queue.rest == rest { queue.appendPage(page) }
            } while isNeeded()
            if !Task.isCancelled { queueTask = nil }
        }
    }

    public func togglePlayPause() {
        guard let player, activeContext != nil else {
            if isAwaitingSong { cancelLoading() } else if currentTrack != nil { loadCurrentTrack() }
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

    /// There is nothing to pause yet. A song that has to be converted takes a while.
    private var isAwaitingSong: Bool { isLoading && player == nil }

    public func pause() {
        if isAwaitingSong { cancelLoading() }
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
        queueTask?.cancel()
        queueTask = nil

        consumeActiveContextAndReportStopped(positionSeconds: currentTime)
        teardownPlayer()

        queue = OSMMusicQueue()
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        errorMessage = nil
        lyrics = .empty
        lyricsError = nil
        audioSpecText = ""
        OSMNowPlayingCenter.shared.release(self)
    }

    // MARK: - Interruption

    /// Everything needed to go on later where the music is now.
    struct Snapshot {
        let queue: OSMMusicQueue
        let playMode: OSMMusicPlayMode
        let position: TimeInterval
        let wasPlaying: Bool
    }

    func snapshot() -> Snapshot? {
        currentTrack == nil ? nil : Snapshot(queue: queue, playMode: playMode, position: currentTime, wasPlaying: isPlaying || isLoading)
    }

    /// Without a snapshot there was no music, and there is none again.
    func restore(_ snapshot: Snapshot?) {
        stop()
        guard let snapshot else { return }
        queue = snapshot.queue
        playMode = snapshot.playMode
        resetForCurrentTrack()
        resumePosition = snapshot.position
        currentTime = snapshot.position
        if snapshot.wasPlaying { loadCurrentTrack() }
    }

    /// A video has been opened or has started to play, or the slideshow this music belongs to stands still.
    func yieldToVideo() {
        if isPlaying { pause() }
        // Would start by itself and pause the video.
        if isLoading { cancelLoading() }
    }

    /// The play button loads the track again.
    private func cancelLoading() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        consumeActiveContextAndReportStopped(positionSeconds: currentTime)
        teardownPlayer()
        isLoading = false
    }

    public func nextTrack(fromCompletion: Bool = false) {
        guard !queue.items.isEmpty else { return }
        if fromCompletion && playMode == .repeatOne {
            seek(to: 0)
            activateAudioSession()
            player?.play()
            isPlaying = true
            updateNowPlayingInfo()
            return
        }
        let count = queue.items.count
        if playMode == .shuffle && count > 1 {
            var next = Int.random(in: 0..<count)
            if next == queue.currentIndex {
                next = (queue.currentIndex + 1) % count
            }
            selectQueueIndex(next)
            return
        }
        let candidate = queue.currentIndex + 1
        if candidate < count {
            selectQueueIndex(candidate)
        } else if queue.hasMore {
            playNextPage(fromCompletion: fromCompletion)
        } else if playMode == .loop {
            selectQueueIndex(0)
        } else {
            endOfQueue()
        }
    }

    private func endOfQueue() {
        // Report playback stopped once and consume active context.
        let finalPos = duration > 0 ? duration : currentTime
        currentTime = finalPos
        isPlaying = false
        consumeActiveContextAndReportStopped(positionSeconds: finalPos)
        updateNowPlayingInfo()
    }

    /// The last loaded song is over before the page after it has arrived.
    private func playNextPage(fromCompletion: Bool) {
        loadMoreIfNeeded()
        let gen = loadGeneration
        let count = queue.items.count
        Task {
            await queueTask?.value
            guard loadGeneration == gen else { return }
            if queue.items.count > count || !queue.hasMore {
                nextTrack(fromCompletion: fromCompletion)
            } else {
                errorMessage = "后面的歌曲没有加载成功，请重试"
                if fromCompletion { endOfQueue() }
            }
        }
    }

    public func previousTrack() {
        guard !queue.items.isEmpty else { return }
        if currentTime > 4 {
            seek(to: 0)
            return
        }
        let candidate = queue.currentIndex - 1
        if candidate >= 0 {
            selectQueueIndex(candidate)
        } else if (playMode == .loop && !queue.hasMore) || (playMode == .shuffle && queue.items.count > 1) {
            selectQueueIndex(queue.items.count - 1)
        } else {
            seek(to: 0)
        }
    }

    public func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        currentTime = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        if player == nil { resumePosition = clamped }
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlayingInfo()
    }

    public func cyclePlayMode() {
        playMode = playMode.next
        loadMoreIfNeeded()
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

    /// Ends the song that was playing and shows the current one, not loaded yet. The play button loads it.
    private func resetForCurrentTrack() {
        loadGeneration &+= 1

        loadTask?.cancel()
        loadTask = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        nowPlayingArtwork = nil

        // Report previous track stopped synchronously consuming its snapshot before loading the next one.
        consumeActiveContextAndReportStopped(positionSeconds: currentTime)
        teardownPlayer()

        isLoading = false
        isPlaying = false
        errorMessage = nil
        currentTime = 0
        resumePosition = 0
        duration = currentTrack?.durationSeconds ?? 0
        lyrics = .empty
        lyricsError = nil
        audioSpecText = ""
        loadMoreIfNeeded()
    }

    private func loadCurrentTrack() {
        let start = resumePosition
        resetForCurrentTrack()
        resumePosition = start
        currentTime = start
        guard let track = currentTrack,
              let appState,
              let api = appState.api else { return }
        let gen = loadGeneration
        let expectedSessionId = appState.sessionID
        isLoading = true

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

                let needsFLAC = source.needsAudioConversion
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
                let playableURL = needsFLAC ? try await OSMSongAsset.download(from: streamURL, headers: headers) : streamURL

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

                self.startAVPlayer(url: playableURL, headers: headers, context: context)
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
        let playerItem = AVPlayerItem(asset: OSMSongAsset.asset(for: url, headers: headers))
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

        if resumePosition > 0 {
            avPlayer.seek(to: CMTime(seconds: resumePosition, preferredTimescale: 600))
            resumePosition = 0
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

                    let file = try await OSMSongAsset.download(from: flacURL, headers: headers)
                    self.startAVPlayer(url: file, headers: headers, context: fallbackContext)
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
        if let asset = player?.currentItem?.asset as? AVURLAsset { OSMSongAsset.delete(asset.url) }
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    public func reloadLyrics() {
        guard let context = activeContext else { return }
        loadLyrics(api: context.api, itemId: context.track.id, sourceId: context.source.id, loadID: loadGeneration)
    }

    private func loadLyrics(api: OSMAPIClient, itemId: String, sourceId: String, loadID: UInt64) {
        lyricsTask?.cancel()
        isLoadingLyrics = true
        lyricsError = nil
        lyrics = .empty
        lyricsTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    if let self, self.loadGeneration == loadID {
                        self.isLoadingLyrics = false
                    }
                }
            }
            let result: Result<OSMMusicLyricsResponse, Error>
            do {
                result = .success(try await api.fetchMusicLyrics(itemId: itemId, mediaSourceId: sourceId))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == loadID else { return }
                switch result {
                case .success(let response): self.lyrics = OSMParsedLyrics.parse(response.text)
                case .failure(let error): self.lyricsError = error.localizedDescription
                }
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
        // Everything that starts music comes through here.
        appState?.videoPlayback?.session.pause()
        OSMNowPlayingCenter.shared.claim(self)
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        #endif
    }

    func remotePlay() { if !isPlaying, !isAwaitingSong { togglePlayPause() } }
    func remotePause() { pause() }
    func remoteTogglePlayPause() { togglePlayPause() }
    func remoteNextTrack() { nextTrack() }
    func remotePreviousTrack() { previousTrack() }
    func remoteSkip(by seconds: TimeInterval) { seek(to: currentTime + seconds) }
    func remoteSeek(to seconds: TimeInterval) { seek(to: seconds) }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = track.name
        info[MPMediaItemPropertyArtist] = track.artists?.joined(separator: " / ") ?? track.albumArtist ?? ""
        info[MPMediaItemPropertyAlbumTitle] = track.album ?? ""
        info[MPMediaItemPropertyPlaybackDuration] = duration.isFinite ? duration : 0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime.isFinite ? currentTime : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPMediaItemPropertyArtwork] = nowPlayingArtwork
        OSMNowPlayingCenter.shared.publish(info, buttons: .init(next: true, previous: true), by: self)
    }

    private func loadNowPlayingArtwork(appState: OSMAppState, track: OSMMediaItem, loadID: UInt64, sessionID: UUID?) {
        #if os(iOS)
        guard let url = appState.imageURL(for: track, type: "Primary", maxWidth: 600) else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = UIImage(data: data),
                  image.size.width > 0, image.size.height > 0 else { return }
            let artwork = OSMNowPlayingCenter.artwork(image)
            await MainActor.run {
                guard let self,
                      self.loadGeneration == loadID,
                      self.appState?.sessionID == sessionID else { return }
                self.nowPlayingArtwork = artwork
                self.updateNowPlayingInfo()
            }
        }
        #endif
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
