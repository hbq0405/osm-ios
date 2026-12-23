import CoreGraphics
import Foundation
import ImageIO
import OSMCore
import OSMOnnxRuntime
import UniformTypeIdentifiers

/// Makes a photo larger and clearer on this device with the model Real-ESRGAN x4v3.
public enum OSMPhotoUpscaler {
    public struct Result: Sendable {
        public let jpeg: Data
        /// The photo as it was, upright and at most 2048 pixels wide or high.
        public let before: CGImage
        public let photoSize: OSMPhotoUpscale.Size
        public let size: OSMPhotoUpscale.Size
    }

    public enum Failure: LocalizedError {
        case unreadablePhoto
        case outOfMemory
        case unwritableResult
        case model(String)

        public var errorDescription: String? {
            switch self {
            case .unreadablePhoto: return "无法读取这张照片的格式"
            case .outOfMemory: return "内存不足，无法修复这张照片"
            case .unwritableResult: return "无法生成修复后的照片"
            case .model(let message): return "AI 模型运行失败：\(message)"
            }
        }
    }

    /// `progress` gets the finished part from 0 to 1. Stops between two pieces when the task is cancelled.
    public static func upscale(
        photo: Data, scale: Int, model: Data, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Result {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
              let photoSize = uprightSize(of: source),
              let before = decode(source, longEdge: 2048),
              let input = decode(source, longEdge: OSMPhotoUpscale.maxInputEdge) else { throw Failure.unreadablePhoto }
        let plan = OSMPhotoUpscale.Plan(input: .init(width: input.width, height: input.height))
        let colorSpace = workingColorSpace(of: input)
        guard let canvas = context(plan.output, colorSpace) else { throw Failure.outOfMemory }
        try run(model, plan: plan, on: input, canvas: canvas, progress: progress)

        // Bound to what was read, which may differ from the sizes the server knows.
        let size = OSMPhotoUpscale.outputSize(of: photoSize, scale: scale)
        guard let enlarged = canvas.makeImage(), let finished = context(size, colorSpace) else { throw Failure.outOfMemory }
        draw(enlarged, in: finished)
        guard let image = finished.makeImage(), let jpeg = encode(image, metadata: metadata(of: source)) else {
            throw Failure.unwritableResult
        }
        try Task.checkCancellation()
        return Result(jpeg: jpeg, before: before, photoSize: photoSize, size: size)
    }

    private static func run(
        _ model: Data, plan: OSMPhotoUpscale.Plan, on photo: CGImage, canvas: CGContext, progress: (Double) -> Void
    ) throws {
        guard let input = context(plan.input, canvas.colorSpace ?? CGColorSpaceCreateDeviceRGB()) else { throw Failure.outOfMemory }
        draw(photo, in: input)
        guard let pixels = input.data?.assumingMemoryBound(to: UInt8.self),
              let result = canvas.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.outOfMemory }

        let (width, height) = (plan.tileSize.width, plan.tileSize.height)
        let factor = OSMPhotoUpscale.modelFactor
        var tileInput = [Float](repeating: 0, count: 3 * width * height)
        var tileOutput = [Float](repeating: 0, count: tileInput.count * factor * factor)
        try model.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { throw Failure.model("空文件") }
            var message: UnsafeMutablePointer<CChar>?
            guard let session = osm_onnx_open(start, bytes.count, &message) else { throw failure(message) }
            defer { osm_onnx_close(session) }
            for (index, tile) in plan.tiles.enumerated() {
                try Task.checkCancellation()
                plan.readTile(tile, from: pixels, bytesPerRow: input.bytesPerRow, into: &tileInput)
                if let message = osm_onnx_run(session, &tileInput, Int64(width), Int64(height), Int64(factor), &tileOutput) {
                    throw failure(message)
                }
                plan.addTile(tile, from: tileOutput, to: result, bytesPerRow: canvas.bytesPerRow)
                progress(Double(index + 1) / Double(plan.tiles.count))
            }
        }
        // Kept until here, `pixels` belongs to it.
        withExtendedLifetime(input) {}
    }

    private static func failure(_ message: UnsafeMutablePointer<CChar>?) -> Failure {
        guard let message else { return .model("未知错误") }
        defer { free(message) }
        return .model(String(cString: message))
    }

    // MARK: - Pictures

    private static func uprightSize(of source: CGImageSource) -> OSMPhotoUpscale.Size? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        // From 5 on the photo is stored lying on its side.
        let isOnItsSide = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return isOnItsSide ? .init(width: height, height: width) : .init(width: width, height: height)
    }

    /// Reads the photo upright and never larger than it is, without unpacking all of it first.
    private static func decode(_ source: CGImageSource, longEdge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge
        ] as [CFString: Any] as CFDictionary)
    }

    /// That of the photo, so that a wide one such as Display P3 is kept.
    private static func workingColorSpace(of image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb, space.supportsOutput,
           !CGColorSpaceUsesExtendedRange(space), !CGColorSpaceUsesITUR_2100TF(space) {
            return space
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    private static func context(_ size: OSMPhotoUpscale.Size, _ colorSpace: CGColorSpace) -> CGContext? {
        CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
    }

    private static func draw(_ image: CGImage, in context: CGContext) {
        let frame = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
    }

    /// When, where and with what the photo was taken, so that a copy is sorted beside it.
    private static func metadata(of source: CGImageSource) -> [CFString: Any] {
        guard let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [:] }
        func pick(_ group: CFString, _ keys: [CFString]) -> [CFString: Any] {
            (all[group] as? [CFString: Any] ?? [:]).filter { keys.contains($0.key) }
        }
        var kept: [CFString: Any] = [
            kCGImagePropertyExifDictionary: pick(kCGImagePropertyExifDictionary, [
                kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifOffsetTimeOriginal
            ]),
            kCGImagePropertyTIFFDictionary: pick(kCGImagePropertyTIFFDictionary, [
                kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel
            ])
        ]
        kept[kCGImagePropertyGPSDictionary] = all[kCGImagePropertyGPSDictionary]
        return kept
    }

    private static func encode(_ image: CGImage, metadata: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var properties = metadata
        properties[kCGImageDestinationLossyCompressionQuality] = 0.94
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
