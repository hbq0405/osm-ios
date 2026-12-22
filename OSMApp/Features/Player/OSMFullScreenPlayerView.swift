import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct OSMFullScreenPlayerView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let launch: OSMPlaybackLaunch

    @State private var session = OSMPlayerSession()
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var openTask: Task<Void, Never>?
    @State private var showStatsHUD = false
    @State private var showTrackSheet = false
    @State private var isScrubbing = false
    @State private var scrubPosition: TimeInterval = 0
    @State private var isLongPressSpeedBoost = false
    @State private var preBoostRate: Float = 1.0
    @State private var isCompactWidth = true

    private let speedChoices: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private let subtitleScaleChoices: [(label: String, value: Double)] = [
        ("75%", 0.75),
        ("100%", 1.0),
        ("125%", 1.25),
        ("150%", 1.5)
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Active Hardware Video Render Surface (AetherEngine)
            if let aether = session.aetherBackend {
                OSMAetherVideoSurface(backend: aether)
                    .ignoresSafeArea()
            }

            // Subtitle Overlay Layer (embedded/external text, PGS bitmap, and live subtitle translation)
            OSMSubtitleOverlayView(
                cues: session.displayedSubtitleCues,
                currentTime: session.currentTime,
                offsetSeconds: session.subtitleOffsetSeconds,
                scale: session.subtitleScale,
                bottomPadding: controlsVisible ? 116 : 24,
                videoSize: session.videoPresentationSize
            )

            // Danmaku Overlay Layer
            OSMDanmakuOverlayView(
                comments: session.danmakuComments,
                currentTime: session.currentTime,
                isPaused: !session.status.isPlaying,
                config: session.danmakuConfig
            )
            .ignoresSafeArea()

            // Gesture Capture Layer
            OSMPlayerGestureOverlay(
                onSingleTap: {
                    if controlsVisible {
                        hideControlsTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            controlsVisible = false
                        }
                    } else {
                        revealControls()
                    }
                },
                onDoubleTap: {
                    session.togglePlayPause()
                    revealControls()
                },
                onLongPressChanged: { active in
                    if active {
                        guard session.status.isPlaying, !isScrubbing, !isLongPressSpeedBoost else { return }
                        preBoostRate = session.playbackRate
                        isLongPressSpeedBoost = true
                        session.setRate(2.0)
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        #endif
                    } else if isLongPressSpeedBoost {
                        isLongPressSpeedBoost = false
                        session.setRate(preBoostRate)
                    }
                }
            )
            .ignoresSafeArea()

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
                    Text("正在加载视频…")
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
                    Button("重试") {
                        startOpenPlayback()
                    }
                    .buttonStyle(.borderedProminent)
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
                    .padding(.top, isCompactWidth && controlsVisible ? 128 : 74)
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

            // Skip / Subtitle Translation Notice Toast
            if let toast = session.skipToastMessage ?? session.subtitleTranslationNotice {
                VStack {
                    HStack(spacing: 6) {
                        if session.skipToastMessage == nil && session.isSubtitleTranslationActive {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(appState.accentColor)
                        }
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .osmGlassPill(tint: appState.accentColor)
                    .padding(.top, isCompactWidth && controlsVisible ? 118 : 64)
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
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 560
        } action: { compact in
            isCompactWidth = compact
        }
        .sheet(isPresented: $showTrackSheet) {
            trackAndSubtitleSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .task {
            startOpenPlayback()
            scheduleAutoHide()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            openTask?.cancel()
            openTask = nil
            if isLongPressSpeedBoost {
                isLongPressSpeedBoost = false
                session.setRate(preBoostRate)
            }
            session.stopAndReportNonBlocking()
        }
    }

    private var controlsOverlay: some View {
        VStack {
            // Top Bar (adaptive: two clean rows in narrow portrait, single sleek row in landscape)
            Group {
                if isCompactWidth {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            closePlayerButton
                            Spacer(minLength: 8)
                            danmakuToggleButton
                            statsToggleButton
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(displayTitle)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            diagnosticsMetaRow
                        }
                        .padding(.horizontal, 2)
                    }
                } else {
                    HStack(spacing: 12) {
                        closePlayerButton

                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayTitle)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            diagnosticsMetaRow
                        }
                        .layoutPriority(1)

                        Spacer(minLength: 12)

                        danmakuToggleButton
                        statsToggleButton
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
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
                        Label(
                            session.isSubtitleTranslationActive ? "实时字幕" : "音轨 / 字幕",
                            systemImage: session.isSubtitleTranslationActive ? "sparkles" : "text.bubble"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(session.isSubtitleTranslationActive ? appState.accentColor : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .osmGlassPill(tint: session.isSubtitleTranslationActive ? appState.accentColor : nil)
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

    private var closePlayerButton: some View {
        Button {
            openTask?.cancel()
            openTask = nil
            session.stopAndReportNonBlocking()
            dismiss()
        } label: {
            Image(systemName: "chevron.down")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .osmGlassPill()
        }
    }

    private var diagnosticsMetaRow: some View {
        HStack(spacing: 6) {
            let mode = session.diagnostics.decodeMode
            let modeColor: Color = switch mode {
            case .hardware: appState.accentColor
            case .software: OSMTheme.amber
            case .unknown: .white.opacity(0.75)
            }
            Label(
                session.diagnostics.shortDecodeBadge,
                systemImage: mode == .hardware ? "cpu.fill" : "cpu"
            )
            .font(.caption2.weight(.bold))
            .foregroundStyle(modeColor)
            .fixedSize(horizontal: true, vertical: false)

            Text("· \(session.diagnostics.dynamicRange)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: true, vertical: false)

            if !session.diagnostics.videoDecoder.isEmpty {
                Text("· \(session.diagnostics.videoDecoder)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private var danmakuToggleButton: some View {
        Button {
            session.danmakuConfig.enabled.toggle()
        } label: {
            Image(systemName: session.danmakuConfig.enabled ? "captions.bubble.fill" : "captions.bubble")
                .font(.callout.weight(.semibold))
                .foregroundStyle(session.danmakuConfig.enabled ? appState.accentColor : .white.opacity(0.75))
                .frame(width: 38, height: 38)
                .osmGlassPill()
        }
    }

    private var statsToggleButton: some View {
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

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("硬解实时诊断")
                .font(.caption.weight(.bold))
                .foregroundStyle(appState.accentColor)
            Text("引擎：AetherEngine")
            Text("视频解码：\(session.diagnostics.displayVideoDecoder)")
            if !session.diagnostics.audioDecoder.isEmpty {
                Text("音频管线：\(session.diagnostics.audioDecoder)")
            }
            Text("动态范围：\(session.diagnostics.dynamicRange) \(session.diagnostics.sourceDynamicRange.isEmpty ? "" : "(源 \(session.diagnostics.sourceDynamicRange))")")
            if let container = session.activeSource?.container {
                Text("封装容器：\(container.uppercased())")
            }
            Text("弹幕数量：\(session.danmakuComments.count) 条")
            if session.isSubtitleTranslationActive {
                let statusSuffix = session.subtitleTranslationComplete ? "（已完成）" : "（窗口实时翻译中）"
                Text("实时字幕：\(session.subtitleTranslationLabel ?? "已开启") · \(session.subtitleTranslationCueCount) 条\(statusSuffix)")
            }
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
                    if session.isSubtitleTranslationAvailable, let plan = session.subtitleTranslationPlan {
                        Button {
                            session.enableSubtitleTranslation()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "sparkles")
                                            .font(.caption)
                                            .foregroundStyle(appState.accentColor)
                                        Text(plan.displayLabel)
                                    }
                                    Text(translationSubtitleCaption(for: plan))
                                        .font(.caption2)
                                        .foregroundStyle(appState.accentColor)
                                }
                                Spacer()
                                if session.isSubtitleTranslationActive {
                                    Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                                }
                            }
                        }
                    }

                    Button {
                        session.selectSubtitleTrack(id: nil)
                    } label: {
                        HStack {
                            Text("关闭字幕")
                            Spacer()
                            if !session.isSubtitleTranslationActive && session.activeSubtitleTrackId == nil {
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
                                if !session.isSubtitleTranslationActive && session.activeSubtitleTrackId == track.id {
                                    Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                                }
                            }
                        }
                    }
                }

                Section("字幕大小（当前 \(Int(round(session.subtitleScale * 100)))%）") {
                    HStack(spacing: 10) {
                        ForEach(subtitleScaleChoices, id: \.value) { choice in
                            let selected = abs(session.subtitleScale - choice.value) < 0.01
                            Button(choice.label) {
                                session.setSubtitleScale(choice.value)
                            }
                            .buttonStyle(.bordered)
                            .tint(selected ? appState.accentColor : nil)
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

    private func translationSubtitleCaption(for plan: OSMSubtitleTranslationPlan) -> String {
        let base: String
        if plan.isBitmap {
            base = "AI 识别图片字幕 · 实时翻译"
        } else if plan.isConvertMode {
            base = "服务端繁简转换"
        } else {
            base = "AI 实时翻译"
        }
        guard session.isSubtitleTranslationActive else { return base }
        if session.subtitleTranslationComplete {
            return "\(base) · 已完成（\(session.subtitleTranslationCueCount) 条）"
        }
        if session.subtitleTranslationCueCount > 0 {
            return "\(base) · 已加载 \(session.subtitleTranslationCueCount) 条"
        }
        return "\(base) · 准备中…"
    }

    private func colorForRegion(_ kind: OSMSkipSegmentKind) -> Color {
        switch kind {
        case .intro: return appState.accentColor
        case .commercial: return OSMTheme.amber
        case .credits, .preview: return OSMTheme.sky
        }
    }

    private func startOpenPlayback() {
        openTask?.cancel()
        openTask = Task {
            await openPlayback()
        }
    }

    private func openPlayback() async {
        guard let api = appState.api else { return }
        let sessionID = appState.sessionID
        session.onStopReported = { [appState] in
            if appState.sessionID == sessionID { appState.userStateDidChange() }
        }
        await session.open(
            item: launch.item,
            api: api,
            prefs: appState.preferencesStore,
            preferenceScope: appState.preferenceScope,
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

#if os(iOS)
/// UIKit-backed gesture overlay for deterministic single-tap (toggle controls),
/// double-tap (play/pause), and genuine long-press (>= 0.5s hold for 2.0x speed).
/// Unlike SwiftUI's `onLongPressGesture(pressing:)`, `.began` only fires after the finger
/// has actually been held down for `minimumPressDuration`, so light taps never trigger speed boost.
private struct OSMPlayerGestureOverlay: UIViewRepresentable {
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLongPressChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSingleTap: onSingleTap,
            onDoubleTap: onDoubleTap,
            onLongPressChanged: onLongPressChanged
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        longPress.allowableMovement = 20

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onLongPressChanged = onLongPressChanged
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSingleTap: () -> Void
        var onDoubleTap: () -> Void
        var onLongPressChanged: (Bool) -> Void

        init(
            onSingleTap: @escaping () -> Void,
            onDoubleTap: @escaping () -> Void,
            onLongPressChanged: @escaping (Bool) -> Void
        ) {
            self.onSingleTap = onSingleTap
            self.onDoubleTap = onDoubleTap
            self.onLongPressChanged = onLongPressChanged
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap() {
            onDoubleTap()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                onLongPressChanged(true)
            case .ended, .cancelled, .failed:
                onLongPressChanged(false)
            default:
                break
            }
        }
    }
}
#endif
