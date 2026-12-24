import XCTest
@testable import miFlicks

final class WorkspaceTests: XCTestCase {
    func testEmptyQueueAndLoading() {
        let model = Workspace()
        XCTAssertEqual(model.inspector, .metadata)
        XCTAssertTrue(model.inspectorVisible)
        XCTAssertNil(model.selected)
        XCTAssertFalse(model.canStart)
        let batch = model.insert([.film], loading: true)
        XCTAssertNil(model.selected)
        XCTAssertFalse(model.canStart)
        model.finishLoading(batch)
        XCTAssertEqual(model.selected?.displayName, "F1")
        XCTAssertFalse(model.canStart, "Samples have no video payload")
    }

    func testEarlierBatchDoesNotStealSelection() {
        let model = Workspace()
        let first = model.insert([.film], loading: true)
        let second = model.insert([.episode], loading: true)
        model.finishLoading(second)
        model.finishLoading(first)
        XCTAssertEqual(model.selection, second.first)
    }

    func testFinishingAfterClearDoesNotRestoreRemovedVideos() {
        let model = Workspace()
        let batch = model.insert([.film], loading: true)
        model.clear()
        model.finishLoading(batch)
        XCTAssertNil(model.selection)
        XCTAssertFalse(model.canStart)
        XCTAssertTrue(model.items.isEmpty)
    }

    func testEditsStayWithEachQueueItem() throws {
        let model = Workspace()
        let ids = model.insert([.film, .film])
        let first = try XCTUnwrap(model.selected)
        first.output.titleOverride = "alternate"
        first.metadata.name = "Alternate title"
        first.chapters[0].title = "Opening"
        first.tracks[0].enabled = false
        model.step(by: 1)
        let second = try XCTUnwrap(model.selected)
        XCTAssertEqual(second.id, ids[1])
        XCTAssertEqual(second.metadata.name, "F1")
        XCTAssertEqual(second.exportFilename, "F1 (2160p UHD).m4v")
        XCTAssertNil(second.output.titleOverride)
        XCTAssertEqual(second.chapters[0].title, "Chapter 01")
        XCTAssertTrue(second.tracks[0].enabled)
        model.removeSelection()
        XCTAssertEqual(model.selected?.metadata.name, "Alternate title")
        XCTAssertEqual(model.selected?.exportFilename, "alternate (2160p UHD).m4v")
        XCTAssertEqual(model.selected?.chapters.first?.title, "Opening")
    }

    func testInputsUseOnlyNamesAndHaveNoSampleTracks() {
        let video = QueueItem(.placeholder(for: "my.video.mkv"))
        XCTAssertEqual(video.displayName, "my video")
        XCTAssertEqual(video.exportFilename, "my video.m4v")
        XCTAssertTrue(video.tracks.isEmpty)
        XCTAssertTrue(video.chapters.isEmpty)
    }

    func testDeletingTrackClearsLinkedTracks() throws {
        let video = QueueItem(.film)
        let stereo = try XCTUnwrap(video.tracks.first { $0.kind == .stereo })
        let surround = try XCTUnwrap(video.tracks.first { $0.kind == .surround })
        XCTAssertEqual(surround.linkedTrack, stereo.id)
        video.removeTrack(id: stereo.id)
        XCTAssertFalse(video.tracks.contains { $0.linkedTrack == stereo.id })
    }

    @MainActor
    func testEncodingLocksQueueUntilStopped() async throws {
        let model = Workspace.atLaunch(arguments: ["--sample", "--tab", "tracks"])
        XCTAssertEqual(model.inspector, .tracks)
        XCTAssertFalse(model.canStart)
        let folder = FileManager.default.temporaryDirectory
        let item = try XCTUnwrap(model.selected)
        item.sourceURL = folder.appendingPathComponent("source.mp4")
        let started = expectation(description: "Running encode")
        model.startEncoding(in: folder) { _, output, progress in
            XCTAssertEqual(output, folder)
            progress(0.35)
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            throw ExportFailure("Unexpected completion")
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(item.exportState, .encoding)
        XCTAssertTrue(model.isEncoding)
        model.removeSelection()
        model.clear()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertTrue(model.insert([.episode]).isEmpty)
        model.stopEncoding()
        await model.encodingTask?.value
        XCTAssertEqual(item.exportState, .cancelled)
        XCTAssertFalse(model.isEncoding)
        XCTAssertTrue(model.canStart)
        model.removeSelection()
        XCTAssertTrue(model.items.isEmpty)
    }

    func testExplicitSelectionCancelsPendingFocus() {
        let model = Workspace()
        let first = model.insert([.film])
        let loading = model.insert([.episode], loading: true)
        model.select(first.first)
        model.finishLoading(loading)
        XCTAssertEqual(model.selection, first.first)
        model.inspectorVisible = false
        model.show(.chapters)
        XCTAssertTrue(model.inspectorVisible)
        XCTAssertEqual(model.inspector, .chapters)
    }
}
