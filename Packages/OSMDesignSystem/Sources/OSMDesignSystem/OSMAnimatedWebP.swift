import CoreGraphics
import Foundation
import ImageIO
import Nuke
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Utilities for detecting Animated WebP payloads and decoding static/animated frames via ImageIO.
public enum OSMAnimatedWebP {
    static let minimumFrameDelay: TimeInterval = 0.02
    static let fallbackFrameDelay: TimeInterval = 0.08

    /// Inspects the RIFF/WEBP container header to distinguish Animated WebP from static WebP
    /// or other formats (JPEG, PNG, etc.). Safe for sliced `Data` and malformed/truncated inputs.
    public static func isAnimatedWebP(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            let count = raw.count
            guard count >= 20, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }

            // "RIFF" .... "WEBP"
            guard base[0] == 0x52, base[1] == 0x49, base[2] == 0x46, base[3] == 0x46,
                  base[8] == 0x57, base[9] == 0x45, base[10] == 0x42, base[11] == 0x50 else {
                return false
            }

            var offset = 12
            while offset + 8 <= count {
                let c0 = base[offset]
                let c1 = base[offset + 1]
                let c2 = base[offset + 2]
                let c3 = base[offset + 3]

                let chunkSize = UInt32(base[offset + 4])
                    | (UInt32(base[offset + 5]) << 8)
                    | (UInt32(base[offset + 6]) << 16)
                    | (UInt32(base[offset + 7]) << 24)

                // "VP8X": extended header, payload byte 0 bit 1 (0x02) is the animation flag.
                if c0 == 0x56, c1 == 0x50, c2 == 0x38, c3 == 0x58,
                   chunkSize >= 10, offset + 9 <= count {
                    if (base[offset + 8] & 0x02) != 0 {
                        return true
                    }
                }

                // "ANIM": animation global parameters chunk.
                if c0 == 0x41, c1 == 0x4E, c2 == 0x49, c3 == 0x4D {
                    return true
                }

                // RIFF chunks are padded to an even number of bytes.
                let paddedPayload = UInt64(chunkSize) + UInt64(chunkSize & 1)
                let nextOffset = UInt64(offset) + 8 + paddedPayload
                guard nextOffset > UInt64(offset), nextOffset <= UInt64(count) else {
                    break
                }
                offset = Int(nextOffset)
            }

            return false
        }
    }

    /// Decodes a single static image downsampled to `maxPixelSize` without caching decoded pixels in ImageIO.
    public static func decodeStaticImage(from data: Data, maxPixelSize: Int) -> PlatformImage? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
                  CGImageSourceGetCount(source) > 0 else {
                return nil
            }

            let clampedMax = max(1, maxPixelSize)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ]

            let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(
                    source,
                    0,
                    [
                        kCGImageSourceShouldCache: false,
                        kCGImageSourceShouldCacheImmediately: true
                    ] as CFDictionary
                )

            guard let cgImage else { return nil }
            #if canImport(UIKit)
            return UIImage(cgImage: cgImage)
            #elseif canImport(AppKit)
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            #endif
        }
    }
}

/// On-demand frame decoder backed by a single `CGImageSource`.
/// Keeps only the compressed WebP bytes and frame timing metadata; individual frames are
/// decoded and downsampled one at a time without retaining decoded bitmaps inside ImageIO.
public final class OSMAnimatedWebPSequence: @unchecked Sendable {
    public let frameCount: Int
    public let frameDurations: [TimeInterval]
    /// `0` means infinite looping.
    public let loopCount: Int

    private let source: CGImageSource
    private let decodeLock = NSLock()

    public init?(data: Data) {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }

        var loopCount = 0
        if let containerProps = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
           let webpProps = containerProps[kCGImagePropertyWebPDictionary] as? [CFString: Any],
           let rawLoop = webpProps[kCGImagePropertyWebPLoopCount] as? NSNumber {
            loopCount = max(0, rawLoop.intValue)
        }

