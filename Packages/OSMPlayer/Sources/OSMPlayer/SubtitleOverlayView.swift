import CoreGraphics
import SwiftUI

/// Renders text & bitmap (PGS / DVB / DVD) subtitles produced by `AetherEngine` aligned to the
/// actual on-screen video frame, with customizable scale, time offset, and safe-area clamping.
public struct OSMSubtitleOverlayView: View {
    public let cues: [OSMRenderedSubtitleCue]
    public let currentTime: TimeInterval
    public let offsetSeconds: TimeInterval
    public let scale: Double
    public let bottomPadding: CGFloat
    public let videoSize: CGSize
    public let fillsScreen: Bool

    public init(
        cues: [OSMRenderedSubtitleCue],
        currentTime: TimeInterval,
        offsetSeconds: TimeInterval = 0,
        scale: Double = 1.0,
        bottomPadding: CGFloat = 28,
        videoSize: CGSize = .zero,
        fillsScreen: Bool = false
    ) {
        self.cues = cues
        self.currentTime = currentTime
        self.offsetSeconds = offsetSeconds
        self.scale = scale
        self.bottomPadding = bottomPadding
        self.videoSize = videoSize
        self.fillsScreen = fillsScreen
    }

    private var activeCues: [OSMRenderedSubtitleCue] {
        let t = currentTime - offsetSeconds
        return cues.filter { t >= $0.startTime && t <= $0.endTime }
    }

