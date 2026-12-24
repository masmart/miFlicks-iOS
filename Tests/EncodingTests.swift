import AVFoundation
import XCTest
@testable import miFlicks

final class EncodingTests: XCTestCase {
    private func localItem(_ ext: String = "mkv", name: String = "Dune.2021.720p") async throws -> QueueItem {
        let url = try XCTUnwrap(Bundle(for: EncodingTests.self).url(forResource: name, withExtension: ext))
        let item = QueueItem(.placeholder(for: url.lastPathComponent))
        item.sourceURL = url
        item.install(await FileInspection.read(url))
        return item
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testNamesAreSafeAndAlwaysM4V() {
        for (input, expected) in [
            ("Movie.MKV", "Movie.m4v"), ("movie.m4v.mp4", "movie.m4v"),
            ("Dune.2021.720p.M4V", "Dune.2021.720p.m4v"), (" .m4v ", "Video.m4v"),
            (" پله آخر ", "پله آخر.m4v"), ("", "Video.m4v")
        ] {
            XCTAssertEqual(M4VFile.name(input), expected)
        }
        let malicious = M4VFile.name("../../tmp/clip.mov")
        XCTAssertFalse(malicious.contains("/"))
        XCTAssertTrue(malicious.hasSuffix(".m4v"))
        XCTAssertLessThan(M4VFile.name(String(repeating: "ف", count: 300)).utf8.count, 255)
    }

    func testTitleAndQualityFollowChangesUntilPublished() {
        let film = QueueItem(.film)
        film.metadata.name = "American Sniper"
        film.output.preset = .fullHD
        XCTAssertEqual(film.exportFilename, "American Sniper (1080p HD).m4v")
        film.output.preset = .hdHEVC
        XCTAssertEqual(film.exportFilename, "American Sniper (720p HD).m4v")
        film.output.titleOverride = "پله آخر (1080p HD).m4v"
        XCTAssertEqual(film.exportFilename, "پله آخر (720p HD).m4v")
        film.output.titleOverride = nil
        film.metadata.name = "   "
        XCTAssertEqual(film.exportFilename, "F1 (720p HD).m4v")
        let episode = QueueItem(.episode)
        XCTAssertEqual(episode.exportFilename, "The Night Shift · S01E02 · First Light (1080p HD).m4v")
        XCTAssertEqual(M4VFile.quality(width: 1920, height: 800), "1080p HD")
        XCTAssertEqual(M4VFile.quality(width: 1080, height: 1920), "1080p HD")
        XCTAssertEqual(M4VFile.quality(width: 3840, height: 1600), "2160p UHD")
        XCTAssertNil(M4VFile.quality(width: 0, height: 0))
        let long = M4VFile.name(String(repeating: "ف", count: 300), quality: "1080p HD")
        XCTAssertTrue(long.hasSuffix(" (1080p HD).m4v"))
        XCTAssertLessThan(long.utf8.count, 255)
    }

    func testEveryPresetForcesM4VContainer() async throws {
        let item = try await localItem()
        let folder = try temporaryFolder()
        let tags = folder.appendingPathComponent("meta.txt")
        let out = folder.appendingPathComponent("movie.m4v")
        for preset in VideoPreset.allCases {
            item.output.preset = preset
            let plan = try XCTUnwrap(EncodingPlan(item))
            let args = try plan.arguments(tags: tags, cover: nil, target: out)
            XCTAssertEqual(Array(args.suffix(5)), ["-f", "mp4", "-brand", "M4V ", out.path])
            XCTAssertTrue(args.contains(plan.source.path))
            let codec = preset.codec(for: try XCTUnwrap(item.original.video))
            let copy: Set<VideoPreset> = [.apple, .metadata, .metadataRename, .avc, .hd, .fullHD, .uhd]
            let encoder = copy.contains(preset) ? "copy" : (codec == "HEVC" ? "hevc_videotoolbox" : "h264_videotoolbox")
            XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-c:v:0")) + 1], encoder, preset.rawValue)
            XCTAssertEqual(args.contains("-filter:v:0"), !copy.contains(preset))
            XCTAssertThrowsError(try plan.arguments(tags: tags, cover: nil, target: tags))
        }
    }

    func testCopyDecisionsArePerStreamAndRespectOverrides() throws {
        var options = OutputOptions()
        let video = VideoStream(codec: "H.264", width: 1920, height: 800, avcConfiguration: "High@4.1")
        XCTAssertTrue(options.copiesVideo(video))
        XCTAssertTrue(options.copiesVideo(VideoStream(codec: "HEVC")))
        XCTAssertFalse(options.copiesVideo(VideoStream(codec: "VP9")))
        XCTAssertFalse(options.copiesVideo(VideoStream(codec: "H.264", avcConfiguration: "High 10@5")))
        XCTAssertTrue(options.copiesAudio(Track(kind: .stereo, input: "AAC, 2 ch")))
        XCTAssertTrue(options.copiesAudio(Track(kind: .surround, input: "Dolby Digital Plus, 6 ch")))
        XCTAssertFalse(options.copiesAudio(Track(kind: .surround, input: "DTS, 6 ch")))
        options.h264Level = "4.1"
        XCTAssertTrue(options.copiesVideo(video))
        options.h264Profile = "Main"
        XCTAssertFalse(options.copiesVideo(video))
        options.preset = .hd
        XCTAssertFalse(options.copiesVideo(video))
        options.preset = .fullHD
        XCTAssertTrue(options.copiesVideo(video))
        options.preset = .fullHDHQ
        XCTAssertFalse(options.copiesVideo(video))
    }

    /// The size and checksum of every packet. Timestamps differ between containers.
    private func streamHash(_ source: URL, map: String, in folder: URL) async throws -> [String] {
        let file = folder.appendingPathComponent(UUID().uuidString)
        try await EncoderRun().run(["-nostdin", "-loglevel", "error", "-protocol_whitelist", "file", "-i", source.path,
                                    "-map", map, "-c", "copy", "-f", "framecrc", file.path])
        let packets = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        XCTAssertFalse(packets.isEmpty)
        return packets.map { $0.split(separator: ",").dropFirst(4).prefix(2).joined() }
    }

    func testDefaultRemuxPreservesVideoAndAudioPacketsAndWritesAppleCredits() async throws {
        for ext in ["mkv", "mp4"] {
            let folder = try temporaryFolder()
            let item = try await localItem(ext)
            item.fastStart = ext == "mkv"
            for index in item.tracks.indices { item.tracks[index].enabled = true }
            item.metadata.people = [.actors: ["الف & ب", "Actor", "Actor"], .directors: ["Director"],
                                    .coDirectors: ["Co-director"], .writers: ["Writer"], .producers: ["Producer"]]
            item.metadata.sorting["Studio"] = "Example Studio"
            let tool = ext == "mkv" ? AppleMovieTags.encoder : "ابزار من"
            if ext == "mp4" { item.metadata.advanced["Encoding Tool"] = tool }
            let job = try XCTUnwrap(EncodingPlan(item))
            let result = try await M4VEncoder.encode(job, in: folder) { _ in }
            // The surround track becomes Dolby Digital with a stereo mix, so only stereo audio is copied.
            for map in ["0:V:0", "0:a:0"] {
                let before = try await streamHash(job.source, map: map, in: folder)
                let after = try await streamHash(result.url, map: map, in: folder)
                XCTAssertEqual(before, after, "\(ext) \(map)")
            }
            let data = try Data(contentsOf: result.url)
            let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            XCTAssertEqual(AppleMovieTags.encoder, "miFlicks " + version)
            let encoded = try XCTUnwrap(data.range(of: Data([0xa9, 0x74, 0x6f, 0x6f])))
            let start = encoded.upperBound + 16
            XCTAssertEqual(data[start..<(start + tool.utf8.count)], Data(tool.utf8))
            XCTAssertNil(data.range(of: Data([0xa9, 0x65, 0x6e, 0x63])))
            XCTAssertNil(data.range(of: Data("miFlicks-reserved-".utf8)))
            XCTAssertNotNil(data.range(of: Data("com.apple.iTunes".utf8)))
            XCTAssertNotNil(data.range(of: Data("iTunMOVI".utf8)))
            let xmlStart = try XCTUnwrap(data.range(of: Data("<?xml".utf8))).lowerBound
            let xmlEnd = try XCTUnwrap(data.range(of: Data("</plist>".utf8))).upperBound
            let plist = try PropertyListSerialization.propertyList(from: data[xmlStart..<xmlEnd], format: nil)
            let movie = try XCTUnwrap(plist as? [String: Any])
            XCTAssertEqual(movie["studio"] as? String, "Example Studio")
            XCTAssertEqual(movie["cast"] as? [[String: String]], [["name": "الف & ب"], ["name": "Actor"]])
            XCTAssertEqual(movie["directors"] as? [[String: String]], [["name": "Director"], ["name": "Co-director"]])
            XCTAssertEqual(movie["screenwriters"] as? [[String: String]], [["name": "Writer"]])
            XCTAssertEqual(movie["producers"] as? [[String: String]], [["name": "Producer"]])
            let reimport = await FileInspection.read(result.url)
            XCTAssertEqual(reimport.embeddedMetadata?.people[.actors], ["الف & ب", "Actor"])
            XCTAssertEqual(reimport.embeddedMetadata?.people[.directors], ["Director", "Co-director"])
        }
    }

    func testTrackReferencesReachTheFile() async throws {
        for fastStart in [false, true] {
            let folder = try temporaryFolder()
            let item = try await localItem()
            item.fastStart = fastStart
            for index in item.tracks.indices { item.tracks[index].enabled = true }
            let subtitle = item.tracks[3]
            var forced = subtitle.duplicate()
            forced.forced = "Yes"
            item.tracks.append(forced)
            item.tracks[1].subtitleTrack = subtitle.id
            item.tracks[2].subtitleTrack = subtitle.id
            item.tracks[3].linkedTrack = forced.id
            let plan = try XCTUnwrap(EncodingPlan(item))
            XCTAssertEqual(plan.trackLinks.map(\.kind), [.subtitle, .fallback, .subtitle, .forced])
            let result = try await M4VEncoder.encode(plan, in: folder) { _ in }
            XCTAssertTrue(result.warnings.isEmpty)
            let asset = AVURLAsset(url: result.url)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let texts = try await asset.loadTracks(withMediaType: .subtitle)
            XCTAssertEqual(audio.count, 3)
            XCTAssertEqual(texts.count, 2)
            let fallback = try await audio[2].loadAssociatedTracks(ofType: .audioFallback)
            XCTAssertEqual(fallback.map(\.trackID), [audio[1].trackID])
            for index in [1, 2] {
                let follower = try await audio[index].loadAssociatedTracks(ofType: .selectionFollower)
                XCTAssertEqual(follower.map(\.trackID), [texts[0].trackID])
            }
            let only = try await texts[0].loadAssociatedTracks(ofType: .forcedSubtitlesOnly)
            XCTAssertEqual(only.map(\.trackID), [texts[1].trackID])
            // Chapters, credits and every sample offset must survive the rewritten header.
            let file = await FileInspection.read(result.url)
            XCTAssertEqual(file.chapters.map(\.title), ["Arrival", "پایان"])
            let before = try await streamHash(plan.source, map: "0:V:0", in: folder)
            let after = try await streamHash(result.url, map: "0:V:0", in: folder)
            XCTAssertEqual(before, after)
            // A disabled target leaves no dangling reference.
            item.tracks[1].enabled = false
            item.tracks[3].enabled = false
            XCTAssertTrue(try XCTUnwrap(EncodingPlan(item)).trackLinks.isEmpty)
        }
    }

    func testEpisodeTagsReachTheFile() async throws {
        let folder = try temporaryFolder()
        let item = try await localItem()
        item.metadata.changeKind(to: "TV Show")
        XCTAssertEqual(item.metadata.name, "")
        XCTAssertNotNil(item.metadata.show.nonempty)
        item.metadata.show = "How I Met Your Mother"
        item.metadata.season = "1"
        item.metadata.episode = "2"
        item.metadata.seasonSynopsis = "پدری برای فرزندانش تعریف می‌کند"
        XCTAssertTrue(try XCTUnwrap(EncodingPlan(item)).metadataDocument().contains("title=Episode 2\n"))
        item.metadata.name = "Purple Giraffe"
        let result = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
        let file = await FileInspection.read(result.url)
        XCTAssertEqual(file.tags["show"], "How I Met Your Mother")
        XCTAssertEqual(file.tags["title"], "Purple Giraffe")
        XCTAssertEqual(file.tags["seasonDescription"], item.metadata.seasonSynopsis)
        // The app's own export keeps its episode title when it is added again.
        let again = QueueItem(.placeholder(for: "Show.S01E02.m4v"))
        again.install(file)
        XCTAssertEqual(again.metadata.name, "Purple Giraffe")
        item.metadata.name = ""
        item.metadata.changeKind(to: "Movie")
        XCTAssertEqual(item.metadata.name, "How I Met Your Mother")
        XCTAssertEqual(item.metadata.show, "")
    }

    func testSubtitleEncodingFixesOldPersianText() async throws {
        let folder = try temporaryFolder()
        let item = try await localItem(name: "Old")
        let index = try XCTUnwrap(item.tracks.firstIndex { $0.kind == .subtitle })
        XCTAssertTrue(item.tracks[index].hasTextEncoding)
        item.tracks[index].encoding = "Arabic (Windows-1256)"
        let result = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
        XCTAssertNotNil(try Data(contentsOf: result.url).range(of: Data("سلام دنيا".utf8)))
    }

    func testSubtitlesThatStartTogetherAreBothKept() async throws {
        let folder = try temporaryFolder()
        let url = try XCTUnwrap(Bundle(for: EncodingTests.self).url(forResource: "Overlap", withExtension: "mkv"))
        let item = QueueItem(.placeholder(for: "Overlap.mkv"))
        item.sourceURL = url
        item.install(await FileInspection.read(url))
        let result = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
        let data = try Data(contentsOf: result.url)
        for text in ["Left", "Right", "Third", "Song", "Talk", "End"] {
            XCTAssertNotNil(data.range(of: Data(text.utf8)), text)
        }
        let texts = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .subtitle)
        XCTAssertEqual(texts.count, 1)
    }

