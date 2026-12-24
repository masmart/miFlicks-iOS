import XCTest
@testable import miFlicks

final class LookupTests: XCTestCase {
    func testNameResultsAndConfirmation() throws {
        let video = QueueItem(.placeholder(for: "video.mov"))
        var lookup = MetadataLookup(query: "  f1  ")
        XCTAssertEqual(lookup.selected?.label, "F1 (2025)")
        XCTAssertEqual(lookup.results.prefix(3).map(\.title), ["F1", "F1®", "F1-100"])
        XCTAssertTrue(lookup.results.allSatisfy { (0...1).contains($0.score) })
        lookup.select(1)
        XCTAssertEqual(video.displayName, "video")
        let match = try XCTUnwrap(lookup.selected)
        video.metadata = match.metadata(replacing: video.metadata)
        XCTAssertEqual(video.displayName, "F1®")
        XCTAssertEqual(video.metadata.year, "2025")
        XCTAssertEqual(video.exportFilename, "F1®.m4v")
        XCTAssertNil(video.output.titleOverride)
        XCTAssertEqual(video.original.metadata.name, "video")
    }

    func testNavigationAndEmptySearch() {
        var lookup = MetadataLookup(query: "F1")
        lookup.select(-1)
        XCTAssertEqual(lookup.selection, 0)
        lookup.select(100)
        XCTAssertEqual(lookup.selection, lookup.results.count - 1)
        lookup.query = "Unknown title"
        XCTAssertNil(lookup.selected)
        lookup.select(1)
        XCTAssertNil(lookup.selected)
        lookup.query = ""
        XCTAssertEqual(lookup.selection, 0)
        XCTAssertEqual(lookup.selected?.title, "F1")
    }

    func testLanguagePrioritizesMatchAndPreservesChosenImage() throws {
        var lookup = MetadataLookup(query: "F1")
        lookup.select(2)
        lookup.language = .persian
        XCTAssertEqual(lookup.selection, 0)
        let localized = try XCTUnwrap(lookup.selected)
        XCTAssertEqual(localized.title, "F1: فرمول یک")
        let video = QueueItem(.film)
        video.metadata.artwork = .visor
        video.metadata = localized.metadata(replacing: video.metadata)
        XCTAssertEqual(video.metadata.artwork, .visor)
        XCTAssertEqual(video.original.metadata.artwork, .racing)
        lookup.language = .english
        XCTAssertEqual(lookup.selected?.title, "F1")
    }

    func testAlternateYearDoesNotCopyFilmCredits() throws {
        let lookup = MetadataLookup(query: "2021")
        let short = try XCTUnwrap(lookup.selected).metadata(replacing: VideoDraft.film.metadata)
        XCTAssertEqual(short.name, "F1-100")
        XCTAssertEqual(short.year, "2021")
        XCTAssertTrue(short.people.isEmpty)
        XCTAssertNil(short.advanced["Content ID"])
    }

    func testShowLookupKeepsEpisodeTitleSeparate() throws {
        var lookup = MetadataLookup(query: "F1", showsOnly: true)
        XCTAssertNil(lookup.selected)
        lookup.query = "night shift"
        let match = try XCTUnwrap(lookup.selected)
        XCTAssertEqual(match.label, "The Night Shift (2026)")
        let info = match.metadata(replacing: Metadata(name: "Example"))
        XCTAssertEqual(info.show, "The Night Shift")
        XCTAssertEqual(info.name, "First Light")
        XCTAssertEqual(info.kind, "TV Show")
    }
}