        var durations: [TimeInterval] = []
        durations.reserveCapacity(count)
        for index in 0..<count {
            let delay = Self.frameDuration(in: source, at: index)
            durations.append(delay)
        }

        self.source = source
        self.frameCount = count
        self.frameDurations = durations
        self.loopCount = loopCount
    }

    public func decodeFrame(at index: Int, maxPixelSize: Int) -> CGImage? {
        guard index >= 0, index < frameCount else { return nil }

        decodeLock.lock()
        defer { decodeLock.unlock() }

        return autoreleasepool {
            let clampedMax = max(1, maxPixelSize)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMax,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ]

            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, thumbOptions as CFDictionary) {
                return thumbnail
            }

            let fallbackOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateImageAtIndex(source, index, fallbackOptions as CFDictionary)
        }
    }

    private static func frameDuration(in source: CGImageSource, at index: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let webpProps = props[kCGImagePropertyWebPDictionary] as? [CFString: Any] else {
            return OSMAnimatedWebP.fallbackFrameDelay
        }

        let rawDelay: Double?
        if let unclamped = webpProps[kCGImagePropertyWebPUnclampedDelayTime] as? NSNumber {
            rawDelay = unclamped.doubleValue
        } else if let clamped = webpProps[kCGImagePropertyWebPDelayTime] as? NSNumber {
            rawDelay = clamped.doubleValue
        } else {
            rawDelay = nil
        }

        guard let rawDelay, rawDelay.isFinite, rawDelay >= OSMAnimatedWebP.minimumFrameDelay else {
            return OSMAnimatedWebP.fallbackFrameDelay
        }
        return rawDelay
    }
}

/// Bounded pool of two serial `.utility` queues so 8-12 simultaneous animated covers never spawn
/// unbounded threads while keeping main-thread scrolling smooth.
@MainActor
private enum OSMAnimatedWebPDecodePool {
    private static let queues: [DispatchQueue] = [
        DispatchQueue(label: "com.onestopmedia.osm.webp.decode.0", qos: .utility),
        DispatchQueue(label: "com.onestopmedia.osm.webp.decode.1", qos: .utility)
    ]
    private static var nextIndex = 0

    static func nextQueue() -> DispatchQueue {
        let queue = queues[nextIndex % queues.count]
        nextIndex &+= 1
        return queue
    }
}

/// Top-level decoded cover state kept outside the generic `OSMAnimatedCoverImage` to avoid
/// capturing non-Sendable view metatypes in detached decode tasks under Swift 6.
private enum OSMCoverContentState: @unchecked Sendable {
    case loading
    case staticImage(PlatformImage)
    case animated(OSMAnimatedWebPSequence, CGImage)
    case failed
}

/// Cover image view that transparently plays Animated WebP covers frame-by-frame while keeping
/// static covers (JPG/PNG/static WebP) on a lightweight single-frame static rendering path.
public struct OSMAnimatedCoverImage<Placeholder: View, LoadedOverlay: View>: View {
    private struct CoverID: Equatable {
        let url: URL
        let scopeKey: String
    }

    private struct LoadKey: Equatable {
        let cover: CoverID
        /// `0` until the view has a size.
        let maxPixelSize: Int
    }

    private let url: URL
    private let placeholder: () -> Placeholder
    private let loadedOverlay: () -> LoadedOverlay

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var contentState: OSMCoverContentState = .loading
    /// What `contentState` was decoded from, so reappearing does not load the same cover again.
    @State private var loadedKey: LoadKey?
    @State private var isAppeared = false
    @State private var isScrollVisible = true

    public init(
        url: URL,
        @ViewBuilder placeholder: @escaping () -> Placeholder,
        @ViewBuilder overlay: @escaping () -> LoadedOverlay
    ) {
        self.url = url
        self.placeholder = placeholder
        self.loadedOverlay = overlay
    }

    private var shouldAnimate: Bool {
        isAppeared && isScrollVisible && scenePhase == .active && !reduceMotion
    }

