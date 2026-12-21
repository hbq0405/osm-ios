import OSMCore
import SwiftUI

/// Cached asynchronous artwork image view with smooth fade-in and cinema placeholder.
public struct OSMArtworkImage: View {
    public let url: URL?
    public let aspectRatio: CGFloat
    public let cornerRadius: CGFloat

    public init(url: URL?, aspectRatio: CGFloat = 2.0 / 3.0, cornerRadius: CGFloat = 14) {
        self.url = url
        self.aspectRatio = aspectRatio
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure, .empty:
                        ZStack {
                            LinearGradient(
                                colors: [OSMTheme.surfaceRaised, OSMTheme.surface],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "film")
                                .font(.title2.weight(.light))
                                .foregroundStyle(OSMTheme.textSecondary.opacity(0.45))
                        }
                    @unknown default:
                        OSMTheme.surface
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(OSMTheme.hairline, lineWidth: 0.5)
            }
    }
}

/// 2:3 Portrait poster card with dual-rating pill and unplayed episode count badge.
public struct OSMPosterCard: View {
    public let item: OSMMediaItem
    public let imageURL: URL?
    public let accent: Color

    public init(item: OSMMediaItem, imageURL: URL?, accent: Color = OSMTheme.emerald) {
        self.item = item
        self.imageURL = imageURL
        self.accent = accent
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                OSMArtworkImage(url: imageURL, aspectRatio: 2.0 / 3.0, cornerRadius: 14)

                // Top-right unplayed count or played checkmark
                VStack {
                    HStack {
                        Spacer()
                        if let count = item.userData?.unplayedItemCount, count > 0 {
                            Text("\(count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(accent, in: Capsule())
                        } else if item.userData?.played == true {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(accent)
                                .background(Color.black.opacity(0.5), in: Circle())
                        }
                    }
                    Spacer()
                    // Bottom rating bar
                    if let rating = item.primaryRatingText {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OSMTheme.amber)
                            Text(rating)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            if let year = item.productionYear {
                                Text(String(year))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.82)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .padding(7)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(1)

                if let subtitle = subtitleText {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private var subtitleText: String? {
        if let code = item.episodeCodeLabel {
            return code
        }
        if let year = item.productionYear {
            return String(year)
        }
        return item.genres?.prefix(2).joined(separator: " · ")
    }
}

/// 16:9 Continue Watching landscape card inspired by MoviePilot iOS & Infuse.
public struct OSMResumeCard: View {
    public let item: OSMMediaItem
    public let backdropURL: URL?
    public let accent: Color

    public init(item: OSMMediaItem, backdropURL: URL?, accent: Color = OSMTheme.emerald) {
        self.item = item
        self.backdropURL = backdropURL
        self.accent = accent
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                OSMArtworkImage(url: backdropURL, aspectRatio: 16.0 / 9.0, cornerRadius: 16)

                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        let pct = Int(round(item.playbackProgressFraction * 100))
                        Text(pct > 0 ? "看到 \(pct)%" : "继续播放")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.45), in: Capsule())
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(7)
                            .background(accent, in: Circle())
                    }

                    // Slim progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.24))
                            Capsule()
                                .fill(accent)
                                .frame(width: max(6, geo.size.width * item.playbackProgressFraction))
                        }
                    }
                    .frame(height: 3.5)
                }
                .padding(10)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.seriesName ?? item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(1)
                if item.type == "Episode" {
                    let ep = [item.episodeCodeLabel, item.name].compactMap { $0 }.joined(separator: " · ")
                    Text(ep)
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Compact Bento telemetry card for Admin Dashboard (CPU, Memory, Uptime, Active Streams).
public struct OSMBentoMetricCard: View {
    public let title: String
    public let value: String
    public let subtitle: String?
    public let icon: String
    public let tint: Color

    public init(title: String, value: String, subtitle: String? = nil, icon: String, tint: Color = OSMTheme.emerald) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.16), in: Circle())
                Spacer()
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(value)
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(OSMTheme.textPrimary)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(OSMTheme.textSecondary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(tint.opacity(0.9))
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .osmGlassCard(cornerRadius: 18)
    }
}
