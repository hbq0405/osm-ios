import CoreGraphics
import Foundation
import Metal

/// Renders the looks of `OSMPhotoBeautify` on the GPU. One photo at a time, with everything that can be reused kept.
public actor OSMPhotoBeautifier {
    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    private let sampler: any MTLSamplerState

    /// `nil` where there is no usable GPU; photos are shown as they are then.
    public init?() {
        // Compiled here rather than at build time, which would take Xcode's separate Metal toolchain.
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil),
              let function = library.makeFunction(name: "beautify"),
              let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        guard let sampler = device.makeSamplerState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.sampler = sampler
    }

    /// `nil` when cancelled or out of resources. The photo itself is never changed.
    public func render(_ photo: CGImage, preset: OSMPhotoBeautify.Preset, strength: Int) async -> CGImage? {
        guard preset != .off, strength > 0, !Task.isCancelled else { return nil }
        let side = OSMPhotoBeautify.analysisSize
        guard let small = Self.pixels(of: photo, width: side, height: side) else { return nil }
        var adjustments = OSMPhotoBeautify.Adjustments(
            stats: .init(rgba: small), preset: preset, strength: Float(strength) / 100
        )

        let width = photo.width, height = photo.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let pixels = Self.pixels(of: photo, width: width, height: height),
              let input = device.makeTexture(descriptor: descriptor),
              let output = device.makeTexture(descriptor: descriptor),
              !Task.isCancelled else { return nil }
        let region = MTLRegionMake2D(0, 0, width, height)
        input.replace(region: region, mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)

        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setSamplerState(sampler, index: 0)
        encoder.setBytes(&adjustments, length: MemoryLayout<OSMPhotoBeautify.Adjustments>.stride, index: 0)
        let group = MTLSize(
            width: pipeline.threadExecutionWidth,
            height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth,
            depth: 1
        )
        encoder.dispatchThreadgroups(
            MTLSize(
                width: (width + group.width - 1) / group.width, height: (height + group.height - 1) / group.height, depth: 1
            ),
            threadsPerThreadgroup: group
        )
        encoder.endEncoding()
        await withCheckedContinuation { continuation in
            commands.addCompletedHandler { _ in continuation.resume() }
            commands.commit()
        }
        guard commands.status == .completed, !Task.isCancelled else { return nil }

        var result = [UInt8](repeating: 0, count: width * height * 4)
        output.getBytes(&result, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(result) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: Self.colorSpace, bitmapInfo: Self.bitmapInfo, provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)

    static func pixels(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: bitmapInfo.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? bytes : nil
    }

    /// The fragment shader of the TV client.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Adjustments {
        float3 whiteBalance;
        float exposure, shadowLift, highlightCompress, blackPoint, whitePoint, contrast, vibrance;
        float warmth, clarity, skinLift, skinSmooth, filmMood, strength;
    };

    static float lumaOf(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

    static float skinMask(float3 c) {
        float y  =  0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
        float cb = -0.168736 * c.r - 0.331264 * c.g + 0.5 * c.b + 0.5;
        float cr =  0.5 * c.r - 0.418688 * c.g - 0.081312 * c.b + 0.5;
        return smoothstep(0.14, 0.32, y) * (1.0 - smoothstep(0.86, 0.98, y))
            * smoothstep(0.28, 0.36, cb) * (1.0 - smoothstep(0.47, 0.54, cb))
            * smoothstep(0.51, 0.56, cr) * (1.0 - smoothstep(0.66, 0.73, cr));
    }

    kernel void beautify(texture2d<float, access::sample> photo [[texture(0)]],
                         texture2d<float, access::write> result [[texture(1)]],
                         sampler linear [[sampler(0)]],
                         constant Adjustments &a [[buffer(0)]],
                         uint2 position [[thread_position_in_grid]]) {
        uint2 size = uint2(result.get_width(), result.get_height());
        if (any(position >= size)) return;
        float2 texel = 1.0 / float2(size);
        float2 uv = (float2(position) + 0.5) * texel;
        float3 orig = photo.sample(linear, uv).rgb;

        // The corners and edges of the surrounding square.
        const float2 offsets[8] = {
            float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1),
            float2(0, -1), float2(-1, 0), float2(1, 0), float2(0, 1)
        };
        float3 around[8];
        for (int i = 0; i < 8; i++) around[i] = photo.sample(linear, uv + offsets[i] * texel * 1.35).rgb;

        float skin = skinMask(orig);
        float3 col = orig;

        // Smooths skin, but not across edges.
        if (a.skinSmooth > 0.01 && skin > 0.02) {
            float center = lumaOf(orig);
            float3 sum = orig * 1.5;
            float weights = 1.5;
            for (int i = 0; i < 8; i++) {
                float difference = lumaOf(around[i]) - center;
                float weight = exp(-(difference * difference) * 217.0139);
                sum += around[i] * weight;
                weights += weight;
            }
            col = mix(col, sum / weights, skin * a.skinSmooth);
        }

        if (a.clarity > 0.01) {
            float3 blur = (around[0] + around[1] + around[2] + around[3]
                + (around[4] + around[5] + around[6] + around[7]) * 2.0 + orig * 4.0) / 16.0;
            col = clamp(col + (col - blur) * a.clarity * (1.0 - skin * 0.65) * 1.25, 0.0, 1.0);
        }

        col = clamp(col * a.whiteBalance * exp2(a.exposure), 0.0, 1.45);
        col = clamp((col - a.blackPoint) / max(0.25, a.whitePoint - a.blackPoint), 0.0, 1.4);

        float luma = max(0.0001, lumaOf(col));
        float shadow = 1.0 - smoothstep(0.0, 0.62, luma);
        shadow = shadow > 0.0001 ? pow(shadow, 1.65) * smoothstep(0.006, 0.075, luma) : 0.0;
        float target = luma + a.shadowLift * shadow * 0.36;
        if (target > 0.68 && a.highlightCompress > 0.001) {
            float over = target - 0.68;
            target = 0.68 + mix(over, over / (1.0 + over * (1.8 + a.highlightCompress * 3.2)), a.highlightCompress);
        }
        if (a.skinLift > 0.001 && skin > 0.01) {
            target += skin * a.skinLift * (1.0 - smoothstep(0.55, 0.88, target)) * 0.18;
        }
        col = clamp(col * clamp(target / luma, 0.55, 2.25), 0.0, 1.0);

        col = mix(col, col * col * (3.0 - 2.0 * col), clamp(a.contrast * 1.35, -0.3, 0.45));

        col.r = clamp(col.r + a.warmth * 0.14 * (1.0 - col.r * 0.4), 0.0, 1.0);
        col.b = clamp(col.b - a.warmth * 0.12 * (1.0 - col.b * 0.3), 0.0, 1.0);
        if (a.filmMood > 0.01) {
            float light = lumaOf(col);
            float3 shadows = float3(0.014, 0.020, 0.028) * (1.0 - smoothstep(0.0, 0.42, light));
            float3 highlights = float3(0.028, 0.014, -0.012) * smoothstep(0.48, 0.95, light);
            col = clamp(col * 0.96 + 0.02 + shadows + highlights, 0.0, 1.0);
        }

        // More color where there is little, and less of it on skin.
        float saturation = max(col.r, max(col.g, col.b)) - min(col.r, min(col.g, col.b));
        float amount = a.vibrance * (1.0 - saturation) * (1.0 - skin * 0.58);
        col = clamp(mix(float3(lumaOf(col)), col, 1.0 + amount), 0.0, 1.0);

        result.write(float4(clamp(mix(orig, col, a.strength), 0.0, 1.0), 1.0), position);
    }
    """
}
