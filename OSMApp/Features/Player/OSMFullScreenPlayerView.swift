import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

struct OSMFullScreenPlayerView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let launch: OSMPlaybackLaunch

    @State private var session = DualEnginePlayerSession()
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var showStatsHUD = false
    @State private var showTrackSheet = false
    @State private var isScrubbing = false
    @State private var scrubPosition: TimeInterval = 0
    @State private var isLongPressSpeedBoost = false
    @State private var preBoostRate: Float = 1.0

    private let speedChoices: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Active Hardware Video Render Surface
            Group {
                if session.activeEngine == .mpv {
                    OSMMPVVideoSurface(backend: session.mpvBackend)
                } else if let aether = session.aetherBackend {
                    OSMAetherVideoSurface(backend: aether)
                } else {
                    OSMMPVVideoSurface(backend: session.mpvBackend)
                }
            }
            .ignoresSafeArea()

            // Aether Text / PGS Subtitle Overlay Layer (MPV renders libass natively on GPU)
            if session.activeEngine != .mpv {
                OSMSubtitleOverlayView(
                    cues: session.subtitleCues,
                    currentTime: session.currentTime,
                    offsetSeconds: session.subtitleOffsetSeconds,
                    scale: session.subtitleScale,
                    bottomPadding: controlsVisible ? 116 : 28
                )
            }

            // Danmaku Overlay Layer
            OSMDanmakuOverlayView(
                comments: session.danmakuComments,
                currentTime: session.currentTime,
                isPaused: !session.status.isPlaying,
                config: session.danmakuConfig
            )
            .ignoresSafeArea()

            // Gesture Capture Layer
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    session.togglePlayPause()
                    revealControls()
                }
                .onTapGesture(count: 1) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        controlsVisible.toggle()
                    }
                    if controlsVisible { scheduleAutoHide() }
                }
                .onLongPressGesture(minimumDuration: 0.45, pressing: { pressing in
                    if pressing {
                        preBoostRate = session.playbackRate
                        isLongPressSpeedBoost = true
                        session.setRate(2.0)
                    } else if isLongPressSpeedBoost {
                        isLongPressSpeedBoost = false
                        session.setRate(preBoostRate)
                    }
                }, perform: {})

            // Long-press 2x speed indicator
            if isLongPressSpeedBoost {
                VStack {
                    Label("2.0× 倍速播放中", systemImage: "forward.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(appState.accentColor, in: Capsule())
                        .padding(.top, 54)
                    Spacer()
                }
            }

            // Center Loading / Error States
            if session.status.isBusy {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(appState.accentColor)
                    Text("正在以 \(session.activeEngine.shortName) 硬解内核加载…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .padding(20)
                .osmGlassCard(cornerRadius: 18)
            } else if case .failed(let message) = session.status {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(OSMTheme.amber)
                    Text("播放失败")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("重试") {
                            Task { await openPlayback() }
                        }
                        .buttonStyle(.borderedProminent)
                        Button(session.activeEngine == .aether ? "切 MPV 内核重试" : "切 Aether 内核重试") {
                            let alt: OSMPlaybackEngineChoice = session.activeEngine == .aether ? .mpv : .aether
                            Task { await session.switchEngine(to: alt) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(22)
                .frame(maxWidth: 340)
                .osmGlassCard(cornerRadius: 20)
            }

            // Stats Overlay (Hardware Decode Verification HUD)
            if showStatsHUD {
                VStack {
                    HStack {
                        statsCard
                        Spacer()
                    }
                    .padding(.top, 74)
                    .padding(.horizontal, 20)
                    Spacer()
                }
            }

            // Skip Intro / Commercial / Credits Floating CTA Pill
            if let skipRegion = session.activeSkipRegion {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            Task { await session.skipActiveSegment() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "forward.end.fill")
                                Text(skipRegion.actionLabel)
                                    .fontWeight(.bold)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(appState.accentColor, in: Capsule())
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        }
                        .padding(.trailing, 24)
                        .padding(.bottom, controlsVisible ? 124 : 38)
                    }
                }
            }

            // Skip Toast Notice
            if let toast = session.skipToastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .osmGlassPill(tint: appState.accentColor)
                        .padding(.top, 64)
                    Spacer()
                }
            }

            // Full-Screen Controls Overlay
            if controlsVisible {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(controlsVisible ? .automatic : .hidden)
        .sheet(isPresented: $showTrackSheet) {
            trackAndSubtitleSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .task {
            await openPlayback()
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            Task { await session.stopAndReport() }
        }
    }

    private var controlsOverlay: some View {
        VStack {
            // Top Bar
            HStack(spacing: 12) {
                Button {
                    Task {
                        await session.stopAndReport()
                        dismiss()
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .osmGlassPill()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Label(
                            session.diagnostics.isHardwareAccelerated ? "硬解" : "软解",
                            systemImage: session.diagnostics.isHardwareAccelerated ? "cpu.fill" : "cpu"
                        )
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(session.diagnostics.isHardwareAccelerated ? appState.accentColor : OSMTheme.amber)
                        Text("· \(session.diagnostics.dynamicRange)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                        if !session.diagnostics.videoDecoder.isEmpty {
                            Text("· \(session.diagnostics.videoDecoder)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                // Dual-Engine Hot Switch Menu
                Menu {
                    ForEach([OSMPlaybackEngineChoice.aether, OSMPlaybackEngineChoice.mpv]) { choice in
                        Button {
                            Task { await session.switchEngine(to: choice) }
                        } label: {
                            HStack {
                                Text(choice.displayName)
                                if session.activeEngine == choice {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(session.activeEngine.shortName, systemImage: "bolt.horizontal.circle")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .osmGlassPill(tint: appState.accentColor)
                }

                Button {
                    session.danmakuConfig.enabled.toggle()
                } label: {
                    Image(systemName: session.danmakuConfig.enabled ? "captions.bubble.fill" : "captions.bubble")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(session.danmakuConfig.enabled ? appState.accentColor : .white.opacity(0.75))
                        .frame(width: 38, height: 38)
                        .osmGlassPill()
                }

                Button {
                    withAnimation { showStatsHUD.toggle() }
                } label: {
                    Image(systemName: "waveform.path.ecg")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(showStatsHUD ? appState.accentColor : .white.opacity(0.75))
                        .frame(width: 38, height: 38)
                        .osmGlassPill()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background(
                LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )

            Spacer()

            // Bottom Transport & Scrubber Bar
            VStack(spacing: 12) {
                // Timeline Scrubber with Chapter Skip Regions
                HStack(spacing: 10) {
                    Text(formatTime(isScrubbing ? scrubPosition : session.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(minWidth: 48, alignment: .trailing)

                    ZStack(alignment: .leading) {
                        // Colored chapter skip zones behind slider
                        if session.duration > 0 {
                            GeometryReader { geo in
                                ForEach(Array(session.chapterLayout.allRegions.enumerated()), id: \.offset) { _, region in
                                    let left = geo.size.width * CGFloat(region.start / session.duration)
                                    let width = max(3, geo.size.width * CGFloat((region.end - region.start) / session.duration))
                                    Capsule()
                                        .fill(colorForRegion(region.kind).opacity(0.75))
                                        .frame(width: width, height: 5)
                                        .offset(x: left)
                                }
                            }
                            .frame(height: 5)
                            .allowsHitTesting(false)
                        }

                        Slider(
                            value: Binding(
                                get: { isScrubbing ? scrubPosition : session.currentTime },
                                set: { scrubPosition = $0 }
                            ),
                            in: 0...max(1, session.duration),
                            onEditingChanged: { editing in
                                isScrubbing = editing
                                if editing {
                                    hideControlsTask?.cancel()
                                } else {
                                    Task {
                                        await session.seek(to: scrubPosition)
                                        scheduleAutoHide()
                                    }
                                }
                            }
                        )
                        .tint(appState.accentColor)
                    }

                    Text(formatTime(session.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(minWidth: 48, alignment: .leading)
                }

                // Transport Actions
                HStack(spacing: 20) {
                    Button {
                        Task { await session.seekRelative(-15) }
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    Button {
                        session.togglePlayPause()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: session.status.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(width: 48, height: 48)
                            .background(appState.accentColor, in: Circle())
                    }

                    Button {
                        Task { await session.seekRelative(15) }
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                    Spacer()

                    // Speed Picker
                    Menu {
                        ForEach(speedChoices, id: \.self) { rate in
                            Button {
                                session.setRate(rate)
                            } label: {
                                HStack {
                                    Text(String(format: "%.2gx", rate))
                                    if abs(session.playbackRate - rate) < 0.01 { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        Text(String(format: "%.2gx", session.playbackRate))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .osmGlassPill()
                    }

                    // Audio & Subtitle Sheet Trigger
                    Button {
                        showTrackSheet = true
                    } label: {
                        Label("音轨 / 字幕", systemImage: "text.bubble")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .osmGlassPill()
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 22)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("硬解实时诊断")
                .font(.caption.weight(.bold))
                .foregroundStyle(appState.accentColor)
            Text("内核：\(session.diagnostics.engine.displayName)")
            Text("视频解码：\(session.diagnostics.videoDecoder)")
            if !session.diagnostics.audioDecoder.isEmpty {
                Text("音频管线：\(session.diagnostics.audioDecoder)")
            }
            Text("动态范围：\(session.diagnostics.dynamicRange) \(session.diagnostics.sourceDynamicRange.isEmpty ? "" : "(源 \(session.diagnostics.sourceDynamicRange))")")
            if let container = session.activeSource?.container {
                Text("封装容器：\(container.uppercased())")
            }
            Text("弹幕数量：\(session.danmakuComments.count) 条")
        }
        .font(.caption2.monospaced())
        .foregroundStyle(.white.opacity(0.92))
        .padding(12)
        .osmGlassCard(cornerRadius: 14)
    }

    private var trackAndSubtitleSheet: some View {
        NavigationStack {
            List {
                Section("音频轨道（切季自动记忆序号）") {
                    if session.audioTracks.isEmpty {
                        Text("正在识别音轨…").foregroundStyle(OSMTheme.textSecondary)
                    }
                    ForEach(session.audioTracks) { track in
                        Button {
                            session.selectAudioTrack(id: track.id)
                        } label: {
                            HStack {
                                Text(track.title)
                                Spacer()
                                if session.activeAudioTrackId == track.id {
                                    Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                                }
                            }
                        }
                    }
                }

                Section("字幕轨道") {
                    Button {
                        session.selectSubtitleTrack(id: nil)
                    } label: {
                        HStack {
                            Text("关闭字幕")
                            Spacer()
                            if session.activeSubtitleTrackId == nil {
                                Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                            }
                        }
                    }

                    ForEach(session.subtitleTracks) { track in
                        Button {
                            session.selectSubtitleTrack(id: track.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                    if track.isExternal {
                                        Text("外挂字幕").font(.caption2).foregroundStyle(appState.accentColor)
                                    }
                                }
                                Spacer()
                                if session.activeSubtitleTrackId == track.id {
                                    Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                                }
                            }
                        }
                    }
                }

                Section("字幕时间偏移（当前 \(String(format: "%+.1f", session.subtitleOffsetSeconds)) 秒）") {
                    HStack(spacing: 12) {
                        Button("-0.5s") { session.adjustSubtitleOffset(deltaSeconds: -0.5) }
                        Button("-0.1s") { session.adjustSubtitleOffset(deltaSeconds: -0.1) }
                        Button("归零") { session.adjustSubtitleOffset(deltaSeconds: -session.subtitleOffsetSeconds) }
                        Button("+0.1s") { session.adjustSubtitleOffset(deltaSeconds: 0.1) }
                        Button("+0.5s") { session.adjustSubtitleOffset(deltaSeconds: 0.5) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .navigationTitle("音轨与字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showTrackSheet = false }
                }
            }
        }
    }

    private var displayTitle: String {
        if let series = launch.item.seriesName, let code = launch.item.episodeCodeLabel {
            return "\(series) · \(code) \(launch.item.name)"
        }
        return launch.item.name
    }

    private func colorForRegion(_ kind: OSMSkipSegmentKind) -> Color {
        switch kind {
        case .intro: return appState.accentColor
        case .commercial: return OSMTheme.amber
        case .credits, .preview: return OSMTheme.sky
        }
    }

    private func openPlayback() async {
        guard let api = appState.api else { return }
        await session.open(
            item: launch.item,
            api: api,
            prefs: appState.preferencesStore,
            preferredSourceId: launch.preferredSourceId,
            startFromBeginning: launch.startFromBeginning
        )
    }

    private func revealControls() {
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = true }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            if !Task.isCancelled && !isScrubbing && session.status.isPlaying {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        controlsVisible = false
                    }
                }
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
