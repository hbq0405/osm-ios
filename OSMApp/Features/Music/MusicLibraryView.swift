import OSMCore
import OSMDesignSystem
import SwiftUI

struct MusicGroupNavTarget: Hashable {
    let libraryId: String
    let tab: String
    let group: OSMMusicGroup
    let artistKey: String?
}

extension View {
    func osmMusicDestinations() -> some View {
        navigationDestination(for: MusicGroupNavTarget.self) { target in
            if target.tab == "artists" {
                MusicArtistDetailView(libraryId: target.libraryId, artistGroup: target.group)
            } else {
                MusicCollectionDetailView(
                    libraryId: target.libraryId,
                    tab: target.tab,
                    group: target.group,
                    artistKey: target.artistKey
                )
            }
        }
    }
}

enum MusicLibraryTab: String, CaseIterable, Identifiable {
    case recommended
    case albums
    case artists
    case songs
    case playlists
    case videos
    case folders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recommended: return "推荐"
        case .albums: return "专辑"
        case .artists: return "歌手"
        case .songs: return "歌曲"
        case .playlists: return "歌单"
        case .videos: return "MV"
        case .folders: return "文件夹"
        }
    }
}

/// Native OSM Music Library browser entered directly from Media Library (`CollectionType == "music"`).
struct MusicLibraryView: View {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem

    @State private var selectedTab: MusicLibraryTab = .recommended
    @State private var sortBy = "DateCreated"
    @State private var sortOrder = "Descending"
    @State private var isLoading = false
    @State private var errorMessage: String?

    // Recommended
    @State private var latestAlbums: [OSMMusicGroup] = []
    @State private var recentTracks: [OSMMediaItem] = []
    @State private var frequentTracks: [OSMMediaItem] = []

    // Groups (Albums / Artists / Playlists)
    @State private var groups: [OSMMusicGroup] = []
    @State private var totalGroups = 0

    // Songs / MV / Folders
    @State private var tracks: [OSMMediaItem] = []
    @State private var folders: [OSMMusicGroup] = []
    /// What `tracks` lacks of the whole list.
    @State private var tracksRest: OSMMusicListRest?
    @State private var savingTrack: OSMMediaItem?
    @State private var isNamingPlaylist = false
    @State private var loadTask: Task<Void, Never>?
    @State private var activeRequestID: UInt64 = 0

