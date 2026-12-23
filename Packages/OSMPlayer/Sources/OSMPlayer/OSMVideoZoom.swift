#if canImport(UIKit)
import AetherEngine
import Observation
import OSMCore
import SwiftUI
import UIKit

/// Zooms the picture with the system's own scroll view, so that pinching, moving and springing back feel the same as in
/// Photos. The gesture layer on top of the picture borrows the scroll view's recognizers through `attachGestures(to:)`.
@MainActor
@Observable
public final class OSMVideoZoom: NSObject, UIScrollViewDelegate {
    public private(set) var scale: CGFloat = 1
    public private(set) var isZoomed = false
    /// Keeps filling the screen across rotation and episodes of another shape.
    public private(set) var isFilling = false
    /// Whether black bars that are part of the video may leave the screen to make its picture larger.
    public var cropsBlackBars = true
    /// The picture in the coordinates of the video surface.
    public private(set) var pictureRect: CGRect?

    @ObservationIgnored fileprivate let scrollView = OSMZoomScrollView()
    @ObservationIgnored fileprivate let playerView = AetherPlayerView()
    @ObservationIgnored fileprivate weak var engine: AetherEngine?
    /// Pages showing the picture. For a moment there are two when the page is reopened while it is still closing.
    @ObservationIgnored fileprivate var pages = 0
    @ObservationIgnored private var geometry = OSMVideoZoomGeometry(container: .zero, video: .zero)
    @ObservationIgnored private var videoSize: CGSize = .zero
    @ObservationIgnored private var pictureHeight: CGFloat = 1
    @ObservationIgnored private var isPinching = false
    /// Last offset under `geometry`: on a size change the scroll view corrects its own before anyone can ask for it.
    @ObservationIgnored private var offset: CGPoint = .zero

    public override init() {
        super.init()
        scrollView.delegate = self
        scrollView.backgroundColor = .black
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.scrollsToTop = false
        // Moving never uncovers more than the picture has; only the scale itself springs back.
        scrollView.bounces = false
        scrollView.bouncesZoom = true
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = geometry.maximumScale
        // One finger belongs to scrubbing, brightness and volume.
        scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
        scrollView.addSubview(playerView)
        scrollView.onLayout = { [weak self] in self?.updateGeometry() }
    }

    public func attachGestures(to view: UIView) {
        view.addGestureRecognizer(scrollView.panGestureRecognizer)
        if let pinch = scrollView.pinchGestureRecognizer { view.addGestureRecognizer(pinch) }
    }

    public func setGesturesEnabled(_ enabled: Bool) {
        scrollView.panGestureRecognizer.isEnabled = enabled
        scrollView.pinchGestureRecognizer?.isEnabled = enabled
    }

    public func setFilling(_ fills: Bool) {
        isFilling = fills
        zoom(to: fills ? geometry.fillScale : geometry.restScale, center: CGPoint(x: 0.5, y: 0.5))
    }

    fileprivate func setVideo(size: CGSize, pictureHeight: CGFloat) {
        guard size != videoSize || pictureHeight != self.pictureHeight else { return }
        videoSize = size
        self.pictureHeight = pictureHeight
        updateGeometry()
    }

    /// Follows rotation, window size and picture shape, keeping the scale and the visible part of the picture.
    private func updateGeometry() {
        let updated = OSMVideoZoomGeometry(
            container: scrollView.bounds.size, video: videoSize, pictureHeight: pictureHeight
        )
        guard updated != geometry, updated.container.width > 0, updated.container.height > 0 else { return }
        let center = geometry.center(offset: offset, scale: scale)
        let target = isFilling ? updated.fillScale
            : isZoomed ? min(max(updated.restScale, scale), updated.maximumScale) : updated.restScale
        let isResized = updated.container != geometry.container || updated.fitted != geometry.fitted
        geometry = updated
        scrollView.maximumZoomScale = updated.maximumScale
        guard isResized else {
            // Only the bars were found or came back: grow or shrink in front of the viewer.
            scrollView.minimumZoomScale = updated.restScale
            zoom(to: target, center: center)
            return
        }
        scrollView.minimumZoomScale = 1
        scrollView.zoomScale = 1
        playerView.frame = CGRect(origin: .zero, size: updated.container)
        scrollView.contentSize = updated.container
        scrollView.zoomScale = target
        scrollView.minimumZoomScale = updated.restScale
        scrollView.contentOffset = updated.offset(center: center, scale: target)
        publish()
    }

    private func zoom(to target: CGFloat, center: CGPoint) {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { [self] in
            scrollView.zoomScale = target
            scrollView.setContentOffset(geometry.offset(center: center, scale: target), animated: false)
        }
        publish()
    }

    private func publish() {
        guard scrollView.bounds.size == geometry.container else { return }
        offset = scrollView.contentOffset
        let current = scrollView.zoomScale
        if scale != current { scale = current }
        let zoomed = current > geometry.restScale * 1.01
        if isZoomed != zoomed { isZoomed = zoomed }
        let rect = geometry.pictureRect(offset: offset, scale: current)
        if pictureRect != rect { pictureRect = rect }
    }

    // MARK: UIScrollViewDelegate

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? { playerView }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if let pinch = scrollView.pinchGestureRecognizer, pinch.state == .began || pinch.state == .changed {
            isPinching = true
            if isFilling { isFilling = false }
        }
        let inset = geometry.inset(scale: scrollView.zoomScale)
        scrollView.contentInset = UIEdgeInsets(top: inset.height, left: inset.width, bottom: inset.height, right: inset.width)
        publish()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) { publish() }

    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard isPinching else { return }
        isPinching = false
        let target = geometry.settledScale(scale)
        if target > geometry.restScale, target == geometry.fillScale {
            isFilling = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if target != scale {
            zoom(to: target, center: geometry.center(offset: scrollView.contentOffset, scale: scale))
        }
    }
}

private final class OSMZoomScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// The engine's picture, zoomed by `zoom`.
public struct OSMAetherVideoSurface: UIViewRepresentable {
    private let backend: AetherPlayerBackend
    private let zoom: OSMVideoZoom
    private let videoSize: CGSize
    private let pictureHeight: CGFloat

    public init(backend: AetherPlayerBackend, zoom: OSMVideoZoom, videoSize: CGSize, pictureHeight: CGFloat) {
        self.backend = backend
        self.zoom = zoom
        self.videoSize = videoSize
        self.pictureHeight = pictureHeight
    }

    public func makeCoordinator() -> OSMVideoZoom { zoom }

    public func makeUIView(context: Context) -> UIScrollView {
        zoom.engine = backend.engine
        zoom.pages += 1
        backend.engine.bind(view: zoom.playerView)
        return zoom.scrollView
    }

    public func updateUIView(_ uiView: UIScrollView, context: Context) {
        zoom.setVideo(size: videoSize, pictureHeight: zoom.cropsBlackBars ? pictureHeight : 1)
    }

    public static func dismantleUIView(_ uiView: UIScrollView, coordinator: OSMVideoZoom) {
        coordinator.pages -= 1
        // The Picture in Picture window shows this view's layer after the page is gone.
        guard coordinator.pages == 0, let engine = coordinator.engine, !engine.pictureInPictureActive else { return }
        engine.unbind(view: coordinator.playerView)
    }
}
#endif
