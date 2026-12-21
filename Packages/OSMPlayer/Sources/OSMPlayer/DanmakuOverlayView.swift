import OSMCore
import SwiftUI

public struct OSMDanmakuConfig: Equatable, Sendable {
    public var enabled: Bool = true
    public var opacity: Double = 0.85
    public var fontSize: CGFloat = 19
    public var speedSeconds: Double = 7.5
    public var maxRows: Int = 8

    public init() {}
}

/// High-frame-rate SwiftUI `Canvas` danmaku renderer layered cleanly over both Aether & MPV surfaces.
public struct OSMDanmakuOverlayView: View {
    public let comments: [OSMDanmakuComment]
    public let currentTime: TimeInterval
    public let isPaused: Bool
    public let config: OSMDanmakuConfig

    public init(
        comments: [OSMDanmakuComment],
        currentTime: TimeInterval,
        isPaused: Bool,
        config: OSMDanmakuConfig
    ) {
        self.comments = comments
        self.currentTime = currentTime
        self.isPaused = isPaused
        self.config = config
    }

    public var body: some View {
        if config.enabled && !comments.isEmpty {
            Canvas(rendersAsynchronously: true) { context, size in
                let windowDuration = max(3.5, config.speedSeconds)
                let visible = comments.filter {
                    let delta = currentTime - $0.time
                    return delta >= 0 && delta <= windowDuration
                }.prefix(48)

                let rowHeight = config.fontSize + 9
                let maxAvailableRows = max(1, min(config.maxRows, Int((size.height * 0.52) / rowHeight)))

                for (idx, item) in visible.enumerated() {
                    let elapsed = currentTime - item.time
                    let progress = elapsed / windowDuration
                    let row = abs(item.text.hashValue ^ idx) % maxAvailableRows
                    let y = 18 + CGFloat(row) * rowHeight

                    let color = Self.colorFromRGB(item.color)
                    let text = Text(item.text)
                        .font(.system(size: config.fontSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(color.opacity(config.opacity))

                    let resolved = context.resolve(text)
                    let textSize = resolved.measure(in: CGSize(width: size.width * 1.4, height: rowHeight))

                    let x: CGFloat
                    if item.mode == 5 || item.mode == 4 {
                        // Top / bottom fixed danmaku
                        x = (size.width - textSize.width) / 2
                    } else {
                        x = size.width - CGFloat(progress) * (size.width + textSize.width + 32)
                    }

                    // Crisp dark drop shadow for readability on bright HDR video
                    let shadowText = Text(item.text)
                        .font(.system(size: config.fontSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.black.opacity(config.opacity * 0.85))
                    let resolvedShadow = context.resolve(shadowText)
                    context.draw(resolvedShadow, at: CGPoint(x: x + 1.2, y: y + 1.2), anchor: .topLeading)
                    context.draw(resolved, at: CGPoint(x: x, y: y), anchor: .topLeading)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private static func colorFromRGB(_ rgb: Int) -> Color {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
