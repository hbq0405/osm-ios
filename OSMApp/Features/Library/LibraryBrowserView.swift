import OSMCore
import OSMDesignSystem
import SwiftUI

struct LibraryNavTarget: Hashable {
    let library: OSMMediaItem
}

/// Routes a media library to the appropriate native browser based on its type:
/// - `library-group-*` / `sourceType == "group"` -> `LibraryGroupView` (child libraries grid)
/// - `music` -> `MusicLibraryView` (Albums, Artists, Songs, Playlists, MV, Folders)
/// - `photos` -> `OSMPhotosLibraryView` (Photo Wall, Timeline, People, Places, Semantic Search, Lightbox)
/// - `homevideos` -> `PhotoAndVideoLibraryView` (Home Video grid + Folders)
/// - movies / tvshows / boxsets / mixed -> `LibraryItemsView`
struct LibraryDestinationView: View {
    let library: OSMMediaItem

    var body: some View {
        if library.id.hasPrefix("library-group-") || library.sourceType?.lowercased() == "group" {
            LibraryGroupView(group: library)
        } else {
            switch library.collectionType?.lowercased() {
            case "music":
                MusicLibraryView(library: library)
            case "photos":
                OSMPhotosLibraryView(library: library)
            case "homevideos":
                PhotoAndVideoLibraryView(library: library)
            default:
                LibraryItemsView(library: library)
            }
        }
    }
}

/// Displays child libraries belonging to an OSM Media Library Group (`library-group-*`),
/// such as `我爱我家` -> `家庭照片`, `榜单`, etc.
struct LibraryGroupView: View {
    @Environment(OSMAppState.self) private var appState
    let group: OSMMediaItem

    @State private var children: [OSMMediaItem] = []
    @State private var photoCounts: [String: Int] = [:]
    @State private var isLoading = true
    @State private var hasLoaded = false

