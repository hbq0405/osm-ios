import Foundation
import OSMCore

/// Drives OSM real-time subtitle translation & OpenCC conversion over
/// `POST /api/tv/Items/{itemId}/{sourceId}/SubtitleTranslation?PlaySessionId={sessionId}`.
///
/// Mirrors the behavior of OSM Web (`SubtitleTranslation.vue`) and OSM Player
/// (`SubtitleTranslationController.cs`) with `server_extract: true` so the server
/// transparently handles embedded text tracks (windowed FFmpeg extraction), PGS bitmap
/// vision OCR/translation, external sidecars, and shared subtitle center assets.
@MainActor
public final class OSMSubtitleTranslationController {
    private struct CueSpan: Hashable, Comparable {
        let startMs: Int
        let endMs: Int

        static func < (lhs: CueSpan, rhs: CueSpan) -> Bool {
            if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
            return lhs.endMs < rhs.endMs
        }
    }

    public var onStateChange: (() -> Void)?

    public private(set) var plan: OSMSubtitleTranslationPlan?
    public private(set) var isEnabled: Bool = false
    public private(set) var disabledByServer: Bool = false
    public private(set) var isComplete: Bool = false
    public private(set) var statusNotice: String?
    public private(set) var renderedCues: [OSMRenderedSubtitleCue] = []

    public var isAvailable: Bool {
        plan != nil && !disabledByServer
    }

    public var isActive: Bool {
        isAvailable && isEnabled
    }

    public var label: String? {
        plan?.displayLabel
    }

    public var cueCount: Int {
        cueStore.count
    }

    private var api: OSMAPIClient?
    private var itemId: String = ""
    private var mediaSourceId: String = ""
    private var playSessionId: String = ""

    private var cueStore: [CueSpan: String] = [:]
    private var generation: UInt64 = 0
    private var pollLoopTask: Task<Void, Never>?
    private var inFlightTask: Task<Void, Never>?
    private var isLoading: Bool = false

    private var currentTimeSeconds: TimeInterval = 0
    private var offsetSeconds: TimeInterval = 0
    private var isSeeking: Bool = false
    private var lastPositionMs: Int = -1
    private var lastRequestDate: Date = .distantPast
    private var retryAfterDate: Date = .distantPast
    private var lastFetchedPosMs: Int?

    public init() {}

    deinit {
        pollLoopTask?.cancel()
        inFlightTask?.cancel()
    }

    public func attach(
        api: OSMAPIClient,
        itemId: String,
        mediaSourceId: String,
        playSessionId: String,
        plan: OSMSubtitleTranslationPlan?,
        autoEnable: Bool,
        initialPositionSeconds: TimeInterval = 0,
        initialOffsetSeconds: TimeInterval = 0
    ) {
        resetInternal(notify: false)

        guard let plan,
              !plan.key.isEmpty,
              !itemId.isEmpty,
              !mediaSourceId.isEmpty,
              !playSessionId.isEmpty else {
            onStateChange?()
            return
        }

        self.api = api
        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.playSessionId = playSessionId
        self.plan = plan
        self.currentTimeSeconds = max(0, initialPositionSeconds)
        self.offsetSeconds = initialOffsetSeconds
        self.isEnabled = autoEnable

        if autoEnable {
            self.statusNotice = preparingNotice(for: plan)
            startPollLoop()
            maybePoll(force: true)
        }
        onStateChange?()
    }

    public func setEnabled(_ enabled: Bool) {
        guard isAvailable, let plan else {
            if isEnabled || statusNotice != nil {
                isEnabled = false
                statusNotice = nil
                stopTasksAndBumpGeneration()
                onStateChange?()
            }
            return
        }

        guard isEnabled != enabled else { return }
        isEnabled = enabled

        if !enabled {
            stopTasksAndBumpGeneration()
            statusNotice = nil
            onStateChange?()
            return
        }

        lastRequestDate = .distantPast
        retryAfterDate = .distantPast
        let posMs = subtitlePositionMs()
        if cueStore.isEmpty || (plan.isBitmap && !hasCueNear(posMs)) {
            statusNotice = preparingNotice(for: plan)
        } else {
            statusNotice = nil
        }
        startPollLoop()
        maybePoll(force: true)
        onStateChange?()
    }

