import Foundation
import XCTest
@testable import miFlicks

final class ImportTests: XCTestCase {
    private func fixture(_ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: ImportTests.self).url(forResource: "Dune.2021.720p", withExtension: ext))
    }

    func testEmbeddedTracksAndChapters() async throws {
        for ext in ["mkv", "mp4"] {
            let url = try fixture(ext)
            let file = await FileInspection.read(url)
            XCTAssertNil(file.warning, ext)
            XCTAssertEqual(file.definition, "HD 720p", ext)
            XCTAssertTrue(file.stream.contains("1280 × 720"), ext)
            XCTAssertEqual(file.videoStream?.codec, "H.264", ext)
            XCTAssertNotEqual(file.duration, "—", ext)
            XCTAssertEqual(file.chapters.map(\.title), ["Arrival", "پایان"], ext)
            XCTAssertEqual(file.chapters.map(\.time), ["00:00:00.000", "00:00:01.250"], ext)
            XCTAssertEqual(file.tracks.map(\.kind), [.stereo, .stereo, .surround, .subtitle], ext)
            XCTAssertEqual(file.tracks.map(\.mixdown), [false, true, false, false], ext)
            XCTAssertEqual(file.tracks[2].linkedTrack, file.tracks[1].id, ext)
            XCTAssertTrue(file.tracks[2].input.hasPrefix("AAC, 5.1"), ext)
            XCTAssertEqual(file.tracks.first { $0.kind == .stereo }?.language, "English", ext)
            XCTAssertEqual(file.tracks.first { $0.kind == .surround }?.language, "Persian", ext)
            XCTAssertEqual(file.tracks.first { $0.kind == .subtitle }?.language, "Persian", ext)
            if ext == "mkv" {
                XCTAssertEqual(file.videoStream?.avcConfiguration, "High@3.1")
                XCTAssertEqual(file.tracks.first { $0.kind == .surround }?.sourceLabel, "Persian dub")
                XCTAssertEqual(file.tracks.last?.forced, "Yes")
                XCTAssertEqual(file.tags["comment"], "Local comment")
            }
        }
    }

    @MainActor
    func testImportAutomaticallyFillsQueueAndKeepsLocalFacts() async throws {
        let url = try fixture("mkv")
        let bytes = try Data(contentsOf: url)
        let http = CatalogHTTP { request in
            let requestURL = try XCTUnwrap(request.url)
            XCTAssertNil(request.httpBody)
            XCTAssertFalse(requestURL.absoluteString.contains("Local"))
            if requestURL.path == "/3/search/movie" {
                let params = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(params?.first { $0.name == "query" }?.value, "Dune")
                XCTAssertEqual(params?.first { $0.name == "primary_release_year" }?.value, "2021")
                return (Data(#"{"results":[{"id":2,"title":"Dune","release_date":"2021-09-15"}]}"#.utf8), 200)
            }
            XCTAssertEqual(requestURL.path, "/3/movie/2")
            return (Data(#"{"id":2,"title":"Dune","overview":"Remote plot","poster_path":"/cover.jpg"}"#.utf8), 200)
        }
        let catalog = Catalog(credentials: CatalogCredentials(tmdbToken: "test"), http: http)
        let workspace = Workspace(connection: CatalogConnection(catalog: catalog))
        XCTAssertTrue(workspace.accept([url]))
        let item = try XCTUnwrap(workspace.items.first)
        await item.lookupTask?.value
        XCTAssertEqual(item.id, workspace.selected?.id)
        XCTAssertEqual(item.metadata.name, "Dune")
        XCTAssertEqual(item.original.metadata.name, "Dune")
        XCTAssertEqual(item.embeddedMetadata?.name, "Local title")
        XCTAssertEqual(item.metadata.synopsis, "Remote plot")
        XCTAssertEqual(item.metadata.definition, "HD 720p")
        XCTAssertEqual(item.metadata.comment, "Local comment")
        XCTAssertEqual(item.metadata.images.count, 1)
        XCTAssertEqual(item.tracks.count, 4)
        XCTAssertEqual(item.chapters.count, 2)
        item.chapters[0].title = "Edit"
        XCTAssertEqual(item.originalChapters.first?.title, "Arrival")
        XCTAssertTrue(workspace.canStart)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    @MainActor
    func testLocalInspectionWithoutLookupOrWithNetworkFailure() async throws {
        for automatic in [false, true] {
            let http = CatalogHTTP { _ in
                XCTAssertTrue(automatic)
                throw URLError(.notConnectedToInternet)
            }
            let catalog = Catalog(preferences: CatalogPreferences(automatic: automatic, useApple: true), http: http)
            let workspace = Workspace(connection: CatalogConnection(catalog: catalog))
            let url = try fixture("mkv")
            XCTAssertTrue(workspace.accept([url]))
            let item = try XCTUnwrap(workspace.items.first)
            await item.lookupTask?.value
            XCTAssertEqual(item.lookupMessage != nil, automatic)
            XCTAssertEqual(item.metadata.name, "Dune")
            XCTAssertEqual(item.embeddedMetadata?.name, "Local title")
            XCTAssertEqual(item.tracks.count, 4)
            XCTAssertEqual(item.chapters.count, 2)
            XCTAssertFalse(item.loading)
            XCTAssertFalse(item.identifying)
        }
    }

    func testInvalidLengthDoesNotCreateFakeTracks() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mkv")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0x18, 0x53, 0x80, 0x67, 0xfe, 0x12]).write(to: url)
        let file = await FileInspection.read(url)
        XCTAssertNotNil(file.warning)
        XCTAssertTrue(file.chapters.isEmpty && file.tracks.isEmpty)
    }

    @MainActor
    func testFailedLookupDoesNotBlockNextFileInSameLane() async throws {
        let url = try fixture("mkv")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = directory.appendingPathComponent("Arrival.2016.mkv")
        try FileManager.default.copyItem(at: url, to: next)
        let http = CatalogHTTP { request in
            let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            let term = components?.queryItems?.first { $0.name == "term" }?.value
            guard term == "Arrival" else { throw URLError(.notConnectedToInternet) }
            return (Data(#"{"results":[{"trackId":4,"trackName":"Arrival","releaseDate":"2016-11-11"}]}"#.utf8), 200)
        }
        let catalog = Catalog(preferences: CatalogPreferences(useApple: true), http: http)
        let workspace = Workspace(connection: CatalogConnection(catalog: catalog))
        // The first and fourth files share a lane in a three-lane import.
        XCTAssertTrue(workspace.accept([url, url, url, next]))
        let tasks: [Task<Void, Never>] = workspace.items.compactMap { $0.lookupTask }
        XCTAssertEqual(tasks.count, 4)
        for task in tasks { await task.value }
        let first = try XCTUnwrap(workspace.items.first)
        XCTAssertNotNil(first.lookupMessage)
        XCTAssertEqual(first.chapters.count, 2)
        let last = try XCTUnwrap(workspace.items.last)
        XCTAssertEqual(last.metadata.name, "Arrival")
        XCTAssertEqual(last.metadata.source, .apple)
        XCTAssertNil(last.lookupMessage)
        XCTAssertTrue(workspace.items.allSatisfy { $0.lookupTask == nil })
        XCTAssertTrue(workspace.canStart)
    }

    @MainActor
    func testFolderImportFindsNestedVideos() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("Season 1", isDirectory: true)
        let package = root.appendingPathComponent("Tool.app", isDirectory: true)
        for folder in [nested, package, root.appendingPathComponent("Sample", isDirectory: true)] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let source = try fixture("mkv")
        for name in ["Film 10.mkv", "Film 2.MKV", ".hidden.mkv", "notes.txt", "Season 1/Dark.S01E01.mkv", "Tool.app/inside.mkv",
                     "film-sample.mkv", "Sample/clip.mkv", "Samples of Life.txt", "Resampled.mkv"] {
            try manager.copyItem(at: source, to: root.appendingPathComponent(name))
        }
        XCTAssertEqual(Workspace.videos(in: [root, nested]).map(\.lastPathComponent),
                       ["Film 2.MKV", "Film 10.mkv", "Resampled.mkv", "Dark.S01E01.mkv"])

        let catalog = Catalog(credentials: .empty, http: CatalogHTTP { _ in throw URLError(.notConnectedToInternet) })
        let workspace = Workspace(connection: CatalogConnection(catalog: catalog))
        await workspace.acceptFolders([root])
        XCTAssertEqual(workspace.items.count, 4)
        for item in workspace.items { await item.lookupTask?.value }
        XCTAssertTrue(workspace.items.allSatisfy { $0.tracks.count == 4 })

        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        try manager.createDirectory(at: empty, withIntermediateDirectories: false)
        await workspace.acceptFolders([empty])
        XCTAssertNotNil(workspace.importMessage)
        XCTAssertEqual(workspace.items.count, 4)
    }

    func testCodesAndFilenameNoise() {
        XCTAssertEqual(FileInspection.language("fa-IR"), "Persian")
        XCTAssertEqual(FileInspection.language("und"), "Unknown")
        XCTAssertEqual(FileInspection.language(nil), "Unknown")
        XCTAssertEqual(FileInspection.timestamp(59.9998), "00:01:00.000")
        XCTAssertEqual(FileInspection.timestamp(.nan), "—")
        let title = MediaTitle.filename("[Group] F1.2025.Dual.Audio.1080p.mkv")
        XCTAssertEqual(title.name, "F1")
        XCTAssertEqual(title.year, "2025")
        XCTAssertEqual(MediaTitle.filename("[Group] Dark.S01E02.WEBRip.mkv").name, "Dark")
    }
}
