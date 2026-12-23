import Foundation

public struct OSMLibrarySortPreference: Sendable, Codable, Equatable {
    public let sortBy: String
    public let sortOrder: String

    public init(sortBy: String = "DateCreated", sortOrder: String = "Descending") {
        self.sortBy = sortBy
        self.sortOrder = sortOrder
    }
}

/// Stable partition key isolating local preferences (search history, per-season audio lock,
/// library sort order, and skip behavior) by `(serverId or serverEntry, userId)`.
public struct OSMPreferenceScope: Sendable, Hashable, Codable {
    public let key: String

    public static let global = OSMPreferenceScope(key: "global")

    public init(key: String) {
        self.key = key.isEmpty ? "global" : key
    }

    public init(serverId: String?, serverEntry: String, userId: String) {
        let trimmedServerId = serverId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let serverPart = trimmedServerId.isEmpty
            ? OSMURLNormalizer.normalizeBaseURL(serverEntry).lowercased()
            : trimmedServerId
        let userPart = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        if serverPart.isEmpty || userPart.isEmpty {
            self.key = "global"
        } else {
            self.key = "\(serverPart)::\(userPart)"
        }
    }
}

/// Persists user playback preferences partitioned by `OSMPreferenceScope`:
/// - Skip intro/commercial/credits behavior
/// - `etkn-tv`-style per-series-season **audio track ordinal lock** (remembers "Nth audio track"
///   per season across episodes and restarts without trusting inconsistent language tags/indices)
/// - Playback speed, subtitle size, and the subtitle picked per series (or movie)
/// - Danmaku switch and looks
/// - Per-library sort and filter memory
/// - Per-account search history
/// - Per-account notices of what has come into the library
/// - The account's preferences while they are locked on this device
/// - Ends of playbacks the server has not been told yet
public actor OSMPlaybackPreferencesStore {
    private let defaults: UserDefaults
    private let skipModeKey = "osm.ios.pref.skipMode.v1"
    private let audioOrdinalMapKey = "osm.ios.pref.seasonAudioOrdinal.v1"
    private let playbackRateKey = "osm.ios.pref.playbackRate.v1"
    private let subtitleScaleKey = "osm.ios.pref.subtitleScale.v1"
    private let usesOriginalSubtitleStyleKey = "osm.ios.pref.usesOriginalSubtitleStyle.v1"
    private let subtitleChoiceMapKey = "osm.ios.pref.subtitleChoice.v1"
    private let danmakuSettingsKey = "osm.ios.pref.danmakuSettings.v1"
    private let danmakuSwitchKey = "osm.ios.pref.danmakuSwitch.v1"
    private let librarySortMapKey = "osm.ios.pref.librarySort.v1"
    private let libraryFilterMapKey = "osm.ios.pref.libraryFilter.v1"
    private let searchHistoryKey = "osm.ios.pref.searchHistory.v1"
    private let ingestStateKey = "osm.ios.pref.ingestState.v1"
    private let lockedPreferencesKey = "osm.ios.pref.lockedPreferences.v1"
    private let unsentStopsKey = "osm.ios.pref.unsentStops.v1"

    public init(suiteName: String? = nil) {
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            self.defaults = custom
        } else {
            self.defaults = .standard
        }
    }

    private func storageKey(_ base: String, scope: OSMPreferenceScope) -> String {
        scope == .global ? base : "\(base).\(scope.key)"
    }

    public func skipMode(scope: OSMPreferenceScope = .global) -> OSMSkipMode {
        let key = storageKey(skipModeKey, scope: scope)
        if let raw = defaults.object(forKey: key) as? Int {
            return OSMSkipMode(rawValue: raw) ?? .showButton
        }
        let fallback = defaults.object(forKey: skipModeKey) as? Int ?? 0
        return OSMSkipMode(rawValue: fallback) ?? .showButton
    }

    public func setSkipMode(_ mode: OSMSkipMode, scope: OSMPreferenceScope = .global) {
        defaults.set(mode.rawValue, forKey: storageKey(skipModeKey, scope: scope))
    }

    // MARK: - Playback Speed & Subtitles

    public func playbackRate(scope: OSMPreferenceScope = .global) -> Float {
        defaults.object(forKey: storageKey(playbackRateKey, scope: scope)) as? Float ?? 1
    }

    public func setPlaybackRate(_ rate: Float, scope: OSMPreferenceScope = .global) {
        defaults.set(rate, forKey: storageKey(playbackRateKey, scope: scope))
    }

    public func subtitleScale(scope: OSMPreferenceScope = .global) -> Double {
        defaults.object(forKey: storageKey(subtitleScaleKey, scope: scope)) as? Double ?? 1
    }

    public func setSubtitleScale(_ scale: Double, scope: OSMPreferenceScope = .global) {
        defaults.set(scale, forKey: storageKey(subtitleScaleKey, scope: scope))
    }

    /// Whether ASS subtitles look the way their author made them.
    public func usesOriginalSubtitleStyle(scope: OSMPreferenceScope = .global) -> Bool {
        defaults.object(forKey: storageKey(usesOriginalSubtitleStyleKey, scope: scope)) as? Bool ?? true
    }

    public func setUsesOriginalSubtitleStyle(_ usesOriginal: Bool, scope: OSMPreferenceScope = .global) {
        defaults.set(usesOriginal, forKey: storageKey(usesOriginalSubtitleStyleKey, scope: scope))
    }

    /// `titleId` is the series for episodes, otherwise the item itself.
    public func subtitleChoice(titleId: String, scope: OSMPreferenceScope = .global) -> OSMSubtitleChoice? {
        subtitleChoices(scope: scope)[titleId]
    }

    /// `nil` goes back to the server's default.
    public func setSubtitleChoice(_ choice: OSMSubtitleChoice?, titleId: String, scope: OSMPreferenceScope = .global) {
        var map = subtitleChoices(scope: scope)
        map[titleId] = choice
        saveCodable(map, forKey: storageKey(subtitleChoiceMapKey, scope: scope))
    }

    private func subtitleChoices(scope: OSMPreferenceScope) -> [String: OSMSubtitleChoice] {
        defaults.data(forKey: storageKey(subtitleChoiceMapKey, scope: scope))
            .flatMap { try? JSONDecoder().decode([String: OSMSubtitleChoice].self, from: $0) } ?? [:]
    }

    // MARK: - Danmaku

    public func danmakuSettings(scope: OSMPreferenceScope = .global) -> OSMDanmakuSettings {
        loadCodable(forKey: storageKey(danmakuSettingsKey, scope: scope)) ?? OSMDanmakuSettings()
    }

    public func setDanmakuSettings(_ settings: OSMDanmakuSettings, scope: OSMPreferenceScope = .global) {
        saveCodable(settings, forKey: storageKey(danmakuSettingsKey, scope: scope))
    }

    public func danmakuSwitch(scope: OSMPreferenceScope = .global) -> OSMDanmakuSwitch {
        loadCodable(forKey: storageKey(danmakuSwitchKey, scope: scope)) ?? OSMDanmakuSwitch()
    }

    public func setDanmakuSwitch(_ value: OSMDanmakuSwitch, scope: OSMPreferenceScope = .global) {
        saveCodable(value, forKey: storageKey(danmakuSwitchKey, scope: scope))
    }

    // MARK: - Per-Season Audio Track Ordinal Lock (from `etkn-tv`)

    private func seasonKey(seriesId: String, seasonNumber: Int) -> String {
        "\(seriesId)#S\(seasonNumber)"
    }

    public func lockedAudioOrdinal(
        seriesId: String,
        seasonNumber: Int,
        scope: OSMPreferenceScope = .global
    ) -> Int? {
        let map = loadIntMap(forKey: storageKey(audioOrdinalMapKey, scope: scope))
        return map[seasonKey(seriesId: seriesId, seasonNumber: seasonNumber)]
    }

    public func lockAudioOrdinal(
        _ ordinal: Int,
        seriesId: String,
        seasonNumber: Int,
        scope: OSMPreferenceScope = .global
    ) {
        guard ordinal >= 0 else { return }
        let key = storageKey(audioOrdinalMapKey, scope: scope)
        var map = loadIntMap(forKey: key)
        map[seasonKey(seriesId: seriesId, seasonNumber: seasonNumber)] = ordinal
        saveCodable(map, forKey: key)
    }

    public func clearAudioOrdinalLock(
        seriesId: String,
        seasonNumber: Int,
        scope: OSMPreferenceScope = .global
    ) {
        let key = storageKey(audioOrdinalMapKey, scope: scope)
        var map = loadIntMap(forKey: key)
        map.removeValue(forKey: seasonKey(seriesId: seriesId, seasonNumber: seasonNumber))
        saveCodable(map, forKey: key)
    }

    /// Resolves the audio stream index to play for an episode, honoring any active
    /// season ordinal lock before falling back to the server's default stream.
    public func resolveAudioStreamIndex(
        source: OSMMediaSource,
        seriesId: String?,
        seasonNumber: Int?,
        scope: OSMPreferenceScope = .global
    ) -> (streamIndex: Int?, lockedOrdinalMissing: Bool) {
        let audioStreams = source.audioStreams
        guard !audioStreams.isEmpty else { return (nil, false) }

        if let seriesId, !seriesId.isEmpty, let seasonNumber,
           let ordinal = lockedAudioOrdinal(seriesId: seriesId, seasonNumber: seasonNumber, scope: scope) {
            if audioStreams.indices.contains(ordinal) {
                return (audioStreams[ordinal].index, false)
            }
            let fallback = defaultAudioStreamIndex(in: source)
            return (fallback, true)
        }
        return (defaultAudioStreamIndex(in: source), false)
    }

    private func defaultAudioStreamIndex(in source: OSMMediaSource) -> Int? {
        let audioStreams = source.audioStreams
        if let idx = source.defaultAudioStreamIndex, audioStreams.contains(where: { $0.index == idx }) {
            return idx
        }
        return audioStreams.first(where: \.isDefault)?.index ?? audioStreams.first?.index
    }

    // MARK: - Per-Library Sort Persistence

    public func sortPreference(
        for libraryId: String,
        scope: OSMPreferenceScope = .global
    ) -> OSMLibrarySortPreference {
        let key = storageKey(librarySortMapKey, scope: scope)
        guard let data = defaults.data(forKey: key),
              let map = try? JSONDecoder().decode([String: OSMLibrarySortPreference].self, from: data),
              let saved = map[libraryId] else {
            return OSMLibrarySortPreference()
        }
        return saved
    }

    public func setSortPreference(
        _ pref: OSMLibrarySortPreference,
        for libraryId: String,
        scope: OSMPreferenceScope = .global
    ) {
        let key = storageKey(librarySortMapKey, scope: scope)
        var map: [String: OSMLibrarySortPreference] = [:]
        if let data = defaults.data(forKey: key),
           let existing = try? JSONDecoder().decode([String: OSMLibrarySortPreference].self, from: data) {
            map = existing
        }
        map[libraryId] = pref
        saveCodable(map, forKey: key)
    }

    // MARK: - Per-Library Filter Persistence

    public func libraryFilter(for libraryId: String, scope: OSMPreferenceScope = .global) -> OSMLibraryFilter {
        libraryFilters(scope: scope)[libraryId] ?? OSMLibraryFilter()
    }

    public func setLibraryFilter(_ filter: OSMLibraryFilter, for libraryId: String, scope: OSMPreferenceScope = .global) {
        var map = libraryFilters(scope: scope)
        map[libraryId] = filter.activeCount > 0 ? filter : nil
        saveCodable(map, forKey: storageKey(libraryFilterMapKey, scope: scope))
    }

    private func libraryFilters(scope: OSMPreferenceScope) -> [String: OSMLibraryFilter] {
        loadCodable(forKey: storageKey(libraryFilterMapKey, scope: scope)) ?? [:]
    }

    // MARK: - Search History

    public func searchHistory(scope: OSMPreferenceScope = .global) -> [String] {
        defaults.stringArray(forKey: storageKey(searchHistoryKey, scope: scope)) ?? []
    }

    public func recordSearch(_ term: String, scope: OSMPreferenceScope = .global) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = storageKey(searchHistoryKey, scope: scope)
        var list = searchHistory(scope: scope).filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        defaults.set(Array(list.prefix(15)), forKey: key)
    }

    public func clearSearchHistory(scope: OSMPreferenceScope = .global) {
        defaults.removeObject(forKey: storageKey(searchHistoryKey, scope: scope))
    }

    // MARK: - Ingest Notices

    public func ingestState(scope: OSMPreferenceScope) -> OSMIngestState {
        loadCodable(forKey: storageKey(ingestStateKey, scope: scope)) ?? OSMIngestState()
    }

    public func setIngestState(_ state: OSMIngestState, scope: OSMPreferenceScope) {
        saveCodable(state, forKey: storageKey(ingestStateKey, scope: scope))
    }

    // MARK: - Locked Preferences

    public func lockedPreferences(scope: OSMPreferenceScope) -> OSMClientPreferences? {
        loadCodable(forKey: storageKey(lockedPreferencesKey, scope: scope))
    }

    /// `nil` unlocks them.
    public func setLockedPreferences(_ preferences: OSMClientPreferences?, scope: OSMPreferenceScope) {
        let key = storageKey(lockedPreferencesKey, scope: scope)
        if let preferences {
            saveCodable(preferences, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func loadIntMap(forKey key: String) -> [String: Int] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return decoded
    }

    // MARK: - Unsent Playback Reports

    /// By item.
    public func unsentStops(scope: OSMPreferenceScope) -> [String: OSMUnsentStop] {
        loadCodable(forKey: storageKey(unsentStopsKey, scope: scope)) ?? [:]
    }

    public func setUnsentStops(_ stops: [String: OSMUnsentStop], scope: OSMPreferenceScope) {
        saveCodable(stops, forKey: storageKey(unsentStopsKey, scope: scope))
    }

    private func loadCodable<T: Decodable>(forKey key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}
