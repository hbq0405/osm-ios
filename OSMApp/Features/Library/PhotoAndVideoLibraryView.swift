import OSMCore
import OSMDesignSystem
import SwiftUI

struct PhotoFolderNavTarget: Hashable {
    let library: OSMMediaItem
    let folderId: String
    let folderName: String
    let isPhotoAlbum: Bool
}

private struct PhotoLightboxLaunch: Identifiable, Equatable {
    let id = UUID()
    let photos: [OSMMediaItem]
    let initialId: String
}

/// Native browser for OSM Photos (`photos`) and Home Videos (`homevideos`) libraries.
/// Supports both flat grid browsing and physical folder hierarchy drilling, renders photos
/// in a 3-column square gallery with full-screen zoomable lightbox, and plays videos directly.
struct PhotoAndVideoLibraryView: View {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem
    let folderId: String?
    let folderName: String?
    let isPhotoAlbum: Bool

    init(
        library: OSMMediaItem,
        folderId: String? = nil,
        folderName: String? = nil,
        isPhotoAlbum: Bool = false
    ) {
        self.library = library
        self.folderId = folderId
        self.folderName = folderName
        self.isPhotoAlbum = isPhotoAlbum
    }

    private enum BrowseMode: String, CaseIterable {
        case all = "全部"
        case folders = "文件夹"
    }

    @State private var browseMode: BrowseMode = .all
    @State private var sortBy = "DateCreated"
    @State private var sortOrder = "Descending"
    @State private var items: [OSMMediaItem] = []
    @State private var totalCount = 0
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var folderFallbackUsed = false
    @State private var activeLightbox: PhotoLightboxLaunch?
    @State private var loadTask: Task<Void, Never>?
    @State private var activeRequestID: UInt64 = 0

    private var isPhotosLibrary: Bool {
        library.collectionType?.lowercased() == "photos"
    }

    private var isNested: Bool {
        folderId != nil
    }

    private var folderItems: [OSMMediaItem] {
        items.filter { $0.isFolder || $0.type == "Folder" || $0.type == "PhotoAlbum" || $0.type == "CollectionFolder" }
    }

    private var photoItems: [OSMMediaItem] {
        items.filter { $0.type == "Photo" }
    }

    private var videoItems: [OSMMediaItem] {
        items.filter { item in
            let isFolderLike = item.isFolder || item.type == "Folder" || item.type == "PhotoAlbum" || item.type == "CollectionFolder"
            return !isFolderLike && item.type != "Photo"
        }
    }

