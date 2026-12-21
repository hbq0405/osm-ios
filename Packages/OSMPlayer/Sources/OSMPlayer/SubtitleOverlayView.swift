import SwiftUI

/// Renders text & bitmap (PGS) subtitles produced by `AetherEngine` with OSM-style
/// transparent backdrop, crisp dark outline shadow, customizable scale, and time offset.
public struct OSMSubtitleOverlayView: View {
    public let cues: [OSMRenderedSubtitleCue]
    public let currentTime: TimeInterval
    public let offsetSeconds: TimeInterval
    public let scale: Double
    public let bottomPadding: CGFloat

    public init(
        cues: [OSMRenderedSubtitleCue],
        currentTime: TimeInterval,
        offsetSeconds: TimeInterval = 0,
        scale: Double = 1.0,
        bottomPadding: CGFloat = 28
    ) {
        self.cues = cues
        self.currentTime = currentTime
        self.offsetSeconds = offsetSeconds
        self.scale = scale
        self.bottomPadding = bottomPadding
    }

    private var activeCues: [OSMRenderedSubtitleCue] {
        let t = currentTime - offsetSeconds
        return cues.filter { t >= $0.startTime && t <= $0.endTime }
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            ForEach(activeCues) { cue in
                switch cue.content {
                case .text(let value):
                    Text(value)
                        .font(.system(size: CGFloat(21 * scale), weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.95), radius: 1.5, x: 0, y: 1)
                        .shadow(color: .black.opacity(0.85), radius: 3, x: 0, y: 0)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 24)
                        .padding(.bottom, bottomPadding)

                case .bitmap(let cgImage, _, _):
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                        .padding(.bottom, bottomPadding * 0.5)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}
