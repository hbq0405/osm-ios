import OSMCore
import OSMDesignSystem
import SwiftUI

struct OSMPhotoSlideshowView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var show: OSMPhotoSlideshow
    @State private var chromeVisible = true
    @State private var showsOptions = false
    /// Gets the photo the slideshow ended with.
    private let onEnd: (Int) -> Void

    init(
        photos: [OSMPhotoAsset], startingAt photoId: Int, appState: OSMAppState,
        loadMore: @escaping () async -> [OSMPhotoAsset]? = { nil }, onEnd: @escaping (Int) -> Void = { _ in }
    ) {
        _show = State(initialValue: OSMPhotoSlideshow(photos: photos, startingAt: photoId, appState: appState, loadMore: loadMore))
        self.onEnd = onEnd
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZStack {
                if let slide = show.current {
                    OSMSlide(
                        image: show.isComparing ? slide.original : slide.enhanced ?? slide.original,
                        zooms: show.effect == .kenBurns,
                        duration: Double(show.options.interval) + 1.5
                    )
                    .id(show.serial)
                    .zIndex(Double(show.serial))
                    .transition(.osmSlide(show.effect, forward: show.movesForward))
                }
            }
            .animation(show.effect == .none ? nil : .easeInOut(duration: 0.8), value: show.serial)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() } }
            .gesture(
                DragGesture(minimumDistance: 30).onEnded { drag in
                    guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                    if drag.translation.width < 0 { show.next() } else { show.previous() }
                }
            )
            .accessibilityElement()
            .accessibilityLabel(show.current?.photo.filename ?? "照片")

            if show.current == nil, show.isLoading { ProgressView().tint(.white) }

            if chromeVisible {
                VStack {
                    topBar
                    Spacer()
                    if let notice = show.notice ?? show.limitation {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .osmGlassPill()
                    }
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        .sheet(isPresented: $showsOptions) {
            OSMSlideshowOptionsView(show: show)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .task(id: "\(chromeVisible)\(show.isPlaying)\(showsOptions)\(show.isComparing)") {
            guard chromeVisible, show.isPlaying, !showsOptions, !show.isComparing else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { chromeVisible = false } }
        }
        .onAppear { show.start() }
        .onDisappear {
            if let id = show.current?.photo.id { onEnd(id) }
            show.end()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .inactive { show.setSuspended(phase == .background) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            roundButton("xmark", label: "结束幻灯片") { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                Text(show.current?.photo.filename ?? "照片")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(show.currentNumber) / \(show.photos.count)").monospacedDigit()
                    if let playlist = show.musicPlaylist {
                        Label(appState.musicPlayer.currentTrack?.name ?? playlist.name, systemImage: "music.note").lineLimit(1)
                    }
                }
                .font(.caption2)
                .opacity(0.76)
            }
            .foregroundStyle(.white)
            Spacer()
            roundButton("slider.horizontal.3", label: "幻灯片设置") { showsOptions = true }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            roundButton("backward.end.fill", label: "上一张") { show.previous() }
            roundButton(show.isPlaying ? "pause.fill" : "play.fill", label: show.isPlaying ? "暂停" : "播放") { show.togglePlaying() }
            roundButton("forward.end.fill", label: "下一张") { show.next() }
            if show.current?.enhanced != nil {
                Text(show.isComparing ? "原图" : "按住看原图")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .osmGlassPill()
                    .contentShape(Capsule())
                    .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity) {
                    } onPressingChanged: {
                        show.isComparing = $0
                    }
                    .accessibilityAddTraits(.isButton)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private func roundButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .osmGlassPill()
        }
        .accessibilityLabel(label)
    }
}

private struct OSMSlide: View {
    let image: UIImage
    let zooms: Bool
    let duration: TimeInterval
    @State private var isZoomed = false

    var body: some View {
        // Black around the photo as well, to cover the one before.
        Color.black
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(isZoomed ? 1.08 : 1)
            }
            .clipped()
            .onAppear {
                if zooms { withAnimation(.linear(duration: duration)) { isZoomed = true } }
            }
    }
}

