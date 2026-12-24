import Foundation

/// Bit depth and dynamic range of the source, as reported by the encoder. Containers
/// often omit them, so they are read from the stream itself before a conversion.
struct VideoColor: Equatable {
    /// smpte2084 for HDR10 and Dolby Vision, arib-std-b67 for HLG, nil for SDR.
    var transfer: String?
    var deep = false
    /// Dolby Vision profile 5 has no HDR10 or SDR picture to fall back on.
    var dolbyVisionOnly = false

    init() {}

    init(report: String) {
        let lines = report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let stream = lines.first(where: {
            $0.hasPrefix("Stream #0:") && $0.contains("Video:") && !$0.contains("attached pic")
        }) else { return }
        transfer = ["smpte2084", "arib-std-b67"].first { stream.contains($0) }
        deep = stream.range(of: #"(?:p|gray|p0)1[0246](?:le|be)"#, options: .regularExpression) != nil
        dolbyVisionOnly = lines.contains { $0.hasPrefix("DOVI configuration record") && $0.contains("profile: 5,") }
    }
}

extension Track {
    static let encodings = ["Arabic (Windows-1256)": "CP1256", "Western (Windows-1252)": "CP1252",
                            "Western (ISO-8859-1)": "ISO-8859-1", "Central European (Windows-1250)": "CP1250",
                            "Cyrillic (Windows-1251)": "CP1251", "Greek (Windows-1253)": "CP1253",
                            "Turkish (Windows-1254)": "CP1254", "Hebrew (Windows-1255)": "CP1255"]

    /// Only text subtitles in Matroska can use an older encoding. Other formats define Unicode.
    var hasTextEncoding: Bool { kind == .subtitle && ["SubRip", "ASS", "SSA"].contains(codec) }
}

/// A snapshot for one run. Only the built-in encoder receives the source URL.
struct EncodingPlan {
    let source: URL
    private let sourceBitrate: Int?
    let exportTitle: String
    let output: OutputOptions
    private(set) var video: VideoStream?
    var color = VideoColor()
    private var fallbackAudio: [String] = []
    let durationMS: Int?
    let metadata: Metadata
    let chapters: [Chapter]
    let tracks: [Track]
    let inspectionFailed: Bool
    let fastStart: Bool
    let largeFile: Bool

    init?(_ item: QueueItem) {
        guard let source = item.sourceURL, source.isFileURL else { return nil }
        self.source = source
        exportTitle = item.exportTitle
        output = item.output
        video = item.original.video
        let duration = Self.milliseconds(item.original.duration)
        durationMS = duration
        sourceBitrate = duration.flatMap { ms in
            item.sourceStamp.flatMap { ms > 0 ? Int(Double($0.byteCount) * 8000 / Double(ms)) : nil }
        }
        metadata = item.metadata
        chapters = item.chapters
        tracks = item.tracks
        inspectionFailed = item.fileWarning != nil
        fastStart = item.fastStart
        largeFile = item.largeFile
    }

    var convertsVideo: Bool {
        guard let video else { return true }
        return !output.copiesVideo(video)
    }

    private var targetsHEVC: Bool {
        output.codec(for: video ?? VideoStream(codec: "Unknown")) == "HEVC"
    }

    /// H.264 exports are 8-bit SDR. HEVC keeps the source's depth and HDR.
    var mapsToSDR: Bool { convertsVideo && !targetsHEVC && color.transfer != nil }

    var hasBitmapSubtitles: Bool {
        tracks.contains { $0.enabled && $0.kind == .subtitle && $0.encoding == "Bitmap" }
    }

    // When the system inspector cannot open a container, the built-in helper
    // can still report stream types without decoding the entire file.
    mutating func applyStreamHeaders(_ headers: String) {
        guard inspectionFailed || video == nil else { return }
        let codecs = headers.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("#codec_id "), let colon = line.firstIndex(of: ":") else { return nil }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = codecs.first else { return }
        if first == "h264" || first == "hevc" {
            video = VideoStream(codec: first == "h264" ? "H.264" : "HEVC")
        }
        if inspectionFailed { fallbackAudio = Array(codecs.dropFirst()) }
    }

