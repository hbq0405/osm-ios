import Observation
import OSMCore
import OSMDesignSystem
import UIKit

enum OSMSlideTransition: String, CaseIterable, Codable {
    case fade, blinds, blindsHorizontal, slide, kenBurns, zoomFade, flip, random, none

    var label: String {
        switch self {
        case .fade: return "淡入淡出"
        case .blinds: return "百叶窗（竖向）"
        case .blindsHorizontal: return "百叶窗（横向）"
        case .slide: return "左右滑动"
        case .kenBurns: return "轻微缩放"
        case .zoomFade: return "交叉溶解"
        case .flip: return "立体翻转"
        case .random: return "随机过场"
        case .none: return "无过场"
        }
    }

    /// The effect to use for one slide.
    @MainActor var resolved: OSMSlideTransition {
        if UIAccessibility.isReduceMotionEnabled { return self == .none ? .none : .fade }
        guard self == .random else { return self }
        return Self.allCases.filter { $0 != .random && $0 != .none }.randomElement() ?? .fade
    }
}

/// Runs the photos of a list one after another. Holds at most the photos before and after the current one.
@MainActor
@Observable
final class OSMPhotoSlideshow {
    struct Options: Codable, Equatable {
        var preset = OSMPhotoBeautify.Preset.auto
        var strength = OSMPhotoBeautify.defaultStrength
        var isRandom = false
        var transition = OSMSlideTransition.fade
        /// In seconds.
        var interval = 5
        static let intervals = [3, 5, 8, 12]
    }

    struct Slide {
        let photo: OSMPhotoAsset
        let original: UIImage
        /// `nil` while the photo is shown as it is.
        let enhanced: UIImage?
    }

    private(set) var current: Slide?
    /// Tells one showing of a photo from the next.
    private(set) var serial = 0
    /// How the current slide has come in, and from which side.
    private(set) var effect = OSMSlideTransition.none
    private(set) var movesForward = true
    private(set) var isPlaying = true
    private(set) var isLoading = false
    private(set) var notice: String?
    /// Why photos are shown as they are for now.
    private(set) var limitation: String?
    private(set) var musicPlaylist: OSMMusicGroup?
    var isComparing = false
    var options: Options {
        didSet { optionsDidChange(from: oldValue) }
    }

    private(set) var photos: [OSMPhotoAsset]
    /// Indices into `photos` in the order they are shown.
    private var order: [Int] = []
    private var position = 0

    @ObservationIgnored private let appState: OSMAppState
    /// Loads the next page and returns all photos so far, or `nil` when there are no more.
    @ObservationIgnored private let loadMore: () async -> [OSMPhotoAsset]?
    /// By photo id. A finished one is the cache for its slide.
    @ObservationIgnored private var preparations: [Int: Task<Slide?, Never>] = [:]
    @ObservationIgnored private var showTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var restyleTask: Task<Void, Never>?
    @ObservationIgnored private var hasMorePhotos = true
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var maxPixelSize: CGFloat
    @ObservationIgnored private var hasMemoryToEnhance = true
    @ObservationIgnored private var isSuspended = false
    /// The music that was playing before a playlist was chosen here.
    @ObservationIgnored private var interruptedMusic: OSMMusicPlayerManager.Snapshot?

    private static let optionsKey = "osm.ios.pref.slideshow.v1"
    private static let reducedPixelSize: CGFloat = 1280
    /// Compiles its shader once, away from the main thread, and is kept from then on.
    private static let beautifier = Task.detached { OSMPhotoBeautifier() }

    init(
        photos: [OSMPhotoAsset], startingAt photoId: Int, appState: OSMAppState,
        loadMore: @escaping () async -> [OSMPhotoAsset]? = { nil }
    ) {
        self.photos = photos
        self.appState = appState
        self.loadMore = loadMore
        let stored = UserDefaults.standard.data(forKey: Self.optionsKey)
        options = stored.flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
        let screen = UIScreen.main.nativeBounds.size
        maxPixelSize = min(2560, max(screen.width, screen.height))
        arrange(around: photos.firstIndex { $0.id == photoId } ?? 0)
    }

