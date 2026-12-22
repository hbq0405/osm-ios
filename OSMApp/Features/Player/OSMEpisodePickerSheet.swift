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
    @State private var seasonId = ""
    @State private var episodes: [OSMMediaItem] = []
    @State private var loadedSeasonId: String?
    @State private var errorMessage: String?
    @State private var retryCount = 0

    private struct LoadKey: Equatable {
        let seasonId: String
        let revision: Int
        let retry: Int
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(episodes) { episode in
                    Button {
                        dismiss()
                        if episode.id != current.id { onSelect(episode) }
                    } label: {
                        row(episode)
                    }
                    .disabled(!episode.isPlayable)
                    .listRowBackground(episode.id == current.id ? appState.accentColor.opacity(0.18) : Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: loadedSeasonId) { _, _ in
                    proxy.scrollTo(current.id, anchor: .center)
                }
            }
            .overlay {
                if let errorMessage, episodes.isEmpty {
                    ContentUnavailableView {
                        Label("无法读取选集", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { retryCount += 1 }
                    }
                } else if loadedSeasonId != seasonId || seasonId.isEmpty, episodes.isEmpty {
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
            seasonId = current.seasonId ?? current.parentId ?? ""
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
        if loadedSeasonId != seasonId { episodes = [] }
        errorMessage = nil
        do {
            let page = try await api.fetchEpisodes(seriesId: seriesId, seasonId: seasonId)
            guard !Task.isCancelled else { return }
            episodes = page.items
            loadedSeasonId = seasonId
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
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