    // The encoder has no network support. The whitelist also limits references inside a file to local files.
    func arguments(tags: URL, cover: URL?, target: URL) throws -> [String] {
        guard target.pathExtension == "m4v" else { throw ExportFailure("Expected an .m4v destination.") }
        var args = ["-hide_banner", "-nostdin", "-loglevel", "error", "-nostats", "-n",
                    "-xerror"]
        for track in inspectionFailed ? [] : output.exported(tracks) where track.kind == .subtitle && track.hasTextEncoding {
            // The decoder would otherwise reject or garble text that isn't Unicode.
            if let code = Track.encodings[track.encoding], let index = track.sourceIndex {
                args += ["-sub_charenc:s:\(index)", code]
            }
        }
        args += ["-protocol_whitelist", "file", "-i", source.path,
                    "-f", "ffmetadata", "-protocol_whitelist", "file", "-i", tags.path]
        if let cover {
            args += ["-f", "image2", "-pattern_type", "none", "-protocol_whitelist", "file", "-i", cover.path]
        }
        args += ["-map", "0:V:0", "-map_metadata", "1",
                 "-map_chapters", chapters.isEmpty ? (inspectionFailed ? "0" : "-1") : "1"]
        args += try videoOptions()
        args += try trackOptions()
        if cover != nil {
            args += ["-map", "2:v:0", "-c:v:1", "copy", "-disposition:v:1", "attached_pic"]
        }
        if fastStart { args += ["-movflags", "+faststart"] }
        // The raw "m4v" muxer is an elementary stream. Use the ISO media muxer
        // with Apple's four-byte video brand, including its trailing space.
        return args + ["-fflags", "+bitexact", "-f", "mp4", "-brand", "M4V ", target.path]
    }

    private func videoOptions() throws -> [String] {
        let hevc = targetsHEVC
        var args = ["-tag:v:0", hevc ? "hvc1" : "avc1"]
        if let video, output.copiesVideo(video) {
            return args + ["-c:v:0", "copy"]
        }
        if output.updatesMetadataOnly {
            throw ExportFailure("Update Metadata needs H.264 or HEVC video. Use Apple compatible to convert this source.")
        }

        if color.dolbyVisionOnly {
            throw ExportFailure("This Dolby Vision profile 5 video would lose its colors when converted. Use Apple compatible to copy it unchanged.")
        }

        let bitrate = output.videoBitrate(hevc: hevc, for: video, source: sourceBitrate)
        // Keyframes every 240 frames at most. FFmpeg's default for this encoder is 12, which wastes bits.
        args += ["-c:v:0", hevc ? "hevc_videotoolbox" : "h264_videotoolbox",
                 "-pix_fmt:v:0", hevc && color.deep ? "p010le" : "yuv420p",
                 "-b:v:0", String(bitrate), "-maxrate:v:0", String(bitrate * 5 / 2), "-g:v:0", "240"]
        if hevc {
            // Dolby Vision data doesn't survive a conversion. The HDR10 or HLG picture does.
            args += ["-profile:v:0", color.deep ? "main10" : "main", "-bf:v:0", "3"]
        } else {
            args += ["-profile:v:0", output.profile.lowercased(), "-bf:v:0", output.profile == "Baseline" ? "0" : "3"]
            if let video, video.width > 0, video.height > 0, OutputOptions.levels.contains(output.level(for: video)) {
                args += ["-level:v:0", output.level(for: video)]
            }
        }
        // Evaluate against decoded dimensions after FFmpeg applies display rotation.
        // Never upscale and use even dimensions for 4:2:0, including odd-sized inputs.
        let ratio: String
        if let height = output.heightLimit {
            let width = height == 480 ? 854 : height * 16 / 9
            ratio = "min(1,min(\(width)/max(iw,ih),\(height)/min(iw,ih)))"
        } else {
            ratio = "1"
        }
        var filter = "scale=w='max(2,round(iw*\(ratio)/2)*2)':h='max(2,round(ih*\(ratio)/2)*2)'"
        if mapsToSDR, let transfer = color.transfer {
            // Convert to linear light, compress highlights, then encode as Rec. 709.
            filter += ",zscale=tin=\(transfer):pin=bt2020:min=bt2020nc:rin=tv:t=linear:npl=100,format=gbrpf32le"
                + ",zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
                // Leftover mastering data would make players treat the result as HDR.
                + ",sidedata=mode=delete"
        }
        return args + ["-filter:v:0", filter]
    }