    var currentNumber: Int { current.flatMap { slide in photos.firstIndex { $0.id == slide.photo.id } }.map { $0 + 1 } ?? 0 }

    // MARK: - Running

    func start() {
        guard current == nil, showTask == nil, !photos.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveMemory() }
            }
        ]
        UIApplication.shared.isIdleTimerDisabled = true
        show(position, forward: true)
    }

    /// Ends the slideshow for good and gives the music back.
    func end() {
        [showTask, timer, pageTask, restyleTask].forEach { $0?.cancel() }
        cancelPreparations(keeping: [])
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UIApplication.shared.isIdleTimerDisabled = false
        stopMusic()
    }

    func togglePlaying() { isPlaying ? pause() : play() }

    private func play() {
        isPlaying = true
        failures = 0
        UIApplication.shared.isIdleTimerDisabled = true
        if musicPlaylist != nil { appState.musicPlayer.remotePlay() }
        if current == nil { show(position, forward: true) } else { startTimer() }
    }

    private func pause() {
        isPlaying = false
        timer?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        if musicPlaylist != nil { appState.musicPlayer.yieldToVideo() }
    }

    /// Nobody watches while the app is in the background.
    func setSuspended(_ suspended: Bool) {
        if suspended, isPlaying {
            pause()
            isSuspended = true
        } else if !suspended, isSuspended {
            isSuspended = false
            play()
        }
    }

    func next() {
        guard photos.count > 1 else { return }
        if position + 1 < order.count {
            show(position + 1, forward: true)
        } else if options.isRandom {
            arrange(around: order[position])
            show(1, forward: true)
        } else {
            show(0, forward: true)
        }
    }

    func previous() {
        guard photos.count > 1 else { return }
        show(position > 0 ? position - 1 : order.count - 1, forward: false)
    }

    private func show(_ position: Int, forward: Bool) {
        self.position = position
        timer?.cancel()
        showTask?.cancel()
        restyleTask?.cancel()
        cancelPreparations(keeping: neighborhood)
        let photo = photos[order[position]]
        isLoading = true
        showTask = Task {
            let slide = await preparation(of: photo).value
            guard !Task.isCancelled else { return }
            isLoading = false
            guard let slide else {
                skipFailed(photo, forward: forward)
                return
            }
            failures = 0
            isComparing = false
            movesForward = forward
            effect = current == nil ? .none : options.transition.resolved
            serial += 1
            current = slide
            if order.indices.contains(position + 1) { _ = preparation(of: photos[order[position + 1]]) }
            loadMoreIfNeeded()
            startTimer()
        }
    }

    private func skipFailed(_ photo: OSMPhotoAsset, forward: Bool) {
        preparations[photo.id] = nil
        failures += 1
        guard failures < min(5, photos.count) else {
            notice = "照片加载失败，请检查网络后再播放"
            if isPlaying { pause() }
            return
        }
        forward ? next() : previous()
    }

    private func startTimer() {
        timer?.cancel()
        guard isPlaying, photos.count > 1 else { return }
        timer = Task {
            try? await Task.sleep(for: .seconds(options.interval))
            while isComparing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            if !Task.isCancelled { next() }
        }
    }

    // MARK: - Order

    /// A random order starts with the current photo, so that nothing jumps.
    private func arrange(around index: Int) {
        if options.isRandom {
            order = [index] + photos.indices.filter { $0 != index }.shuffled()
            position = 0
        } else {
            order = Array(photos.indices)
            position = index
        }
    }

    private func loadMoreIfNeeded() {
        guard hasMorePhotos, pageTask == nil, order.count - position <= 12 else { return }
        pageTask = Task {
            let all = await loadMore()
            guard !Task.isCancelled else { return }
            pageTask = nil
            guard let all else {
                hasMorePhotos = false
                return
            }
            let known = Set(photos.map(\.id))
            let new = all.filter { !known.contains($0.id) }
            let indices = Array(photos.count..<(photos.count + new.count))
            photos += new
            order += options.isRandom ? indices.shuffled() : indices
        }
    }

    // MARK: - Preparing Slides

    private var neighborhood: Set<Int> {
        Set([position - 1, position, position + 1].filter(order.indices.contains).map { photos[order[$0]].id })
    }

    private func cancelPreparations(keeping ids: Set<Int>) {
        for (id, task) in preparations where !ids.contains(id) {
            task.cancel()
            preparations[id] = nil
        }
    }

    private func preparation(of photo: OSMPhotoAsset) -> Task<Slide?, Never> {
        if let running = preparations[photo.id] { return running }
        let task = Task<Slide?, Never> {
            guard let url = appState.photoImageURL(photoId: photo.id, size: .preview),
                  let original = await OSMImagePipeline.image(for: url, maxPixelSize: maxPixelSize),
                  !Task.isCancelled else { return nil }
            return Slide(photo: photo, original: original, enhanced: await enhanced(original))
        }
        preparations[photo.id] = task
        return task
    }

    private func enhanced(_ image: UIImage) async -> UIImage? {
        limitation = nil
        guard options.preset != .off, let photo = image.cgImage else { return nil }
        // Playing on matters more than the look.
        let isHot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        guard hasMemoryToEnhance, !isHot else {
            limitation = isHot ? "设备发热，暂时显示原图" : "内存紧张，暂时显示原图"
            return nil
        }
        let look = options
        guard let rendered = await Self.beautifier.value?.render(photo, preset: look.preset, strength: look.strength) else { return nil }
        return UIImage(cgImage: rendered, scale: image.scale, orientation: image.imageOrientation)
    }

    /// First smaller pictures, then no enhancement.
    private func saveMemory() {
        if maxPixelSize > Self.reducedPixelSize { maxPixelSize = Self.reducedPixelSize } else { hasMemoryToEnhance = false }
        cancelPreparations(keeping: [])
        if isLoading { show(position, forward: movesForward) }
    }

    private func optionsDidChange(from old: Options) {
        guard options != old else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: Self.optionsKey)
        if options.isRandom != old.isRandom {
            arrange(around: order[position])
            if musicPlaylist != nil { appState.musicPlayer.playMode = options.isRandom ? .shuffle : .loop }
        }
        if options.preset != old.preset || options.strength != old.strength { restyle() }
        if options.interval != old.interval, !isLoading { startTimer() }
    }

    /// Gives the current slide its new look, starting from the original again.
    private func restyle() {
        notice = nil
        cancelPreparations(keeping: [])
        restyleTask?.cancel()
        if isLoading {
            show(position, forward: movesForward)
            return
        }
        guard let slide = current else { return }
        restyleTask = Task {
            let enhanced = await enhanced(slide.original)
            guard !Task.isCancelled, current?.photo.id == slide.photo.id else { return }
            current = Slide(photo: slide.photo, original: slide.original, enhanced: enhanced)
        }
    }

    // MARK: - Background Music

    /// Plays a playlist for as long as the slideshow runs.
    func playMusic(_ playlist: OSMMusicGroup) async {
        guard let api = appState.api else { return }
        var rest = OSMMusicListRest(query: OSMMusicTrackQuery(parentId: "", tab: "playlists", key: playlist.key), nextStart: 0, total: 0)
        do {
            let page = try await api.fetchMusicTracks(rest.query)
            guard !observers.isEmpty else { return }
            rest.received(page.items.count, total: page.totalRecordCount)
            guard let first = options.isRandom ? page.items.randomElement() : page.items.first else {
                notice = "歌单「\(playlist.name)」里没有可播放的歌曲"
                return
            }
            if musicPlaylist == nil { interruptedMusic = appState.musicPlayer.snapshot() }
            musicPlaylist = playlist
            appState.playMusic(track: first, in: page.items, rest: rest, mode: options.isRandom ? .shuffle : .loop)
            if !isPlaying { appState.musicPlayer.yieldToVideo() }
        } catch {
            notice = "没有取到歌单：\(error.localizedDescription)"
        }
    }

    /// Goes back to what was playing before.
    func stopMusic() {
        guard musicPlaylist != nil else { return }
        musicPlaylist = nil
        appState.musicPlayer.restore(interruptedMusic)
        interruptedMusic = nil
    }
}
