import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// Target of a drag on the progress bar or across the picture. Observed separately from the player page so that
/// dragging only redraws the timeline.
@MainActor
@Observable
final class OSMPlayerScrub {
    private(set) var isActive = false
    private(set) var position: TimeInterval = 0
    @ObservationIgnored private(set) var origin: TimeInterval = 0
    @ObservationIgnored private let session: OSMPlayerSession

    init(session: OSMPlayerSession) {
        self.session = session
    }

    func begin() {
        guard session.canSeek, session.duration > 0 else { return }
        origin = session.currentTime
        position = origin
        isActive = true
        session.beginScrubbing()
    }

    func move(to target: TimeInterval) {
        guard isActive else { return }
        position = max(0, min(target, session.duration))
    }

    /// Dragging across the whole width covers a tenth of the video, at least two minutes.
    func move(byScreenFraction fraction: Double) {
        move(to: origin + fraction * max(120, session.duration / 10))
    }

    func commit() {
        guard isActive else { return }
        isActive = false
        session.endScrubbing(at: position)
    }

    func cancel() {
        guard isActive else { return }
        isActive = false
        session.endScrubbing(at: nil)
    }
}

struct OSMPlayerTimeline: View {
    @Environment(OSMAppState.self) private var appState
    let session: OSMPlayerSession
    let scrub: OSMPlayerScrub
    @State private var width: CGFloat = 0

    private var previewWidth: CGFloat { min(220, max(150, width * 0.3)) }

    var body: some View {
        HStack(spacing: 10) {
            Text(osmPlayerTime(scrub.isActive ? scrub.position : session.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
                .frame(minWidth: 48, alignment: .trailing)

            ZStack(alignment: .leading) {
                // Colored chapter skip zones behind slider
                if session.duration > 0 {
                    ForEach(Array(session.chapterLayout.allRegions.enumerated()), id: \.offset) { _, region in
                        Capsule()
                            .fill(color(for: region.kind).opacity(0.75))
                            .frame(width: max(3, width * (region.end - region.start) / session.duration), height: 5)
                            .offset(x: width * region.start / session.duration)
                    }
                    .allowsHitTesting(false)
                }

                OSMSeekSlider(
                    value: Binding(
                        get: { scrub.isActive ? scrub.position : session.currentTime },
                        set: { scrub.move(to: $0) }
                    ),
                    upperBound: max(1, session.duration),
                    tint: appState.accentColor,
                    onEditingChanged: { editing in
                        if editing { scrub.begin() } else { scrub.commit() }
                    }
                )
                .disabled(!session.canSeek)
                .accessibilityLabel("播放进度")
                .accessibilityValue(osmPlayerTime(session.currentTime))
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay(alignment: .topLeading) {
                if scrub.isActive, session.duration > 0 {
                    let x = width * scrub.position / session.duration
                    OSMScrubPreview(session: session, position: scrub.position, origin: scrub.origin, width: previewWidth)
                        // Full size regardless of the bar's height, growing upwards from its top edge.
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: previewWidth, height: 0, alignment: .bottom)
                        .offset(x: min(max(x - previewWidth / 2, 0), max(0, width - previewWidth)), y: -10)
                        .allowsHitTesting(false)
                }
            }

            Text(osmPlayerTime(session.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .frame(minWidth: 48, alignment: .leading)
        }
    }

    private func color(for kind: OSMSkipSegmentKind) -> Color {
        switch kind {
        case .intro: return appState.accentColor
        case .commercial: return OSMTheme.amber
        case .credits, .preview: return OSMTheme.sky
        }
    }
}

/// Picture and time at the drag target: the server's previews, else a frame the engine has cached, else the time only.
private struct OSMScrubPreview: View {
    @Environment(OSMAppState.self) private var appState
    let session: OSMPlayerSession
    let position: TimeInterval
    let origin: TimeInterval
    let width: CGFloat
    @State private var picture: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            if let picture {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.75)
                    }
            }
            HStack(spacing: 6) {
                Text(osmPlayerTime(position)).fontWeight(.bold)
                Text((position < origin ? "−" : "+") + osmPlayerTime(abs(position - origin))).foregroundStyle(.white.opacity(0.7))
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.black.opacity(0.6), in: Capsule())
        }
        .shadow(color: .black.opacity(0.5), radius: 8)
        .task(id: pictureKey) { await loadPicture() }
        .onDisappear { session.endPreview() }
    }

    private var frame: OSMPreviewThumbnails.Frame? { session.previewThumbnails?.frame(at: position) }

    private var pictureKey: Int { frame?.index ?? Int(position) }

    private func loadPicture() async {
        let loaded: UIImage?
        if let frame, let item = session.item, let source = session.activeSource {
            let url = OSMPlaybackAddressResolver.previewThumbnailURL(
                serverBaseURL: appState.resolvedBaseURL,
                token: appState.accessToken,
                itemId: item.id,
                mediaSourceId: source.id,
                frame: frame
            )
            guard let url else { return }
            loaded = await OSMImagePipeline.image(for: url)
        } else {
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            loaded = await session.previewStill(at: position).map { UIImage(cgImage: $0) }
        }
        if !Task.isCancelled { picture = loaded }
    }
}

struct OSMPlayerSubtitleLayer: View {
    let session: OSMPlayerSession
    let zoom: OSMVideoZoom
    let bottomPadding: CGFloat
    let coveredBottom: CGFloat

    var body: some View {
        if let script = session.originalSubtitleStyle {
            OSMASSOverlay(session: session, script: script, pictureRect: zoom.pictureRect, coveredBottom: coveredBottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        } else {
            OSMSubtitleOverlayView(
                cues: session.displayedSubtitleCues,
                currentTime: session.currentTime,
                offsetSeconds: session.subtitleOffsetSeconds,
                scale: session.subtitleScale,
                bottomPadding: bottomPadding,
                videoSize: session.videoPresentationSize,
                pictureRect: zoom.pictureRect
            )
        }
    }
}

struct OSMPlayerDanmakuLayer: View {
    @Environment(OSMAppState.self) private var appState
    let session: OSMPlayerSession
    let isSpeedBoosted: Bool

    var body: some View {
        if session.danmaku.isEnabled {
            OSMDanmakuOverlay(
                danmaku: session.danmaku,
                time: session.currentTime,
                duration: session.duration,
                isPlaying: session.status.isPlaying,
                rate: isSpeedBoosted ? 2 : session.playbackRate,
                themeColor: appState.accentColor
            )
        }
    }
}

func osmPlayerTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "00:00" }
    let total = Int(seconds)
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%02d:%02d", total / 60, total % 60)
}