    public var body: some View {
        GeometryReader { geo in
            let hasValidSize = geo.size.width > 0 && geo.size.height > 0
            let maxPixelSize = Self.bucketedMaxPixelSize(for: geo.size, scale: displayScale)
            let loadKey = LoadKey(
                cover: CoverID(url: url, scopeKey: OSMImagePipeline.scope.key),
                maxPixelSize: hasValidSize ? maxPixelSize : 0
            )

            coverBody(maxPixelSize: maxPixelSize)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .onAppear { isAppeared = true }
                .onDisappear { isAppeared = false }
                .modifier(ScrollVisibilityObserver(isVisible: $isScrollVisible))
                .task(id: loadKey) {
                    await loadCover(loadKey)
                }
        }
    }

    @ViewBuilder
    private func coverBody(maxPixelSize: Int) -> some View {
        switch contentState {
        case .animated(let sequence, let firstFrame):
            OSMAnimatedWebPPlayerView(
                sequence: sequence,
                initialFrame: firstFrame,
                maxPixelSize: maxPixelSize,
                isPlaying: shouldAnimate,
                resetToFirstFrameWhenPaused: reduceMotion
            )
            .overlay(alignment: .bottomLeading) {
                loadedOverlay()
            }
            .transition(.opacity)
        case .staticImage(let image):
            Color.clear
                .overlay {
                    platformSwiftUIImage(image)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    loadedOverlay()
                }
                .transition(.opacity)
        case .loading, .failed:
            placeholder()
        }
    }

    private func platformSwiftUIImage(_ image: PlatformImage) -> Image {
        #if canImport(UIKit)
        Image(uiImage: image)
        #elseif canImport(AppKit)
        Image(nsImage: image)
        #endif
    }

    private static func bucketedMaxPixelSize(for size: CGSize, scale: CGFloat) -> Int {
        let longest = max(size.width, size.height) * max(1, scale)
        let bucketed = Int((longest / 64).rounded(.up) * 64)
        return min(1920, max(128, bucketed))
    }

    private func loadCover(_ key: LoadKey) async {
        let maxPixelSize = key.maxPixelSize
        guard maxPixelSize > 0 else { return }
        if let loadedKey, loadedKey.cover == key.cover, loadedKey.maxPixelSize >= maxPixelSize { return }

        var decoded = OSMCoverContentState.failed
        if let data = try? await OSMImagePipeline.data(for: key.cover.url), !Task.isCancelled {
            decoded = await Task.detached(priority: .utility) { () -> OSMCoverContentState in
                if OSMAnimatedWebP.isAnimatedWebP(data),
                   let sequence = OSMAnimatedWebPSequence(data: data),
                   let firstFrame = sequence.decodeFrame(at: 0, maxPixelSize: maxPixelSize) {
                    return .animated(sequence, firstFrame)
                }
                if let staticImage = OSMAnimatedWebP.decodeStaticImage(from: data, maxPixelSize: maxPixelSize) {
                    return .staticImage(staticImage)
                }
                return .failed
            }.value
        }

        guard !Task.isCancelled else { return }
        if case .failed = decoded {
            // A failed reload at a larger size keeps the cover that is already shown.
            guard loadedKey?.cover != key.cover else { return }
            loadedKey = nil
        } else {
            loadedKey = key
        }
        withAnimation(.easeOut(duration: 0.2)) {
            contentState = decoded
        }
    }
}

private struct ScrollVisibilityObserver: ViewModifier {
    @Binding var isVisible: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible in
                isVisible = visible
            }
        } else {
            content
        }
    }
}

#if canImport(UIKit)
/// Weak target proxy so `CADisplayLink` never retains `OSMAnimatedWebPUIView`.
private final class OSMDisplayLinkProxy: NSObject {
    weak var owner: OSMAnimatedWebPUIView?

