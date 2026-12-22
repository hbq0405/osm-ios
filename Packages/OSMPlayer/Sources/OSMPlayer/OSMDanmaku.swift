import Foundation
import Observation
import OSMCore

/// The danmaku of the video being played, with the user's switch and settings.
@MainActor
@Observable
public final class OSMDanmaku {
    /// Why there is nothing to show although danmaku are switched on.
    public enum Absence: Sendable {
        /// The server does not offer danmaku.
        case notOffered
        /// The server knows none for this video.
        case unmatched
    }

    public private(set) var isEnabled = false
    public private(set) var settings = OSMDanmakuSettings()
    public private(set) var timeline = OSMDanmakuTimeline()
    public private(set) var absence: Absence?

    @ObservationIgnored private var api: (any OSMPlaybackSessionAPI)?
    @ObservationIgnored private var prefs: OSMPlaybackPreferencesStore?
    @ObservationIgnored private var scope: OSMPreferenceScope = .global
    @ObservationIgnored private var itemId: String?
    @ObservationIgnored private var playSessionId = ""
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var retryDate = Date.distantPast
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var hasBeenSwitched = false

    /// Reads the settings of this device and brings its switch and the server's in line.
    func prepare(api: any OSMPlaybackSessionAPI, prefs: OSMPlaybackPreferencesStore, scope: OSMPreferenceScope) async {
        self.api = api
        self.prefs = prefs
        self.scope = scope
        settings = await prefs.danmakuSettings(scope: scope)
        let saved = await prefs.danmakuSwitch(scope: scope)
        guard !hasBeenSwitched else { return }
        isEnabled = saved.isOn
        if saved.isSynced {
            guard let server = try? await api.fetchDanmakuPreference(), !hasBeenSwitched else { return }
            isEnabled = server.enabled
            await prefs.setDanmakuSwitch(OSMDanmakuSwitch(isOn: server.enabled, isSynced: true), scope: scope)
        } else {
            saveSwitch()
        }
    }

    public func setEnabled(_ enabled: Bool) {
        hasBeenSwitched = true
        isEnabled = enabled
        // What the server answered with the other setting does not count any more.
        loadTask?.cancel()
        loadTask = nil
        absence = nil
        saveSwitch()
    }

    public func update(_ settings: OSMDanmakuSettings) {
        self.settings = settings
        guard let prefs else { return }
        let scope = scope
        Task { await prefs.setDanmakuSettings(settings, scope: scope) }
    }

    /// The switch works without the server, which is told again with the next video if it could not be reached.
    private func saveSwitch() {
        guard let api, let prefs else { return }
        let scope = scope, isOn = isEnabled
        saveTask = Task { [saveTask] in
            await prefs.setDanmakuSwitch(OSMDanmakuSwitch(isOn: isOn, isSynced: false), scope: scope)
            await saveTask?.value
            // Meanwhile it may have been switched again.
            guard isEnabled == isOn, (try? await api.setDanmakuEnabled(isOn)) != nil, isEnabled == isOn else { return }
            await prefs.setDanmakuSwitch(OSMDanmakuSwitch(isOn: isOn, isSynced: true), scope: scope)
        }
    }

    func begin(itemId: String, playSessionId: String) {
        end()
        self.itemId = itemId
        self.playSessionId = playSessionId
    }

    func end() {
        loadTask?.cancel()
        loadTask = nil
        itemId = nil
        retryDate = .distantPast
        timeline = OSMDanmakuTimeline()
        absence = nil
    }

    /// Loads what is needed around `time`. Called by the view that shows the danmaku, so nothing is loaded without it.
    func load(around time: TimeInterval, duration: TimeInterval) {
        guard isEnabled, absence == nil, loadTask == nil, let api, let itemId, Date() >= retryDate,
              let start = timeline.missingWindow(at: time, duration: duration) else { return }
        let playSessionId = playSessionId
        loadTask = Task { [weak self, saveTask] in
            // The server refuses danmaku until it knows that they have been switched on.
            await saveTask?.value
            guard !Task.isCancelled else { return }
            let response = try? await api.fetchDanmaku(itemId: itemId, playSessionId: playSessionId, start: start)
            guard let self, !Task.isCancelled else { return }
            loadTask = nil
            switch response?.status {
            case .ready: timeline.insert(response?.comments ?? [], windowStart: start)
            case .unmatched: absence = .unmatched
            case .disabled: absence = .notOffered
            case .busy, .unavailable, .stale, nil: retryDate = Date().addingTimeInterval(15)
            }
        }
    }
}
