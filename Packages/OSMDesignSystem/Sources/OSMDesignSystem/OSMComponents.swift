import OSMCore
import SwiftUI

/// Official OneStop Media (OSM) film-reel emblem vector (`etkn-logo.svg`).
public struct OSMBrandReelIcon: View {
    public let size: CGFloat
    public let tint: Color

    public init(size: CGFloat = 44, tint: Color = Color(red: 0.388, green: 0.467, blue: 0.855)) {
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        OSMBrandReelShape()
            .fill(tint, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityLabel("OneStop Media")
    }
}

private struct OSMBrandReelShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 24.0
        let ox = rect.minX + (rect.width - side) / 2
        let oy = rect.minY + (rect.height - side) / 2

        func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGRect {
            CGRect(
                x: ox + (cx - r) * scale,
                y: oy + (cy - r) * scale,
                width: r * 2 * scale,
                height: r * 2 * scale
            )
        }

        var path = Path()
        path.addEllipse(in: circle(12.0, 12.0, 10.5))
        path.addEllipse(in: circle(12.0, 6.55, 2.05))
        path.addEllipse(in: circle(17.18, 10.32, 2.05))
        path.addEllipse(in: circle(15.20, 16.41, 2.05))
        path.addEllipse(in: circle(8.80, 16.41, 2.05))
        path.addEllipse(in: circle(6.82, 10.32, 2.05))
        path.addEllipse(in: circle(12.0, 12.0, 1.15))
        return path
    }
}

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
                OSMRemoteImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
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
            // Clipping only hides what sticks out of the frame, which would still take the taps meant for its neighbors.
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(OSMTheme.hairline, lineWidth: 0.5)
            }
    }
}

/// The logo artwork of a title, or its name while there is none. Always `height` tall, so nothing moves when it arrives.
public struct OSMTitleLogo: View {
    private let title: String
    private let url: URL?
    private let font: Font
    private let height: CGFloat
    private let alignment: Alignment

    public init(_ title: String, url: URL?, font: Font, height: CGFloat, alignment: Alignment = .bottom) {
        self.title = title
        self.url = url
        self.font = font
        self.height = height
        self.alignment = alignment
    }

