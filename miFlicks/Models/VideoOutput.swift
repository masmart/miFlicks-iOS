import Foundation

/// All presets use the same M4V container.
enum VideoPreset: String, CaseIterable, Identifiable {
    case apple = "Apple compatible"
    case uhd = "2160p", fullHD = "1080p", hd = "720p", sd = "480p"
    case uhdHQ = "2160p HQ", fullHDHQ = "1080p HQ", hdHQ = "720p HQ"
    case uhdHEVC = "2160p (HEVC)", fullHDHEVC = "1080p (HEVC)", hdHEVC = "720p (HEVC)"
    case uhdHQHEVC = "2160p HQ (HEVC)", fullHDHQHEVC = "1080p HQ (HEVC)", hdHQHEVC = "720p HQ (HEVC)"
    case universal = "Universal (Legacy)", iPod = "iPod (Legacy)", iPhone = "iPhone (Legacy)"
    case iPad = "iPad (Legacy)", appleTV = "Apple TV (Legacy)"
    case metadata = "Update Metadata", metadataRename = "Update Metadata and Rename", avc = "H.264", hevc = "HEVC"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .apple, .universal: return "apple.logo"
        case .iPod: return "ipod"
        case .iPhone: return "iphone"
        case .iPad: return "ipad"
        case .appleTV: return "appletv.fill"
        case .metadata, .metadataRename: return "tag"
        case .avc, .hevc: return "film"
        case .uhd, .uhdHQ, .uhdHEVC, .uhdHQHEVC: return "4k.tv.fill"
        default: return "tv.fill"
        }
    }

    var heightLimit: Int? {
        switch self {
        case .uhd, .uhdHQ, .uhdHEVC, .uhdHQHEVC: return 2160
        case .fullHD, .fullHDHQ, .fullHDHEVC, .fullHDHQHEVC: return 1080
        case .hd, .hdHQ, .hdHEVC, .hdHQHEVC, .iPad, .appleTV: return 720
        case .sd, .universal, .iPod, .iPhone: return 480
        case .apple, .metadata, .metadataRename, .avc, .hevc: return nil
        }
    }

    func codec(for source: VideoStream) -> String {
        switch self {
        case .metadata, .metadataRename: return source.codec
        case .apple: return source.codec == "HEVC" ? "HEVC" : "H.264"
        case .hevc, .uhdHEVC, .fullHDHEVC, .hdHEVC, .uhdHQHEVC, .fullHDHQHEVC, .hdHQHEVC:
            return "HEVC"
        default: return "H.264"
        }
    }

    var defaultProfile: String {
        switch self {
        case .iPod, .iPhone, .universal: return "Baseline"
        case .appleTV, .iPad: return "Main"
        default: return "High"
        }
    }

    /// The order used in Settings.
    static let listed: [VideoPreset] = [.metadata, .metadataRename] + allCases.filter { ![.metadata, .metadataRename].contains($0) }

    var summary: String {
        switch self {
        case .metadata: return "Keep the filename and video"
        case .metadataRename: return "Keep the video, name from title"
        case .apple: return "Copy compatible video, convert the rest"
        case .avc: return "H.264 at the original size"
        case .hevc: return "HEVC at the original size"
        case .universal, .iPod, .iPhone, .iPad, .appleTV: return "H.264 for older devices"
        default:
            let codec = rawValue.contains("HEVC") ? "HEVC" : "H.264"
            return codec + " up to \(heightLimit ?? 0)p" + (rawValue.contains(" HQ") ? ", higher quality" : "")
        }
    }

    /// The same settings as an editable preset, for display and as a starting point for a copy.
    var template: CustomPreset {
        var preset = CustomPreset(name: rawValue, details: summary, heightLimit: heightLimit)
        switch codec(for: VideoStream(codec: "Unknown")) {
        case "HEVC": preset.codec = .hevc
        case "H.264" where self != .apple: preset.codec = .h264
        default: preset.codec = .automatic
        }
        let legacy = [.universal, .iPod, .iPhone, .iPad, .appleTV].contains(self)
        if rawValue.contains(" HQ") { preset.quality = 0.7 }
        preset.passthrough = !legacy && !rawValue.contains(" HQ")
        return preset
    }

    static func level(limit: Int?, for video: VideoStream) -> String {
        switch limit ?? min(video.width, video.height) {
        case 1...720: return video.rate > 30 ? "3.2" : "3.1"
        case 1081...: return video.rate > 30 ? "5.2" : "5.1"
        default: return "4.2"
        }
    }
}

