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

        // The lock outlives an episode without that track and ends only on request.
        #expect(await store.resolveAudioStreamIndex(source: sourceTwo, seriesId: "item-500", seasonNumber: 2).streamIndex == 4)
        await store.clearAudioOrdinalLock(seriesId: "item-500", seasonNumber: 2)
        #expect(await store.resolveAudioStreamIndex(source: sourceTwo, seriesId: "item-500", seasonNumber: 2).streamIndex == 1)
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
        #expect(item.ratings == [OSMRating(source: .douban, text: "8.3")])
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

    @Test("Each score comes from its own field, never from a general one")
    func ratings() throws {
        func ratings(_ fields: String) throws -> [OSMRating] {
            try JSONDecoder().decode(OSMMediaItem.self, from: Data(#"{"Id":"item-1","Type":"Movie",\#(fields)}"#.utf8)).ratings
        }
        #expect(try ratings(#""IMDbRating":7.1,"ImdbRating":8.9,"CriticRating":0"#) == [
            OSMRating(source: .imdb, text: "7.1"), OSMRating(source: .rottenTomato, text: "0%")
        ])
        #expect(try ratings(#""TMDbRating":6.55,"DoubanRating":8,"CriticRating":60,"IMDbRating":null"#) == [
            OSMRating(source: .douban, text: "8.0"), OSMRating(source: .tmdb, text: "6.5"), OSMRating(source: .freshTomato, text: "60%")
        ])
        #expect(try ratings(#""ImdbRating":8.9,"CommunityRating":8.9,"DoubanRating":0"#).isEmpty)
    }

    @Test("Title logo: the item's own, else that of its series")
    func titleLogo() throws {
        func logo(_ fields: String) throws -> String? {
            let item = try JSONDecoder().decode(OSMMediaItem.self, from: Data(#"{"Id":"item-3","Type":"Episode"\#(fields)}"#.utf8))
            return OSMPlaybackAddressResolver.imageURL(
                serverBaseURL: "http://osm.local", token: "t", item: item, type: "Logo", maxWidth: 720
            )?.path
        }
        let series = #","ParentLogoItemId":"item-1","ParentLogoImageTag":"p""#
        #expect(try logo(series) == "/api/tv/Items/item-1/Images/Logo")
        #expect(try logo(series + #","ImageTags":{"Logo":"own"}"#) == "/api/tv/Items/item-3/Images/Logo")
        #expect(try logo("") == nil)
    }

    @Test("A list asks the server again only for changes that move items or that it cannot work out")
    func changesThatNeedReload() throws {
        let items = [try JSONDecoder().decode(OSMMediaItem.self, from: Data(#"{"Id":"item-1","Type":"Series"}"#.utf8))]
        func needsReload(_ id: String, _ action: OSMUserDataChange.Action, sortBy: String = "SortName", status: String = "") -> Bool {
            var filter = OSMLibraryFilter()
            filter.status = status
            return OSMUserDataChange(itemId: id, action: action).needsReload(of: items, sortBy: sortBy, filter: filter)
        }
        #expect(!needsReload("item-1", .favorite(true)))
        #expect(needsReload("item-1", .favorite(false), status: "IsFavorite"))
        #expect(!needsReload("item-1", .played(true)))
        #expect(needsReload("item-1", .played(true), status: "IsUnplayed"))
        #expect(needsReload("item-1", .played(true), sortBy: "DatePlayed"))
        // An episode of the series.
        #expect(needsReload("item-9", .played(true)))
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

    // MARK: - 7. HTTPS Default, Private Host Detection & Origin-Isolated Media Headers

    @Test("Defaults bare hostnames to HTTPS while preserving explicit LAN HTTP")
    func defaultHTTPSAndExplicitHTTP() {
        #expect(OSMURLNormalizer.normalizeBaseURL("media.example.com") == "https://media.example.com")
        #expect(OSMURLNormalizer.normalizeBaseURL("media.example.com:8443/") == "https://media.example.com:8443")
        #expect(OSMURLNormalizer.normalizeBaseURL("http://192.168.1.10:8097/") == "http://192.168.1.10:8097")
        #expect(OSMURLNormalizer.normalizeBaseURL("https://osm.example.com/sub/") == "https://osm.example.com/sub")

        #expect(OSMURLNormalizer.isPrivateOrLocalHost("192.168.1.20") == true)
        #expect(OSMURLNormalizer.isPrivateOrLocalHost("10.0.0.5") == true)
        #expect(OSMURLNormalizer.isPrivateOrLocalHost("100.88.1.2") == true)
        #expect(OSMURLNormalizer.isPrivateOrLocalHost("nas.local") == true)
        #expect(OSMURLNormalizer.isPrivateOrLocalHost("localhost") == true)
        #expect(OSMURLNormalizer.isPrivateOrLocalHost("media.example.com") == false)
    }

    @Test("Enforces strict same-origin redirects and blocks downgrades or port/host changes")
    func sameOriginRedirectValidation() throws {
        let base = try #require(URL(string: "https://media.example.com:8443/api/tv/Users/Me"))
        let sameOriginPath = try #require(URL(string: "https://media.example.com:8443/api/tv/Users/Me/"))
        let downgrade = try #require(URL(string: "http://media.example.com:8443/api/tv/Users/Me"))
        let portChange = try #require(URL(string: "https://media.example.com:9443/api/tv/Users/Me"))
        let crossHost = try #require(URL(string: "https://attacker.example/api/tv/Users/Me"))
        let userInfo = try #require(URL(string: "https://user:pass@media.example.com:8443/api/tv/Users/Me"))

        #expect(OSMURLNormalizer.isTrustedSameOriginRedirect(from: base, to: sameOriginPath) == true)
        #expect(OSMURLNormalizer.isTrustedSameOriginRedirect(from: base, to: downgrade) == false)
        #expect(OSMURLNormalizer.isTrustedSameOriginRedirect(from: base, to: portChange) == false)
        #expect(OSMURLNormalizer.isTrustedSameOriginRedirect(from: base, to: crossHost) == false)
        #expect(OSMURLNormalizer.isTrustedSameOriginRedirect(from: base, to: userInfo) == false)
    }

    @Test("Isolates credentials on external ISO and audio targets while keeping 115-compatible User-Agent")
    func originIsolatedMediaHeaders() throws {
        let identity = OSMClientIdentity(appVersion: "1.0", deviceId: "dev-1", deviceName: "iPhone")
        let serverBase = "https://osm.example.com:8443"

        // 1. Same-origin regular stream -> keeps token & UA
        let regularURL = try #require(URL(string: "https://osm.example.com:8443/api/tv/Videos/1/stream"))
        let regularHeaders = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: regularURL,
            serverBaseURL: serverBase,
            identity: identity,
            token: "secret-tok"
        )
        #expect(regularHeaders["X-Emby-Token"] == "secret-tok")
        #expect(regularHeaders["User-Agent"] == identity.userAgent)

        // 2. Same-origin ISO -> keeps token & UA
        let sameOriginISO = OSMMediaSource(id: "iso-local", path: "/api/tv/Videos/2/disc.iso", container: "iso")
        let sameOriginISOURL = try OSMPlaybackAddressResolver.resolveStreamURL(
            source: sameOriginISO,
            serverBaseURL: serverBase,
            token: "secret-tok",
            userId: "u-1"
        )
        let sameOriginISOHeaders = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: sameOriginISOURL,
            serverBaseURL: serverBase,
            identity: identity,
            token: "secret-tok"
        )
        #expect(sameOriginISOHeaders["X-Emby-Token"] == "secret-tok")
        #expect(sameOriginISOHeaders["User-Agent"] == identity.userAgent)

        // 3. External ISO -> strips X-Emby-Token and device headers, preserves User-Agent
        let externalISO = OSMMediaSource(id: "iso-ext", path: "https://cdn115.example.net/movie.iso", container: "iso")
        let externalISOURL = try OSMPlaybackAddressResolver.resolveStreamURL(
            source: externalISO,
            serverBaseURL: serverBase,
            token: "secret-tok",
            userId: "u-1"
        )
        #expect(!externalISOURL.absoluteString.contains("secret-tok"))
        let externalISOHeaders = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: externalISOURL,
            serverBaseURL: serverBase,
            identity: identity,
            token: "secret-tok"
        )
        #expect(externalISOHeaders["X-Emby-Token"] == nil)
        #expect(externalISOHeaders["X-Emby-Device-Id"] == nil)
        #expect(externalISOHeaders["User-Agent"] == identity.userAgent)
        #expect(externalISOHeaders.count == 1)

        // 4. External audio direct link -> only User-Agent
        let externalAudioURL = try #require(URL(string: "https://cdn.music.example/track.flac"))
        let externalAudioHeaders = OSMPlaybackAddressResolver.mediaRequestHeaders(
            for: externalAudioURL,
            serverBaseURL: serverBase,
            identity: identity,
            token: "secret-tok"
        )
        #expect(externalAudioHeaders["X-Emby-Token"] == nil)
        #expect(externalAudioHeaders["User-Agent"] == identity.userAgent)
    }

    // MARK: - 8. Credentialed Redirect Blocking & Dynamic Endpoint Change Propagation

    @Test("Blocks cross-origin and HTTP downgrade redirects on credentialed API and browser-session requests")
    func blocksUntrustedCredentialedRedirects() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRedirectURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        let identity = OSMClientIdentity(appVersion: "1.0", deviceId: "dev-redirect", deviceName: "iPhone")

        MockRedirectURLProtocol.reset()
        MockRedirectURLProtocol.handler = { request in
            let url = try #require(request.url)
            if url.host == "evil.example.com" || url.scheme == "http" {
                Issue.record("Credentials leaked to untrusted redirect target: \(url.absoluteString)")
            }
            if url.path.contains("/AuthenticateByName") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": "http://osm.example.com/api/tv/Users/AuthenticateByName"]
                )!
                return (resp, Data())
            }
            if url.path.contains("/browser-session") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: nil,
                    headerFields: ["Location": "https://evil.example.com/steal"]
                )!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": "https://osm.example.com:9999/api/tv/Users/Me"]
            )!
            return (resp, Data())
        }

        let client = OSMAPIClient(
            serverEntry: "https://osm.example.com",
            identity: identity,
            accessToken: "super-secret-token",
            userId: "u-1",
            session: mockSession
        )

        await #expect(throws: OSMAPIError.self) {
            _ = try await client.authenticate(username: "alice", password: "secret-password")
        }
        await #expect(throws: OSMAPIError.self) {
            _ = try await client.fetchCurrentUser()
        }
        await #expect(throws: OSMAPIError.self) {
            _ = try await client.issueBrowserSessionCookies()
        }

        // Verify none of the untrusted redirect destinations were ever contacted.
        let requestedURLs = MockRedirectURLProtocol.recordedURLs()
        #expect(requestedURLs.allSatisfy { $0.host == "osm.example.com" && $0.scheme == "https" && $0.port == nil })
    }

    @Test("Publishes verified dynamic-port endpoint changes and throttles non-forced invalidation")
    func routeResolverPublishesEndpointChangesAndThrottles() async throws {
        actor EndpointTracker {
            var updates: [String] = []
            var port = 23456
            func record(_ ep: String) { updates.append(ep) }
            func nextPort() -> Int {
                let current = port
                port += 1
                return current
            }
        }

        let tracker = EndpointTracker()
        let resolver = OSMServerRouteResolver(
            ttl: 120,
            minReprobeInterval: 10,
            onEndpointChange: { _, newEndpoint in
                Task { await tracker.record(newEndpoint) }
            }
        ) { _ in
            let p = await tracker.nextPort()
            return OSMProbedInstance(
                address: "https://direct.media.example.com:\(p)",
                serverId: "srv-dyn",
                serverName: "Dynamic OSM"
            )
        }

        await resolver.restore(entry: "https://media.example.com", serverId: "srv-dyn")
        let t0 = Date(timeIntervalSince1970: 1_000)
        let first = try await resolver.endpoint(for: "https://media.example.com", now: t0)
        #expect(first == "https://direct.media.example.com:23456")

        // First non-forced invalidation succeeds; immediate second one within 10s is throttled.
        let inv1 = await resolver.invalidate(entry: "https://media.example.com", failedTarget: first, force: false, now: t0.addingTimeInterval(1))
        #expect(inv1 == true)
        let second = try await resolver.endpoint(for: "https://media.example.com", now: t0.addingTimeInterval(2))
        #expect(second == "https://direct.media.example.com:23457")

        let inv2Throttled = await resolver.invalidate(entry: "https://media.example.com", failedTarget: second, force: false, now: t0.addingTimeInterval(4))
        #expect(inv2Throttled == false)

        let inv3AfterWindow = await resolver.invalidate(entry: "https://media.example.com", failedTarget: second, force: false, now: t0.addingTimeInterval(15))
        #expect(inv3AfterWindow == true)

        try? await Task.sleep(for: .milliseconds(30))
        let updates = await tracker.updates
        #expect(updates.contains("https://direct.media.example.com:23456"))
        #expect(updates.contains("https://direct.media.example.com:23457"))
    }

    // MARK: - 9. Session Persistence Semantics & Account-Scoped Preferences

    @Test("Distinguishes keepSignedIn (token-only default), opt-in savePassword, and ephemeral sessions")
    func sessionStorePersistenceModes() async throws {
        let suiteName = "osm.tests.session.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let secrets = InMemorySecretStorage()
        let account = OSMSavedAccount(
            serverEntry: "https://osm.example.com",
            serverId: "srv-1",
            serverName: "Home OSM",
            userId: "user-a",
            username: "Alice"
        )

        // 1. Default keepSignedIn = true, savePassword = false -> persists token only, never password.
        let store1 = OSMSessionStore(suiteName: suiteName, secrets: secrets)
        try await store1.save(
            account: account,
            token: "tok-a",
            password: "raw-password",
            keepSignedIn: true,
            savePassword: false
        )
        let store1Reloaded = OSMSessionStore(suiteName: suiteName, secrets: secrets)
        let restored1 = await store1Reloaded.activeAccount()
        #expect(restored1?.account.id == account.id)
        #expect(restored1?.token == "tok-a")
        #expect(await store1Reloaded.rememberedPassword(for: account) == nil)

        // 2. Opt-in savePassword = true -> persists password in Keychain.
        try await store1Reloaded.save(
            account: account,
            token: "tok-a2",
            password: "raw-password",
            keepSignedIn: true,
            savePassword: true
        )
        #expect(await store1Reloaded.rememberedPassword(for: account) == "raw-password")

        // 3. Ephemeral session (keepSignedIn = false) -> relaunch must NOT restore account, token, or password.
        try await store1Reloaded.save(
            account: account,
            token: "tok-ephemeral",
            password: "raw-password",
            keepSignedIn: false,
            savePassword: true
        )
        let storeAfterRelaunch = OSMSessionStore(suiteName: suiteName, secrets: secrets)
        #expect(await storeAfterRelaunch.activeAccount() == nil)
        #expect(await storeAfterRelaunch.savedAccounts().isEmpty)
        #expect(await storeAfterRelaunch.token(for: account) == nil)
        #expect(await storeAfterRelaunch.rememberedPassword(for: account) == nil)

        // 4. clearToken removes stale token & active ID while retaining account for re-auth guidance.
        try await storeAfterRelaunch.save(
            account: account,
            token: "tok-expired",
            keepSignedIn: true,
            savePassword: false
        )
        await storeAfterRelaunch.clearToken(for: account.id)
        #expect(await storeAfterRelaunch.activeAccount() == nil)
        #expect(await storeAfterRelaunch.token(for: account) == nil)
        #expect(await storeAfterRelaunch.savedAccounts().count == 1)

        // 5. An account that may not be kept stays in the list without anything to sign in with.
        try await storeAfterRelaunch.save(
            account: account, token: "tok-b", password: "raw-password", keepSignedIn: true, savePassword: true
        )
        try await storeAfterRelaunch.save(
            account: account, token: "tok-c", password: "raw-password", keepSignedIn: true, savePassword: true, mayKeep: false
        )
        #expect(await storeAfterRelaunch.activeAccount() == nil)
        #expect(await storeAfterRelaunch.savedAccounts().map(\.id) == [account.id])
        #expect(await storeAfterRelaunch.token(for: account) == nil)
        #expect(await storeAfterRelaunch.rememberedPassword(for: account) == nil)
        #expect(await storeAfterRelaunch.savedServers().map(\.serverEntry) == [account.serverEntry])
        #expect(await storeAfterRelaunch.lastServerEntry() == account.serverEntry)
        #expect(await storeAfterRelaunch.rememberAccountPreference())
        #expect(await storeAfterRelaunch.savePasswordPreference())
    }

    @Test("Private accounts lose the credentials saved by earlier versions but stay in the list")
    func clearsPrivateCredentials() async throws {
        let suiteName = "osm.tests.private.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let store = OSMSessionStore(suiteName: suiteName, secrets: InMemorySecretStorage())
        func account(_ id: String, isPrivate: Bool) -> OSMSavedAccount {
            OSMSavedAccount(
                serverEntry: "https://osm.example.com", serverId: "srv-1", serverName: "Home OSM",
                userId: id, username: id, privateAccount: isPrivate
            )
        }
        let family = account("family", isPrivate: false), hidden = account("hidden", isPrivate: true)
        try await store.save(account: family, token: "tok-f", password: "pw-f", savePassword: true)
        try await store.save(account: hidden, token: "tok-h", password: "pw-h", savePassword: true)

        await store.clearPrivateCredentials()

        #expect(await store.activeAccount() == nil)
        #expect(Set(await store.savedAccounts().map(\.userId)) == ["family", "hidden"])
        #expect(await store.token(for: hidden) == nil)
        #expect(await store.rememberedPassword(for: hidden) == nil)
        #expect(await store.token(for: family) == "tok-f")
        #expect(await store.rememberedPassword(for: family) == "pw-f")
    }

    @Test("Editing a server keeps its accounts signed in under the new address")
    func editServer() async throws {
        let suiteName = "osm.tests.edit.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let secrets = InMemorySecretStorage()
        let store = OSMSessionStore(suiteName: suiteName, secrets: secrets)
        func account(_ entry: String, _ user: String) -> OSMSavedAccount {
            OSMSavedAccount(serverEntry: entry, serverId: "srv-\(entry.suffix(5))", serverName: "旧名", userId: user, username: user)
        }
        let other = account("https://b.example", "u-3")
        let first = account("https://a.example", "u-1")
        let active = account("https://a.example", "u-2")
        try await store.save(account: other, token: "t-3")
        try await store.save(account: first, token: "t-1", password: "test-pw", savePassword: true)
        try await store.save(account: active, token: "t-2")

        let old = try #require(await store.savedServers().first { $0.serverEntry == "https://a.example" })
        let new = OSMSavedServer(serverEntry: "https://a.example:8443/", serverId: old.serverId, serverName: "新名")
        try await store.updateServer(old, to: new)

        #expect(Set(await store.savedServers().map(\.serverEntry)) == ["https://a.example:8443", "https://b.example"])
        let restored = await store.activeAccount()
        #expect(restored?.account.id == "https://a.example:8443::u-2")
        #expect(restored?.account.serverName == "新名")
        #expect(restored?.token == "t-2")
        #expect(await store.token(for: first.moved(to: new)) == "t-1")
        #expect(await store.rememberedPassword(for: first.moved(to: new)) == "test-pw")
        #expect(await store.token(for: first) == nil)
        #expect(await store.token(for: other) == "t-3")
        #expect(await store.lastServerEntry() == "https://a.example:8443")

        let renamed = OSMSavedServer(serverEntry: new.serverEntry, serverId: new.serverId, serverName: "再改")
        try await store.updateServer(new, to: renamed)
        #expect(await store.activeAccount()?.token == "t-2")
        #expect(await store.activeAccount()?.account.serverName == "再改")
    }

    @Test("Partitions search history, library sort, audio track lock, and skip mode by server and user")
    func scopedPreferencesIsolation() async {
        let suiteName = "osm.tests.prefs.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        let scopeA = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "admin")
        let scopeB = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "guest")
        let scopeOtherServer = OSMPreferenceScope(serverId: "srv-2", serverEntry: "https://b.example", userId: "admin")

        await store.recordSearch("沙丘", scope: scopeA)
        await store.recordSearch("柯南", scope: scopeB)
        #expect(await store.searchHistory(scope: scopeA) == ["沙丘"])
        #expect(await store.searchHistory(scope: scopeB) == ["柯南"])
        #expect(await store.searchHistory(scope: scopeOtherServer).isEmpty)

        await store.lockAudioOrdinal(2, seriesId: "series-1", seasonNumber: 1, scope: scopeA)
        await store.lockAudioOrdinal(0, seriesId: "series-1", seasonNumber: 1, scope: scopeOtherServer)
        #expect(await store.lockedAudioOrdinal(seriesId: "series-1", seasonNumber: 1, scope: scopeA) == 2)
        #expect(await store.lockedAudioOrdinal(seriesId: "series-1", seasonNumber: 1, scope: scopeB) == nil)
        #expect(await store.lockedAudioOrdinal(seriesId: "series-1", seasonNumber: 1, scope: scopeOtherServer) == 0)

        await store.setSortPreference(OSMLibrarySortPreference(sortBy: "DoubanRating", sortOrder: "Descending"), for: "lib-1", scope: scopeA)
        #expect(await store.sortPreference(for: "lib-1", scope: scopeA).sortBy == "DoubanRating")
        #expect(await store.sortPreference(for: "lib-1", scope: scopeB).sortBy == "DateCreated")

        await store.setSkipMode(.autoSkip, scope: scopeA)
        await store.setSkipMode(.disabled, scope: scopeB)
        #expect(await store.skipMode(scope: scopeA) == .autoSkip)
        #expect(await store.skipMode(scope: scopeB) == .disabled)
    }

    @Test("Remembers library filters per account and library, next to sort orders saved by earlier versions")
    func libraryFilterMemory() async throws {
        let suiteName = "osm.tests.prefs.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let alice = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "alice")
        let bob = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "bob")

        // Exactly what the previous version stored.
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(Data(#"{"library-1":{"sortBy":"DoubanRating","sortOrder":"Ascending"}}"#.utf8),
                     forKey: "osm.ios.pref.librarySort.v1.srv-1::alice")

        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        #expect(await store.sortPreference(for: "library-1", scope: alice) == .init(sortBy: "DoubanRating", sortOrder: "Ascending"))
        #expect(await store.libraryFilter(for: "library-1", scope: alice).activeCount == 0)

        var filter = OSMLibraryFilter()
        filter.status = "IsUnplayed"
        filter.genres = ["剧情", "喜剧"]
        filter.years = ["2020"]
        #expect(filter.activeCount == 4)
        await store.setLibraryFilter(filter, for: "library-1", scope: alice)

        let relaunched = OSMPlaybackPreferencesStore(suiteName: suiteName)
        #expect(await relaunched.libraryFilter(for: "library-1", scope: alice) == filter)
        #expect(await relaunched.libraryFilter(for: "library-2", scope: alice) == OSMLibraryFilter())
        #expect(await relaunched.libraryFilter(for: "library-1", scope: bob) == OSMLibraryFilter())
        #expect(await relaunched.sortPreference(for: "library-1", scope: alice).sortBy == "DoubanRating")

        await relaunched.setLibraryFilter(OSMLibraryFilter(), for: "library-1", scope: alice)
        #expect(await relaunched.libraryFilter(for: "library-1", scope: alice) == OSMLibraryFilter())
    }

    @Test("Remembers speed, subtitle size and subtitle choice per server and user")
    func scopedPlayerPreferences() async {
        let suiteName = "osm.tests.prefs.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let scopeA = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "admin")
        let scopeB = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "guest")

        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        #expect(await store.playbackRate(scope: scopeA) == 1)
        #expect(await store.subtitleScale(scope: scopeA) == 1)
        await store.setPlaybackRate(1.25, scope: scopeA)
        await store.setSubtitleScale(1.5, scope: scopeA)
        await store.setSubtitleChoice(.track(language: "chi", label: "简体"), titleId: "series-1", scope: scopeA)
        await store.setSubtitleChoice(.off, titleId: "series-2", scope: scopeA)

        let reopened = OSMPlaybackPreferencesStore(suiteName: suiteName)
        #expect(await reopened.playbackRate(scope: scopeA) == 1.25)
        #expect(await reopened.subtitleScale(scope: scopeA) == 1.5)
        #expect(await reopened.subtitleChoice(titleId: "series-1", scope: scopeA) == .track(language: "chi", label: "简体"))
        #expect(await reopened.subtitleChoice(titleId: "series-2", scope: scopeA) == .off)
        #expect(await reopened.playbackRate(scope: scopeB) == 1)
        #expect(await reopened.subtitleScale(scope: scopeB) == 1)
        #expect(await reopened.subtitleChoice(titleId: "series-1", scope: scopeB) == nil)
    }

    // MARK: - Player: Subtitle Choice, Up Next & Gestures

    @Test("Finds the remembered subtitle in another episode, otherwise keeps the server default")
    func subtitleChoiceCarriesOver() throws {
        func source(_ streams: String, defaultIndex: Int, plan: Bool = false) throws -> OSMMediaSource {
            let translation = plan ? #","SubtitleTranslation":{"Key":"k"}"# : ""
            let json = #"{"Id":"v","DefaultSubtitleStreamIndex":\#(defaultIndex),"MediaStreams":[\#(streams)]\#(translation)}"#
            return try JSONDecoder().decode(OSMMediaSource.self, from: Data(json.utf8))
        }
        let subs = #"{"Type":"Subtitle","Index":3,"Language":"eng","DisplayTitle":"English"},{"Type":"Subtitle","Index":5,"Language":"chi","DisplayTitle":"繁体"},{"Type":"Subtitle","Index":4,"Language":"chi","DisplayTitle":"简体"}"#
        let episode = try source(subs, defaultIndex: 3)
        #expect(episode.initialSubtitle(choice: nil) == .stream(index: 3))
        #expect(episode.initialSubtitle(choice: .off) == .off)
        #expect(episode.initialSubtitle(choice: .track(language: "chi", label: "简体")) == .stream(index: 4))
        #expect(episode.initialSubtitle(choice: .track(language: "chi", label: "双语")) == .stream(index: 5))
        #expect(episode.initialSubtitle(choice: .track(language: "jpn", label: "日本語")) == .stream(index: 3))
        #expect(episode.initialSubtitle(choice: .track(language: nil, label: "未知")) == .stream(index: 3))
        #expect(episode.initialSubtitle(choice: .translation) == .stream(index: 3))

        let translated = try source(subs, defaultIndex: -1, plan: true)
        #expect(translated.initialSubtitle(choice: nil) == .translation)
        #expect(translated.initialSubtitle(choice: .off) == .off)
        #expect(try source(subs, defaultIndex: 3, plan: true).initialSubtitle(choice: .translation) == .translation)
        #expect(try source("", defaultIndex: -1).initialSubtitle(choice: nil) == nil)
    }

    @Test("Up next counts down through the credits, can be cancelled and only auto-skip ends early")
    func upNextCountdown() {
        let tail = OSMSkipRegion(kind: .credits, label: "片尾", start: 1100, end: 1200)
        func status(_ countdown: inout OSMUpNextCountdown, _ position: Double, _ mode: OSMSkipMode, tail: OSMSkipRegion? = tail) -> OSMUpNextCountdown.Status {
            countdown.update(position: position, duration: 1200, tail: tail, skipMode: mode)
        }

        var button = OSMUpNextCountdown()
        #expect(status(&button, 1099, .showButton) == .hidden)
        #expect(status(&button, 1100, .showButton) == .counting(100))
        #expect(status(&button, 1200, .showButton) == .counting(0))
        #expect(status(&button, 1145, .showButton) == .counting(55))
        button.cancel()
        #expect(status(&button, 1150, .showButton) == .hidden)
        #expect(button.isCancelled)
        // Credits the server moves to a later point do not bring it back.
        let later = OSMSkipRegion(kind: .credits, label: "片尾", start: 1170, end: 1200)
        #expect(status(&button, 1160, .showButton, tail: later) == .hidden)
        #expect(status(&button, 1170, .showButton, tail: later) == .hidden)
        #expect(button.isCancelled)
        // Going back before the credits offers it again.
        #expect(status(&button, 900, .showButton) == .hidden)
        #expect(!button.isCancelled)

        var auto = OSMUpNextCountdown()
        #expect(status(&auto, 1100, .autoSkip) == .counting(10))
        #expect(status(&auto, 1106, .autoSkip) == .counting(4))
        // Seeking further into the credits restarts the delay instead of moving on at once.
        auto.didSeek()
        #expect(status(&auto, 1150, .autoSkip) == .counting(10))
        #expect(status(&auto, 1160, .autoSkip) == .advance)
        // Too close to the end for the delay: the end of the file moves on.
        auto.didSeek()
        #expect(status(&auto, 1195, .autoSkip) == .counting(5))
        #expect(status(&auto, 1200, .autoSkip) == .counting(0))

        // Without a usable credits marker it only shows for the last seconds.
        var plain = OSMUpNextCountdown()
        #expect(status(&plain, 1180, .autoSkip, tail: nil) == .hidden)
        #expect(status(&plain, 1190, .autoSkip, tail: nil) == .counting(10))
        var disabled = OSMUpNextCountdown()
        #expect(status(&disabled, 1150, .disabled) == .hidden)
        #expect(status(&disabled, 1190, .disabled) == .counting(10))
        #expect(disabled.update(position: 0, duration: 0, tail: nil, skipMode: .showButton) == .hidden)
    }

    @Test("Auto-skip leaves a part once, even if the server corrects it later")
    func autoSkipHistory() {
        func ad(_ start: Double, _ end: Double) -> OSMSkipRegion {
            OSMSkipRegion(kind: .commercial, label: "广告", start: start, end: end)
        }
        var history = OSMAutoSkipHistory()
        func skips(_ region: OSMSkipRegion, at position: Double) -> Bool { history.shouldSkip(region, at: position) }
        #expect(skips(ad(100, 130), at: 100))
        // Going back into it, with the same or with slightly different borders.
        #expect(!skips(ad(100, 130), at: 110))
        #expect(!skips(ad(98.5, 131), at: 98.5))
        #expect(!skips(ad(98.5, 131), at: 130.4))
        // Found meanwhile: a commercial right behind it, which makes one region of both, and one elsewhere.
        #expect(skips(ad(100, 160), at: 130))
        #expect(skips(ad(600, 630), at: 615))
        #expect(!skips(ad(600, 630), at: 600))
        #expect(skips(OSMSkipRegion(kind: .intro, label: "片头", start: 100, end: 130), at: 100))
    }

    @Test("Subtitles go by their own title, audio tracks by the display title")
    func trackLabels() throws {
        let source = try JSONDecoder().decode(OSMMediaSource.self, from: Data(#"""
        {"Id":"v","MediaStreams":[
          {"Index":1,"Type":"Audio","Title":"国语","DisplayTitle":"国语 (DTS-HD MA 5.1)"},
          {"Index":2,"Type":"Subtitle","Language":"chi","Title":"中文简体","DisplayTitle":"中文简体 (SUBRIP)"},
          {"Index":3,"Type":"Subtitle","Language":"chi","Title":"中文简体特效（公映·国语）","DisplayTitle":"中文简体 (PGSSUB)"},
          {"Index":4,"Type":"Subtitle","Language":"eng","Title":"","DisplayTitle":"英文 (SUBRIP)"}]}
        """#.utf8))
        #expect(source.audioStreams.map(\.formattedLabel) == ["国语 (DTS-HD MA 5.1)"])
        #expect(source.subtitleStreams.map(\.formattedLabel) == ["中文简体", "中文简体特效（公映·国语）", "英文 (SUBRIP)"])
        #expect(source.initialSubtitle(choice: .track(language: "chi", label: "中文简体特效（公映·国语）")) == .stream(index: 3))
        // Remembered by an older version of the app.
        #expect(source.initialSubtitle(choice: .track(language: "chi", label: "中文简体 (PGSSUB)")) == .stream(index: 3))
    }

    @Test("Each subtitle has its own saved delay, and none without a key from the server")
    func subtitleOffsets() throws {
        func source(_ id: String, second: String = "外挂", key: String = "b") throws -> OSMMediaSource {
            try JSONDecoder().decode(OSMMediaSource.self, from: Data("""
            {"Id":"\(id)","MediaStreams":[
              {"Index":2,"Type":"Subtitle","DisplayTitle":"内嵌","SubtitleOffsetKey":"a","SubtitleOffsetMs":500},
              {"Index":3,"Type":"Subtitle","DisplayTitle":"\(second)","IsExternal":true,"SubtitleOffsetKey":"\(key)"},
              {"Index":4,"Type":"Subtitle","DisplayTitle":"旧服务器"}],
             "SubtitleTranslation":{"Key":"t","SubtitleOffsetKey":"c","SubtitleOffsetMs":-300}}
            """.utf8))
        }
        let old = try source("v1")
        var offsets = OSMSubtitleOffsets(source: old)
        #expect(offsets.milliseconds(for: .stream(index: 2)) == 500)
        #expect(offsets.milliseconds(for: .stream(index: 3)) == 0)
        #expect(offsets.milliseconds(for: .translation) == -300)
        #expect(offsets.key(for: .stream(index: 4)) == nil)
        #expect(offsets.key(for: .off) == nil)

        offsets.update(["b": 200, "other": 900])
        #expect(offsets.milliseconds(for: .stream(index: 2)) == 500)
        #expect(offsets.milliseconds(for: .stream(index: 3)) == 200)

        // Changed file, same subtitle: the new key counts. Another subtitle under the same number: none does.
        #expect(OSMSubtitleOffsets(source: try source("v1", key: "b2"), replacing: old).key(for: .stream(index: 3)) == "b2")
        let replaced = OSMSubtitleOffsets(source: try source("v1", second: "另一条", key: "x"), replacing: old)
        #expect(replaced.key(for: .stream(index: 3)) == nil)
        #expect(replaced.key(for: .stream(index: 2)) == "a")
    }

    @Test("Side double taps seek and accumulate, middle double tap toggles playback")
    func tapInterpretation() {
        var taps = OSMPlayerTapInterpreter()
        #expect(taps.tap(.right, at: 0) == .awaitSecondTap)
        #expect(taps.tap(.right, at: 0.2) == .seek(forward: true, count: 1))
        #expect(taps.tap(.right, at: 0.8) == .seek(forward: true, count: 2))
        #expect(taps.tap(.right, at: 1.0) == .seek(forward: true, count: 3))
        // Another side or a pause starts over.
        #expect(taps.tap(.left, at: 1.1) == .awaitSecondTap)
        #expect(taps.tap(.left, at: 1.3) == .seek(forward: false, count: 1))
        #expect(taps.tap(.left, at: 2.5) == .awaitSecondTap)
        #expect(taps.tap(.left, at: 2.9) == .awaitSecondTap)
        #expect(taps.tap(.center, at: 3.0) == .awaitSecondTap)
        #expect(taps.tap(.center, at: 3.2) == .togglePlayback)
        #expect(taps.tap(.center, at: 3.4) == .awaitSecondTap)
    }

    // MARK: - 10. Browsing Continuity: Playback Target, User State & Image Cache Isolation

    @Test("Zoomed picture stays centred or covers the screen and never shows more than its own bars")
    func videoZoomGeometry() {
        // 16:9 in a portrait phone: bars above and below.
        let portrait = OSMVideoZoomGeometry(container: CGSize(width: 400, height: 900), video: CGSize(width: 1920, height: 1080))
        #expect(portrait.fitted == CGRect(x: 0, y: 337.5, width: 400, height: 225))
        #expect(portrait.fillScale == 4)
        #expect(portrait.maximumScale == 5)

        // Not tall enough yet: free sideways, centred vertically whatever is asked for.
        let twice = portrait.pictureRect(offset: portrait.offset(center: CGPoint(x: 0, y: 0), scale: 2), scale: 2)
        #expect(twice.minX == 0)
        #expect(twice.midY == 450)

        // Past filling: every corner stops exactly at the screen edge.
        for corner in [CGPoint(x: -1, y: -1), CGPoint(x: 2, y: 2)] {
            let rect = portrait.pictureRect(offset: portrait.offset(center: corner, scale: 5), scale: 5)
            #expect(corner.x < 0 ? rect.minX == 0 && rect.minY == 0 : rect.maxX == 400 && rect.maxY == 900)
        }

        // Below the original size it shrinks around the middle.
        #expect(portrait.inset(scale: 0.5) == CGSize(width: 100, height: 225))

        // Rotation keeps the visible part where the edges allow it.
        let landscape = OSMVideoZoomGeometry(container: CGSize(width: 900, height: 400), video: CGSize(width: 1920, height: 1080))
        let center = CGPoint(x: 0.6, y: 0.45)
        let kept = landscape.center(offset: landscape.offset(center: center, scale: 3), scale: 3)
        #expect(abs(kept.x - center.x) < 0.001 && abs(kept.y - center.y) < 0.001)

        #expect(portrait.settledScale(0.7) == 1)
        #expect(portrait.settledScale(1.02) == 1)
        #expect(portrait.settledScale(2.3) == 2.3)
        #expect(portrait.settledScale(3.9) == 4)
        #expect(portrait.settledScale(9) == 5)
        // A very wide film needs more than the usual maximum to fill a portrait screen.
        let wide = OSMVideoZoomGeometry(container: CGSize(width: 400, height: 900), video: CGSize(width: 2390, height: 1000))
        #expect(wide.maximumScale == wide.fillScale && wide.fillScale > 5)
    }

    @Test("Bars inside a 16:9 video leave the screen until its 2.4:1 picture is as wide as the screen")
    func videoZoomBlackBars() {
        let video = CGSize(width: 1920, height: 1080)
        let landscape = OSMVideoZoomGeometry(container: CGSize(width: 874, height: 402), video: video, pictureHeight: 800.0 / 1080)
        let rest = landscape.restScale
        let rect = landscape.pictureRect(offset: landscape.offset(center: CGPoint(x: 0.5, y: 0.5), scale: rest), scale: rest)
        #expect(abs(rect.minX) < 0.01 && abs(rect.width - 874) < 0.01 && abs(rect.midY - 201) < 0.01)
        #expect(landscape.settledScale(1) == rest)
        // Filling covers the screen with picture, not with bars, and moving does not reach the bars either.
        let fill = landscape.fillScale
        #expect(abs(fill * landscape.fitted.height * 800 / 1080 - 402) < 0.01)
        let top = landscape.pictureRect(offset: landscape.offset(center: .zero, scale: fill), scale: fill)
        #expect(abs(top.minY + top.height * 140 / 1080) < 0.01)

        // Upright the picture is as wide as the screen already.
        #expect(OSMVideoZoomGeometry(container: CGSize(width: 402, height: 874), video: video, pictureHeight: 800.0 / 1080).restScale == 1)
    }

    @Test("Buttons sit below the subtitles where they fit and above them otherwise")
    func subtitleStrip() {
        func strip(_ width: CGFloat, _ height: CGFloat, bottomPadding: CGFloat, scale: Double = 1) -> OSMSubtitleStrip {
            let size = CGSize(width: width, height: height)
            let picture = OSMVideoZoomGeometry(container: size, video: CGSize(width: 1920, height: 1080)).fitted
            return OSMSubtitleStrip(container: size, picture: picture, bottomPadding: bottomPadding, scale: scale)
        }
        // Tall phone, controls shown (173 + 34): a button fits between subtitles and controls, a card does not.
        let tall = strip(402, 874, bottomPadding: 207)
        #expect(tall.clearance(height: 40, preferred: 207) == 207)
        let card = tall.clearance(height: 106, preferred: 207)
        #expect(874 - card <= tall.top)
        // Controls hidden: room for both.
        #expect(strip(402, 874, bottomPadding: 24).clearance(height: 106, preferred: 72) == 72)

        // Small phone, controls shown: not even the button fits.
        let small = strip(375, 667, bottomPadding: 173)
        #expect(667 - small.clearance(height: 40, preferred: 173) <= small.top)

        // Landscape: subtitles are at the very bottom, so always above, and higher for larger text.
        let wide = strip(874, 402, bottomPadding: 24)
        let large = strip(874, 402, bottomPadding: 24, scale: 1.5)
        #expect(402 - wide.clearance(height: 40, preferred: 59) <= wide.top)
        #expect(large.clearance(height: 40, preferred: 59) > wide.clearance(height: 40, preferred: 59))
    }

    @Test("Image cache keys drop token, host and port but stay isolated per server and user")
    func imageCacheKeyIsolation() throws {
        let alice = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "alice")
        let bob = OSMPreferenceScope(serverId: "srv-1", serverEntry: "https://a.example", userId: "bob")
        let otherServer = OSMPreferenceScope(serverId: "srv-2", serverEntry: "https://a.example", userId: "alice")
        let item = try decodeItem(#"{"Id":"item-1","Name":"A","Type":"Movie","ImageTags":{"Primary":"t1"}}"#)

        func posterKey(_ base: String, _ token: String, _ scope: OSMPreferenceScope, maxWidth: Int = 360) throws -> String {
            let url = try #require(OSMPlaybackAddressResolver.imageURL(serverBaseURL: base, token: token, item: item, maxWidth: maxWidth))
            return try #require(OSMImageCacheKey.make(url: url, scope: scope))
        }
        let key = try posterKey("https://media.example.com", "secret-token", alice)
        #expect(!key.contains("secret-token"))
        #expect(!key.contains("media.example.com"))
        // Token renewal and Cloudflare dynamic ports must keep hitting the same entry.
        #expect(try posterKey("https://direct.media.example.com:23456", "new-token", alice) == key)
        #expect(try posterKey("https://media.example.com", "secret-token", bob) != key)
        #expect(try posterKey("https://media.example.com", "secret-token", otherServer) != key)
        #expect(try posterKey("https://media.example.com", "secret-token", alice, maxWidth: 640) != key)

        // Photos authenticate with `api_key` instead of `X-Emby-Token`.
        let photo = try #require(OSMPlaybackAddressResolver.photoImageURL(
            serverBaseURL: "https://media.example.com", token: "secret-token", userId: "alice", photoId: 7, size: .small
        ))
        let photoKey = try #require(OSMImageCacheKey.make(url: photo, scope: alice))
        #expect(!photoKey.contains("secret-token"))
        #expect(OSMImageCacheKey.make(url: photo, scope: bob) != photoKey)

        // Without an account scope the image must not be cached at all.
        #expect(OSMImageCacheKey.make(url: photo, scope: .global) == nil)
    }

    @Test("Default season follows the playback target and skips an already watched fallback")
    func defaultSeasonSelection() throws {
        func season(_ number: Int, played: Bool) throws -> OSMMediaItem {
            try decodeItem(#"{"Id":"season-\#(number)","Name":"S","Type":"Season","IndexNumber":\#(number),"UserData":{"Played":\#(played)}}"#)
        }
        let seasons = [try season(0, played: false), try season(1, played: true), try season(2, played: false), try season(3, played: false)]
        let inProgress = try decodeItem(#"{"Id":"item-31","Type":"Episode","SeasonId":"season-3","UserData":{"PlaybackPositionTicks":900}}"#)
        let watched = try decodeItem(#"{"Id":"item-11","Type":"Episode","SeasonId":"season-1","UserData":{"Played":true}}"#)

        #expect(OSMSeriesPlayback.defaultSeasonId(target: inProgress, seasons: seasons) == "season-3")
        #expect(OSMSeriesPlayback.defaultSeasonId(target: watched, seasons: seasons) == "season-2")
        #expect(OSMSeriesPlayback.defaultSeasonId(target: nil, seasons: seasons) == "season-2")
        #expect(OSMSeriesPlayback.defaultSeasonId(target: watched, seasons: [seasons[1]]) == "season-1")
        #expect(OSMSeriesPlayback.defaultSeasonId(target: nil, seasons: []) == nil)
    }

    @Test("Applies played, favorite and resume removal locally, cascading played state to children")
    func userDataChanges() throws {
        let series = try decodeItem(#"{"Id":"item-1","Type":"Series","RecursiveItemCount":12,"UserData":{"UnplayedItemCount":3,"IsFavorite":true}}"#)
        let episode = try decodeItem(#"{"Id":"item-9","Type":"Episode","SeriesId":"item-1","SeasonId":"item-2","UserData":{"PlaybackPositionTicks":500,"PlayedPercentage":40}}"#)

        let playedSeries = OSMUserDataChange(itemId: "item-1", action: .played(true))
        #expect(series.applying(playedSeries).userData?.unplayedItemCount == 0)
        #expect(series.applying(playedSeries).userData?.isFavorite == true)
        #expect(episode.applying(playedSeries).userData?.played == true)
        #expect(episode.applying(playedSeries).playbackProgressFraction == 0)
        #expect(series.applying(.init(itemId: "item-1", action: .played(false))).userData?.unplayedItemCount == 12)

        let favorite = episode.applying(.init(itemId: "item-9", action: .favorite(true)))
        #expect(favorite.userData?.isFavorite == true)
        #expect(favorite.userData?.playbackPositionTicks == 500)
        #expect(episode.applying(.init(itemId: "item-1", action: .favorite(true))) == episode)
        #expect(episode.applying(.init(itemId: "item-9", action: .hiddenFromResume)).resumePositionSeconds == 0)

        #expect(series.supportsPlayedState && series.supportsFavorite)
        #expect(try decodeItem(#"{"Id":"virtual-entry-3","Type":"Series"}"#).supportsFavorite == false)
        let song = try decodeItem(#"{"Id":"item-5","Type":"Audio"}"#)
        #expect(!song.supportsPlayedState && song.supportsFavorite)
    }

    @Test("Silent list refresh keeps positions, updates known items and drops removed ones")
    func silentListRefresh() {
        struct Row: Identifiable, Equatable { let id: Int; var tag = "old" }
        func fresh(_ ids: [Int]) -> [Row] { ids.map { Row(id: $0, tag: "new") } }
        let loaded = [1, 2, 3, 4].map { Row(id: $0) }

        // Two new items on top push 3 and 4 out of the re-fetched range: positions must not move.
        #expect(loaded.refreshed(with: fresh([8, 9, 1, 2]), reachedEnd: false).map(\.id) == [1, 2, 3, 4])
        #expect(loaded.refreshed(with: fresh([8, 9, 1, 2]), reachedEnd: false).map(\.tag) == ["new", "new", "old", "old"])
        // 2 no longer matches the filter and 5 moved up into the range.
        #expect(loaded.refreshed(with: fresh([1, 3, 4, 5]), reachedEnd: false).map(\.id) == [1, 3, 4])
        // The last item is gone and the re-fetch reached the end of the list.
        #expect(loaded.refreshed(with: fresh([1, 2, 3]), reachedEnd: true).map(\.id) == [1, 2, 3])
        #expect(loaded.refreshed(with: [], reachedEnd: true).isEmpty)
    }

    private func decodeItem(_ json: String) throws -> OSMMediaItem {
        try JSONDecoder().decode(OSMMediaItem.self, from: Data(json.utf8))
    }
}

@Suite("Danmaku")
struct OSMDanmakuTests {
    private func comments(_ times: Double...) -> [OSMDanmakuComment] {
        times.map { OSMDanmakuComment(time: $0, text: "\($0)") }
    }

    @Test("Loads the window being played, then the next one shortly before it is needed")
    func windows() {
        var timeline = OSMDanmakuTimeline()
        #expect(timeline.missingWindow(at: 130, duration: 300) == 120)
        timeline.insert(comments(200, 125), windowStart: 120)
        #expect(timeline.missingWindow(at: 199, duration: 300) == nil)
        #expect(timeline.missingWindow(at: 201, duration: 300) == 240)
        #expect(timeline.missingWindow(at: 201, duration: 240) == nil)
        // Back at the start after a seek.
        #expect(timeline.missingWindow(at: 0, duration: 300) == 0)
        timeline.insert(comments(3), windowStart: 0)
        timeline.insert(comments(4), windowStart: 0)
        #expect(timeline.comments.map(\.time) == [3, 125, 200])
    }

    @Test("Shows a comment once that two windows contain")
    func overlappingWindows() {
        var timeline = OSMDanmakuTimeline()
        timeline.insert(comments(110, 125), windowStart: 120)
        #expect(timeline.comments.map(\.time) == [110, 125])
        timeline.insert(comments(3, 110), windowStart: 0)
        #expect(timeline.comments.map(\.time) == [3, 110, 125])
    }

    @Test("Hands out each comment once as time goes on")
    func due() {
        var timeline = OSMDanmakuTimeline()
        timeline.insert(comments(0, 1, 1, 2.5), windowStart: 0)
        #expect(timeline.comments(after: -8, through: 0).map(\.time) == [0])
        #expect(timeline.comments(after: 0, through: 1).count == 2)
        #expect(timeline.comments(after: 1, through: 2.4).isEmpty)
        #expect(timeline.comments(after: 2.4, through: 9).count == 1)
        #expect(timeline.comments(after: 5, through: 1).isEmpty)
    }

    @Test("Density keeps a stable share")
    func density() {
        let all = (0..<2000).map { OSMDanmakuComment(time: Double($0) / 7, text: "弹幕 \($0)") }
        let half = all.filter { $0.isShown(density: 0.5) }
        #expect((900...1100).contains(half.count))
        #expect(half == all.filter { $0.isShown(density: 0.5) })
        #expect(all.filter { $0.isShown(density: 0.3) }.allSatisfy { $0.isShown(density: 0.5) })
        #expect(all.allSatisfy { $0.isShown(density: 1) })
    }

    @Test("Settings and the unsynced switch are kept per account")
    func storage() async {
        let suiteName = "osm.tests.danmaku.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        let alice = OSMPreferenceScope(key: "alice")
        var settings = OSMDanmakuSettings()
        settings.speed = 2
        #expect(settings.displayTime == 4)
        await store.setDanmakuSettings(settings, scope: alice)
        await store.setDanmakuSwitch(OSMDanmakuSwitch(isOn: true, isSynced: false), scope: alice)
        #expect(await store.danmakuSettings(scope: alice) == settings)
        #expect(await store.danmakuSwitch(scope: alice) == OSMDanmakuSwitch(isOn: true, isSynced: false))
        #expect(await store.danmakuSettings() == OSMDanmakuSettings())
        #expect(await store.danmakuSwitch() == OSMDanmakuSwitch(isOn: false, isSynced: true))
    }

    @Test("Settings saved before the accent color option existed are kept")
    func olderSettings() throws {
        let old = Data(#"{"fontSize":22,"opacity":0.6,"density":0.4,"area":0.25,"speed":1.5}"#.utf8)
        var expected = OSMDanmakuSettings()
        expected.fontSize = 22
        expected.opacity = 0.6
        expected.density = 0.4
        expected.area = 0.25
        expected.speed = 1.5
        #expect(try JSONDecoder().decode(OSMDanmakuSettings.self, from: old) == expected)
        expected.usesThemeColor = true
        #expect(try JSONDecoder().decode(OSMDanmakuSettings.self, from: JSONEncoder().encode(expected)) == expected)
    }
}

/// Serialized with nothing else touching `MockAPIURLProtocol`, so its shared handler stays deterministic.
@Suite("OSMAPIClient Browsing Endpoints", .serialized)
struct OSMAPIClientBrowsingTests {
    private func makeClient(
        serverEntry: String = "http://127.0.0.1:8096", address: String? = nil
    ) -> OSMAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        return OSMAPIClient(
            serverEntry: serverEntry,
            identity: OSMClientIdentity(appVersion: "1.0", deviceId: "d", deviceName: "iPhone"),
            accessToken: "tok",
            userId: "u-1",
            session: URLSession(configuration: config),
            routeResolver: OSMServerRouteResolver { entry in
                OSMProbedInstance(address: address ?? entry, serverId: "srv-1", serverName: "OSM")
            }
        )
    }

    @Test("PlaybackTarget sends season scope and decodes the single target or an empty result")
    func playbackTarget() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Items":[{"Id":"item-45","Type":"Episode","SeasonId":"item-4"}]}"#)
        let target = try await client.fetchPlaybackTarget(seriesId: "item-1", seasonId: "item-4")
        #expect(target?.id == "item-45")
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/tv/Shows/item-1/PlaybackTarget")
        #expect(request.url?.query?.contains("SeasonId=item-4") == true)

        MockAPIURLProtocol.respond(200, #"{"Items":[]}"#)
        #expect(try await client.fetchPlaybackTarget(seriesId: "item-1") == nil)
        #expect(MockAPIURLProtocol.lastRequest?.url?.query?.contains("SeasonId=") == false)

        MockAPIURLProtocol.respond(503, #"{"detail":"x"}"#)
        await #expect(throws: OSMAPIError.self) { _ = try await client.fetchPlaybackTarget(seriesId: "item-1") }
    }

    // MARK: Episode pages

    /// Episodes `numbers` of a season of `total` as the server pages them.
    private static func episodes(
        _ numbers: ClosedRange<Int>, of total: Int, season: Int = 4, watched: Set<Int> = [], missing: Set<Int> = []
    ) -> (Int, String) {
        let items = numbers.map {
            #"{"Id":"item-\#(season)-\#($0)","Type":"Episode","IndexNumber":\#($0),"IsMissing":\#(missing.contains($0)),"#
                + #""UserData":{"Played":\#(watched.contains($0))}}"#
        }
        return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total),"StartIndex":\#(numbers.lowerBound - 1),"NextStartIndex":\#(numbers.upperBound)}"#)
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 }
    }

    @Test("A long season opens at the episode to continue with, and both neighbours can be loaded")
    func longSeason() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond([Self.episodes(351...390, of: 520)])
        var page = try await client.fetchOpeningEpisodes(seriesId: "item-1", seasonId: "item-4", anchorId: "item-4-351")
        #expect(MockAPIURLProtocol.requests.count == 1)
        let first = try #require(MockAPIURLProtocol.lastRequest)
        #expect(first.url?.path == "/api/tv/Shows/item-1/EpisodePage")
        #expect(Self.query(first)["AnchorId"] == "item-4-351")
        #expect(Self.query(first)["SeasonId"] == "item-4")
        #expect(Self.query(first)["Limit"] == "40")
        #expect(Self.query(first)["StartIndex"] == nil)
        #expect((page.start, page.end, page.total) == (350, 390, 520))
        #expect(page.hasEarlier && page.hasLater)

        MockAPIURLProtocol.respond([Self.episodes(311...350, of: 520), Self.episodes(391...430, of: 520)])
        page.add(try await client.fetchEpisodePage(seriesId: "item-1", seasonId: "item-4", startIndex: 310))
        page.add(try await client.fetchEpisodePage(seriesId: "item-1", seasonId: "item-4", startIndex: page.end))
        #expect(MockAPIURLProtocol.requests.map { Self.query($0)["StartIndex"] } == ["310", "390"])
        #expect(page.items.compactMap(\.indexNumber) == Array(311...430))

        // The same part again, in steps the server allows.
        MockAPIURLProtocol.respond([Self.episodes(311...390, of: 520, watched: [351]), Self.episodes(391...430, of: 520)])
        let latest = try await client.refetchEpisodes(page, seriesId: "item-1", seasonId: "item-4")
        #expect(MockAPIURLProtocol.requests.map { Self.query($0)["Limit"] } == ["80", "40"])
        #expect((latest.start, latest.end) == (310, 430))
        #expect(latest.items.first { $0.indexNumber == 351 }?.userData?.played == true)
    }

    @Test("Short seasons come whole; without an anchor the first unwatched episode decides")
    func openingEpisodes() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond([Self.episodes(8...12, of: 12), Self.episodes(1...7, of: 12)])
        let short = try await client.fetchOpeningEpisodes(seriesId: "item-1", seasonId: "item-4", anchorId: "item-4-8")
        #expect(short.items.compactMap(\.indexNumber) == Array(1...12))
        #expect(!short.hasEarlier && !short.hasLater)

        MockAPIURLProtocol.respond([
            Self.episodes(1...40, of: 200, watched: Set(1...40)),
            Self.episodes(41...120, of: 200, watched: Set(41...60), missing: [61])
        ])
        let unwatched = try await client.fetchOpeningEpisodes(seriesId: "item-1", seasonId: "item-4", anchorId: nil)
        #expect(unwatched.start == 40)
        #expect(unwatched.firstUnwatched?.indexNumber == 62)

        MockAPIURLProtocol.respond([
            Self.episodes(1...40, of: 60, watched: Set(1...40)), Self.episodes(41...60, of: 60, watched: Set(41...60))
        ])
        #expect(try await client.fetchOpeningEpisodes(seriesId: "item-1", seasonId: "item-4", anchorId: nil).start == 0)
    }

    @Test("Servers without episode pages hand out the whole season")
    func episodePageFallback() async throws {
        let client = makeClient()
        let whole = #"{"Items":[{"Id":"a","Type":"Episode"},{"Id":"b","Type":"Episode"}],"TotalRecordCount":2,"StartIndex":0}"#
        MockAPIURLProtocol.respond([(404, "{}"), (200, whole)])
        let page = try await client.fetchOpeningEpisodes(seriesId: "item-1", seasonId: "item-4", anchorId: "b")
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Shows/item-1/Episodes")
        #expect(page.items.map(\.id) == ["a", "b"])
        #expect(!page.hasEarlier && !page.hasLater)

        let episode = try JSONDecoder().decode(OSMMediaItem.self, from: Data(
            #"{"Id":"b","Type":"Episode","SeriesId":"item-1","SeasonId":"item-4"}"#.utf8
        ))
        MockAPIURLProtocol.respond([(404, "{}"), (200, whole)])
        #expect(try await client.fetchPreviousEpisode(of: episode)?.id == "a")

        MockAPIURLProtocol.respond([(503, "{}")])
        await #expect(throws: OSMAPIError.self) {
            _ = try await client.fetchEpisodePage(seriesId: "item-1", seasonId: "item-4")
        }
    }

    @Test("The previous episode skips placeholders and continues in the season before")
    func previousEpisode() async throws {
        let client = makeClient()
        func episode(_ number: Int) throws -> OSMMediaItem {
            try JSONDecoder().decode(OSMMediaItem.self, from: Data(
                #"{"Id":"item-4-\#(number)","Type":"Episode","SeriesId":"item-1","SeasonId":"item-4","IndexNumber":\#(number),"ParentIndexNumber":2}"#.utf8
            ))
        }
        MockAPIURLProtocol.respond([Self.episodes(351...351, of: 520), Self.episodes(341...350, of: 520, missing: [350])])
        #expect(try await client.fetchPreviousEpisode(of: episode(351))?.indexNumber == 349)
        #expect(MockAPIURLProtocol.requests.map { Self.query($0)["Limit"] } == ["1", "10"])

        let seasons = #"{"Items":[{"Id":"item-2","Type":"Season","IndexNumber":0},{"Id":"item-3","Type":"Season","IndexNumber":1},{"Id":"item-4","Type":"Season","IndexNumber":2}]}"#
        MockAPIURLProtocol.respond([
            Self.episodes(1...1, of: 520), (200, seasons), Self.episodes(1...1, of: 12, season: 3),
            Self.episodes(3...12, of: 12, season: 3, missing: [11, 12])
        ])
        #expect(try await client.fetchPreviousEpisode(of: episode(1))?.id == "item-3-10")
        #expect(MockAPIURLProtocol.lastRequest.map(Self.query)?["SeasonId"] == "item-3")
    }

    @Test("Live chapters are asked for by revision")
    func liveChapters() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Revision":3,"Changed":true,"Chapters":[{"MarkerType":"CommercialStart","StartPositionTicks":600000000},{"MarkerType":"CommercialEnd","StartPositionTicks":900000000}]}"#)
        let live = try await client.fetchLiveChapters(itemId: "item-7", mediaSourceId: "version-8", revision: 2)
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.url?.path == "/api/tv/Items/item-7/LiveChapters")
        #expect(Self.query(request) == ["MediaSourceId": "version-8", "rev": "2", "wait": "0"])
        #expect(live.revision == 3 && live.isChanged)
        #expect(OSMChapterLayout.resolve(chapters: live.chapters ?? [], duration: 1200).commercials.map(\.start) == [60])

        MockAPIURLProtocol.respond(200, #"{"Revision":3,"Changed":false}"#)
        #expect(try await client.fetchLiveChapters(itemId: "item-7", mediaSourceId: "version-8", revision: 3).chapters == nil)
    }

    @Test("A subtitle delay is saved under its key, with the translation it was meant for")
    func subtitleOffsetRequests() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"SubtitleKey":"k","OffsetMs":500}"#)
        try await client.saveSubtitleOffset(
            itemId: "item-7", mediaSourceId: "version-8", subtitleKey: "k", milliseconds: 500, translationKey: nil
        )
        let save = try #require(MockAPIURLProtocol.lastRequest)
        #expect(save.httpMethod == "POST")
        #expect(save.url?.path == "/api/tv/Items/item-7/version-8/SubtitleOffsets")
        #expect(save.url?.query == nil)
        #expect(MockAPIURLProtocol.json(of: save) == ["SubtitleKey": "k", "OffsetMs": 500])

        MockAPIURLProtocol.respond(200, #"{"Offsets":{"k":500,"l":0}}"#)
        let offsets = try await client.fetchSubtitleOffsets(itemId: "item-7", mediaSourceId: "version-8", translationKey: "t")
        #expect(offsets == ["k": 500, "l": 0])
        #expect(MockAPIURLProtocol.lastRequest.map(Self.query) == ["TranslationKey": "t"])

        MockAPIURLProtocol.respond(409, #"{"detail":"字幕已变化，请重新选择字幕"}"#)
        await #expect(throws: OSMAPIError.httpError(statusCode: 409, message: "字幕已变化，请重新选择字幕")) {
            try await client.saveSubtitleOffset(
                itemId: "item-7", mediaSourceId: "version-8", subtitleKey: "k", milliseconds: 0, translationKey: nil
            )
        }
    }

    @Test("Photo counts of all libraries come from one request, including empty ones")
    func photoLibraryCounts() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"items":[{"id":7,"name":"家庭照片","count":321},{"id":9,"name":"空","count":0}],"total":2}"#)
        #expect(try await client.fetchPhotoLibraryCounts() == ["library-7": 321, "library-9": 0])
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Users/u-1/Photos/Libraries")
    }

    private static func preferences(revision: Int, skipMode: Int = 0, audio: String = "null") -> String {
        """
        {"revision":\(revision),"skip_mode":\(skipMode),"show_home_libraries":true,"home_carousel":false,"card_size":3,
         "theme_color":"#2dd4bf","glass_opacity":42,"pinned_main_menu":["home"],
         "playback_preferences":{"preferences":{"audio_lang_priority":\(audio),"subtitle_priority":null},
          "global_preferences":{"audio_lang_priority":["chi","original","eng"],"subtitle_priority":["effect","chs"]},
          "hide_watched_latest":true,"show_placeholder_items":false,"show_total_episode_count":false}}
        """
    }

    @Test("Preferences come from the account, and what is not set personally from the server-wide setting")
    func clientPreferences() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, Self.preferences(revision: 4, skipMode: 1))
        let preferences = try await client.fetchClientPreferences()
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Users/Me/ClientPreferences")
        #expect(preferences.skipMode == .autoSkip)
        #expect(preferences.homeCarousel == false)
        #expect(preferences.cardSize == .large)
        #expect(preferences.playback.hideWatchedLatest)
        #expect(preferences.playback.audioPriority.isEmpty)
        #expect(OSMTrackPreference.audio.summary(
            personal: preferences.playback.audioPriority, global: preferences.playback.globalAudioPriority
        ) == "国语 → 原语言 → 英语 · 全局")
    }

    @Test("Administrators are only remembered where the server says so, not when unset or unknown to it")
    func remembersAdmin() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"remember_admin_account":true}"#)
        #expect(try await client.fetchRemembersAdmin())
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Users/Me/AccountPreferences")
        MockAPIURLProtocol.respond(200, #"{"remember_admin_account":null}"#)
        #expect(try await client.fetchRemembersAdmin() == false)
        MockAPIURLProtocol.respond(404, #"{"detail":"Not Found"}"#)
        #expect(try await client.fetchRemembersAdmin() == false)
        MockAPIURLProtocol.respond(503, #"{"detail":"x"}"#)
        await #expect(throws: OSMAPIError.self) { _ = try await client.fetchRemembersAdmin() }

        MockAPIURLProtocol.respond(200, #"{"remember_admin_account":true}"#)
        #expect(try await client.saveRemembersAdmin(true))
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.httpMethod == "PUT")
        #expect(MockAPIURLProtocol.json(of: request) == ["remember_admin_account": true])
    }

    @Test("Saving a preference sends back everything else and starts over when another client was faster")
    func savesClientPreference() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond([
            (200, Self.preferences(revision: 4)),
            (409, #"{"detail":"偏好已在其他设备更新"}"#),
            (200, Self.preferences(revision: 5)),
            (200, Self.preferences(revision: 6, skipMode: 2))
        ])
        let saved = try await client.savePreference(.skipMode(.disabled))
        #expect(saved.skipMode == .disabled)
        let requests = MockAPIURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["GET", "PUT", "GET", "PUT"])
        let body = try #require(MockAPIURLProtocol.json(of: requests[3]))
        #expect(body["revision"] as? Int == 5)
        #expect(body["skip_mode"] as? Int == 2)
        #expect(body["glass_opacity"] as? Int == 42)
        #expect(body["pinned_main_menu"] as? [String] == ["home"])
        #expect(body["home_carousel"] as? Bool == false)

        MockAPIURLProtocol.respond([(200, Self.preferences(revision: 1)), (409, #"{"detail":"冲突"}"#)])
        await #expect(throws: OSMAPIError.self) { _ = try await client.savePreference(.cardSize(.tiny)) }
    }

    @Test("Track priorities are saved on their own, and an empty one follows the server again")
    func savesTrackPriority() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond([(200, "{}"), (200, Self.preferences(revision: 1, audio: #"["jpn"]"#))])
        let saved = try await client.savePreference(.audioPriority(["jpn"]))
        #expect(saved.playback.audioPriority == ["jpn"])
        let request = try #require(MockAPIURLProtocol.requests.first)
        #expect(request.url?.path == "/api/tv/Users/Me/PlaybackPreferences")
        #expect(MockAPIURLProtocol.json(of: request) == ["audio_lang_priority": ["jpn"]])

        MockAPIURLProtocol.respond([(200, "{}"), (200, Self.preferences(revision: 1))])
        _ = try await client.savePreference(.subtitlePriority([]))
        let reset = try #require(MockAPIURLProtocol.requests.first)
        #expect(MockAPIURLProtocol.json(of: reset) == ["subtitle_priority": NSNull()])
    }

    @Test("Locked preferences survive a relaunch and go along with media requests only")
    func lockedPreferences() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, Self.preferences(revision: 1, skipMode: 2, audio: #"["jpn"]"#))
        let preferences = try await client.fetchClientPreferences()
        func header() -> String? {
            MockAPIURLProtocol.lastRequest?.value(forHTTPHeaderField: "X-ETKN-Locked-Preferences")
        }
        #expect(header() == nil)

        let suite = "osm-lock-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let scope = OSMPreferenceScope(serverId: "srv", serverEntry: "", userId: "u-1")
        await OSMPlaybackPreferencesStore(suiteName: suite).setLockedPreferences(preferences, scope: scope)
        let store = OSMPlaybackPreferencesStore(suiteName: suite)
        let locked = await store.lockedPreferences(scope: scope)
        #expect(locked == preferences)
        let other = OSMPreferenceScope(serverId: "srv", serverEntry: "", userId: "u-2")
        #expect(await store.lockedPreferences(scope: other) == nil)

        await client.lockPreferences(locked)
        _ = try await client.fetchClientPreferences()
        let sent = try #require(header())
        let values = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? NSDictionary)
        #expect(values == [
            "audio_lang_priority": ["jpn"], "subtitle_priority": ["effect", "chs"], "hide_watched_latest": true
        ])
        MockAPIURLProtocol.respond(200, #"{"libraries":[]}"#)
        _ = try await client.fetchResumeLibraries()
        #expect(header() == nil)

        await client.lockPreferences(nil)
        await store.setLockedPreferences(nil, scope: scope)
        #expect(await store.lockedPreferences(scope: scope) == nil)
        MockAPIURLProtocol.respond(200, Self.preferences(revision: 1))
        _ = try await client.fetchClientPreferences()
        #expect(header() == nil)
    }

    @Test("Home events arrive as the server sends them, with keepalives in between")
    func homeEventStream() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        let stream = OSMHomeEventsStream(api: makeClient(), session: URLSession(configuration: config))
        MockAPIURLProtocol.respond(200, """
        event: home\ndata: {"revision":"1"}\n\n: keepalive\n\nevent: home\r\ndata: {"revision":"2"}\r\n\r\n\
        event: auth-expired\ndata: {}\n\n
        """)
        var events: [OSMHomeEvent] = []
        for await event in stream.events() { events.append(event) }
        #expect(events == [.home(revision: "1"), .home(revision: "2"), .authExpired])
    }

    @Test("Ingest updates continue after the last cursor and start without one")
    func ingestUpdates() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Items":[],"Cursor":"2026-12-23T01:02:03+00:00|7","Initial":true,"HasMore":false}"#)
        let first = try await client.fetchIngestUpdates(after: nil)
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Users/u-1/IngestUpdates")
        #expect(MockAPIURLProtocol.lastRequest.map(Self.query) == [:])
        _ = try await client.fetchIngestUpdates(after: first.cursor)
        #expect(MockAPIURLProtocol.lastRequest.map(Self.query) == ["After": "2026-12-23T01:02:03+00:00|7"])
        // A bare plus would reach the server as a space and make the cursor invalid.
        #expect(MockAPIURLProtocol.lastRequest?.url?.absoluteString.contains("+") == false)
    }

    @Test("Getting a resource is never sent twice, unless the server could not be reached at all")
    func acquireIsSentOnce() async throws {
        let movie = OSMDiscoveryItem(tmdbId: "603", kind: .movie, title: "黑客帝国")
        // Reached by another address than the one entered, which other requests are then sent to again.
        let client = makeClient(serverEntry: "https://nas.example.com", address: "https://10.0.0.9:8096")
        await client.updateSession(accessToken: "tok", userId: "u-1", serverId: "srv-1")
        MockAPIURLProtocol.respond(200, #"{"items":[{"slug":"a","title":"A"}]}"#)
        let resource = try #require(try await client.fetchResources(from: .re0, for: movie, season: nil).resources.first)

        MockAPIURLProtocol.respond([(URLError.timedOut.rawValue, ""), (202, #"{"workflow_run_id":5,"created":true}"#)])
        await #expect(throws: OSMAPIError.self) { _ = try await client.acquire(resource, for: movie, season: nil) }
        #expect(MockAPIURLProtocol.requests.count == 1)
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.url?.host == "10.0.0.9")
        #expect(request.url?.path == "/api/tv/discover/re0-resources/acquire")
        #expect(Self.query(request) == ["TmdbId": "603", "MediaType": "movie"])

        MockAPIURLProtocol.respond([
            (URLError.cannotConnectToHost.rawValue, ""), (202, #"{"workflow_run_id":5,"created":true}"#)
        ])
        _ = try await client.acquire(resource, for: movie, season: nil)
        #expect(MockAPIURLProtocol.requests.count == 2)

        MockAPIURLProtocol.respond(403, #"{"detail":"会员已过期"}"#)
        await #expect(throws: OSMAPIError.self) { _ = try await client.acquire(resource, for: movie, season: nil) }
    }

    @Test("A stop the server could not be told is delivered later, unless the item was played elsewhere since")
    func unsentStop() async throws {
        let client = makeClient()
        let payload = OSMPlaybackReportPayload(
            itemId: "item-7", mediaSourceId: "file-1", playSessionId: "p", positionSeconds: 754.5, isPaused: true
        )
        MockAPIURLProtocol.respond(URLError.notConnectedToInternet.rawValue, "")
        #expect(await !client.reportPlaybackStopped(payload))
        MockAPIURLProtocol.respond(502, "")
        #expect(await !client.reportPlaybackStopped(payload))
        // Asking again would not change this answer.
        MockAPIURLProtocol.respond(404, "")
        #expect(await client.reportPlaybackStopped(payload))

        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z"))
        let stop = OSMUnsentStop(payload: payload, date: date)
        #expect(stop.resumeSeconds == 754.5)

        MockAPIURLProtocol.respond(URLError.cannotConnectToHost.rawValue, "")
        #expect(await !client.deliver(stop))

        // The last progress report of the same playback is about as old as the stop.
        MockAPIURLProtocol.respond([(200, #"{"UserData":{"LastPlayedDate":"2026-12-24T18:00:30.123456789+08:00"}}"#), (204, "")])
        #expect(await client.deliver(stop))
        #expect(MockAPIURLProtocol.requests.count == 2)
        let report = try #require(MockAPIURLProtocol.lastRequest)
        #expect(report.url?.path.hasSuffix("/Sessions/Playing/Stopped") == true)
        #expect(MockAPIURLProtocol.json(of: report)?["PositionTicks"] as? Int == 7_545_000_000)

        MockAPIURLProtocol.respond(200, #"{"UserData":{"LastPlayedDate":"2026-12-24T11:00:00Z"}}"#)
        #expect(await client.deliver(stop))
        #expect(MockAPIURLProtocol.requests.count == 1)

        let suiteName = "osm.tests.stops.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let store = OSMPlaybackPreferencesStore(suiteName: suiteName)
        let scope = OSMPreferenceScope(serverId: "s", serverEntry: "", userId: "u")
        await store.setUnsentStops(["item-7": stop], scope: scope)
        #expect(await store.unsentStops(scope: scope)["item-7"]?.resumeSeconds == 754.5)
        #expect(await store.unsentStops(scope: OSMPreferenceScope(serverId: "s", serverEntry: "", userId: "other")).isEmpty)
    }

    @Test("Titles missing from the library tell their status apart from their name")
    func placeholderStatus() throws {
        let json = #"{"Id":"virtual-collection-3-603","Name":"黑客帝国 · 待订阅","SubscriptionStatus":"待订阅","IsVirtualItem":true,"Type":"Movie"}"#
        let item = try JSONDecoder().decode(OSMMediaItem.self, from: Data(json.utf8))
        #expect(item.name == "黑客帝国")
        #expect(item.subscriptionStatus == "待订阅")
        #expect(!item.isPlayable)
        #expect(try JSONDecoder().decode(OSMMediaItem.self, from: JSONEncoder().encode(item)) == item)
    }

    @Test("Deleting a version never deletes the whole item, and is not sent twice")
    func deletesOnce() async throws {
        let client = makeClient(serverEntry: "https://nas.example.com", address: "https://10.0.0.9:8096")
        await client.updateSession(accessToken: "tok", userId: "u-1", serverId: "srv-1")
        MockAPIURLProtocol.respond(204, "")
        try await client.deleteItem(itemId: "item-5", sourceId: "version-7")
        #expect(MockAPIURLProtocol.lastRequest?.httpMethod == "DELETE")
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Items/item-5/Versions/7")

        MockAPIURLProtocol.respond([(204, "")])
        await #expect(throws: OSMAPIError.self) { try await client.deleteItem(itemId: "item-5", sourceId: "other") }
        #expect(MockAPIURLProtocol.requests.isEmpty)

        MockAPIURLProtocol.respond([(URLError.timedOut.rawValue, ""), (204, "")])
        await #expect(throws: OSMAPIError.self) { try await client.deleteItem(itemId: "item-5") }
        #expect(MockAPIURLProtocol.requests.map { $0.url?.path } == ["/api/tv/Items/item-5"])
    }

    @Test("A refresh says what to look up and which run to follow")
    func refreshesMetadata() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(202, #"{"submitted":true,"RefreshRunId":41,"downstream_run_id":41}"#)
        let result = try await client.refreshMetadata(itemId: "item-5", action: .images)
        #expect(result.runId == 41)
        #expect(MockAPIURLProtocol.lastRequest.map(Self.query) == ["Action": "replace_images"])
        MockAPIURLProtocol.respond(200, #"{"RefreshRunId":41,"status":"partial","finished":true}"#)
        #expect(try await client.fetchRefreshStatus(itemId: "item-5", runId: 41).status == "partial")
        MockAPIURLProtocol.respond(200, #"{"submitted":false,"reason":"task_already_running","downstream_run_id":7}"#)
        #expect(try await client.refreshMetadata(itemId: "item-5", action: .missing).runId == nil)
    }

    @Test("Hiding a library from Continue Watching keeps the others hidden")
    func resumeLibraries() async throws {
        let client = makeClient()
        let before = #"{"libraries":[{"id":1,"name":"电影","hidden":true},{"id":2,"name":"综艺","hidden":false}]}"#
        let after = #"{"libraries":[{"id":1,"name":"电影","hidden":true},{"id":2,"name":"综艺","hidden":true}]}"#
        MockAPIURLProtocol.respond([(200, before), (200, after)])
        #expect(try await client.setResumeLibrary(id: 2, hidden: true).allSatisfy(\.hidden))
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.httpMethod == "PUT")
        #expect(MockAPIURLProtocol.json(of: request) == ["hidden_library_ids": [1, 2]])
    }

    @Test("A picked quality asks for that size and bitrate, a failed original for the server's own choice")
    func transcodeRequest() async throws {
        #expect(OSMPlaybackQuality.all.map(\.label) == [
            "自动", "原画", "4K · 80 Mbps", "4K · 40 Mbps", "1080p · 20 Mbps", "1080p · 12 Mbps", "1080p · 8 Mbps",
            "1080p · 4 Mbps", "720p · 2 Mbps", "720p · 1 Mbps"
        ])
        let client = makeClient()
        func request(_ quality: OSMPlaybackQuality) -> OSMTranscodeRequest {
            OSMTranscodeRequest(
                mediaSourceId: "version-7", playSessionId: "p-1", quality: quality, positionSeconds: 90,
                audioStreamIndex: 2, embeddedSubtitleIndex: nil
            )
        }
        MockAPIURLProtocol.respond(200, #"""
        {"SessionId":"ab12","DirectStreamUrl":"/api/tv/Transcodes/ab12/master.m3u8?X-Emby-Token=tok","Method":"QSV","MediaSource":{}}
        """#)
        let answer = try await client.requestTranscode(itemId: "item-9", request: request(OSMPlaybackQuality.all[6]))
        #expect(answer.sessionId == "ab12")
        #expect(answer.directStreamUrl == "/api/tv/Transcodes/ab12/master.m3u8?X-Emby-Token=tok")
        let sent = try #require(MockAPIURLProtocol.lastRequest)
        #expect(sent.url?.path == "/api/tv/Items/item-9/Transcode")
        #expect(MockAPIURLProtocol.json(of: sent) == [
            "MediaSourceId": "version-7", "PlaySessionId": "p-1", "Reason": "user_bitrate",
            "Bitrate": 8_000_000, "MaxWidth": 1920, "MaxHeight": 1080, "PositionTicks": 900_000_000,
            "AudioStreamIndex": 2, "SubtitleIndex": -1,
            "H264": [["Width": 3840, "Height": 2160, "FrameRate": 60]]
        ])

        MockAPIURLProtocol.respond(200, #"{"DirectPlay":true,"AssistanceAllowed":false}"#)
        let refused = try await client.requestTranscode(itemId: "item-9", request: request(.auto))
        #expect(refused.directStreamUrl == nil)
        #expect(refused.assistanceAllowed == false)
        let fallback = try #require(MockAPIURLProtocol.lastRequest.flatMap(MockAPIURLProtocol.json))
        #expect(fallback["Reason"] as? String == "decoder_error")
        #expect(fallback["Bitrate"] as? Int == 0)
    }

    @Test("A conversion tells what comes out of it, and an answer without that still plays")
    func transcodeOutput() async throws {
        let decoder = JSONDecoder()
        let answer = try decoder.decode(OSMTranscodeResponse.self, from: Data(#"""
        {"SessionId":"ab12","DirectStreamUrl":"/x","Method":"QSV","MediaSource":{
         "Id":"version-7","Container":"hls","Bitrate":8000000,"MediaStreams":[
          {"Index":0,"Type":"Video","Codec":"h264","Profile":"High","Width":1920,"Height":1080,"BitRate":7408000,
           "VideoRange":"SDR","RealFrameRate":23.976},
          {"Index":2,"Type":"Audio","Codec":"aac","Channels":2,"BitRate":192000}]}}
        """#.utf8))
        let output = try #require(answer.mediaSource)
        #expect(OSMMediaFormat.bitrate(output.bitrate) == "8 Mbps")
        #expect(output.videoStream?.videoSummary == "1920×1080 H.264 High · SDR · 23.98 fps")
        #expect(OSMMediaFormat.bitrate(output.videoStream?.bitRate) == "7.41 Mbps")
        #expect(output.audioStreams.first?.audioSummary == "AAC 立体声")
        #expect(OSMMediaFormat.bitrate(output.audioStreams.first?.bitRate) == "192 kbps")

        let odd = try decoder.decode(OSMTranscodeResponse.self, from: Data(#"""
        {"SessionId":"ab12","DirectStreamUrl":"/x","Method":"QSV","MediaSource":{"Id":7}}
        """#.utf8))
        #expect(odd.directStreamUrl == "/x")
        #expect(odd.mediaSource == nil)
    }

    @Test("Streams of an original are put into words")
    func streamSummaries() throws {
        func stream(_ json: String) throws -> OSMMediaStream {
            try JSONDecoder().decode(OSMMediaStream.self, from: Data(json.utf8))
        }
        #expect(try stream(#"""
        {"Type":"Video","Codec":"hevc","Profile":"Main 10","Width":3840,"Height":2160,"VideoRange":"DolbyVision HDR10",
         "RealFrameRate":"24000/1001"}
        """#).videoSummary == "3840×2160 HEVC Main 10 · Dolby Vision HDR10 · 23.98 fps")
        #expect(try stream(#"{"Type":"Video","Codec":"av1","RealFrameRate":"0/0"}"#).videoSummary == "AV1")
        #expect(try stream(#"{"Type":"Audio","Codec":"dts","Profile":"DTS-HD MA","Channels":6}"#).audioSummary == "DTS-HD MA 5.1")
        #expect(try stream(#"{"Type":"Audio","Codec":"truehd","Channels":8}"#).audioSummary == "TrueHD 7.1")
        #expect(OSMMediaFormat.bitrate(38_240_000) == "38.2 Mbps")
        #expect(OSMMediaFormat.bitrate(80_000_000) == "80 Mbps")
        #expect(OSMMediaFormat.bitrate(0) == nil)
        #expect(OSMMediaFormat.fileSize(0) == nil)
    }

    @Test("The server's advice to convert its own files outside the home network is read and asked for as given")
    func networkLimitedTranscode() async throws {
        let decoder = JSONDecoder()
        let plain = try decoder.decode(OSMMediaSource.self, from: Data(#"{"Id":"version-1"}"#.utf8))
        #expect(!plain.preferAutoTranscode)
        #expect(plain.autoTranscodeReason == nil)
        #expect(plain.autoTranscodeBitrate == nil)
        #expect(plain.autoTranscodeWidth == nil)
        #expect(plain.autoTranscodeHeight == nil)

        let advised = try decoder.decode(OSMMediaSource.self, from: Data(#"""
        {"Id":"version-7","PreferAutoTranscode":true,"AutoTranscodeReason":"network_limit",
         "AutoTranscodeBitrate":4000000,"AutoTranscodeWidth":1920,"AutoTranscodeHeight":1080}
        """#.utf8))
        #expect(advised.preferAutoTranscode)
        #expect(advised.autoTranscodeReason == "network_limit")

        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"DirectPlay":true}"#)
        _ = try await client.requestTranscode(itemId: "item-9", request: OSMTranscodeRequest(
            mediaSourceId: advised.id, playSessionId: "p-1", quality: .auto, positionSeconds: 0,
            audioStreamIndex: 1, embeddedSubtitleIndex: nil, networkLimited: advised
        ))
        let sent = try #require(MockAPIURLProtocol.lastRequest.flatMap(MockAPIURLProtocol.json))
        #expect(sent["Reason"] as? String == "network_limit")
        #expect(sent["Bitrate"] as? Int == 4_000_000)
        #expect(sent["MaxWidth"] as? Int == 1920)
        #expect(sent["MaxHeight"] as? Int == 1080)
    }

    @Test("Lyrics are requested in the way that lets the server search for missing ones")
    func musicLyrics() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"text":"[00:01.00]一","source":"downloaded"}"#)
        #expect(try await client.fetchMusicLyrics(itemId: "item-3", mediaSourceId: "version-4").text == "[00:01.00]一")
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/tv/Music/item-3/Lyrics")
        #expect(request.url?.query == "MediaSourceId=version-4")
    }

    @Test("Library filters are combined into one request and leave out what is not set")
    func libraryFilters() async throws {
        let client = makeClient()
        func query() throws -> [String: String] {
            let url = try #require(MockAPIURLProtocol.lastRequest?.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { "\($0)|\($1)" })
        }
        MockAPIURLProtocol.respond(200, #"{"Items":[],"TotalRecordCount":0}"#)
        var filter = OSMLibraryFilter()
        filter.status = "IsUnplayed"
        filter.genres = ["剧情", "Sci-Fi & Fantasy"]
        filter.tags = ["C+"]
        filter.years = ["2021", "2020"]
        _ = try await client.fetchLibraryItems(parentId: "library-1", sortBy: "Runtime", sortOrder: "Ascending", filter: filter)
        let sent = try query()
        #expect(sent["Filters"] == "IsUnplayed")
        #expect(sent["Genres"] == "Sci-Fi & Fantasy,剧情")
        #expect(sent["Tags"] == "C+")
        #expect(sent["Years"] == "2020,2021")
        #expect(sent["SortBy"] == "Runtime")
        // The server reads a bare "+" as a space.
        #expect(MockAPIURLProtocol.lastRequest?.url?.absoluteString.contains("Tags=C%2B") == true)

        _ = try await client.fetchLibraryItems(parentId: "library-1")
        #expect(try Set(["Filters", "Genres", "Tags", "Years"]).isDisjoint(with: query().keys))
    }

    @Test("Filter choices come from the server; values that cannot be filtered by are left out")
    func libraryFacets() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Genres":["剧情","喜剧"],"Tags":["4K, HDR","漫改"]}"#)
        let facets = try await client.fetchLibraryFacets(parentId: "library-1")
        #expect(facets.genres == ["剧情", "喜剧"])
        #expect(facets.tags == ["漫改"])
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Items/Filters")

        MockAPIURLProtocol.respond(200, #"{"Genres":[],"Tags":null,"Years":["1999","2021","2008"]}"#)
        #expect(try await client.fetchLibraryYears(parentId: "library-1") == ["2021", "2008", "1999"])
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/Items/Filters")
        #expect(MockAPIURLProtocol.lastRequest?.url?.query == "ParentId=library-1")
    }

    @Test("Person page decodes the biography and pages through the works")
    func personPage() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Name":"演员甲","OriginalTitle":"","Overview":"简介","ServerId":"s","Id":"person-7","Type":"Person","PersonType":"Actor","ProviderIds":{"Tmdb":"1"},"UserData":{"Played":false},"ImageTags":{"Primary":"2-7-a"},"PrimaryImageTag":"2-7-a"}"#)
        let person = try await client.fetchPerson(personId: "person-7")
        #expect(person.name == "演员甲" && person.overview == "简介" && !person.isPlayable)
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Persons/person-7")

        MockAPIURLProtocol.respond(200, #"{"Items":[{"Id":"item-1","Name":"片","Type":"Movie"}],"TotalRecordCount":50,"StartIndex":42}"#)
        let page = try await client.fetchPersonItems(personId: "person-7", includeItemTypes: "Movie,Series", startIndex: 42, limit: 42)
        #expect(page.items.map(\.id) == ["item-1"] && page.totalRecordCount == 50)
        let url = try #require(MockAPIURLProtocol.lastRequest?.url)
        #expect(url.path == "/api/tv/Persons/person-7/Items")
        #expect(url.query == "IncludeItemTypes=Movie,Series&StartIndex=42&Limit=42")

        MockAPIURLProtocol.respond(404, #"{"detail":"人物不存在"}"#)
        await #expect(throws: OSMAPIError.httpError(statusCode: 404, message: "人物不存在")) {
            _ = try await client.fetchPerson(personId: "person-8")
        }
    }

    @Test("Portraits need both a person id and an image tag")
    func personPortrait() throws {
        func url(_ json: String) throws -> URL? {
            let person = try JSONDecoder().decode(OSMPersonCredit.self, from: Data(json.utf8))
            return OSMPlaybackAddressResolver.personImageURL(serverBaseURL: "http://nas:8096", token: "tok", person: person, maxWidth: 200)
        }
        let portrait = try #require(try url(#"{"Name":"甲","Id":"person-7","PrimaryImageTag":"2-7-a"}"#))
        #expect(portrait.absoluteString == "http://nas:8096/api/tv/Items/person-7/Images/Primary?tag=2-7-a&maxWidth=200&quality=90&X-Emby-Token=tok")
        #expect(try url(#"{"Name":"甲","Id":"person-7","PrimaryImageTag":null}"#) == nil)
        #expect(try url(#"{"Name":"甲","PrimaryImageTag":"2-7-a"}"#) == nil)
    }

    @Test("NextEpisode decodes the following episode and an empty result after the last one")
    func nextEpisode() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"Items":[{"Id":"item-46","Type":"Episode","SeasonId":"item-5"}]}"#)
        #expect(try await client.fetchNextEpisode(itemId: "item-45")?.id == "item-46")
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Items/item-45/NextEpisode")

        MockAPIURLProtocol.respond(200, #"{"Items":[]}"#)
        #expect(try await client.fetchNextEpisode(itemId: "item-46") == nil)
        MockAPIURLProtocol.respond(503, "")
        await #expect(throws: OSMAPIError.self) { _ = try await client.fetchNextEpisode(itemId: "item-46") }
    }

    @Test("Danmaku asks for one window as the device's own choice and reads milliseconds")
    func danmaku() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"enabled":true,"status":"ready","start":120000,"end":240000,"comments":[{"time":121500,"mode":5,"color":255,"text":"你好"}]}"#)
        let response = try await client.fetchDanmaku(itemId: "item-1", playSessionId: "ps-1", start: 120)
        #expect(response.status == .ready)
        #expect(response.comments == [OSMDanmakuComment(time: 121.5, mode: 5, color: 255, text: "你好")])
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.url?.path == "/api/tv/Items/item-1/Danmaku")
        #expect(request.url?.query == "start=120000&session=ps-1&local=true")

        MockAPIURLProtocol.respond(200, #"{"enabled":false,"comments":[],"status":"disabled"}"#)
        #expect(try await client.fetchDanmaku(itemId: "item-1", playSessionId: "", start: 0).status == .disabled)
        MockAPIURLProtocol.respond(200, #"{"enabled":true,"comments":[],"status":"something new"}"#)
        #expect(try await client.fetchDanmaku(itemId: "item-1", playSessionId: "", start: 0).status == .unavailable)
    }

    @Test("The danmaku switch is the only thing sent to the server")
    func danmakuPreference() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"enabled":true,"state":{"Enabled":true,"Available":true,"PreferenceEnabled":true,"Style":{"rows":8}}}"#)
        #expect(try await client.fetchDanmakuPreference().enabled)
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Users/Me/Danmaku")

        MockAPIURLProtocol.respond(200, #"{"enabled":false}"#)
        try await client.setDanmakuEnabled(false)
        #expect(MockAPIURLProtocol.lastRequest?.httpMethod == "POST")
    }

    @Test func assLinesReadAsPlainText() {
        #expect(OSMASSLine.plainText(#"12,0,Default,,0,0,0,,{\c&H0000FF&\b1}你好{\r}，世界\N第二行\h完"#) == "你好，世界\n第二行 完")
        // Commas belong to the text from the ninth field on.
        #expect(OSMASSLine.plainText("3,0,Default,,0,0,0,,a, b, c") == "a, b, c")
        // A drawing is not text, \pos does not start one, and \p0 ends it.
        #expect(OSMASSLine.plainText(#"4,2,Default,,0,0,0,,{\an7\pos(40,40)\p1}m 0 0 l 120 0{\p0}"#) == nil)
        #expect(OSMASSLine.plainText(#"5,2,Default,,0,0,0,,{\p1}m 0 0{\p0}Sign"#) == "Sign")
        #expect(OSMASSLine.plainText(#"6,0,Default,,0,0,0,,{\pos(1,2)}Sign"#) == "Sign")
        // An unclosed brace is text.
        #expect(OSMASSLine.plainText("7,0,Default,,0,0,0,,a {b") == "a {b")
    }

    @Test func assScriptsDoNotAskForPingFang() {
        let style = "Style: Top,PingFang SC,36,&H0000FFFF"
        #expect(OSMASSLine.replacingPingFang(in: style, with: "Noto Sans SC") == "Style: Top,Noto Sans SC,36,&H0000FFFF")
        #expect(OSMASSLine.replacingPingFang(in: #"{\fnPingFangTC-Semibold\fs30}x"#, with: "Noto Sans SC") == #"{\fnNoto Sans SC\fs30}x"#)
        #expect(OSMASSLine.replacingPingFang(in: "Style: A,Arial,36", with: "Noto Sans SC") == "Style: A,Arial,36")
    }

    @Test func originalSubtitleStyleIsRememberedPerAccount() async {
        let store = OSMPlaybackPreferencesStore(suiteName: "osm.tests.\(UUID().uuidString)")
        let alice = OSMPreferenceScope(serverId: "s", serverEntry: "", userId: "alice")
        #expect(await store.usesOriginalSubtitleStyle(scope: alice))
        await store.setUsesOriginalSubtitleStyle(false, scope: alice)
        #expect(await !store.usesOriginalSubtitleStyle(scope: alice))
        #expect(await store.usesOriginalSubtitleStyle())
    }

    @Test("PreviewThumbnails picks the nearest frame, accepts 204 and keeps the token out of the cache key")
    func previewThumbnails() async throws {
        let client = makeClient()
        MockAPIURLProtocol.respond(200, #"{"MediaSourceId":"version-1","AspectRatio":1.5,"IntervalSeconds":10,"Thumbnails":[{"PositionTicks":0,"Index":0,"ImageTag":"h-0"},{"PositionTicks":100000000,"Index":1,"ImageTag":"h-1"},{"PositionTicks":200000000,"Index":2,"ImageTag":"h-2"}]}"#)
        let previews = try #require(try await client.fetchPreviewThumbnails(itemId: "item-1", mediaSourceId: "version-1"))
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Items/item-1/PreviewThumbnails")
        #expect(MockAPIURLProtocol.lastRequest?.url?.query == "MediaSourceId=version-1")
        #expect(previews.aspectRatio == 1.5)
        #expect(previews.frame(at: -5)?.index == 0)
        #expect(previews.frame(at: 4)?.index == 0)
        #expect(previews.frame(at: 6)?.index == 1)
        #expect(previews.frame(at: 10)?.index == 1)
        #expect(previews.frame(at: 999)?.index == 2)

        MockAPIURLProtocol.respond(200, "jpeg")
        let picture = try await client.fetchPreviewThumbnail(itemId: "item-1", mediaSourceId: "version-1", frame: previews.frames[2])
        #expect(picture == Data("jpeg".utf8))
        #expect(MockAPIURLProtocol.lastRequest?.url?.path == "/api/tv/Items/item-1/PreviewThumbnails/2")
        #expect(MockAPIURLProtocol.lastRequest?.url?.query == "MediaSourceId=version-1&tag=h-2")

        MockAPIURLProtocol.respond(204, "")
        #expect(try await client.fetchPreviewThumbnails(itemId: "item-1", mediaSourceId: "version-1") == nil)

        func key(_ base: String, _ token: String, _ index: Int) throws -> String {
            let url = try #require(OSMPlaybackAddressResolver.previewThumbnailURL(
                serverBaseURL: base, token: token, itemId: "item-1", mediaSourceId: "version-1", frame: previews.frames[index]
            ))
            #expect(url.path == "/api/tv/Items/item-1/PreviewThumbnails/\(index)")
            let scope = OSMPreferenceScope(serverId: "srv-1", serverEntry: base, userId: "u-1")
            return try #require(OSMImageCacheKey.make(url: url, scope: scope))
        }
        let first = try key("https://media.example.com", "secret-token", 1)
        #expect(!first.contains("secret-token"))
        #expect(first.contains("tag=h-1"))
        #expect(try key("https://media.example.com:8443", "other-token", 1) == first)
        #expect(try key("https://media.example.com", "secret-token", 2) != first)
    }

    @Test("Stopped report carries completion only when set")
    func completionPayload() throws {
        func json(_ completed: Bool?) throws -> String {
            let payload = OSMPlaybackReportPayload(
                itemId: "item-1", mediaSourceId: "v", playSessionId: "p", positionSeconds: 5, isPaused: true, playedToCompletion: completed
            )
            return String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        }
        #expect(try json(true).contains(#""PlayedToCompletion":true"#))
        #expect(try !json(nil).contains("PlayedToCompletion"))
    }

    @Test("HideFromResume posts to the user-scoped endpoint and accepts 204")
    func hideFromResume() async throws {
        MockAPIURLProtocol.respond(204, "")
        try await makeClient().hideFromResume(itemId: "item-9")
        let request = try #require(MockAPIURLProtocol.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/tv/Users/u-1/Items/item-9/HideFromResume")
    }
}

private final class MockAPIURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    /// The last one stays for all further requests. A negative status is a `URLError` code.
    nonisolated(unsafe) private static var replies: [(Int, String)] = [(200, "")]
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static func respond(_ status: Int, _ body: String) {
        respond([(status, body)])
    }

    static func respond(_ sequence: [(Int, String)]) {
        lock.withLock {
            replies = sequence
            recorded = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { recorded } }
    static var lastRequest: URLRequest? { requests.last }

    /// The JSON object a request was sent with, which arrives here as a stream.
    static func json(of request: URLRequest) -> NSDictionary? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.lock.withLock {
            Self.recorded.append(request)
            return Self.replies.count > 1 ? Self.replies.removeFirst() : Self.replies[0]
        }
        guard status > 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(URLError.Code(rawValue: status)))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class InMemorySecretStorage: OSMSecretStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func save(secret: String, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = secret
    }

    func load(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func delete(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }
}

private final class MockRedirectURLProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
        var urls: [URL] = []
    }

    private static let state = State()

    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get {
            state.lock.lock(); defer { state.lock.unlock() }
            return state.handler
        }
        set {
            state.lock.lock(); defer { state.lock.unlock() }
            state.handler = newValue
        }
    }

    static func reset() {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.handler = nil
        state.urls = []
    }

    static func recordedURLs() -> [URL] {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.urls
    }

    private let cancelLock = NSLock()
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url {
            Self.state.lock.lock()
            Self.state.urls.append(url)
            Self.state.lock.unlock()
        }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300...399).contains(response.statusCode),
               let loc = response.value(forHTTPHeaderField: "Location"),
               let base = request.url,
               let redirectURL = URL(string: loc, relativeTo: base)?.absoluteURL {
                var redirectReq = request
                redirectReq.url = redirectURL
                client?.urlProtocol(self, wasRedirectedTo: redirectReq, redirectResponse: response)
                // If the session delegate declines the redirect (completionHandler(nil)),
                // CFNetwork does not call stopLoading() and expects the original 3xx response to complete.
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
                    guard let self else { return }
                    self.cancelLock.lock()
                    let stopped = self.isStopped
                    self.cancelLock.unlock()
                    guard !stopped else { return }
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    self.client?.urlProtocol(self, didLoad: data)
                    self.client?.urlProtocolDidFinishLoading(self)
                }
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        cancelLock.lock()
        isStopped = true
        cancelLock.unlock()
    }
}

@Suite("LAN discovery")
struct OSMLanDiscoveryTests {
    private static func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }

    @Test("Asks the neighbours of a private address only")
    func hosts() {
        let home = OSMLanDiscovery.hosts(around: Self.ip(192, 168, 1, 20), prefix: 24)
        #expect(home.count == 254)
        #expect(home.first == "192.168.1.1")
        #expect(home.last == "192.168.1.254")
        #expect(OSMLanDiscovery.hosts(around: Self.ip(10, 0, 5, 9), prefix: 8).first == "10.0.5.1")
        #expect(OSMLanDiscovery.hosts(around: Self.ip(172, 20, 10, 2), prefix: 28).count == 14)
        #expect(OSMLanDiscovery.hosts(around: Self.ip(8, 8, 8, 8), prefix: 24).isEmpty)
        #expect(OSMLanDiscovery.hosts(around: Self.ip(169, 254, 3, 4), prefix: 16).isEmpty)
        #expect(OSMLanDiscovery.hosts(around: Self.ip(192, 168, 1, 20), prefix: 32).isEmpty)
    }

    @Test("Finds each server once at its media port and nothing else")
    func servers() async {
        func info(_ id: String) -> String { #"{"Id":"\#(id)","ServerName":"\#(id)","ProductName":"ETKN","TvApiVersion":1}"# }
        let answers = [
            // On the default port and behind its admin page.
            "http://10.0.0.1:8097/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.1:8097/api/tv/System/Info/Public": info("one"),
            "http://10.0.0.1:5257/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.1:5257/api/tv/System/Info/Public": info("one"),
            "http://10.0.0.1:5257/api/system/tv-discovery": #"{"ProductName":"ETKN","MediaServerAddress":"","MediaServerPort":8097,"ApiPort":5257}"#,
            // Media service on another port, known to the admin page only.
            "http://10.0.0.2:5257/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.2:5257/api/tv/System/Info/Public": info("two"),
            "http://10.0.0.2:5257/api/system/tv-discovery": #"{"ProductName":"ETKN","MediaServerAddress":"http://10.0.0.2:18097","MediaServerPort":8096,"ApiPort":8096}"#,
            "http://10.0.0.2:18097/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.2:18097/api/tv/System/Info/Public": info("two"),
            // Another product, and one whose media port belongs to a different server.
            "http://10.0.0.3:8096/api/health": "Healthy",
            "http://10.0.0.4:5257/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.4:5257/api/tv/System/Info/Public": info("four"),
            "http://10.0.0.4:5257/api/system/tv-discovery": #"{"MediaServerAddress":"http://10.0.0.4:9000"}"#,
            "http://10.0.0.4:9000/api/health": #"{"status":"ok"}"#,
            "http://10.0.0.4:9000/api/tv/System/Info/Public": info("five"),
        ]
        var found: [OSMDiscoveredServer] = []
        await OSMLanDiscovery.search((1...60).map { "10.0.0.\($0)" }, read: { url in
            guard let answer = answers[url] else { throw URLError(.cannotConnectToHost) }
            return Data(answer.utf8)
        }, found: { found.append($0) })
        #expect(found.sorted { $0.id < $1.id } == [
            OSMDiscoveredServer(id: "one", name: "one", address: "http://10.0.0.1:8097"),
            OSMDiscoveredServer(id: "two", name: "two", address: "http://10.0.0.2:18097"),
        ])
    }
}
