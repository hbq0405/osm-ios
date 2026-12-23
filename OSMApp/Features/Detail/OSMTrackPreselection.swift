import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// Audio track and subtitle to start with, chosen before playback. What is picked here is remembered as if it had been
/// picked in the player: the audio track for the season, the subtitle for the title.
struct OSMTrackPreselection: View {
    @Environment(OSMAppState.self) private var appState
    let item: OSMMediaItem
    let source: OSMMediaSource
    /// Only what was picked here.
    @Binding var tracks: OSMInitialTracks

    @State private var defaultAudio: Int?
    @State private var defaultSubtitle: OSMSubtitleSelection?
    @State private var isAudioLocked = false

    private struct LoadKey: Equatable {
        let sourceId: String
        let revision: Int
    }

    private var audio: Int? { tracks.audio ?? defaultAudio }
    private var subtitle: OSMSubtitleSelection? { tracks.subtitle ?? defaultSubtitle }
    private var translation: OSMSubtitleTranslationPlan? {
        source.subtitleTranslation.flatMap { $0.key.isEmpty ? nil : $0 }
    }

    var body: some View {
        HStack(spacing: 8) {
            if source.audioStreams.count > 1 {
                Menu {
                    Button(isAudioLocked ? "自动选择，解除本季锁定" : "自动选择") { pickAudio(nil) }
                    ForEach(source.audioStreams) { stream in
                        option(stream.formattedLabel, isOn: audio == stream.index) { pickAudio(stream.index) }
                    }
                } label: {
                    label("音轨", source.audioStreams.first { $0.index == audio }?.formattedLabel ?? "自动")
                }
            }
            if !source.subtitleStreams.isEmpty || translation != nil {
                Menu {
                    Button("自动选择") { pickSubtitle(nil) }
                    option("关闭字幕", isOn: subtitle == .off) { pickSubtitle(.off) }
                    if let translation {
                        option(translation.displayLabel, isOn: subtitle == .translation) { pickSubtitle(.translation) }
                    }
                    ForEach(source.subtitleStreams) { stream in
                        option(stream.formattedLabel, isOn: subtitle == .stream(index: stream.index)) {
                            pickSubtitle(.stream(index: stream.index))
                        }
                    }
                } label: {
                    label("字幕", subtitleLabel)
                }
            }
        }
        .padding(.horizontal, 18)
        // Again after playback, where other tracks may have been chosen.
        .task(id: LoadKey(sourceId: source.id, revision: appState.userStateRevision)) { await load() }
        .onChange(of: source.id) { _, _ in tracks = OSMInitialTracks() }
    }

    private var subtitleLabel: String {
        switch subtitle {
        case .off: "关闭"
        case .translation: translation?.displayLabel ?? "自动"
        case .stream(let index): source.subtitleStreams.first { $0.index == index }?.formattedLabel ?? "自动"
        case nil: "自动"
        }
    }

    private func label(_ title: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text("\(title) · \(value)").lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(OSMTheme.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func option(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isOn { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func load() async {
        let prefs = appState.preferencesStore, scope = appState.preferenceScope
        let audio = await prefs.resolveAudioStreamIndex(
            source: source, seriesId: item.seriesId, seasonNumber: item.parentIndexNumber, scope: scope
        ).streamIndex
        let choice = await prefs.subtitleChoice(titleId: item.seriesId ?? item.id, scope: scope)
        var isLocked = false
        if let seriesId = item.seriesId, let season = item.parentIndexNumber {
            isLocked = await prefs.lockedAudioOrdinal(seriesId: seriesId, seasonNumber: season, scope: scope) != nil
        }
        guard !Task.isCancelled else { return }
        defaultAudio = audio
        defaultSubtitle = source.initialSubtitle(choice: choice)
        isAudioLocked = isLocked
    }

    private func pickAudio(_ index: Int?) {
        tracks.audio = index
        let ordinal = source.audioStreams.firstIndex { $0.index == index }
        Task {
            let prefs = appState.preferencesStore, scope = appState.preferenceScope
            if let seriesId = item.seriesId, let season = item.parentIndexNumber {
                if let ordinal {
                    await prefs.lockAudioOrdinal(ordinal, seriesId: seriesId, seasonNumber: season, scope: scope)
                } else {
                    await prefs.clearAudioOrdinalLock(seriesId: seriesId, seasonNumber: season, scope: scope)
                }
            }
            await load()
        }
    }

    private func pickSubtitle(_ selection: OSMSubtitleSelection?) {
        tracks.subtitle = selection
        let choice: OSMSubtitleChoice? = switch selection {
        case nil: nil
        case .off: .off
        case .translation: .translation
        case .stream(let index):
            source.subtitleStreams.first { $0.index == index }.map { .track(language: $0.language, label: $0.formattedLabel) }
        }
        Task {
            await appState.preferencesStore.setSubtitleChoice(
                choice, titleId: item.seriesId ?? item.id, scope: appState.preferenceScope
            )
            await load()
        }
    }
}