struct VideoStream: Equatable {
    var codec: String
    var width = 0
    var height = 0
    var rate = 0.0
    var name: String?
    var avcConfiguration: String?

    // In AVCDecoderConfigurationRecord the profile and level are bytes 1 and 3.
    static func profileLevel(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 4, bytes[0] == 1, bytes[3] > 0 else { return nil }
        let profiles: [UInt8: String] = [66: "Baseline", 77: "Main", 88: "Extended", 100: "High",
                                         110: "High 10", 122: "High 4:2:2", 244: "High 4:4:4"]
        guard let profile = profiles[bytes[1]] else { return nil }
        let value = Int(bytes[3])
        let level = value % 10 == 0 ? "\(value / 10)" : "\(value / 10).\(value % 10)"
        return profile + "@" + level
    }

    func outputSize(limit: Int?) -> (width: Int, height: Int)? {
        guard width > 0, height > 0, width <= 65536, height <= 65536 else { return nil }
        guard let limit else { return (width, height) }
        // Fit in the preset's bounding box, including rotated and widescreen sources.
        let longEdge = limit == 480 ? 854 : limit * 16 / 9
        let ratio = min(1.0, Double(longEdge) / Double(max(width, height)),
                        Double(limit) / Double(min(width, height)))
        guard ratio < 1 else { return (width, height) }
        func even(_ value: Int) -> Int { max(2, Int((Double(value) * ratio / 2).rounded()) * 2) }
        return (even(width), even(height))
    }

    func dimensions(limit: Int?) -> String? {
        guard let size = outputSize(limit: limit) else { return limit.map { "\($0)p" } }
        return "\(size.width) × \(size.height)"
    }

    func description(duration: String, output: OutputOptions? = nil) -> String {
        let target = output?.codec(for: self) ?? codec
        var headline = target
        if target == "H.264" {
            if let output, !output.updatesMetadataOnly {
                headline += " (\(output.profile)@\(output.level(for: self)))"
            } else if let avcConfiguration {
                headline += " (\(avcConfiguration))"
            }
        }
        if output?.highQuality == true { headline += " HQ" }
        var values = [headline]
        if duration != "—" { values.append(duration) }
        if let size = dimensions(limit: output?.heightLimit) { values.append(size) }
        if rate.isFinite && rate > 0 { values.append(String(format: "%.2f fps", rate)) }
        return values.joined(separator: ", ")
    }
}

extension OutputOptions {
    static let profiles = ["Baseline", "Main", "High"]
    static let levels = ["3.1", "3.2", "4.0", "4.1", "4.2", "5.0", "5.1", "5.2"]

    var choice: PresetChoice {
        get { custom.map(PresetChoice.custom) ?? .builtIn(preset) }
        set {
            switch newValue {
            case .builtIn(let value):
                custom = nil
                preset = value
            case .custom(let value): custom = value
            }
        }
    }

    var updatesMetadataOnly: Bool { custom == nil && (preset == .metadata || preset == .metadataRename) }
    var keepsSourceName: Bool { custom == nil && preset == .metadata && titleOverride?.nonempty == nil }
    var highQuality: Bool { custom == nil && preset.rawValue.contains(" HQ") }

    var heightLimit: Int? {
        if let custom { return custom.heightLimit }
        return preset.heightLimit
    }