    private func trackOptions() throws -> [String] {
        if inspectionFailed {
            // AVFoundation may not know this container. Do not silently drop all audio.
            var args = ["-map", "0:a?"]
            if fallbackAudio.isEmpty { return args + ["-c:a", "aac", "-b:a", "256k"] }
            for (index, codec) in fallbackAudio.enumerated() {
                let name = ["aac": "AAC", "ac3": "Dolby Digital", "eac3": "Dolby Digital Plus"][codec] ?? codec
                args += try audioOptions(Track(kind: .stereo, input: name), spec: "a:\(index)")
            }
            return args
        }
        var audio = 0, subtitles = 0
        var args: [String] = []
        for track in output.exported(tracks) {
            let subtitle = track.kind == .subtitle
            guard let input = track.sourceIndex else {
                throw ExportFailure("A sample track has no source. Remove it before encoding.")
            }
            let type = subtitle ? "s" : "a"
            let index = subtitle ? subtitles : audio
            let spec = "\(type):\(index)"
            args += ["-map", "0:\(type):\(input)"]
            if let language = CatalogLanguage(rawValue: track.language) {
                args += ["-metadata:s:\(spec)", "language=" + language.threeLetterCode]
            } else if track.language == "Unknown" {
                args += ["-metadata:s:\(spec)", "language=und"]
            }
            args += ["-metadata:s:\(spec)", "handler_name=" + (track.sourceLabel?.nonempty ?? track.kind.rawValue)]
            if subtitle {
                args += ["-c:\(spec)", "mov_text", "-disposition:\(spec)", track.forced == "Yes" ? "forced" : "0",
                         "-bsf:\(spec)", Self.subtitleTiming]
                subtitles += 1
            } else {
                args += try audioOptions(track, spec: spec)
                args += ["-disposition:\(spec)", audio == 0 ? "default" : "0"]
                audio += 1
            }
        }
        return args
    }

    /// M4V shows one subtitle at a time, and `-xerror` stops at two that start together. Such lines share
    /// their time: the first keeps half of it and the next one follows.
    private static let subtitleTiming: String = {
        let share = #"max(1\,min(DURATION\,PREV_OUTDURATION)/2)"#
        return #"setts=ts=if(gt(DTS\,PREV_OUTDTS)\,DTS\,PREV_OUTDTS+"# + share
            + #"):duration=if(gt(DTS\,PREV_OUTDTS)\,DURATION\,max(1\,DTS+DURATION-PREV_OUTDTS-"# + share + "))"
    }()

    private func audioOptions(_ track: Track, spec: String) throws -> [String] {
        if output.copiesAudio(track) { return ["-c:\(spec)", "copy"] }
        guard !output.updatesMetadataOnly else {
            throw ExportFailure("This audio cannot be copied to M4V. Choose Apple compatible or disable that track.")
        }
        let bitrate = output.custom?.audioBitrate ?? 160
        if track.kind == .surround && output.allowsSurround {
            // Dolby Digital holds up to 5.1 channels.
            return ["-c:\(spec)", "ac3", "-b:\(spec)", "640k"] + (track.channels > 6 ? ["-ac:\(spec)", "6"] : [])
        }
        let mix = track.kind == .surround || track.channels > 2
        return ["-c:\(spec)", "aac", "-b:\(spec)", "\(bitrate)k"] + (mix ? ["-ac:\(spec)", "2"] : [])
    }

    /// References between the exported audio and subtitle tracks, by position after the video.
    var trackLinks: [TrackLink] {
        guard !inspectionFailed else { return [] }
        let exported = output.exported(tracks)
        func position(_ id: UUID?, _ kind: Track.Kind) -> Int? {
            id.flatMap { id in exported.firstIndex { $0.id == id && $0.kind == kind } }
        }
        return exported.enumerated().flatMap { index, track -> [TrackLink] in
            var links: [TrackLink] = []
            if track.kind == .subtitle {
                if let target = position(track.linkedTrack, .subtitle) { links.append(TrackLink(from: index, to: target, kind: .forced)) }
                return links
            }
            if track.kind == .surround, let target = position(track.linkedTrack, .stereo) {
                links.append(TrackLink(from: index, to: target, kind: .fallback))
            }
            if let target = position(track.subtitleTrack, .subtitle) { links.append(TrackLink(from: index, to: target, kind: .subtitle)) }
            return links
        }
    }