    public func updatePlaybackPosition(
        currentTime: TimeInterval,
        offsetSeconds: TimeInterval,
        isSeeking: Bool = false
    ) {
        self.currentTimeSeconds = max(0, currentTime)
        self.offsetSeconds = offsetSeconds
        self.isSeeking = isSeeking

        guard isActive, !isSeeking else { return }

        let posMs = subtitlePositionMs()
        let jumped = lastPositionMs >= 0 && abs(posMs - lastPositionMs) > 5_000
        lastPositionMs = posMs

        if jumped {
            maybePoll(force: true)
        } else {
            maybePoll(force: false)
        }
    }

    public func notifySeek(to seconds: TimeInterval) {
        currentTimeSeconds = max(0, seconds)
        isSeeking = false
        lastPositionMs = subtitlePositionMs()
        lastRequestDate = .distantPast
        retryAfterDate = .distantPast
        guard isActive else { return }
        maybePoll(force: true)
    }

    public func notifyOffsetChanged(_ newOffsetSeconds: TimeInterval) {
        offsetSeconds = newOffsetSeconds
        lastPositionMs = subtitlePositionMs()
        lastRequestDate = .distantPast
        retryAfterDate = .distantPast
        guard isActive else { return }
        maybePoll(force: true)
    }

    public func reset() {
        resetInternal(notify: true)
    }

    // MARK: - Private

    private func resetInternal(notify: Bool) {
        stopTasksAndBumpGeneration()
        api = nil
        itemId = ""
        mediaSourceId = ""
        playSessionId = ""
        plan = nil
        isEnabled = false
        disabledByServer = false
        isComplete = false
        statusNotice = nil
        cueStore.removeAll(keepingCapacity: false)
        renderedCues = []
        currentTimeSeconds = 0
        offsetSeconds = 0
        isSeeking = false
        lastPositionMs = -1
        lastRequestDate = .distantPast
        retryAfterDate = .distantPast
        lastFetchedPosMs = nil
        if notify {
            onStateChange?()
        }
    }

    private func stopTasksAndBumpGeneration() {
        generation &+= 1
        pollLoopTask?.cancel()
        pollLoopTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        isLoading = false
    }