    func testProfileMenusShowTheResult() {
        var output = OutputOptions()
        let video = VideoStream(codec: "H.264", width: 1920, height: 800, avcConfiguration: "High@4.1")
        XCTAssertTrue(output.copiesVideo(video))
        XCTAssertEqual(output.avc(for: video).profile, "High")
        XCTAssertEqual(output.avc(for: video).level, "4.1")
        output.selectAVC(profile: "Main", level: "4.1", for: video)
        XCTAssertFalse(output.copiesVideo(video))
        XCTAssertEqual(output.avc(for: video).profile, "Main")
        XCTAssertEqual(output.avc(for: video).level, "4.1")
        output.selectAVC(profile: "High", level: "4.1", for: video)
        XCTAssertTrue(output.copiesVideo(video), "Choosing the source values again copies the video")
        XCTAssertEqual(output.avc(for: VideoStream(codec: "H.264", width: 1920, height: 800, avcConfiguration: "Main@4")).level, "4.0")
        for value in ["3.1", "4.0", "4.2", "5.1"] { XCTAssertTrue(OutputOptions.levels.contains(value)) }
        output.selectAVC(profile: "High", level: "3.1", for: video)
        XCTAssertFalse(output.copiesVideo(video))
        XCTAssertEqual(output.avc(for: video).level, "4.0", "1080p doesn't fit in level 3.1")
        output.preset = .sd
        XCTAssertEqual(output.level(for: video), "3.1")
    }

