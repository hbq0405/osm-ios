import AVKit
import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI
import UIKit

struct OSMFullScreenPlayerView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase

    let playback: OSMVideoPlayback

    @State private var scrub: OSMPlayerScrub
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isLocked = false
    @State private var showStatsHUD = false
    @State private var titleItem: OSMMediaItem?
    @State private var showTrackSheet = false
    @State private var showEpisodeSheet = false
    @State private var showDanmakuSheet = false
    @State private var showDiscMenu = false
    @AppStorage("osm.ios.player.showsInfoLine") private var showsInfoLine = false
    /// Tells why no danmaku appear, for a moment after they have been switched on.
    @State private var explainsDanmaku = false
    @State private var isLongPressSpeedBoost = false
    @State private var seekFeedback: SeekFeedback?
    @State private var levelFeedback: LevelFeedback?
    @State private var isCompactWidth = true
    @State private var bottomInset: CGFloat = 0
    @State private var screenSize: CGSize = .zero

    private struct SeekFeedback: Equatable {
        let forward: Bool
        let taps: Int
    }

    private struct LevelFeedback: Equatable {
        let level: OSMPlayerGestureEvent.Level
        let value: Double
    }

    private static let seekStep: TimeInterval = 10
    private let speedChoices: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private let subtitleScaleChoices: [(label: String, value: Double)] = [
        ("75%", 0.75),
        ("100%", 1.0),
        ("125%", 1.25),
        ("150%", 1.5)
    ]

    init(playback: OSMVideoPlayback) {
        self.playback = playback
        _scrub = State(initialValue: OSMPlayerScrub(session: playback.session))
    }

    private var session: OSMPlayerSession { playback.session }
    private var zoom: OSMVideoZoom { playback.zoom }
    private var item: OSMMediaItem { session.item ?? playback.launch.item }
    /// The version to search for black bars, if the screen, turned sideways, is wider than the video. Otherwise the picture
    /// is as wide as the screen anyway.
    private var blackBarSearch: String? {
        let video = session.videoPresentationSize
        let isWider = max(screenSize.width, screenSize.height) * video.height > min(screenSize.width, screenSize.height) * video.width * 1.02
        return isWider ? session.activeSource?.id : nil
    }
    private var showsControls: Bool { controlsVisible && !isLocked }
    /// The progress bar also shows while dragging across the picture with the controls hidden.
    private var showsBottomBar: Bool { showsControls || scrub.isActive }
    private var showsTransport: Bool {
        if case .failed = session.status { return false }
        return showsControls && !scrub.isActive && session.status != .ended
    }
    /// Height of the progress bar and the buttons around it, above the safe area.
    private var bottomBarHeight: CGFloat { isCompactWidth ? 173 : 109 }
    /// Distance of text subtitles from the bottom of the screen. While dragging in a wide window they take the place of the
    /// hidden buttons below the progress bar, because the preview is above it.
    private var subtitleBottom: CGFloat { max(24, coveredBottom) }
    private var coveredBottom: CGFloat {
        guard showsBottomBar, isCompactWidth || !scrub.isActive else { return 0 }
        return bottomBarHeight + bottomInset
    }
    /// Distance of the skip button or the up-next card from the safe area, clear of text subtitles.
    private func promptBottom(height: CGFloat) -> CGFloat {
        let preferred = showsBottomBar ? bottomBarHeight : 38
        guard session.activeSubtitleTrackId != nil || session.isSubtitleTranslationActive else { return preferred }
        let strip = OSMSubtitleStrip(
            container: screenSize,
            picture: OSMVideoZoomGeometry(container: screenSize, video: session.videoPresentationSize).fitted,
            bottomPadding: subtitleBottom,
            scale: session.subtitleScale
        )
        return strip.clearance(height: height, preferred: preferred + bottomInset) - bottomInset
    }

    // The playback clock ticks about ten times a second: only leaf views may read `session.currentTime`.
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Active Hardware Video Render Surface (AetherEngine)
            if let aether = session.aetherBackend {
                OSMAetherVideoSurface(
                    backend: aether, zoom: zoom,
                    videoSize: session.videoPresentationSize, pictureHeight: session.pictureHeight
                )
                .ignoresSafeArea()
                .task(id: blackBarSearch) {
                    if blackBarSearch != nil { await session.findBlackBars() }
                }
            }

            // Subtitle Overlay Layer (embedded/external text, PGS bitmap, and live subtitle translation)
            OSMPlayerSubtitleLayer(
                session: session, zoom: zoom, bottomPadding: subtitleBottom, coveredBottom: coveredBottom
            )

            // Danmaku Overlay Layer
            OSMPlayerDanmakuLayer(session: session, isSpeedBoosted: isLongPressSpeedBoost)
                .ignoresSafeArea()

            // Gesture Capture Layer
            OSMPlayerGestureOverlay(zoom: zoom, isLocked: isLocked, onEvent: handleGesture)
                .ignoresSafeArea()

            gestureFeedback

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

            // Stats Overlay (Hardware Decode Verification HUD)
            if showStatsHUD {
                VStack {
                    HStack {
                        statsCard
                        Spacer()
                    }
                    .padding(.top, isCompactWidth && showsControls ? 112 : 74)
                    .padding(.horizontal, 20)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Skip / Subtitle Translation Notice Toast
            if let toast = session.toastMessage ?? session.subtitleTranslationNotice
                ?? (explainsDanmaku ? session.danmaku.absence?.message : nil) {
                VStack {
                    HStack(spacing: 6) {
                        if session.toastMessage == nil && session.isSubtitleTranslationActive {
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
                    .padding(.top, isCompactWidth && showsControls ? 118 : 64)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Full-screen controls. Hidden instead of removed, so that an open menu survives the auto-hide.
            controlsOverlay
            airPlayNotice
            centerStage
            skipOrUpNext

            if isLocked, controlsVisible {
                unlockButton
            }
        }
        // Exactly as large as the screen, however wide the controls are. Otherwise the wide layout would keep itself alive
        // after turning back to portrait, with the close button off screen.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 560
        } action: { compact in
            isCompactWidth = compact
        }
        .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.bottom) { bottomInset = $0 }
        .onGeometryChange(for: CGSize.self) { proxy in
            let insets = proxy.safeAreaInsets
            return CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            )
        } action: { screenSize = $0 }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            session.restoreAfterBackground()
            // Opened by leaving the app; the page shows the picture again.
            playback.pictureInPicture?.stop()
        }
        .sheet(isPresented: $showTrackSheet) {
            trackAndSubtitleSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showEpisodeSheet) {
            OSMEpisodePickerSheet(current: item, onSelect: session.play)
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showDanmakuSheet) {
            OSMDanmakuSettingsSheet(danmaku: session.danmaku)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showDiscMenu) {
            OSMDiscMenuSheet(session: session)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .task(id: explainsDanmaku) {
            guard explainsDanmaku else { return }
            try? await Task.sleep(for: .seconds(6))
            explainsDanmaku = false
        }
        .task {
            playback.startIfNeeded()
            scheduleAutoHide()
        }
        .onChange(of: session.status) { _, status in
            switch status {
            case .playing: scheduleAutoHide()
            case .ended, .failed:
                isLocked = false
                revealControls()
            default: break
            }
        }
        .task(id: titleItemId) { await loadTitleItem() }
        .onChange(of: session.item?.id) { _, _ in
            // A drag or a held finger belongs to the episode it started in.
            scrub.cancel()
            isLongPressSpeedBoost = false
        }
        .onChange(of: scrub.isActive) { _, active in
            if active { hideControlsTask?.cancel() } else { scheduleAutoHide() }
        }
        .onDisappear {
            hideControlsTask?.cancel()
            playback.pageDidClose()
            OSMOrientation.endForcedLandscape()
        }
    }

    // MARK: - Gestures

    private func handleGesture(_ event: OSMPlayerGestureEvent) {
        switch event {
        case .singleTap:
            if controlsVisible {
                hideControlsTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
            } else {
                revealControls()
            }
        case .togglePlayback:
            session.togglePlayPause()
            revealControls()
        case .seek(let forward, let taps):
            Task { await session.seekRelative(forward ? Self.seekStep : -Self.seekStep) }
            withAnimation(.easeOut(duration: 0.12)) { seekFeedback = SeekFeedback(forward: forward, taps: taps) }
        case .speedBoost(let active):
            if active {
                guard session.status.isPlaying, !scrub.isActive else { return }
                isLongPressSpeedBoost = true
                session.setSpeedBoost(true)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if isLongPressSpeedBoost {
                isLongPressSpeedBoost = false
                session.setSpeedBoost(false)
            }
        case .scrub(let phase, let offset):
            switch phase {
            case .began:
                guard session.status == .playing || session.status == .paused || session.status == .buffering else { return }
                scrub.begin()
            case .moved: scrub.move(byScreenFraction: offset)
            case .ended:
                scrub.move(byScreenFraction: offset)
                scrub.commit()
            case .cancelled: scrub.cancel()
            }
        case .level(let level, let value):
            levelFeedback = LevelFeedback(level: level, value: value)
        case .levelEnded:
            withAnimation(.easeOut(duration: 0.3)) { levelFeedback = nil }
        }
    }

    @ViewBuilder
    private var gestureFeedback: some View {
        if let seekFeedback {
            HStack {
                if seekFeedback.forward { Spacer() }
                VStack(spacing: 6) {
                    Image(systemName: seekFeedback.forward ? "forward.fill" : "backward.fill").font(.title2)
                    Text("\(seekFeedback.taps * Int(Self.seekStep)) 秒").font(.headline.monospacedDigit())
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 6)
                .frame(width: 110)
                .padding(.horizontal, isCompactWidth ? 8 : 60)
                if !seekFeedback.forward { Spacer() }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .task(id: seekFeedback) {
                try? await Task.sleep(for: .seconds(OSMPlayerTapInterpreter.streakInterval))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { self.seekFeedback = nil }
            }
        }
        if let levelFeedback {
            VStack {
                HStack(spacing: 10) {
                    Image(systemName: levelFeedback.level == .brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                    ProgressView(value: levelFeedback.value)
                        .tint(.white)
                        .frame(width: 130)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.top, 64)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: - Controls

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            // Top Bar (adaptive: the title gets its own row in narrow portrait)
            Group {
                if isCompactWidth {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            closePlayerButton
                            Spacer(minLength: 8)
                            outputButtons
                            topActions
                        }
                        HStack(spacing: 10) {
                            titleText.padding(.horizontal, 2)
                            Spacer(minLength: 8)
                            // No room for it in the row above. It is taller than the title, which must not move for it.
                            if zoom.isZoomed { OSMPlayerZoomResetButton(zoom: zoom).frame(height: 22, alignment: .top) }
                        }
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 12) {
                            closePlayerButton
                            titleText.layoutPriority(1)
                            Spacer(minLength: 12)
                            outputButtons
                            topActions
                        }
                        if showsInfoLine { OSMPlayerInfoLine(backend: session.aetherBackend) }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(
                LinearGradient(colors: [.black.opacity(0.78), .clear], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: [.top, .horizontal])
            )
            .osmPlayerControl(visible: showsControls && !scrub.isActive)

            Spacer(minLength: 0)

            VStack(spacing: 12) {
                if isCompactWidth { transportButtons }
                if showsBottomBar, session.status != .ended {
                    OSMPlayerTimeline(session: session, scrub: scrub)
                        .frame(height: 31)
                } else {
                    Color.clear.frame(height: 31)
                }
                bottomActions
                    .osmPlayerControl(visible: !scrub.isActive)
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 14)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: [.bottom, .horizontal])
            )
            .osmPlayerControl(visible: showsBottomBar)
        }
        .animation(.easeInOut(duration: 0.2), value: scrub.isActive)
    }

    @ViewBuilder
    private var titleText: some View {
        if let titleItem, titleItem.id == titleItemId, titleItem.useLogoAsTitle == true,
           let logo = appState.imageURL(for: titleItem, type: "Logo", maxWidth: 480) {
            VStack(alignment: .leading, spacing: 3) {
                OSMTitleLogo(titleItem.name, url: logo, font: .headline.weight(.bold), height: 30, alignment: .leading)
                    .frame(maxWidth: 180)
                if item.id != titleItem.id {
                    Text(episodeTitle(item))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        } else {
            Text(displayTitle)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }

    /// The film, or the series of an episode: what the title logo belongs to.
    private var titleItemId: String { item.type == "Episode" ? item.seriesId ?? item.id : item.id }

    /// Only item details tell whether the logo is to be used.
    private func loadTitleItem() async {
        let id = titleItemId
        guard titleItem?.id != id else { return }
        if item.id == id, item.useLogoAsTitle != nil {
            titleItem = item
        } else {
            let loaded = try? await appState.api?.fetchItemDetail(itemId: id)
            if !Task.isCancelled { titleItem = loaded }
        }
    }

    private var closePlayerButton: some View {
        Button {
            appState.closeVideo(playback)
        } label: {
            barIcon("chevron.down")
        }
        .accessibilityLabel("关闭播放器")
    }

    /// Where the picture goes.
    private var outputButtons: some View {
        HStack(spacing: 10) {
            OSMAirPlayButton(accent: appState.accentColor)
                .frame(width: 40, height: 40)
                .osmGlassPill()
                .accessibilityLabel("投屏")
            if let pictureInPicture = playback.pictureInPicture {
                Button {
                    pictureInPicture.start()
                } label: {
                    barIcon("pip.enter", color: .white.opacity(pictureInPicture.isPossible ? 1 : 0.35))
                }
                .disabled(!pictureInPicture.isPossible)
                .accessibilityLabel("画中画")
            }
        }
    }

    private var topActions: some View {
        HStack(spacing: 10) {
            if zoom.isZoomed, !isCompactWidth { OSMPlayerZoomResetButton(zoom: zoom) }
            danmakuToggleButton
            Button {
                isLocked = true
                revealControls()
            } label: {
                barIcon("lock.open")
            }
            .accessibilityLabel("锁定屏幕操作")
            moreMenu
        }
    }

    private var danmakuToggleButton: some View {
        Button {
            session.danmaku.setEnabled(!session.danmaku.isEnabled)
            explainsDanmaku = session.danmaku.isEnabled
        } label: {
            barIcon(
                session.danmaku.isEnabled ? "captions.bubble.fill" : "captions.bubble",
                color: session.danmaku.isEnabled ? appState.accentColor : .white
            )
        }
        .accessibilityLabel(session.danmaku.isEnabled ? "关闭弹幕" : "打开弹幕")
    }

    private var moreMenu: some View {
        Menu {
            if session.disc != nil {
                Button {
                    showDiscMenu = true
                } label: {
                    Label("原盘菜单", systemImage: "opticaldisc")
                }
            }
            if session.sources.count > 1 {
                Picker(selection: Binding(
                    get: { session.activeSource?.id ?? "" },
                    set: { session.switchSource(to: $0) }
                )) {
                    ForEach(session.sources) { source in
                        Text(source.name ?? source.id).tag(source.id)
                    }
                } label: {
                    Label("版本", systemImage: "square.stack")
                }
                .pickerStyle(.menu)
            }
            Toggle(isOn: Binding(get: { zoom.isFilling }, set: { zoom.setFilling($0) })) {
                Label("画面填满屏幕", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            if session.pictureHeight < 1 {
                Toggle(isOn: Binding(get: { zoom.cropsBlackBars }, set: { zoom.cropsBlackBars = $0 })) {
                    Label("裁掉片源自带黑边", systemImage: "rectangle.compress.vertical")
                }
            }
            Button {
                showDanmakuSheet = true
            } label: {
                Label("弹幕设置", systemImage: "captions.bubble")
            }
            if !isCompactWidth {
                Toggle(isOn: $showsInfoLine) {
                    Label("时间和网速", systemImage: "clock")
                }
            }
            Toggle(isOn: $showStatsHUD.animation()) {
                Label("诊断信息", systemImage: "waveform.path.ecg")
            }
        } label: {
            barIcon("ellipsis")
        }
        .accessibilityLabel("更多")
    }

    private func barIcon(_ name: String, color: Color = .white) -> some View {
        Image(systemName: name)
            .font(.callout.weight(.semibold))
            .foregroundStyle(color)
            .frame(width: 40, height: 40)
            .osmGlassPill()
            .contentShape(Circle())
    }

    /// Both sides share the width left over by the transport buttons equally, which keeps those centred.
    private var bottomActions: some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                speedAndTracks(iconsOnly: false)
                speedAndTracks(iconsOnly: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isCompactWidth { transportButtons }

            HStack(spacing: 10) {
                if item.type == "Episode", item.seriesId != nil {
                    Button {
                        showEpisodeSheet = true
                    } label: {
                        pillLabel("选集", systemImage: "list.bullet")
                    }
                }
                if UIDevice.current.userInterfaceIdiom == .phone { fullScreenButton }
            }
            .frame(maxWidth: isCompactWidth ? nil : .infinity, alignment: .trailing)
        }
    }

    private var fullScreenButton: some View {
        let isLandscape = screenSize.width > screenSize.height
        return Button {
            if isLandscape { OSMOrientation.leaveLandscape() } else { OSMOrientation.enterLandscape() }
        } label: {
            pillLabel(nil, systemImage: isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }
        .accessibilityLabel(isLandscape ? "退出全屏" : "全屏")
    }

    private func speedAndTracks(iconsOnly: Bool) -> some View {
        HStack(spacing: 10) {
            Menu {
                Picker("倍速", selection: Binding(get: { session.playbackRate }, set: { session.setRate($0) })) {
                    ForEach(speedChoices, id: \.self) { Text(String(format: "%.3gx", $0)).tag($0) }
                }
            } label: {
                pillLabel(iconsOnly ? nil : String(format: "%.3gx", session.playbackRate), systemImage: "speedometer")
            }
            .accessibilityLabel("倍速")

            Button {
                showTrackSheet = true
            } label: {
                pillLabel(
                    iconsOnly ? nil : session.isSubtitleTranslationActive ? "实时字幕" : "字幕音轨",
                    systemImage: session.isSubtitleTranslationActive ? "sparkles" : "text.bubble",
                    tint: session.isSubtitleTranslationActive ? appState.accentColor : nil
                )
            }
            .accessibilityLabel("字幕音轨")

            Menu {
                Picker("画质", selection: Binding(get: { session.quality }, set: { session.setQuality($0) })) {
                    ForEach(OSMPlaybackQuality.all) { Text($0.label).tag($0) }
                }
            } label: {
                pillLabel(
                    iconsOnly ? nil : playedQuality.shortLabel,
                    systemImage: "dial.medium",
                    tint: session.transcode != nil ? appState.accentColor : nil
                )
            }
            .accessibilityLabel("画质")
        }
    }

    /// The original plays in place of a quality the server did not deliver.
    private var playedQuality: OSMPlaybackQuality {
        session.quality.isTranscoded && session.transcode == nil && session.status != .loading ? .original : session.quality
    }

    private func pillLabel(_ title: String?, systemImage: String, tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            if let title { Text(title) }
        }
        .font(.footnote.weight(.semibold).monospacedDigit())
        .foregroundStyle(tint ?? .white)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 13)
        .frame(minWidth: 44, minHeight: 44)
        .osmGlassPill(tint: tint)
        .contentShape(Capsule())
    }

    /// The sound is on the receiver but the picture is not.
    @ViewBuilder
    private var airPlayNotice: some View {
        if session.airPlayPicture != .followsSound, showsControls {
            VStack {
                HStack(spacing: 12) {
                    Text(session.airPlayPicture == .canMove ? "目前只投放了声音" : "这个视频只能投放声音，画面留在本机")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    if session.airPlayPicture == .canMove {
                        Button("在电视上显示画面") { session.aetherBackend?.showPictureOnAirPlayReceiver() }
                            .font(.caption.weight(.bold))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .osmGlassPill(tint: appState.accentColor)
                .padding(.top, isCompactWidth ? 122 : 64)
                Spacer()
            }
        }
    }

    // MARK: - Center

    /// The middle stays free for the picture except while loading, after a failure and at the end.
    @ViewBuilder
    private var centerStage: some View {
        switch session.status {
        case .failed(let message):
            stageCard(icon: "exclamationmark.triangle.fill", title: "播放失败", message: message) {
                Button("重试") { session.retry() }
                    .buttonStyle(.borderedProminent)
            }
        case .ended:
            endedCard
        default:
            // While the controls show, the play button carries the short waits.
            if session.status == .loading || session.isRestoring || (session.status.isBusy && !showsControls && !scrub.isActive) {
                ProgressView().controlSize(.large).tint(appState.accentColor)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Never in the middle, where they would cover the picture: above the progress bar in narrow windows, otherwise on
    /// the line below it.
    private var transportButtons: some View {
        HStack(spacing: isCompactWidth ? 14 : 20) {
            let isMusicVideo = session.musicVideos != nil
            let hasNeighbors = item.type == "Episode" || isMusicVideo
            // A video on its way back after a background trip can already be told to play or not.
            let isPlaying = session.isRestoring ? session.playsAfterRestore : session.status.isPlaying
            if hasNeighbors {
                transportButton("backward.end.fill", label: isMusicVideo ? "上一个" : "上一集", enabled: session.previousEpisode != nil) {
                    if let previous = session.previousEpisode { session.play(previous) }
                }
            }
            transportButton("gobackward.10", label: "快退 10 秒") {
                Task { await session.seekRelative(-Self.seekStep) }
            }
            Button {
                session.togglePlayPause()
                scheduleAutoHide()
            } label: {
                Group {
                    if session.status == .buffering {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: isCompactWidth ? 24 : 20, weight: .bold))
                    }
                }
                .foregroundStyle(.black.opacity(session.status == .loading ? 0.35 : 1))
                .frame(width: isCompactWidth ? 56 : 48, height: isCompactWidth ? 56 : 48)
                .background(appState.accentColor, in: Circle())
            }
            .disabled(session.status.isBusy)
            .accessibilityLabel(isPlaying ? "暂停" : "播放")
            transportButton("goforward.10", label: "快进 10 秒") {
                Task { await session.seekRelative(Self.seekStep) }
            }
            if hasNeighbors {
                transportButton("forward.end.fill", label: isMusicVideo ? "下一个" : "下一集", enabled: session.nextEpisode.episode != nil) {
                    if let next = session.nextEpisode.episode { session.play(next) }
                }
            }
        }
        .osmPlayerControl(visible: showsTransport)
    }

    private func transportButton(
        _ icon: String, label: String, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            scheduleAutoHide()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.5), in: Circle())
                .contentShape(Circle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var endedCard: some View {
        let next = session.musicVideos == nil ? "下一集" : "下一个 MV"
        let title = session.musicVideos == nil ? "本集已播完" : "这个 MV 已播完"
        switch session.nextEpisode {
        case .loading:
            stageCard(icon: "checkmark.circle.fill", title: title, message: "正在读取\(next)…") {
                ProgressView()
            }
        case .available(let episode):
            stageCard(icon: "checkmark.circle.fill", title: title, message: "\(next)：\(episodeTitle(episode))") {
                Button("重播") { session.replay() }.buttonStyle(.bordered)
                Button("播放\(next)") { session.play(episode) }.buttonStyle(.borderedProminent)
            }
        case .failed:
            stageCard(icon: "wifi.exclamationmark", title: title, message: "无法读取\(next)") {
                Button("重播") { session.replay() }.buttonStyle(.bordered)
                Button("重试") { session.retryNextEpisode() }.buttonStyle(.borderedProminent)
            }
        case .none:
            stageCard(
                icon: "checkmark.circle.fill",
                title: "播放结束",
                message: item.type == "Episode" ? "已经是最后一集" : item.name
            ) {
                Button("重播") { session.replay() }.buttonStyle(.bordered)
                Button("关闭") { appState.closeVideo(playback) }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func stageCard<Actions: View>(
        icon: String, title: String, message: String, @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(session.status == .ended ? appState.accentColor : OSMTheme.amber)
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text(message)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            HStack(spacing: 12) { actions() }
        }
        .padding(22)
        .frame(maxWidth: 340)
        .osmGlassCard(cornerRadius: 20)
    }

    // MARK: - Skip & Up Next

    @ViewBuilder
    private var skipOrUpNext: some View {
        if !scrub.isActive, !isLocked || session.upNextSeconds != nil {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    if let next = session.nextEpisode.episode, let seconds = session.upNextSeconds {
                        upNextCard(next, seconds: seconds)
                            .padding(.bottom, promptBottom(height: 106))
                    } else if let region = session.activeSkipRegion,
                              region.end < session.duration || session.nextEpisode.episode == nil {
                        skipButton(region)
                            .padding(.bottom, promptBottom(height: 40))
                    }
                }
                .padding(.trailing, isCompactWidth ? 18 : 24)
            }
        }
    }

    private func skipButton(_ region: OSMSkipRegion) -> some View {
        Button {
            Task { await session.skipActiveSegment() }
        } label: {
            Label(region.actionLabel, systemImage: "forward.end.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(appState.accentColor, in: Capsule())
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        }
    }

    private func upNextCard(_ next: OSMMediaItem, seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(seconds) 秒后播放下一集")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(appState.accentColor)
                Text(episodeTitle(next))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            HStack(spacing: 10) {
                Button("取消") { session.cancelUpNext() }
                    .buttonStyle(.bordered)
                Button("立即播放") { session.play(next) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.regular)
            .disabled(isLocked)
        }
        .padding(14)
        .frame(maxWidth: 260, alignment: .leading)
        .osmGlassCard(cornerRadius: 16)
        .transition(.opacity)
    }

    private var unlockButton: some View {
        VStack {
            Spacer()
            Button {
                isLocked = false
                revealControls()
            } label: {
                pillLabel("点按解锁", systemImage: "lock.fill")
            }
            .padding(.bottom, 40)
        }
    }

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("实时诊断 · \(session.diagnostics.shortDecodeBadge)")
                .font(.caption.weight(.bold))
                .foregroundStyle(appState.accentColor)
            Text("引擎：AetherEngine")
            if let transcode = session.transcode {
                Text("播放方式：服务器转码 \(session.quality.isTranscoded ? session.quality.label : "") \(transcode.method)")
            } else {
                Text("播放方式：原画直放")
            }
            Text("视频解码：\(session.diagnostics.displayVideoDecoder)")
            if !session.diagnostics.audioDecoder.isEmpty {
                Text("音频管线：\(session.diagnostics.audioDecoder)")
            }
            Text("动态范围：\(session.diagnostics.dynamicRange) \(session.diagnostics.sourceDynamicRange.isEmpty ? "" : "(源 \(session.diagnostics.sourceDynamicRange))")")
            if let container = session.activeSource?.container {
                Text("封装容器：\(container.uppercased())")
            }
            Text("弹幕：已加载 \(session.danmaku.timeline.comments.count) 条")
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
                if session.musicAudio.isAvailable {
                    Section {
                        Toggle("播放音乐原声", isOn: Binding(
                            get: { session.musicAudio.isSelected },
                            set: { $0 ? session.musicAudio.select() : session.musicAudio.deselect() }
                        ))
                    } footer: {
                        Text(musicAudioCaption)
                    }
                }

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
                    if let ordinal = session.lockedAudioOrdinal {
                        Button("自动选择，解除本季锁定") { session.unlockAudioTrack() }
                            .foregroundStyle(appState.accentColor)
                        if !session.audioTracks.isEmpty, !session.audioTracks.indices.contains(ordinal) {
                            Text("本集没有本季锁定的第 \(ordinal + 1) 条音轨，有这条音轨的剧集仍会使用它。")
                                .font(.caption)
                                .foregroundStyle(OSMTheme.textSecondary)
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

                if session.transcode != nil, session.activeSubtitleTrackId != nil,
                   !session.subtitleTracks.contains(where: { $0.id == session.activeSubtitleTrackId && $0.isExternal }) {
                    Section {} footer: {
                        Text("转码时内嵌字幕由服务器输出，字幕样式、大小和时间偏移设置不起作用。")
                    }
                }

                if session.assScript != nil, !session.isSubtitleTranslationActive {
                    Section {
                        Toggle("使用原始样式", isOn: Binding(
                            get: { session.usesOriginalSubtitleStyle },
                            set: { session.setUsesOriginalSubtitleStyle($0) }
                        ))
                        .tint(appState.accentColor)
                    } footer: {
                        Text("按字幕自带的字体、颜色、位置和特效显示，字幕大小设置不起作用。")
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

                OSMSubtitleOffsetSection(session: session)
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
        if let series = item.seriesName { return "\(series) · \(episodeTitle(item))" }
        return item.name
    }

    private var musicAudioCaption: String {
        if let failure = session.musicAudio.failure { return failure }
        if session.musicAudio.isAudible { return "正在播放歌曲的声音，对白和间奏处自动换回 MV 原声" }
        return session.musicAudio.isSelected ? "正在与歌曲对齐，或当前片段只有 MV 原声" : "用音乐库中对应歌曲的声音代替 MV 自带的声音"
    }

    private func episodeTitle(_ episode: OSMMediaItem) -> String {
        [episode.episodeCodeLabel, episode.name].compactMap { $0 }.joined(separator: " ")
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

    private func revealControls() {
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = true }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled, !scrub.isActive, session.status.isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = false }
        }
    }
}

private extension View {
    func osmPlayerControl(visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

/// Shows how far the picture is zoomed in and brings the whole picture back. A view of its own because the scale changes
/// with every step of a pinch.
private struct OSMPlayerZoomResetButton: View {
    let zoom: OSMVideoZoom

    var body: some View {
        Button {
            zoom.setFilling(false)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                Text(String(format: "%.1f×", zoom.scale))
            }
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 40)
            .osmGlassPill()
            .contentShape(Capsule())
        }
        .accessibilityLabel("恢复原始大小")
    }
}

/// The system's AirPlay button, which opens the list of receivers.
private struct OSMAirPlayButton: UIViewRepresentable {
    let accent: Color

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.activeTintColor = UIColor(accent)
    }
}
