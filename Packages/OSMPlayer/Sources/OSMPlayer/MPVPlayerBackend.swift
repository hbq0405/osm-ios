import Foundation
import Libmpv
import OSMCore
import QuartzCore
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Secondary hardware decoding backend powered by `MPVKit` (`libmpv` + `hwdec=videotoolbox` + `libass`).
/// Ideal for complex styled anime ASS/SSA subtitles and obscure containers where `libass` shines.
@MainActor
public final class MPVPlayerBackend {
    public var onStatusChange: ((OSMPlaybackStatus) -> Void)?
    public var onTimeChange: ((TimeInterval, TimeInterval) -> Void)?
    public var onDiagnosticsChange: ((OSMPlayerDiagnostics) -> Void)?
    public var onTracksChange: (([OSMPlayerTrack], Int?, [OSMPlayerTrack], Int?) -> Void)?

    private nonisolated(unsafe) var mpvHandle: OpaquePointer?
    private weak var metalLayer: CAMetalLayer?
    private var eventQueue = DispatchQueue(label: "osm.ios.mpv.events", qos: .userInitiated)
    private var isEventLoopRunning = false
    private var currentDuration: TimeInterval = 0
    private var currentTimeValue: TimeInterval = 0
    private var diagnostics = OSMPlayerDiagnostics()
    private var pendingRequest: OSMPlaybackLoadRequest?

    public init() {
        diagnostics.engine = .mpv
        diagnostics.videoDecoder = "libmpv + VideoToolbox (HW)"
    }

    deinit {
        if let handle = mpvHandle {
            mpv_terminate_destroy(handle)
        }
    }

    public func attach(metalLayer: CAMetalLayer) {
        self.metalLayer = metalLayer
        if mpvHandle == nil {
            setupMPV(with: metalLayer)
        }
        if let pending = pendingRequest {
            pendingRequest = nil
            loadInternal(pending)
        }
    }

