import AetherEngine
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import OSMCore
import VideoToolbox
#if canImport(UIKit)
import UIKit
#endif

/// Primary iOS/iPadOS hardware decoding playback backend powered by `AetherEngine`.
///
/// Key capabilities aligned with OSM:
/// - Apple VideoToolbox HW decode (H.264 / HEVC Main10 / AV1) with automatic `dav1d`/libavcodec fallback
/// - Native HDR10 / HLG / Dolby Vision output (no pink/green tint)
/// - Native Blu-ray `.iso` playback using OSM's `BlurayPlaylist` hint
/// - Origin-scoped `X-Emby-Token` + redirect-preserved `User-Agent` (zero-403 115 302 direct play!)
/// - Live `$activeVideoDecoder` & `$activeAudioDecoder` stats readout
@MainActor
public final class AetherPlayerBackend: OSMPlayerBackendProtocol {
    static let externalSubtitleTrackIDBase = AetherEngine.externalSubtitleTrackIDBase
    /// Ids the engine gives to the subtitles of an HLS stream, which the system draws.
    private static let streamSubtitleTrackIDs = 200_000..<300_000

    public let engine: AetherEngine

    public var onStatusChange: ((OSMPlaybackStatus) -> Void)?
    public var onTimeChange: ((TimeInterval, TimeInterval) -> Void)?
    public var onDiagnosticsChange: ((OSMPlayerDiagnostics) -> Void)?
    public var onTracksChange: (([OSMPlayerTrack], Int?, [OSMPlayerTrack], Int?) -> Void)?
    public var onSubtitleCuesChange: (([OSMRenderedSubtitleCue]) -> Void)?
    public var onASSScriptChange: ((OSMASSScript?) -> Void)?
    public var onVideoSizeChange: ((CGSize) -> Void)?
    public var onAirPlayPictureChange: ((OSMAirPlayPicture) -> Void)?
    public var onDiscChange: ((OSMDisc) -> Void)?
    public var restoresInBackground = false