    private let albumColumns = [GridItem(.adaptive(minimum: 145, maximum: 200), spacing: 14)]
    private let artistColumns = [GridItem(.adaptive(minimum: 100, maximum: 135), spacing: 14)]
    private let mvColumns = [GridItem(.adaptive(minimum: 165, maximum: 260), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Horizontal Tab Pill Strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(MusicLibraryTab.allCases) { tab in
                            let active = selectedTab == tab
                            Button {
                                guard selectedTab != tab else { return }
                                selectedTab = tab
                                triggerLoad(reset: true)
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

                if [.albums, .artists, .songs, .videos].contains(selectedTab) {
                    sortAndQuickPlayBar
                }
                if selectedTab == .playlists {
                    Button {
                        isNamingPlaylist = true
                    } label: {
                        Label("新建歌单", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .osmGlassPill()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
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
                    tabBody
                }
            }
            .padding(.top, 8)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(library.name)
        .osmMusicDestinations()
        .refreshable {
            await loadCurrentTab(reset: true)
        }
        .task {
            if isCurrentTabEmpty, !isLoading { triggerLoad(reset: true) }
        }
        .onChange(of: appState.musicPlaylistsRevision) {
            if selectedTab == .playlists { triggerLoad(reset: true) }
        }
        .osmNewPlaylistAlert(isPresented: $isNamingPlaylist)
        .sheet(item: $savingTrack) { OSMPlaylistPickerSheet(track: $0) }
    }

    private var isCurrentTabEmpty: Bool {
        switch selectedTab {
        case .recommended: return latestAlbums.isEmpty && recentTracks.isEmpty && frequentTracks.isEmpty
        case .albums, .artists, .playlists: return groups.isEmpty
        case .songs, .videos: return tracks.isEmpty
        case .folders: return folders.isEmpty && tracks.isEmpty
        }
    }

    private var sortAndQuickPlayBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Menu {
                    ForEach([("DateCreated", "最新入库"), ("SortName", "名称"), ("Random", "随机")], id: \.0) { id, label in
                        Button {
                            sortBy = id
                            triggerLoad(reset: true)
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
                        .padding(.vertical, 7)
                        .osmGlassPill()
                }

                Button {
                    sortOrder = (sortOrder == "Descending") ? "Ascending" : "Descending"
                    triggerLoad(reset: true)
                } label: {
                    Label(sortOrder == "Descending" ? "降序" : "升序", systemImage: sortOrder == "Descending" ? "arrow.down" : "arrow.up")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .osmGlassPill()
                }

                if selectedTab == .songs, !tracks.isEmpty {
                    Button {
                        if let first = tracks.first {
                            appState.playMusic(track: first, in: tracks, rest: tracksRest, mode: .sequence)
                        }
                    } label: {
                        Label("顺序播放", systemImage: "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(appState.accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await shuffleAllSongs() }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OSMTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .osmGlassPill()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var tabBody: some View {
        switch selectedTab {
        case .recommended:
            recommendedContent
        case .albums:
            albumsGrid(groups, tab: "albums")
        case .artists:
            artistsGrid(groups)
        case .songs:
            trackListSection(tracks, numbered: false, rest: tracksRest)
        case .playlists:
            albumsGrid(groups, tab: "playlists")
        case .videos:
            musicVideosGrid(tracks)
        case .folders:
            foldersContent
        }
    }

    @ViewBuilder
    private var recommendedContent: some View {
        if !latestAlbums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("最新入库")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 13) {
                        ForEach(latestAlbums) { album in
                            NavigationLink(value: MusicGroupNavTarget(libraryId: library.id, tab: "albums", group: album, artistKey: nil)) {
                                MusicGroupCard(
                                    group: album,
                                    artworkURL: appState.musicArtworkURL(for: album, maxWidth: 360),
                                    accent: appState.accentColor
                                )
                                .frame(width: 142)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }

        if !recentTracks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("最近听的")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
                trackListSection(recentTracks, numbered: false)
            }
        }

        if !frequentTracks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("最常听的")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .padding(.horizontal, 18)
                trackListSection(frequentTracks, numbered: false)
            }
        }

        if latestAlbums.isEmpty && recentTracks.isEmpty && frequentTracks.isEmpty {
            ContentUnavailableView("暂无音乐内容", systemImage: "music.note")
                .padding(.top, 40)
        }
    }

    private func albumsGrid(_ items: [OSMMusicGroup], tab: String) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(tab == "playlists" ? "暂无歌单" : "暂无专辑", systemImage: "square.stack")
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: albumColumns, spacing: 16) {
                    ForEach(items) { group in
                        NavigationLink(value: MusicGroupNavTarget(libraryId: library.id, tab: tab, group: group, artistKey: nil)) {
                            MusicGroupCard(
                                group: group,
                                artworkURL: appState.musicArtworkURL(for: group, maxWidth: 400),
                                accent: appState.accentColor
                            )
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if group.id == items.last?.id, items.count < totalGroups, !isLoading {
                                triggerLoad(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func artistsGrid(_ items: [OSMMusicGroup]) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("暂无歌手", systemImage: "music.mic")
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: artistColumns, spacing: 18) {
                    ForEach(items) { artist in
                        NavigationLink(value: MusicGroupNavTarget(libraryId: library.id, tab: "artists", group: artist, artistKey: nil)) {
                            VStack(spacing: 8) {
                                MusicArtistAvatar(
                                    url: appState.musicArtworkURL(for: artist, maxWidth: 240),
                                    accent: appState.accentColor
                                )
                                .frame(width: 88, height: 88)
                                Text(artist.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .lineLimit(1)
                                Text("\(artist.audioCount) 首")
                                    .font(.caption2)
                                    .foregroundStyle(OSMTheme.textSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if artist.id == items.last?.id, items.count < totalGroups, !isLoading {
                                triggerLoad(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func trackListSection(_ items: [OSMMediaItem], numbered: Bool, rest: OSMMusicListRest? = nil) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("暂无歌曲", systemImage: "music.note.list")
                    .padding(.top, 40)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, track in
                        MusicTrackRow(
                            track: track,
                            index: numbered ? (track.indexNumber ?? idx + 1) : nil,
                            artworkURL: appState.imageURL(for: track, type: "Primary", maxWidth: 160),
                            isPlayingCurrent: appState.musicPlayer.currentTrack?.id == track.id,
                            accent: appState.accentColor
                        ) {
                            appState.playMusic(track: track, in: items, rest: rest)
                        }
                        .contextMenu {
                            Button { savingTrack = track } label: { Label("保存到歌单", systemImage: "text.badge.plus") }
                        }
                        .onAppear {
                            if rest?.isEmpty == false, track.id == items.last?.id, !isLoading {
                                triggerLoad(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func musicVideosGrid(_ items: [OSMMediaItem]) -> some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView("暂无 MV", systemImage: "film.stack")
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: mvColumns, spacing: 14) {
                    ForEach(items) { video in
                        Button {
                            appState.playMusicVideo(video, in: items, rest: tracksRest)
                        } label: {
                            MusicVideoCard(
                                video: video,
                                imageURL: appState.imageURL(for: video, type: "Primary", maxWidth: 480)
                                    ?? appState.imageURL(for: video, type: "Backdrop", maxWidth: 480),
                                accent: appState.accentColor
                            )
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if video.id == items.last?.id, tracksRest?.isEmpty == false, !isLoading {
                                triggerLoad(reset: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var foldersContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !folders.isEmpty {
                LazyVStack(spacing: 10) {
                    ForEach(folders) { folder in
                        NavigationLink(value: MusicGroupNavTarget(libraryId: library.id, tab: "folders", group: folder, artistKey: nil)) {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill")
                                    .font(.title3)
                                    .foregroundStyle(appState.accentColor)
                                    .frame(width: 40, height: 40)
                                    .background(appState.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(folder.count) 项")
                                        .font(.caption)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textSecondary)
                            }
                            .padding(12)
                            .osmGlassCard(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }

            if !tracks.isEmpty {
                trackListSection(tracks, numbered: false)
            } else if folders.isEmpty {
                ContentUnavailableView("暂无音乐文件夹", systemImage: "folder")
                    .padding(.top, 40)
            }
        }
    }

    /// Asks for the songs in random order, so that all of them have their chance and not only those loaded here.
    private func shuffleAllSongs() async {
        guard let api = appState.api else { return }
        var rest = OSMMusicListRest(
            query: OSMMusicTrackQuery(parentId: library.id, tab: "songs", sortBy: "Random", shuffleSeed: UUID().uuidString),
            nextStart: 0, total: 0
        )
        do {
            let resp = try await api.fetchMusicTracks(rest.query)
            guard let first = resp.items.first else { return }
            rest.received(resp.items.count, total: resp.totalRecordCount)
            appState.playMusic(track: first, in: resp.items, rest: rest, mode: .shuffle)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func triggerLoad(reset: Bool) {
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
        guard let api = appState.api else { return }
        if !reset && isLoading { return }

        activeRequestID &+= 1
        let reqID = activeRequestID
        let tab = selectedTab
        let reqSortBy = sortBy
        let reqSortOrder = sortOrder
        let sessionID = appState.sessionID

        if reset {
            switch tab {
            case .recommended:
                break
            case .albums, .artists, .playlists:
                groups = []
                totalGroups = 0
            case .songs, .videos:
                tracks = []
                tracksRest = nil
            case .folders:
                folders = []
                tracks = []
            }
        }

        isLoading = true
        errorMessage = nil
        defer {
            if activeRequestID == reqID {
                isLoading = false
            }
        }

        do {
            switch tab {
            case .recommended:
                let resp = try await api.fetchMusicRecommended(parentId: library.id)
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                latestAlbums = resp.latest
                recentTracks = resp.recent
                frequentTracks = resp.frequent
            case .albums, .artists:
                let start = reset ? 0 : groups.count
                let resp = try await api.fetchMusicGroups(
                    parentId: library.id,
                    tab: tab.rawValue,
                    sortBy: reqSortBy,
                    sortOrder: reqSortOrder,
                    startIndex: start,
                    limit: 60
                )
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                if reset {
                    groups = resp.items
                } else {
                    let existing = Set(groups.map(\.id))
                    groups.append(contentsOf: resp.items.filter { !existing.contains($0.id) })
                }
                totalGroups = resp.totalRecordCount
            case .playlists:
                let playlists = try await api.fetchMusicPlaylists(parentId: library.id)
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                groups = playlists
                totalGroups = playlists.count
            case .songs, .videos:
                var rest = (reset ? nil : tracksRest) ?? OSMMusicListRest(
                    query: OSMMusicTrackQuery(
                        parentId: library.id, tab: tab.rawValue, sortBy: reqSortBy, sortOrder: reqSortOrder,
                        shuffleSeed: reqSortBy == "Random" ? UUID().uuidString : nil
                    ),
                    nextStart: 0, total: 0
                )
                let resp = try await api.fetchMusicTracks(rest.query, startIndex: rest.nextStart, limit: 80)
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                if reset {
                    tracks = resp.items
                } else {
                    let existing = Set(tracks.map(\.id))
                    tracks.append(contentsOf: resp.items.filter { !existing.contains($0.id) })
                }
                rest.received(resp.items.count, total: resp.totalRecordCount)
                tracksRest = rest
            case .folders:
                // The songs directly in the library's root, of which the server has none.
                let resp = try await api.fetchMusicTracks(OSMMusicTrackQuery(parentId: library.id, tab: "folders"))
                guard activeRequestID == reqID, !Task.isCancelled, appState.sessionID == sessionID else { return }
                folders = resp.folders
                tracks = resp.items
            }
        } catch is CancellationError {
            return
        } catch {
            guard activeRequestID == reqID, appState.sessionID == sessionID else { return }
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Album / Playlist / Folder Detail View

struct MusicCollectionDetailView: View {
    @Environment(OSMAppState.self) private var appState
    let libraryId: String
    let tab: String
    let group: OSMMusicGroup
    let artistKey: String?

    @Environment(\.dismiss) private var dismiss
    @State private var detailGroup: OSMMusicGroup?
    @State private var tracks: [OSMMediaItem] = []
    @State private var folders: [OSMMusicGroup] = []
    @State private var videos: [OSMMediaItem] = []
    /// What `tracks` lacks of the whole list.
    @State private var rest: OSMMusicListRest?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var savingTrack: OSMMediaItem?
    @State private var isConfirmingDeletion = false

    private var activeGroup: OSMMusicGroup { detailGroup ?? group }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header
                HStack(alignment: .top, spacing: 16) {
                    OSMArtworkImage(
                        url: appState.musicArtworkURL(for: activeGroup, maxWidth: 480),
                        aspectRatio: 1.0,
                        cornerRadius: 16
                    )
                    .frame(width: 118, height: 118)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(activeGroup.displayName)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)
                            .lineLimit(3)
                        if let artist = activeGroup.artist, !artist.isEmpty {
                            Text(artist)
                                .font(.subheadline)
                                .foregroundStyle(OSMTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Text("\(rest?.total ?? tracks.count) 首歌曲" + (videos.isEmpty ? "" : " · \(videos.count) 个 MV"))
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)

                        if !tracks.isEmpty {
                            HStack(spacing: 8) {
                                Button {
                                    if let first = tracks.first {
                                        appState.playMusic(track: first, in: tracks, rest: rest, mode: .sequence)
                                    }
                                } label: {
                                    Label("播放全部", systemImage: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(appState.accentColor, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if let picked = tracks.randomElement() {
                                        appState.playMusic(track: picked, in: tracks, rest: rest, mode: .shuffle)
                                    }
                                } label: {
                                    Image(systemName: "shuffle")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                        .frame(width: 32, height: 30)
                                        .osmGlassPill()
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.horizontal, 18)

                if let notes = activeGroup.releaseNotes, !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .padding(.horizontal, 18)
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.crimson)
                        .padding(.horizontal, 18)
                }

                if isLoading && tracks.isEmpty && folders.isEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    if !folders.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(folders) { sub in
                                NavigationLink(value: MusicGroupNavTarget(libraryId: libraryId, tab: "folders", group: sub, artistKey: nil)) {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(appState.accentColor)
                                        Text(sub.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(OSMTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(sub.count) 项")
                                            .font(.caption)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                    }
                                    .padding(12)
                                    .osmGlassCard(cornerRadius: 14)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 18)
                    }

                    if !tracks.isEmpty {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                                MusicTrackRow(
                                    track: track,
                                    index: track.indexNumber ?? (idx + 1),
                                    artworkURL: appState.imageURL(for: track, type: "Primary", maxWidth: 160),
                                    isPlayingCurrent: appState.musicPlayer.currentTrack?.id == track.id,
                                    accent: appState.accentColor
                                ) {
                                    appState.playMusic(track: track, in: tracks, rest: rest)
                                }
                                .contextMenu {
                                    Button { savingTrack = track } label: { Label("保存到歌单", systemImage: "text.badge.plus") }
                                    if tab == "playlists" {
                                        Button(role: .destructive) {
                                            remove(track)
                                        } label: {
                                            Label("从歌单移出", systemImage: "text.badge.minus")
                                        }
                                    }
                                }
                                .onAppear {
                                    if track.id == tracks.last?.id, !isLoading { Task { await loadMore() } }
                                }
                            }
                            if isLoading {
                                ProgressView().tint(appState.accentColor).padding()
                            } else if rest?.isEmpty == false, errorMessage != nil {
                                Button("加载更多") { Task { await loadMore() } }
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding(.horizontal, 18)
                    }

                    if !videos.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("相关 MV")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) {
                                    ForEach(videos) { mv in
                                        Button {
                                            appState.playMusicVideo(mv, in: videos)
                                        } label: {
                                            MusicVideoCard(
                                                video: mv,
                                                imageURL: appState.imageURL(for: mv, type: "Primary", maxWidth: 480)
                                                    ?? appState.imageURL(for: mv, type: "Backdrop", maxWidth: 480),
                                                accent: appState.accentColor
                                            )
                                            .frame(width: 220)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(activeGroup.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if tab == "playlists", activeGroup.isOwner {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            isConfirmingDeletion = true
                        } label: {
                            Label("删除歌单", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("歌单操作")
                }
            }
        }
        .alert("删除歌单「\(activeGroup.name)」？", isPresented: $isConfirmingDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { delete() }
        } message: {
            Text("只删除歌单，里面的歌曲文件会保留在音乐库中。")
        }
        .sheet(item: $savingTrack) { OSMPlaylistPickerSheet(track: $0) }
        .onChange(of: appState.musicPlaylistsRevision) {
            // The sheet may just have taken a song out of this very playlist, or put one in.
            if tab == "playlists", savingTrack != nil { Task { await load() } }
        }
        .task {
            if tracks.isEmpty { await load() }
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        var rest = OSMMusicListRest(
            query: OSMMusicTrackQuery(
                parentId: libraryId,
                tab: artistKey != nil ? "artists" : tab,
                key: artistKey ?? group.key,
                albumKey: artistKey != nil ? group.key : nil
            ),
            nextStart: 0, total: 0
        )
        do {
            let resp = try await api.fetchMusicTracks(rest.query)
            detailGroup = resp.album ?? resp.playlist
            tracks = resp.items
            folders = resp.folders
            videos = resp.videos
            rest.received(resp.items.count, total: resp.totalRecordCount)
            self.rest = rest
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let api = appState.api, let rest, !rest.isEmpty, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let resp = try await api.fetchMusicTracks(rest.query, startIndex: rest.nextStart)
            // A song has been taken out meanwhile, so this page starts one too late. The next attempt is right.
            guard self.rest == rest else { return }
            let known = Set(tracks.map(\.id))
            tracks += resp.items.filter { !known.contains($0.id) }
            self.rest?.received(resp.items.count, total: resp.totalRecordCount)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ track: OSMMediaItem) {
        Task {
            do {
                try await appState.setMusicPlaylist(activeGroup, contains: track, false)
                tracks.removeAll { $0.id == track.id }
                rest?.removedLoadedItem()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func delete() {
        Task {
            do {
                try await appState.deleteMusicPlaylist(activeGroup)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Artist Detail View

struct MusicArtistDetailView: View {
    @Environment(OSMAppState.self) private var appState
    let libraryId: String
    let artistGroup: OSMMusicGroup

    @State private var artistDetail: OSMMusicGroup?
    @State private var albums: [OSMMusicGroup] = []
    @State private var videos: [OSMMediaItem] = []
    @State private var isLoading = true

    private var activeArtist: OSMMusicGroup { artistDetail ?? artistGroup }
    private let albumColumns = [GridItem(.adaptive(minimum: 145, maximum: 200), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    MusicArtistAvatar(
                        url: appState.musicArtworkURL(for: activeArtist, maxWidth: 280),
                        accent: appState.accentColor
                    )
                    .frame(width: 84, height: 84)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(activeArtist.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)
                        Text("\(albums.count) 张专辑" + (videos.isEmpty ? "" : " · \(videos.count) 个 MV"))
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)

                        HStack(spacing: 8) {
                            Button {
                                Task { await playAllArtistTracks(shuffle: false) }
                            } label: {
                                Label("播放全部", systemImage: "play.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(appState.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await playAllArtistTracks(shuffle: true) }
                            } label: {
                                Label("随机", systemImage: "shuffle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .osmGlassPill()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 18)

                if let overview = activeArtist.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(4)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .osmGlassCard(cornerRadius: 16)
                        .padding(.horizontal, 18)
                }

                if isLoading && albums.isEmpty {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    if !albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("专辑")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            LazyVGrid(columns: albumColumns, spacing: 16) {
                                ForEach(albums) { album in
                                    NavigationLink(value: MusicGroupNavTarget(libraryId: libraryId, tab: "albums", group: album, artistKey: artistGroup.key)) {
                                        MusicGroupCard(
                                            group: album,
                                            artworkURL: appState.musicArtworkURL(for: album, maxWidth: 400),
                                            accent: appState.accentColor
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }

                    if !videos.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("MV")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .padding(.horizontal, 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) {
                                    ForEach(videos) { mv in
                                        Button {
                                            appState.playMusicVideo(mv, in: videos)
                                        } label: {
                                            MusicVideoCard(
                                                video: mv,
                                                imageURL: appState.imageURL(for: mv, type: "Primary", maxWidth: 480)
                                                    ?? appState.imageURL(for: mv, type: "Backdrop", maxWidth: 480),
                                                accent: appState.accentColor
                                            )
                                            .frame(width: 220)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }
                }
            }
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(activeArtist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        defer { isLoading = false }
        if let resp = try? await api.fetchMusicGroups(parentId: libraryId, tab: "artists", key: artistGroup.key, limit: 120) {
            artistDetail = resp.artist
            albums = resp.items
            videos = resp.videos
        }
    }

    private func playAllArtistTracks(shuffle: Bool) async {
        guard let api = appState.api else { return }
        var rest = OSMMusicListRest(
            query: OSMMusicTrackQuery(parentId: libraryId, tab: "artists", key: artistGroup.key, audioOnly: true, tracksOnly: true),
            nextStart: 0, total: 0
        )
        do {
            let resp = try await api.fetchMusicTracks(rest.query)
            guard let track = shuffle ? resp.items.randomElement() : resp.items.first else { return }
            rest.received(resp.items.count, total: resp.totalRecordCount)
            appState.playMusic(track: track, in: resp.items, rest: rest, mode: shuffle ? .shuffle : .sequence)
        } catch {
            appState.actionNotice = "没有取到歌曲：\(error.localizedDescription)"
        }
    }
}

// MARK: - Reusable Music Cards & Rows

struct MusicGroupCard: View {
    let group: OSMMusicGroup
    let artworkURL: URL?
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            OSMArtworkImage(url: artworkURL, aspectRatio: 1.0, cornerRadius: 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(group.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(1)

                if let artist = group.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(1)
                }

                Text("\(group.audioCount) 首" + (group.videoCount > 0 ? " · \(group.videoCount) MV" : ""))
                    .font(.caption2)
                    .foregroundStyle(OSMTheme.textSecondary.opacity(0.85))
            }
        }
    }
}

private struct MusicArtistAvatar: View {
    let url: URL?
    let accent: Color

    var body: some View {
        OSMRemoteImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Circle().fill(OSMTheme.surfaceRaised)
                    Image(systemName: "music.mic")
                        .font(.title2)
                        .foregroundStyle(accent.opacity(0.75))
                }
            }
        }
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(OSMTheme.hairline, lineWidth: 0.6)
        }
    }
}

private struct MusicTrackRow: View {
    let track: OSMMediaItem
    let index: Int?
    let artworkURL: URL?
    let isPlayingCurrent: Bool
    let accent: Color
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                if let index {
                    Text("\(index)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isPlayingCurrent ? accent : OSMTheme.textSecondary)
                        .frame(width: 24, alignment: .trailing)
                } else {
                    OSMArtworkImage(url: artworkURL, aspectRatio: 1.0, cornerRadius: 8)
                        .frame(width: 44, height: 44)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.subheadline.weight(isPlayingCurrent ? .bold : .semibold))
                        .foregroundStyle(isPlayingCurrent ? accent : OSMTheme.textPrimary)
                        .lineLimit(1)

                    let subtitle = [
                        track.artists?.joined(separator: " / ") ?? track.albumArtist,
                        track.album
                    ].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isPlayingCurrent {
                    Image(systemName: "waveform")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                } else if track.durationSeconds > 0 {
                    Text(formatDuration(track.durationSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(OSMTheme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .osmGlassCard(cornerRadius: 14)
        }
        .buttonStyle(.plain)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct MusicVideoCard: View {
    let video: OSMMediaItem
    let imageURL: URL?
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                OSMArtworkImage(url: imageURL, aspectRatio: 16.0 / 9.0, cornerRadius: 12)
                if video.durationSeconds > 0 {
                    Text(formatDuration(video.durationSeconds))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5))
                        .padding(6)
                }
            }
            Text(video.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(OSMTheme.textPrimary)
                .lineLimit(1)
            if let artists = video.artists, !artists.isEmpty {
                Text(artists.joined(separator: " / "))
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