private extension AnyTransition {
    /// The new photo comes in over the old one, which stays where it is until then.
    static func osmSlide(_ effect: OSMSlideTransition, forward: Bool) -> AnyTransition {
        let insertion: AnyTransition
        switch effect {
        case .none: return .identity
        case .fade, .kenBurns, .random: insertion = .opacity
        case .slide: insertion = .move(edge: forward ? .trailing : .leading)
        case .zoomFade: insertion = .scale(scale: 1.12).combined(with: .opacity)
        case .flip: insertion = .modifier(active: OSMFlip(angle: forward ? 90 : -90), identity: OSMFlip(angle: 0))
        case .blinds, .blindsHorizontal:
            let isVertical = effect == .blinds
            insertion = .modifier(
                active: OSMBlinds(openness: 0, isVertical: isVertical), identity: OSMBlinds(openness: 1, isVertical: isVertical)
            )
        }
        return .asymmetric(insertion: insertion, removal: .modifier(active: OSMStay(opacity: 0.99), identity: OSMStay(opacity: 1)))
    }
}

private struct OSMStay: ViewModifier {
    let opacity: Double
    func body(content: Content) -> some View { content.opacity(opacity) }
}

private struct OSMFlip: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
    }
}

private struct OSMBlinds: ViewModifier {
    let openness: CGFloat
    let isVertical: Bool
    func body(content: Content) -> some View { content.clipShape(OSMBlindsShape(openness: openness, isVertical: isVertical)) }
}

private struct OSMBlindsShape: Shape {
    var openness: CGFloat
    let isVertical: Bool

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let count = 10
        let size = (isVertical ? rect.width : rect.height) / CGFloat(count)
        return Path { path in
            for slat in 0..<count {
                let start = CGFloat(slat) * size
                path.addRect(
                    isVertical
                        ? CGRect(x: rect.minX + start, y: rect.minY, width: size * openness, height: rect.height)
                        : CGRect(x: rect.minX, y: rect.minY + start, width: rect.width, height: size * openness)
                )
            }
        }
    }
}

private struct OSMSlideshowOptionsView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Bindable var show: OSMPhotoSlideshow

    @State private var playlists: [OSMMusicGroup]?
    @State private var musicError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("美化", selection: $show.options.preset) {
                        ForEach(OSMPhotoBeautify.Preset.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    if show.options.preset != .off {
                        Picker("强度", selection: $show.options.strength) {
                            ForEach(OSMPhotoBeautify.strengths, id: \.self) { Text("\($0)%").tag($0) }
                        }
                    }
                } footer: {
                    Text("只改变屏幕上的画面，不会改动照片文件。")
                }
                Section {
                    Picker("顺序", selection: $show.options.isRandom) {
                        Text("顺序播放").tag(false)
                        Text("随机播放").tag(true)
                    }
                    Picker("过场", selection: $show.options.transition) {
                        ForEach(OSMSlideTransition.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("间隔", selection: $show.options.interval) {
                        ForEach(OSMPhotoSlideshow.Options.intervals, id: \.self) { Text("\($0) 秒").tag($0) }
                    }
                }
                Section("背景音乐") {
                    musicRow("关闭", isSelected: show.musicPlaylist == nil) { show.stopMusic() }
                    if let playlists {
                        ForEach(playlists) { playlist in
                            musicRow("\(playlist.name)（\(playlist.count) 首）", isSelected: show.musicPlaylist?.key == playlist.key) {
                                Task { await show.playMusic(playlist) }
                            }
                        }
                        if playlists.isEmpty { Text("音乐库中还没有歌单").foregroundStyle(OSMTheme.textSecondary) }
                    } else if let musicError {
                        Text(musicError).foregroundStyle(OSMTheme.textSecondary)
                    } else {
                        ProgressView()
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("幻灯片设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task {
                do {
                    playlists = try await appState.api?.fetchMusicPlaylists().filter { $0.count > 0 } ?? []
                } catch {
                    musicError = "没有取到歌单：\(error.localizedDescription)"
                }
            }
        }
    }

    private func musicRow(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(OSMTheme.textPrimary)
                Spacer()
                if isSelected { Image(systemName: "checkmark").foregroundStyle(appState.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
