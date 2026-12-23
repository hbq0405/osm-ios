import OSMCore
import OSMDesignSystem
import SwiftUI

struct OSMPhotosFilter: Hashable {
    var title: String?
    var dateFrom: String?
    var dateTo: String?
    var personId: Int?
    var country: String?
    var admin1: String?
    var city: String?

    var isEmpty: Bool {
        dateFrom == nil && dateTo == nil && personId == nil && country == nil && admin1 == nil && city == nil
    }
}

struct OSMPhotosNavTarget: Hashable {
    let library: OSMMediaItem
    let filter: OSMPhotosFilter
}

struct OSMPhotoLightboxState: Identifiable, Equatable {
    let id = UUID()
    let photos: [OSMPhotoAsset]
    let initialPhotoId: Int
}

enum OSMPhotosTab: String, CaseIterable, Identifiable {
    case wall
    case timeline
    case people
    case places

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wall: return "照片墙"
        case .timeline: return "时间轴"
        case .people: return "人物"
        case .places: return "地点"
        }
    }
}

enum OSMPhotoAspectStyle: String, CaseIterable, Identifiable {
    case portrait = "竖幅 3:4"
    case square = "方形 1:1"
    case landscape = "横幅 4:3"

    var id: String { rawValue }

    var ratio: CGFloat {
        switch self {
        case .portrait: return 3.0 / 4.0
        case .square: return 1.0
        case .landscape: return 4.0 / 3.0
        }
    }
}

/// Native OSM Photos library browser matching `/api/tv/Users/{uid}/Photos*`:
/// - Tabs: 照片墙 / 时间轴 / 人物 / 地点
/// - Semantic Chinese search (`q=`), sort (`taken_at`, `created_at`, `random`), aspect ratio, slideshow
/// - Full-screen zoomable lightbox with EXIF & recognized faces sheet and original-image toggle
struct OSMPhotosLibraryView: View {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem
    let filter: OSMPhotosFilter

    init(library: OSMMediaItem, filter: OSMPhotosFilter = OSMPhotosFilter()) {
        self.library = library
        self.filter = filter
    }

    @State private var selectedTab: OSMPhotosTab = .wall
    @State private var aspectStyle: OSMPhotoAspectStyle = .portrait
    @State private var sortBy = "taken_at"
    @State private var sortOrder = "desc"
    @State private var searchText = ""
    @State private var activeSearchQuery = ""

    @State private var photos: [OSMPhotoAsset] = []
    @State private var totalPhotos = 0
    @State private var hasMore = true
    @State private var timelineMonths: [OSMPhotoTimelineMonth] = []
    @State private var people: [OSMPhotoPerson] = []
    @State private var places: [OSMPhotoPlace] = []

    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var lightboxState: OSMPhotoLightboxState?
    @State private var slideshowStart: OSMPhotoAsset?
    @State private var loadTask: Task<Void, Never>?
    @State private var activeRequestID: UInt64 = 0

    private var numericLibraryId: Int? {
        OSMAPIClient.numericLibraryId(from: library.id)
    }

    private var isFilteredSubpage: Bool {
        !filter.isEmpty
    }

