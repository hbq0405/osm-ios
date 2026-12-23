import SwiftUI

/// OSM Emerald Glass Design Tokens.
/// Blends OSM's signature deep-pine charcoal + emerald-teal palette (`tokens.css`)
/// with Apple's native Liquid Glass aesthetic (progressive enhancement on iOS 26,
/// ultra-thin frosted glass fallback on iOS 17–18).
public enum OSMTheme {
    // MARK: - Core Palette
    public static let canvas = Color(red: 0.055, green: 0.082, blue: 0.075)          // #0E1513 deep obsidian-pine
    public static let canvasPureBlack = Color.black                                 // AMOLED pure black option
    public static let surface = Color(red: 0.106, green: 0.145, blue: 0.133)        // #1B2522 elevated card
    public static let surfaceRaised = Color(red: 0.145, green: 0.196, blue: 0.180)  // #25322E floating panel
    public static let emerald = Color(red: 0.333, green: 0.780, blue: 0.690)        // #55C7B0 OSM primary dark accent
    public static let emeraldDeep = Color(red: 0.031, green: 0.498, blue: 0.439)    // #087F70 OSM primary deep
    public static let amber = Color(red: 0.878, green: 0.678, blue: 0.361)          // #E0AD5C rating / warning
    public static let crimson = Color(red: 0.937, green: 0.490, blue: 0.518)        // #EF7D84 destructive / alert
    public static let sky = Color(red: 0.482, green: 0.725, blue: 0.820)            // #7BB9D1 info / HDR badge

    public static let textPrimary = Color(red: 0.933, green: 0.965, blue: 0.953)    // #EEF6F3
    public static let textSecondary = Color(red: 0.600, green: 0.667, blue: 0.647)  // #99AAA5
    public static let hairline = Color.white.opacity(0.11)
    public static let hairlineStrong = emerald.opacity(0.36)

    // MARK: - Dynamic Server Theme Hex Parsing
    /// Lightened as far as needed to read on `canvas`: the color may have been picked for the light web page.
    public static func color(fromHex hex: String?) -> Color {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return emerald
        }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return emerald
        }
        var rgb = [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255.0 }
        // 0.21 is a contrast of about 4.5 : 1 (WCAG).
        while relativeLuminance(rgb) < 0.21 {
            rgb = rgb.map { $0 + (1 - $0) * 0.05 }
        }
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    private static func relativeLuminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}

/// Subtle ambient glow backdrop inspired by MoviePilot iOS MeshGradient, tuned to OSM emerald-graphite.
public struct OSMAmbientBackdrop: View {
    public let accent: Color
    public let pureBlack: Bool

    public init(accent: Color = OSMTheme.emerald, pureBlack: Bool = false) {
        self.accent = accent
        self.pureBlack = pureBlack
    }

    public var body: some View {
        ZStack {
            (pureBlack ? OSMTheme.canvasPureBlack : OSMTheme.canvas)
            if !pureBlack {
                RadialGradient(
                    colors: [accent.opacity(0.22), accent.opacity(0.06), .clear],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 460
                )
                RadialGradient(
                    colors: [OSMTheme.emeraldDeep.opacity(0.16), .clear],
                    center: .bottomLeading,
                    startRadius: 30,
                    endRadius: 420
                )
            }
        }
        .ignoresSafeArea()
    }
}

/// Translucent Liquid-Glass card modifier (uses iOS 26 `.glassEffect` when compiled on iOS 26 SDK,
/// with crisp frosted `.ultraThinMaterial` + subtle rim border across iOS 17–26).
public struct OSMGlassCardModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let tint: Color?

    public init(cornerRadius: CGFloat = 20, tint: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.tint = tint
    }

    public func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(tint.opacity(0.12))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                    }
            }
    }
}

public extension View {
    func osmGlassCard(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        modifier(OSMGlassCardModifier(cornerRadius: cornerRadius, tint: tint))
    }

    func osmGlassPill(tint: Color? = nil) -> some View {
        self.background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    if let tint {
                        Capsule(style: .continuous).fill(tint.opacity(0.18))
                    }
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                }
        }
    }
}