    private func setupMPV(with layer: CAMetalLayer) {
        guard let handle = mpv_create() else {
            onStatusChange?(.failed("初始化 libmpv 引擎失败"))
            return
        }

        var rawLayerPtr = Unmanaged.passUnretained(layer).toOpaque()
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &rawLayerPtr)
        mpv_set_option_string(handle, "vo", "gpu-next")
        mpv_set_option_string(handle, "gpu-api", "vulkan")
        mpv_set_option_string(handle, "gpu-context", "moltenvk")
        mpv_set_option_string(handle, "hwdec", "videotoolbox")
        mpv_set_option_string(handle, "hwdec-codecs", "all")
        mpv_set_option_string(handle, "subs-match-os-language", "yes")
        mpv_set_option_string(handle, "sub-ass", "yes")
        mpv_set_option_string(handle, "sub-ass-override", "no")
        mpv_set_option_string(handle, "keep-open", "no")
        mpv_set_option_string(handle, "cache", "yes")
        mpv_set_option_string(handle, "demuxer-max-bytes", "96MiB")
        mpv_set_option_string(handle, "demuxer-max-back-bytes", "32MiB")

        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            onStatusChange?(.failed("libmpv 启动失败"))
            return
        }

        mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 5, "hwdec-current", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 6, "audio-codec-name", MPV_FORMAT_STRING)
        mpv_observe_property(handle, 7, "track-list/count", MPV_FORMAT_INT64)

        self.mpvHandle = handle
        startEventLoop(handle: handle)
    }

    public func load(_ request: OSMPlaybackLoadRequest) {
        if mpvHandle == nil {
            pendingRequest = request
            if let layer = metalLayer {
                setupMPV(with: layer)
                if mpvHandle != nil {
                    pendingRequest = nil
                    loadInternal(request)
                }
            }
            return
        }
        loadInternal(request)
    }

    private func loadInternal(_ request: OSMPlaybackLoadRequest) {
        guard let handle = mpvHandle else { return }
        onStatusChange?(.loading)

        mpv_set_option_string(handle, "user-agent", request.userAgent)
        let extraHeaders = request.httpHeaders
            .filter { $0.key.lowercased() != "user-agent" }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: ",")
        if !extraHeaders.isEmpty {
            mpv_set_option_string(handle, "http-header-fields", extraHeaders)
        }
        if request.startPosition > 0 {
            mpv_set_option_string(handle, "start", String(format: "%.2f", request.startPosition))
        } else {
            mpv_set_option_string(handle, "start", "0")
        }

        command(["loadfile", request.url.absoluteString, "replace"])
        for sub in request.externalSubtitles {
            command(["sub-add", sub.url.absoluteString, "auto", sub.title])
        }
        mpv_set_property_string(handle, "pause", "no")
    }

    public func play() {
        guard let handle = mpvHandle else { return }
        mpv_set_property_string(handle, "pause", "no")
    }

    public func pause() {
        guard let handle = mpvHandle else { return }
        mpv_set_property_string(handle, "pause", "yes")
    }

    public func togglePlayPause() {
        command(["cycle", "pause"])
    }

    public func stop() {
        command(["stop"])
        onStatusChange?(.idle)
    }

    public func seek(to seconds: TimeInterval) {
        command(["seek", String(format: "%.3f", max(0, seconds)), "absolute"])
    }

    public func setRate(_ rate: Float) {
        guard let handle = mpvHandle else { return }
        mpv_set_property_string(handle, "speed", String(format: "%.2f", rate))
    }

    public func selectAudioTrack(id: Int) {
        guard let handle = mpvHandle else { return }
        mpv_set_property_string(handle, "aid", String(id))
    }

    public func selectSubtitleTrack(id: Int?) {
        guard let handle = mpvHandle else { return }
        if let id, id > 0 {
            mpv_set_property_string(handle, "sid", String(id))
        } else {
            mpv_set_property_string(handle, "sid", "no")
        }
    }

    public func selectSidecarSubtitle(url: URL) {
        command(["sub-add", url.absoluteString, "select"])
    }

    public func setSubtitleDelay(_ seconds: Double) {
        guard let handle = mpvHandle else { return }
        mpv_set_property_string(handle, "sub-delay", String(format: "%.3f", seconds))
    }

    private func command(_ args: [String]) {
        guard let handle = mpvHandle else { return }
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        cStrings.withUnsafeMutableBufferPointer { buffer in
            var constPtrs: [UnsafePointer<CChar>?] = buffer.map { UnsafePointer($0) }
            _ = constPtrs.withUnsafeMutableBufferPointer { ptrBuf in
                mpv_command(handle, ptrBuf.baseAddress)
            }
        }
    }

    private func startEventLoop(handle: OpaquePointer) {
        guard !isEventLoopRunning else { return }
        isEventLoopRunning = true
        let rawAddress = UInt(bitPattern: handle)
        eventQueue.async { [weak self] in
            guard let mpv = OpaquePointer(bitPattern: rawAddress) else { return }
            while true {
                guard let eventPtr = mpv_wait_event(mpv, 0.25) else { continue }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_SHUTDOWN {
                    break
                }
                if event.event_id == MPV_EVENT_NONE {
                    if self == nil { break }
                    continue
                }
                switch event.event_id {
                case MPV_EVENT_FILE_LOADED:
                    Task { @MainActor [weak self] in
                        self?.onStatusChange?(.playing)
                        self?.refreshTrackList()
                    }
                case MPV_EVENT_END_FILE:
                    if let endInfo = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee {
                        let reason = endInfo.reason
                        Task { @MainActor [weak self] in
                            if reason == MPV_END_FILE_REASON_EOF {
                                self?.onStatusChange?(.ended)
                            } else if reason == MPV_END_FILE_REASON_ERROR {
                                self?.onStatusChange?(.failed("MPV 播放中断，请切换 Aether 硬解重试"))
                            }
                        }
                    }
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let prop = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee,
                          let namePtr = prop.name else { continue }
                    let propName = String(cString: namePtr)
                    switch propName {
                    case "time-pos":
                        if prop.format == MPV_FORMAT_DOUBLE, let val = prop.data?.assumingMemoryBound(to: Double.self).pointee {
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.currentTimeValue = val
                                self.onTimeChange?(val, self.currentDuration)
                            }
                        }
                    case "duration":
                        if prop.format == MPV_FORMAT_DOUBLE, let val = prop.data?.assumingMemoryBound(to: Double.self).pointee {
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.currentDuration = val
                                self.onTimeChange?(self.currentTimeValue, val)
                            }
                        }
                    case "pause":
                        if prop.format == MPV_FORMAT_FLAG, let flag = prop.data?.assumingMemoryBound(to: Int32.self).pointee {
                            Task { @MainActor [weak self] in
                                self?.onStatusChange?(flag != 0 ? .paused : .playing)
                            }
                        }
                    case "paused-for-cache":
                        if prop.format == MPV_FORMAT_FLAG, let flag = prop.data?.assumingMemoryBound(to: Int32.self).pointee, flag != 0 {
                            Task { @MainActor [weak self] in
                                self?.onStatusChange?(.buffering)
                            }
                        }
                    case "hwdec-current":
                        if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                            let hw = String(cString: cstr)
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.diagnostics.engine = .mpv
                                self.diagnostics.videoDecoder = hw.isEmpty || hw == "no" ? "libmpv (SW)" : "libmpv · \(hw) (HW)"
                                self.onDiagnosticsChange?(self.diagnostics)
                            }
                        }
                    case "audio-codec-name":
                        if prop.format == MPV_FORMAT_STRING, let cstr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                            let codec = String(cString: cstr)
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                self.diagnostics.audioDecoder = codec.uppercased()
                                self.onDiagnosticsChange?(self.diagnostics)
                            }
                        }
                    case "track-list/count":
                        Task { @MainActor [weak self] in
                            self?.refreshTrackList()
                        }
                    default:
                        break
                    }
                default:
                    break
                }
            }
        }
    }

    private func refreshTrackList() {
        guard let handle = mpvHandle else { return }
        var count: Int64 = 0
        guard mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else { return }

        var audios: [OSMPlayerTrack] = []
        var subs: [OSMPlayerTrack] = []
        var activeAudio: Int?
        var activeSub: Int?

        for i in 0..<Int(count) {
            guard let type = stringProperty(handle, "track-list/\(i)/type") else { continue }
            var trackId: Int64 = 0
            mpv_get_property(handle, "track-list/\(i)/id", MPV_FORMAT_INT64, &trackId)
            var selected: Int32 = 0
            mpv_get_property(handle, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &selected)
            var external: Int32 = 0
            mpv_get_property(handle, "track-list/\(i)/external", MPV_FORMAT_FLAG, &external)

            let title = stringProperty(handle, "track-list/\(i)/title")
            let lang = stringProperty(handle, "track-list/\(i)/lang")
            let codec = stringProperty(handle, "track-list/\(i)/codec")
            let label = [title, lang?.uppercased(), codec?.uppercased()]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: " · ")

            let track = OSMPlayerTrack(
                id: Int(trackId),
                title: label.isEmpty ? "轨道 #\(trackId)" : label,
                language: lang,
                codec: codec,
                isExternal: external != 0
            )
            if type == "audio" {
                audios.append(track)
                if selected != 0 { activeAudio = Int(trackId) }
            } else if type == "sub" {
                subs.append(track)
                if selected != 0 { activeSub = Int(trackId) }
            }
        }
        onTracksChange?(audios, activeAudio, subs, activeSub)
    }

    private func stringProperty(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let cstr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }
}