    private var cancellables: Set<AnyCancellable> = []
    private var diagnostics = OSMPlayerDiagnostics()
    private var currentDuration: TimeInterval = 0
    private var currentTimeValue: TimeInterval = 0
    private var restoreGeneration = 0
    private var isRestoring = false
    /// How often the app went to the background.
    private var departures = 0
    private var loadedRequest: OSMPlaybackLoadRequest?
    private var activeTracks: (audio: Int?, subtitle: Int?)
    private var assScript: OSMASSScript?
    /// Whether the subtitle inside a transcoded stream is to be shown. It becomes known some time after loading.
    private var showsStreamSubtitle = false
    private var screenOutput: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)?

    /// While the video is released in the background and rebuilt afterwards the engine publishes empty tracks, a zero
    /// clock and passing states. None of that is playback the session should follow.
    private var holdsEngineState: Bool { isRestoring || engine.needsForegroundVideoRestore }

    public init() throws {
        let instance = try AetherEngine()
        instance.nativeAudioSessionActivationEnabled = true
        self.engine = instance
        bindPublishers()
    }

    private func bindPublishers() {
        #if canImport(UIKit)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.departures += 1 }
            .store(in: &cancellables)
        #endif

        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                // A released video is always a paused one, and that much the session has to know.
                guard let self, !self.holdsEngineState || (state == .paused && !self.isRestoring) else { return }
                self.onStatusChange?(Self.status(for: state))
            }
            .store(in: &cancellables)

        engine.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self, !self.holdsEngineState else { return }
                self.currentTimeValue = time
                self.onTimeChange?(time, self.currentDuration)
            }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in
                guard let self, !self.holdsEngineState else { return }
                self.currentDuration = duration
                self.onTimeChange?(self.currentTimeValue, duration)
            }
            .store(in: &cancellables)

        engine.$activeVideoDecoder
            .receive(on: DispatchQueue.main)
            .sink { [weak self] decoder in
                guard let self else { return }
                self.diagnostics.videoDecoder = decoder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                self.onDiagnosticsChange?(self.diagnostics)
            }
            .store(in: &cancellables)

        engine.$activeAudioDecoder
            .receive(on: DispatchQueue.main)
            .sink { [weak self] decoder in
                guard let self else { return }
                self.diagnostics.audioDecoder = decoder ?? ""
                self.onDiagnosticsChange?(self.diagnostics)
            }
            .store(in: &cancellables)

        engine.$videoFormat
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fmt in
                guard let self else { return }
                self.diagnostics.dynamicRange = Self.formatVideoRange(fmt)
                self.onDiagnosticsChange?(self.diagnostics)
            }
            .store(in: &cancellables)

        engine.$sourceVideoFormat
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fmt in
                guard let self else { return }
                self.diagnostics.sourceDynamicRange = Self.formatVideoRange(fmt)
                self.onDiagnosticsChange?(self.diagnostics)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest4(
            engine.$audioTracks,
            engine.$activeAudioTrackIndex,
            engine.$subtitleTracks,
            engine.$activeSubtitleTrackIndex
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] audios, activeAudio, subs, activeSub in
            guard let self, !self.holdsEngineState else { return }
            self.publishTracks(audios, activeAudio, subs, activeSub)
        }
        .store(in: &cancellables)

        engine.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                let isASS = (self.holdsEngineState ? self.assScript?.header : self.activeASSHeader) != nil
                let mapped: [OSMRenderedSubtitleCue] = cues.compactMap { cue -> OSMRenderedSubtitleCue? in
                    switch cue.body {
                    case .text(let value):
                        return OSMRenderedSubtitleCue(
                            id: "\(cue.id)",
                            startTime: cue.startTime,
                            endTime: cue.endTime,
                            content: isASS ? .ass(value) : .text(value)
                        )
                    case .richText(let runs):
                        let joined = runs.map(\.text).joined()
                        guard !joined.isEmpty else { return nil }
                        return OSMRenderedSubtitleCue(
                            id: "\(cue.id)",
                            startTime: cue.startTime,
                            endTime: cue.endTime,
                            content: .text(joined)
                        )
                    case .image(let img):
                        return OSMRenderedSubtitleCue(
                            id: "\(cue.id)",
                            startTime: cue.startTime,
                            endTime: cue.endTime,
                            content: .bitmap(
                                img.cgImage,
                                position: img.position,
                                canvasSize: img.canvasSize
                            )
                        )
                    }
                }
                self.onSubtitleCuesChange?(mapped)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest4(
            engine.$subtitleTracks,
            engine.$activeSubtitleTrackIndex,
            engine.$sidecarASSHeader,
            engine.$fontAttachments
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self, !self.holdsEngineState else { return }
            self.publishASSScript()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest3(
            engine.$sourceVideoWidth,
            engine.$sourceVideoHeight,
            engine.$softwareDisplaySize
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] width, height, displaySize in
            guard let self else { return }
            if let displaySize, displaySize.width > 0, displaySize.height > 0 {
                self.onVideoSizeChange?(displaySize)
            } else if width > 0, height > 0 {
                let displayWidth = Double(width) * self.engine.sourceVideoPixelAspectRatio
                self.onVideoSizeChange?(CGSize(width: displayWidth, height: Double(height)))
            }
        }
        .store(in: &cancellables)

        Publishers.CombineLatest(engine.$airPlayPictureStaysLocal, engine.$airPlayPictureCanMoveToReceiver)
            .map { staysLocal, canMove in !staysLocal ? OSMAirPlayPicture.followsSound : canMove ? .canMove : .staysHere }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.onAirPlayPictureChange?($0) }
            .store(in: &cancellables)

        Publishers.CombineLatest3(engine.$discTitles, engine.$selectedDiscTitle, engine.$discChapters)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] titles, active, chapters in
                // Empty between two loads as well as for everything that is no disc.
                guard let self, !self.holdsEngineState, !titles.isEmpty else { return }
                self.onDiscChange?(OSMDisc(
                    titles: titles.map { .init(id: $0.id, playlist: $0.playlist, duration: $0.durationSeconds) },
                    activeTitleId: active?.id,
                    chapters: chapters.map { .init(id: $0.id, start: $0.startSeconds) }
                ))
            }
            .store(in: &cancellables)
    }

    private func publishTracks(_ audios: [TrackInfo], _ activeAudio: Int?, _ subs: [TrackInfo], _ activeSub: Int?) {
        let audioList = audios.map {
            OSMPlayerTrack(id: $0.id, title: $0.name, language: $0.language, codec: $0.codec, isExternal: false)
        }
        let subList = subs.map {
            OSMPlayerTrack(
                id: $0.id,
                title: $0.name,
                language: $0.language,
                codec: $0.codec,
                isExternal: $0.id >= Self.externalSubtitleTrackIDBase
            )
        }
        activeTracks = (activeAudio, activeSub)
        if showsStreamSubtitle { selectStreamSubtitle() }
        onTracksChange?(audioList, activeAudio, subList, activeSub)
    }

    private func selectStreamSubtitle() {
        guard let track = engine.subtitleTracks.first(where: { Self.streamSubtitleTrackIDs.contains($0.id) }),
              engine.activeSubtitleTrackIndex != track.id else { return }
        engine.selectSubtitleTrack(index: track.id)
    }

    private var activeASSHeader: String? {
        guard let id = engine.activeSubtitleTrackIndex else { return nil }
        if id >= Self.externalSubtitleTrackIDBase { return engine.sidecarASSHeader }
        guard let track = engine.subtitleTracks.first(where: { $0.id == id }), ["ass", "ssa"].contains(track.codec) else { return nil }
        return track.assHeader ?? ""
    }

    private func publishASSScript() {
        let header = activeASSHeader
        let fonts = header == nil ? [] : engine.fontAttachments
        let trackId = engine.activeSubtitleTrackIndex ?? -1
        if let assScript, assScript.header == header, assScript.trackId == trackId, assScript.fonts.count == fonts.count { return }
        guard assScript != nil || header != nil else { return }
        assScript = header.map { OSMASSScript(trackId: trackId, header: $0, fonts: fonts) }
        // The engine draws subtitles into the Picture in Picture window of a video decoded in software, and would show
        // the tags of an ASS line as they are. So late that they never come up is the only way to leave them out.
        engine.setSoftwareSubtitleDelay(header == nil ? 0 : 1e7)
        onASSScriptChange?(assScript)
    }

    private static func status(for state: PlaybackState) -> OSMPlaybackStatus {
        switch state {
        case .idle: return .idle
        case .loading: return .loading
        case .playing: return .playing
        case .paused: return .paused
        case .seeking: return .buffering
        case .ended: return .ended
        case .error(let message): return .failed(message)
        }
    }

    public var needsRestore: Bool { engine.needsForegroundVideoRestore }

    /// Rebuilds a video the engine released in the background, paused at the same position with the same tracks.
    public func restoreAfterBackground() async throws {
        restoreGeneration += 1
        let generation = restoreGeneration
        isRestoring = true
        func isCurrent() -> Bool { generation == restoreGeneration && !Task.isCancelled }
        var failure: Error?
        var departure: Int
        repeat {
            while isCurrent(), !Self.isAppActive, !restoresInBackground { try? await Task.sleep(for: .milliseconds(50)) }
            departure = departures
            let loadFailed = failure != nil
            failure = nil
            do {
                if loadFailed {
                    try await reopenWhereReleased()
                } else {
                    try await engine.reloadAtCurrentPosition { $0.autoplay = false }
                }
                // A paused load returns before there is a picture.
                while isCurrent(), !engine.needsForegroundVideoRestore {
                    if case .error(let message) = engine.state {
                        failure = OSMPlaybackRestoreError(errorDescription: message)
                        break
                    }
                    if engine.state != .loading, engine.state != .seeking,
                       restoresInBackground || engine.hasFirstFrameReadyForDisplay && Self.isAppActive { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
            } catch {
                failure = error
            }
            // Leaving again takes the video, or its connection, away from the rebuild: start over once back.
        } while isCurrent() && departures != departure && (failure != nil || engine.needsForegroundVideoRestore)
        // Let everything the rebuild published on the main queue pass before listening again.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        guard generation == restoreGeneration else { throw CancellationError() }
        isRestoring = false
        restoresInBackground = false
        if let failure { throw failure }

        currentTimeValue = engine.currentTime
        currentDuration = engine.duration
        onTimeChange?(currentTimeValue, currentDuration)
        publishTracks(engine.audioTracks, engine.activeAudioTrackIndex, engine.subtitleTracks, engine.activeSubtitleTrackIndex)
        publishASSScript()
        onStatusChange?(Self.status(for: engine.state))
    }

    /// A load that failed leaves the engine without position and tracks to rebuild from.
    private func reopenWhereReleased() async throws {
        guard var request = loadedRequest else { return }
        request.startPosition = currentTimeValue
        request.initialAudioStreamIndex = activeTracks.audio
        request.initialSubtitleTrackId = activeTracks.subtitle
        request.suppressNativeSubtitles = activeTracks.subtitle == nil
        try await open(request, autoplay: false)
    }

    static var isAppActive: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    static var isAppInBackground: Bool {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }

    public var replacesItemInPlace: Bool { engine.pictureInPictureActive || Self.isAppInBackground }

    /// A new load or a stop takes over from a restore still running.
    private func abandonRestore() {
        restoreGeneration += 1
        isRestoring = false
        restoresInBackground = false
    }

    public func load(_ request: OSMPlaybackLoadRequest) async throws {
        abandonRestore()
        diagnostics = OSMPlayerDiagnostics()
        onDiagnosticsChange?(diagnostics)
        currentTimeValue = request.startPosition
        currentDuration = 0
        loadedRequest = request
        // The next episode often has the same styles, but never the same lines.
        assScript = nil
        onASSScriptChange?(nil)

        try await open(request)
        // The speed belongs to the loaded item: the engine falls back to 1x on every new load.
        if request.rate != 1 { engine.setRate(request.rate) }
        engine.play()
    }

    private func open(_ request: OSMPlaybackLoadRequest, autoplay: Bool = true) async throws {
        var options = LoadOptions()
        options.autoplay = autoplay
        options.httpHeaders = request.httpHeaders
        // The app's own subtitles reach neither the Picture in Picture window nor an AirPlay receiver.
        options.prepareNativeSubtitles = true
        options.preserveASSMarkup = true
        options.transcodesVideoForAirPlayReceiver = true
        if !request.suppressNativeSubtitles, let subId = request.initialSubtitleTrackId, subId >= 0 {
            options.initialSubtitleTrackID = subId
        }
        let externalSubtitles = request.externalSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.title, language: $0.language)
        }
        options.nativeRemoteHLS = request.isTranscoded
        // Declared up front, the engine would hand them to the system along with an HLS stream, without their style.
        if !request.isTranscoded { options.externalSubtitles = externalSubtitles }
        showsStreamSubtitle = false

        _ = try await engine.load(
            url: request.url,
            startPosition: request.startPosition,
            options: options,
            audioSourceStreamIndex: request.isTranscoded ? nil : request.initialAudioStreamIndex.map(Int32.init),
            discTitleID: request.discTitleId,
            discPlaylist: request.discTitleId == nil ? request.blurayPlaylist.map { String(format: "%05d.mpls", $0) } : nil
        )
        if request.isTranscoded { externalSubtitles.forEach { engine.addExternalSubtitleTrack($0) } }
        if request.suppressNativeSubtitles {
            engine.clearSubtitle()
        } else if request.isTranscoded {
            selectSubtitleTrack(id: request.initialSubtitleTrackId)
        }
        // Asked for when Picture in Picture started, but it ends with the item.
        if engine.pictureInPictureActive { engine.setNativeSubtitleRendering(true) }
    }

    /// The system does not tell a TV from a speaker, so the user does.
    public func showPictureOnAirPlayReceiver() {
        engine.setAirPlayReceiverShowsVideo(true)
    }

    public func play() { engine.play() }
    public func pause() { engine.pause() }
    public func togglePlayPause() { engine.togglePlayPause() }
    public func stop() {
        abandonRestore()
        engine.stop()
    }
    public func setRate(_ rate: Float) { engine.setRate(rate) }
    public func setVolume(_ volume: Float) { engine.volume = volume }

    public func seek(to seconds: TimeInterval) async {
        await engine.seek(to: max(0, seconds))
    }

    public func seek(toDiscChapter id: Int) { engine.selectChapter(id: id) }

    public var measurements: OSMPlaybackMeasurements {
        var result = OSMPlaybackMeasurements()
        result.bufferedSeconds = engine.liveTelemetry?.forwardBufferSeconds
            ?? (engine.bufferedPosition > currentTimeValue ? engine.bufferedPosition - currentTimeValue : nil)
        result.droppedFrames = engine.liveTelemetry?.droppedFrameCount
        return result
    }

    /// Everything fetched for the loaded item so far. `nil` while that is unknown.
    public var downloadedBytes: Int64? {
        // The engine hands an original to the system over a connection inside the device, which says nothing about the
        // network, whereas the system fetches a converted stream itself.
        loadedRequest?.isTranscoded == true
            ? engine.liveTelemetry?.networkTransferredBytes
            : engine.liveTelemetry?.demuxerBytesFetched
    }

    public func selectAudioTrack(id: Int) {
        engine.selectAudioTrack(index: id)
    }

    public func selectSubtitleTrack(id: Int?) {
        if loadedRequest?.isTranscoded == true {
            // The system would go on drawing the subtitle of the stream underneath another one.
            engine.clearSubtitle()
            showsStreamSubtitle = id.map { $0 >= 0 && $0 < Self.externalSubtitleTrackIDBase } ?? false
            if showsStreamSubtitle {
                selectStreamSubtitle()
                return
            }
        }
        if let id, id >= 0 {
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
    }

    public func selectSidecarSubtitle(url: URL, httpHeaders: [String: String]? = nil) {
        engine.selectSidecarSubtitle(url: url, httpHeaders: httpHeaders)
    }

    public func prewarm(url: URL, httpHeaders: [String: String]) async {
        _ = await AetherEngine.prewarm(url: url, httpHeaders: httpHeaders)
    }

    /// Decodes a still from data the engine already holds. `nil` when that position is not cached.
    public func scrubStill(at seconds: TimeInterval) async -> CGImage? {
        guard hasStills else { return nil }
        return await engine.scrubThumbnail(atSeconds: seconds)
    }

    var hasStills: Bool { engine.supportsCacheBackedStills }

    public func releaseScrubStills() async {
        await engine.releaseScrubPreviewDecoders()
    }

    /// A small copy of the frame the system player shows, `nil` right after the first call.
    func frameOnScreen() -> CGImage? {
        guard let item = engine.currentAVPlayer?.currentItem else { return nil }
        if screenOutput?.item !== item {
            stopReadingFrames()
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 480,
                kCVPixelBufferHeightKey as String: 270
            ])
            item.add(output)
            screenOutput = (item, output)
        }
        guard let output = screenOutput?.output,
              let buffer = output.copyPixelBuffer(
                forItemTime: output.itemTime(forHostTime: CACurrentMediaTime()), itemTimeForDisplay: nil
              ) else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        return image
    }

    func stopReadingFrames() {
        if let screenOutput { screenOutput.item.remove(screenOutput.output) }
        screenOutput = nil
    }

    private static func formatVideoRange(_ format: VideoFormat) -> String {
        switch format {
        case .dolbyVision: return "Dolby Vision"
        case .hdr10Plus: return "HDR10+"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr: return "SDR"
        @unknown default: return String(describing: format).uppercased()
        }
    }
}

private struct OSMPlaybackRestoreError: LocalizedError {
    let errorDescription: String?
}
