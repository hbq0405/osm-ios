import Foundation
import Testing
@testable import OSMCore

private func json(_ text: String) throws -> OSMJSONValue {
    try JSONDecoder().decode(OSMJSONValue.self, from: Data(text.utf8))
}

@Suite("Discovery")
struct OSMDiscoveryTests {
    @Test("Search results of both kinds alternate, and only a failed kind is asked for again")
    func searchPages() throws {
        var search = OSMDiscoverySearch()
        #expect(search.nextPage(of: .movie) == 1 && search.nextPage(of: .series) == 1)
        search.accept(try json(#"""
        {"sources":{"movie":{"page":1,"total_pages":2,"results":[
            {"id":1,"title":"甲","release_date":"2024-05-01","in_library":true,"media_item_id":"item-9","subscription_status":"NONE"},
            {"id":2,"title":"乙"}]},
          "series":{"error":"剧集搜索失败，请重试"}}}
        """#))
        #expect(search.items.map(\.id) == ["movie:1", "movie:2"])
        #expect(search.items[0].state == .init(isInLibrary: true, mediaItemId: "item-9"))
        #expect(search.items[0].year == "2024")
        #expect(search.error == "剧集搜索失败，请重试")
        #expect(search.nextPage(of: .movie) == 2 && search.nextPage(of: .series) == 1)

        search.accept(try json(#"""
        {"sources":{"movie":{"page":2,"total_pages":2,"results":[{"id":2,"title":"乙"},{"id":3,"title":"丙"}]},
          "series":{"page":1,"total_pages":1,"results":[{"id":1,"name":"丁","subscription_status":"WANTED"}]}}}
        """#))
        // The same number is another title as a series, and nothing appears twice.
        #expect(search.items.map(\.id) == ["movie:1", "movie:2", "series:1", "movie:3"])
        #expect(search.items[2].state.label == "待订阅")
        #expect(search.error == nil && !search.hasMore)
    }

    @Test("A season is subscribed to with its own poster and date, or else those of the series")
    func subscription() throws {
        let series = OSMDiscoveryItem(tmdbId: "7", kind: .series, title: "剧", posterPath: "/s.jpg", date: "2020-01-01")
        let details = try JSONDecoder().decode(OSMDiscoverySeries.self, from: Data(#"""
        {"seasons":[{"season_number":2,"name":"","poster_path":"/2.jpg","air_date":"2022-02-02"},
          {"season_number":0,"name":"特别篇"},{"season_number":1,"poster_path":null,"air_date":null,"in_library":true}]}
        """#.utf8))
        #expect(details.seasons.map(\.number) == [1, 2])
        #expect(details.seasons.map(\.state.isMissing) == [false, true])
        let second = series.subscription(season: details.seasons[1])
        #expect(second["entity_type"] == .string("season") && second["season_number"] == .int(2))
        #expect(second["name"] == .string("剧 第 2 季"))
        #expect(second["poster_path"] == .string("/2.jpg") && second["release_date"] == .string("2022-02-02"))
        let first = series.subscription(season: details.seasons[0])
        #expect(first["poster_path"] == .string("/s.jpg") && first["release_date"] == .string("2020-01-01"))
        #expect(series.subscription(season: nil)["season_number"] == nil)
    }

    @Test("Pictures of TMDb come from the server")
    func proxiedImages() throws {
        func proxied(_ path: String, base: String = "http://nas.local:8097/") -> URL? {
            OSMPlaybackAddressResolver.tmdbProxyImageURL(serverBaseURL: base, path: path, tmdbSize: "w342", maxWidth: 360)
        }
        func value(_ name: String, of url: URL) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
        }
        #expect(proxied("") == nil)
        let poster = try #require(proxied("/abc.jpg"))
        #expect(poster.host() == "nas.local" && poster.path() == "/api/image_proxy")
        #expect(value("url", of: poster) == "https://image.tmdb.org/t/p/w342/abc.jpg" && value("maxWidth", of: poster) == "360")

        // A complete address keeps its own query, and a plus sign does not become a space.
        let elsewhere = "https://img1.doubanio.com/a+b.jpg?x=1&y=2"
        let other = try #require(proxied(elsewhere))
        #expect(value("url", of: other) == elsewhere && value("y", of: other) == nil)
        #expect(other.absoluteString.contains("a%2Bb.jpg"))

        // Cached once per account, whichever address of the server is in use.
        let one = OSMPreferenceScope(serverId: "s", serverEntry: "", userId: "u1"), two = OSMPreferenceScope(serverId: "s", serverEntry: "", userId: "u2")
        let outside = try #require(proxied("/abc.jpg", base: "https://osm.example.com:4443"))
        #expect(OSMImageCacheKey.make(url: poster, scope: one) == OSMImageCacheKey.make(url: outside, scope: one))
        #expect(OSMImageCacheKey.make(url: poster, scope: one) != OSMImageCacheKey.make(url: poster, scope: two))
        #expect(OSMImageCacheKey.make(url: poster, scope: one) != OSMImageCacheKey.make(url: other, scope: one))
    }

    @Test("The filter sends what is set, and the other kind has other genres and studios")
    func filterPayload() throws {
        let options = try JSONDecoder().decode(OSMDiscoveryOptions.self, from: Data(#"""
        {"genres":[{"label":"动作","value":28}],"countries":[{"label":"中国大陆","value":"CN"}],"keywords":[],
         "languages":[{"label":"国语","value":"zh"}],"studios":[{"label":"漫威","value":"漫威"}],"ratings":[{"label":"5. 限制级","value":5}]}
        """#.utf8))
        var filter = OSMDiscoveryFilter()
        #expect(filter.conditionCount == 0 && filter.payload(page: 1).count == 3)
        filter.genre = options.genres[0]
        filter.country = options.countries[0]
        filter.language = options.languages[0]
        filter.studio = options.studios[0]
        filter.certification = options.certifications[0]
        filter.minimumRating = 7
        let periods = OSMDiscoveryPeriod.choices(currentYear: 2026)
        #expect(periods.map(\.label).prefix(6) == ["2026 年", "2025 年", "2024 年", "2023 年", "2022 年", "2020 年代"])
        #expect(Set(periods.map(\.id)).count == periods.count)
        filter.period = periods[5]
        filter.sort = .date
        filter.hidesLibraryItems = true
        #expect(filter.conditionCount == 7)
        #expect(filter.payload(page: 2) == [
            "page": .int(2), "sort_by": .string("primary_release_date.desc"), "hide_in_library": .bool(true),
            "with_genres": .string("28"), "with_origin_country": .string("CN"), "with_original_language": .string("zh"),
            "release_date_gte": .string("2020-01-01"), "release_date_lte": .string("2029-12-31"),
            "vote_average_gte": .int(7), "rating": .string("5"), "studios": .array([.string("漫威")]),
        ])
        filter.period = periods.last
        #expect(filter.payload(page: 1)["release_date_gte"] == nil && filter.payload(page: 1)["release_date_lte"] == .string("1959-12-31"))

        filter.switchKind(to: .series)
        #expect(filter.genre == nil && filter.studio == nil && filter.country != nil)
        filter.clearConditions()
        #expect(filter.conditionCount == 0 && filter.kind == .series && filter.sort == .date && filter.hidesLibraryItems)
    }

    @Test("Cast of a title and works of a person")
    func credits() throws {
        let credits = try JSONDecoder().decode(OSMDiscoveryCredits.self, from: Data(#"""
        {"tmdb_id":"7","cast":[{"id":"1","name":"甲","character":"A","profile_path":"/1.jpg"},{"id":"1","name":"甲","character":"B"},
          {"id":"2","name":"乙","character":"","profile_path":""},{"id":"","name":"丙"}],"backdrop_path":"/b.jpg","overview":"简介"}
        """#.utf8))
        #expect(credits.cast.map(\.name) == ["甲", "乙"] && credits.cast[0].character == "A")
        #expect(credits.backdropPath == "/b.jpg" && credits.overview == "简介")

        let person = try JSONDecoder().decode(OSMDiscoveryPersonWorks.self, from: Data(#"""
        {"person":{"id":"1","name":"甲","biography":"生平","profile_path":"/1.jpg"},"works":[
          {"id":"5","media_type":"movie","title":"影","release_date":"2020-02-02","in_library":true,"media_item_id":"item-5"},
          {"id":"5","media_type":"tv","title":"剧","subscription_status":"WANTED"}]}
        """#.utf8))
        #expect(person.works.map(\.id) == ["movie:5", "series:5"] && person.biography == "生平")
        #expect(person.works[0].state.mediaItemId == "item-5" && person.works[1].state.status == .wanted)
    }

    @Test("Versions of a shared resource are grouped by their files, and the season has to match")
    func sharedPool() throws {
        let results = OSMResourceResults(try json(#"""
        {"items":[{"title":"剧 第2季","season_number":2,"sha1":"PARENT","versions":[
            {"sha1":"aa","source_id":"1","size":1073741824},
            {"sha1":"AA","source_id":"2","share_transfer_available":true,"big":9007199254740993},
            {"sha1":"bb","source_id":"3"}]},
          {"title":"剧 第1季","sha1":"cc"},{"title":"剧 合集","sha1":"dd"}]}
        """#), source: .sharedPool, season: 2)
        #expect(results.resources.count == 2)
        let best = results.resources[0]
        #expect(best.raw["source_id"] == .string("2"))
        #expect(best.title == "剧 第2季" && best.tags.map(\.text).contains("共享源 2"))

        let series = OSMDiscoveryItem(tmdbId: "7", kind: .series, title: "剧")
        let request = best.acquisition(for: series, season: 2)
        #expect(request.path == "/api/tv/discover/shared-resources/acquire")
        #expect(request.query.map(\.description) == ["TmdbId=7", "MediaType=series", "SeasonNumber=2"])
        let source = try #require(request.body["source"])
        #expect(source["_shared_pool_alternative_sources"].array.count == 2)
        // Not rounded on the way, and never the checksum of the heading.
        #expect(source["big"] == .int(9_007_199_254_740_993) && source["sha1"] == .string("AA"))
        #expect(results.resources[1].raw["sha1"] == .string("bb"))
    }

    @Test("Torrents the rules reject come last, with the reason")
    func torrents() throws {
        let results = OSMResourceResults(try json(#"""
        {"enabled":true,"results":[
          {"item":{"site_key":"a","guid":"1","title":"Bad.S02","seeders":99},"meta":{},"passed":false,"reject_reason":"体积过大"},
          {"item":{"site_key":"a","guid":"2","title":"Good.S02E01-E08","subtitle":"好剧 第二季","seeders":3,"download_factor":0,"hit_and_run":true},
           "meta":{"season":2,"episode_start":1,"episode_end":8,"resolution":"2160p"},"passed":true,"washing_level":1}]}
        """#), source: .pt, season: nil)
        let best = results.resources[0]
        #expect(best.title == "好剧 第二季" && best.detail == "Good.S02E01-E08" && best.rejection == nil)
        #expect(Set(["S02E01-E08", "洗版 P1", "免费", "H&R", "2160p"]).isSubset(of: Set(best.tags.map(\.text))))
        #expect(!best.warnings.isEmpty)
        #expect(results.resources[1].rejection == "体积过大")
        let body = best.acquisition(for: .init(tmdbId: "7", kind: .series, title: "剧"), season: nil).body
        #expect(body["guid"] == .string("2") && body["season"] == .int(2) && body["media_type"] == .string("tv"))

        let disabled = OSMResourceResults(try json(#"{"enabled":false,"reason":"当前未启用内置 PT 模式","results":[]}"#), source: .pt, season: nil)
        #expect(disabled.disabledReason == "当前未启用内置 PT 模式")
    }

    @Test("re0 says what it costs")
    func re0() throws {
        let results = OSMResourceResults(try json(#"""
        {"items":[{"slug":"x","title":"三至五季","unlock_points":3.0,"size":"35GB"},{"slug":"y","title":"第一季","already_owned":true,"unlock_points":9}]}
        """#), source: .re0, season: 4)
        #expect(results.resources.map(\.warnings.count) == [1, 0])
        #expect(results.resources[0].tags.map(\.text).contains("35GB"))
        let body = results.resources[0].acquisition(for: .init(tmdbId: "7", kind: .series, title: "剧"), season: 4).body
        #expect(body["slug"] == .string("x") && body["season_number"] == .int(4))
    }
}

@Suite("Ingest notices")
struct OSMIngestNoticeTests {
    private func update(_ number: Int, series: String = "", outcome: String = "ingested") throws -> OSMIngestUpdate {
        try JSONDecoder().decode(OSMIngestUpdate.self, from: Data(
            #"{"Id":"item-\#(number)","EventId":"\#(number):sha","Name":"第\#(number)集","SeriesName":"\#(series)","Outcome":"\#(outcome)"}"#.utf8
        ))
    }

    @Test("Nothing is reported twice, also after a restart")
    func unseen() throws {
        var state = OSMIngestState()
        let first = try state.unseen([update(1), update(1), update(2)])
        #expect(first.map(\.itemId) == ["item-1", "item-2"])
        var restored = try JSONDecoder().decode(OSMIngestState.self, from: JSONEncoder().encode(state))
        #expect(restored == state)
        #expect(try restored.unseen([update(2), update(3)]).map(\.itemId) == ["item-3"])
    }

    @Test("Episodes of a series share a notice, and many titles are summed up")
    func grouping() throws {
        let episodes = try OSMIngestNotice.notices(for: [update(1, series: "甲"), update(2, series: "甲"), update(3)])
        #expect(episodes.map(\.title) == ["《甲》有更新", "已入库"])
        #expect(episodes.map(\.message) == ["共 2 集", "第3集"])
        let many = try OSMIngestNotice.notices(for: (1...6).map { try update($0, series: "剧\($0)") })
        #expect(many.count == 4 && many.last?.title == "还有 3 部影视有更新" && many.last?.itemId == nil)
        #expect(try OSMIngestNotice.notices(for: (1...4).map { try update($0) }).count == 4)
        #expect(try OSMIngestNotice.notices(for: [update(1, series: "甲", outcome: "replaced")]).first?.title == "《甲》洗版成功")
    }
}
