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

    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 170), spacing: 13)]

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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .navigationDestination(for: OSMMediaItem.self) { item in
                MediaDetailView(itemId: item.id, initialItem: item)
                    .onAppear { recordHistory() }
            }
            .task {
                history = await appState.preferencesStore.searchHistory(scope: appState.preferenceScope)
            }
        }
        .osmActionNotice()
        .osmPlayerCover(inSearch: true)
        .onChange(of: appState.activePlayback?.id) { _, playbackID in
            if playbackID != nil { recordHistory() }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private func search(_ text: String, delay: Duration) {
        searchTask?.cancel()
        searchRequestID &+= 1
        errorMessage = nil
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
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("影视探索与全网搜片", systemImage: "safari.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                    Text("一键发现 TMDb / 豆瓣热门片单，支持 PT 实时流式搜种、共享池、Re0、频道资源与 115 分享导入。")
                        .font(.subheadline)
                        .foregroundStyle(OSMTheme.textSecondary)

                    Button {
                        appState.activeWebBridge = OSMWebBridgeDestination(title: "影视探索", path: "/web/#/discover")
                    } label: {
                        Label("打开完整影视探索工作台", systemImage: "arrow.up.right.square.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(appState.accentColor, in: Capsule())
                    }
                    .padding(.top, 4)
                }
                .padding(18)
                .osmGlassCard(cornerRadius: 22)

                if appState.isAdmin {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("资源快捷入口")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            quickActionCard(title: "PT 资源中心", icon: "antenna.radiowaves.left.and.right", tint: appState.accentColor, path: "/resources/pt")
                            quickActionCard(title: "共享池", icon: "cloud.fill", tint: OSMTheme.sky, path: "/resources/shared-pool")
                            quickActionCard(title: "分享导入", icon: "link.badge.plus", tint: OSMTheme.amber, path: "/resources/share-import")
                            quickActionCard(title: "频道订阅", icon: "paperplane.fill", tint: OSMTheme.emerald, path: "/resources/channels")
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .navigationTitle("探索")
    }

    private func quickActionCard(title: String, icon: String, tint: Color, path: String) -> some View {
        Button {
            appState.activeWebBridge = OSMWebBridgeDestination(title: title, path: path)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .osmGlassCard(cornerRadius: 18)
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
