import Foundation
import XCTest
@testable import miFlicks

final class CatalogTests: XCTestCase {
    func testImportProfileRequiresCorrectCodeAndPreservesEmptyPIN() throws {
        // External AES-GCM fixture using synthetic credentials, a 12-byte nonce and a 16-byte tag.
        let code = "AAECAwQFBgcICQoLDA0ODw=="
        let box = try XCTUnwrap(Data(base64Encoded: "AAECAwQFBgcICQoL6E7TowJ5ozsgtw+oDIEDad5WdoN+mZKdg0/TATYw1Ajn776O1rqVkCGZeYulpLz3tb040nDxUhl+BzzwkG40mb4Jk4fn8Dhu9YqaLBcXlC4="))
        let imported = try CatalogCredentials.openProfile(box, code: code + "\n")
        XCTAssertEqual(imported.tmdbToken, "sample-token")
        XCTAssertEqual(imported.tvdbKey, "sample-key")
        XCTAssertEqual(imported.tvdbPIN, "")
        XCTAssertThrowsError(try CatalogCredentials.openProfile(box, code: ""))
        let wrongCode = Data(repeating: 0, count: 16).base64EncodedString()
        XCTAssertThrowsError(try CatalogCredentials.openProfile(box, code: wrongCode))
        var damaged = box
        damaged[12] ^= 1
        XCTAssertThrowsError(try CatalogCredentials.openProfile(damaged, code: code))
    }

    func testFilenamesAndNumericTitles() {
        let movie = MediaTitle.filename("/private/path/F1.2025.2160p.WEB-DL.HEVC.mkv")
        XCTAssertEqual(movie.name, "F1")
        XCTAssertEqual(movie.year, "2025")
        XCTAssertNil(movie.number)
        let episode = MediaTitle.filename("The.Office.(2005).S02E03.The.Olympics.1080p.mkv")
        XCTAssertEqual(episode.name, "The Office")
        XCTAssertEqual(episode.year, "2005")
        XCTAssertEqual(episode.number?.label, "S02E03")
        XCTAssertEqual(MediaTitle.filename("Dark.1x04.720p.mkv").number?.label, "S01E04")
        XCTAssertEqual(MediaTitle.filename("1917.2019.1080p.mkv").name, "1917")
        XCTAssertEqual(MediaTitle.filename("2001.A.Space.Odyssey.1968.m4v").name, "2001 A Space Odyssey")
        XCTAssertEqual(MediaTitle.filename("1917.mkv").name, "1917")
        XCTAssertEqual(MediaTitle.filename("فرمول.یک.2025.mkv").name, "فرمول یک")
    }

