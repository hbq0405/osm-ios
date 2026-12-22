import MediaPlayer
import UIKit

/// Something the lock screen, Control Center and headphones can control.
@MainActor
protocol OSMNowPlayingOwner: AnyObject {
    func remotePlay()
    func remotePause()
    func remoteTogglePlayPause()
    func remoteNextTrack()
    func remotePreviousTrack()
    func remoteSkip(by seconds: TimeInterval)
    func remoteSeek(to seconds: TimeInterval)
}

/// The system's one Now Playing card and its buttons, shared by music and video: they belong to whichever started
/// playing last.
///
/// The engine could publish video itself, but takes its buttons away when it releases a paused video in the background.
/// Playing on from the lock screen would then do nothing.
@MainActor
final class OSMNowPlayingCenter {
    static let shared = OSMNowPlayingCenter()

    struct Buttons: Equatable {
        var next = false
        var previous = false
        var skips = false
    }

    private weak var owner: (any OSMNowPlayingOwner)?
    private let bridge = OSMRemoteCommandBridge()

    private init() {
        bridge.center = self
        bridge.register()
    }

    func isOwner(_ candidate: any OSMNowPlayingOwner) -> Bool { owner === candidate }

    func claim(_ newOwner: any OSMNowPlayingOwner) {
        guard owner !== newOwner else { return }
        owner = newOwner
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func release(_ oldOwner: any OSMNowPlayingOwner) {
        guard owner === oldOwner else { return }
        owner = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        OSMRemoteCommandBridge.enable(Buttons(), playing: false)
    }

    /// Ignored unless `publisher` owns the card.
    func publish(_ info: [String: Any], buttons: Buttons, by publisher: any OSMNowPlayingOwner) {
        guard owner === publisher else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        OSMRemoteCommandBridge.enable(buttons, playing: true)
    }

    fileprivate func forward(_ action: @MainActor (any OSMNowPlayingOwner) -> Void) {
        if let owner { action(owner) }
    }

    /// Built outside the main actor: MediaPlayer asks for the picture on a thread of its own.
    nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

/// Outside the main actor, because MediaPlayer delivers commands on a thread of its own.
private final class OSMRemoteCommandBridge: NSObject, @unchecked Sendable {
    @MainActor weak var center: OSMNowPlayingCenter?

    static let skipInterval: TimeInterval = 10

    func register() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget(self, action: #selector(play))
        commands.pauseCommand.addTarget(self, action: #selector(pause))
        commands.togglePlayPauseCommand.addTarget(self, action: #selector(togglePlayPause))
        commands.nextTrackCommand.addTarget(self, action: #selector(nextTrack))
        commands.previousTrackCommand.addTarget(self, action: #selector(previousTrack))
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        commands.skipForwardCommand.addTarget(self, action: #selector(skipForward))
        commands.skipBackwardCommand.addTarget(self, action: #selector(skipBackward))
        commands.changePlaybackPositionCommand.addTarget(self, action: #selector(changePosition))
    }

    static func enable(_ buttons: OSMNowPlayingCenter.Buttons, playing: Bool) {
        let commands = MPRemoteCommandCenter.shared()
        for command in [
            commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand, commands.changePlaybackPositionCommand
        ] { command.isEnabled = playing }
        commands.nextTrackCommand.isEnabled = buttons.next
        commands.previousTrackCommand.isEnabled = buttons.previous
        commands.skipForwardCommand.isEnabled = buttons.skips
        commands.skipBackwardCommand.isEnabled = buttons.skips
    }

    private func forward(_ action: @escaping @MainActor @Sendable (any OSMNowPlayingOwner) -> Void) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor in center?.forward(action) }
        return .success
    }

    @objc private func play(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus { forward { $0.remotePlay() } }
    @objc private func pause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus { forward { $0.remotePause() } }
    @objc private func togglePlayPause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        forward { $0.remoteTogglePlayPause() }
    }
    @objc private func nextTrack(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus { forward { $0.remoteNextTrack() } }
    @objc private func previousTrack(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        forward { $0.remotePreviousTrack() }
    }
    @objc private func skipForward(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        forward { $0.remoteSkip(by: Self.skipInterval) }
    }
    @objc private func skipBackward(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        forward { $0.remoteSkip(by: -Self.skipInterval) }
    }
    @objc private func changePosition(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let target = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
        return forward { $0.remoteSeek(to: target) }
    }
}
