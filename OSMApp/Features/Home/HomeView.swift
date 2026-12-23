import OSMCore
import OSMDesignSystem
import SwiftUI

struct HomeView: View {
    @Environment(OSMAppState.self) private var appState

    @State private var feed = HomeFeed()
    @State private var heroIndex = 0
    @State private var isRefreshing = false
    @State private var openedPhotos: OSMPhotoLightboxState?

    private static let heroHeight: CGFloat = 460

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let message = feed.totalFailure {
                    ContentUnavailableView {
                        Label("首页加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试") { Task { await feed.load(appState) } }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, minHeight: 600)
                } else {
                    sections
                }
            }
            // Without the carousel the first shelf starts below the account button.
            .padding(.top, showsHero ? 0 : 56)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .ignoresSafeArea(edges: showsHero ? .top : [])
        .refreshable {
            // In a task of its own: SwiftUI may cancel this one when the page updates.
            isRefreshing = true
            await Task { await feed.load(appState) }.value
            isRefreshing = false
        }

            // The system's spinner is hidden by the status bar, up to which the page reaches.
            if isRefreshing {
                ProgressView()
                    .tint(appState.accentColor)
                    .padding(9)
                    .osmGlassPill()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 16)
                    .padding(.top, 6)
                    .allowsHitTesting(false)
            }

            if let active = appState.activeAccount {
                Button {
                    appState.accountSwitcherPresented = true
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.accentColor)
                            .frame(width: 7, height: 7)
                        Text(active.serverName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("· \(active.username)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .osmGlassPill()
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .padding(.top, 6)
            }
        }
        .background(Color.clear)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        .osmDiscoveryDestinations()
        .navigationDestination(for: LibraryNavTarget.self) { target in
            LibraryDestinationView(library: target.library)
        }
        .osmMusicDestinations()
        .fullScreenCover(item: $openedPhotos) { opened in
            OSMPhotoAssetLightboxView(photos: opened.photos, initialPhotoId: opened.initialPhotoId) { nil }
        }
        .task {
            // Runs again when the page comes back: only picks up what is missing.
            await Task { await feed.loadMissing(appState) }.value
        }
        .onUserDataChange { feed.apply($0) }
        .onChange(of: appState.homeRefreshRevision) { _, _ in
            Task { await feed.load(appState) }
        }
    }

    private var showsHero: Bool {
        appState.preferences?.homeCarousel != false && feed.heroItems?.isEmpty != true
    }

    @ViewBuilder
    private var sections: some View {
        // Full-bleed Immersive Hero Carousel (MoviePilot iOS style in OSM Emerald Glass)
        if showsHero { heroSection }

        // Continue Watching Shelf
        let resumeItems = appState.displayedResumeItems(feed.resume.items)
        if feed.resume.isUnknown || !resumeItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(
                    title: "继续观看",
                    subtitle: resumeItems.isEmpty ? nil : "\(resumeItems.count) 项未播完",
                    updateFailed: !resumeItems.isEmpty && feed.resume.error != nil
                ) { await feed.loadResume(appState) }
                if resumeItems.isEmpty {
                    HomeShelfPlaceholder(cardWidth: 248, aspectRatio: 16.0 / 9.0, error: feed.resume.error) {
                        await feed.loadResume(appState)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(resumeItems) { item in
                                Button {
                                    appState.play(item: item)
                                } label: {
                                    OSMResumeCard(
                                        item: item,
                                        backdropURL: appState.imageURL(for: item, type: "Backdrop", maxWidth: 640)
                                            ?? appState.imageURL(for: item, type: "Primary", maxWidth: 480),
                                        accent: appState.accentColor
                                    )
                                    .frame(width: 248)
                                }
                                .buttonStyle(.plain)
                                .osmItemMenu(item, inResume: true)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }

        // My Libraries Strip
        let libraries = feed.libraries.items
        if appState.preferences?.showHomeLibraries != false, feed.libraries.isUnknown || !libraries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(
                    title: "我的媒体库",
                    updateFailed: !libraries.isEmpty && feed.libraries.error != nil
                ) { await feed.loadLibraries(appState) }
                if libraries.isEmpty {
                    HomeShelfPlaceholder(cardWidth: 176, aspectRatio: 16.0 / 9.0, hasCaption: false, error: feed.libraries.error) {
                        await feed.loadLibraries(appState)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(libraries) { lib in
                                NavigationLink(value: LibraryNavTarget(library: lib)) {
                                    OSMLibraryCard(
                                        library: lib,
                                        imageURL: appState.imageURL(for: lib, type: "Primary", maxWidth: 480),
                                        accent: appState.accentColor,
                                        cornerRadius: 16
                                    )
                                    .frame(width: 176)
                                }
                                .buttonStyle(.plain)
                                .osmLibraryMenu(lib)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }

        // Per-Library Latest Shelves
        ForEach(feed.latestLibraries) { library in
            let section = feed.latest[library.id] ?? HomeFeed.Section()
            let items = section.items
            // Until it has loaded, it may just as well be switched off.
            if section.error != nil || !items.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        sectionHeader(
                            title: "最新 · \(library.name)",
                            updateFailed: !items.isEmpty && section.error != nil
                        ) { await feed.loadLatest(library, appState) }
                        Spacer()
                        NavigationLink(value: LibraryNavTarget(library: library)) {
                            Text("全部")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appState.accentColor)
                        }
                        .padding(.trailing, 18)
                    }
                    if items.isEmpty {
                        HomeShelfPlaceholder(cardWidth: appState.posterWidth(124), aspectRatio: 2.0 / 3.0, error: section.error) {
                            await feed.loadLatest(library, appState)
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 13) {
                                ForEach(items) { latestCard($0, in: library, items) }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
        }
        if feed.latestLibraries.contains(where: { feed.latest[$0.id]?.isLoadingFirst != false }) {
            ProgressView().tint(appState.accentColor)
                .frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    @ViewBuilder
    private func latestCard(_ item: HomeFeed.LatestItem, in library: OSMMediaItem, _ shelf: [HomeFeed.LatestItem]) -> some View {
        switch item {
        case .media(let media):
            let media = appState.displayed(media)
            NavigationLink(value: media) {
                OSMPosterCard(
                    item: media,
                    imageURL: appState.imageURL(for: media, type: "Primary", maxWidth: 360),
                    accent: appState.accentColor
                )
                .frame(width: appState.posterWidth(124))
            }
            .buttonStyle(.plain)
            .osmItemMenu(media)
        case .album(let album):
            NavigationLink(value: MusicGroupNavTarget(libraryId: library.id, tab: "albums", group: album, artistKey: nil)) {
                MusicGroupCard(
                    group: album,
                    artworkURL: appState.musicArtworkURL(for: album, maxWidth: 360),
                    accent: appState.accentColor
                )
                .frame(width: appState.posterWidth(124))
            }
            .buttonStyle(.plain)
        case .photo(let photo):
            Button {
                let photos = shelf.compactMap { if case .photo(let photo) = $0 { photo } else { nil } }
                openedPhotos = OSMPhotoLightboxState(photos: photos, initialPhotoId: photo.id)
            } label: {
                OSMPhotoGridCell(
                    photo: photo,
                    url: appState.photoImageURL(photoId: photo.id, size: .small),
                    aspectRatio: 3.0 / 4.0
                )
                .frame(width: appState.posterWidth(124))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    /// Keeps its height while loading and after a failure, so the shelves below do not move.
    @ViewBuilder
    private var heroSection: some View {
        if let heroItems = feed.heroItems {
            heroCarousel(heroItems)
                .overlay(alignment: .topTrailing) {
                    if feed.recommendations.error != nil {
                        retryLabel { await feed.loadRecommendations(appState) }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .osmGlassPill()
                            .padding(.trailing, 16)
                            .safeAreaPadding(.top)
                            .padding(.top, 70)
                    }
                }
        } else {
            OSMTheme.surface
                .frame(height: Self.heroHeight)
                .overlay {
                    if let error = feed.recommendations.error {
                        HomeSectionFailure(message: error) { await feed.loadRecommendations(appState) }
                    } else {
                        ProgressView().tint(appState.accentColor)
                    }
                }
        }
    }

    private func heroCarousel(_ heroItems: [OSMMediaItem]) -> some View {
        TabView(selection: $heroIndex) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { idx, item in
                ZStack(alignment: .bottom) {
                    Color.clear
                        .frame(height: Self.heroHeight)
                        .overlay {
                            OSMRemoteImage(url: appState.imageURL(for: item, type: "Backdrop", maxWidth: 1280)
                                        ?? appState.imageURL(for: item, type: "Primary", maxWidth: 900)) { phase in
                                if case .success(let image) = phase {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    OSMTheme.surface
                                }
                            }
                        }
                        .clipped()

                    // Smooth cinematic vignette fade into obsidian canvas
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.28), location: 0.0),
                            .init(color: .clear, location: 0.35),
                            .init(color: OSMTheme.canvas.opacity(0.75), location: 0.72),
                            .init(color: appState.pureBlackMode ? .black : OSMTheme.canvas, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    VStack(spacing: 10) {
                        // The server's setting only comes with the details; as in its other clients, a logo there is gets shown.
                        let logo = item.useLogoAsTitle == false ? nil : appState.imageURL(for: item, type: "Logo", maxWidth: 720)
                        let showsSeriesLogo = logo != nil && item.type == "Episode"
                        OSMTitleLogo(
                            showsSeriesLogo ? item.seriesName ?? item.name : item.name,
                            url: logo, font: .title.weight(.bold), height: 84
                        )
                            .shadow(color: .black.opacity(0.6), radius: 8)
                            .frame(maxWidth: 340)
                            .padding(.horizontal, 28)

                        if showsSeriesLogo {
                            Text([item.episodeCodeLabel, item.name].compactMap { $0 }.joined(separator: " "))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 28)
                        }

                        if !item.ratings.isEmpty { OSMRatingsView(item.ratings) }

                        HStack(spacing: 8) {
                            if let genres = item.genres?.prefix(3), !genres.isEmpty {
                                Text(genres.joined(separator: " · "))
                            }
                            if let year = item.productionYear {
                                Text(String(year))
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))

                        if let overview = item.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }

                        HStack(spacing: 12) {
                            if item.isPlayable {
                                Button {
                                    appState.play(item: item)
                                } label: {
                                    Label("立即播放", systemImage: "play.fill")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 11)
                                        .background(appState.accentColor, in: Capsule())
                                }
                            }
                            NavigationLink(value: item) {
                                Label("查看详情", systemImage: "info.circle")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 11)
                                    .osmGlassPill()
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.bottom, 34)
                }
                .tag(idx)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .frame(height: Self.heroHeight)
    }

    private func sectionHeader(
        title: String,
        subtitle: String? = nil,
        updateFailed: Bool,
        retry: @escaping () async -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(OSMTheme.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
            if updateFailed {
                retryLabel(retry)
            }
        }
        .padding(.horizontal, 18)
    }

    /// Next to content that is still shown although refreshing it failed.
    private func retryLabel(_ retry: @escaping () async -> Void) -> some View {
        Button {
            Task { await retry() }
        } label: {
            Label("更新失败，重试", systemImage: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .foregroundStyle(OSMTheme.crimson)
        }
        .buttonStyle(.plain)
    }
}

/// Stands in for a shelf that has nothing to show yet, exactly as tall as its cards.
private struct HomeShelfPlaceholder: View {
    let cardWidth: CGFloat
    let aspectRatio: CGFloat
    var hasCaption = true
    let error: String?
    let retry: () async -> Void

    var body: some View {
        HStack(spacing: 13) {
            ForEach(0..<8, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(OSMTheme.surface)
                        .aspectRatio(aspectRatio, contentMode: .fit)
                    if hasCaption {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(" ").font(.subheadline)
                            Text(" ").font(.caption)
                        }
                    }
                }
                .frame(width: cardWidth)
            }
        }
        .opacity(error == nil ? 1 : 0.35)
        .padding(.horizontal, 18)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
        .overlay {
            if let error { HomeSectionFailure(message: error, retry: retry) }
        }
    }
}

struct HomeSectionFailure: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        VStack(spacing: 10) {
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.footnote)
                .foregroundStyle(OSMTheme.crimson)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Button("重试") { Task { await retry() } }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 24)
    }
}
