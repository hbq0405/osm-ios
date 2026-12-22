import AVFoundation
import MediaPlayer
import OSMCore
import SwiftUI
import UIKit

enum OSMPlayerGestureEvent {
    enum Level { case brightness, volume }
    enum ScrubPhase { case began, moved, ended, cancelled }

    case singleTap
    case togglePlayback
    case seek(forward: Bool, taps: Int)
    case speedBoost(Bool)
    /// `offset` is the horizontal travel as a fraction of the screen width.
    case scrub(ScrubPhase, offset: Double)
    case level(Level, value: Double)
    case levelEnded
    case fillScreen(Bool)
}

/// UIKit-backed gesture layer below the player controls. Buttons, the progress bar and sheets sit above it and
/// therefore always win. While `isLocked` only a single tap gets through.
struct OSMPlayerGestureOverlay: UIViewRepresentable {
    let isLocked: Bool
    let onEvent: (OSMPlayerGestureEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleLongPress))
        longPress.minimumPressDuration = 0.5
        longPress.allowableMovement = 20
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap))
        tap.require(toFail: longPress)
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePinch))
        for recognizer in [longPress, tap, pan, pinch] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }

        // The only public way to set the system volume; it also keeps the system volume HUD away.
        coordinator.volumeView.frame = CGRect(x: -200, y: -200, width: 100, height: 40)
        coordinator.volumeView.isAccessibilityElement = false
        coordinator.volumeView.accessibilityElementsHidden = true
        view.addSubview(coordinator.volumeView)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.overlay = self
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.singleTapTask?.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum PanMode {
            case scrub
            case level(OSMPlayerGestureEvent.Level, start: Double)
        }

        var overlay: OSMPlayerGestureOverlay
        let volumeView = MPVolumeView()
        var singleTapTask: Task<Void, Never>?
        private var taps = OSMPlayerTapInterpreter()
        private var panMode: PanMode?

        init(_ overlay: OSMPlayerGestureOverlay) {
            self.overlay = overlay
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            if overlay.isLocked { return recognizer is UITapGestureRecognizer }
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            panMode = panMode(for: pan, in: view)
            return panMode != nil
        }

        private func panMode(for pan: UIPanGestureRecognizer, in view: UIView) -> PanMode? {
            let location = pan.location(in: view), translation = pan.translation(in: view), velocity = pan.velocity(in: view)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            // Leave the screen edges to the system: Notification Center, Control Center and the home gesture.
            let insets = view.safeAreaInsets
            let usable = view.bounds.inset(by: UIEdgeInsets(
                top: max(insets.top, 30), left: 16, bottom: max(insets.bottom, 30), right: 16
            ))
            guard usable.contains(start) else { return nil }
            if abs(velocity.x) > abs(velocity.y) { return .scrub }
            if start.x < view.bounds.width * 0.25 {
                return .level(.brightness, start: Double(view.window?.screen.brightness ?? 0.5))
            }
            if start.x > view.bounds.width * 0.75 {
                return .level(.volume, start: Double(AVAudioSession.sharedInstance().outputVolume))
            }
            return nil
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            singleTapTask?.cancel()
            guard !overlay.isLocked else {
                overlay.onEvent(.singleTap)
                return
            }
            let x = recognizer.location(in: view).x / max(1, view.bounds.width)
            let zone: OSMPlayerTapInterpreter.Zone = x < 0.35 ? .left : x > 0.65 ? .right : .center
            switch taps.tap(zone, at: ProcessInfo.processInfo.systemUptime) {
            case .awaitSecondTap:
                singleTapTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(OSMPlayerTapInterpreter.doubleTapInterval))
                    guard !Task.isCancelled else { return }
                    self?.overlay.onEvent(.singleTap)
                }
            case .togglePlayback:
                overlay.onEvent(.togglePlayback)
            case .seek(let forward, let count):
                overlay.onEvent(.seek(forward: forward, taps: count))
            }
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: overlay.onEvent(.speedBoost(true))
            case .ended, .cancelled, .failed: overlay.onEvent(.speedBoost(false))
            default: break
            }
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, let panMode else { return }
            let translation = recognizer.translation(in: view)
            switch panMode {
            case .scrub:
                let offset = translation.x / max(1, view.bounds.width)
                switch recognizer.state {
                case .began: overlay.onEvent(.scrub(.began, offset: offset))
                case .changed: overlay.onEvent(.scrub(.moved, offset: offset))
                case .ended: overlay.onEvent(.scrub(.ended, offset: offset))
                default: overlay.onEvent(.scrub(.cancelled, offset: offset))
                }
            case .level(let level, let start):
                guard recognizer.state == .began || recognizer.state == .changed else {
                    overlay.onEvent(.levelEnded)
                    return
                }
                let value = min(1, max(0, start - translation.y / max(1, view.bounds.height * 0.6)))
                switch level {
                case .brightness:
                    view.window?.screen.brightness = value
                case .volume:
                    volumeView.subviews.lazy.compactMap { $0 as? UISlider }.first?.value = Float(value)
                }
                overlay.onEvent(.level(level, value: value))
            }
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            if recognizer.scale > 1.1 {
                overlay.onEvent(.fillScreen(true))
            } else if recognizer.scale < 0.9 {
                overlay.onEvent(.fillScreen(false))
            }
        }
    }
}
