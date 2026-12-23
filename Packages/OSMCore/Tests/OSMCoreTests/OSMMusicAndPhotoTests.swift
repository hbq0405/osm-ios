import CoreGraphics
import Foundation
import Testing
@testable import OSMCore

@Suite("Music queue")
struct OSMMusicQueueTests {
    private func song(_ number: Int, type: String = "Audio") throws -> OSMMediaItem {
        try JSONDecoder().decode(OSMMediaItem.self, from: Data(#"{"Id":"item-\#(number)","Name":"\#(number)","Type":"\#(type)"}"#.utf8))
    }

    private func page(_ numbers: ClosedRange<Int>, total: Int) throws -> OSMMusicTracksResponse {
        let items = numbers.map { #"{"Id":"item-\#($0)","Name":"\#($0)","Type":"Audio"}"# }.joined(separator: ",")
        return try JSONDecoder().decode(OSMMusicTracksResponse.self, from: Data(#"{"Items":[\#(items)],"TotalRecordCount":\#(total)}"#.utf8))
    }

    private func playlist(loaded: Int, total: Int) throws -> OSMMusicQueue {
        let songs = try (1...loaded).map { try song($0) }
        let query = OSMMusicTrackQuery(parentId: "", tab: "playlists", key: "7")
        return OSMMusicQueue(startingAt: songs[0], in: songs, rest: .init(query: query, nextStart: loaded, total: total))
    }

    @Test("230 songs go on from 200 to 201 without a gap or a repeat")
    func pagesWithoutGap() throws {
        var queue = try playlist(loaded: 200, total: 230)
        #expect(queue.totalCount == 230)
        #expect(!queue.needsMore)
        queue.select(180)
        #expect(queue.needsMore)
        // The list has shifted by one meanwhile, so the last known song comes again.
        queue.appendPage(try page(200...230, total: 230))
        #expect(queue.items.map(\.id) == (1...230).map { "item-\($0)" })
        #expect(!queue.hasMore && queue.totalCount == 230)
    }

    @Test("An empty page ends the list")
    func emptyPageEnds() throws {
        var queue = try playlist(loaded: 3, total: 9)
        queue.appendPage(try JSONDecoder().decode(OSMMusicTracksResponse.self, from: Data(#"{"Items":[],"TotalRecordCount":9}"#.utf8)))
        #expect(!queue.hasMore)
    }

    @Test("Removing songs keeps the current one, or moves on to the one after it")
    func removal() throws {
        var queue = try playlist(loaded: 5, total: 5)
        queue.select(2)
        #expect(queue.remove(at: 0) == false)
        #expect(queue.current?.id == "item-3")
        #expect(queue.remove(at: 1) == true)
        #expect(queue.current?.id == "item-4")
        queue.select(2)
        #expect(queue.remove(at: 2) == true)
        #expect(queue.current?.id == "item-4")
        _ = queue.remove(at: 1)
        #expect(queue.remove(at: 0) == true)
        #expect(queue.items.isEmpty && queue.current == nil)
    }

    @Test("Songs taken out of the queue do not come back with a later page")
    func removedStaysAway() throws {
        var queue = try playlist(loaded: 4, total: 6)
        _ = queue.remove(at: 3)
        queue.appendPage(try page(4...6, total: 6))
        #expect(queue.items.map(\.id) == ["item-1", "item-2", "item-3", "item-5", "item-6"])
    }

    @Test("Moving songs keeps the current one playing")
    func moving() throws {
        var queue = try playlist(loaded: 4, total: 4)
        queue.select(1)
        queue.move(from: IndexSet(integer: 1), to: 4)
        #expect(queue.items.map(\.name) == ["1", "3", "4", "2"])
        #expect(queue.current?.name == "2")
        queue.move(from: IndexSet([0, 3]), to: 2)
        #expect(queue.items.map(\.name) == ["3", "1", "2", "4"])
        #expect(queue.current?.name == "2")
    }

    @Test("Taking a song out of the playlist on the server moves the next page up")
    func playlistChanges() throws {
        var queue = try playlist(loaded: 200, total: 230)
        queue.playlistLostItem("item-9", playlist: "8")
        #expect(queue.rest?.nextStart == 200)
        queue.playlistLostItem("item-9", playlist: "7")
        #expect(queue.rest?.nextStart == 199 && queue.rest?.total == 229)
        queue.playlistWasDeleted("7")
        #expect(!queue.hasMore && queue.items.count == 200)
    }

    @Test("Only what is of the same kind plays together")
    func sameKind() throws {
        let list = [try song(1), try song(2, type: "Movie"), try song(3)]
        #expect(OSMMusicQueue(startingAt: list[0], in: list).items.map(\.name) == ["1", "3"])
        #expect(OSMMusicQueue(startingAt: list[1], in: list).items.map(\.name) == ["2"])
    }
}

@Suite("Music video sound")
struct OSMMusicVideoSyncTests {
    // An intro of 12 s, the song up to its 60th second, 20 s of dialogue, then the rest of it.
    private let json = #"{"Segments":[[0,60,12],[60,200,92],[5,5,300],[1,2]]}"#

    @Test("Maps the video onto the song, with nothing in intro and dialogue")
    func mapping() throws {
        let sync = try JSONDecoder().decode(OSMMusicVideoSync.self, from: Data(json.utf8))
        #expect(!sync.isPending && sync.segments.count == 2)
        #expect(sync.segments.songPosition(at: 5) == nil)
        #expect(sync.segments.upcomingSongPosition(at: 5) == 0)
        #expect(sync.segments.songPosition(at: 12) == 0)
        #expect(sync.segments.songPosition(at: 71) == 59)
        #expect(sync.segments.songPosition(at: 80) == nil)
        #expect(sync.segments.upcomingSongPosition(at: 80) == 60)
        #expect(sync.segments.songPosition(at: 100) == 68)
        #expect(sync.segments.songPosition(at: 240) == nil)
        #expect(sync.segments.upcomingSongPosition(at: 240) == nil)
    }

    @Test("Recognizes a comparison still being prepared")
    func pending() throws {
        let sync = try JSONDecoder().decode(OSMMusicVideoSync.self, from: Data(#"{"Pending":"cache"}"#.utf8))
        #expect(sync.isPending && sync.segments.isEmpty)
    }

    @Test("Waits, catches up or jumps by how far the song is off")
    func steps() {
        #expect(OSMMusicVideoSync.step(lag: 0.08, isAudible: false) == .inStep)
        #expect(OSMMusicVideoSync.step(lag: 0.2, isAudible: false) == .catchUp)
        #expect(OSMMusicVideoSync.step(lag: 0.2, isAudible: true) == .inStep)
        #expect(OSMMusicVideoSync.step(lag: -0.4, isAudible: true) == .wait)
        #expect(OSMMusicVideoSync.step(lag: -0.6, isAudible: true) == .jump)
        #expect(OSMMusicVideoSync.step(lag: 3, isAudible: false) == .jump)
    }
}

@Suite("Photo looks")
struct OSMPhotoBeautifyTests {
    /// Flat blocks of 8 by 8 pixels: a dark subject in front of a bright sky, skin against a dim room, and a landscape.
    private func scene(_ kind: String) -> [UInt8] {
        var pixels: [UInt8] = []
        for y in 0..<96 {
            for x in 0..<96 {
                let bx = x / 8, by = y / 8, k = (bx * 7 + by * 13) % 12
                let color: [Int]
                switch kind {
                case "backlit": color = by < 4 ? [250, 248 - k, 244 - k * 2] : [18 + k * 4, 16 + k * 3, 22 + k * 3]
                case "portrait":
                    color = (3..<9).contains(bx) ? [196 + k * 3, 150 + k * 3, 126 + k * 3] : [70 + k * 9, 74 + k * 7, 66 + k * 6]
                default: color = by < 5 ? [96 + k * 5, 140 + k * 6, 190 + k * 4] : [46 + k * 7, 88 + k * 9, 36 + k * 4]
                }
                pixels += color.map { UInt8($0) } + [255]
            }
        }
        return pixels
    }

    /// What the TV client's own code makes of these scenes: white balance, exposure, shadows, highlights, black and
    /// white point, then the colors in the middle of six blocks at 75 %.
    private static let reference: [(String, OSMPhotoBeautify.Preset, [Float], [Int])] = [
        ("backlit", .auto, [0.96208, 1.05636, 0.99213, 0.23467, 0.32553, 0.30882, 0.02640, 0.99170], [0xFEFDFC, 0xFEFBED, 0x352C36, 0x24202C, 0x392F38, 0x483A40]),
        ("backlit", .hdr, [0.96750, 1.04831, 0.99326, 0.23467, 0.48000, 0.42000, 0.03120, 0.99019], [0xFEFDFC, 0xFEFBE7, 0x3D323F, 0x211D2A, 0x423641, 0x503F47]),
        ("portrait", .portrait, [0.93372, 1.00852, 1.08127, -0.13806, 0.18000, 0.16000, 0.06500, 0.94202], [0x3E4842, 0xD8B39F, 0xC59E8A, 0xBC9580, 0x66655B, 0x898275]),
        ("portrait", .film, [0.95678, 1.00556, 1.05300, -0.12622, 0.10000, 0.22000, 0.06500, 0.95169], [0x3D433C, 0xDCB19A, 0xC79B84, 0xBE927A, 0x676356, 0x8B8070]),
        ("landscape", .auto, [1.10138, 0.92492, 1.00998, -0.07845, 0.14000, 0.14000, 0.06500, 0.93001], [0x5D7FC9, 0x9FC4F5, 0x447221, 0x2C5816, 0x4C7A24, 0x6D9F34]),
        ("landscape", .vivid, [1.09173, 0.93207, 1.00903, -0.08002, 0.16000, 0.18000, 0.06500, 0.91347], [0x5A82D2, 0x9ECAFA, 0x3F751B, 0x285B12, 0x477E1F, 0x6AA52E])
    ]

    @Test("Measures photos and picks the same corrections as the TV client")
    func adjustments() {
        for (kind, preset, expected, _) in Self.reference {
            let result = OSMPhotoBeautify.Adjustments(stats: .init(rgba: scene(kind)), preset: preset, strength: 0.75)
            let values = [
                result.whiteBalance.x, result.whiteBalance.y, result.whiteBalance.z, result.exposure, result.shadowLift,
                result.highlightCompress, result.blackPoint, result.whitePoint
            ]
            for (value, wanted) in zip(values, expected) { #expect(abs(value - wanted) < 0.0001, "\(kind) \(preset)") }
        }
    }

    @Test("Renders the same colors as the TV client")
    func rendering() async throws {
        // CI machines may have no GPU.
        guard let beautifier = OSMPhotoBeautifier() else { return }
        for (kind, preset, _, colors) in Self.reference {
            let rendered = try #require(await beautifier.render(image(scene(kind)), preset: preset, strength: 75))
            let pixels = try #require(OSMPhotoBeautifier.pixels(of: rendered, width: 96, height: 96))
            for ((x, y), color) in zip([(4, 4), (44, 4), (44, 44), (52, 60), (12, 84), (84, 92)], colors) {
                let offset = (y * 96 + x) * 4
                for (channel, shift) in [16, 8, 0].enumerated() {
                    let difference = Int(pixels[offset + channel]) - (color >> shift & 0xFF)
                    #expect(abs(difference) <= 2, "\(kind) \(preset) at \(x),\(y) channel \(channel): \(difference)")
                }
            }
        }
    }

    @Test("Does nothing when switched off, and keeps the size of the photo")
    func offAndSize() async throws {
        guard let beautifier = OSMPhotoBeautifier() else { return }
        let photo = image([UInt8](repeating: 120, count: 501 * 333 * 4), width: 501, height: 333)
        #expect(await beautifier.render(photo, preset: .off, strength: 75) == nil)
        let rendered = try #require(await beautifier.render(photo, preset: .auto, strength: 100))
        #expect(rendered.width == 501 && rendered.height == 333)
    }

    private func image(_ pixels: [UInt8], width: Int = 96, height: Int = 96) -> CGImage {
        CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }
}

@Suite("Photo upscaling")
struct OSMPhotoUpscaleTests {
    /// Stands in for the model: repeats every pixel four times in both directions, whatever is around it.
    private func enlarge(_ pixels: [UInt8], _ size: OSMPhotoUpscale.Size) -> (plan: OSMPhotoUpscale.Plan, result: [UInt8]) {
        let plan = OSMPhotoUpscale.Plan(input: size)
        let tile = plan.tileSize
        var result = [UInt8](repeating: 0, count: plan.output.width * plan.output.height * 4)
        var input = [Float](repeating: 0, count: 3 * tile.width * tile.height)
        var output = [Float](repeating: 0, count: 3 * tile.width * tile.height * 16)
        for piece in plan.tiles {
            plan.readTile(piece, from: pixels, bytesPerRow: size.width * 4, into: &input)
            for color in 0..<3 {
                for y in 0..<tile.height * 4 {
                    for x in 0..<tile.width * 4 {
                        output[(color * tile.height * 4 + y) * tile.width * 4 + x] =
                            input[(color * tile.height + y / 4) * tile.width + x / 4]
                    }
                }
            }
            plan.addTile(piece, from: output, to: &result, bytesPerRow: plan.output.width * 4)
        }
        return (plan, result)
    }

    // A single piece, exactly one, a last one narrower than the overlap, and several in both directions.
    @Test("Pieces join without a seam", arguments: [(50, 30), (192, 192), (195, 20), (400, 250)])
    func seamless(width: Int, height: Int) {
        let pixels = (0..<width * height * 4).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 7) }
        let (plan, result) = enlarge(pixels, .init(width: width, height: height))
        #expect(plan.output == .init(width: width * 4, height: height * 4))
        var worst = 0
        for y in 0..<height * 4 {
            for x in 0..<width * 4 {
                for color in 0..<3 {
                    let expected = Int(pixels[(y / 4 * width + x / 4) * 4 + color])
                    worst = max(worst, abs(expected - Int(result[(y * width * 4 + x) * 4 + color])))
                }
            }
        }
        #expect(worst <= 2)
    }

    @Test("The model's odd values neither crash nor wrap around")
    func oddValues() {
        let plan = OSMPhotoUpscale.Plan(input: .init(width: 1, height: 1))
        var output = [Float](repeating: .nan, count: 48)
        output.replaceSubrange(16..<32, with: repeatElement(7, count: 16))
        output.replaceSubrange(32..<48, with: repeatElement(-1, count: 16))
        var result = [UInt8](repeating: 0, count: 64)
        plan.addTile(plan.tiles[0], from: output, to: &result, bytesPerRow: 16)
        #expect(Array(result[0..<3]) == [0, 255, 0])
    }

    @Test("The output is bounded and keeps the shape of the photo")
    func sizes() {
        #expect(OSMPhotoUpscale.outputSize(of: .init(width: 500, height: 400), scale: 2) == .init(width: 1000, height: 800))
        #expect(OSMPhotoUpscale.outputSize(of: .init(width: 1600, height: 1200), scale: 4) == .init(width: 3840, height: 2880))
        #expect(OSMPhotoUpscale.outputSize(of: .init(width: 6048, height: 8064), scale: 2) == .init(width: 2160, height: 2880))
    }
}