    private func startPollLoop() {
        pollLoopTask?.cancel()
        let gen = generation
        pollLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled, self.generation == gen else { break }
                guard self.isActive else { break }
                self.maybePoll(force: false)
            }
        }
    }

    private func subtitlePositionMs() -> Int {
        let adjusted = max(0, currentTimeSeconds - offsetSeconds)
        return max(0, min(604_800_000, Int((adjusted * 1000.0).rounded())))
    }

    private func hasCueNear(_ positionMs: Int) -> Bool {
        let windowStart = max(0, positionMs - 3_000)
        let windowEnd = positionMs + 30_000
        return cueStore.keys.contains { $0.endMs >= windowStart && $0.startMs <= windowEnd }
    }

    private func preparingNotice(for plan: OSMSubtitleTranslationPlan) -> String {
        if plan.isBitmap {
            return "正在识别并翻译图片字幕…"
        }
        if plan.isConvertMode {
            return "正在准备繁简转换字幕…"
        }
        return "正在准备实时字幕翻译…"
    }

    private func shouldPoll(at posMs: Int, force: Bool, now: Date) -> Bool {
        guard isActive, !isSeeking, !isLoading, now >= retryAfterDate else {
            return false
        }
        if isComplete {
            if let fetched = lastFetchedPosMs {
                let lowerBound = max(0, fetched - 2_000)
                let upperBound = fetched + 60_000
                if posMs >= lowerBound && posMs <= upperBound {
                    return false
                }
            }
            return true
        }
        if force {
            return true
        }
        let interval: TimeInterval = (cueStore.isEmpty || (plan?.isBitmap == true && !hasCueNear(posMs))) ? 1.2 : 2.0
        return now.timeIntervalSince(lastRequestDate) >= interval
    }

    private func maybePoll(force: Bool) {
        let posMs = subtitlePositionMs()
        let now = Date()
        guard shouldPoll(at: posMs, force: force, now: now),
              let api,
              let plan else {
            return
        }

        let gen = generation
        let reqItemId = itemId
        let reqSourceId = mediaSourceId
        let reqSessionId = playSessionId
        let payload = OSMSubtitleTranslationRequest(
            key: plan.key,
            position: posMs,
            cues: [],
            serverExtract: true
        )

        isLoading = true
        lastRequestDate = now
        inFlightTask?.cancel()
        inFlightTask = Task { [weak self] in
            defer {
                if let self, self.generation == gen {
                    self.isLoading = false
                }
            }
            do {
                let response = try await api.requestSubtitleTranslation(
                    itemId: reqItemId,
                    mediaSourceId: reqSourceId,
                    playSessionId: reqSessionId,
                    payload: payload
                )
                guard !Task.isCancelled else { return }
                self?.handleResponse(response, expectedPlan: plan, positionMs: posMs, generation: gen)
            } catch is CancellationError {
                return
            } catch let apiError as OSMAPIError {
                guard !Task.isCancelled else { return }
                self?.handleError(apiError, positionMs: posMs, generation: gen)
            } catch {
                guard !Task.isCancelled else { return }
                self?.handleTransientError(positionMs: posMs, generation: gen)
            }
        }
    }

    private func handleResponse(
        _ response: OSMSubtitleTranslationResponse,
        expectedPlan: OSMSubtitleTranslationPlan,
        positionMs: Int,
        generation gen: UInt64
    ) {
        guard gen == self.generation else { return }

        if !response.enabled {
            disabledByServer = true
            isEnabled = false
            stopTasksAndBumpGeneration()
            statusNotice = "字幕翻译已停用，请重新选择字幕"
            onStateChange?()
            return
        }
        if let responseKey = response.key, !responseKey.isEmpty, responseKey != expectedPlan.key {
            disabledByServer = true
            isEnabled = false
            stopTasksAndBumpGeneration()
            statusNotice = "字幕翻译计划已变化，请重新选择字幕"
            onStateChange?()
            return
        }

        isComplete = response.complete
        lastFetchedPosMs = positionMs

        var cuesChanged = false
        for cue in response.cues {
            guard cue.end > cue.start else { continue }
            let trimmed = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let span = CueSpan(startMs: cue.start, endMs: cue.end)
            if cueStore[span] != trimmed {
                cueStore[span] = trimmed
                cuesChanged = true
            }
        }

        if cuesChanged {
            rebuildRenderedCues()
        }

        let nextNotice: String?
        if response.cues.isEmpty && !isComplete && (cueStore.isEmpty || expectedPlan.isBitmap) {
            nextNotice = preparingNotice(for: expectedPlan)
        } else {
            nextNotice = nil
        }

        if cuesChanged || statusNotice != nextNotice || isComplete {
            statusNotice = nextNotice
            onStateChange?()
        }
    }

    private func handleError(_ error: OSMAPIError, positionMs: Int, generation gen: UInt64) {
        guard gen == self.generation else { return }
        if case .httpError(let code, _) = error, code == 409 {
            disabledByServer = true
            isEnabled = false
            stopTasksAndBumpGeneration()
            statusNotice = "字幕翻译计划已变化，请重新选择字幕"
            onStateChange?()
            return
        }
        handleTransientError(positionMs: positionMs, generation: gen)
    }

    private func handleTransientError(positionMs: Int, generation gen: UInt64) {
        guard gen == self.generation else { return }
        retryAfterDate = Date().addingTimeInterval(3.0)
        if !hasCueNear(positionMs) {
            statusNotice = "字幕翻译暂不可用，正在重试"
            onStateChange?()
        }
    }

    private func rebuildRenderedCues() {
        let sorted = cueStore.sorted { $0.key < $1.key }
        renderedCues = sorted.map { span, text in
            OSMRenderedSubtitleCue(
                id: "osm-tr-\(span.startMs)-\(span.endMs)",
                startTime: TimeInterval(span.startMs) / 1000.0,
                endTime: TimeInterval(span.endMs) / 1000.0,
                content: .text(text)
            )
        }
    }
}