    func testHeaderProbeRecoversCompatibleStreamsWhenInspectionFails() async throws {
        let folder = try temporaryFolder()
        let item = try await localItem()
        item.install(FileInspection(warning: "Unknown container"))
        let plan = try XCTUnwrap(EncodingPlan(item))
        let result = try await M4VEncoder.encode(plan, in: folder) { _ in }
        XCTAssertFalse(result.warnings.isEmpty)
        for map in ["0:V:0", "0:a:0", "0:a:1"] {
            let before = try await streamHash(plan.source, map: map, in: folder)
            let after = try await streamHash(result.url, map: map, in: folder)
            XCTAssertEqual(before, after)
        }
    }

    func testColorReport() {
        func color(_ stream: String, _ extra: String = "") -> VideoColor {
            VideoColor(report: "Input #0, matroska\n  Stream #0:0: Video: mjpeg, yuvj420p (attached pic)\n  Stream #0:1: Video: \(stream)\n\(extra)")
        }
        let hdr = color("hevc (Main 10), yuv420p10le(tv, bt2020nc/bt2020/smpte2084, progressive), 3840x2160")
        XCTAssertEqual(hdr.transfer, "smpte2084")
        XCTAssertTrue(hdr.deep)
        XCTAssertFalse(hdr.dolbyVisionOnly)
        XCTAssertEqual(color("hevc, yuv420p10le(tv, bt2020nc/bt2020/arib-std-b67)").transfer, "arib-std-b67")
        let sdr = color("h264 (High), yuv420p(tv, bt709, progressive), 1920x1080")
        XCTAssertEqual(sdr, VideoColor())
        XCTAssertTrue(color("hevc, yuv420p10le(tv)", "      DOVI configuration record: version: 1.0, profile: 5, level: 6, compatibility id: 0").dolbyVisionOnly)
        XCTAssertFalse(color("hevc, yuv420p10le(tv)", "      DOVI configuration record: version: 1.0, profile: 8, level: 6, compatibility id: 1").dolbyVisionOnly)
    }

