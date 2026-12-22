import SwiftUI
import UIKit

/// Progress bar for seeking, used like `Slider`. Since iOS 26 the thumb glides on after the finger is lifted, and `Slider`
/// takes late steps of that for new drags, whose end may never be reported. Here a drag only starts under a finger and
/// always ends, once the thumb has come to rest.
struct OSMSeekSlider: UIViewRepresentable {
    @Binding var value: Double
    let upperBound: Double
    let tint: Color
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = AdjustableSlider()
        let coordinator = context.coordinator
        slider.addTarget(coordinator, action: #selector(Coordinator.valueChanged), for: .valueChanged)
        // Only watches the finger; the slider keeps handling the touch.
        let touch = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.touchChanged))
        touch.minimumPressDuration = 0
        touch.allowableMovement = .greatestFiniteMagnitude
        touch.cancelsTouchesInView = false
        touch.delegate = coordinator
        slider.addGestureRecognizer(touch)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        slider.isEnabled = context.environment.isEnabled
        slider.minimumTrackTintColor = UIColor(tint)
        slider.maximumValue = Float(upperBound)
        if !coordinator.isTouching, !coordinator.isEditing { slider.value = Float(value) }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        fileprivate var parent: OSMSeekSlider
        fileprivate private(set) var isTouching = false
        fileprivate private(set) var isEditing = false
        private var endTask: Task<Void, Never>?

        fileprivate init(_ parent: OSMSeekSlider) { self.parent = parent }

        @objc fileprivate func touchChanged(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                isTouching = true
                endTask?.cancel()
            case .ended, .cancelled, .failed:
                isTouching = false
                endWhenAtRest()
            default: break
            }
        }

        @objc fileprivate func valueChanged(_ slider: AdjustableSlider) {
            if !isEditing {
                guard isTouching || slider.isAdjusting else { return }
                isEditing = true
                parent.onEditingChanged(true)
            }
            parent.value = Double(slider.value)
            if !isTouching { endWhenAtRest() }
        }

        private func endWhenAtRest() {
            guard isEditing else { return }
            endTask?.cancel()
            endTask = Task {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                isEditing = false
                parent.onEditingChanged(false)
            }
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}

/// Tells VoiceOver's adjustments, which come without a touch, from the thumb gliding on.
private final class AdjustableSlider: UISlider {
    private(set) var isAdjusting = false

    override func accessibilityIncrement() {
        isAdjusting = true
        super.accessibilityIncrement()
        isAdjusting = false
    }

    override func accessibilityDecrement() {
        isAdjusting = true
        super.accessibilityDecrement()
        isAdjusting = false
    }
}
