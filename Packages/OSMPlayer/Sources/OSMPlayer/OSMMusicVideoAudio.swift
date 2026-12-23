import AVFoundation
import Foundation
import Observation
import OSMCore

/// Plays the song a music video belongs to in place of the video's own sound. The video keeps the clock and the song
/// follows it; wherever the song has no part, or does not keep up, the video is heard.
@MainActor
@Observable
public final class OSMMusicVideoAudio {
    /// The server knows the song.
    public private(set) var isAvailable = false
    public private(set) var isSelected = false
    /// The song is what is being heard right now.
    public private(set) var isAudible = false
    /// Why the video's own sound is back.
    public private(set) var failure: String?

    struct Video {
        let itemId: String
        let title: String
        let source: OSMMediaSource
        let playSessionId: String
        let audioStreamIndex: Int?
        let api: OSMAPIClient
    }

    struct Clock {
        let time: TimeInterval
        let rate: Float
        let isPlaying: Bool
    }

    /// Set by the session, to follow the video and to silence it.
    @ObservationIgnored var clock: () -> Clock = { Clock(time: 0, rate: 1, isPlaying: false) }
    @ObservationIgnored var setVideoVolume: (Float) -> Void = { _ in }
    /// The account's preference, then what was last chosen, for the videos that follow.
    @ObservationIgnored var isWanted = false

    /// Up to this difference the song and the video count as the same recording from start to end.
    private static let sameLength: TimeInterval = 0.35
    /// The server compares one pair of files at a time and may have to download them first.
    private static let alignmentPatience: TimeInterval = 90
    private static let tick: TimeInterval = 0.1

    private var video: Video?
    private var trackId: String?
    private var segments: [OSMMusicVideoSync.Segment] = []
    private var player: AVPlayer?
    private var stream: Stream?
    private var isSeeking = false
    private var lookup: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var follower: Task<Void, Never>?

    private struct Stream {
        let url: URL
        let headers: [String: String]
    }

    // MARK: - Selection

    func begin(_ video: Video) {
        end()
        self.video = video
        lookup = Task {
            guard let trackId = try? await video.api.fetchRelatedMusicTrack(videoId: video.itemId, title: video.title),
                  !Task.isCancelled else { return }
            self.trackId = trackId
            isAvailable = true
            if isWanted { prepareSong() }
        }
    }

    public func select() {
        isWanted = true
        prepareSong()
    }

    /// Back to the video's own sound.
    public func deselect() {
        isWanted = false
        failure = nil
        release()
    }

    /// Leaves the video silent if it was: it may run on until the next one takes its place.
    func end() {
        lookup?.cancel()
        lookup = nil
        player?.volume = 0
        isAudible = false
        release()
        video = nil
        trackId = nil
        isAvailable = false
        failure = nil
    }

    private func release() {
        preparation?.cancel()
        preparation = nil
        follower?.cancel()
        follower = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let stream { OSMSongAsset.delete(stream.url) }
        stream = nil
        segments = []
        // A search still under way belongs to the player that is gone and will not report back.
        isSeeking = false
        isSelected = false
        setAudible(false)
    }

    private func fallBack(_ reason: String) {
        release()
        failure = reason
    }

    // MARK: - Preparation

    private func prepareSong() {
        guard let video, let trackId, !isSelected else { return }
        isSelected = true
        failure = nil
        preparation = Task {
            do {
                let info = try await video.api.fetchPlaybackInfo(itemId: trackId, playSessionId: video.playSessionId)
                guard let source = info.mediaSources.first else { throw OSMAPIError.transportError("没有可播放的歌曲文件") }
                let segments = try await segments(of: source, trackId: trackId, video: video)
                try Task.checkCancellation()
                guard !segments.isEmpty else {
                    fallBack("歌曲和这个 MV 对不上，正在播放 MV 原声")
                    return
                }
                let stream = try await stream(of: source, trackId: trackId, video: video)
                self.stream = stream
                self.segments = segments
                follow()
            } catch {
                if !Task.isCancelled { fallBack("音乐原声没有加载成功，正在播放 MV 原声") }
            }
        }
    }

