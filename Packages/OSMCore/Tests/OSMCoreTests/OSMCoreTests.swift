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
        let identity = OSMClientIdentity(deviceId: "dev-1", deviceName: "iPhone")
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
        let identity = OSMClientIdentity(deviceId: "dev-redirect", deviceName: "iPhone")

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
        button.cancel()
        #expect(status(&button, 1150, .showButton) == .hidden)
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
}

/// Serialized with nothing else touching `MockAPIURLProtocol`, so its shared handler stays deterministic.
@Suite("OSMAPIClient Browsing Endpoints", .serialized)
struct OSMAPIClientBrowsingTests {
    private func makeClient() -> OSMAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        return OSMAPIClient(
            serverEntry: "http://127.0.0.1:8096",
            identity: OSMClientIdentity(deviceId: "d", deviceName: "iPhone"),
            accessToken: "tok",
            userId: "u-1",
            session: URLSession(configuration: config),
            routeResolver: OSMServerRouteResolver { entry in
                OSMProbedInstance(address: entry, serverId: "srv-1", serverName: "OSM")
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
    nonisolated(unsafe) private static var reply: (Int, String) = (200, "")
    nonisolated(unsafe) private static var recorded: URLRequest?

    static func respond(_ status: Int, _ body: String) {
        lock.withLock { reply = (status, body) }
    }

    static var lastRequest: URLRequest? {
        lock.withLock { recorded }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.lock.withLock {
            Self.recorded = request
            return Self.reply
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
