import OSMCore
import OSMDesignSystem
import SwiftUI

struct GlobalSearchSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [OSMMediaItem] = []
    @State private var history: [String] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var searchRequestID: UInt64 = 0
    /// What TMDb knows, for accounts that may search it.
    @State private var discovery = OSMDiscoverySearch()
    @State private var isDiscovering = false
    @State private var discoveryError: String?
    @State private var discoveryTask: Task<Void, Never>?

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                OSMAmbientBackdrop(accent: appState.accentColor, pureBlack: appState.pureBlackMode)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if query.trimmingCharacters(in: .whitespaces).isEmpty {
                            if !history.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("搜索历史")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(OSMTheme.textSecondary)
                                        Spacer()
                                        Button("清空") {
                                            let scope = appState.preferenceScope
                                            Task {
                                                await appState.preferencesStore.clearSearchHistory(scope: scope)
                                                history = []
                                            }
                                        }
                                        .font(.caption)
                                    }
                                    FlowChipStack(items: history) { term in
                                        query = term
                                    }
                                }
                                .padding(.horizontal, 18)
                            } else {
                                ContentUnavailableView(
                                    "搜索媒体库",
                                    systemImage: "magnifyingglass",
                                    description: Text("输入电影、剧集、人物或音乐名称")
                                )
                                .padding(.top, 48)
                            }
                        } else if isSearching && results.isEmpty {
                            ProgressView().tint(appState.accentColor)
                                .frame(maxWidth: .infinity, minHeight: 200)
                        } else if appState.hasDiscoveryAccess {
                            sectionTitle("媒体库")
                            if let errorMessage {
                                OSMDiscoveryErrorRow(message: errorMessage) { search(query, delay: .zero) }
                                    .padding(.horizontal, 18)
                            } else if results.isEmpty {
                                Text("媒体库中没有匹配的内容")
                                    .font(.subheadline)
                                    .foregroundStyle(OSMTheme.textSecondary)
                                    .padding(.horizontal, 18)
                            } else {
                                libraryGrid
                            }
                            discoverySection
                        } else if let errorMessage {
                            ContentUnavailableView {
                                Label("搜索失败", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(errorMessage)
                            } actions: {
                                Button("重试") { search(query, delay: .zero) }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.top, 48)
                        } else if results.isEmpty {
                            ContentUnavailableView(
                                "未找到匹配媒体",
                                systemImage: "film.stack",
                                description: Text("换个关键词试试，或前往「探索」全网搜片")
                            )
                            .padding(.top, 48)
                        } else {
                            libraryGrid
                        }
                    }
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("全局搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索电影、剧集、人物或音乐")
            .onChange(of: query) { _, newValue in
                search(newValue, delay: .milliseconds(260))
            }
            .onSubmit(of: .search) { recordHistory() }
            .onUserDataChange { change in
                results = results.map { $0.applying(change) }
            }
            .onChange(of: appState.deletedItemId) { _, deleted in
                results.removeAll { $0.id == deleted }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .navigationDestination(for: OSMMediaItem.self) { item in
                MediaDetailView(itemId: item.id, initialItem: item)
                    .onAppear { recordHistory() }
            }
            .osmDiscoveryDestinations()
            .task {
                history = await appState.preferencesStore.searchHistory(scope: appState.preferenceScope)
            }
        }
        .osmActionNotice()
        .osmMaintenanceAlerts(inSearch: true)
        .osmPlayerCover(inSearch: true)
        .onChange(of: appState.videoPlayback?.id) { _, playbackID in
            if playbackID != nil { recordHistory() }
        }
        .onDisappear {
            searchTask?.cancel()
            discoveryTask?.cancel()
        }
    }

    private var libraryGrid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(results.map(appState.displayed)) { item in
                if item.type == "Audio" {
                    Button {
                        recordHistory()
                        appState.play(item: item)
                        dismiss()
                    } label: {
                        OSMPosterCard(
                            item: item,
                            imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                            accent: appState.accentColor
                        )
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
                    }
                    .buttonStyle(.plain)
                    .osmItemMenu(item)
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline.weight(.bold))
            .foregroundStyle(OSMTheme.textPrimary)
            .padding(.horizontal, 18)
    }

    /// Titles that are not among the results from the library.
    @ViewBuilder
    private var discoverySection: some View {
        let known = Set(results.map(\.id))
        let items = discovery.items.filter { item in item.state.mediaItemId.map { !known.contains($0) } ?? true }
        sectionTitle("探索")
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    OSMDiscoveryCard(item: item)
                        .simultaneousGesture(TapGesture().onEnded { recordHistory() })
                }
            }
            if let error = discoveryError ?? discovery.error {
                OSMDiscoveryErrorRow(message: error) { await discoverMore() }
            } else if isDiscovering || discovery.hasMore {
                ProgressView().tint(appState.accentColor)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .osmOnVisible(id: OSMDiscoveryItem.Kind.allCases.map(discovery.nextPage)) {
                        if !isDiscovering { await discoverMore() }
                    }
            } else if items.isEmpty {
                Text("没有其他结果")
                    .font(.subheadline)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
        }
        .padding(.horizontal, 18)
    }

    private func search(_ text: String, delay: Duration) {
        searchTask?.cancel()
        searchRequestID &+= 1
        errorMessage = nil
        discoveryTask?.cancel()
        discovery = OSMDiscoverySearch()
        discoveryError = nil
        isDiscovering = false
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            results = []
            isSearching = false
            return
        }
        // Covers the debounce delay too, so "no results" never flashes before the request is sent.
        isSearching = true
        let reqID = searchRequestID
        searchTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await performSearch(term, reqID: reqID)
        }
        guard appState.hasDiscoveryAccess else { return }
        isDiscovering = true
        discoveryTask = Task {
            // Every search asks TMDb, so wait until the typing has stopped.
            try? await Task.sleep(for: delay * 3)
            guard !Task.isCancelled else { return }
            await discoverMore()
        }
    }

    private func discoverMore() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api = appState.api, !term.isEmpty else { return }
        let reqID = searchRequestID
        isDiscovering = true
        do {
            let found = try await api.searchDiscovery(term, continuing: discovery)
            guard searchRequestID == reqID else { return }
            appState.didLoad(Array(found.items.dropFirst(discovery.items.count)))
            discovery = found
            discoveryError = nil
        } catch {
            guard searchRequestID == reqID else { return }
            // Cancelled by scrolling away, it starts again on the way back.
            if !Task.isCancelled { discoveryError = error.localizedDescription }
        }
        isDiscovering = false
    }

    private func performSearch(_ term: String, reqID: UInt64) async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        do {
            let page = try await api.fetchLibraryItems(
                sortBy: "SortName",
                sortOrder: "Ascending",
                searchTerm: term,
                startIndex: 0,
                limit: 40
            )
            guard searchRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
            results = page.items
        } catch {
            guard searchRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
            results = []
            errorMessage = error.localizedDescription
        }
        isSearching = false
    }

    /// Only complete terms are remembered: when submitted from the keyboard or when a result is opened.
    private func recordHistory() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let scope = appState.preferenceScope
        Task {
            await appState.preferencesStore.recordSearch(term, scope: scope)
            history = await appState.preferencesStore.searchHistory(scope: scope)
        }
    }
}

