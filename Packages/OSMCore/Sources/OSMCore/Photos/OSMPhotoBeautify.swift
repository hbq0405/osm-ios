import Foundation

/// The looks of the slideshow. Measures a small copy of each photo and works out how far to correct it, with the same
/// numbers as the TV and web clients.
public enum OSMPhotoBeautify {
    public enum Preset: String, Sendable, CaseIterable, Codable {
        case off, auto, portrait, hdr, vivid, film

        public var label: String {
            switch self {
            case .off: return "关闭（原图）"
            case .auto: return "智能通透（推荐）"
            case .portrait: return "人像自然"
            case .hdr: return "逆光救星"
            case .vivid: return "风景鲜明"
            case .film: return "胶片暖韵"
            }
        }
    }

    /// In percent.
    public static let strengths = [45, 65, 75, 90, 100]
    public static let defaultStrength = 75
    /// Side of the square copy that is measured.
    public static let analysisSize = 96

    /// Percentiles of the brightness, and the average color of everything neither black nor white.
    public struct Stats: Sendable, Equatable {
        public var p2: Float = 0.02
        public var p15: Float = 0.18
        public var p50: Float = 0.48
        public var p85: Float = 0.80
        public var p98: Float = 0.96
        public var darkFraction: Float = 0.10
        public var brightFraction: Float = 0.05
        public var average = SIMD3<Float>(repeating: 0.5)

        public init() {}

        /// `rgba` holds four bytes per pixel.
        public init(rgba: [UInt8]) {
            let count = rgba.count / 4
            guard count > 0 else { return }
            var histogram = [Int](repeating: 0, count: 256)
            var dark = 0
            var bright = 0
            var sum = SIMD3<Int>()
            var middle = 0
            for pixel in 0..<count {
                let r = Int(rgba[pixel * 4]), g = Int(rgba[pixel * 4 + 1]), b = Int(rgba[pixel * 4 + 2])
                let luma = min(255, max(0, Int((0.2126 * Float(r) + 0.7152 * Float(g) + 0.0722 * Float(b)).rounded())))
                histogram[luma] += 1
                if luma < 42 { dark += 1 }
                if luma > 220 { bright += 1 }
                if (28...232).contains(luma) {
                    sum &+= SIMD3(r, g, b)
                    middle += 1
                }
            }
            func percentile(_ share: Float) -> Float {
                var reached = 0
                for (luma, number) in histogram.enumerated() {
                    reached += number
                    if Float(reached) >= Float(count) * share { return Float(luma) / 255 }
                }
                return 1
            }
            p2 = percentile(0.02)
            p15 = percentile(0.15)
            p50 = percentile(0.50)
            p85 = percentile(0.85)
            p98 = percentile(0.98)
            darkFraction = Float(dark) / Float(count)
            brightFraction = Float(bright) / Float(count)
            if middle > 0 { average = SIMD3(Float(sum.x), Float(sum.y), Float(sum.z)) / (Float(middle) * 255) }
        }
    }

    /// What the shader does to a photo. Laid out as its `Adjustments`.
    public struct Adjustments: Sendable, Equatable {
        public var whiteBalance: SIMD3<Float>
        public var exposure: Float
        public var shadowLift: Float
        public var highlightCompress: Float
        public var blackPoint: Float
        public var whitePoint: Float
        public var contrast: Float
        public var vibrance: Float
        public var warmth: Float
        public var clarity: Float
        public var skinLift: Float
        public var skinSmooth: Float
        public var filmMood: Float
        public var strength: Float

        public init(stats s: Stats, preset: Preset, strength: Float) {
            let profile = Profile(preset)
            // Night shots keep their mood instead of being pulled up to gray noise.
            let isNight = (s.p50 < 0.22 && s.darkFraction > 0.48) || (s.p50 < 0.16 && s.p98 > 0.68)

            var exposure: Float = 0
            if s.p50 > 0.03 {
                let targetMiddle: Float = isNight ? max(s.p50, 0.24) : 0.49
                exposure = clamp(log2(targetMiddle / s.p50) * 0.45 * profile.exposureGain, -0.22, isNight ? 0.22 : 0.44)
                if exposure > 0, s.p98 > 0.93 { exposure *= clamp(1 - s.brightFraction * 1.4, 0.35, 1) }
            }
            self.exposure = exposure

            let shadowDeficit = clamp((0.28 - s.p15) * 1.15, 0, 0.32)
            shadowLift = clamp(profile.shadowBoost + shadowDeficit * (isNight ? 0.35 : 0.85), 0, isNight ? 0.24 : 0.48)
            highlightCompress = clamp(profile.highlightRoll + clamp((s.p98 - 0.86) * 1.5, 0, 0.24), 0, 0.42)
            blackPoint = clamp(s.p2 * profile.levelStrength * (isNight ? 0.25 : 0.72), 0, 0.065)
            whitePoint = clamp(1 - (1 - s.p98) * profile.levelStrength * 0.55, 0.90, 1)

            let gray = (s.average.x + s.average.y + s.average.z) / 3
            func gain(_ channel: Float) -> Float {
                guard channel >= 0.06, gray >= 0.06 else { return 1 }
                return clamp(1 + (gray / channel - 1) * profile.whiteBalanceStrength, 0.91, 1.11)
            }
            whiteBalance = SIMD3(gain(s.average.x), gain(s.average.y), gain(s.average.z))

            contrast = profile.contrast
            vibrance = profile.vibrance
            warmth = profile.warmth
            clarity = profile.clarity
            skinLift = profile.skinLift
            skinSmooth = profile.skinSmooth
            filmMood = profile.filmMood
            self.strength = clamp(strength, 0, 1)
        }
    }

    private struct Profile {
        let whiteBalanceStrength, exposureGain, shadowBoost, highlightRoll, contrast, vibrance: Float
        let warmth, clarity, skinLift, skinSmooth, filmMood, levelStrength: Float

        init(_ preset: Preset) {
            let values: [Float]
            switch preset {
            case .portrait: values = [0.46, 1.05, 0.18, 0.16, 0.06, 0.14, 0.055, 0.10, 0.14, 0.42, 0.08, 0.42]
            case .hdr: values = [0.36, 1.12, 0.34, 0.28, 0.13, 0.24, 0.015, 0.26, 0.10, 0.08, 0, 0.65]
            case .vivid: values = [0.38, 1.02, 0.16, 0.18, 0.16, 0.38, -0.01, 0.26, 0.04, 0, 0, 0.68]
            case .film: values = [0.30, 0.96, 0.10, 0.22, 0.12, 0.12, 0.08, 0.12, 0.05, 0.14, 0.72, 0.35]
            case .auto, .off: values = [0.42, 1.00, 0.14, 0.14, 0.10, 0.22, 0.02, 0.18, 0.06, 0.12, 0, 0.55]
            }
            whiteBalanceStrength = values[0]
            exposureGain = values[1]
            shadowBoost = values[2]
            highlightRoll = values[3]
            contrast = values[4]
            vibrance = values[5]
            warmth = values[6]
            clarity = values[7]
            skinLift = values[8]
            skinSmooth = values[9]
            filmMood = values[10]
            levelStrength = values[11]
        }
    }

    private static func clamp(_ value: Float, _ low: Float, _ high: Float) -> Float { min(high, max(low, value)) }
}
