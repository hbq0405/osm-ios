import OSMCore
import OSMDesignSystem
import SwiftUI

/// What can be opened from the library tab besides a library itself.
enum OSMLibraryPage: Hashable {
    case favorites
    case collections(library: OSMMediaItem)
    /// `folder` is `nil` for the top level.
    case folder(library: OSMMediaItem, folder: OSMMediaItem?)

    var title: String {
        switch self {
        case .favorites: return "我的收藏"
        case .collections: return "合集"
        case .folder(let library, let folder): return folder?.name ?? library.name
        }
    }

    fileprivate var emptyText: (title: String, icon: String) {
        switch self {
        case .favorites: return ("还没有收藏", "heart")
        case .collections: return ("该媒体库暂无合集", "rectangle.stack")
        case .folder: return ("这个文件夹是空的", "folder")
        }
    }

    fileprivate func load(_ api: OSMAPIClient, start: Int, limit: Int) async throws -> OSMItemsPage<OSMMediaItem> {
        switch self {
        case .favorites:
            return try await api.fetchFavoriteItems(startIndex: start, limit: limit)
        case .collections(let library):
            return try await api.fetchCollections(libraryId: library.id, startIndex: start, limit: limit)
        case .folder(let library, let folder):
            return try await api.fetchLibraryFolders(libraryId: library.id, folderId: folder?.id, startIndex: start, limit: limit)
        }
    }
}

extension View {
    func osmLibraryPageDestination() -> some View {
        navigationDestination(for: OSMLibraryPage.self) { OSMLibraryPageView(page: $0) }
    }
}

private struct OSMLibraryPageView: View {
    @Environment(OSMAppState.self) private var appState
    let page: OSMLibraryPage

    @State private var items: [OSMMediaItem] = []
    @State private var hasLoaded = false
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var folders: [OSMMediaItem] { items.filter { $0.type == "Folder" } }
    private var titles: [OSMMediaItem] { items.filter { $0.type != "Folder" } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !folders.isEmpty {
                    LazyVStack(spacing: 10) {
                        ForEach(folders) { folder in
                            folderRow(folder).onAppear { loadMore(after: folder) }
                        }
                    }
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)],
                    spacing: 16
                ) {
                    ForEach(titles.map(appState.displayed)) { item in
                        card(item).onAppear { loadMore(after: item) }
                    }
                }

                if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: items.isEmpty ? 220 : 60)
                } else if let errorMessage {
                    HomeSectionFailure(message: errorMessage) { await load(reset: items.isEmpty) }
                        .frame(maxWidth: .infinity, minHeight: items.isEmpty ? 220 : 60)
                } else if hasLoaded, items.isEmpty {
                    ContentUnavailableView(page.emptyText.title, systemImage: page.emptyText.icon)
                        .padding(.top, 48)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await Task { await load(reset: true) }.value }
        .task {
            // Runs again when coming back from a pushed page: keep what is loaded.
            if !hasLoaded { await load(reset: true) }
        }
        .onChange(of: appState.folderCoversRevision) { _, _ in
            Task { await load(reset: true) }
        }
        .onChange(of: appState.unknownStateRevision) { _, _ in
            Task { await load(reset: true) }
        }
        .onUserDataChange { change in
            items = items.map { $0.applying(change) }
            // The server leaves them out as well, so the next page still starts where this list ends.
            if page == .favorites { items.removeAll { $0.userData?.isFavorite != true } }
        }
    }

    private func folderRow(_ folder: OSMMediaItem) -> some View {
        NavigationLink(value: pageOf(folder)) {
            HStack(spacing: 12) {
                if let url = appState.imageURL(for: folder, type: "Primary", maxWidth: 240) {
                    OSMArtworkImage(url: url, aspectRatio: 1, cornerRadius: 10)
                        .frame(width: 48, height: 48)
                } else {
                    Image(systemName: "folder.fill")
                        .font(.title3)
                        .foregroundStyle(appState.accentColor)
                        .frame(width: 48, height: 48)
                        .background(appState.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }
                Text(folder.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(2)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OSMTheme.textSecondary)
            }
            .padding(11)
            .osmGlassCard(cornerRadius: 14)
        }
        .buttonStyle(.plain)
        .modifier(FolderMenu(page: page, folder: folder))
    }

    private struct FolderMenu: ViewModifier {
        let page: OSMLibraryPage
        let folder: OSMMediaItem

        func body(content: Content) -> some View {
            if case .folder(let library, _) = page { content.osmFolderMenu(folder, library: library) } else { content }
        }
    }

    private func pageOf(_ folder: OSMMediaItem) -> OSMLibraryPage {
        guard case .folder(let library, _) = page else { return page }
        return .folder(library: library, folder: folder)
    }

    @ViewBuilder
    private func card(_ item: OSMMediaItem) -> some View {
        let poster = OSMPosterCard(
            item: item,
            imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
            accent: appState.accentColor
        )
        Group {
            if item.type == "Audio" {
                Button { appState.play(item: item) } label: { poster }
            } else {
                NavigationLink(value: item) { poster }
            }
        }
        .buttonStyle(.plain)
        .osmItemMenu(item)
    }

    private func loadMore(after item: OSMMediaItem) {
        // After a failure only on request.
        guard hasMore, !isLoading, errorMessage == nil, items.suffix(12).contains(where: { $0.id == item.id }) else { return }
        Task { await load(reset: false) }
    }

    private func load(reset: Bool) async {
        guard !isLoading, let api = appState.api else { return }
        let sessionID = appState.sessionID
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // A refresh reads as much as is on screen already, so that the page does not jump.
            let loaded = try await page.load(api, start: reset ? 0 : items.count, limit: reset ? max(42, items.count) : 42)
            guard appState.sessionID == sessionID else { return }
            let known = reset ? [] : Set(items.map(\.id))
            items = (reset ? [] : items) + loaded.items.filter { !known.contains($0.id) }
            hasMore = items.count < loaded.totalRecordCount && !loaded.items.isEmpty
            hasLoaded = true
        } catch {
            guard appState.sessionID == sessionID, !Task.isCancelled else { return }
            if case .folder = page, case OSMAPIError.httpError(statusCode: 404, _) = error {
                // The server does not tell the two apart.
                errorMessage = "目录不存在，或当前账号无权查看"
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}
