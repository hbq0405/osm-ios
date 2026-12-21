import OSMCore
import OSMDesignSystem
import SwiftUI

struct MediaDetailView: View {
    @Environment(OSMAppState.self) private var appState
    let itemId: String
    let initialItem: OSMMediaItem?

    @State private var item: OSMMediaItem?
    @State private var seasons: [OSMMediaItem] = []
    @State private var selectedSeasonId: String = ""
    @State private var episodes: [OSMMediaItem] = []
    @State private var similar: [OSMMediaItem] = []
    @State private var selectedSourceId: String = ""
    @State private var isLoading = true
    @State private var isFavorite = false
    @State private var isPlayed = false

    private var activeItem: OSMMediaItem? { item ?? initialItem }

    private var playableTarget: OSMMediaItem? {
        guard let cur = activeItem else { return nil }
        if cur.isPlayable { return cur }
        // Series / Season -> resume first in-progress or first unplayed episode
        if let resume = episodes.first(where: { $0.isPlayable && $0.resumePositionSeconds > 10 && $0.userData?.played != true }) {
            return resume
        }
        return episodes.first(where: { $0.isPlayable && $0.userData?.played != true }) ?? episodes.first(where: \.isPlayable)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let media = activeItem {
                    heroHeader(media)
                    actionBar(media)
                    mediaTechnicalBadges(media)

                    if let overview = media.overview, !overview.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("剧情简介")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                            Text(overview)
                                .font(.subheadline)
                                .foregroundStyle(OSMTheme.textSecondary)
                                .lineSpacing(4)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .osmGlassCard(cornerRadius: 18)
                        .padding(.horizontal, 18)
                    }

                    // Seasons & Episodes
                    if media.type == "Series" || media.type == "Season" {
                        episodeSection
                    }

                    // Cast & Crew
                    if let people = media.people, !people.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("演职员")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) {
                                    ForEach(people.prefix(16)) { person in
                                        VStack(spacing: 6) {
                                            Circle()
                                                .fill(OSMTheme.surfaceRaised)
                                                .frame(width: 66, height: 66)
                                                .overlay {
                                                    Image(systemName: "person.fill")
                                                        .foregroundStyle(OSMTheme.textSecondary)
                                                }
                                            Text(person.name)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(OSMTheme.textPrimary)
                                                .lineLimit(1)
                                            if let role = person.role ?? person.type {
                                                Text(role)
                                                    .font(.caption2)
                                                    .foregroundStyle(OSMTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(width: 78)
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }

                    // Similar
                    if !similar.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("相似推荐")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 13) {
                                    ForEach(similar) { sim in
                                        NavigationLink(value: sim) {
                                            OSMPosterCard(
                                                item: sim,
                                                imageURL: appState.imageURL(for: sim, type: "Primary", maxWidth: 360),
                                                accent: appState.accentColor
                                            )
                                            .frame(width: 118)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: OSMMediaItem.self) { next in
            MediaDetailView(itemId: next.id, initialItem: next)
        }
        .task(id: itemId) {
            await loadDetail()
        }
    }

    private func heroHeader(_ media: OSMMediaItem) -> some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .frame(height: 360)
                .overlay {
                    AsyncImage(url: appState.imageURL(for: media, type: "Backdrop", maxWidth: 1280)
                                ?? appState.imageURL(for: media, type: "Primary", maxWidth: 900)) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            OSMTheme.surface
                        }
                    }
                }
                .clipped()

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.35), location: 0.0),
                    .init(color: .clear, location: 0.3),
                    .init(color: OSMTheme.canvas.opacity(0.85), location: 0.78),
                    .init(color: appState.pureBlackMode ? .black : OSMTheme.canvas, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 8) {
                Text(media.name)
                    .font(.title.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)

                HStack(spacing: 10) {
                    if let year = media.productionYear {
                        Text(String(year))
                    }
                    if media.durationSeconds > 60 {
                        Text("\(Int(media.durationSeconds / 60)) 分钟")
                    }
                    if let rating = media.primaryRatingText {
                        Label(rating, systemImage: "star.fill")
                            .foregroundStyle(OSMTheme.amber)
                    }
                    if let cert = media.customRating ?? media.officialRating, !cert.isEmpty {
                        Text(cert)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.86))

                if let genres = media.genres, !genres.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(genres.prefix(4), id: \.self) { g in
                            Text(g)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .osmGlassPill()
                        }
                    }
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func actionBar(_ media: OSMMediaItem) -> some View {
        HStack(spacing: 10) {
            if let target = playableTarget {
                let hasResume = target.resumePositionSeconds > 15
                Button {
                    appState.play(item: target, sourceId: selectedSourceId.isEmpty ? nil : selectedSourceId)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                        Text(hasResume ? "继续播放 · \(target.episodeCodeLabel ?? formatMinSec(target.resumePositionSeconds))" : "立即播放")
                            .fontWeight(.bold)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(appState.accentColor, in: Capsule())
                }
            }

            Button {
                Task { await toggleFavorite() }
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.headline)
                    .foregroundStyle(isFavorite ? OSMTheme.crimson : OSMTheme.textPrimary)
                    .frame(width: 48, height: 48)
                    .osmGlassPill()
            }

            Button {
                Task { await togglePlayed() }
            } label: {
                Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.headline)
                    .foregroundStyle(isPlayed ? appState.accentColor : OSMTheme.textPrimary)
                    .frame(width: 48, height: 48)
                    .osmGlassPill()
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private func mediaTechnicalBadges(_ media: OSMMediaItem) -> some View {
        if let sources = media.mediaSources, !sources.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if sources.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(sources) { src in
                                let active = (selectedSourceId.isEmpty ? sources.first?.id : selectedSourceId) == src.id
                                Button {
                                    selectedSourceId = src.id
                                } label: {
                                    Text(src.name ?? src.id)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(active ? .black : OSMTheme.textPrimary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(active ? appState.accentColor : Color.white.opacity(0.08), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }

                if let activeSrc = sources.first(where: { $0.id == selectedSourceId }) ?? sources.first {
                    let badges = buildBadges(for: activeSrc)
                    if !badges.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(badges, id: \.self) { badge in
                                    Text(badge)
                                        .font(.caption2.weight(.bold).monospaced())
                                        .foregroundStyle(OSMTheme.sky)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(OSMTheme.sky.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 7)
                                                .strokeBorder(OSMTheme.sky.opacity(0.28), lineWidth: 0.6)
                                        }
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
        }
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            let active = selectedSeasonId == season.id
                            Button {
                                selectedSeasonId = season.id
                                Task { await loadEpisodes(seasonId: season.id) }
                            } label: {
                                Text(season.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(active ? .black : OSMTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(active ? appState.accentColor : Color.white.opacity(0.08), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }

            if !episodes.isEmpty {
                VStack(spacing: 10) {
                    ForEach(episodes) { ep in
                        Button {
                            if ep.isPlayable {
                                appState.play(item: ep)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack(alignment: .bottomLeading) {
                                    OSMArtworkImage(
                                        url: appState.imageURL(for: ep, type: "Primary", maxWidth: 320),
                                        aspectRatio: 16.0 / 9.0,
                                        cornerRadius: 10
                                    )
                                    .frame(width: 118)
                                    if ep.playbackProgressFraction > 0.02 {
                                        GeometryReader { geo in
                                            Capsule()
                                                .fill(appState.accentColor)
                                                .frame(width: geo.size.width * ep.playbackProgressFraction, height: 3)
                                        }
                                        .frame(height: 3)
                                        .padding(4)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        if let num = ep.indexNumber {
                                            Text("第 \(num) 集")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(appState.accentColor)
                                        }
                                        if ep.userData?.played == true {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundStyle(appState.accentColor)
                                        }
                                    }
                                    Text(ep.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                        .lineLimit(1)
                                    if let ov = ep.overview, !ov.isEmpty {
                                        Text(ov)
                                            .font(.caption)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: ep.isPlayable ? "play.circle.fill" : "clock")
                                    .font(.title2)
                                    .foregroundStyle(ep.isPlayable ? appState.accentColor : OSMTheme.textSecondary)
                            }
                            .padding(10)
                            .osmGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                        .disabled(!ep.isPlayable)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func buildBadges(for source: OSMMediaSource) -> [String] {
        var tags: [String] = []
        if let v = source.videoStream {
            if let h = v.height {
                if h >= 2000 { tags.append("4K") }
                else if h >= 1000 { tags.append("1080P") }
                else if h >= 700 { tags.append("720P") }
            }
            if let range = v.videoRangeType ?? v.videoRange, !range.isEmpty, range.uppercased() != "SDR" {
                tags.append(range.uppercased())
            }
            if let codec = v.codec, !codec.isEmpty {
                tags.append(codec.uppercased())
            }
        }
        if let a = source.audioStreams.first {
            if let codec = a.codec, !codec.isEmpty {
                tags.append(codec.uppercased())
            }
            if let ch = a.channels, ch >= 6 {
                tags.append(ch >= 8 ? "7.1" : "5.1")
            }
        }
        if let c = source.container, !c.isEmpty {
            tags.append(c.uppercased())
        }
        if let plan = source.subtitleTranslation {
            tags.append(plan.isConvertMode ? "繁简转换" : "AI实时字幕")
        }
        return tags
    }

    private func loadDetail() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let detail = try await api.fetchItemDetail(itemId: itemId)
            self.item = detail
            self.isFavorite = detail.userData?.isFavorite == true
            self.isPlayed = detail.userData?.played == true
            self.selectedSourceId = detail.mediaSources?.first?.id ?? ""

            if detail.type == "Series" {
                let loadedSeasons = (try? await api.fetchSeasons(seriesId: detail.id)) ?? []
                self.seasons = loadedSeasons
                if let first = loadedSeasons.first {
                    self.selectedSeasonId = first.id
                    await loadEpisodes(seasonId: first.id, seriesId: detail.id)
                }
            } else if detail.type == "Season", let sid = detail.seriesId {
                self.selectedSeasonId = detail.id
                await loadEpisodes(seasonId: detail.id, seriesId: sid)
            }

            self.similar = (try? await api.fetchSimilarItems(itemId: detail.id, limit: 12)) ?? []
        } catch {
            // Keep initialItem visible on transient failure
        }
    }

    private func loadEpisodes(seasonId: String, seriesId: String? = nil) async {
        guard let api = appState.api, let sid = seriesId ?? activeItem?.seriesId ?? activeItem?.id else { return }
        if let page = try? await api.fetchEpisodes(seriesId: sid, seasonId: seasonId) {
            self.episodes = page.items
        }
    }

    private func toggleFavorite() async {
        guard let api = appState.api else { return }
        let next = !isFavorite
        isFavorite = next
        try? await api.setFavorite(itemId: itemId, isFavorite: next)
    }

    private func togglePlayed() async {
        guard let api = appState.api else { return }
        let next = !isPlayed
        isPlayed = next
        try? await api.setPlayed(itemId: itemId, played: next)
    }

    private func formatMinSec(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