    init(owner: OSMAnimatedWebPUIView) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        let timestamp = link.timestamp
        MainActor.assumeIsolated {
            owner.handleDisplayLinkTick(timestamp: timestamp)
        }
    }
}

@MainActor
private final class OSMAnimatedWebPUIView: UIView {
    private let decodeQueue = OSMAnimatedWebPDecodePool.nextQueue()

    private var sequence: OSMAnimatedWebPSequence?
    private var maxPixelSize: Int = 512
    private var isPlayingRequested = false

    private var displayLink: CADisplayLink?
    private var currentFrameIndex = 0
    private var elapsedInCurrentFrame: TimeInterval = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var completedLoops = 0

    // One-frame lookahead buffer: resident memory stays at 1-2 frames (layer.contents + next).
    private var bufferedFrameIndex: Int?
    private var bufferedImage: CGImage?
    private var isDecodingFrame = false
    private var generation: UInt64 = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.masksToBounds = true
        layer.contentsGravity = .resizeAspectFill
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                displayLink?.invalidate()
                displayLink = nil
            }
        }
    }

    func configure(
        sequence: OSMAnimatedWebPSequence,
        initialFrame: CGImage,
        maxPixelSize: Int,
        isPlaying: Bool,
        resetToFirstFrameWhenPaused: Bool
    ) {
        let sequenceChanged = self.sequence !== sequence
        self.maxPixelSize = max(128, maxPixelSize)
        self.isPlayingRequested = isPlaying

        if sequenceChanged {
            generation &+= 1
            self.sequence = sequence
            currentFrameIndex = 0
            elapsedInCurrentFrame = 0
            lastTimestamp = 0
            completedLoops = 0
            bufferedFrameIndex = nil
            bufferedImage = nil
            isDecodingFrame = false
            layer.contents = initialFrame
        } else if !isPlaying && resetToFirstFrameWhenPaused && currentFrameIndex != 0 {
            generation &+= 1
            currentFrameIndex = 0
            elapsedInCurrentFrame = 0
            lastTimestamp = 0
            completedLoops = 0
            bufferedFrameIndex = nil
            bufferedImage = nil
            isDecodingFrame = false
            layer.contents = initialFrame
        }

        updatePlaybackState()
    }

    func tearDown() {
        stopDisplayLink()
        generation &+= 1
        bufferedFrameIndex = nil
        bufferedImage = nil
        isDecodingFrame = false
        sequence = nil
        layer.contents = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlaybackState()
    }

    private func updatePlaybackState() {
        let canPlay = isPlayingRequested
            && window != nil
            && sequence != nil
            && !hasFinishedLoops

        if canPlay {
            startDisplayLinkIfNeeded()
        } else {
            stopDisplayLink()
            // Release buffered lookahead frame while paused so memory drops to 1 frame.
            bufferedFrameIndex = nil
            bufferedImage = nil
        }
    }

    private var hasFinishedLoops: Bool {
        guard let sequence, sequence.loopCount > 0 else { return false }
        return completedLoops >= sequence.loopCount
    }

    private var isVisiblyInWindow: Bool {
        guard let window, !isHidden, alpha > 0.01, bounds.width > 0, bounds.height > 0 else {
            return false
        }
        let frameInWindow = convert(bounds, to: window)
        return window.bounds.intersects(frameInWindow)
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        lastTimestamp = 0
        let proxy = OSMDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(OSMDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
        prefetchNextFrameIfNeeded()
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    func handleDisplayLinkTick(timestamp: CFTimeInterval) {
        guard let sequence, isPlayingRequested, window != nil else {
            stopDisplayLink()
            return
        }

        guard isVisiblyInWindow else {
            lastTimestamp = timestamp
            return
        }

        if lastTimestamp == 0 {
            lastTimestamp = timestamp
            prefetchNextFrameIfNeeded()
            return
        }

        let dt = min(max(0, timestamp - lastTimestamp), 0.25)
        lastTimestamp = timestamp
        elapsedInCurrentFrame += dt

        let currentDuration = sequence.frameDurations[currentFrameIndex]
        guard elapsedInCurrentFrame >= currentDuration else {
            prefetchNextFrameIfNeeded()
            return
        }

        let nextIndex = (currentFrameIndex + 1) % sequence.frameCount

        // The last loop ends on its last frame: nothing is prefetched after it, so do not wait for a buffer.
        if nextIndex == 0, sequence.loopCount > 0, completedLoops + 1 >= sequence.loopCount {
            completedLoops += 1
            stopDisplayLink()
            return
        }

        if bufferedFrameIndex == nextIndex, let readyImage = bufferedImage {
            elapsedInCurrentFrame -= currentDuration
            if elapsedInCurrentFrame >= currentDuration {
                elapsedInCurrentFrame = 0
            }

            if nextIndex == 0 {
                completedLoops += 1
            }

            currentFrameIndex = nextIndex
            layer.contents = readyImage
            bufferedFrameIndex = nil
            bufferedImage = nil
            prefetchNextFrameIfNeeded()
        } else {
            // Next frame is still decoding; hold elapsed at threshold without piling up decode jobs.
            elapsedInCurrentFrame = currentDuration
            prefetchNextFrameIfNeeded()
        }
    }

    private func prefetchNextFrameIfNeeded() {
        guard let sequence, !isDecodingFrame, bufferedImage == nil else { return }
        let nextIndex = (currentFrameIndex + 1) % sequence.frameCount
        if nextIndex == 0 && sequence.loopCount > 0 && (completedLoops + 1) >= sequence.loopCount {
            return
        }

        isDecodingFrame = true
        let expectedGeneration = generation
        let targetMaxPixels = maxPixelSize

        decodeQueue.async { [weak self] in
            let decoded = sequence.decodeFrame(at: nextIndex, maxPixelSize: targetMaxPixels)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isDecodingFrame = false
                guard self.generation == expectedGeneration,
                      self.isPlayingRequested,
                      self.window != nil else {
                    return
                }
                if let decoded {
                    self.bufferedFrameIndex = nextIndex
                    self.bufferedImage = decoded
                } else {
                    // Corrupted or undecodable frame: pause playback instead of spinning CPU.
                    self.stopDisplayLink()
                }
            }
        }
    }
}

