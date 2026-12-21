import Foundation

public struct OSMLibrarySortPreference: Sendable, Codable, Equatable {
    public let sortBy: String
    public let sortOrder: String

    public init(sortBy: String = "DateCreated", sortOrder: String = "Descending") {
        self.sortBy = sortBy
        self.sortOrder = sortOrder
    }
}

/// Persists user playback preferences including:
/// - Preferred hardware decoding engine (`aether` default, `mpv` for complex anime ASS, `hls` fallback)
/// - Skip intro/commercial/credits behavior
/// - `etkn-tv`-style per-series-season **audio track ordinal lock** (remembers "Nth audio track"
///   per season across episodes and restarts without trusting inconsistent language tags/indices)
/// - Per-library sort memory
public actor OSMPlaybackPreferencesStore {
    private let defaults: UserDefaults
    private let engineKey = "osm.ios.pref.engine.v1"
    private let skipModeKey = "osm.ios.pref.skipMode.v1"
    private let audioOrdinalMapKey = "osm.ios.pref.seasonAudioOrdinal.v1"
    private let librarySortMapKey = "osm.ios.pref.librarySort.v1"
    private let searchHistoryKey = "osm.ios.pref.searchHistory.v1"

    public init(suiteName: String? = nil) {
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            self.defaults = custom
        } else {
            self.defaults = .standard
        }
    }

    public func preferredEngine() -> OSMPlaybackEngineChoice {
        guard let raw = defaults.string(forKey: engineKey),
              let choice = OSMPlaybackEngineChoice(rawValue: raw) else {
            return .aether
        }
        return choice
    }

    public func setPreferredEngine(_ choice: OSMPlaybackEngineChoice) {
        defaults.set(choice.rawValue, forKey: engineKey)
    }

    public func skipMode() -> OSMSkipMode {
        let raw = defaults.object(forKey: skipModeKey) as? Int ?? 0
        return OSMSkipMode(rawValue: raw) ?? .showButton
    }

    public func setSkipMode(_ mode: OSMSkipMode) {
        defaults.set(mode.rawValue, forKey: skipModeKey)
    }

    // MARK: - Per-Season Audio Track Ordinal Lock (from `etkn-tv`)

    private func seasonKey(seriesId: String, seasonNumber: Int) -> String {
        "\(seriesId)#S\(seasonNumber)"
    }

    public func lockedAudioOrdinal(seriesId: String, seasonNumber: Int) -> Int? {
        let map = loadIntMap(forKey: audioOrdinalMapKey)
        return map[seasonKey(seriesId: seriesId, seasonNumber: seasonNumber)]
    }

    public func lockAudioOrdinal(_ ordinal: Int, seriesId: String, seasonNumber: Int) {
        guard ordinal >= 0 else { return }
        var map = loadIntMap(forKey: audioOrdinalMapKey)
        map[seasonKey(seriesId: seriesId, seasonNumber: seasonNumber)] = ordinal
        saveCodable(map, forKey: audioOrdinalMapKey)
    }

    public func clearAudioOrdinalLock(seriesId: String, seasonNumber: Int) {
        var map = loadIntMap(forKey: audioOrdinalMapKey)
        map.removeValue(forKey: seasonKey(seriesId: seriesId, seasonNumber: seasonNumber))
        saveCodable(map, forKey: audioOrdinalMapKey)
    }

    /// Resolves the audio stream index to play for an episode, honoring any active
    /// season ordinal lock before falling back to the server's default stream.
    public func resolveAudioStreamIndex(
        source: OSMMediaSource,
        seriesId: String?,
        seasonNumber: Int?
    ) -> (streamIndex: Int?, lockedOrdinalMissing: Bool) {
        let audioStreams = source.audioStreams
        guard !audioStreams.isEmpty else { return (nil, false) }

        if let seriesId, !seriesId.isEmpty, let seasonNumber,
           let ordinal = lockedAudioOrdinal(seriesId: seriesId, seasonNumber: seasonNumber) {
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

    public func sortPreference(for libraryId: String) -> OSMLibrarySortPreference {
        guard let data = defaults.data(forKey: librarySortMapKey),
              let map = try? JSONDecoder().decode([String: OSMLibrarySortPreference].self, from: data),
              let saved = map[libraryId] else {
            return OSMLibrarySortPreference()
        }
        return saved
    }

    public func setSortPreference(_ pref: OSMLibrarySortPreference, for libraryId: String) {
        var map: [String: OSMLibrarySortPreference] = [:]
        if let data = defaults.data(forKey: librarySortMapKey),
           let existing = try? JSONDecoder().decode([String: OSMLibrarySortPreference].self, from: data) {
            map = existing
        }
        map[libraryId] = pref
        saveCodable(map, forKey: librarySortMapKey)
    }

    // MARK: - Search History

    public func searchHistory() -> [String] {
        defaults.stringArray(forKey: searchHistoryKey) ?? []
    }

    public func recordSearch(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = searchHistory().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        defaults.set(Array(list.prefix(15)), forKey: searchHistoryKey)
    }

    public func clearSearchHistory() {
        defaults.removeObject(forKey: searchHistoryKey)
    }

    private func loadIntMap(forKey key: String) -> [String: Int] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}