    public var body: some View {
        GeometryReader { geo in
            let container = geo.size
            let videoRect = computeVideoRect(in: container)
            let bitmapCues = activeCues.compactMap { cue -> (String, CGImage, CGRect, CGSize)? in
                if case .bitmap(let image, let position, let canvasSize) = cue.content {
                    return (cue.id, image, position, canvasSize)
                }
                return nil
            }
            let textCues = activeCues.compactMap { cue -> (String, String)? in
                if case .text(let value) = cue.content {
                    return (cue.id, value)
                }
                return nil
            }

            ZStack(alignment: .topLeading) {
                ForEach(bitmapCues, id: \.0) { _, cgImage, position, canvasSize in
                    let rect = computeBitmapRect(
                        cgImage: cgImage,
                        position: position,
                        canvasSize: canvasSize,
                        videoRect: videoRect,
                        container: container
                    )
                    if rect.width > 0, rect.height > 0 {
                        Image(decorative: cgImage, scale: 1.0)
                            .interpolation(.high)
                            .resizable()
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }

                if !textCues.isEmpty {
                    let baseFontSize = max(14, min(22, videoRect.width * 0.032))
                    let fontSize = baseFontSize * CGFloat(max(0.6, min(1.8, scale)))
                    let maxTextWidth = max(200, min(videoRect.width, container.width) - 32)
                    let isPortrait = container.height > container.width

                    let textStack = VStack(spacing: 6) {
                        ForEach(textCues, id: \.0) { _, value in
                            Text(value)
                                .font(.system(size: fontSize, weight: .semibold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.95), radius: 1.5, x: 0, y: 1)
                                .shadow(color: .black.opacity(0.85), radius: 3, x: 0, y: 0)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .frame(maxWidth: maxTextWidth)

                    if isPortrait {
                        // In portrait, tuck text subtitles snugly right below the video frame
                        // (top-aligned at videoRect.maxY + 8) regardless of 1 or 2 lines.
                        let topOffset = min(videoRect.maxY + 8, max(16, container.height - max(bottomPadding, 44) - 60))
                        textStack
                            .padding(.top, topOffset)
                            .frame(width: container.width, height: container.height, alignment: .top)
                    } else {
                        let textBottomOffset = max(bottomPadding, 24)
                        textStack
                            .padding(.bottom, textBottomOffset)
                            .frame(width: container.width, height: container.height, alignment: .bottom)
                    }
                }
            }
            .frame(width: container.width, height: container.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func computeVideoRect(in container: CGSize) -> CGRect {
        guard container.width > 0, container.height > 0 else { return .zero }
        let effectiveVideo = (videoSize.width > 0 && videoSize.height > 0)
            ? videoSize
            : CGSize(width: 16, height: 9)
        let scales = [container.width / effectiveVideo.width, container.height / effectiveVideo.height]
        let videoScale = (fillsScreen ? scales.max() : scales.min()) ?? 1
        let w = effectiveVideo.width * videoScale
        let h = effectiveVideo.height * videoScale
        return CGRect(
            x: (container.width - w) / 2,
            y: (container.height - h) / 2,
            width: w,
            height: h
        )
    }

    /// Maps a PGS/DVB/DVD bitmap cue onto the on-screen video rect following AetherEngine's
    /// `SubtitleImage` contract (canvas width-aligned and center-anchored to the video rect).
    private func computeBitmapRect(
        cgImage: CGImage,
        position: CGRect,
        canvasSize: CGSize,
        videoRect: CGRect,
        container: CGSize
    ) -> CGRect {
        guard container.width > 0, container.height > 0, videoRect.width > 0, videoRect.height > 0 else {
            return .zero
        }

        let baseRect: CGRect
        if position.width > 0, position.height > 0 {
            if canvasSize.width > 0, canvasSize.height > 0 {
                let canvasScale = videoRect.width / canvasSize.width
                let px = position.minX * canvasSize.width
                let py = position.minY * canvasSize.height
                let videoCenterY = videoRect.midY
                let canvasCenterY = canvasSize.height / 2
                baseRect = CGRect(
                    x: videoRect.minX + px * canvasScale,
                    y: videoCenterY + (py - canvasCenterY) * canvasScale,
                    width: position.width * canvasSize.width * canvasScale,
                    height: position.height * canvasSize.height * canvasScale
                )
            } else {
                baseRect = CGRect(
                    x: videoRect.minX + position.minX * videoRect.width,
                    y: videoRect.minY + position.minY * videoRect.height,
                    width: position.width * videoRect.width,
                    height: position.height * videoRect.height
                )
            }
        } else {
            // Fallback when normalized position is missing: scale raw bitmap against canvas/1080p
            // instead of stretching the cropped subtitle image to fill the screen.
            let refWidth = canvasSize.width > 0 ? canvasSize.width : 1920
            let canvasScale = videoRect.width / refWidth
            let w = CGFloat(cgImage.width) * canvasScale
            let h = CGFloat(cgImage.height) * canvasScale
            baseRect = CGRect(
                x: videoRect.midX - w / 2,
                y: videoRect.maxY - h - 12,
                width: w,
                height: h
            )
        }

        let scaleFactor = CGFloat(max(0.6, min(1.8, scale)))
        var w = baseRect.width * scaleFactor
        var h = baseRect.height * scaleFactor

        let maxW = max(1, container.width - 16)
        if w > maxW {
            let shrink = maxW / w
            w *= shrink
            h *= shrink
        }
        let maxH = max(1, container.height * 0.45)
        if h > maxH {
            let shrink = maxH / h
            w *= shrink
            h *= shrink
        }

        let minCenterX = w / 2 + 8
        let maxCenterX = max(minCenterX, container.width - w / 2 - 8)
        let centerX = min(max(baseRect.midX, minCenterX), maxCenterX)

        // Preserve authored vertical position (supports top/sign subtitles), while clamping
        // bottom subtitles above the home indicator / visible controls bar.
        let minBottomMargin = max(bottomPadding, 16)
        let maxAllowedMaxY = container.height - minBottomMargin
        let targetMaxY = min(baseRect.maxY, maxAllowedMaxY)
        let minTopMargin: CGFloat = 12
        let clampedMinY = max(minTopMargin, targetMaxY - h)

        return CGRect(
            x: centerX - w / 2,
            y: clampedMinY,
            width: w,
            height: h
        )
    }
}