    func testMovieLookupEncodingArtworkAndCredits() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "api.themoviedb.org")
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
            XCTAssertFalse(url.absoluteString.contains("test-token"))
            let params = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(params.first { $0.name == "language" }?.value, "fa-IR")
            if url.path == "/3/search/movie" {
                XCTAssertEqual(params.first { $0.name == "query" }?.value, "A+B & شب")
                XCTAssertTrue(url.absoluteString.contains("%2B"))
                return (Data(#"{"results":[{"id":33,"title":"شب","original_title":"Night","release_date":"2024-02-09"},{"id":34,"title":"Also Night","release_date":null}]}"#.utf8), 200)
            }
            XCTAssertEqual(url.path, "/3/movie/33")
            let payload = #"""
            {
                "id":33,"title":"شب","release_date":"2024-02-09","overview":"A city at night.",
                "poster_path":"/poster.jpg","backdrop_path":"/wide.jpg","vote_average":8.2,
                "credits":{"cast":[{"name":"Actor A"}],"crew":[{"job":"Director","name":"Director A"}]},
                "genres":[{"name":"Drama"}],
                "images":{"posters":[{"file_path":"/poster.jpg"},{"file_path":"https://example.org/not-on-cdn.jpg"}]},
                "release_dates":{"results":[{"iso_3166_1":"US","release_dates":[{"certification":"PG"}]}]}
            }
            """#
            return (Data(payload.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test-token"), http: http)
        let hits = try await catalog.search(CatalogQuery(text: "A+B & شب", kind: .movie, language: .persian))
        let hit = try XCTUnwrap(hits.first { $0.key == 33 })
        let info = try await catalog.resolve(hit, language: .persian, number: nil, previous: Metadata(name: "Old"))
        XCTAssertEqual(info.name, "شب")
        XCTAssertEqual(info.people[.actors], ["Actor A"])
        XCTAssertEqual(info.people[.directors], ["Director A"])
        XCTAssertEqual(info.genre, "Drama")
        XCTAssertEqual(info.contentRating, "PG")
        XCTAssertEqual(info.images.count, 2)
        XCTAssertEqual(info.artwork, .remote(URL(string: "https://image.tmdb.org/t/p/w780/wide.jpg")!))
        var customized = info
        customized.artwork = .remote(URL(string: "https://image.tmdb.org/t/p/w500/poster.jpg")!)
        let again = try await catalog.resolve(hit, language: .persian, number: nil, previous: customized)
        XCTAssertEqual(again.artwork, customized.artwork)
    }

    func testCoverPrefersBestLandscapeImage() async throws {
        let http = CatalogHTTP { request in
            if request.url?.path == "/3/search/movie" {
                return (Data(#"{"results":[{"id":7,"title":"Film"}]}"#.utf8), 200)
            }
            let payload = #"""
            {"id":7,"title":"Film","backdrop_path":"/plain.jpg","poster_path":"/poster.jpg","images":{
                "backdrops":[
                    {"file_path":"/plain.jpg","iso_639_1":null,"vote_average":5.4,"vote_count":12,"width":3840},
                    {"file_path":"/onevote.jpg","iso_639_1":null,"vote_average":10,"vote_count":1,"width":3840},
                    {"file_path":"/small.jpg","iso_639_1":"en","vote_average":5.5,"vote_count":4,"width":500},
                    {"file_path":"/titled.jpg","iso_639_1":"en","vote_average":5.3,"vote_count":6,"width":1920}],
                "posters":[{"file_path":"/poster.jpg","iso_639_1":"en","vote_average":9.9,"vote_count":90,"width":2000}]}}
            """#
            return (Data(payload.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "sample", tvdbKey: ""), http: http)
        let info = try await catalog.identify(.placeholder(for: "Film.mkv"))
        let files: [String] = info.images.compactMap {
            guard case .remote(let url) = $0 else { return nil }
            return url.lastPathComponent
        }
        XCTAssertEqual(files.first, "titled.jpg")
        XCTAssertEqual(files.last, "poster.jpg")
        XCTAssertEqual(files.count, 5)
        XCTAssertEqual(info.artwork, info.images.first)
    }

    func testMissingBackdropFallsBackToPortraitPoster() async throws {
        let http = CatalogHTTP { request in
            let payload = request.url?.path == "/3/search/movie"
                ? #"{"results":[{"id":7,"title":"Film"}]}"#
                : #"{"id":7,"title":"Film","backdrop_path":null,"poster_path":"/portrait.jpg"}"#
            return (Data(payload.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "sample", tvdbKey: ""), http: http)
        let hits = try await catalog.search(CatalogQuery(text: "Film", kind: .movie, language: .english))
        let info = try await catalog.resolve(XCTUnwrap(hits.first), language: .english,
                                             number: nil, previous: Metadata(name: "Film"))
        XCTAssertEqual(info.artwork, .remote(URL(string: "https://image.tmdb.org/t/p/w500/portrait.jpg")!))
    }

    func testMovieYearDisambiguationAndPrivacy() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertFalse(url.absoluteString.contains("Secret"))
            XCTAssertFalse(url.absoluteString.contains("1080p"))
            XCTAssertFalse(url.absoluteString.contains("mkv"))
            if url.path == "/3/search/movie" {
                return (Data(#"{"results":[{"id":1,"title":"Dune","release_date":"1984-12-14"},{"id":2,"title":"Dune","release_date":"2021-09-15"}]}"#.utf8), 200)
            }
            if url.path == "/3/movie/1" {
                return (Data(#"{"id":1,"title":"Dune","release_date":"1984-12-14","runtime":137}"#.utf8), 200)
            }
            XCTAssertEqual(url.path, "/3/movie/2")
            return (Data(#"{"id":2,"title":"Dune","release_date":"2021-09-15","runtime":155}"#.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test-token"), http: http)
        // Two films share a title. The file's duration decides which one is applied.
        for (duration, year) in [("02:16:30.000", "1984"), ("02:35:10.000", "2021")] {
            var draft = VideoDraft.placeholder(for: "Dune.mkv")
            draft.duration = duration
            let match = try await catalog.identify(draft)
            XCTAssertEqual(match.year, year)
        }
        let result = try await catalog.identify(.placeholder(for: "/Secret/Dune.2021.1080p.mkv"))
        XCTAssertEqual(result.year, "2021")
        XCTAssertEqual(result.name, "Dune")
        XCTAssertEqual(result.source, .tmdb)
    }

    func testTMDBEpisodeAndMissingEpisode() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            let json: String
            switch url.path {
            case "/3/search/tv":
                json = #"{"results":[{"id":4,"name":"Severance","first_air_date":"2022-02-18"}]}"#
            case "/3/tv/4":
                json = #"{"id":4,"name":"Severance","first_air_date":"2022-02-18","poster_path":"/p.jpg","backdrop_path":"/w.jpg","overview":"About the show","tagline":"Work","vote_average":8.4,"seasons":[{"season_number":0,"overview":""},{"season_number":1,"overview":"About season one"}]}"#
            case "/3/tv/4/season/1/episode/2":
                json = #"{"id":42,"season_number":1,"episode_number":2,"name":"Half Loop","air_date":"2022-02-18","still_path":"/s.jpg","overview":"About the episode","vote_average":6.2}"#
            case "/3/tv/4/season/1/episode/99":
                return (Data(), 404)
            default:
                XCTFail("Unexpected path \(url.path)")
                return (Data(), 500)
            }
            return (Data(json.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test-token"), http: http)
        let info = try await catalog.identify(.placeholder(for: "Severance.S01E02.mkv"))
        XCTAssertEqual(info.show, "Severance")
        XCTAssertEqual(info.name, "Half Loop")
        XCTAssertEqual(info.episode, "2")
        XCTAssertEqual(info.season, "1")
        XCTAssertEqual(info.images.count, 3)
        XCTAssertEqual(info.artwork, .remote(URL(string: "https://image.tmdb.org/t/p/w780/w.jpg")!))
        XCTAssertEqual(info.synopsis, "About the episode")
        XCTAssertEqual(info.seasonSynopsis, "About season one")
        XCTAssertEqual(info.tagline, "")
        XCTAssertEqual(info.albumRating, 4)
        XCTAssertEqual(info.rating, 3)
        // A series picked without an episode leaves the episode fields empty.
        let hits = try await catalog.search(CatalogQuery(text: "Severance", kind: .series, language: .english))
        var film = Metadata(name: "Severance", source: .tmdb)
        film.synopsis = "Plot of a film"
        let show = try await catalog.resolve(XCTUnwrap(hits.first), language: .english, number: nil, previous: film)
        XCTAssertEqual(show.name, "")
        XCTAssertEqual(show.show, "Severance")
        XCTAssertEqual(show.synopsis, "")
        XCTAssertEqual(show.seasonSynopsis, "About the show")
        XCTAssertEqual(show.rating, 0)
        XCTAssertEqual(show.albumRating, 4)
        let item = QueueItem(.placeholder(for: "Severance.mkv"))
        item.applyMatch(show)
        XCTAssertEqual(item.queueTitle, "Severance")
        XCTAssertEqual(item.exportTitle, "Severance")
        do {
            _ = try await catalog.identify(.placeholder(for: "Severance.S01E99.mkv"))
            XCTFail("A missing episode must not silently become a season")
        } catch CatalogError.episodeNotFound(let number) {
            XCTAssertEqual(number.label, "S01E99")
        }
    }

    func testTVDBLoginReuseAndLocalizedEpisode() async throws {
        let counter = CallCounter()
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "api4.thetvdb.com")
            XCTAssertFalse(url.absoluteString.contains("sample-key"))
            if url.path == "/v4/login" {
                await counter.record()
                XCTAssertEqual(request.httpMethod, "POST")
                let data = try XCTUnwrap(request.httpBody)
                let keys = try JSONDecoder().decode([String: String].self, from: data)
                XCTAssertEqual(keys, ["apikey": "sample-key", "pin": "1234"])
                return (Data(#"{"data":{"token":"server-token"}}"#.utf8), 200)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer server-token")
            let json: String
            switch url.path {
            case "/v4/search":
                XCTAssertTrue(url.absoluteString.contains("type=series"))
                json = #"{"data":[{"tvdb_id":"9","name":"Dark","year":"2017","translations":{"fas":"تاریک"}}]}"#
            case "/v4/series/9/extended":
                json = #"{"data":{"id":9,"firstAired":"2017-12-01","image":"https://artworks.thetvdb.com/banners/p.jpg","artworks":[{"width":1600,"height":900,"image":"https://example.org/test.jpg"}]}}"#
            case "/v4/series/9/episodes/default":
                XCTAssertTrue(url.absoluteString.contains("episodeNumber=3"))
                XCTAssertTrue(url.absoluteString.contains("season=1"))
                json = #"{"data":{"episodes":[{"id":88,"seasonNumber":1,"number":3,"name":"Past and Present","nameTranslations":["fas"]}]}}"#
            case "/v4/episodes/88/translations/fas":
                json = #"{"data":{"name":"گذشته و حال"}}"#
            default:
                XCTFail("Unexpected path \(url.path)")
                return (Data(), 500)
            }
            return (Data(json.utf8), 200)
        }
        let credentials = CatalogCredentials(tmdbToken: "tmdb-test", tvdbKey: "sample-key", tvdbPIN: "1234")
        let prefs = CatalogPreferences(language: .persian, preferTVDB: true)
        let catalog = Catalog(credentials: credentials, preferences: prefs, http: http)
        XCTAssertEqual(catalog.provider(for: .movie), .tmdb)
        let info = try await catalog.identify(.placeholder(for: "Dark.S01E03.mkv"))
        XCTAssertEqual(info.show, "تاریک")
        XCTAssertEqual(info.name, "گذشته و حال")
        XCTAssertEqual(info.source, .tvdb)
        XCTAssertEqual(info.images.count, 1)
        let count = await counter.count
        XCTAssertEqual(count, 1)
    }

    func testTVDBRetriesExpiredLoginOnceWithoutEmptyPIN() async throws {
        let counter = CallCounter()
        let http = CatalogHTTP { request in
            if request.url?.path == "/v4/login" {
                await counter.record()
                let data = try XCTUnwrap(request.httpBody)
                let keys = try JSONDecoder().decode([String: String].self, from: data)
                XCTAssertNil(keys["pin"])
                return (Data(#"{"data":{"token":"test"}}"#.utf8), 200)
            }
            return (Data(), 401)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "", tvdbKey: "sample-key"), http: http)
        do {
            _ = try await catalog.search(CatalogQuery(text: "Example", kind: .series, language: .english))
            XCTFail("Invalid login must surface an error")
        } catch CatalogError.credentials(let source) {
            XCTAssertEqual(source, .tvdb)
        }
        let count = await counter.count
        XCTAssertEqual(count, 2)
    }

    func testNoImplicitFallbackOrUnnecessaryRequests() async throws {
        let http = CatalogHTTP { _ in
            XCTFail("Unexpected request")
            return (Data(), 500)
        }
        let query = CatalogQuery(text: "F1", kind: .movie, language: .english)
        let demo = try await Catalog(http: http).search(query)
        XCTAssertEqual(demo.first?.source, .demo)
        let tvOnly = Catalog(credentials: CatalogCredentials(tmdbToken: "", tvdbKey: "key"), http: http)
        do {
            _ = try await tvOnly.search(query)
            XCTFail("Missing movie token")
        } catch CatalogError.missingKey(let source) {
            XCTAssertEqual(source, .tmdb)
        }
        let empty = try await tvOnly.search(CatalogQuery(text: "   ", kind: .series, language: .english))
        XCTAssertTrue(empty.isEmpty)
    }

    func testYearAndPagination() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/3/movie/1" { return (Data(#"{"id":1,"title":"F1"}"#.utf8), 200) }
            XCTAssertTrue(url.absoluteString.contains("primary_release_year=2025"))
            if url.absoluteString.contains("page=2") {
                return (Data(#"{"results":[{"id":2,"title":"F1 The Movie","release_date":"2025-06-25"}],"total_pages":2}"#.utf8), 200)
            }
            return (Data(#"{"results":[{"id":1,"title":"F1","release_date":"2025-06-25"}],"total_pages":2}"#.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test-token"), http: http)
        let query = CatalogQuery(text: "F1", kind: .movie, language: .english, year: "2025")
        let first = try await catalog.searchPage(query, number: 1)
        let second = try await catalog.searchPage(query, number: 2)
        XCTAssertTrue(first.hasMore)
        XCTAssertFalse(second.hasMore)
        let match = try await catalog.identify(.placeholder(for: "F1.2025.mkv"))
        XCTAssertEqual(match.name, "F1")
    }

    func testManualSearchRanksTitleAndRunningTimeTogether() async throws {
        let details = CallCounter()
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/3/search/movie" {
                return (Data(#"{"results":[{"id":1,"title":"Drift"},{"id":2,"title":"Drift Away"},{"id":3,"title":"The Drift"},{"id":4,"title":"Drift Two"},{"id":5,"title":"Drift Lost"}]}"#.utf8), 200)
            }
            await details.record()
            let minutes = ["/3/movie/1": "150", "/3/movie/2": "82", "/3/movie/3": "79", "/3/movie/4": "0"]
            guard let runtime = minutes[url.path] else { return (Data(), 500) }
            return (Data(#"{"id":\#(url.lastPathComponent),"runtime":\#(runtime)}"#.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test", tvdbKey: ""), http: http)
        let query = CatalogQuery(text: "Drift", kind: .movie, language: .english)
        // A close title of the right length beats an exact title that is 70 minutes longer.
        let page = try await catalog.searchPage(query, number: 1, duration: 4800)
        XCTAssertEqual(page.hits.prefix(3).map(\.key), [2, 1, 3])
        XCTAssertEqual(Set(page.hits.suffix(2).map(\.key)), [4, 5])
        XCTAssertEqual(page.hits.first?.runtimeLabel, "1:22:00")
        XCTAssertNil(page.hits.last?.runtimeLabel)
        let firstCount = await details.count
        XCTAssertEqual(firstCount, 5)

        // Without a duration the title decides and no extra requests are sent.
        let titles = try await catalog.searchPage(query, number: 1)
        XCTAssertEqual(titles.hits.first?.key, 1)
        let secondCount = await details.count
        XCTAssertEqual(secondCount, 5)
        // Known running times are reused. Only the failed one is requested again.
        _ = try await catalog.searchPage(query, number: 1, duration: 9000)
        let thirdCount = await details.count
        XCTAssertEqual(thirdCount, 6)
    }

    func testEqualLengthDoesNotOutrankMatchingTitle() {
        let query = CatalogQuery(text: "the last step", kind: .movie, language: .english)
        func film(_ key: Int, _ title: String, _ minutes: Double?) -> CatalogHit {
            CatalogHit(source: .tmdb, kind: .movie, key: key, title: title, year: "", runtime: minutes.map { $0 * 60 })
        }
        let films = [film(1, "Save the Last Dance 2", 90), film(2, "Cold Blood", 91), film(3, "The Last Step", 88),
                     film(4, "The Last Steps", 98), film(5, "The Last Step Down", 80), film(6, "The Last 50 Steps", 106)]
        XCTAssertEqual(CatalogHit.ranked(films, for: query, duration: 5400).map(\.key), [3, 4, 5, 1, 6, 2])

        // Among films with the same title, the running time decides. An unlisted time comes last.
        let namesakes = [film(1, "The Last Step", nil), film(2, "The Last Step", 120), film(3, "The Last Step", 88)]
        XCTAssertEqual(CatalogHit.ranked(namesakes, for: query, duration: 5400).map(\.key), [3, 2, 1])
    }

    func testAppleMovieWithoutTokenAndInMemoryCache() async throws {
        let calls = CallCounter()
        let http = CatalogHTTP { request in
            await calls.record()
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "itunes.apple.com")
            XCTAssertEqual(url.path, "/search")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(url.absoluteString.contains("entity=movie"))
            XCTAssertTrue(url.absoluteString.contains("country=US"))
            let result = #"{"results":[{"trackId":35,"trackName":"Dune","releaseDate":"2021-10-22T00:00:00Z","trackViewUrl":"https://tv.apple.com/us/movie/dune","primaryGenreName":"Sci-Fi"}]}"#
            return (Data(result.utf8), 200)
        }
        let catalog = Catalog(preferences: CatalogPreferences(useApple: true), http: http)
        let draft = VideoDraft.placeholder(for: "Dune.2021.mkv")
        let info = try await catalog.identify(draft)
        XCTAssertEqual(info.source, .apple)
        XCTAssertEqual(info.name, "Dune")
        XCTAssertEqual(info.releaseDate, "2021-10-22")
        XCTAssertEqual(info.storeLink?.host, "tv.apple.com")
        XCTAssertTrue(info.images.isEmpty)
        _ = try await catalog.identify(draft)
        let value = await calls.count
        XCTAssertEqual(value, 1)
    }

    func testAppleSeasonLookupPicksCorrectCollectionAndEpisode() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if url.path == "/search" {
                XCTAssertTrue(url.absoluteString.contains("entity=tvSeason"))
                let data = #"{"results":[{"artistName":"Lost","collectionName":"Lost, Season 1","collectionId":3},{"artistName":"Lost","collectionName":"Lost, Season 2","collectionId":7}]}"#
                return (Data(data.utf8), 200)
            }
            XCTAssertEqual(url.path, "/lookup")
            XCTAssertTrue(url.absoluteString.contains("entity=tvEpisode"))
            XCTAssertTrue(url.absoluteString.contains("id=7"))
            let data = #"{"results":[{"collectionId":7},{"collectionId":3,"trackNumber":1,"trackName":"Wrong season"},{"collectionId":7,"trackNumber":1,"trackName":"Man of Science, Man of Faith"}]}"#
            return (Data(data.utf8), 200)
        }
        let catalog = Catalog(preferences: CatalogPreferences(useApple: true), http: http)
        let info = try await catalog.identify(.placeholder(for: "Lost.S02E01.mkv"))
        XCTAssertEqual(info.show, "Lost")
        XCTAssertEqual(info.name, "Man of Science, Man of Faith")
        XCTAssertEqual(info.season, "2")
        XCTAssertEqual(info.episode, "1")
    }

    func testRateLimitWithoutSampleFallback() async throws {
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test-token"),
                              http: CatalogHTTP { _ in (Data(), 429) })
        do {
            _ = try await catalog.search(CatalogQuery(text: "F1", kind: .movie, language: .english))
            XCTFail("Rate limit must surface an error")
        } catch CatalogError.rateLimit {}
    }
}

private actor CallCounter {
    private(set) var count = 0
    func record() { count += 1 }
}
