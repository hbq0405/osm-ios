import Nuke
import NukeUI
import OSMCore
import SwiftUI

/// Shared Nuke pipeline: original image data is cached on disk, resized bitmaps in memory.
@MainActor
public enum OSMImagePipeline {
    /// Account that owns the images requested from now on. Cache entries are partitioned by it, and
    /// nothing is cached while signed out.
    public static var scope: OSMPreferenceScope = .global

    static let pipeline = ImagePipeline(
        configuration: .withDataCache(name: "com.onestopmedia.osm.images", sizeLimit: 500 * 1024 * 1024)
    )
    private static let prefetcher = ImagePrefetcher(pipeline: pipeline, destination: .diskCache)

    static func request(for url: URL, thumbnail: ImageRequest.ThumbnailOptions? = nil) -> ImageRequest {
        var request = ImageRequest(url: url)
        request.thumbnail = thumbnail
        if let key = OSMImageCacheKey.make(url: url, scope: scope) {
            request.imageID = key
        } else {
            request.options = [.disableMemoryCache, .disableDiskCache]
        }
        return request
    }

    /// Loads a single image for views that manage their own transitions. `nil` on failure or cancellation.
    public static func image(for url: URL) async -> PlatformImage? {
        try? await pipeline.image(for: request(for: url))
    }

    /// Loads a picture that is shown once and then not again for long, so it does not stay in memory.
    public static func image(for url: URL, maxPixelSize: CGFloat) async -> PlatformImage? {
        var request = request(for: url, thumbnail: .init(maxPixelSize: Float(maxPixelSize)))
        request.options.insert(.disableMemoryCache)
        return try? await pipeline.image(for: request)
    }

    /// Loads original raw image bytes through the shared pipeline (reusing the disk cache and account scope key).
    public static func data(for url: URL) async throws -> Data {
        let request = request(for: url)
        let (data, _) = try await pipeline.data(for: request)
        return data
    }

    /// Downloads images of upcoming list items to the disk cache at low priority.
    public static func prefetch(_ urls: [URL?]) {
        prefetcher.startPrefetching(with: urls.compactMap { $0.map { request(for: $0) } })
    }
}

/// Drop-in replacement for `AsyncImage` backed by `OSMImagePipeline`.
public struct OSMRemoteImage<Content: View>: View {
    public enum Decoding: Sendable {
        /// Decodes just enough pixels to fill the view.
        case fillingView
        /// Keeps enough detail for zooming in the full-screen photo viewers.
        case zoomable
    }

    private let url: URL?
    private let decoding: Decoding
    private let transaction: Transaction
    private let content: (AsyncImagePhase) -> Content

    public init(
        url: URL?,
        decoding: Decoding = .fillingView,
        transaction: Transaction = Transaction(),
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.url = url
        self.decoding = decoding
        self.transaction = transaction
        self.content = content
    }

    public var body: some View {
        GeometryReader { geo in
            // Rounded up so that small layout changes reuse the decoded bitmap.
            let size = CGSize(width: (geo.size.width / 50).rounded(.up) * 50, height: (geo.size.height / 50).rounded(.up) * 50)
            LazyImage(request: request(size: size), transaction: transaction) { state in
                content(phase(of: state))
            }
            .pipeline(OSMImagePipeline.pipeline)
            // LazyImage compares requests by cache identity only, so restart it explicitly when the
            // server endpoint or the target size changes.
            .id("\(url?.host() ?? ""):\(url?.port ?? 0)|\(decoding == .fillingView ? size : .zero)")
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func request(size: CGSize) -> ImageRequest? {
        guard let url, size.width > 0, size.height > 0 else { return nil }
        switch decoding {
        case .fillingView:
            return OSMImagePipeline.request(for: url, thumbnail: .init(size: size, unit: .points, contentMode: .aspectFill))
        case .zoomable:
            return OSMImagePipeline.request(for: url, thumbnail: .init(maxPixelSize: 4096))
        }
    }

    private func phase(of state: any LazyImageState) -> AsyncImagePhase {
        if let image = state.image { return .success(image) }
        if let error = state.error { return .failure(error) }
        return .empty
    }
}
