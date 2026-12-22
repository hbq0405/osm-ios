#if canImport(UIKit)
import AetherEngine
import AVKit
import Combine
import Observation
import UIKit

/// Picture in Picture for the engine's two ways of drawing: AVPlayer's own layer, or sample buffers it decoded itself.
@MainActor
@Observable
public final class OSMPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    public enum End: Sendable {
        /// The user closed the window.
        case closed
        /// The picture moved to another layer, and the window could not follow it.
        case pictureReplaced
    }

    public static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    public private(set) var isActive = false
    public private(set) var isPossible = false

    /// The window is open. `byUser` tells the button from leaving the app during playback.
    @ObservationIgnored public var onStart: ((_ byUser: Bool) -> Void)?
    /// The user wants the player page back.
    @ObservationIgnored public var onRestore: (() -> Void)?
    /// The window has closed without the page having been asked for.
    @ObservationIgnored public var onEnd: ((End) -> Void)?

    @ObservationIgnored private let engine: AetherEngine
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private weak var layer: CALayer?
    /// The system holds what it asks about playback only weakly.
    @ObservationIgnored private var softwareSource: SoftwarePiPSource?
    @ObservationIgnored private var replacement: Task<Void, Never>?
    @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored private var possibility: AnyCancellable?
    @ObservationIgnored private var startedByUser = false
    /// What closing means; `nil` while nobody has to be told.
    @ObservationIgnored private var pendingEnd: End? = .closed

    public init(backend: AetherPlayerBackend) {
        engine = backend.engine
        super.init()
        Publishers.Merge4(
            engine.$videoRoute.map { _ in }, engine.$softwarePiPSource.map { _ in },
            engine.$state.map { _ in }, engine.$duration.map { _ in }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.followLayer() }
        .store(in: &cancellables)
    }

    public func start() {
        startedByUser = true
        controller?.startPictureInPicture()
    }

    /// Brings the picture back without `onEnd`.
    public func stop() {
        guard isActive else { return }
        pendingEnd = nil
        controller?.stopPictureInPicture()
    }

    private func followLayer() {
        let source = engine.softwarePiPSource
        if source != nil { controller?.invalidatePlaybackState() }
        // Between two items there may be no layer; the window waits for the next one.
        guard let current: CALayer = source?.layer ?? engine.nativePlayerLayer, current !== layer else { return }
        if isActive {
            // The engine takes the window to be gone with the layer it has replaced.
            engine.pictureInPictureActive = true
            replaceContent(with: current)
            return
        }
        guard let content = contentSource(for: current) else { return }
        layer = current
        controller = AVPictureInPictureController(contentSource: content)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        possibility = controller?.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPossible = $0 }
    }

    /// Not the controller the engine offers for its own layer: that one closes the window with every item.
    private func contentSource(for layer: CALayer) -> AVPictureInPictureController.ContentSource? {
        if let source = engine.softwarePiPSource, source.layer === layer {
            softwareSource = source
            return .init(sampleBufferDisplayLayer: source.layer, playbackDelegate: source.playbackDelegate)
        }
        softwareSource = nil
        return (layer as? AVPlayerLayer).map { .init(playerLayer: $0) }
    }

    /// Hands the open window over to another layer. The system closes it if that has no picture yet.
    private func replaceContent(with next: CALayer) {
        replacement?.cancel()
        replacement = Task { [weak self] in
            for _ in 0..<150 where !Self.isReadyForDisplay(next) {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            guard let self, self.isActive, self.pendingEnd == .closed else { return }
            self.pendingEnd = .pictureReplaced
            guard Self.isReadyForDisplay(next), let content = self.contentSource(for: next) else {
                self.controller?.stopPictureInPicture()
                return
            }
            self.layer = next
            self.controller?.contentSource = content
            // Should the system refuse the new layer, it does so right away.
            try? await Task.sleep(for: .seconds(1))
            if self.isActive, self.pendingEnd == .pictureReplaced { self.pendingEnd = .closed }
        }
    }

    private static func isReadyForDisplay(_ layer: CALayer) -> Bool {
        (layer as? AVPlayerLayer)?.isReadyForDisplay ?? (layer as? AVSampleBufferDisplayLayer)?.isReadyForDisplay ?? false
    }

    private var isPictureInWindow: Bool {
        guard let layer else { return false }
        return sequence(first: layer, next: \.superlayer).contains { $0.delegate is UIWindow }
    }

    private func didEnd() {
        guard isActive else { return }
        isActive = false
        engine.pictureInPictureActive = false
        engine.setNativeSubtitleRendering(false)
        replacement?.cancel()
        let end = pendingEnd
        pendingEnd = .closed
        followLayer()
        if let end { onEnd?(end) }
    }

    // MARK: AVPictureInPictureControllerDelegate, always called on the main thread

    nonisolated public func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            pendingEnd = .closed
            engine.pictureInPictureActive = true
            engine.setNativeSubtitleRendering(true)
            isActive = true
        }
    }

    nonisolated public func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            onStart?(startedByUser)
            startedByUser = false
        }
    }

    nonisolated public func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        MainActor.assumeIsolated {
            startedByUser = false
            pendingEnd = nil
            didEnd()
        }
    }

    nonisolated public func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        nonisolated(unsafe) let completionHandler = completionHandler
        MainActor.assumeIsolated {
            pendingEnd = nil
            onRestore?()
            // The window flies back to the picture, which is only there once SwiftUI has built the page.
            Task {
                for _ in 0..<20 where !isPictureInWindow { try? await Task.sleep(for: .milliseconds(50)) }
                completionHandler(true)
            }
        }
    }

    nonisolated public func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { didEnd() }
    }
}
#endif
