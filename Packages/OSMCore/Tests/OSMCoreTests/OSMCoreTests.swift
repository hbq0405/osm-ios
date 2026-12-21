import Foundation
import Testing
@testable import OSMCore

@Suite("OSMCore Protocol & Logic Tests")
struct OSMCoreTests {

    // MARK: - 1. ServerRoute Cloudflare Redirect Safety (etkn-tv contract)

    @Test("Accepts trusted Cloudflare dynamic-port redirects")
    func trustedCloudflareRedirects() throws {
        let sameHost = try OSMServerRouteResolver.validatedRedirectDestination(
            entry: "https://media.example.com",
            location: "https://media.example.com:23456/api/health"
        )
        #expect(sameHost == "https://media.example.com:23456")

        let directDot = try OSMServerRouteResolver.validatedRedirectDestination(
            entry: "https://media.example.com",
            location: "https://direct.media.example.com:23456/api/health"
        )
        #expect(directDot == "https://direct.media.example.com:23456")

        let directDash = try OSMServerRouteResolver.validatedRedirectDestination(
            entry: "https://media.example.com",
            location: "https://direct-media.example.com:23456/api/health"
        )
        #expect(directDash == "https://direct-media.example.com:23456")
    }

    @Test("Rejects untrusted redirects, HTTP downgrade, query strings, and different domains")
    func rejectsUntrustedRedirects() {
        let badCases: [(String, String)] = [
            ("https://media.example.com", "http://media.example.com:23456/api/health"),
            ("https://media.example.com", "https://evil.example.com:23456/api/health"),
            ("https://media.example.com", "https://direct.media.example.com:23456/login"),
            ("https://media.example.com", "https://direct.media.example.com:23456/api/health?steal=1"),
            ("https://media.example.com", "https://media.example.com:443/api/health")
        ]
        for (entry, loc) in badCases {
            #expect(throws: OSMServerRouteError.self) {
                _ = try OSMServerRouteResolver.validatedRedirectDestination(entry: entry, location: loc)
            }
        }
    }

    @Test("ServerRouteResolver caches endpoint and enforces server identity match")
    func serverRouteCachingAndIdentity() async throws {
        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }
        let counter = Counter()
        let resolver = OSMServerRouteResolver(ttl: 120) { _ in
            await counter.inc()
            return OSMProbedInstance(
                address: "https://direct.media.example.com:23456",
                serverId: "srv-osm-01",
                serverName: "My OSM"
            )
        }
        await resolver.restore(entry: "https://media.example.com", serverId: "srv-osm-01")

        let first = try await resolver.endpoint(for: "https://media.example.com")
        let second = try await resolver.endpoint(for: "https://media.example.com")
        #expect(first == "https://direct.media.example.com:23456")
        #expect(second == "https://direct.media.example.com:23456")
        #expect(await counter.count == 1)

        // Invalidate after failed connection should trigger re-probe
        let third = try await resolver.endpoint(
            for: "https://media.example.com",
            failedTarget: "https://direct.media.example.com:23456"
        )
        #expect(third == "https://direct.media.example.com:23456")
        #expect(await counter.count == 2)
    }

    // MARK: - 2. PlaybackAddress ISO & Same-Origin Rules (etkn-tv contract)

    @Test("Resolves regular stream URL with same-origin enforcement and ISO path with token")
    func playbackAddressResolution() throws {
        let mkv = OSMMediaSource(
            id: "version-10",
            path: "/api/tv/Videos/item-1/stream?MediaSourceId=version-10",
            directStreamUrl: "/api/tv/Videos/item-1/stream?MediaSourceId=version-10&X-Emby-Token=abc",
            container: "mkv"
        )
        let mkvURL = try OSMPlaybackAddressResolver.resolveStreamURL(
            source: mkv,
            serverBaseURL: "https://osm.local:8096/",
            token: "abc",
            userId: "user-1"
        )
        #expect(mkvURL.absoluteString == "https://osm.local:8096/api/tv/Videos/item-1/stream?MediaSourceId=version-10&X-Emby-Token=abc")

        let iso = OSMMediaSource(
            id: "version-20",
            path: "/api/tv/Videos/item-2/stream.iso?MediaSourceId=version-20",
            directStreamUrl: "/api/tv/Videos/item-2/stream?MediaSourceId=version-20",
            container: "iso"
        )
        let isoURL = try OSMPlaybackAddressResolver.resolveStreamURL(
            source: iso,
            serverBaseURL: "https://osm.local:8096",
            token: "tok-9",
            userId: "user-9"
        )
        #expect(isoURL.path == "/api/tv/Videos/item-2/stream.iso")
        #expect(isoURL.absoluteString.contains("X-Emby-Token=tok-9"))
        #expect(isoURL.absoluteString.contains("UserId=user-9"))

        // Reject cross-origin non-ISO stream
        let evil = OSMMediaSource(
            id: "version-99",
            directStreamUrl: "https://attacker.example/stream.mkv",
            container: "mkv"
        )
        #expect(throws: OSMPlaybackAddressError.crossOriginStreamRejected) {
            _ = try OSMPlaybackAddressResolver.resolveStreamURL(
                source: evil,
                serverBaseURL: "https://osm.local:8096",
                token: "tok",
                userId: "u1"
            )
        }
    }

    @Test("Subtitle URL strips UserId and normalizes X-Emby-Token")
    func subtitleURLNormalization() throws {
        let url = try OSMPlaybackAddressResolver.resolveSubtitleURL(
            rawPath: "/api/tv/Videos/item-1/version-1/Subtitles/3/Stream.ass?UserId=old&X-Emby-Token=old",
            serverBaseURL: "https://osm.local:8096",
            token: "fresh-token"
        )
        #expect(!url.absoluteString.contains("UserId="))
        #expect(url.absoluteString.contains("X-Emby-Token=fresh-token"))
    }

    // MARK: - 3. Chapter / Intro / Commercial / Preview Skip Layout (playback.js contract)

    @Test("Merges commercials adjacent to intro and trailing commercials into preview")
    func chapterSkipLayoutMerging() {
        func ticks(_ seconds: Double) -> Int64 { Int64(seconds * 10_000_000) }
        let chapters: [OSMChapterMarker] = [
            .init(markerType: "CommercialStart", startPositionTicks: ticks(10)),
            .init(markerType: "CommercialEnd", startPositionTicks: ticks(28)),
            .init(markerType: "IntroStart", startPositionTicks: ticks(30)),
            .init(markerType: "IntroEnd", startPositionTicks: ticks(120)),
            .init(markerType: "CommercialStart", startPositionTicks: ticks(1200)),
            .init(markerType: "CommercialEnd", startPositionTicks: ticks(1230)),
            .init(markerType: "CommercialStart", startPositionTicks: ticks(2400)),
            .init(markerType: "CommercialEnd", startPositionTicks: ticks(2440)),
            .init(markerType: "CreditsStart", startPositionTicks: ticks(2500))
        ]

        let layout = OSMChapterLayout.resolve(chapters: chapters, duration: 2700)
        // Intro absorbs the ad ending at 28s (2s gap <= 5s)
        #expect(layout.intro?.start == 10)
        #expect(layout.intro?.end == 120)
        // Mid-roll ad stays standalone
        #expect(layout.commercials.count == 1)
        #expect(layout.commercials.first?.start == 1200)
        // Trailing ad at 2400..2440 merges with credits at 2500 into preview
        #expect(layout.tail?.kind == .preview)
        #expect(layout.tail?.start == 2400)

        #expect(layout.activeSegment(at: 15, duration: 2700)?.kind == .intro)
        #expect(layout.activeSegment(at: 1210, duration: 2700)?.kind == .commercial)
        #expect(layout.activeSegment(at: 2450, duration: 2700)?.kind == .preview)
        #expect(layout.activeSegment(at: 500, duration: 2700) == nil)
    }

    // MARK: - 4. Per-Season Audio Track Ordinal Lock (etkn-tv contract)

    @Test("Locks audio track ordinal per series season and detects missing ordinal gracefully")
    func seasonAudioOrdinalLock() async throws {
        let suiteName = "osm.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        await store.lockAudioOrdinal(1, seriesId: "item-500", seasonNumber: 2)

        let jsonTwoTracks = """
        {
          "Id": "version-1",
          "MediaStreams": [
            {"Index": 1, "Type": "Audio", "Codec": "eac3", "Language": "eng", "IsDefault": true},
            {"Index": 4, "Type": "Audio", "Codec": "flac", "Language": "jpn", "IsDefault": false}
          ],
          "DefaultAudioStreamIndex": 1
        }
        """
        let sourceTwo = try JSONDecoder().decode(OSMMediaSource.self, from: Data(jsonTwoTracks.utf8))
        let resolvedTwo = await store.resolveAudioStreamIndex(source: sourceTwo, seriesId: "item-500", seasonNumber: 2)
        #expect(resolvedTwo.streamIndex == 4)
        #expect(resolvedTwo.lockedOrdinalMissing == false)

        let jsonOneTrack = """
        {
          "Id": "version-2",
          "MediaStreams": [
            {"Index": 2, "Type": "Audio", "Codec": "aac", "Language": "chi", "IsDefault": true}
          ],
          "DefaultAudioStreamIndex": 2
        }
        """
        let sourceOne = try JSONDecoder().decode(OSMMediaSource.self, from: Data(jsonOneTrack.utf8))
        let resolvedOne = await store.resolveAudioStreamIndex(source: sourceOne, seriesId: "item-500", seasonNumber: 2)
        #expect(resolvedOne.streamIndex == 2)
        #expect(resolvedOne.lockedOrdinalMissing == true)
    }

    // MARK: - 5. SSE Home Event Parsing & DTO Decoding

    @Test("Parses OSM Home/Events SSE messages")
    func homeEventsParsing() {
        let home = OSMHomeEventsStream.parseEvent(
            event: "home",
            data: #"{"revision":"rev-42"}"#,
            scopedItemId: nil
        )
        #expect(home == .home(revision: "rev-42"))

        let expired = OSMHomeEventsStream.parseEvent(event: "auth-expired", data: "", scopedItemId: nil)
        #expect(expired == .authExpired)

        let detail = OSMHomeEventsStream.parseEvent(
            event: "items",
            data: #"{"ids":["item-1"]}"#,
            scopedItemId: "item-1"
        )
        #expect(detail == .items(rawJSON: #"{"ids":["item-1"]}"#))
    }

    @Test("Decodes real OSM MediaItem & Auth DTO payloads")
    func dtoDecoding() throws {
        let rawAuth = """
        {
          "User": {
            "Id": "u-admin",
            "Name": "Tom",
            "ServerId": "srv-1",
            "PrimaryImageTag": "avatar-tag",
            "Policy": { "IsAdministrator": true, "EnableMediaPlayback": true },
            "TvPermissions": { "CanDiscover": true, "CanRefreshMetadata": true, "CanDeleteMedia": true },
            "HasMusicLibrary": true
          },
          "AccessToken": "tok-xyz",
          "ServerId": "srv-1"
        }
        """
        let auth = try JSONDecoder().decode(OSMAuthResponse.self, from: Data(rawAuth.utf8))
        #expect(auth.user.policy.isAdministrator == true)
        #expect(auth.user.tvPermissions?.canDiscover == true)
        #expect(auth.user.hasMusicLibrary == true)
        #expect(auth.accessToken == "tok-xyz")

        let rawItem = """
        {
          "Id": "item-88",
          "Name": "沙丘2",
          "Type": "Movie",
          "ProductionYear": 2024,
          "DoubanRating": 8.3,
          "RunTimeTicks": 99600000000,
          "ImageTags": { "Primary": "p-hash", "Logo": "l-hash" },
          "BackdropImageTags": ["b-hash"],
          "UserData": { "PlaybackPositionTicks": 24900000000, "IsFavorite": true }
        }
        """
        let item = try JSONDecoder().decode(OSMMediaItem.self, from: Data(rawItem.utf8))
        #expect(item.isPlayable == true)
        #expect(item.primaryRatingText == "8.3")
        #expect(abs(item.playbackProgressFraction - 0.25) < 0.001)
        let img = OSMPlaybackAddressResolver.imageURL(
            serverBaseURL: "https://osm.local:8096",
            token: "tok-xyz",
            item: item,
            type: "Primary",
            maxWidth: 400
        )
        #expect(img?.absoluteString.contains("/api/tv/Items/item-88/Images/Primary") == true)
    }

    // MARK: - 6. Real-Time Subtitle Translation Contract

    @Test("Decodes SubtitleTranslation plan, encodes server_extract request, and decodes cues")
    func subtitleTranslationContract() throws {
        let sourceJSON = """
        {
          "Id": "version-7",
          "Container": "mkv",
          "DefaultSubtitleStreamIndex": -1,
          "MediaStreams": [
            {
              "Index": 2,
              "Type": "Subtitle",
              "Codec": "hdmv_pgs_subtitle",
              "Language": "eng",
              "IsExternal": false
            },
            {
              "Index": 3,
              "Type": "Subtitle",
              "Codec": "SubRip",
              "Language": "chi",
              "IsExternal": true,
              "GeneratedSubtitleId": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
              "DeliveryUrl": "/api/tv/Videos/item-10/version-7/Subtitles/3/Stream.srt?GeneratedSubtitleId=abcdef"
            }
          ],
          "SubtitleTranslation": {
            "Key": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            "SourceIndex": 2,
            "SourceOrdinal": 0,
            "Mode": "translate",
            "Target": "chs",
            "IsBitmap": true,
            "SubtitleOffsetKey": "deadbeef",
            "SubtitleOffsetMs": 500
          }
        }
        """
        let source = try JSONDecoder().decode(OSMMediaSource.self, from: Data(sourceJSON.utf8))
        let plan = try #require(source.subtitleTranslation)
        #expect(plan.key == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        #expect(plan.sourceIndex == 2)
        #expect(plan.sourceOrdinal == 0)
        #expect(plan.isBitmap == true)
        #expect(plan.isConvertMode == false)
        #expect(plan.displayLabel == "实时翻译（简中）")
        #expect(plan.subtitleOffsetMs == 500)
        #expect(source.subtitleStreams.last?.generatedSubtitleId?.hasPrefix("abcdef") == true)

        let convertPlan = OSMSubtitleTranslationPlan(key: "k1", mode: "convert", target: "cht")
        #expect(convertPlan.isConvertMode == true)
        #expect(convertPlan.displayLabel == "繁简转换（繁中）")

        let req = OSMSubtitleTranslationRequest(key: plan.key, position: 12_345, cues: [], serverExtract: true)
        let encoded = try JSONEncoder().encode(req)
        let jsonObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObject["key"] as? String == plan.key)
        #expect(jsonObject["position"] as? Int == 12_345)
        #expect(jsonObject["server_extract"] as? Bool == true)
        #expect((jsonObject["cues"] as? [Any])?.isEmpty == true)

        let respJSON = """
        {
          "Enabled": true,
          "Key": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
          "Complete": false,
          "SourceIndex": 2,
          "SourceOrdinal": 0,
          "Mode": "translate",
          "Target": "chs",
          "IsBitmap": true,
          "Cues": [
            { "start": 1000, "end": 3500, "text": "你好，世界。\\nHello, world.", "source": "Hello, world." }
          ]
        }
        """
        let resp = try JSONDecoder().decode(OSMSubtitleTranslationResponse.self, from: Data(respJSON.utf8))
        #expect(resp.enabled == true)
        #expect(resp.complete == false)
        #expect(resp.isBitmap == true)
        #expect(resp.cues.count == 1)
        #expect(resp.cues[0].start == 1000)
        #expect(resp.cues[0].end == 3500)
        #expect(resp.cues[0].text.contains("你好"))
    }
}
