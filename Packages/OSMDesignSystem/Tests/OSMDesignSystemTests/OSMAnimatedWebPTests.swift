import CoreGraphics
import Foundation
import ImageIO
import OSMDesignSystem
import Testing
import UniformTypeIdentifiers

@Suite("OSMAnimatedWebP")
struct OSMAnimatedWebPTests {
    @Test("Detects Animated WebP via VP8X animation bit and ANIM chunk")
    func detectsAnimatedWebP() {
        let animated = WebPTestFixture.makeAnimatedWebP(
            canvasWidth: 8,
            canvasHeight: 8,
            frames: [
                .init(x: 0, y: 0, w: 8, h: 8, durationMs: 80, r: 255, g: 0, b: 0),
                .init(x: 4, y: 4, w: 4, h: 4, durationMs: 120, r: 0, g: 255, b: 0)
            ]
        )
        #expect(OSMAnimatedWebP.isAnimatedWebP(animated))

        // Works even when passed a Data slice with non-zero startIndex.
        let prefixed = Data([0xAA, 0xBB, 0xCC]) + animated
        let slice = prefixed.dropFirst(3)
        #expect(slice.startIndex == 3)
        #expect(OSMAnimatedWebP.isAnimatedWebP(slice))
    }

    @Test("Detects Animated WebP when only ANIM chunk is present")
    func detectsAnimChunkFallback() {
        let vp8xNoAnimFlag: [UInt8] = [0x10, 0, 0, 0] + WebPTestFixture.le24(0) + WebPTestFixture.le24(0)
        let animPayload: [UInt8] = [0, 0, 0, 0, 0, 0]
        let body = Array("WEBP".utf8)
            + WebPTestFixture.chunk("VP8X", vp8xNoAnimFlag)
            + WebPTestFixture.chunk("ANIM", animPayload)
        let data = Data(Array("RIFF".utf8) + WebPTestFixture.le32(UInt32(body.count)) + body)

        #expect(OSMAnimatedWebP.isAnimatedWebP(data))
    }

    @Test("Rejects static WebP, PNG, empty, truncated, and overflowing chunk headers")
    func rejectsStaticAndMalformedData() {
        let staticWebP = WebPTestFixture.makeStaticWebP(w: 4, h: 4, r: 10, g: 20, b: 30)
        #expect(!OSMAnimatedWebP.isAnimatedWebP(staticWebP))

        let staticVP8XPayload: [UInt8] = [0x10, 0, 0, 0] + WebPTestFixture.le24(3) + WebPTestFixture.le24(3)
        let staticVP8XBody = Array("WEBP".utf8)
            + WebPTestFixture.chunk("VP8X", staticVP8XPayload)
            + WebPTestFixture.chunk("VP8L", WebPTestFixture.makeSolidVP8L(w: 4, h: 4, r: 10, g: 20, b: 30, a: 255))
        let staticVP8X = Data(Array("RIFF".utf8) + WebPTestFixture.le32(UInt32(staticVP8XBody.count)) + staticVP8XBody)
        #expect(!OSMAnimatedWebP.isAnimatedWebP(staticVP8X))

        let pngData = WebPTestFixture.makePNG(width: 8, height: 8)
        #expect(!OSMAnimatedWebP.isAnimatedWebP(pngData))

        #expect(!OSMAnimatedWebP.isAnimatedWebP(Data()))
        #expect(!OSMAnimatedWebP.isAnimatedWebP(Data("RIFF1234WEBP".utf8)))

        // Malformed chunk with 0xFFFFFFFF size must terminate cleanly without overflowing.
        let overflowBody = Array("WEBP".utf8) + Array("JUNK".utf8) + [0xFF, 0xFF, 0xFF, 0xFF] + [0, 0, 0, 0]
        let overflowData = Data(Array("RIFF".utf8) + WebPTestFixture.le32(UInt32(overflowBody.count)) + overflowBody)
        #expect(!OSMAnimatedWebP.isAnimatedWebP(overflowData))
    }