#if os(iOS)
public struct OSMMPVVideoSurface: UIViewRepresentable {
    public let backend: MPVPlayerBackend

    public init(backend: MPVPlayerBackend) {
        self.backend = backend
    }

    public func makeUIView(context: Context) -> MPVMetalHostView {
        let view = MPVMetalHostView()
        backend.attach(metalLayer: view.metalLayer)
        return view
    }

    public func updateUIView(_ uiView: MPVMetalHostView, context: Context) {}

    public final class MPVMetalHostView: UIView {
        public override class var layerClass: AnyClass { CAMetalLayer.self }
        public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

        public override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            metalLayer.framebufferOnly = true
            metalLayer.contentsScale = UIScreen.main.scale
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}
#elseif os(macOS)
public struct OSMMPVVideoSurface: NSViewRepresentable {
    public let backend: MPVPlayerBackend

    public init(backend: MPVPlayerBackend) {
        self.backend = backend
    }

    public func makeNSView(context: Context) -> MPVMetalHostView {
        let view = MPVMetalHostView()
        backend.attach(metalLayer: view.metalLayer)
        return view
    }

    public func updateNSView(_ nsView: MPVMetalHostView, context: Context) {}

    public final class MPVMetalHostView: NSView {
        public let metalLayer = CAMetalLayer()

        public override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            metalLayer.framebufferOnly = true
            layer = metalLayer
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}
#endif
