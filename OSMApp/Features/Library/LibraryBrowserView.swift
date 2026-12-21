import OSMCore
import OSMDesignSystem
import SwiftUI

struct LibraryNavTarget: Hashable {
    let library: OSMMediaItem
}

struct LibraryOverviewView: View {
    @Environment(OSMAppState.self) private var appState
    @State private var libraries: [OSMMediaItem] = []
    @State private var favorites: [OSMMediaItem] = []
    @State private var isLoading = true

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
                                ZStack(alignment: .bottomLeading) {
                                    OSMArtworkImage(
                                        url: appState.imageURL(for: lib, type: "Primary", maxWidth: 640),
                                        aspectRatio: 16.0 / 9.0,
                                        cornerRadius: 18
                                    )
                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.82)],
                                        startPoint: .center,
                                        endPoint: .bottom
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(lib.name)
                                            .font(.headline.weight(.bold))
                                            .foregroundStyle(.white)
                                        if let count = lib.childCount ?? lib.recursiveItemCount {
                                            Text("\(count) 项")
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.78))
                                        }
                                    }
                                    .padding(12)
                                }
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
                                ForEach(favorites) { item in
                                    NavigationLink(value: item) {
                                        OSMPosterCard(
                                            item: item,
                                            imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                            accent: appState.accentColor
                                        )
                                        .frame(width: 124)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .background(Color.clear)
        .navigationTitle("媒体库")
        .navigationDestination(for: LibraryNavTarget.self) { target in
            LibraryItemsView(library: target.library)
        }
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        async let libs = api.fetchLibraryViews()
        async let favs = api.fetchFavoriteItems(limit: 20)
        libraries = (try? await libs) ?? []
        favorites = (try? await favs)?.items ?? []
    }
}

struct LibraryItemsView: View {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem

    @State private var items: [OSMMediaItem] = []
    @State private var totalCount = 0
    @State private var sortBy = "DateCreated"
    @State private var sortOrder = "Descending"
    @State private var watchedFilter = ""
    @State private var isLoading = false
    @State private var hasMore = true

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 170), spacing: 13)]

    private let sortOptions: [(id: String, label: String)] = [
        ("DateCreated", "最新入库"),
        ("SortName", "名称"),
        ("PremiereDate", "上映日期"),
        ("DoubanRating", "豆瓣评分"),
        ("TmdbRating", "TMDb 评分"),
        ("Random", "随机")
    ]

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

                        ForEach([("", "全部"), ("IsUnplayed", "未观看"), ("IsPlayed", "已观看"), ("IsFavorite", "收藏")], id: \.0) { code, label in
                            let active = watchedFilter == code
                            Button {
                                watchedFilter = code
                                Task { await reload(reset: true) }
                            } label: {
                                Text(label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(active ? .black : OSMTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background {
                                        if active {
                                            Capsule().fill(appState.accentColor)
                                        } else {
                                            Capsule().fill(.ultraThinMaterial)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            OSMPosterCard(
                                item: item,
                                imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                accent: appState.accentColor
                            )
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if item.id == items.last?.id, hasMore, !isLoading {
                                Task { await reload(reset: false) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)

                if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 108)
        }
        .navigationTitle(library.name)
        .navigationSubtitleCompat(totalCount > 0 ? "\(totalCount) 项" : nil)
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        .task {
            let saved = await appState.preferencesStore.sortPreference(for: library.id)
            sortBy = saved.sortBy
            sortOrder = saved.sortOrder
            await reload(reset: true)
        }
    }

    private func saveSortAndReload() async {
        await appState.preferencesStore.setSortPreference(
            OSMLibrarySortPreference(sortBy: sortBy, sortOrder: sortOrder),
            for: library.id
        )
        await reload(reset: true)
    }

    private func reload(reset: Bool) async {
        guard let api = appState.api, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let start = reset ? 0 : items.count
        if let page = try? await api.fetchLibraryItems(
            parentId: library.id,
            sortBy: sortBy,
            sortOrder: sortOrder,
            filters: watchedFilter.isEmpty ? nil : watchedFilter,
            startIndex: start,
            limit: 42
        ) {
            if reset {
                items = page.items
            } else {
                let existingIds = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !existingIds.contains($0.id) })
            }
            totalCount = page.totalRecordCount
            hasMore = items.count < page.totalRecordCount && !page.items.isEmpty
        }
    }
}

private extension View {
    @ViewBuilder
    func navigationSubtitleCompat(_ text: String?) -> some View {
        self
    }
}