    public var body: some View {
        Group {
            if let url {
                OSMRemoteImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if case .success(let image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    } else {
                        text
                    }
                }
                // Another title must not show the previous one's logo.
                .id(url)
            } else {
                text
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
    }

    private var text: some View {
        Text(title)
            .font(font)
            .foregroundStyle(.white)
            .multilineTextAlignment(alignment.horizontal == .leading ? .leading : .center)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
}

/// The scores of a title, each next to the icon of its source. Takes a second row where one is too narrow.
public struct OSMRatingsView: View {
    private let ratings: [OSMRating]
    private let size: CGFloat

    /// `size` is that of the icons.
    public init(_ ratings: [OSMRating], size: CGFloat = 16) {
        self.ratings = ratings
        self.size = size
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            row(ratings).fixedSize()
            VStack(alignment: .leading, spacing: size * 0.25) {
                row(ratings.prefix(2))
                row(ratings.dropFirst(2))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ratings.map { "\($0.source.label)评分 \($0.text)" }.joined(separator: "，"))
    }

    private func row(_ ratings: some RandomAccessCollection<OSMRating>) -> some View {
        HStack(spacing: size * 0.5) {
            ForEach(ratings, id: \.source) { rating in
                HStack(spacing: size * 0.2) {
                    icon(of: rating.source)
                        .frame(width: size, height: size)
                    Text(rating.text)
                        .font(.system(size: size * 0.8, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
        }
    }

    @ViewBuilder
    private func icon(of source: OSMRating.Source) -> some View {
        switch source {
        case .douban: image("douban-rating")
        case .tmdb: image("tmdb-rating")
        case .freshTomato: image("fresh-tomato")
        case .rottenTomato: image("rotten-tomato")
        case .imdb:
            RoundedRectangle(cornerRadius: size / 6)
                .fill(Color(red: 0.961, green: 0.773, blue: 0.094))
                .overlay {
                    Text("IMDb")
                        .font(.system(size: size * 0.36, weight: .black))
                        .foregroundStyle(.black)
                        .fixedSize()
                }
        }
    }

    private func image(_ name: String) -> some View {
        Image(name, bundle: .module).resizable().scaledToFit()
    }
}

/// 2:3 Portrait poster card with the scores and unplayed episode count badge.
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

                // Top-left status of a missing title, top-right unplayed count or played checkmark
                VStack {
                    HStack {
                        if let status = item.subscriptionStatus {
                            Text(status)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.72), in: Capsule())
                        }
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
                    .padding([.top, .horizontal], 7)
                    Spacer()
                    // Bottom rating bar
                    if !item.ratings.isEmpty {
                        OSMRatingsView(item.ratings, size: 14)
                            .padding(.horizontal, 7)
                            .padding(.top, 18)
                            .padding(.bottom, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.85)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(1)

                // Always there: the first card decides how tall the row is.
                Text(subtitleText ?? " ")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                    .lineLimit(1)
            }
            // Read before the scores.
            .accessibilitySortPriority(1)
        }
    }

    private var subtitleText: String? {
        if let code = item.episodeCodeLabel {
            return code
        }
        if item.type == "BoxSet", let count = item.childCount {
            return "\(count) 部"
        }
        if let year = item.productionYear {
            return String(year)
        }
        return item.genres?.prefix(2).joined(separator: " · ")
    }
}

/// 16:9 Media Library card. Displays the server-generated library artwork cleanly without
/// duplicating the title text that is already baked into the cover image, and falls back
/// to a styled icon + title card when no artwork image is available.
public struct OSMLibraryCard: View {
    public let library: OSMMediaItem
    public let imageURL: URL?
    public let accent: Color
    public let cornerRadius: CGFloat
    public let showItemCountBadge: Bool
    public let countOverride: Int?

    public init(
        library: OSMMediaItem,
        imageURL: URL?,
        accent: Color = OSMTheme.emerald,
        cornerRadius: CGFloat = 16,
        showItemCountBadge: Bool = false,
        countOverride: Int? = nil
    ) {
        self.library = library
        self.imageURL = imageURL
        self.accent = accent
        self.cornerRadius = cornerRadius
        self.showItemCountBadge = showItemCountBadge
        self.countOverride = countOverride
    }

    private var itemCount: Int? {
        let raw = countOverride ?? library.childCount ?? library.recursiveItemCount
        guard let raw, raw > 0 else { return nil }
        return raw
    }

    private var iconName: String {
        switch library.collectionType?.lowercased() {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "music": return "music.note"
        case "photos": return "photo.on.rectangle.angled"
        case "homevideos": return "video.fill"
        case "boxsets": return "rectangle.stack"
        default: return "folder"
        }
    }

    public var body: some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let imageURL {
                    OSMRemoteImage(url: imageURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        switch phase {
                        case .success(let image):
                            Color.clear
                                .overlay {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                }
                                .clipped()
                                .overlay(alignment: .bottomLeading) {
                                    if showItemCountBadge, let count = itemCount {
                                        Text("\(count) 项")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.92))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.black.opacity(0.45), in: Capsule())
                                            .padding(10)
                                    }
                                }
                        case .failure, .empty:
                            fallbackCard
                        @unknown default:
                            fallbackCard
                        }
                    }
                } else {
                    fallbackCard
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(OSMTheme.hairline, lineWidth: 0.5)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(library.name)
    }

    private var fallbackCard: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [OSMTheme.surfaceRaised, OSMTheme.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: iconName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                    Text(library.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .lineLimit(1)
                }
                if showItemCountBadge, let count = itemCount {
                    Text("\(count) 项")
                        .font(.caption2)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
            }
            .padding(12)
        }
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
                // Always there: the first card decides how tall the row is.
                let ep = item.type == "Episode" ? [item.episodeCodeLabel, item.name].compactMap { $0 }.joined(separator: " · ") : " "
                Text(ep)
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                    .lineLimit(1)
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
