import Foundation

extension FileInspection {
    /// Reads the description that FFmpeg logs for its input. It knows every container the encoder can open.
    init?(report: String) {
        self.init()
        func groups(_ pattern: String, _ text: String) -> [String?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }

        struct Stream { var kind: String, language: String?, details: String, title: String? }
        enum Owner { case none, file, chapter, stream }
        var owner = Owner.none
        var streams: [Stream] = []
        var marks: [(start: Double, title: String?)] = []
        for line in report.split(whereSeparator: \.isNewline).map(String.init) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Input #0") { owner = .file; continue }
            if owner == .none { continue }
            if text.hasPrefix("Output #") || text.hasPrefix("Stream mapping") { break }
            if let found = groups(#"^Duration: (\d+):(\d+):([\d.]+)"#, text) {
                let parts = found.compactMap { $0.flatMap(Double.init) }
                if parts.count == 3 { duration = Self.timestamp(parts[0] * 3600 + parts[1] * 60 + parts[2]) }
            } else if let found = groups(#"^Chapter #\d+:\d+: start (-?[\d.]+)"#, text) {
                owner = .chapter
                marks.append((max(0, found[0].flatMap(Double.init) ?? 0), nil))
            } else if let found = groups(#"^Stream #0:\d+(?:\[0x[0-9a-f]+\])?(?:\((\w+)\))?: (\w+): (.+)$"#, text) {
                owner = .stream
                streams.append(Stream(kind: found[1] ?? "", language: found[0], details: found[2] ?? "", title: nil))
            } else if let value = groups(#"^title\s*: (.+)$"#, text)?[0] {
                switch owner {
                case .file: tags["title"] = value
                case .chapter: marks[marks.count - 1].title = value
                case .stream: streams[streams.count - 1].title = value
                case .none: break
                }
            }
        }
        for mark in marks { addChapter(seconds: mark.start, title: mark.title) }

        let names = ["h264": "H.264", "hevc": "HEVC", "av1": "AV1", "vp9": "VP9", "mpeg2video": "MPEG-2", "mpeg4": "MPEG-4",
                     "aac": "AAC", "ac3": "Dolby Digital", "eac3": "Dolby Digital Plus", "dts": "DTS", "truehd": "TrueHD",
                     "mp3": "MP3", "mp2": "MP2", "opus": "Opus", "vorbis": "Vorbis", "flac": "FLAC",
                     "subrip": "SubRip", "ass": "ASS", "ssa": "SSA", "mov_text": "3GPP", "webvtt": "WebVTT",
                     "hdmv_pgs_subtitle": "PGS", "dvd_subtitle": "VobSub", "dvb_subtitle": "DVB", "xsub": "XSUB"]
        let bitmaps: Set = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub", "dvb_teletext"]
        for stream in streams {
            let id = String(stream.details.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            let codec = names[id] ?? id
            let enabled = stream.details.contains("(default)") || !streams.contains { $0.kind == stream.kind && $0.details.contains("(default)") }
            switch stream.kind {
            case "Video":
                guard videoStream == nil, !stream.details.contains("(attached pic)"),
                      let size = groups(#"[ ,](\d{2,5})x(\d{2,5})(?:[ ,]|$)"#, stream.details) else { continue }
                video(codec: codec, width: size[0].flatMap { Int($0) } ?? 0, height: size[1].flatMap { Int($0) } ?? 0,
                      rate: groups(#"([\d.]+) fps"#, stream.details)?[0].flatMap(Double.init) ?? 0, name: stream.title, avcHeader: [])
                if id == "h264", let profile = groups(#"^h264 \(([^)]+)\)"#, stream.details)?[0] {
                    videoStream?.avcConfiguration = profile == "Constrained Baseline" ? "Baseline" : profile
                }
            case "Audio":
                let layout = groups(#"\d+ Hz, ([^,(]+)"#, stream.details)?[0]?.trimmingCharacters(in: .whitespaces) ?? ""
                let channels = ["mono": 1, "stereo": 2, "downmix": 2, "quad": 4, "hexagonal": 6, "octagonal": 8][layout]
                    ?? groups(#"^(\d+) channels"#, layout)?[0].flatMap { Int($0) }
                    ?? layout.split(separator: ".").compactMap { Int($0) }.reduce(0, +)
                addTrack(subtitle: false, codec: codec, language: stream.language, name: stream.title, channels: channels,
                         sampleRate: groups(#"(\d+) Hz"#, stream.details)?[0].flatMap(Double.init) ?? 0, enabled: enabled,
                         bitrate: (groups(#"(\d+) kb/s"#, stream.details)?[0].flatMap(Double.init) ?? 0) * 1000)
            case "Subtitle":
                addTrack(subtitle: true, codec: codec, language: stream.language, name: stream.title, enabled: enabled,
                         forced: stream.details.contains("(forced)"), encoding: bitmaps.contains(id) ? "Bitmap" : "Unicode (UTF-8)")
            default: continue
            }
        }
        guard videoStream != nil || !tracks.isEmpty else { return nil }
    }
}
