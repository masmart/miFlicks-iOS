import Foundation
import XCTest
@testable import miFlicks

final class FeatureTests: XCTestCase {
    func testPortraitPlaceholderAndFirstResult() async throws {
        XCTAssertEqual("يك فیلم".comparisonTitle, "یک فیلم".comparisonTitle)
        let draft = VideoDraft.placeholder(for: "Peleye.Akher.1080p.3.mkv")
        let item = QueueItem(draft)
        XCTAssertEqual(item.metadata.name, "Peleye Akher")
        XCTAssertEqual(item.queueTitle, "Peleye Akher 1080p 3")
        XCTAssertEqual(item.metadata.artwork, .none)

        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            let json: String
            switch url.path {
            case "/3/search/movie":
                XCTAssertFalse(url.absoluteString.contains("1080p"))
                if url.absoluteString.contains("Unrelated") { return (Data(#"{"results":[]}"#.utf8), 200) }
                json = #"{"results":[{"id":7,"title":"The Last Step","original_title":"پله آخر","release_date":"2012-01-01"}]}"#
            case "/3/movie/7":
                json = #"{"id":7,"title":"The Last Step","poster_path":"/p.jpg","backdrop_path":"/b.jpg","genres":[{"name":"Drama"}],"production_companies":[{"name":"Studio A"}]}"#
            default:
                XCTFail("Unexpected request")
                return (Data(), 500)
            }
            return (Data(json.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "sample", tvdbKey: ""), http: http)
        item.metadata = try await catalog.identify(draft)
        XCTAssertEqual(item.queueTitle, "The Last Step")
        XCTAssertEqual(item.metadata.year, "2012")
        XCTAssertEqual(item.metadata.artwork, .remote(URL(string: "https://image.tmdb.org/t/p/w780/b.jpg")!))
        XCTAssertEqual(item.metadata.images.count, 2)
        XCTAssertEqual(item.metadata.advanced["Genre ID"], "4406")
        XCTAssertEqual(item.metadata.sorting["Studio"], "Studio A")
        do {
            _ = try await catalog.identify(.placeholder(for: "Unrelated Title.mp4"))
            XCTFail("An empty search has no title to apply")
        } catch CatalogError.noMatch {}
    }

    func testLanguageListAndPersistence() throws {
        let languages = CatalogLanguage.allCases
        XCTAssertEqual(Array(languages.prefix(2)), [.english, .persian])
        XCTAssertEqual(languages.count, 41)
        XCTAssertEqual(Set(languages.map(\.locale)).count, languages.count)
        XCTAssertEqual(Set(languages.map(\.threeLetterCode)).count, languages.count)
        XCTAssertEqual(CatalogLanguage.persian.locale, "fa-IR")
        XCTAssertEqual(CatalogLanguage.persian.threeLetterCode, "fas")
        XCTAssertEqual(CatalogLanguage.norwegianBokmal.locale, "nb-NO")
        for language in languages {
            let preferences = CatalogPreferences(language: language)
            let bytes = try JSONEncoder().encode(preferences)
            XCTAssertEqual(try JSONDecoder().decode(CatalogPreferences.self, from: bytes), preferences)
        }
    }

    func testPresetsAndAVCPlanAreLocalToEachItem() {
        let item = QueueItem(.episode)
        let other = QueueItem(.episode)
        XCTAssertEqual(VideoPreset.allCases.prefix(while: { $0 != .metadata }).count, 19)
        XCTAssertEqual(item.output.preset, .apple)
        XCTAssertTrue(item.showsAVCOptions)
        XCTAssertTrue(item.plannedStream.contains("1920 × 1080"))
        XCTAssertTrue(item.plannedStream.hasSuffix(" · Copy"))
        item.output.h264Profile = "Main"
        item.output.h264Level = "4.1"
        XCTAssertTrue(item.plannedStream.contains("Main@4.1"))
        XCTAssertTrue(other.plannedStream.hasSuffix(" · Copy"))
        item.output.preset = .hdHQHEVC
        XCTAssertFalse(item.showsAVCOptions)
        XCTAssertTrue(item.plannedStream.contains("HEVC HQ"))
        XCTAssertTrue(item.plannedStream.contains("1280 × 720"))
        item.output.preset = .uhd
        XCTAssertTrue(item.plannedStream.contains("1920 × 1080"))
        item.output.preset = .metadata
        XCTAssertEqual(item.plannedStream, item.original.stream)
        XCTAssertFalse(item.showsAVCOptions)
        let vertical = VideoStream(codec: "H.264", width: 1080, height: 1920)
        XCTAssertEqual(vertical.dimensions(limit: 720), "720 × 1280")
    }

    func testTrackLabelsAVCAndContainerIndexes() {
        var file = FileInspection()
        file.video(codec: "H.264", width: 1920, height: 1080, name: "Original Video",
                   avcHeader: [1, 100, 0, 50])
        file.addTrack(subtitle: false, codec: "AAC", language: "fas", name: "Persian dub",
                      channels: 2, enabled: true)
        file.setIndex([0, 0, 0, 4, 1, 1], prefix: "Track")
        file.setIndex([0, 0, 0, 2, 0, 4], prefix: "Disc")
        file.setIndex([], prefix: "Disc")
        XCTAssertEqual(file.videoStream?.name, "Original Video")
        XCTAssertTrue(file.stream.contains("High@5"))
        XCTAssertNil(VideoStream.profileLevel([1, 100]))
        XCTAssertNil(VideoStream.profileLevel([0, 100, 0, 31]))
        XCTAssertEqual(file.tracks.first?.sourceLabel, "Persian dub")
        XCTAssertEqual(file.tracks.first?.language, "Persian")
        XCTAssertEqual(file.embeddedMetadata?.sorting["Track Number"], "4")
        XCTAssertEqual(file.embeddedMetadata?.sorting["Track Count"], "257")
        XCTAssertEqual(file.embeddedMetadata?.sorting["Disc Count"], "4")
    }

    func testFileAndFilenameLoadMergeAndUndoPreserveQueueState() {
        let item = QueueItem(.placeholder(for: "Series.S02E04.720p.mkv"))
        var file = FileInspection()
        file.video(codec: "H.264", width: 1280, height: 720)
        file.tags = ["title": "Local", "genre": "Drama", "Album": "From file", "Artist": "Artist A"]
        file.addChapter(seconds: 0, title: "Opening")
        file.addTrack(subtitle: true, codec: "SubRip", language: "fas", name: nil, enabled: true)
        item.install(file)
        item.metadata.name = "My edit"
        item.metadata.artwork = .racing
        item.metadata.sorting = ["Artist": "My artist"]
        item.metadata.genre = ""
        item.chapters[0].title = "Renamed"
        item.tracks[0].enabled = false
        item.output.preset = .hd
        let edits = item.metadata
        item.applyMetadata(from: .file, mode: .merge)
        XCTAssertEqual(item.metadata.name, "My edit")
        XCTAssertEqual(item.metadata.genre, "Drama")
        XCTAssertEqual(item.metadata.artwork, .racing)
        XCTAssertEqual(item.metadata.sorting["Artist"], "My artist")
        XCTAssertEqual(item.metadata.sorting["Album"], "From file")
        item.undoMetadataChange()
        XCTAssertEqual(item.metadata, edits)
        item.applyMetadata(from: .file, mode: .load)
        XCTAssertEqual(item.metadata.name, "Local")
        XCTAssertEqual(item.metadata.episode, "")
        XCTAssertEqual(item.metadata.artwork, .none)
        item.applyMetadata(from: .filename, mode: .merge)
        XCTAssertEqual(item.metadata.name, "Local")
        XCTAssertEqual(item.metadata.show, "Series")
        XCTAssertEqual(item.metadata.episode, "4")
        item.applyMetadata(from: .filename, mode: .load)
        XCTAssertEqual(item.metadata.name, "")
        XCTAssertEqual(item.metadata.show, "Series")
        XCTAssertEqual(item.queueTitle, "Series · S02E04")
        XCTAssertEqual(item.metadata.definition, "HD 720p")
        XCTAssertEqual(item.metadata.genre, "")
        XCTAssertEqual(item.chapters.first?.title, "Renamed")
        XCTAssertEqual(item.tracks.first?.enabled, false)
        XCTAssertEqual(item.output.preset, .hd)
        XCTAssertEqual(item.original.metadata.name, "", "An embedded title isn’t an episode title")
        XCTAssertEqual(item.original.metadata.show, "Series")
    }

    func testSortingGenreAndRepeatableRules() {
        XCTAssertEqual(Set(Metadata.sortingFields).count, 20)
        XCTAssertEqual(Set(MovieGenre.all.map(\.id)).count, 28)
        XCTAssertEqual(MovieGenre.id(for: "Science Fiction"), "4413")
        var info = Metadata(name: "The Last Step", releaseDate: "2012-01-01", genre: "Drama")
        info.sorting = ["Album": "An Album", "Sort Album": "Custom"]
        info.people[.composers] = ["A", "B"]
        info.applyRules()
        XCTAssertEqual(info.sorting["Sort Name"], "Last Step")
        XCTAssertEqual(info.sorting["Sort Album"], "Custom")
        XCTAssertEqual(info.sorting["Composer"], "A, B")
        XCTAssertEqual(info.year, "2012")
        XCTAssertEqual(info.advanced["Genre ID"], "4406")
        let first = info
        info.applyRules()
        XCTAssertEqual(info, first)
    }

    func testDVDOrderUsesTVDBWithoutReplacingAiredNumber() async throws {
        let http = CatalogHTTP { request in
            let url = try XCTUnwrap(request.url)
            let json: String
            switch url.path {
            case "/v4/login": json = #"{"data":{"token":"sample"}}"#
            case "/v4/series/9/extended": json = #"{"data":{"id":9}}"#
            case "/v4/series/9/episodes/dvd":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "episodeNumber" }?.value, "5")
                json = #"{"data":{"episodes":[{"id":55,"seasonNumber":2,"number":5,"absoluteNumber":17,"name":"Fifth"}]}}"#
            default:
                XCTFail("Incorrect ordering")
                return (Data(), 404)
            }
            return (Data(json.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "", tvdbKey: "test"), http: http)
        let hit = CatalogHit(source: .tvdb, kind: .series, key: 9, title: "Series", year: "2015")
        let item = QueueItem(.placeholder(for: "Series.S01E02.mkv"))
        item.metadata.useDVDOrder = true
        item.metadata.sorting = ["DVD Season Number": "2", "DVD Episode Number": "5", "Sort Name": "Mine"]
        item.metadata = try await catalog.resolve(hit, language: .english, number: item.metadata.episodeNumber,
                                                  previous: item.metadata)
        XCTAssertTrue(item.displayName.contains("S02E05"))
        XCTAssertEqual(item.metadata.sorting["Absolute Episode Number"], "17")
        XCTAssertEqual(item.metadata.sorting["Sort Name"], "Mine")
        item.metadata.useDVDOrder = false
        XCTAssertTrue(item.displayName.contains("S01E02"))
    }

    func testUnsavedStateSurvivesDeselection() {
        let workspace = Workspace()
        XCTAssertFalse(workspace.hasUnsavedVideos)
        workspace.insert([.film])
        workspace.select(nil)
        XCTAssertTrue(workspace.hasUnsavedVideos)
        XCTAssertFalse(workspace.canStart)
        workspace.clear()
        XCTAssertFalse(workspace.hasUnsavedVideos)
    }
}