    private func stream(of source: OSMMediaSource, trackId: String, video: Video) async throws -> Stream {
        let endpoint = try await video.api.currentEndpoint()
        let token = await video.api.accessToken
        let isConverted = source.needsAudioConversion
        let url = try OSMPlaybackAddressResolver.audioStreamURL(
            serverBaseURL: endpoint, token: token, userId: await video.api.userId, itemId: trackId, source: source,
            playSessionId: video.playSessionId, forceFLAC: isConverted
        )
        let headers = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: url, serverBaseURL: endpoint, identity: video.api.identity, token: token
        )
        try Task.checkCancellation()
        return Stream(url: isConverted ? try await OSMSongAsset.download(from: url, headers: headers) : url, headers: headers)
    }

    private func segments(of source: OSMMediaSource, trackId: String, video: Video) async throws -> [OSMMusicVideoSync.Segment] {
        let songLength = Double(source.runTimeTicks ?? 0) / 10_000_000
        let videoLength = Double(video.source.runTimeTicks ?? 0) / 10_000_000
        if songLength > 0, videoLength > 0, abs(songLength - videoLength) <= Self.sameLength {
            return [.init(songStart: 0, songEnd: songLength, videoStart: 0)]
        }
        let deadline = Date() + Self.alignmentPatience
        while true {
            do {
                let sync = try await video.api.fetchMusicVideoSync(
                    trackId: trackId, videoId: video.itemId, title: video.title,
                    audioSourceId: source.id, videoSourceId: video.source.id, audioStreamIndex: video.audioStreamIndex
                )
                if !sync.isPending || Date() > deadline { return sync.segments }
            } catch OSMAPIError.httpError(statusCode: 503, _) where Date() < deadline {
                // Busy with another pair.
            }
            try await Task.sleep(for: .seconds(3))
        }
    }

    // MARK: - Following the Video

    private func follow() {
        let player = AVPlayer()
        player.volume = 0
        player.allowsExternalPlayback = false
        self.player = player
        follower = Task {
            while !Task.isCancelled {
                let start = Date()
                update()
                try? await Task.sleep(for: .seconds(Self.tick))
                // The app was busy, and the video's clock is as late as this is.
                if Date().timeIntervalSince(start) > Self.tick * 2 { try? await Task.sleep(for: .seconds(Self.tick)) }
            }
        }
    }

    /// Also called when the video starts or stops, rather than up to a tick later.
    func update() {
        guard let player, !isSeeking else { return }
        if player.currentItem?.status == .failed {
            fallBack("音乐原声没有加载成功，正在播放 MV 原声")
            return
        }
        let clock = clock()
        guard let target = segments.songPosition(at: clock.time) else {
            player.pause()
            setAudible(false)
            // Ready for when the song comes in.
            if let upcoming = segments.upcomingSongPosition(at: clock.time) { move(player, to: upcoming) }
            return
        }
        guard clock.isPlaying else {
            // What is heard stays the same, so that the other sound does not flash up when the video goes on.
            player.pause()
            // After a jump the song is there first.
            if player.currentItem == nil || abs(player.currentTime().seconds - target) > 0.3 { move(player, to: target) }
            return
        }
        guard let item = player.currentItem, item.status == .readyToPlay else {
            setAudible(false)
            if player.currentItem == nil { move(player, to: target) }
            return
        }
        // It would only fall further behind if it were moved on while it is still loading.
        let isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let position = player.currentTime().seconds
        switch OSMMusicVideoSync.step(lag: target - position, isAudible: isAudible) {
        case .jump where !isWaiting:
            player.pause()
            setAudible(false)
            move(player, to: target)
        case .wait:
            player.pause()
            setAudible(false)
        case .jump, .catchUp:
            setAudible(false)
            setRate(player, clock.rate * 1.5)
        case .inStep:
            // It takes a moment to start, for which the other sound would flash up.
            let isStarting = player.rate == 0 && isAudible
            setRate(player, clock.rate)
            if !isStarting { setAudible(player.timeControlStatus == .playing) }
        }
    }

    private func setRate(_ player: AVPlayer, _ rate: Float) {
        if player.rate != rate { player.rate = rate }
    }

    private func move(_ player: AVPlayer, to position: TimeInterval) {
        guard let stream else { return }
        if player.currentItem != nil, abs(player.currentTime().seconds - position) < 0.1 { return }
        if player.currentItem == nil {
            let item = AVPlayerItem(asset: OSMSongAsset.asset(for: stream.url, headers: stream.headers))
            // At another speed the song keeps its pitch.
            item.audioTimePitchAlgorithm = .timeDomain
            player.replaceCurrentItem(with: item)
        }
        guard position > 0.05 || player.currentTime().seconds > 0.05 else { return }
        isSeeking = true
        Task {
            _ = await player.seek(
                to: CMTime(seconds: position, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero
            )
            if self.player === player { isSeeking = false }
        }
    }

    private func setAudible(_ audible: Bool) {
        guard audible != isAudible else { return }
        isAudible = audible
        // Never both at once.
        if audible {
            setVideoVolume(0)
            player?.volume = 1
        } else {
            player?.volume = 0
            setVideoVolume(1)
        }
    }
}
