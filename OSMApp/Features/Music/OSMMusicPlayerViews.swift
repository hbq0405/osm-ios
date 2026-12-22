import OSMCore
import OSMDesignSystem
import SwiftUI

/// Compact floating Liquid Glass mini-player bar shown right above the bottom dock when music is active.
struct OSMMiniMusicBar: View {
    @Environment(OSMAppState.self) private var appState

    private var player: OSMMusicPlayerManager { appState.musicPlayer }

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 11) {
                Button {
                    appState.musicPlayerSheetPresented = true
                } label: {
                    HStack(spacing: 11) {
                        OSMArtworkImage(
                            url: appState.imageURL(for: track, type: "Primary", maxWidth: 160),
                            aspectRatio: 1.0,
                            cornerRadius: 10
                        )
                        .frame(width: 42, height: 42)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .lineLimit(1)
                            Text(subtitle(for: track))
                                .font(.caption)
                                .foregroundStyle(player.errorMessage != nil ? OSMTheme.crimson : OSMTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(.plain)

                if player.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(appState.accentColor)
                        .frame(width: 34, height: 34)
                } else {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.callout.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(width: 34, height: 34)
                            .background(appState.accentColor, in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    player.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        player.stop()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OSMTheme.textSecondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .osmGlassPill(tint: appState.accentColor)
            .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func subtitle(for track: OSMMediaItem) -> String {
        if let err = player.errorMessage, !err.isEmpty {
            return err
        }
        let artistText = track.artists?.joined(separator: " / ") ?? track.albumArtist ?? ""
        if !artistText.isEmpty, let album = track.album, !album.isEmpty {
            return "\(artistText) · \(album)"
        }
        return artistText.isEmpty ? (track.album ?? "音乐播放中") : artistText
    }
}

/// Full-screen Now Playing sheet with album artwork, synced LRC lyrics view, scrubber,
/// playback mode controls, and interactive queue drawer.
struct OSMMusicNowPlayingSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var isScrubbing = false
    @State private var scrubPosition: TimeInterval = 0

    private var player: OSMMusicPlayerManager { appState.musicPlayer }

    var body: some View {
        NavigationStack {
            ZStack {
                OSMAmbientBackdrop(accent: appState.accentColor, pureBlack: appState.pureBlackMode)

                if let track = player.currentTrack {
                    VStack(spacing: 20) {
                        if showLyrics {
                            lyricsSection
                        } else {
                            artworkSection(track: track)
                        }

                        // Track Title, Artist & Audio Specs
                        VStack(spacing: 6) {
                            Text(track.name)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(OSMTheme.textPrimary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)

                            Text(artistAndAlbumText(for: track))
                                .font(.subheadline)
                                .foregroundStyle(OSMTheme.textSecondary)
                                .lineLimit(1)

                            if !player.audioSpecText.isEmpty {
                                Text(player.audioSpecText)
                                    .font(.caption2.weight(.bold).monospaced())
                                    .foregroundStyle(appState.accentColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(appState.accentColor.opacity(0.14), in: Capsule())
                            }

                            if let err = player.errorMessage, !err.isEmpty {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(OSMTheme.crimson)
                            }
                        }
                        .padding(.horizontal, 24)

                        // Timeline Scrubber
                        VStack(spacing: 6) {
                            OSMSeekSlider(
                                value: Binding(
                                    get: { isScrubbing ? scrubPosition : player.currentTime },
                                    set: { scrubPosition = $0 }
                                ),
                                upperBound: max(1, player.duration),
                                tint: appState.accentColor,
                                onEditingChanged: { editing in
                                    isScrubbing = editing
                                    if !editing {
                                        player.seek(to: scrubPosition)
                                    }
                                }
                            )

                            HStack {
                                Text(formatTime(isScrubbing ? scrubPosition : player.currentTime))
                                Spacer()
                                Text(formatTime(player.duration))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(OSMTheme.textSecondary)
                        }
                        .padding(.horizontal, 24)

                        // Main Transport Controls
                        HStack(spacing: 28) {
                            Button {
                                player.cyclePlayMode()
                            } label: {
                                Image(systemName: player.playMode.icon)
                                    .font(.title3)
                                    .foregroundStyle(player.playMode == .sequence ? OSMTheme.textSecondary : appState.accentColor)
                                    .frame(width: 36, height: 36)
                            }

                            Button {
                                player.previousTrack()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.title2)
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .frame(width: 44, height: 44)
                            }

                            Button {
                                player.togglePlayPause()
                            } label: {
                                Group {
                                    if player.isLoading {
                                        ProgressView().tint(.black)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.title.weight(.bold))
                                            .foregroundStyle(.black)
                                    }
                                }
                                .frame(width: 66, height: 66)
                                .background(appState.accentColor, in: Circle())
                                .shadow(color: appState.accentColor.opacity(0.35), radius: 14, y: 6)
                            }

                            Button {
                                player.nextTrack()
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.title2)
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .frame(width: 44, height: 44)
                            }

                            Button {
                                showQueue = true
                            } label: {
                                Image(systemName: "list.bullet")
                                    .font(.title3)
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .frame(width: 36, height: 36)
                            }
                        }
                        .padding(.top, 2)

                        // Secondary Actions: Lyrics toggle & Play Mode Label
                        HStack(spacing: 14) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showLyrics.toggle()
                                }
                            } label: {
                                Label(showLyrics ? "封面" : "歌词", systemImage: showLyrics ? "photo" : "quote.bubble")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(showLyrics ? .black : OSMTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background {
                                        if showLyrics {
                                            Capsule().fill(appState.accentColor)
                                        } else {
                                            Capsule().fill(.ultraThinMaterial)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)

                            Text(player.playMode.label)
                                .font(.caption)
                                .foregroundStyle(OSMTheme.textSecondary)

                            Spacer()

                            Button(role: .destructive) {
                                player.stop()
                                dismiss()
                            } label: {
                                Label("停止", systemImage: "stop.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(OSMTheme.textSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .osmGlassPill()
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                    }
                    .padding(.top, 12)
                } else {
                    ContentUnavailableView("当前未在播放音乐", systemImage: "music.note")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.headline.weight(.bold))
                    }
                }
            }
            .sheet(isPresented: $showQueue) {
                queueSheet
                    .presentationDetents([.medium, .large])
                    .presentationBackground(.ultraThinMaterial)
            }
        }
    }

    private func artworkSection(track: OSMMediaItem) -> some View {
        OSMArtworkImage(
            url: appState.imageURL(for: track, type: "Primary", maxWidth: 800),
            aspectRatio: 1.0,
            cornerRadius: 24
        )
        .frame(maxWidth: 300, maxHeight: 300)
        .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
        .padding(.horizontal, 36)
        .frame(maxHeight: .infinity)
    }

    private var lyricsSection: some View {
        Group {
            if player.isLoadingLyrics {
                VStack(spacing: 10) {
                    ProgressView().tint(appState.accentColor)
                    Text("正在加载歌词…")
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.lyrics.lines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.quote")
                        .font(.largeTitle)
                        .foregroundStyle(OSMTheme.textSecondary.opacity(0.6))
                    Text("暂无 LRC 或内嵌歌词")
                        .font(.subheadline)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(player.lyrics.lines) { line in
                                let isActive = player.lyrics.synced && player.activeLyricIndex == line.id
                                Button {
                                    if let start = line.startTime {
                                        player.seek(to: start)
                                    }
                                } label: {
                                    Text(line.text.isEmpty ? "♪" : line.text)
                                        .font(isActive ? .title3.weight(.bold) : .body.weight(.medium))
                                        .foregroundStyle(isActive ? appState.accentColor : OSMTheme.textSecondary)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 32)
                    }
                    .onChange(of: player.activeLyricIndex) { _, newIndex in
                        guard let newIndex else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(newIndex, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, item in
                    let isCurrent = idx == player.currentIndex
                    Button {
                        player.selectQueueIndex(idx)
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(isCurrent ? appState.accentColor : OSMTheme.textSecondary)
                                .frame(width: 24, alignment: .trailing)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                    .foregroundStyle(isCurrent ? appState.accentColor : OSMTheme.textPrimary)
                                    .lineLimit(1)
                                if let artists = item.artists, !artists.isEmpty {
                                    Text(artists.joined(separator: " / "))
                                        .font(.caption)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            if isCurrent {
                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(appState.accentColor)
                            } else if item.durationSeconds > 0 {
                                Text(formatTime(item.durationSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(OSMTheme.textSecondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("播放队列（\(player.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQueue = false }
                }
            }
        }
    }

    private func artistAndAlbumText(for track: OSMMediaItem) -> String {
        let artists = track.artists?.joined(separator: " / ") ?? track.albumArtist ?? ""
        if !artists.isEmpty, let album = track.album, !album.isEmpty {
            return "\(artists) · \(album)"
        }
        return artists.isEmpty ? (track.album ?? "未知歌手") : artists
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