struct DiscoverHubView: View {
    @Environment(OSMAppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if appState.isAdmin { shortcuts }
                if appState.hasDiscoveryAccess {
                    OSMDiscoveryBrowser()
                } else {
                    ContentUnavailableView(
                        "暂时不能探索",
                        systemImage: "safari",
                        description: Text("影视探索需要服务器有 Plus / Pro 授权，并且你的账号有访问权限")
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .navigationTitle("探索")
        .osmDiscoveryDestinations()
    }

    /// Pages of the web app for administrators.
    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                shortcut("PT 资源中心", icon: "antenna.radiowaves.left.and.right", tint: appState.accentColor, path: "/resources/pt")
                shortcut("共享池", icon: "cloud.fill", tint: OSMTheme.sky, path: "/resources/shared-pool")
                shortcut("分享导入", icon: "link.badge.plus", tint: OSMTheme.amber, path: "/resources/share-import")
                shortcut("频道订阅", icon: "paperplane.fill", tint: OSMTheme.emerald, path: "/resources/channels")
            }
        }
        .scrollClipDisabled()
    }

    private func shortcut(_ label: String, icon: String, tint: Color, path: String) -> some View {
        Button {
            appState.activeWebBridge = OSMWebBridgeDestination(title: label, path: path)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(label).foregroundStyle(OSMTheme.textPrimary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .osmGlassCard(cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }
}

private struct FlowChipStack: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Button {
                        onTap(item)
                    } label: {
                        Text(item)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(OSMTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .osmGlassPill()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