    func testConversionKeepsHDRInHEVCAndMapsItForH264() async throws {
        let folder = try temporaryFolder()
        for transfer in ["smpte2084", "arib-std-b67"] {
            let item = try await localItem(name: "HDR." + transfer)
            let source = try await M4VEncoder.color(of: XCTUnwrap(item.sourceURL))
            XCTAssertEqual(source.transfer, transfer)
            XCTAssertTrue(source.deep)

            // HQ presets always convert, even when the source codec already matches.
            item.output.preset = .fullHDHQHEVC
            let hevc = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
            XCTAssertTrue(hevc.warnings.isEmpty, hevc.warnings.joined())
            let kept = await M4VEncoder.color(of: hevc.url)
            XCTAssertEqual(kept, source)
            item.output.preset = .fullHD
            let avc = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
            XCTAssertTrue(avc.warnings.first?.contains("SDR") == true)
            let mapped = await M4VEncoder.color(of: avc.url)
            XCTAssertEqual(mapped, VideoColor())
            let header = try Data(contentsOf: avc.url)
            XCTAssertNil(header.range(of: Data("mdcv".utf8)), "SDR must not carry HDR mastering data")
            if transfer == "smpte2084" {
                let bytes = try Data(contentsOf: hevc.url)
                XCTAssertNotNil(bytes.range(of: Data("mdcv".utf8)), "HDR10 mastering data was lost")
            }
        }
    }