    @Test("Decodes multi-frame delta Animated WebP with accurate timing and multi-loop consistency")
    func decodesMultiFrameSequence() throws {
        let webp = WebPTestFixture.makeAnimatedWebP(
            canvasWidth: 8,
            canvasHeight: 8,
            loopCount: 0,
            frames: [
                .init(x: 0, y: 0, w: 8, h: 8, durationMs: 80, r: 255, g: 0, b: 0),
                .init(x: 4, y: 4, w: 4, h: 4, durationMs: 120, r: 0, g: 255, b: 0),
                // Sub-threshold 10ms delay should fall back to 0.08s
                .init(x: 0, y: 4, w: 4, h: 4, durationMs: 10, r: 0, g: 0, b: 255)
            ]
        )

        let sequence = try #require(OSMAnimatedWebPSequence(data: webp))
        #expect(sequence.frameCount == 3)
        #expect(sequence.loopCount == 0)
        #expect(abs(sequence.frameDurations[0] - 0.08) < 0.001)
        #expect(abs(sequence.frameDurations[1] - 0.12) < 0.001)
        #expect(abs(sequence.frameDurations[2] - 0.08) < 0.001)

        // Verify two full loops to ensure kCGImageSourceShouldCache: false keeps compositing consistent.
        for _ in 0..<2 {
            let f0 = try #require(sequence.decodeFrame(at: 0, maxPixelSize: 4))
            #expect(f0.width == 4 && f0.height == 4)
            #expect(WebPTestFixture.sampleRGBA(f0, x: 0, y: 0) == [255, 0, 0, 255])
            #expect(WebPTestFixture.sampleRGBA(f0, x: 3, y: 3) == [255, 0, 0, 255])

            let f1 = try #require(sequence.decodeFrame(at: 1, maxPixelSize: 4))
            #expect(WebPTestFixture.sampleRGBA(f1, x: 0, y: 0) == [255, 0, 0, 255])
            #expect(WebPTestFixture.sampleRGBA(f1, x: 3, y: 3) == [0, 255, 0, 255])

            let f2 = try #require(sequence.decodeFrame(at: 2, maxPixelSize: 4))
            #expect(WebPTestFixture.sampleRGBA(f2, x: 0, y: 0) == [255, 0, 0, 255])
            #expect(WebPTestFixture.sampleRGBA(f2, x: 0, y: 3) == [0, 0, 255, 255])
            #expect(WebPTestFixture.sampleRGBA(f2, x: 3, y: 3) == [0, 255, 0, 255])
        }

        // Out-of-bounds indices return nil cleanly.
        #expect(sequence.decodeFrame(at: -1, maxPixelSize: 4) == nil)
        #expect(sequence.decodeFrame(at: 3, maxPixelSize: 4) == nil)
    }

    @Test("Rejects single-frame images in OSMAnimatedWebPSequence and decodes them as static images")
    func handlesStaticFallback() throws {
        let staticWebP = WebPTestFixture.makeStaticWebP(w: 16, h: 16, r: 42, g: 128, b: 200)
        #expect(OSMAnimatedWebPSequence(data: staticWebP) == nil)

        let decodedWebP = try #require(OSMAnimatedWebP.decodeStaticImage(from: staticWebP, maxPixelSize: 8))
        #expect(decodedWebP.size.width > 0)

        let png = WebPTestFixture.makePNG(width: 16, height: 16)
        #expect(OSMAnimatedWebPSequence(data: png) == nil)
        let decodedPNG = try #require(OSMAnimatedWebP.decodeStaticImage(from: png, maxPixelSize: 8))
        #expect(decodedPNG.size.width > 0)
    }
}

