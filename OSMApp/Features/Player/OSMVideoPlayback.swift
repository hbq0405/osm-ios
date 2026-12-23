import AVFoundation
import MediaPlayer
import Observation
import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// One launched video. Belongs to the app rather than to the player page, so that it goes on in Picture in Picture and
/// in the background, and the page can be closed and opened again over it.
@MainActor
@Observable
public final class OSMVideoPlayback: Identifiable, OSMNowPlayingOwner {
    let launch: OSMPlaybackLaunch
    let session = OSMPlayerSession()
    let zoom = OSMVideoZoom()
    let pictureInPicture: OSMPictureInPicture?

    public nonisolated let id: UUID

    @ObservationIgnored private unowned let appState: OSMAppState
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var artwork: (itemId: String, image: MPMediaItemArtwork?)?
    @ObservationIgnored private var published: (card: Card, time: TimeInterval, date: Date)?

    private struct Card: Equatable {
        let itemId: String
        let duration: TimeInterval
        let rate: Double
        let hasArtwork: Bool
        let buttons: OSMNowPlayingCenter.Buttons
    }

    init(launch: OSMPlaybackLaunch, appState: OSMAppState) {
        self.launch = launch
        id = launch.id
        self.appState = appState
        pictureInPicture = session.aetherBackend.flatMap { OSMPictureInPicture.isSupported ? OSMPictureInPicture(backend: $0) : nil }
        pictureInPicture?.onStart = { [weak self] byUser in
            if byUser, let self, self.isPagePresented { self.appState.activePlayback = nil }
        }
        pictureInPicture?.onRestore = { [weak self] in self?.presentPage() }
        pictureInPicture?.onEnd = { [weak self] end in
            guard let self else { return }
            switch end {
            case .closed: self.appState.closeVideo()
            case .pictureReplaced: self.presentPage()
            }
        }
    }

    private var isPagePresented: Bool { appState.activePlayback === self }

    func startIfNeeded() {
        guard !hasStarted, let api = appState.api else { return }
        hasStarted = true
        let sessionID = appState.sessionID
        let scope = appState.preferenceScope
        session.onStopReported = { [appState] unsent in
            if let unsent {
                appState.keepUnsentStop(OSMUnsentStop(payload: unsent), scope: scope)
            } else if appState.sessionID == sessionID {
                appState.userStateDidChange()
            }
        }
        session.onFinished = { [weak self] in self?.didFinish() }
        session.start(
            item: launch.item,
            api: api,
            prefs: appState.preferencesStore,
            preferenceScope: appState.preferenceScope,
            preferredSourceId: launch.preferredSourceId,
            tracks: launch.tracks,
            startFromBeginning: launch.startFromBeginning,
            knownPositions: appState.unsentStops.mapValues(\.resumeSeconds),
            musicVideos: launch.musicVideos,
            prefersMusicAudio: appState.preferences?.prefersMusicVideoAudio == true
        )
        follow()
    }

    /// The page has gone. Playback only outlives it in Picture in Picture.
    func pageDidClose() {
        guard !isPagePresented, pictureInPicture?.isActive != true else { return }
        appState.closeVideo(self)
    }

    /// Only for `OSMAppState.closeVideo`.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        pictureInPicture?.stop()
        session.stop()
        OSMNowPlayingCenter.shared.release(self)
    }

    private func presentPage() {
        guard !isClosed, !isPagePresented else { return }
        appState.dismissSheets()
        // The window flies back into the page, which has to be there by then.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { appState.activePlayback = self }
    }

    private func didFinish() {
        // There is nothing left to control, unless the page starts it again.
        OSMNowPlayingCenter.shared.release(self)
        guard let pictureInPicture, pictureInPicture.isActive else { return }
        if isPagePresented || session.nextEpisode != .none {
            // The page offers what to do next.
            pictureInPicture.stop()
            presentPage()
        } else {
            appState.closeVideo()
        }
    }

    // MARK: - Now Playing

    /// Runs again whenever something it has read changes.
    private func follow() {
        guard !isClosed else { return }
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func update() {
        let status = session.status
        // Not whenever it plays without owning the card: music that has just taken over is still waiting for the pause.
        let startsPlaying = status.isPlaying && !wasPlaying
        wasPlaying = status.isPlaying
        if startsPlaying, !OSMNowPlayingCenter.shared.isOwner(self) {
            appState.musicPlayer.yieldToVideo()
            OSMNowPlayingCenter.shared.claim(self)
            published = nil
        }
        if case .failed = status, pictureInPicture?.isActive == true {
            pictureInPicture?.stop()
            presentPage()
        }
        guard let item = session.item, status != .idle else { return }
        loadArtwork(of: item)

        let artwork = artwork?.itemId == item.id ? artwork?.image : nil
        let card = Card(
            itemId: item.id,
            duration: session.duration,
            rate: status.isPlaying ? Double(session.playbackRate) : 0,
            hasArtwork: artwork != nil,
            buttons: .init(next: session.nextEpisode.episode != nil, previous: session.previousEpisode != nil, skips: true)
        )
        // The system runs the clock itself between two updates.
        let time = session.currentTime
        if let published, published.card == card,
           abs(published.time + Date().timeIntervalSince(published.date) * card.rate - time) < 1.5 { return }
        published = (card, time, Date())

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.name,
            MPMediaItemPropertyPlaybackDuration: card.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: card.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(session.playbackRate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let series = item.seriesName {
            info[MPMediaItemPropertyArtist] = [series, item.episodeCodeLabel].compactMap { $0 }.joined(separator: " · ")
        }
        info[MPMediaItemPropertyArtwork] = artwork
        OSMNowPlayingCenter.shared.publish(info, buttons: card.buttons, by: self)
    }

    private func loadArtwork(of item: OSMMediaItem) {
        guard artwork?.itemId != item.id else { return }
        artwork = (item.id, nil)
        guard let url = appState.imageURL(for: item, maxWidth: 600) else { return }
        Task {
            guard let image = await OSMImagePipeline.image(for: url), artwork?.itemId == item.id else { return }
            artwork = (item.id, OSMNowPlayingCenter.artwork(image))
            update()
        }
    }

    func remotePlay() {
        // The system may have ended the audio session during the pause.
        try? AVAudioSession.sharedInstance().setActive(true)
        session.play()
    }

    func remotePause() { session.pause() }

    func remoteTogglePlayPause() {
        let isPlaying = session.isRestoring ? session.playsAfterRestore : session.status.isPlaying
        if isPlaying { remotePause() } else { remotePlay() }
    }

    func remoteNextTrack() {
        if let next = session.nextEpisode.episode { session.play(next) }
    }

    func remotePreviousTrack() {
        if let previous = session.previousEpisode { session.play(previous) }
    }

    func remoteSkip(by seconds: TimeInterval) { Task { await session.seekRelative(seconds) } }

    func remoteSeek(to seconds: TimeInterval) { Task { await session.seek(to: seconds) } }
}
