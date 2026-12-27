import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

struct MediaDetailView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let itemId: String
    let initialItem: OSMMediaItem?

    @State private var item: OSMMediaItem?
    @State private var hasLoaded = false
    @State private var playbackTarget: OSMMediaItem?
    @State private var seasons: [OSMMediaItem] = []
    @State private var selectedSeasonId: String = ""
    @State private var episodePage = OSMEpisodePage()
    /// Stays where it is when earlier episodes are added.
    @State private var firstEpisodeId: String?
    @State private var isLoadingEpisodes = false
    @State private var episodesTask: Task<Void, Never>?
    @State private var episodesRequestID: UInt64 = 0
    @State private var similar: [OSMMediaItem] = []
    /// The collections of a movie.
    @State private var collections: [OSMMediaItem] = []
    /// The movies of a collection; `nil` until read.
    @State private var members: [OSMMediaItem]?
    @State private var membersError: String?
    @State private var selectedSourceId: String = ""
    @State private var pickedTracks = OSMInitialTracks()
    @State private var isLoading = true
    @State private var isFavorite = false
    @State private var confirmedFavorite = false
    @State private var favoriteMutationVersion: UInt64 = 0
    @State private var isPlayed = false
    @State private var confirmedPlayed = false
    @State private var playedMutationVersion: UInt64 = 0
    @State private var userStateRequestID: UInt64 = 0
    @State private var actionErrorMessage: String?
    @State private var failedActionRetry: (() -> Void)?

    private var activeItem: OSMMediaItem? { item ?? initialItem }
    private var episodes: [OSMMediaItem] { episodePage.items }

    private var playableTarget: OSMMediaItem? {
        guard let cur = activeItem else { return nil }
        if cur.isPlayable { return appState.displayed(cur) }
        let episodes = episodes.map(appState.displayed)
        // Series / Season -> the server's target. It is an already watched episode when nothing is in
        // progress, and missing when the request failed: then use the episodes at hand instead.
        let target = playbackTarget.map(appState.displayed).flatMap { $0.isPlayable ? $0 : nil }
        if let target, target.userData?.played != true { return target }
        if let resume = episodes.first(where: { $0.isPlayable && $0.resumePositionSeconds > 10 && $0.userData?.played != true }) {
            return resume
        }
        return episodes.first(where: { $0.isPlayable && $0.userData?.played != true }) ?? target
            ?? episodes.first(where: \.isPlayable)
    }

    var body: some View {
        ScrollViewReader { page($0) }
    }

    private func page(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let media = activeItem {
                    heroHeader(media)
                    actionBar(media)
                    if let actionErrorMessage {
                        HStack(spacing: 10) {
                            Label(actionErrorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(OSMTheme.crimson)
                            Spacer()
                            if let retry = failedActionRetry {
                                Button("重试") {
                                    retry()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appState.accentColor)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .osmGlassCard(cornerRadius: 12, tint: OSMTheme.crimson)
                        .padding(.horizontal, 18)
                    }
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
                        episodeSection(proxy)
                    }

                    if media.type == "BoxSet" { memberSection }

                    // Cast & Crew
                    if let people = media.people, !people.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("演职员")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) {
                                    // One person can be listed twice, e.g. as actor and director.
                                    ForEach(people.prefix(16), id: \.self) { person in
                                        if person.rawId?.isEmpty == false {
                                            NavigationLink(value: person) { personCard(person) }
                                                .buttonStyle(.plain)
                                        } else {
                                            personCard(person)
                                        }
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }

                    if !collections.isEmpty { shelf("所属合集", collections) }
                    if !similar.isEmpty { shelf("相似推荐", similar) }
                } else if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let media = activeItem, appState.canRefreshMetadata(of: media) || appState.canDelete(media) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        OSMMaintenanceMenuItems(item: media)
                        if appState.canDelete(media), let sources = media.mediaSources, sources.count > 1 {
                            Menu("删除其中一个版本") {
                                ForEach(sources) { source in
                                    Button(source.name ?? source.id, role: .destructive) {
                                        appState.deletion = OSMDeletion(item: media, version: source)
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("管理")
                }
            }
        }
        .onChange(of: appState.deletedItemId) { _, deleted in
            if deleted == itemId { dismiss() }
        }
        .navigationDestination(for: OSMMediaItem.self) { next in
            MediaDetailView(itemId: next.id, initialItem: next)
        }
        .osmDiscoveryDestinations()
        .navigationDestination(for: OSMPersonCredit.self) { person in
            PersonDetailView(credit: person)
        }
        .task(id: itemId) {
            // Runs again when coming back from a pushed page: keep the loaded data and selected season.
            if !hasLoaded { await loadDetail() }
            if collections.isEmpty, members == nil { await loadCollections() }
            if similar.isEmpty { await loadSimilar() }
        }
        .onChange(of: appState.userStateRevision) { _, _ in
            Task { await refreshUserState() }
        }
        .onUserDataChange { change in
            item = item?.applying(change)
            playbackTarget = playbackTarget?.applying(change)
            seasons = seasons.map { $0.applying(change) }
            episodePage.items = episodes.map { $0.applying(change) }
            similar = similar.map { $0.applying(change) }
            members = members?.map { $0.applying(change) }
        }
    }

    private func shelf(_ title: String, _ items: [OSMMediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(OSMTheme.textPrimary)
                .padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 13) {
                    ForEach(items.map(appState.displayed)) { item in
                        poster(item).frame(width: appState.posterWidth(118))
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func poster(_ item: OSMMediaItem) -> some View {
        NavigationLink(value: item) {
            OSMPosterCard(
                item: item,
                imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                accent: appState.accentColor
            )
        }
        .buttonStyle(.plain)
        .osmItemMenu(item)
    }

    @ViewBuilder
    private var memberSection: some View {
        if let members {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)],
                spacing: 16
            ) {
                ForEach(members.map(appState.displayed)) { poster($0) }
            }
            .padding(.horizontal, 18)
            if members.isEmpty {
                ContentUnavailableView("这个合集里没有可以观看的影片", systemImage: "rectangle.stack")
            }
        } else if let membersError {
            HomeSectionFailure(message: membersError) { await loadCollections() }
                .frame(maxWidth: .infinity)
        } else {
            ProgressView().tint(appState.accentColor)
                .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    private func personCard(_ person: OSMPersonCredit) -> some View {
        VStack(spacing: 6) {
            PersonAvatar(url: appState.personImageURL(for: person, maxWidth: 200), size: 66)
            Text(person.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(OSMTheme.textPrimary)
                .lineLimit(1)
            // Always there: the first card decides how tall the row is.
            Text(person.role.flatMap { $0.isEmpty ? nil : $0 } ?? person.type ?? " ")
                .font(.caption2)
                .foregroundStyle(OSMTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 78)
    }

    private func heroHeader(_ media: OSMMediaItem) -> some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .frame(height: 360)
                .overlay {
                    OSMRemoteImage(url: appState.imageURL(for: media, type: "Backdrop", maxWidth: 1280)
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
                OSMTitleLogo(
                    media.name,
                    url: media.useLogoAsTitle == true ? appState.imageURL(for: media, type: "Logo", maxWidth: 720) : nil,
                    font: .title.weight(.bold),
                    height: 96
                )
                .frame(maxWidth: 340)
                .padding(.horizontal, 20)

                HStack(spacing: 10) {
                    if let status = media.subscriptionStatus {
                        Text(status)
                    }
                    if let year = media.productionYear {
                        Text(String(year))
                    }
                    if media.durationSeconds > 60 {
                        Text("\(Int(media.durationSeconds / 60)) 分钟")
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

                if !media.ratings.isEmpty { OSMRatingsView(media.ratings, size: 18) }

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
                    appState.play(item: target, sourceId: selectedSourceId.isEmpty ? nil : selectedSourceId, tracks: pickedTracks)
                    // The player may choose others from here on.
                    pickedTracks = OSMInitialTracks()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                        Text(playButtonTitle(for: target, hasResume: hasResume))
                            .fontWeight(.bold)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(appState.accentColor, in: Capsule())
                }
            }

            // Neither for a collection nor for a title that is not in the library.
            if media.id.hasPrefix("item-") {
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

            if appState.hasDiscoveryAccess, let title = OSMDiscoveryItem(media) {
                NavigationLink(value: OSMDiscoveryRoute.title(
                    title, posterURL: appState.imageURL(for: media, type: "Primary", maxWidth: 360)
                )) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.headline)
                        .foregroundStyle(OSMTheme.textPrimary)
                        .frame(width: 48, height: 48)
                        .osmGlassPill()
                }
                .accessibilityLabel("订阅与找资源")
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
                    OSMTrackPreselection(item: media, source: activeSrc, tracks: $pickedTracks)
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

    private func episodeSection(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if seasons.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(seasons) { season in
                                let active = selectedSeasonId == season.id
                                Button {
                                    guard selectedSeasonId != season.id else { return }
                                    selectedSeasonId = season.id
                                    triggerLoadEpisodes(seasonId: season.id)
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
                    .onChange(of: selectedSeasonId, initial: true) { _, seasonId in
                        proxy.scrollTo(seasonId, anchor: .center)
                    }
                }
            }

            if !episodes.isEmpty {
                VStack(spacing: 10) {
                    if episodePage.hasEarlier {
                        moreEpisodesButton("加载前面的剧集（前面还有 \(episodePage.start) 集）") {
                            firstEpisodeId = episodes.first?.id
                            await loadMoreEpisodes(earlier: true)
                        }
                    }
                    ForEach(episodes.map(appState.displayed)) { ep in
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
                                .frame(width: 118)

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
                            // The cropped part of a tall picture would take taps meant for the rows next to this one.
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!ep.isPlayable)
                        .osmItemMenu(ep)
                    }

                    if isLoadingEpisodes {
                        ProgressView().tint(appState.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    } else if episodePage.hasLater {
                        moreEpisodesButton("加载更多剧集（后面还有 \(episodePage.total - episodePage.end) 集）") {
                            await loadMoreEpisodes(earlier: false)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .onChange(of: episodePage.start) { _, _ in
                    // New rows above have pushed the ones on screen down.
                    if let firstEpisodeId { proxy.scrollTo(firstEpisodeId, anchor: UnitPoint(x: 0.5, y: 0.4)) }
                    firstEpisodeId = nil
                }
            } else if isLoadingEpisodes {
                ProgressView().tint(appState.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }
        }
    }

    private func moreEpisodesButton(_ title: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appState.accentColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .osmGlassCard(cornerRadius: 12)
        }
        .buttonStyle(.plain)
        .disabled(isLoadingEpisodes)
    }

    private func buildBadges(for source: OSMMediaSource) -> [String] {
        var tags: [String] = []
        if let v = source.videoStream {
            if let h = v.height {
                if h >= 2000 { tags.append("4K") }
                else if h >= 1000 { tags.append("1080P") }
                else if h >= 700 { tags.append("720P") }
            }
        }
        // Up front, as the row is wider than the screen.
        if let bitrate = OSMMediaFormat.bitrate(source.bitrate) { tags.append(bitrate) }
        if let v = source.videoStream {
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
        if let size = OSMMediaFormat.fileSize(source.size) { tags.append(size) }
        if let plan = source.subtitleTranslation {
            tags.append(plan.isConvertMode ? "繁简转换" : "AI实时字幕")
        }
        return tags
    }

    private func loadDetail() async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        isLoading = true
        actionErrorMessage = nil
        failedActionRetry = nil
        defer { isLoading = false }

        do {
            let detail = try await api.fetchItemDetail(itemId: itemId)
            guard !Task.isCancelled, appState.sessionID == sessionID else { return }
            self.item = detail
            let serverFav = detail.userData?.isFavorite == true
            let serverPlayed = detail.userData?.played == true
            self.isFavorite = serverFav
            self.confirmedFavorite = serverFav
            self.isPlayed = serverPlayed
            self.confirmedPlayed = serverPlayed
            self.selectedSourceId = detail.mediaSources?.first?.id ?? ""

            if detail.type == "Series" {
                async let seasonsRequest = api.fetchSeasons(seriesId: detail.id)
                async let targetRequest = api.fetchPlaybackTarget(seriesId: detail.id)
                let loadedTarget = (try? await targetRequest) ?? nil
                let loadedSeasons = try await seasonsRequest
                guard !Task.isCancelled, appState.sessionID == sessionID else { return }
                self.seasons = loadedSeasons
                self.playbackTarget = loadedTarget
                if let seasonId = OSMSeriesPlayback.defaultSeasonId(target: loadedTarget, seasons: loadedSeasons) {
                    self.selectedSeasonId = seasonId
                    await loadEpisodes(seasonId: seasonId, seriesId: detail.id)
                }
            } else if detail.type == "Season", let sid = detail.seriesId {
                self.selectedSeasonId = detail.id
                let loadedTarget = (try? await api.fetchPlaybackTarget(seriesId: sid, seasonId: detail.id)) ?? nil
                guard !Task.isCancelled, appState.sessionID == sessionID else { return }
                self.playbackTarget = loadedTarget
                await loadEpisodes(seasonId: detail.id, seriesId: sid)
            }

            // Leaving mid-load cancels the task: load again next time.
            if !Task.isCancelled { hasLoaded = true }
        } catch {
            // Keep initialItem visible on transient failure
        }
    }

    /// The collections of a movie, or the movies of a collection.
    private func loadCollections() async {
        guard let api = appState.api, let type = activeItem?.type else { return }
        let sessionID = appState.sessionID
        if type == "Movie", itemId.hasPrefix("item-") {
            let loaded = (try? await api.fetchCollections(itemId: itemId)) ?? []
            guard !Task.isCancelled, appState.sessionID == sessionID else { return }
            collections = loaded
        } else if type == "BoxSet" {
            membersError = nil
            do {
                let loaded = try await api.fetchLibraryItems(
                    parentId: itemId, sortBy: "PremiereDate", sortOrder: "Ascending", limit: 200
                )
                guard !Task.isCancelled, appState.sessionID == sessionID else { return }
                members = loaded.items
            } catch {
                guard !Task.isCancelled, appState.sessionID == sessionID else { return }
                membersError = error.localizedDescription
            }
        }
    }

    private func loadSimilar() async {
        guard hasLoaded, activeItem?.type != "BoxSet", let api = appState.api else { return }
        let sessionID = appState.sessionID
        let sims = (try? await api.fetchSimilarItems(itemId: itemId, limit: 12)) ?? []
        guard !Task.isCancelled, appState.sessionID == sessionID else { return }
        self.similar = sims
    }

    /// Re-reads progress, episodes and playback target after playback or a played / favorite change,
    /// without clearing the page or changing the selected season.
    private func refreshUserState() async {
        guard hasLoaded, let api = appState.api else { return }
        let sessionID = appState.sessionID
        userStateRequestID &+= 1
        let reqID = userStateRequestID
        let favoriteVersion = favoriteMutationVersion
        let playedVersion = playedMutationVersion

        guard let detail = try? await api.fetchItemDetail(itemId: itemId) else { return }
        guard userStateRequestID == reqID, appState.sessionID == sessionID else { return }
        item = detail
        // A toggle still in flight wins over what the server returned meanwhile.
        if favoriteVersion == favoriteMutationVersion, isFavorite == confirmedFavorite {
            isFavorite = detail.userData?.isFavorite == true
            confirmedFavorite = isFavorite
        }
        if playedVersion == playedMutationVersion, isPlayed == confirmedPlayed {
            isPlayed = detail.userData?.played == true
            confirmedPlayed = isPlayed
        }

        let isSeason = detail.type == "Season"
        guard isSeason || detail.type == "Series", let seriesId = isSeason ? detail.seriesId : detail.id else { return }
        async let targetRequest = api.fetchPlaybackTarget(seriesId: seriesId, seasonId: isSeason ? detail.id : nil)
        async let seasonsRequest = isSeason ? [] : api.fetchSeasons(seriesId: seriesId)
        let loadedTarget = try? await targetRequest
        let loadedSeasons = try? await seasonsRequest
        guard userStateRequestID == reqID, appState.sessionID == sessionID else { return }
        if let loadedTarget { playbackTarget = loadedTarget }
        if let loadedSeasons, !loadedSeasons.isEmpty { seasons = loadedSeasons }

        let seasonId = selectedSeasonId
        let current = episodePage
        guard !seasonId.isEmpty, !episodes.isEmpty,
              let page = try? await api.refetchEpisodes(current, seriesId: seriesId, seasonId: seasonId),
              userStateRequestID == reqID, appState.sessionID == sessionID, selectedSeasonId == seasonId,
              // More may have been added to the list meanwhile. That is as recent.
              episodePage.start == current.start, episodePage.end == current.end else { return }
        episodePage = page
    }

    private func triggerLoadEpisodes(seasonId: String) {
        episodesTask?.cancel()
        episodesTask = Task { await loadEpisodes(seasonId: seasonId) }
    }

    private func loadEpisodes(seasonId: String, seriesId: String? = nil) async {
        guard let sid = seriesId ?? activeItem?.seriesId ?? activeItem?.id else { return }
        episodePage = OSMEpisodePage()
        // Where the play button continues, if that is in this season.
        let target = playbackTarget.flatMap { ($0.seasonId ?? $0.parentId) == seasonId && $0.userData?.played != true ? $0 : nil }
        let isWatched = seasons.first { $0.id == seasonId }?.userData?.played == true
        await requestEpisodes { api in
            if target == nil, isWatched { return try await api.fetchEpisodePage(seriesId: sid, seasonId: seasonId) }
            return try await api.fetchOpeningEpisodes(seriesId: sid, seasonId: seasonId, anchorId: target?.id)
        }
    }

    private func loadMoreEpisodes(earlier: Bool) async {
        guard !isLoadingEpisodes, let sid = activeItem?.seriesId ?? activeItem?.id else { return }
        let seasonId = selectedSeasonId
        let end = episodePage.start
        let start = earlier ? max(0, end - OSMEpisodePage.size) : episodePage.end
        await requestEpisodes { api in
            try await api.fetchEpisodePage(
                seriesId: sid, seasonId: seasonId, startIndex: start, limit: earlier ? end - start : OSMEpisodePage.size
            )
        }
    }

    private func requestEpisodes(_ request: (OSMAPIClient) async throws -> OSMEpisodePage) async {
        guard let api = appState.api else { return }
        episodesRequestID &+= 1
        let reqID = episodesRequestID
        let sessionID = appState.sessionID

        isLoadingEpisodes = true
        defer {
            if episodesRequestID == reqID {
                isLoadingEpisodes = false
            }
        }
        guard let page = try? await request(api), episodesRequestID == reqID,
              !Task.isCancelled, appState.sessionID == sessionID else { return }
        if episodes.isEmpty { episodePage = page } else { episodePage.add(page) }
    }

    private func toggleFavorite(desiredState: Bool? = nil) async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        let targetState = desiredState ?? !isFavorite
        favoriteMutationVersion &+= 1
        let version = favoriteMutationVersion

        isFavorite = targetState
        actionErrorMessage = nil
        failedActionRetry = nil

        do {
            try await api.setFavorite(itemId: itemId, isFavorite: targetState)
            guard favoriteMutationVersion == version, appState.sessionID == sessionID else { return }
            confirmedFavorite = targetState
            appState.recordUserDataChange(.init(itemId: itemId, action: .favorite(targetState)))
        } catch {
            guard favoriteMutationVersion == version, appState.sessionID == sessionID else { return }
            isFavorite = confirmedFavorite
            actionErrorMessage = "更新收藏状态失败：\(error.localizedDescription)"
            failedActionRetry = {
                Task { await toggleFavorite(desiredState: targetState) }
            }
        }
    }

    private func togglePlayed(desiredState: Bool? = nil) async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        let targetState = desiredState ?? !isPlayed
        playedMutationVersion &+= 1
        let version = playedMutationVersion

        isPlayed = targetState
        actionErrorMessage = nil
        failedActionRetry = nil

        do {
            try await api.setPlayed(itemId: itemId, played: targetState)
            guard playedMutationVersion == version, appState.sessionID == sessionID else { return }
            confirmedPlayed = targetState
            appState.recordUserDataChange(.init(itemId: itemId, action: .played(targetState)))
        } catch {
            guard playedMutationVersion == version, appState.sessionID == sessionID else { return }
            isPlayed = confirmedPlayed
            actionErrorMessage = "更新已看状态失败：\(error.localizedDescription)"
            failedActionRetry = {
                Task { await togglePlayed(desiredState: targetState) }
            }
        }
    }

    private func playButtonTitle(for target: OSMMediaItem, hasResume: Bool) -> String {
        if hasResume {
            return "继续播放 · \(target.episodeCodeLabel ?? formatMinSec(target.resumePositionSeconds))"
        }
        return target.episodeCodeLabel.map { "播放 · \($0)" } ?? "立即播放"
    }

    private func formatMinSec(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
