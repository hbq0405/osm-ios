#if canImport(UIKit)
import OSMCore
import SwiftAssRenderer
import SwiftUI
import UIKit

/// ASS subtitles the way their author made them, over the full-screen video surface.
public struct OSMASSOverlay: UIViewRepresentable {
    private let session: OSMPlayerSession
    private let script: OSMASSScript
    private let cues: [OSMRenderedSubtitleCue]
    private let videoSize: CGSize
    private let pictureRect: CGRect?
    private let coveredBottom: CGFloat

    /// - Parameters:
    ///   - pictureRect: Where the zoomed picture is.
    ///   - coveredBottom: Height of the controls at the bottom of the screen.
    public init(session: OSMPlayerSession, script: OSMASSScript, pictureRect: CGRect?, coveredBottom: CGFloat) {
        self.session = session
        self.script = script
        self.pictureRect = pictureRect
        self.coveredBottom = coveredBottom
        cues = session.subtitleCues
        videoSize = session.videoPresentationSize
    }

    public func makeUIView(context: Context) -> OSMASSCanvas { OSMASSCanvas(session: session) }

    public func updateUIView(_ canvas: OSMASSCanvas, context: Context) {
        canvas.show(script, cues: cues, videoSize: videoSize, pictureRect: pictureRect, coveredBottom: coveredBottom)
    }
}

/// Asks the renderer for a new frame as long as something could have changed.
public final class OSMASSCanvas: UIView {
    /// More pixels cost a lot of time with moving signs and are hard to tell apart.
    private static let longestSide: CGFloat = 1920

    private let session: OSMPlayerSession
    private let imageLayer = CALayer()
    private var link: CADisplayLink?
    private var renderer: OSMASSRenderer?
    private var scriptId: UUID?
    private var lastCue: (count: Int, id: String?) = (0, nil)
    private var videoSize = CGSize.zero
    private var pictureRect: CGRect?
    private var coveredBottom: CGFloat = 0
    private var isDrawing = false
    /// What the last frame was drawn for, `nil` when it has to be drawn again.
    private var drawn: (time: TimeInterval, canvas: OSMASSRenderer.Canvas)?
    private var clock: (reported: TimeInterval, date: CFTimeInterval, shown: TimeInterval) = (-1, 0, 0)

    init(session: OSMPlayerSession) {
        self.session = session
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.addSublayer(imageLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func show(
        _ script: OSMASSScript,
        cues: [OSMRenderedSubtitleCue],
        videoSize: CGSize,
        pictureRect: CGRect?,
        coveredBottom: CGFloat
    ) {
        self.videoSize = videoSize
        self.pictureRect = pictureRect
        self.coveredBottom = coveredBottom
        if scriptId != script.id {
            scriptId = script.id
            renderer = OSMASSRenderer(script: script)
            lastCue = (0, nil)
            drawn = nil
        }
        if lastCue != (cues.count, cues.last?.id) {
            lastCue = (cues.count, cues.last?.id)
            renderer?.add(cues)
            drawn = nil
        }
    }

    @objc private func tick() {
        guard !isDrawing, let renderer, let canvas = currentCanvas() else { return }
        let time = currentTime()
        if let drawn, drawn.time == time, drawn.canvas == canvas { return }
        drawn = (time, canvas)
        isDrawing = true
        Task {
            let frame = await renderer.frame(at: time, on: canvas)
            isDrawing = false
            guard renderer === self.renderer, case .image(let image) = frame else { return }
            show(image, on: canvas)
        }
    }

    private func show(_ image: ProcessedImage?, on canvas: OSMASSRenderer.Canvas) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image?.image
        if let rect = image?.imageRect {
            imageLayer.frame = CGRect(
                x: canvas.visible.minX + rect.minX / canvas.scale,
                y: canvas.visible.minY + rect.minY / canvas.scale,
                width: rect.width / canvas.scale,
                height: rect.height / canvas.scale
            )
        }
        CATransaction.commit()
    }

    private func currentCanvas() -> OSMASSRenderer.Canvas? {
        let picture = pictureRect ?? OSMVideoZoomGeometry(container: bounds.size, video: videoSize).fitted
        let visible = picture.intersection(bounds)
        guard !visible.isEmpty else { return nil }
        return OSMASSRenderer.Canvas(
            picture: picture,
            visible: visible,
            videoSize: videoSize,
            covered: max(0, visible.maxY - (bounds.height - coveredBottom)),
            scale: min(traitCollection.displayScale, Self.longestSide / max(visible.width, visible.height))
        )
    }

    /// The session's clock moves about ten times a second, which would make moving signs stutter.
    private func currentTime() -> TimeInterval {
        let now = CACurrentMediaTime()
        if session.currentTime != clock.reported {
            clock.reported = session.currentTime
            clock.date = now
        }
        let elapsed = session.status.isPlaying ? min(now - clock.date, 0.25) * Double(session.playbackRate) : 0
        let time = clock.reported + elapsed
        // Not back again by the little the estimate was ahead.
        if time > clock.shown || time < clock.shown - 0.5 { clock.shown = time }
        return clock.shown - session.subtitleOffsetSeconds
    }
}
#endif