    private let photoColumns = [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: 4)]
    private let videoColumns = [GridItem(.adaptive(minimum: 164, maximum: 250), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                controlBar

                if isLoading && items.isEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if let errorMessage, items.isEmpty {
                    HomeSectionFailure(message: errorMessage) { await reload(reset: true) }
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if items.isEmpty {
                    ContentUnavailableView(
                        isPhotosLibrary ? "暂无照片" : "暂无视频或照片",
                        systemImage: isPhotosLibrary ? "photo.on.rectangle.angled" : "video.slash"
                    )
                    .padding(.top, 48)
                } else {
                    if !folderItems.isEmpty {
                        folderSection
                    }

                    if !photoItems.isEmpty {
                        photoGridSection
                    }

                    if !videoItems.isEmpty {
                        videoGridSection
                    }

                    if isLoading {
                        ProgressView().tint(appState.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(folderName ?? library.name)
        .navigationBarTitleDisplayMode(isNested ? .inline : .automatic)
        .navigationDestination(for: PhotoFolderNavTarget.self) { target in
            PhotoAndVideoLibraryView(
                library: target.library,
                folderId: target.folderId,
                folderName: target.folderName,
                isPhotoAlbum: target.isPhotoAlbum
            )
        }
        .fullScreenCover(item: $activeLightbox) { launch in
            OSMPhotoLightboxView(photos: launch.photos, initialPhotoId: launch.initialId)
                .environment(appState)
        }
        .refreshable {
            await reload(reset: true)
        }
        .task {
            if items.isEmpty, !isLoading { triggerReload(reset: true) }
        }
        .onChange(of: appState.folderCoversRevision) { _, _ in triggerReload(reset: true) }
        .onUserDataChange { change in
            items = items.map { $0.applying(change) }
        }
    }

    private var controlBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if !isNested {
                    ForEach(BrowseMode.allCases, id: \.self) { mode in
                        let active = browseMode == mode
                        Button {
                            guard browseMode != mode else { return }
                            browseMode = mode
                            triggerReload(reset: true)
                        } label: {
                            Label(
                                mode.rawValue,
                                systemImage: mode == .folders ? "folder" : (isPhotosLibrary ? "photo.on.rectangle" : "square.grid.2x2")
                            )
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

                Menu {
                    ForEach([("DateCreated", "最新入库"), ("SortName", "名称"), ("Random", "随机")], id: \.0) { id, label in
                        Button {
                            sortBy = id
                            triggerReload(reset: true)
                        } label: {
                            HStack {
                                Text(label)
                                if sortBy == id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Label(sortBy == "DateCreated" ? "最新入库" : (sortBy == "Random" ? "随机" : "名称"), systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .osmGlassPill()
                }

                Button {
                    sortOrder = (sortOrder == "Descending") ? "Ascending" : "Descending"
                    triggerReload(reset: true)
                } label: {
                    Label(sortOrder == "Descending" ? "降序" : "升序", systemImage: sortOrder == "Descending" ? "arrow.down" : "arrow.up")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .osmGlassPill()
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !photoItems.isEmpty || !videoItems.isEmpty {
                Text("文件夹 / 相册")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
            }
            LazyVStack(spacing: 10) {
                ForEach(folderItems) { folder in
                    NavigationLink(
                        value: PhotoFolderNavTarget(
                            library: library,
                            folderId: folder.id,
                            folderName: folder.name,
                            isPhotoAlbum: folder.type == "PhotoAlbum"
                        )
                    ) {
                        HStack(spacing: 12) {
                            if let imgURL = appState.imageURL(for: folder, type: "Primary", maxWidth: 240) {
                                OSMArtworkImage(url: imgURL, aspectRatio: 1.0, cornerRadius: 10)
                                    .frame(width: 48, height: 48)
                            } else {
                                Image(systemName: folder.type == "PhotoAlbum" ? "photo.stack.fill" : "folder.fill")
                                    .font(.title3)
                                    .foregroundStyle(appState.accentColor)
                                    .frame(width: 48, height: 48)
                                    .background(appState.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .lineLimit(1)
                                if let count = folder.childCount ?? folder.recursiveItemCount, count > 0 {
                                    Text("\(count) 项")
                                        .font(.caption)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(OSMTheme.textSecondary)
                        }
                        .padding(11)
                        .osmGlassCard(cornerRadius: 14)
                    }
                    .buttonStyle(.plain)
                    .osmFolderMenu(folder, library: library)
                    .onAppear {
                        triggerPaginationIfNeeded(for: folder)
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private var photoGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !folderItems.isEmpty || !videoItems.isEmpty {
                Text("照片（\(photoItems.count)）")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
            }
            LazyVGrid(columns: photoColumns, spacing: 4) {
                ForEach(photoItems) { photo in
                    Button {
                        activeLightbox = PhotoLightboxLaunch(photos: photoItems, initialId: photo.id)
                    } label: {
                        OSMArtworkImage(
                            url: appState.imageURL(for: photo, type: "Primary", maxWidth: 420),
                            aspectRatio: 1.0,
                            cornerRadius: 6
                        )
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        triggerPaginationIfNeeded(for: photo)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var videoGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !folderItems.isEmpty || !photoItems.isEmpty {
                Text("视频（\(videoItems.count)）")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
            }
            LazyVGrid(columns: videoColumns, spacing: 14) {
                ForEach(videoItems.map(appState.displayed)) { item in
                    Group {
                        if item.type == "Series" {
                            NavigationLink(value: item) {
                                homeVideoCard(item)
                            }
                            .buttonStyle(.plain)
                        } else if item.type == "Audio" {
                            Button {
                                appState.play(item: item)
                            } label: {
                                homeVideoCard(item)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                appState.play(item: item)
                            } label: {
                                homeVideoCard(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .osmItemMenu(item)
                    .onAppear {
                        triggerPaginationIfNeeded(for: item)
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func homeVideoCard(_ item: OSMMediaItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                OSMArtworkImage(
                    url: appState.imageURL(for: item, type: "Primary", maxWidth: 480)
                        ?? appState.imageURL(for: item, type: "Backdrop", maxWidth: 480),
                    aspectRatio: 16.0 / 9.0,
                    cornerRadius: 12
                )
                HStack(spacing: 4) {
                    if item.durationSeconds > 0 {
                        Text(formatDuration(item.durationSeconds))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5))
                    } else if item.type == "Series" {
                        Text("合集")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(appState.accentColor, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .padding(6)
            }
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(OSMTheme.textPrimary)
                .lineLimit(1)
            if let year = item.productionYear {
                Text(String(year))
                    .font(.caption2)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
        }
    }

    private func triggerPaginationIfNeeded(for item: OSMMediaItem) {
        if item.id == items.last?.id, hasMore, !isLoading {
            triggerReload(reset: false)
        }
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

    private func reload(reset: Bool) async {
        guard let api = appState.api else { return }
        if !reset && isLoading { return }

        activeRequestID &+= 1
        let reqID = activeRequestID
        let reqMode = browseMode
        let reqSortBy = sortBy
        let reqSortOrder = sortOrder
        let sessionID = appState.sessionID

        if reset {
            items = []
            totalCount = 0
            hasMore = true
        }

        isLoading = true
        errorMessage = nil
        defer {
            if activeRequestID == reqID {
                isLoading = false
            }
        }

        let start = reset ? 0 : items.count
        var page: OSMItemsPage<OSMMediaItem>?
        var failure: String?

        if (reqMode == .folders || (isNested && !isPhotoAlbum)) && !folderFallbackUsed {
            if let folderPage = try? await api.fetchLibraryFolders(
                libraryId: library.id,
                folderId: folderId,
                sortBy: reqSortBy,
                sortOrder: reqSortOrder,
                startIndex: start,
                limit: 60
            ) {
                page = folderPage
            } else {
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                folderFallbackUsed = true
            }
        }

        if page == nil {
            let parent = folderId ?? library.id
            let recursive = !isNested && reqMode == .all
            let includeTypes: String? = isNested
                ? nil
                : (isPhotosLibrary ? "Photo,PhotoAlbum,Video" : "Video,Series,Photo,PhotoAlbum")
            do {
                page = try await api.fetchLibraryItems(
                    parentId: parent,
                    includeItemTypes: includeTypes,
                    sortBy: reqSortBy,
                    sortOrder: reqSortOrder,
                    startIndex: start,
                    limit: 60,
                    recursive: recursive
                )
            } catch {
                failure = error.localizedDescription
            }
        }

        guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }

        if let page {
            if reset {
                items = page.items
            } else {
                let existing = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            }
            totalCount = page.totalRecordCount
            hasMore = items.count < page.totalRecordCount && !page.items.isEmpty
        } else {
            errorMessage = failure
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Full-Screen Swipeable & Zoomable Photo Lightbox

struct OSMPhotoLightboxView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let photos: [OSMMediaItem]
    @State private var selectedId: String
    @State private var chromeVisible = true

    init(photos: [OSMMediaItem], initialPhotoId: String) {
        self.photos = photos
        self._selectedId = State(initialValue: initialPhotoId)
    }

    private var currentIndex: Int {
        photos.firstIndex(where: { $0.id == selectedId }) ?? 0
    }

    private var currentPhoto: OSMMediaItem? {
        photos.indices.contains(currentIndex) ? photos[currentIndex] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selectedId) {
                ForEach(photos) { photo in
                    ZoomablePhotoPage(
                        url: appState.imageURL(for: photo, type: "Primary", maxWidth: 2400)
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            chromeVisible.toggle()
                        }
                    }
                    .tag(photo.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            if chromeVisible {
                VStack {
                    HStack(spacing: 12) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .osmGlassPill()
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(currentPhoto?.name ?? "照片")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(currentIndex + 1) / \(max(1, photos.count))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }

                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .background(
                        LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea(edges: .top)
                    )

                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
    }
}

private struct ZoomablePhotoPage: View {
    let url: URL?
    let onSingleTap: () -> Void

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            OSMRemoteImage(url: url, decoding: .zoomable) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let next = max(1.0, min(5.0, lastScale * value.magnification))
                                    scale = next
                                    if next <= 1.01 {
                                        offset = .zero
                                        lastOffset = .zero
                                    }
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    if scale <= 1.01 {
                                        withAnimation(.spring(response: 0.25)) {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                        }
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: scale > 1.05 ? 4 : 1000)
                                .onChanged { value in
                                    guard scale > 1.05 else { return }
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                if scale > 1.1 {
                                    scale = 1.0
                                    lastScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                } else {
                                    scale = 2.5
                                    lastScale = 2.5
                                }
                            }
                        }
                        .onTapGesture(count: 1) {
                            onSingleTap()
                        }
                case .failure:
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.6))
                        Text("图片加载失败")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .onTapGesture { onSingleTap() }
                case .empty:
                    ProgressView()
                        .tint(.white)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .onTapGesture { onSingleTap() }
                @unknown default:
                    Color.black
                }
            }
        }
    }
}
