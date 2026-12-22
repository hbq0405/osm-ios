#if canImport(UIKit)
import CoreText
import Foundation
import OSMCore
import SwiftAssRenderer
import SwiftLibass

/// Draws the events of one ASS script with libass, on a queue of its own.
///
/// `AssSubtitlesRenderer` of swift-ass-renderer only takes complete files, while the lines inside a video arrive one by
/// one as it plays. So this feeds libass directly and leaves turning its result into a picture to that package.
final class OSMASSRenderer: @unchecked Sendable {
    /// Where the video is on the screen, in points.
    struct Canvas: Equatable, Sendable {
        /// The whole picture, which may reach beyond the screen.
        let picture: CGRect
        /// The part of it on the screen.
        let visible: CGRect
        let videoSize: CGSize
        /// How much of the visible part is behind the controls, from its bottom edge.
        let covered: CGFloat
        /// Pixels per point.
        let scale: CGFloat
    }

    enum Frame: Sendable {
        case unchanged
        /// `nil` when there is nothing to show.
        case image(ProcessedImage?)
    }

    private struct Event: Hashable {
        let start: Int64
        let line: String
    }

    /// Takes over for fonts that are neither in the file nor on the device, and for characters another font lacks.
    private static let fallbackFamily = "Noto Sans SC"
    private static let registersFallbackFont: Bool = {
        guard let url = Bundle.module.url(forResource: "NotoSansSC-Regular", withExtension: "otf") else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    private let queue = DispatchQueue(label: "osm.ass-renderer", qos: .userInitiated)
    // Only used on the queue.
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?
    private var events: Set<Event> = []
    private var canvas: Canvas?

    init(script: OSMASSScript) {
        queue.async { [self] in
            _ = Self.registersFallbackFont
            guard let library = ass_library_init() else { return }
            self.library = library
            // libass would write every font it looks up to the console.
            ass_set_message_cb(library, { _, _, _, _ in }, nil)
            ass_set_extract_fonts(library, 1)
            for font in script.fonts {
                font.data.withUnsafeBytes { bytes in
                    ass_add_font(library, font.filename, bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count))
                }
            }
            guard let track = ass_new_track(library), let renderer = ass_renderer_init(library) else { return }
            self.track = track
            self.renderer = renderer
            let header = OSMASSLine.replacingPingFang(in: script.header, with: Self.fallbackFamily)
            ass_process_codec_private(track, header, Int32(header.utf8.count))
            // Not every file numbers its events. `events` keeps repeated ones out.
            ass_set_check_readorder(track, 0)
            ass_set_fonts(renderer, nil, Self.fallbackFamily, Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 1)
            // Lines without a fixed position stay on the screen when the picture is larger.
            ass_set_use_margins(renderer, 1)
        }
    }

    deinit {
        if let track { ass_free_track(track) }
        if let renderer { ass_renderer_done(renderer) }
        if let library { ass_library_done(library) }
    }

    func add(_ cues: [OSMRenderedSubtitleCue]) {
        queue.async { [self] in
            guard let track else { return }
            for cue in cues {
                guard case .ass(let line) = cue.content else { continue }
                let start = Int64((cue.startTime * 1000).rounded())
                guard events.insert(Event(start: start, line: line)).inserted else { continue }
                let text = OSMASSLine.replacingPingFang(in: line, with: Self.fallbackFamily)
                let length = Int64(((cue.endTime - cue.startTime) * 1000).rounded())
                ass_process_chunk(track, text, Int32(text.utf8.count), start, length)
            }
        }
    }

    func frame(at time: TimeInterval, on canvas: Canvas) async -> Frame {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.draw(at: time, on: canvas)) }
        }
    }

    private func draw(at time: TimeInterval, on newCanvas: Canvas) -> Frame {
        guard let renderer, let track else { return .image(nil) }
        let hasMoved = newCanvas != canvas
        if hasMoved {
            canvas = newCanvas
            setUp(renderer, for: newCanvas)
        }
        var change: Int32 = 0
        let first = ass_render_frame(renderer, track, Int64(time * 1000), &change)
        guard change != 0 || hasMoved else { return .unchanged }
        guard let first else { return .image(nil) }
        let images = linkedImages(from: first.pointee)
        return .image(BlendImagePipeline().process(images: images, boundingRect: imagesBoundingRect(images: images)))
    }

    private func setUp(_ renderer: OpaquePointer, for canvas: Canvas) {
        func pixels(_ points: CGFloat) -> Int32 { Int32((points * canvas.scale).rounded()) }
        let picture = canvas.picture, visible = canvas.visible
        ass_set_frame_size(renderer, pixels(visible.width), pixels(visible.height))
        ass_set_margins(
            renderer,
            pixels(picture.minY - visible.minY),
            pixels(visible.maxY - picture.maxY),
            pixels(picture.minX - visible.minX),
            pixels(visible.maxX - picture.maxX)
        )
        ass_set_storage_size(renderer, Int32(canvas.videoSize.width), Int32(canvas.videoSize.height))
        ass_set_line_position(renderer, min(100, canvas.covered / visible.height * 100))
    }
}
#endif