private struct OSMAnimatedWebPPlayerView: UIViewRepresentable {
    let sequence: OSMAnimatedWebPSequence
    let initialFrame: CGImage
    let maxPixelSize: Int
    let isPlaying: Bool
    let resetToFirstFrameWhenPaused: Bool

    func makeUIView(context: Context) -> OSMAnimatedWebPUIView {
        let view = OSMAnimatedWebPUIView()
        view.configure(
            sequence: sequence,
            initialFrame: initialFrame,
            maxPixelSize: maxPixelSize,
            isPlaying: isPlaying,
            resetToFirstFrameWhenPaused: resetToFirstFrameWhenPaused
        )
        return view
    }

    func updateUIView(_ uiView: OSMAnimatedWebPUIView, context: Context) {
        uiView.configure(
            sequence: sequence,
            initialFrame: initialFrame,
            maxPixelSize: maxPixelSize,
            isPlaying: isPlaying,
            resetToFirstFrameWhenPaused: resetToFirstFrameWhenPaused
        )
    }

    static func dismantleUIView(_ uiView: OSMAnimatedWebPUIView, coordinator: ()) {
        uiView.tearDown()
    }
}
#elseif canImport(AppKit)
private struct OSMAnimatedWebPPlayerView: View {
    let sequence: OSMAnimatedWebPSequence
    let initialFrame: CGImage
    let maxPixelSize: Int
    let isPlaying: Bool
    let resetToFirstFrameWhenPaused: Bool

    var body: some View {
        Color.clear
            .overlay {
                Image(nsImage: NSImage(cgImage: initialFrame, size: NSSize(width: initialFrame.width, height: initialFrame.height)))
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
    }
}
#endif