    private let gridColumns = [GridItem(.adaptive(minimum: 155, maximum: 260), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isLoading && children.isEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else if children.isEmpty {
                    ContentUnavailableView("分组内暂无媒体库", systemImage: "square.stack.3d.up")
                        .padding(.top, 48)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(children) { child in
                            NavigationLink(value: LibraryNavTarget(library: child)) {
                                OSMLibraryCard(
                                    library: child,
                                    imageURL: appState.imageURL(for: child, type: "Primary", maxWidth: 640),
                                    accent: appState.accentColor,
                                    cornerRadius: 18,
                                    showItemCountBadge: true,
                                    countOverride: photoCounts[child.id]
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(group.name)
        .refreshable { await load() }
        .task {
            if !hasLoaded { await load() }
        }
        .onChange(of: appState.homeRefreshRevision) { _, _ in
            Task { await load() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        if let page = try? await api.fetchLibraryItems(
            parentId: group.id,
            sortBy: "SortName",
            sortOrder: "Ascending",
            limit: 60,
            recursive: false
        ) {
            children = page.items
            hasLoaded = true
            await loadPhotoLibraryCounts(for: page.items, api: api)
        }
    }

    private func loadPhotoLibraryCounts(for libs: [OSMMediaItem], api: OSMAPIClient) async {
        for lib in libs where lib.collectionType?.lowercased() == "photos" {
            if let numId = OSMAPIClient.numericLibraryId(from: lib.id),
               let page = try? await api.fetchPhotos(libraryId: numId, start: 0, limit: 1),
               page.total > 0 {
                photoCounts[lib.id] = page.total
            }
        }
    }
}

struct LibraryOverviewView: View {
    @Environment(OSMAppState.self) private var appState
    @State private var libraries: [OSMMediaItem] = []
    @State private var photoCounts: [String: Int] = [:]
    @State private var favorites: [OSMMediaItem] = []
    @State private var isLoading = true
    @State private var hasLoaded = false

    private let gridColumns = [GridItem(.adaptive(minimum: 155, maximum: 260), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if isLoading && libraries.isEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(libraries) { lib in
                            NavigationLink(value: LibraryNavTarget(library: lib)) {
                                OSMLibraryCard(
                                    library: lib,
                                    imageURL: appState.imageURL(for: lib, type: "Primary", maxWidth: 640),
                                    accent: appState.accentColor,
                                    cornerRadius: 18,
                                    showItemCountBadge: true,
                                    countOverride: photoCounts[lib.id]
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }

                if !favorites.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("我的收藏")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)
                            .padding(.horizontal, 18)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 13) {
                                ForEach(favorites.map(appState.displayed)) { item in
                                    if item.type == "Audio" {
                                        Button {
                                            appState.play(item: item)
                                        } label: {
                                            OSMPosterCard(
                                                item: item,
                                                imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                                accent: appState.accentColor
                                            )
                                            .frame(width: 124)
                                        }
                                        .buttonStyle(.plain)
                                        .osmItemMenu(item)
                                    } else {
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
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .background(Color.clear)
        .navigationTitle("媒体库")
        .navigationDestination(for: LibraryNavTarget.self) { target in
            LibraryDestinationView(library: target.library)
        }
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        .refreshable { await load() }
        .task {
            if !hasLoaded { await load() }
        }
        .onChange(of: appState.homeRefreshRevision) { _, _ in
            Task { await load() }
        }
        .onUserDataChange { change in
            favorites = favorites.map { $0.applying(change) }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        async let libs = api.fetchLibraryViews()
        async let favs = api.fetchFavoriteItems(limit: 20)
        let loadedLibraries = try? await libs
        let loadedFavorites = (try? await favs)?.items
        // Keep what is on screen when a background refresh fails.
        if let loadedLibraries {
            libraries = loadedLibraries
            hasLoaded = true
        }
        if let loadedFavorites { favorites = loadedFavorites }
        for lib in libraries where lib.collectionType?.lowercased() == "photos" {
            if let numId = OSMAPIClient.numericLibraryId(from: lib.id),
               let page = try? await api.fetchPhotos(libraryId: numId, start: 0, limit: 1),
               page.total > 0 {
                photoCounts[lib.id] = page.total
            }
        }
    }
}

struct LibraryItemsView: View {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem

    @State private var items: [OSMMediaItem] = []
    @State private var totalCount = 0
    @State private var sortBy = "DateCreated"
    @State private var sortOrder = "Descending"
    @State private var filter = OSMLibraryFilter()
    @State private var filterOptions = LibraryFilterOptions()
    @State private var filterSheetPresented = false
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var hasMore = true
    @State private var loadTask: Task<Void, Never>?
    @State private var activeRequestID: UInt64 = 0

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 170), spacing: 13)]

    private var collectionType: String { library.collectionType?.lowercased() ?? "" }

    /// The server lists collections as they are: it ignores genres, tags and years there.
    private var supportsFacets: Bool { collectionType != "boxsets" }

    private var sortOptions: [(id: String, label: String)] {
        var options = [
            ("DateCreated", "最新入库"),
            ("SortName", "名称"),
            ("PremiereDate", "上映日期"),
            ("DoubanRating", "豆瓣评分"),
            ("TmdbRating", "TMDb 评分")
        ]
        // The server keeps both for single videos only: a series has no running time, and playing an
        // episode does not mark its series. Ranking lists are sorted before the play dates are filled in.
        if collectionType != "tvshows", collectionType != "boxsets" {
            if library.sourceType?.lowercased() != "list" { options.append(("DatePlayed", "最近播放")) }
            options.append(("Runtime", "时长"))
        }
        return options + [("Random", "随机")]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Filter & Sort Glass Pill Bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Menu {
                            ForEach(sortOptions, id: \.id) { opt in
                                Button {
                                    sortBy = opt.id
                                    Task { await saveSortAndReload() }
                                } label: {
                                    HStack {
                                        Text(opt.label)
                                        if sortBy == opt.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            Label(sortOptions.first { $0.id == sortBy }?.label ?? "排序", systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .osmGlassPill(tint: appState.accentColor)
                        }

                        Button {
                            sortOrder = (sortOrder == "Descending") ? "Ascending" : "Descending"
                            Task { await saveSortAndReload() }
                        } label: {
                            Label(sortOrder == "Descending" ? "降序" : "升序", systemImage: sortOrder == "Descending" ? "arrow.down" : "arrow.up")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .osmGlassPill()
                        }

                        if supportsFacets {
                            Button {
                                filterSheetPresented = true
                            } label: {
                                Label(
                                    filter.activeCount > 0 ? "筛选 · \(filter.activeCount)" : "筛选",
                                    systemImage: "line.3.horizontal.decrease"
                                )
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .osmGlassPill(tint: filter.activeCount > 0 ? appState.accentColor : nil)
                            }
                        }

                        if filter.activeCount > 0 {
                            Button {
                                apply(OSMLibraryFilter())
                            } label: {
                                Label("清除", systemImage: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .osmGlassPill()
                            }
                            .accessibilityLabel("清除筛选")
                        }

                        ForEach([("", "全部"), ("IsUnplayed", "未观看"), ("IsPlayed", "已观看"), ("IsFavorite", "收藏")], id: \.0) { code, label in
                            Button {
                                var changed = filter
                                changed.status = code
                                apply(changed)
                            } label: {
                                Text(label)
                                    .libraryFilterChip(isOn: filter.status == code, accent: appState.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items.map(appState.displayed)) { item in
                        Group {
                            if item.type == "Audio" {
                                Button {
                                    appState.play(item: item)
                                } label: {
                                    OSMPosterCard(
                                        item: item,
                                        imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                        accent: appState.accentColor
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                NavigationLink(value: item) {
                                    OSMPosterCard(
                                        item: item,
                                        imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                        accent: appState.accentColor
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .osmItemMenu(item)
                        .onAppear {
                            if item.id == items.last?.id, hasMore, !isLoading {
                                triggerReload(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)

                if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                } else if items.isEmpty {
                    emptyState
                }
            }
            .padding(.top, 8)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(library.name)
        .navigationSubtitleCompat(totalCount > 0 ? "\(totalCount) 项" : nil)
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        // Gives way to the player, which comes back by itself from Picture in Picture and cannot open over a sheet.
        .onChange(of: appState.activePlayback == nil) { _, isClosed in
            if !isClosed { filterSheetPresented = false }
        }
        .sheet(isPresented: Binding(
            get: { filterSheetPresented && appState.activePlayback == nil },
            set: { filterSheetPresented = $0 }
        )) {
            LibraryFilterSheet(
                library: library,
                filter: Binding(get: { filter }, set: { apply($0) }),
                options: $filterOptions
            )
            .environment(appState)
            .presentationDetents([.medium, .large])
        }
        .refreshable {
            triggerReload(reset: true)
            await loadTask?.value
        }
        .task {
            // Runs again when coming back from a detail page or another tab: keep the loaded items.
            guard items.isEmpty, !isLoading else { return }
            let saved = await appState.preferencesStore.sortPreference(for: library.id, scope: appState.preferenceScope)
            sortBy = saved.sortBy
            sortOrder = saved.sortOrder
            filter = await appState.preferencesStore.libraryFilter(for: library.id, scope: appState.preferenceScope)
            triggerReload(reset: true)
        }
        .onChange(of: appState.userStateRevision) { _, _ in
            Task { await refreshLoadedItems() }
        }
        .onUserDataChange { change in
            items = items.map { $0.applying(change) }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let errorMessage {
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { triggerReload(reset: true) }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 48)
        } else if hasLoaded, filter.activeCount > 0 {
            ContentUnavailableView {
                Label("没有符合筛选的内容", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("当前有 \(filter.activeCount) 个筛选生效，媒体库里没有同时符合的内容。")
            } actions: {
                Button("清除筛选") { apply(OSMLibraryFilter()) }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 48)
        } else if hasLoaded {
            ContentUnavailableView("媒体库暂无内容", systemImage: "film.stack")
                .padding(.top, 48)
        }
    }

    private func apply(_ changed: OSMLibraryFilter) {
        guard changed != filter else { return }
        filter = changed
        let scope = appState.preferenceScope
        Task { await appState.preferencesStore.setLibraryFilter(changed, for: library.id, scope: scope) }
        triggerReload(reset: true)
    }

    private func saveSortAndReload() async {
        await appState.preferencesStore.setSortPreference(
            OSMLibrarySortPreference(sortBy: sortBy, sortOrder: sortOrder),
            for: library.id,
            scope: appState.preferenceScope
        )
        triggerReload(reset: true)
    }

    private func triggerReload(reset: Bool) {
        if reset {
            loadTask?.cancel()
            loadTask = Task {
                await reload(reset: true)
            }
        } else {
            guard !isLoading else { return }
            loadTask = Task {
                await reload(reset: false)
            }
        }
    }

    /// Updates the already loaded range in place, without touching the scroll position.
    private func refreshLoadedItems() async {
        guard let api = appState.api, !items.isEmpty, sortBy != "Random" else { return }
        let request = (sortBy, sortOrder, filter)
        let sessionID = appState.sessionID
        guard let page = try? await api.fetchLibraryItems(
            parentId: library.id,
            sortBy: request.0,
            sortOrder: request.1,
            filter: request.2,
            startIndex: 0,
            limit: items.count
        ) else { return }
        guard !items.isEmpty, request == (sortBy, sortOrder, filter), appState.sessionID == sessionID else { return }
        items = items.refreshed(with: page.items, reachedEnd: page.items.count >= page.totalRecordCount)
        totalCount = page.totalRecordCount
        hasMore = items.count < page.totalRecordCount
    }

    private func reload(reset: Bool) async {
        guard let api = appState.api else { return }
        if !reset && isLoading { return }

        activeRequestID &+= 1
        let reqID = activeRequestID
        let reqSortBy = sortBy
        let reqSortOrder = sortOrder
        let reqFilter = filter
        let sessionID = appState.sessionID

        if reset {
            items = []
            totalCount = 0
            hasMore = true
        }

        hasLoaded = false
        errorMessage = nil
        isLoading = true
        defer {
            if activeRequestID == reqID {
                isLoading = false
            }
        }

        let start = reset ? 0 : items.count
        do {
            let page = try await api.fetchLibraryItems(
                parentId: library.id,
                sortBy: reqSortBy,
                sortOrder: reqSortOrder,
                filter: reqFilter,
                startIndex: start,
                limit: 42
            )
            guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
            if reset {
                items = page.items
            } else {
                let existingIds = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !existingIds.contains($0.id) })
            }
            totalCount = page.totalRecordCount
            hasMore = items.count < page.totalRecordCount && !page.items.isEmpty
            hasLoaded = true
            OSMImagePipeline.prefetch(page.items.map { appState.imageURL(for: $0, type: "Primary", maxWidth: 360) })
        } catch {
            guard activeRequestID == reqID, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private extension View {
    @ViewBuilder
    func navigationSubtitleCompat(_ text: String?) -> some View {
        self
    }
}
