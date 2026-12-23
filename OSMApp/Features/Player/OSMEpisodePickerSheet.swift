import OSMCore
import OSMDesignSystem
import SwiftUI

/// Episode list inside the player, opened at the episode being played.
struct OSMEpisodePickerSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let current: OSMMediaItem
    let onSelect: (OSMMediaItem) -> Void

    @State private var seasons: [OSMMediaItem] = []
    @State private var seasonId: String
    @State private var page = OSMEpisodePage()
    @State private var isLoadingMore = false
    /// Stays where it is when earlier episodes are added.
    @State private var firstEpisodeId: String?
    @State private var loadMoreFailed = false
    @State private var loadedSeasonId: String?
    @State private var errorMessage: String?
    @State private var retryCount = 0

    private struct LoadKey: Equatable {
        let seasonId: String
        let revision: Int
        let retry: Int
    }

    init(current: OSMMediaItem, onSelect: @escaping (OSMMediaItem) -> Void) {
        self.current = current
        self.onSelect = onSelect
        _seasonId = State(initialValue: current.seasonId ?? current.parentId ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if page.hasEarlier { moreRow(earlier: true) }
                    ForEach(page.items) { episode in
                        Button {
                            dismiss()
                            if episode.id != current.id { onSelect(episode) }
                        } label: {
                            row(episode)
                        }
                        .disabled(!episode.isPlayable)
                        .listRowBackground(episode.id == current.id ? appState.accentColor.opacity(0.18) : Color.clear)
                    }
                    if page.hasLater { moreRow(earlier: false) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: page.start) { _, _ in
                    // New rows above have pushed the ones on screen down.
                    if let firstEpisodeId { proxy.scrollTo(firstEpisodeId, anchor: .top) }
                    firstEpisodeId = nil
                }
                .onChange(of: loadedSeasonId) { _, _ in
                    proxy.scrollTo(current.id, anchor: .center)
                }
            }
            .overlay {
                if let errorMessage, page.items.isEmpty {
                    ContentUnavailableView {
                        Label("无法读取选集", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { retryCount += 1 }
                    }
                } else if loadedSeasonId != seasonId || seasonId.isEmpty, page.items.isEmpty {
                    ProgressView()
                }
            }
            .navigationTitle(current.seriesName ?? "选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if seasons.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Picker("季", selection: $seasonId) {
                            ForEach(seasons) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task {
            if let api = appState.api, let seriesId = current.seriesId {
                seasons = (try? await api.fetchSeasons(seriesId: seriesId)) ?? []
            }
        }
        // Also refreshes watched marks once the previous episode's final position has been saved.
        .task(id: LoadKey(seasonId: seasonId, revision: appState.userStateRevision, retry: retryCount)) {
            await loadEpisodes()
        }
    }

    private func loadEpisodes() async {
        guard !seasonId.isEmpty, let api = appState.api, let seriesId = current.seriesId else { return }
        let isLoaded = loadedSeasonId == seasonId
        if !isLoaded { page = OSMEpisodePage() }
        let known = page
        errorMessage = nil
        loadMoreFailed = false
        do {
            let latest = if isLoaded {
                try await api.refetchEpisodes(known, seriesId: seriesId, seasonId: seasonId)
            } else if seasonId == current.seasonId ?? current.parentId {
                try await api.fetchOpeningEpisodes(seriesId: seriesId, seasonId: seasonId, anchorId: current.id)
            } else {
                try await api.fetchEpisodePage(seriesId: seriesId, seasonId: seasonId)
            }
            // More may have been added to the list meanwhile. That is as recent.
            guard !Task.isCancelled, page.start == known.start, page.end == known.end else { return }
            page = latest
            loadedSeasonId = seasonId
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Loads the neighbouring episodes as soon as it scrolls into view.
    private func moreRow(earlier: Bool) -> some View {
        Group {
            if loadMoreFailed {
                Button("加载失败，点按重试") {
                    loadMoreFailed = false
                    Task { await loadMore(earlier: earlier) }
                }
                .foregroundStyle(appState.accentColor)
            } else {
                ProgressView()
                    .id(page.start)
                    .onAppear { Task { await loadMore(earlier: earlier) } }
            }
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
    }

    private func loadMore(earlier: Bool) async {
        guard !isLoadingMore, let api = appState.api, let seriesId = current.seriesId, loadedSeasonId == seasonId else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let season = seasonId
        firstEpisodeId = earlier ? page.items.first?.id : nil
        let start = earlier ? max(0, page.start - OSMEpisodePage.size) : page.end
        do {
            let more = try await api.fetchEpisodePage(
                seriesId: seriesId, seasonId: season, startIndex: start,
                limit: earlier ? page.start - start : OSMEpisodePage.size
            )
            guard loadedSeasonId == season, seasonId == season else { return }
            page.add(more)
        } catch {
            loadMoreFailed = seasonId == season
        }
    }

    private func row(_ episode: OSMMediaItem) -> some View {
        HStack(spacing: 12) {
            OSMArtworkImage(
                url: appState.imageURL(for: episode, type: "Primary", maxWidth: 320),
                aspectRatio: 16.0 / 9.0,
                cornerRadius: 8
            )
            .frame(width: 104)
            .overlay(alignment: .bottomLeading) {
                if episode.playbackProgressFraction > 0.02 {
                    Capsule()
                        .fill(appState.accentColor)
                        .frame(width: 96 * episode.playbackProgressFraction, height: 3)
                        .padding(4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let number = episode.indexNumber {
                        Text("第 \(number) 集")
                    }
                    if episode.userData?.played == true {
                        Image(systemName: "checkmark.circle.fill").accessibilityLabel("已看")
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(appState.accentColor)
                Text(episode.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if episode.id == current.id {
                Image(systemName: "waveform")
                    .foregroundStyle(appState.accentColor)
                    .accessibilityLabel("正在播放")
            } else if !episode.isPlayable {
                Image(systemName: "clock").foregroundStyle(OSMTheme.textSecondary)
            }
        }
        .contentShape(Rectangle())
    }
}