    func codec(for source: VideoStream) -> String {
        guard let custom else { return preset.codec(for: source) }
        switch custom.codec {
        case .automatic: return source.codec == "HEVC" ? "HEVC" : "H.264"
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        }
    }

    func rateFactor(hevc: Bool) -> Int {
        if let custom { return custom.rateFactor(hevc: hevc) }
        return hevc ? (highQuality ? 20 : 24) : (highQuality ? 17 : 20)
    }

    /// Apple's hardware encoder works with a bit rate instead of a rate factor. The factor picks it:
    /// 8 Mbps for 1080p at 30 fps in H.264, twice that for every 6 points less, and 40% less for HEVC.
    func videoBitrate(hevc: Bool, for video: VideoStream?, source: Int?) -> Int {
        let size = video?.outputSize(limit: heightLimit) ?? ((heightLimit ?? 1080) * 16 / 9, heightLimit ?? 1080)
        let rate = video.map { $0.rate.isFinite && $0.rate > 0 ? min($0.rate, 120) : 30 } ?? 30
        let area = Double(size.width * size.height) / (1920 * 1080)
        let steps = Double((hevc ? 24 : 20) - rateFactor(hevc: hevc)) / 6
        let target = (hevc ? 4_800_000 : 8_000_000) * pow(area, 0.8) * pow(rate / 30, 0.6) * pow(2, steps)
        // Bits beyond the source's own rate can't add detail.
        return Int(max(300_000, min(target, Double(source ?? .max))))
    }

    var allowsSurround: Bool { custom?.surround ?? ![.universal, .iPod, .iPhone].contains(preset) }

    /// The profile and level the file will have. A copied video keeps its own.
    func avc(for video: VideoStream) -> (profile: String, level: String) {
        if copiesVideo(video), let own = Self.sourceAVC(video) { return own }
        return (profile, level(for: video))
    }

    mutating func selectAVC(profile: String, level: String, for video: VideoStream) {
        h264Profile = nil
        h264Level = nil
        // Going back to the untouched values also goes back to copying.
        guard avc(for: video) != (profile, level) else { return }
        h264Profile = profile
        h264Level = level
    }