    static func milliseconds(_ timestamp: String) -> Int? {
        let parts = timestamp.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let h = Int(parts[0]), (0...300_000).contains(h),
              let m = Int(parts[1]), (0...59).contains(m), let seconds = Double(parts[2]),
              (0..<60).contains(seconds), seconds.isFinite else { return nil }
        return (h * 3600 + m * 60) * 1000 + Int((seconds * 1000).rounded())
    }

    /// Apple's HD flag. A smaller export must not claim the resolution of its source.
    private var hdTag: Int? {
        guard let tag = ["HD 720p": 1, "HD 1080p": 2, "4K": 3][metadata.definition] else { return nil }
        guard let size = video?.outputSize(limit: output.heightLimit) else { return tag }
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let actual = long >= 3840 || short >= 2160 ? 3 : long >= 1920 || short >= 1080 ? 2 : long >= 1280 || short >= 720 ? 1 : 0
        return min(tag, actual) > 0 ? min(tag, actual) : nil
    }

    func metadataDocument(reservation: String? = nil) throws -> String {
        let info = metadata
        // Players show an empty title as blank. Name an unknown episode by its number.
        let title = info.kind == "TV Show" && info.name.nonempty == nil
            ? info.episodeNumber.map { "Episode \($0.episode)" } ?? info.show : info.name
        var fields = [
            "title": title, "date": info.releaseDate.nonempty ?? info.year,
            "genre": info.genre, "comment": info.comment, "description": info.tagline.nonempty ?? info.synopsis,
            "synopsis": info.synopsis, "copyright": info.advanced["Copyright"] ?? "",
            "media_type": info.kind == "TV Show" ? "10" : "9"
        ]
        fields["lyrics"] = reservation
        fields["hd_video"] = hdTag.map(String.init)
        if info.kind == "TV Show" {
            fields["show"] = info.show
            if let number = info.episodeNumber {
                fields["season_number"] = String(number.season)
                fields["episode_sort"] = String(number.episode)
            }
        }
        for (key, tag) in ["Album": "album", "Artist": "artist", "Album Artist": "album_artist",
                           "Composer": "composer", "Grouping": "grouping", "TV Network": "network",
                           "Sort Album": "sort_album", "Sort Artist": "sort_artist", "Sort Name": "sort_name"] {
            fields[tag] = info.sorting[key]
        }
        for key in ["Track", "Disc"] {
            if let number = info.sorting[key + " Number"]?.nonempty {
                fields[key.lowercased()] = number + (info.sorting[key + " Count"]?.nonempty.map { "/" + $0 } ?? "")
            }
        }
        var lines = [";FFMETADATA1"]
        for key in fields.keys.sorted() {
            if let value = fields[key]?.nonempty { lines.append(key + "=" + Self.escaped(value)) }
        }
        let starts = try chapters.enumerated().map { index, chapter -> Int in
            guard let time = Self.milliseconds(chapter.time) else {
                throw ExportFailure("Chapter \(index + 1) needs a time in HH:MM:SS.mmm format.")
            }
            return time
        }
        for (index, chapter) in chapters.enumerated() {
            let start = starts[index]
            let end = index + 1 < starts.count ? starts[index + 1] : durationMS
            guard let end, end > start else {
                throw ExportFailure("Chapter times must increase and stay within the video duration.")
            }
            lines += ["[CHAPTER]", "TIMEBASE=1/1000", "START=\(start)", "END=\(end)",
                      "title=" + Self.escaped(chapter.title)]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escaped(_ value: String) -> String {
        var result = ""
        for character in value.replacingOccurrences(of: "\r\n", with: "\n") where character != "\0" {
            if "\\=;#\n".contains(character) { result.append("\\") }
            result.append(character == "\r" ? " " : character)
        }
        return result
    }
}