    private var gridColumns: [GridItem] {
        switch aspectStyle {
        case .landscape:
            return [GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 8)]
        case .portrait, .square:
            return [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 6)]
        }
    }

    private let cardColumns = [GridItem(.adaptive(minimum: 155, maximum: 240), spacing: 12)]
    private let peopleColumns = [GridItem(.adaptive(minimum: 100, maximum: 136), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Top dimension tabs (hidden when drilled into a specific month/person/place)
                if !isFilteredSubpage {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(OSMPhotosTab.allCases) { tab in
                                let active = selectedTab == tab
                                Button {
                                    guard selectedTab != tab else { return }
                                    selectedTab = tab
                                    triggerTabLoad(reset: true)
                                } label: {
                                    Text(tab.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(active ? .black : OSMTheme.textPrimary)
                                        .padding(.horizontal, 14)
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
                }

                if selectedTab == .wall || isFilteredSubpage {
                    semanticSearchBar
                    wallToolbar
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.crimson)
                        .padding(.horizontal, 18)
                }

                if isLoading && isCurrentTabEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    tabContent
                }
            }
            .padding(.top, 8)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(filter.title ?? library.name)
        .navigationBarTitleDisplayMode(isFilteredSubpage ? .inline : .automatic)
        .navigationDestination(for: OSMPhotosNavTarget.self) { target in
            OSMPhotosLibraryView(library: target.library, filter: target.filter)
        }
        .fullScreenCover(item: $lightboxState) { state in
            OSMPhotoAssetLightboxView(
                photos: state.photos,
                initialPhotoId: state.initialPhotoId,
                loadMore: morePhotos
            )
            .environment(appState)
        }
        .fullScreenCover(item: $slideshowStart) { photo in
            OSMPhotoSlideshowView(photos: photos, startingAt: photo.id, appState: appState, loadMore: morePhotos)
                .environment(appState)
        }
        .refreshable {
            await loadCurrentTab(reset: true)
        }
        .task {
            if isCurrentTabEmpty, !isLoading { triggerTabLoad(reset: true) }
        }
    }

    private var isCurrentTabEmpty: Bool {
        if isFilteredSubpage || selectedTab == .wall { return photos.isEmpty }
        switch selectedTab {
        case .wall: return photos.isEmpty
        case .timeline: return timelineMonths.isEmpty
        case .people: return people.isEmpty
        case .places: return places.isEmpty
        }
    }

    private var semanticSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(appState.accentColor)
            TextField("中文语义搜索照片（如：海边、生日、夕阳）", text: $searchText)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .onSubmit {
                    activeSearchQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    triggerTabLoad(reset: true)
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    if !activeSearchQuery.isEmpty {
                        activeSearchQuery = ""
                        triggerTabLoad(reset: true)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .osmGlassCard(cornerRadius: 14)
        .padding(.horizontal, 18)
    }

    private var wallToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(OSMPhotoAspectStyle.allCases) { style in
                        Button {
                            aspectStyle = style
                        } label: {
                            HStack {
                                Text(style.rawValue)
                                if aspectStyle == style { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Label(aspectStyle.rawValue, systemImage: "aspectratio")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .osmGlassPill()
                }

                Menu {
                    ForEach([("taken_at", "拍摄日期"), ("created_at", "入库日期"), ("random", "随机")], id: \.0) { id, label in
                        Button {
                            sortBy = id
                            triggerTabLoad(reset: true)
                        } label: {
                            HStack {
                                Text(label)
                                if sortBy == id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Label(
                        sortBy == "created_at" ? "入库日期" : (sortBy == "random" ? "随机" : "拍摄日期"),
                        systemImage: "arrow.up.arrow.down"
                    )
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .osmGlassPill()
                }

                Button {
                    sortOrder = (sortOrder == "desc") ? "asc" : "desc"
                    triggerTabLoad(reset: true)
                } label: {
                    Label(sortOrder == "desc" ? "降序" : "升序", systemImage: sortOrder == "desc" ? "arrow.down" : "arrow.up")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .osmGlassPill()
                }

                if let first = photos.first {
                    Button {
                        slideshowStart = first
                    } label: {
                        Label("幻灯播放", systemImage: "play.rectangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(appState.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if totalPhotos > 0 {
                    Text("\(photos.count) / \(totalPhotos) 张")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(OSMTheme.textSecondary)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        if isFilteredSubpage || selectedTab == .wall {
            photoWallSection
        } else {
            switch selectedTab {
            case .wall:
                photoWallSection
            case .timeline:
                timelineSection
            case .people:
                peopleSection
            case .places:
                placesSection
            }
        }
    }

    private var photoWallSection: some View {
        Group {
            if photos.isEmpty {
                ContentUnavailableView(
                    activeSearchQuery.isEmpty ? "暂无照片" : "未搜索到匹配照片",
                    systemImage: "photo.on.rectangle.angled"
                )
                .padding(.top, 48)
            } else {
                LazyVGrid(columns: gridColumns, spacing: aspectStyle == .landscape ? 8 : 6) {
                    ForEach(photos) { photo in
                        Button {
                            lightboxState = OSMPhotoLightboxState(photos: photos, initialPhotoId: photo.id)
                        } label: {
                            OSMPhotoGridCell(
                                photo: photo,
                                url: appState.photoImageURL(photoId: photo.id, size: .small),
                                aspectRatio: aspectStyle.ratio
                            )
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if photo.id == photos.last?.id, hasMore, !isLoading {
                                triggerTabLoad(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)

                if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
        }
    }

    private var timelineSection: some View {
        Group {
            if timelineMonths.isEmpty {
                ContentUnavailableView("暂无时间轴记录", systemImage: "calendar")
                    .padding(.top, 48)
            } else {
                LazyVGrid(columns: cardColumns, spacing: 14) {
                    ForEach(timelineMonths) { entry in
                        let range = entry.dateRange
                        NavigationLink(
                            value: OSMPhotosNavTarget(
                                library: library,
                                filter: OSMPhotosFilter(
                                    title: entry.month,
                                    dateFrom: range?.from,
                                    dateTo: range?.to
                                )
                            )
                        ) {
                            ZStack(alignment: .bottomLeading) {
                                OSMArtworkImage(
                                    url: entry.coverAssetId.flatMap { appState.photoImageURL(photoId: $0, size: .small) },
                                    aspectRatio: 4.0 / 3.0,
                                    cornerRadius: 16
                                )
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.82)],
                                    startPoint: .center,
                                    endPoint: .bottom
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.month)
                                        .font(.headline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                    Text("\(entry.count) 张照片")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.82))
                                }
                                .padding(12)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var peopleSection: some View {
        Group {
            if people.isEmpty {
                ContentUnavailableView("暂无识别人物", systemImage: "person.2")
                    .padding(.top, 48)
            } else {
                LazyVGrid(columns: peopleColumns, spacing: 18) {
                    ForEach(people.filter { !$0.isHidden }) { person in
                        NavigationLink(
                            value: OSMPhotosNavTarget(
                                library: library,
                                filter: OSMPhotosFilter(
                                    title: person.name,
                                    personId: person.id
                                )
                            )
                        ) {
                            VStack(spacing: 8) {
                                let thumbURL = person.coverFaceId.flatMap { appState.photoFaceThumbURL(faceId: $0) }
                                    ?? person.coverAssetId.flatMap { appState.photoImageURL(photoId: $0, size: .small) }
                                OSMRemoteImage(url: thumbURL, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                                    if case .success(let image) = phase {
                                        image.resizable().scaledToFill()
                                    } else {
                                        ZStack {
                                            Circle().fill(OSMTheme.surfaceRaised)
                                            Image(systemName: "person.fill")
                                                .font(.title2)
                                                .foregroundStyle(appState.accentColor.opacity(0.75))
                                        }
                                    }
                                }
                                .frame(width: 88, height: 88)
                                .clipShape(Circle())
                                .overlay {
                                    Circle().strokeBorder(OSMTheme.hairline, lineWidth: 0.6)
                                }

                                Text(person.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .lineLimit(1)
                                Text("\(person.photoCount) 张")
                                    .font(.caption2)
                                    .foregroundStyle(OSMTheme.textSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var placesSection: some View {
        Group {
            if places.isEmpty {
                ContentUnavailableView("暂无地点信息", systemImage: "mappin.and.ellipse")
                    .padding(.top, 48)
            } else {
                LazyVGrid(columns: cardColumns, spacing: 14) {
                    ForEach(places) { place in
                        NavigationLink(
                            value: OSMPhotosNavTarget(
                                library: library,
                                filter: OSMPhotosFilter(
                                    title: place.title,
                                    country: place.country,
                                    admin1: place.admin1,
                                    city: place.city
                                )
                            )
                        ) {
                            ZStack(alignment: .bottomLeading) {
                                OSMArtworkImage(
                                    url: place.coverAssetId.flatMap { appState.photoImageURL(photoId: $0, size: .small) },
                                    aspectRatio: 4.0 / 3.0,
                                    cornerRadius: 16
                                )
                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.84)],
                                    startPoint: .center,
                                    endPoint: .bottom
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.title)
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    if !place.subtitle.isEmpty {
                                        Text(place.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.76))
                                            .lineLimit(1)
                                    }
                                    Text("\(place.count) 张照片")
                                        .font(.caption)
                                        .foregroundStyle(appState.accentColor)
                                }
                                .padding(12)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    // MARK: - Data Loading

    private func triggerTabLoad(reset: Bool) {
        if reset {
            loadTask?.cancel()
            loadTask = Task {
                await loadCurrentTab(reset: true)
            }
        } else {
            guard !isLoading else { return }
            loadTask = Task {
                await loadCurrentTab(reset: false)
            }
        }
    }

    private func loadCurrentTab(reset: Bool) async {
        if isFilteredSubpage || selectedTab == .wall {
            await loadPhotos(reset: reset)
            return
        }
        guard let api = appState.api else { return }

        activeRequestID &+= 1
        let reqID = activeRequestID
        let tab = selectedTab
        let sessionID = appState.sessionID

        isLoading = true
        errorMessage = nil
        defer {
            if activeRequestID == reqID {
                isLoading = false
            }
        }

        do {
            switch tab {
            case .wall:
                break
            case .timeline:
                let items = try await api.fetchPhotoTimeline(libraryId: numericLibraryId).items
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                timelineMonths = items
            case .people:
                let items = try await api.fetchPhotoPeople(libraryId: numericLibraryId).items
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                people = items
            case .places:
                let cities = try await api.fetchPhotoPlaces(libraryId: numericLibraryId).cities
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                places = cities
            }
        } catch is CancellationError {
            return
        } catch {
            guard activeRequestID == reqID, appState.sessionID == sessionID else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// For the slideshow: all photos including the next page, or `nil` when there is none.
    private func morePhotos() async -> [OSMPhotoAsset]? {
        guard hasMore else { return nil }
        await loadPhotos(reset: false)
        return photos
    }

    private func loadPhotos(reset: Bool) async {
        guard let api = appState.api else { return }
        if !reset && isLoading { return }

        activeRequestID &+= 1
        let reqID = activeRequestID
        let reqSortBy = sortBy
        let reqSortOrder = sortOrder
        let reqQuery = activeSearchQuery
        let sessionID = appState.sessionID

        if reset {
            photos = []
            totalPhotos = 0
            hasMore = true
        }

        isLoading = true
        errorMessage = nil
        defer {
            if activeRequestID == reqID {
                isLoading = false
            }
        }

        let start = reset ? 0 : photos.count
        do {
            let page = try await api.fetchPhotos(
                libraryId: numericLibraryId,
                sort: reqSortBy,
                order: reqSortOrder,
                start: start,
                limit: 80,
                searchQuery: reqQuery.isEmpty ? nil : reqQuery,
                dateFrom: filter.dateFrom,
                dateTo: filter.dateTo,
                personIds: filter.personId.map { [$0] } ?? [],
                country: filter.country,
                admin1: filter.admin1,
                city: filter.city
            )
            guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
            if reset {
                photos = page.items
            } else {
                let existing = Set(photos.map(\.id))
                photos.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            }
            totalPhotos = page.total
            hasMore = photos.count < page.total && !page.items.isEmpty
            OSMImagePipeline.prefetch(page.items.map { appState.photoImageURL(photoId: $0.id, size: .small) })
        } catch is CancellationError {
            return
        } catch {
            guard activeRequestID == reqID, appState.sessionID == sessionID else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct OSMPhotoGridCell: View {
    let photo: OSMPhotoAsset
    let url: URL?
    let aspectRatio: CGFloat

    var body: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                OSMRemoteImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.18))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure, .empty:
                        OSMTheme.surfaceRaised
                    @unknown default:
                        OSMTheme.surface
                    }
                }
            }
            .clipped()
            // The part cut off would still take the taps meant for the photos beside it.
            .contentShape(Rectangle())
            .overlay(alignment: .bottomLeading) {
                if photo.primaryBadgeText != nil || photo.displayDateText != nil {
                    VStack(alignment: .leading, spacing: 1) {
                        if let badge = photo.primaryBadgeText {
                            Text(badge)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        if let date = photo.displayDateText {
                            Text(date)
                                .font(.system(size: 9, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        LinearGradient(colors: [.clear, .black.opacity(0.76)], startPoint: .top, endPoint: .bottom)
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(OSMTheme.hairline, lineWidth: 0.4)
            }
    }
}

// MARK: - Full-Screen Lightbox with Original Image Toggle & EXIF/Faces Info

struct OSMPhotoAssetLightboxView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let photos: [OSMPhotoAsset]
    let loadMore: () async -> [OSMPhotoAsset]?
    @State private var selectedId: Int
    @State private var chromeVisible = true
    @State private var useOriginal = false
    @State private var showsSlideshow = false
    @State private var enhancedPhoto: OSMPhotoAsset?
    @State private var showInfoSheet = false
    @State private var detail: OSMPhotoDetailResponse?
    @State private var isLoadingDetail = false
    @State private var detailTask: Task<Void, Never>?
    @State private var detailRequestID: UInt64 = 0

    init(photos: [OSMPhotoAsset], initialPhotoId: Int, loadMore: @escaping () async -> [OSMPhotoAsset]?) {
        self.photos = photos
        self.loadMore = loadMore
        self._selectedId = State(initialValue: initialPhotoId)
    }

    private var currentIndex: Int {
        photos.firstIndex(where: { $0.id == selectedId }) ?? 0
    }

    private var currentPhoto: OSMPhotoAsset? {
        photos.indices.contains(currentIndex) ? photos[currentIndex] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selectedId) {
                ForEach(photos) { photo in
                    OSMPhotoZoomablePage(
                        url: appState.photoImageURL(photoId: photo.id, size: useOriginal ? .original : .preview)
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
                    // Top Bar
                    HStack(spacing: 10) {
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
                            Text(currentPhoto?.filename ?? "照片")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(currentIndex + 1) / \(max(1, photos.count))")
                                    .monospacedDigit()
                                if let date = currentPhoto?.displayDateText {
                                    Text("· \(date)")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        }

                        Spacer(minLength: 0)

                        Button {
                            showsSlideshow = true
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .osmGlassPill()
                        }
                        .accessibilityLabel("从这张开始播放幻灯片")

                        Button {
                            enhancedPhoto = currentPhoto
                        } label: {
                            Image(systemName: "wand.and.stars")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .osmGlassPill()
                        }
                        .accessibilityLabel("AI 画质修复")

                        Button {
                            useOriginal.toggle()
                        } label: {
                            Text(useOriginal ? "原图" : "预览")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(useOriginal ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background {
                                    if useOriginal {
                                        Capsule().fill(appState.accentColor)
                                    } else {
                                        Capsule().fill(.ultraThinMaterial)
                                    }
                                }
                        }
                        .buttonStyle(.plain)

                        Button {
                            showInfoSheet = true
                            triggerLoadDetail(photoId: selectedId)
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .osmGlassPill()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                    .background(
                        LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea(edges: .top)
                    )

                    Spacer()

                    // Bottom quick metadata strip
                    if let photo = currentPhoto,
                       photo.fullLocationLabel != nil || (photo.personNames?.isEmpty == false) {
                        HStack(spacing: 10) {
                            if let people = photo.personNames, !people.isEmpty {
                                Label(people.joined(separator: "、"), systemImage: "person.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            if let loc = photo.fullLocationLabel {
                                Label(loc, systemImage: "mappin.and.ellipse")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(colors: [.clear, .black.opacity(0.76)], startPoint: .top, endPoint: .bottom)
                                .ignoresSafeArea(edges: .bottom)
                        )
                    }
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
        .sheet(isPresented: $showInfoSheet) {
            photoInfoSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .fullScreenCover(isPresented: $showsSlideshow) {
            OSMPhotoSlideshowView(photos: photos, startingAt: selectedId, appState: appState, loadMore: loadMore) { photoId in
                // It may have gone on to photos this page does not have.
                if photos.contains(where: { $0.id == photoId }) { selectedId = photoId }
            }
            .environment(appState)
        }
        .fullScreenCover(item: $enhancedPhoto) { photo in
            OSMPhotoEnhanceView(photo: photo, api: appState.api)
                .environment(appState)
        }
        .onChange(of: selectedId) { _, newId in
            detailTask?.cancel()
            detail = nil
            if showInfoSheet {
                triggerLoadDetail(photoId: newId)
            }
        }
        .onDisappear {
            detailTask?.cancel()
        }
    }

    private var photoInfoSheet: some View {
        NavigationStack {
            List {
                let asset = detail?.asset ?? currentPhoto
                if let asset {
                    Section("拍摄信息") {
                        LabeledContent("文件名", value: asset.filename)
                        if let taken = asset.takenAt {
                            LabeledContent("拍摄时间", value: String(taken.prefix(19)).replacingOccurrences(of: "T", with: " "))
                        }
                        if let w = asset.width, let h = asset.height {
                            LabeledContent("尺寸", value: "\(w) × \(h)")
                        }
                        if let size = asset.fileSize, size > 0 {
                            LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                        if let model = asset.cameraModel, !model.isEmpty {
                            let cam = [asset.cameraMake, model].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
                            LabeledContent("设备", value: cam)
                        }
                        if let lens = asset.lensModel, !lens.isEmpty {
                            LabeledContent("镜头", value: lens)
                        }
                        let exifBits = [
                            asset.focalLength.map { String(format: "%.0fmm", $0) },
                            asset.aperture.map { String(format: "f/%.1f", $0) },
                            asset.exposureTime.map { "\($0)s" },
                            asset.iso.map { "ISO \($0)" }
                        ].compactMap { $0 }
                        if !exifBits.isEmpty {
                            LabeledContent("参数", value: exifBits.joined(separator: " · "))
                        }
                    }

                    Section("地理定位") {
                        Text(asset.fullLocationLabel ?? "位置未知")
                            .foregroundStyle(asset.fullLocationLabel != nil ? OSMTheme.textPrimary : OSMTheme.textSecondary)
                    }
                }

                Section("识别人脸") {
                    if isLoadingDetail {
                        ProgressView().tint(appState.accentColor)
                    } else if let faces = detail?.faces.filter({ !$0.isHidden }), !faces.isEmpty {
                        ForEach(faces) { face in
                            HStack {
                                Image(systemName: "person.crop.circle.fill")
                                    .foregroundStyle(appState.accentColor)
                                Text(face.personName ?? "未命名人物")
                                Spacer()
                                if let score = face.score {
                                    Text(String(format: "%.0f%%", score * 100))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                            }
                        }
                    } else if let names = currentPhoto?.personNames, !names.isEmpty {
                        ForEach(names, id: \.self) { name in
                            Label(name, systemImage: "person.crop.circle.fill")
                        }
                    } else {
                        Text("未识别到人物")
                            .foregroundStyle(OSMTheme.textSecondary)
                    }
                }
            }
            .navigationTitle("照片详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showInfoSheet = false }
                }
            }
        }
    }

    private func triggerLoadDetail(photoId: Int) {
        detailTask?.cancel()
        detailTask = Task {
            await loadDetail(photoId: photoId)
        }
    }

    private func loadDetail(photoId: Int) async {
        guard let api = appState.api else { return }
        detailRequestID &+= 1
        let reqID = detailRequestID
        let sessionID = appState.sessionID
        isLoadingDetail = true
        defer {
            if detailRequestID == reqID {
                isLoadingDetail = false
            }
        }
        let fetched = try? await api.fetchPhotoDetail(photoId: photoId)
        guard detailRequestID == reqID,
              !Task.isCancelled,
              selectedId == photoId,
              appState.sessionID == sessionID else { return }
        detail = fetched
    }
}

private struct OSMPhotoZoomablePage: View {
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
                        Text("照片加载失败")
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
