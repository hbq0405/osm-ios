import AetherEngine
import CoreGraphics
import Foundation

extension OSMPlayerSession {
    /// Where the frames to look at come from.
    private enum FrameSource {
        /// What the engine has loaded, mostly ahead of the playhead.
        case cache
        /// What is on screen: the engine passes a converted stream on without keeping it.
        case screen
        /// The server's previews, for Dolby Vision the engine cannot make stills of.
        case previews

        /// How far ahead of the playhead to look.
        var reach: TimeInterval { self == .screen ? 0 : 120 }
        var step: TimeInterval {
            switch self {
            case .cache: return 6
            case .screen: return 3
            case .previews: return 10
            }
        }
    }

    /// Finds black bars that are part of the video itself and sets `pictureHeight`. The server's previews tell at once for
    /// the whole film. Without them, frames near the playhead do after a while, looking ahead where possible, so that the
    /// bars are given back before a taller scene is shown. Runs until it is cancelled or the answer is final.
    public func findBlackBars() async {
        defer { aetherBackend?.stopReadingFrames() }
        var readings: [PictureAreaReading] = []
        var firstBars: TimeInterval = 0
        var position: TimeInterval = 0
        var previousTime: TimeInterval = 0
        var usableFrames = 0
        var heightInPreviews: CGFloat?
        var hasCheckedPreviews = pictureHeight < 1

        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, status.isPlaying, !isScrubbing else { continue }
            if !hasCheckedPreviews, previewThumbnails != nil {
                hasCheckedPreviews = true
                heightInPreviews = await barFreeHeightInPreviews()
                guard !Task.isCancelled, heightInPreviews != 1 else { return }
            }

            if position < currentTime || currentTime < previousTime { position = currentTime }
            previousTime = currentTime
            let source: FrameSource = transcode != nil ? .screen : aetherBackend?.hasStills == true ? .cache : .previews
            if position <= currentTime + source.reach, let picture = await frame(from: source, at: position) {
                guard !Task.isCancelled else { return }
                // Too dark a picture says nothing about bars.
                if let reading = PictureAreaDetector.reading(of: picture) {
                    usableFrames += 1
                    if reading.isFullHeight {
                        if pictureHeight < 1 {
                            // A film that changes its shape would keep growing and shrinking.
                            pictureHeight = 1
                            return
                        }
                        readings = []
                    } else {
                        if readings.isEmpty { firstBars = position }
                        readings.append(reading)
                    }
                }
                position += source.step
            }

            // Not while something without bars, such as a studio logo, is still on screen.
            if !readings.isEmpty, currentTime >= firstBars, let height = barFreeHeight(readings) ?? heightInPreviews {
                if abs(height - pictureHeight) > 0.005 { pictureHeight = height }
            } else if usableFrames >= 30, pictureHeight == 1, heightInPreviews == nil {
                return
            }
        }
    }

    private func frame(from source: FrameSource, at position: TimeInterval) async -> CGImage? {
        switch source {
        case .cache:
            let still = await previewStill(at: position)
            if still != nil { endPreview() }
            return still
        case .screen:
            return aetherBackend?.frameOnScreen()
        case .previews:
            return await serverPreview(at: position)
        }
    }

    /// Looks at previews from all over the film. 1 if any of them has no bars, `nil` if they do not tell.
    private func barFreeHeightInPreviews() async -> CGFloat? {
        var readings: [PictureAreaReading] = []
        let count = 24
        for index in 0..<count {
            // Not the logos at the start and the credits.
            let position = duration * (0.05 + 0.85 * Double(index) / Double(count - 1))
            guard let preview = await serverPreview(at: position),
                  let reading = PictureAreaDetector.reading(of: preview) else { continue }
            if reading.isFullHeight { return 1 }
            readings.append(reading)
        }
        return barFreeHeight(readings)
    }

    /// `nil` unless all frames together leave equal bars above and below a picture of a usual film format.
    private func barFreeHeight(_ readings: [PictureAreaReading]) -> CGFloat? {
        let size = videoPresentationSize
        guard size.height > 0,
              let area = PictureAreaDetector.combine(readings, displayAspect: size.width / size.height),
              area.rect.width >= 0.98, abs(area.rect.midY - 0.5) < 0.02 else { return nil }
        let ratio = area.rect.width * size.width / (area.rect.height * size.height)
        // The frames are small, so that a row more or less already changes the ratio.
        guard (PictureAreaDetector.snapRatios + [2.55, 2.76]).contains(where: { abs($0 / ratio - 1) < 0.02 }) else { return nil }
        return area.rect.height
    }
}

private extension PictureAreaReading {
    var isFullHeight: Bool { rect.height > 0.97 }
}