    private static func sourceAVC(_ video: VideoStream) -> (profile: String, level: String)? {
        let parts = video.avcConfiguration?.components(separatedBy: "@") ?? []
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1].contains(".") ? parts[1] : parts[1] + ".0")
    }

    var profile: String { h264Profile ?? (custom == nil ? preset.defaultProfile : "High") }
    /// A level that is too low for the picture is raised, because Apple's encoder refuses it.
    func level(for video: VideoStream) -> String {
        let level = h264Level ?? VideoPreset.level(limit: heightLimit, for: video)
        guard let size = video.outputSize(limit: heightLimit) else { return level }
        let blocks = Double((size.width + 15) / 16 * ((size.height + 15) / 16))
        let rate = blocks * (video.rate.isFinite && video.rate > 0 ? video.rate : 30)
        let limits: [(level: String, blocks: Double, rate: Double)] = [
            ("3.1", 3600, 108_000), ("3.2", 5120, 216_000), ("4.0", 8192, 245_760), ("4.2", 8704, 522_240),
            ("5.0", 22_080, 589_824), ("5.1", 36_864, 983_040), ("5.2", 36_864, 2_073_600)
        ]
        let minimum = (limits.first { blocks <= $0.blocks && rate <= $0.rate } ?? limits[limits.count - 1]).level
        return (Double(level) ?? 0) < (Double(minimum) ?? 0) ? minimum : level
    }

    func copiesVideo(_ input: VideoStream) -> Bool {
        guard ["H.264", "HEVC"].contains(input.codec), codec(for: input) == input.codec else { return false }
        if updatesMetadataOnly { return true }
        if let custom, !custom.passthrough { return false }
        // HQ and legacy presets explicitly change compression or compatibility.
        let converting: [VideoPreset] = [.uhdHQ, .fullHDHQ, .hdHQ, .uhdHQHEVC, .fullHDHQHEVC, .hdHQHEVC,
                                         .universal, .iPod, .iPhone, .iPad, .appleTV]
        if custom == nil && converting.contains(preset) { return false }
        if let limit = heightLimit {
            guard let size = input.outputSize(limit: limit),
                  size.width == input.width, size.height == input.height else { return false }
        }
        if input.codec == "H.264" {
            let parts = input.avcConfiguration?.components(separatedBy: "@")
            if let sourceProfile = parts?.first, !["Baseline", "Main", "High"].contains(sourceProfile) {
                return false
            }
            if let h264Profile, h264Profile != parts?.first { return false }
            if let h264Level, Double(h264Level) != parts?.last.flatMap(Double.init) { return false }
        }
        return true
    }

    func copiesAudio(_ track: Track) -> Bool {
        let dolby = ["Dolby Digital", "Dolby Digital Plus"].contains(track.codec)
        if updatesMetadataOnly { return dolby || track.codec == "AAC" }
        if track.mixdown { return false }
        if track.kind == .surround { return dolby && allowsSurround }
        if track.codec == "AAC" { return true }
        return dolby && (custom != nil || ![.universal, .iPod, .iPhone, .iPad, .appleTV].contains(preset))
    }

    /// Tracks that reach the file, in order.
    func exported(_ tracks: [Track]) -> [Track] {
        var copied = Set<Int>()
        return tracks.filter { track in
            guard track.enabled else { return false }
            if track.kind == .subtitle { return track.encoding != "Bitmap" }
            // Without conversion there is no separate stereo mix. Copy each source once.
            if updatesMetadataOnly { return track.sourceIndex.map { copied.insert($0).inserted } ?? true }
            guard track.kind == .surround, !allowsSurround else { return true }
            // Mix down a surround track only if its stereo version is missing.
            return !tracks.contains { $0.enabled && $0.kind == .stereo && $0.sourceIndex == track.sourceIndex }
        }
    }

    func audioDescription(_ track: Track, among tracks: [Track]) -> String {
        guard !track.enabled || exported(tracks).contains(where: { $0.id == track.id }) else {
            return updatesMetadataOnly ? "Not needed, the source track is copied" : "Not supported by this preset"
        }
        if copiesAudio(track) { return track.input + " · Copy" }
        if updatesMetadataOnly { return "Can’t be copied to M4V" }
        if track.kind == .surround && allowsSurround {
            return "Dolby Digital (AC-3), \(Track.layout(track.channels > 6 || track.channels == 0 ? 6 : track.channels)), 640 kbps"
        }
        return "AAC, \(track.channels == 1 ? "mono" : "stereo"), \(custom?.audioBitrate ?? 160) kbps"
    }
}

extension QueueItem {
    var exportTitle: String {
        if let custom = output.titleOverride?.nonempty { return custom }
        if output.keepsSourceName { return (original.sourceName as NSString).deletingPathExtension }
        if metadata.kind == "TV Show", metadata.show.nonempty != nil { return displayName }
        return metadata.name.nonempty ?? filenameMetadata.name.nonempty ?? original.sourceName
    }

    var exportFilename: String {
        if case .completed(let result) = exportState { return result.url.lastPathComponent }
        if output.keepsSourceName { return M4VFile.name(exportTitle) }
        let size = original.video?.outputSize(limit: output.heightLimit)
        let quality = size.flatMap { M4VFile.quality(width: $0.width, height: $0.height) }
        return M4VFile.name(exportTitle, quality: quality)
    }

    var showsAVCOptions: Bool {
        guard let video = original.video else { return false }
        return !output.updatesMetadataOnly && output.codec(for: video) == "H.264"
    }

    var plannedStream: String {
        guard let video = original.video, !output.updatesMetadataOnly else { return original.stream }
        if output.copiesVideo(video) { return video.description(duration: original.duration) + " · Copy" }
        return video.description(duration: original.duration, output: output)
    }
}