private enum WebPTestFixture {
    struct Frame {
        let x: UInt32
        let y: UInt32
        let w: UInt32
        let h: UInt32
        let durationMs: UInt32
        let r: UInt8
        let g: UInt8
        let b: UInt8
    }

    static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    static func le24(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF)]
    }

    static func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    static func chunk(_ fourcc: String, _ payload: [UInt8]) -> [UInt8] {
        var out = Array(fourcc.utf8) + le32(UInt32(payload.count)) + payload
        if (payload.count & 1) == 1 { out.append(0) }
        return out
    }

    private struct BitWriter {
        var bytes: [UInt8] = []
        var cur: UInt64 = 0
        var bits = 0

        mutating func write(_ val: UInt32, _ count: Int) {
            cur |= (UInt64(val) << bits)
            bits += count
            while bits >= 8 {
                bytes.append(UInt8(cur & 0xFF))
                cur >>= 8
                bits -= 8
            }
        }

        mutating func finish() -> [UInt8] {
            if bits > 0 { bytes.append(UInt8(cur & 0xFF)) }
            return bytes
        }
    }

    static func makeSolidVP8L(w: UInt32, h: UInt32, r: UInt8, g: UInt8, b: UInt8, a: UInt8) -> [UInt8] {
        var bw = BitWriter()
        bw.write(0x2F, 8)
        bw.write(w - 1, 14)
        bw.write(h - 1, 14)
        bw.write(1, 1)
        bw.write(0, 3)
        bw.write(0, 1)
        bw.write(0, 1)
        bw.write(0, 1)

        func writeSingleSymbol(_ sym: UInt32) {
            bw.write(1, 1)
            bw.write(0, 1)
            if sym <= 1 {
                bw.write(0, 1)
                bw.write(sym, 1)
            } else {
                bw.write(1, 1)
                bw.write(sym, 8)
            }
        }

        writeSingleSymbol(UInt32(g))
        writeSingleSymbol(UInt32(r))
        writeSingleSymbol(UInt32(b))
        writeSingleSymbol(UInt32(a))
        writeSingleSymbol(0)
        return bw.finish()
    }

    static func makeStaticWebP(w: UInt32, h: UInt32, r: UInt8, g: UInt8, b: UInt8) -> Data {
        let body = Array("WEBP".utf8) + chunk("VP8L", makeSolidVP8L(w: w, h: h, r: r, g: g, b: b, a: 255))
        return Data(Array("RIFF".utf8) + le32(UInt32(body.count)) + body)
    }

    static func makeAnimatedWebP(
        canvasWidth: UInt32,
        canvasHeight: UInt32,
        loopCount: UInt16 = 0,
        frames: [Frame]
    ) -> Data {
        let vp8x: [UInt8] = [0x12, 0, 0, 0] + le24(canvasWidth - 1) + le24(canvasHeight - 1)
        let anim: [UInt8] = [0, 0, 0, 0] + le16(loopCount)
        var body = Array("WEBP".utf8) + chunk("VP8X", vp8x) + chunk("ANIM", anim)

        for f in frames {
            var payload: [UInt8] = []
            payload += le24(f.x / 2)
            payload += le24(f.y / 2)
            payload += le24(f.w - 1)
            payload += le24(f.h - 1)
            payload += le24(f.durationMs)
            payload.append(0x00) // blend over, no dispose
            payload += chunk("VP8L", makeSolidVP8L(w: f.w, h: f.h, r: f.r, g: f.g, b: f.b, a: 255))
            body += chunk("ANMF", payload)
        }

        return Data(Array("RIFF".utf8) + le32(UInt32(body.count)) + body)
    }

    static func makePNG(width: Int, height: Int) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    static func sampleRGBA(_ img: CGImage, x: Int, y: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: &buf,
            width: img.width,
            height: img.height,
            bitsPerComponent: 8,
            bytesPerRow: img.width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let offset = (y * img.width + x) * 4
        return Array(buf[offset..<(offset + 4)])
    }
}
