import Foundation

/// How a photo is brought through the super-resolution model, which makes everything four times as wide and high.
/// It is given one piece after another, joined the same way as in the web client.
public enum OSMPhotoUpscale {
    public struct Size: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        public var longEdge: Int { max(width, height) }

        /// Never enlarges.
        func fitting(longEdge limit: Int) -> Size {
            guard longEdge > limit else { return self }
            let ratio = Double(limit) / Double(longEdge)
            return Size(width: max(1, Int((Double(width) * ratio).rounded())), height: max(1, Int((Double(height) * ratio).rounded())))
        }
    }

    public static let modelFactor = 4
    /// The longest edge the model is given. Its output is held in memory as a whole, at most 3840 × 3840 pixels or 59 MB.
    public static let maxInputEdge = 960

    /// The size of the finished picture. Smaller than the photo when that is larger than what a device can work on.
    public static func outputSize(of photo: Size, scale: Int) -> Size {
        Size(width: photo.width * scale, height: photo.height * scale).fitting(longEdge: scale >= 4 ? 3840 : 2880)
    }

    /// One piece of the picture. All of them have the same size, so those at the edges reach beyond the picture.
    public struct Tile: Sendable, Equatable {
        /// Where the piece starts in the input, possibly outside of it.
        let x: Int
        let y: Int
        /// The part of the output it covers, and how much it fades out towards each neighbour.
        let columns: Span
        let rows: Span
    }

    struct Span: Sendable, Equatable {
        let range: Range<Int>
        let fadesIn: Bool
        let fadesOut: Bool

        /// Adds up to 1 with that of the neighbour wherever both cover the output.
        func weight(at position: Int, fade: Int) -> Float {
            var weight: Float = 1
            if fadesIn, position - range.lowerBound < fade {
                weight = Float(position - range.lowerBound + 1) / Float(fade + 1)
            }
            if fadesOut, range.upperBound - position <= fade {
                weight = min(weight, Float(range.upperBound - position) / Float(fade + 1))
            }
            return weight
        }
    }

    public struct Plan: Sendable, Equatable {
        /// What a piece adds to the picture, and what it only sees around that.
        static let core = 192
        static let margin = 16
        /// The part of the margin that is blended with the neighbour.
        static let overlap = 6
        static let fade = overlap * 2 * modelFactor

        public let input: Size
        public let output: Size
        public let tileSize: Size
        public let tiles: [Tile]

        public init(input: Size) {
            self.input = input
            output = Size(width: input.width * modelFactor, height: input.height * modelFactor)
            let isSingle = input.longEdge <= Self.core
            let edge = Self.core + Self.margin * 2
            tileSize = isSingle ? input : Size(width: edge, height: edge)
            let margin = isSingle ? 0 : Self.margin
            let columns = Self.spans(over: input.width)
            let rows = Self.spans(over: input.height)
            tiles = rows.enumerated().flatMap { row, rowSpan in
                columns.enumerated().map { column, columnSpan in
                    Tile(x: column * Self.core - margin, y: row * Self.core - margin, columns: columnSpan, rows: rowSpan)
                }
            }
        }

        private static func spans(over length: Int) -> [Span] {
            let count = (length + core - 1) / core
            return (0..<count).map { index in
                let start = index == 0 ? 0 : index * core - overlap
                // The last piece may be narrower than the overlap. The one before it then fades out beyond the picture.
                let end = index == count - 1 ? length : (index + 1) * core + overlap
                return Span(range: start * modelFactor..<end * modelFactor, fadesIn: index > 0, fadesOut: index < count - 1)
            }
        }

        /// Fills the model's input, one plane per color from 0 to 1. Beyond the picture its edge is repeated.
        public func readTile(_ tile: Tile, from pixels: UnsafePointer<UInt8>, bytesPerRow: Int, into planes: UnsafeMutablePointer<Float>) {
            let plane = tileSize.width * tileSize.height
            for row in 0..<tileSize.height {
                let line = pixels + min(max(tile.y + row, 0), input.height - 1) * bytesPerRow
                for column in 0..<tileSize.width {
                    let pixel = line + min(max(tile.x + column, 0), input.width - 1) * 4
                    let index = row * tileSize.width + column
                    for color in 0..<3 { planes[color * plane + index] = Float(pixel[color]) / 255 }
                }
            }
        }

        /// Adds the model's output to the picture, which has to start out black.
        public func addTile(_ tile: Tile, from planes: UnsafePointer<Float>, to pixels: UnsafeMutablePointer<UInt8>, bytesPerRow: Int) {
            let width = tileSize.width * modelFactor
            let plane = width * tileSize.height * modelFactor
            let columnWeights = tile.columns.range.map { tile.columns.weight(at: $0, fade: Self.fade) }
            for y in tile.rows.range.clamped(to: 0..<output.height) {
                let rowWeight = tile.rows.weight(at: y, fade: Self.fade)
                let source = (y - tile.y * modelFactor) * width - tile.x * modelFactor
                for x in tile.columns.range.clamped(to: 0..<output.width) {
                    let weight = rowWeight * columnWeights[x - tile.columns.range.lowerBound] * 255
                    let pixel = pixels + y * bytesPerRow + x * 4
                    for color in 0..<3 {
                        let value = planes[color * plane + source + x]
                        // Written so that "not a number" becomes black instead of a crash.
                        let added = value > 0 ? Int(min(value, 1) * weight + 0.5) : 0
                        pixel[color] = UInt8(min(Int(pixel[color]) + added, 255))
                    }
                }
            }
        }
    }
}
