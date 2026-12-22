import OSMCore
import OSMDesignSystem
import SwiftUI

struct HomeView: View {
    @Environment(OSMAppState.self) private var appState

    @State private var heroItems: [OSMMediaItem] = []
    @State private var resumeItems: [OSMMediaItem] = []
    @State private var libraries: [OSMMediaItem] = []
    @State private var latestByLibrary: [(library: OSMMediaItem, items: [OSMMediaItem])] = []
    @State private var heroIndex = 0
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var loadRequestID: UInt64 = 0
    @State private var errorMessage: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                // Full-bleed Immersive Hero Carousel (MoviePilot iOS style in OSM Emerald Glass)
                if !heroItems.isEmpty {
                    heroCarousel
                } else if isLoading {
                    RoundedRectangle(cornerRadius: 0)
                        .fill(OSMTheme.surface)
                        .frame(height: 430)
                        .overlay { ProgressView().tint(appState.accentColor) }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.crimson)
                        .padding(.horizontal, 18)
                }

                // Continue Watching Shelf
                let resumeItems = appState.displayedResumeItems(resumeItems)
                if !resumeItems.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "继续观看", subtitle: "\(resumeItems.count) 项未播完")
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

                // My Libraries Strip
                if !libraries.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "我的媒体库")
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
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }

                // Per-Library Latest Shelves
                ForEach(latestByLibrary, id: \.library.id) { section in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            sectionHeader(title: "最新 · \(section.library.name)")
                            Spacer()
                            NavigationLink(value: LibraryNavTarget(library: section.library)) {
                                Text("全部")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(appState.accentColor)
                            }
                            .padding(.trailing, 18)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 13) {
                                ForEach(section.items.map(appState.displayed)) { item in
                                    NavigationLink(value: item) {
                                        OSMPosterCard(
                                            item: item,
                                            imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                            accent: appState.accentColor
                                        )
                                        .frame(width: 124)
                                    }
                                    .buttonStyle(.plain)
                                    .osmItemMenu(item)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .ignoresSafeArea(edges: .top)
        .refreshable {
            await loadHomeData()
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
        .navigationDestination(for: LibraryNavTarget.self) { target in
            LibraryDestinationView(library: target.library)
        }
        .task {
            if !hasLoaded { await loadHomeData() }
        }
        .onUserDataChange { change in
            if change.action == .hiddenFromResume {
                resumeItems.removeAll { $0.id == change.itemId }
            }
            resumeItems = resumeItems.map { $0.applying(change) }
            latestByLibrary = latestByLibrary.map { ($0.library, $0.items.map { $0.applying(change) }) }
        }
        .onChange(of: appState.homeRefreshRevision) { _, _ in
            Task { await loadHomeData() }
        }
    }

    private var heroCarousel: some View {
        TabView(selection: $heroIndex) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { idx, item in
                ZStack(alignment: .bottom) {
                    Color.clear
                        .frame(height: 460)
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
                        Text(item.name)
                            .font(.title.weight(.bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.6), radius: 8)

                        HStack(spacing: 8) {
                            if let rating = item.primaryRatingText {
                                Label(rating, systemImage: "star.fill")
                                    .foregroundStyle(OSMTheme.amber)
                            }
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
        .frame(height: 460)
    }

    private func sectionHeader(title: String, subtitle: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(OSMTheme.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
        }
        .padding(.horizontal, 18)
    }

    private func loadHomeData() async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        loadRequestID &+= 1
        let reqID = loadRequestID
        isLoading = true
        errorMessage = nil
        defer {
            if loadRequestID == reqID { isLoading = false }
        }

        do {
            async let recTask = api.fetchPersonalRecommendations(limit: 6)
            async let resumeTask = api.fetchResumeItems(limit: 16)
            async let viewsTask = api.fetchLibraryViews()

            let (recs, resumes, views) = try await (recTask, resumeTask, viewsTask)
            guard !Task.isCancelled, loadRequestID == reqID, appState.sessionID == sessionID else { return }
            self.heroItems = recs.isEmpty ? Array(resumes.prefix(5)) : recs
            self.resumeItems = resumes
            self.libraries = views
            hasLoaded = true

            var sections: [(library: OSMMediaItem, items: [OSMMediaItem])] = []
            for lib in views.prefix(6) where !["music", "boxsets", "photos"].contains(lib.collectionType?.lowercased() ?? "") {
                guard !Task.isCancelled, loadRequestID == reqID, appState.sessionID == sessionID else { return }
                if let latest = try? await api.fetchLatestItems(parentId: lib.id, limit: 14), !latest.isEmpty {
                    sections.append((lib, latest))
                }
            }
            guard !Task.isCancelled, loadRequestID == reqID, appState.sessionID == sessionID else { return }
            self.latestByLibrary = sections
        } catch is CancellationError {
            return
        } catch {
            guard loadRequestID == reqID, appState.sessionID == sessionID else { return }
            errorMessage = error.localizedDescription
        }
    }
}