    func testHEVCIsCopiedWhenRewrapped() async throws {
        let folder = try temporaryFolder()
        let item = try await localItem()
        item.output.preset = .hevc
        let hevc = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(item)), in: folder) { _ in }
        let source = QueueItem(.placeholder(for: hevc.url.lastPathComponent))
        source.sourceURL = hevc.url
        source.install(await FileInspection.read(hevc.url))
        XCTAssertEqual(source.original.video?.codec, "HEVC")
        let copy = try await M4VEncoder.encode(XCTUnwrap(EncodingPlan(source)), in: folder) { _ in }
        let before = try await streamHash(hevc.url, map: "0:V:0", in: folder)
        let after = try await streamHash(copy.url, map: "0:V:0", in: folder)
        XCTAssertEqual(before, after)
    }

    func testTrackRemovalDoesNotRenumberInputsAndChaptersAreValidated() async throws {
        let item = try await localItem()
        let first = try XCTUnwrap(item.tracks.first)
        item.removeTrack(id: first.id)
        item.fastStart = true
        item.chapters[0].title = "First #1\n[CHAPTER]\nA=B"
        let job = try XCTUnwrap(EncodingPlan(item))
        let tags = try job.metadataDocument()
        XCTAssertTrue(tags.contains("First \\#1\\\n[CHAPTER]\\\nA\\=B"))
        let args = try job.arguments(tags: URL(fileURLWithPath: "/tmp/meta"), cover: nil,
                                     target: URL(fileURLWithPath: "/tmp/test.m4v"))
        XCTAssertFalse(args.contains("0:a:0"))
        XCTAssertTrue(args.contains("0:a:1"))
        XCTAssertTrue(args.contains("language=fas"))
        XCTAssertTrue(args.contains("0:s:0"))
        XCTAssertTrue(args.contains("+faststart"))
        for bad in ["00:00:00.000", "00:60:00.000", "00:00:02.500", "", "-1"] {
            item.chapters[1].time = bad
            let invalid = try XCTUnwrap(EncodingPlan(item))
            XCTAssertThrowsError(try invalid.metadataDocument())
        }
    }

    func testPublishingProtectsOriginalAndCollisions() throws {
        let dir = try temporaryFolder()
        let original = dir.appendingPathComponent("Video.m4v")
        try Data("source".utf8).write(to: original)
        for number in 2...3 {
            let staged = dir.appendingPathComponent("staged.m4v")
            try Data("complete".utf8).write(to: staged)
            let result = try M4VFile.publish(staged, in: dir, filename: "Video.MOV")
            XCTAssertEqual(result.lastPathComponent, "Video (\(number)).m4v")
            XCTAssertEqual(try Data(contentsOf: result), Data("complete".utf8))
        }
        XCTAssertEqual(try Data(contentsOf: original), Data("source".utf8))
    }

    func testRenamingAnMP4IsNotAnExport() async throws {
        let item = try await localItem("mp4")
        let original = try XCTUnwrap(item.sourceURL)
        let fake = try temporaryFolder().appendingPathComponent("fake.m4v")
        try FileManager.default.copyItem(at: original, to: fake)
        do {
            try await M4VFile.validate(fake, largeFile: true)
            XCTFail("An isom file was accepted")
        } catch is ExportFailure {}
    }

    @MainActor
    func testFailureContinuesAndCompletedItemsStaySavedUntilEdited() async throws {
        let queue = Workspace()
        let folder = try temporaryFolder()
        queue.insert([.placeholder(for: "bad.mkv"), .film, .placeholder(for: "good.mkv")])
        let first = queue.items[0]
        let last = queue.items[2]
        first.sourceURL = folder.appendingPathComponent("bad.mkv")
        last.sourceURL = folder.appendingPathComponent("good.mkv")
        queue.startEncoding(in: folder) { job, directory, progress in
            if job.source.lastPathComponent == "bad.mkv" { throw ExportFailure("Unreadable input") }
            progress(0.5)
            return ExportResult(url: directory.appendingPathComponent(M4VFile.name(job.exportTitle)))
        }
        await queue.encodingTask?.value
        XCTAssertEqual(first.exportState, .failed("Unreadable input"))
        XCTAssertTrue(last.exportState.saved)
        XCTAssertEqual(queue.pendingItems.map(\.id), [first.id])
        last.metadata.name = "Revised"
        XCTAssertEqual(queue.pendingItems.map(\.id), [first.id, last.id])
    }

    func testEncoderReportsFailuresAndStopsWhenCancelled() async throws {
        let folder = try temporaryFolder()
        let item = try await localItem()
        let source = try XCTUnwrap(item.sourceURL).path
        for _ in 0..<2 {
            do {
                try await EncoderRun().run(["-nostdin", "-loglevel", "error", "-i", folder.path + "/missing.mkv", "-f", "null", "-"])
                XCTFail("A missing file was accepted")
            } catch { XCTAssertTrue(error.localizedDescription.contains("No such file"), error.localizedDescription) }
            let progress = expectation(description: "Progress")
            progress.assertForOverFulfill = false
            let long = Task {
                try await EncoderRun().run(["-nostdin", "-loglevel", "error", "-stream_loop", "100000", "-i", source,
                                            "-map", "0:V:0", "-filter:v", "scale=1920:-2", "-f", "null", "-"], durationMS: 10_000_000) { _ in progress.fulfill() }
            }
            await fulfillment(of: [progress], timeout: 20)
            let start = Date.now
            long.cancel()
            do {
                _ = try await long.value
                XCTFail("The encoder ignored cancellation")
            } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertLessThan(Date.now.timeIntervalSince(start), 5)
        }
        // Runs that start together wait for each other.
        async let first = EncoderRun().run(["-nostdin", "-i", source, "-map", "0:V:0", "-f", "null", "-"])
        async let second = EncoderRun().run(["-nostdin", "-i", source, "-map", "0:a:0", "-f", "null", "-"])
        let logs = try await [first, second]
        XCTAssertTrue(logs.allSatisfy { $0.contains("Input #0, matroska") })
    }

    func testBitrateFollowsSizeQualityAndSource() {
        var output = OutputOptions()
        output.preset = .fullHD
        let video = VideoStream(codec: "MPEG-2", width: 1920, height: 1080, rate: 30)
        XCTAssertEqual(output.videoBitrate(hevc: false, for: video, source: nil), 8_000_000)
        XCTAssertEqual(output.videoBitrate(hevc: true, for: video, source: nil), 4_800_000)
        XCTAssertEqual(output.videoBitrate(hevc: false, for: video, source: 3_000_000), 3_000_000)
        output.preset = .hd
        let small = output.videoBitrate(hevc: false, for: video, source: nil)
        XCTAssertTrue((3_500_000...5_000_000).contains(small))
        output.preset = .hdHQ
        XCTAssertGreaterThan(output.videoBitrate(hevc: false, for: video, source: nil), small)
        XCTAssertEqual(output.videoBitrate(hevc: false, for: nil, source: 1), 300_000)
    }

    func testEncodeFixturesWithEveryPreset() async throws {
        let directory = try temporaryFolder()
        var expectedNames = Set<String>()
        var counts: [String: Int] = [:]
        for ext in ["mkv", "mp4"] {
            for (index, preset) in VideoPreset.allCases.enumerated() {
                let item = try await localItem(ext)
                item.output.preset = preset
                item.metadata.name = "A new title"
                item.metadata.artwork = .racing
                item.fastStart = index.isMultiple(of: 2)
                item.chapters[0].title = "صحنه اول"
                for index in item.tracks.indices {
                    item.tracks[index].enabled = item.tracks[index].language == "Persian"
                }
                let plan = try XCTUnwrap(EncodingPlan(item))
                let before = try Data(contentsOf: plan.source)
                let result = try await M4VEncoder.encode(plan, in: directory) { _ in }
                XCTAssertEqual(result.url.pathExtension, "m4v")
                XCTAssertTrue(result.warnings.isEmpty)
                let data = try Data(contentsOf: result.url)
                XCTAssertEqual(data.subdata(in: 4..<12), Data("ftypM4V ".utf8))
                XCTAssertTrue(data.range(of: Data("covr".utf8)) != nil)
                let file = await FileInspection.read(result.url)
                XCTAssertEqual(file.videoStream?.codec, preset.codec(for: try XCTUnwrap(item.original.video)), preset.rawValue)
                XCTAssertEqual(file.videoStream?.height, preset.heightLimit == 480 ? 480 : 720, preset.rawValue)
                XCTAssertEqual(file.tags["title"], "A new title")
                XCTAssertEqual(file.chapters.map(\.title), ["صحنه اول", "پایان"])
                let sound = file.tracks.filter { $0.kind != .subtitle }
                XCTAssertEqual(Set(sound.map(\.language)), ["Persian"])
                if [.metadata, .metadataRename].contains(preset) {
                    XCTAssertEqual(sound.map(\.codec), ["AAC", "AAC"], "The 5.1 source is copied and offers a new mix")
                } else if [.universal, .iPod, .iPhone].contains(preset) {
                    XCTAssertEqual(sound.map(\.codec), ["AAC"], preset.rawValue)
                    XCTAssertEqual(sound.map(\.channels), [2], preset.rawValue)
                } else {
                    XCTAssertEqual(sound.map(\.codec), ["AAC", "Dolby Digital"], preset.rawValue)
                    XCTAssertEqual(sound.map(\.channels), [2, 6], preset.rawValue)
                }
                XCTAssertEqual(file.tracks.filter { $0.kind == .subtitle }.map(\.language), ["Persian"])
                XCTAssertEqual(try Data(contentsOf: plan.source), before)
                let expected = preset == .metadata ? "Dune.2021.720p"
                    : preset.heightLimit == 480 ? "A new title (480p SD)" : "A new title (720p HD)"
                counts[expected, default: 0] += 1
                let number = counts[expected, default: 0]
                let suffix = number == 1 ? "" : " (\(number))"
                let filename = expected + suffix + ".m4v"
                XCTAssertEqual(result.url.lastPathComponent, filename)
                expectedNames.insert(filename)
            }
        }
        let results = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(results), expectedNames)
    }
}
