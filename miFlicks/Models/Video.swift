import Foundation
import Observation

enum InspectorTab: String, CaseIterable, Identifiable {
    case settings = "Settings"
    case metadata = "Metadata"
    case chapters = "Chapters"
    case tracks = "Tracks"

    var id: String { rawValue }
    /// The app has its own settings screen, so the tab is named after its contents.
    var title: String { self == .settings ? "Output" : rawValue }
    var symbol: String {
        switch self {
        case .settings: return "slider.vertical.3"
        case .metadata: return "tag"
        case .chapters: return "list.number"
        case .tracks: return "film.stack"
        }
    }
}

struct OutputOptions: Equatable {
    var preset: VideoPreset = .apple {
        didSet {
            if preset != oldValue {
                h264Profile = nil
                h264Level = nil
            }
        }
    }
    /// Takes priority over the built-in preset. A copy, so later edits in Settings don't change queued videos.
    var custom: CustomPreset? {
        didSet {
            if custom != oldValue {
                h264Profile = nil
                h264Level = nil
            }
        }
    }
    var h264Profile: String?
    var h264Level: String?
    /// The app's own folder in Files when nil.
    var folder: FolderBookmark?
    var titleOverride: String?
}

enum PeopleField: String, CaseIterable, Identifiable {
    case actors = "Actors"
    case directors = "Directors"
    case coDirectors = "Co-Directors"
    case producers = "Producers"
    case writers = "Screenwriters"
    case composers = "Composers"
    var id: Self { self }
}

struct Metadata: Equatable {
    /// For TV shows this is the episode title, and empty when it isn't known.
    var name: String
    var year = ""
    var show = ""
    var kind = "Movie"
    var season = ""
    var episode = ""
    var tagline = ""
    var synopsis = ""
    var seasonSynopsis = ""
    var releaseDate = ""
    var albumRating = 0
    var rating = 0
    var genre = ""
    var contentRating = "None"
    var advisory = "None"
    var definition = ""
    var artwork: Artwork = .none
    var images: [Artwork] = []
    /// Which of the images are portrait posters.
    var posters: Set<Artwork> = []
    var source: MetadataSource?
    var catalogID: String?
    var storeLink: URL?
    var comment = ""
    var people: [PeopleField: [String]] = [:]
    var sorting: [String: String] = [:]
    var useDVDOrder = false
    var advanced: [String: String] = [:]

    enum Artwork: Identifiable, Hashable {
        case none, racing, portrait, grid, visor, helmet, driver, cockpit, track, closeup, tv
        case remote(URL)

        static let samples: [Artwork] = [.racing, .portrait, .grid, .visor, .helmet, .driver,
                                         .cockpit, .track, .closeup, .tv]
        var id: Self { self }
        var rawValue: String {
            switch self {
            case .none: return "No Artwork"
            case .racing: return "F1"
            case .portrait: return "F1 · Driver portrait"
            case .grid: return "F1 · Starting grid"
            case .visor: return "F1 · Silver visor"
            case .helmet: return "F1 · Green visor"
            case .driver: return "F1 · Helmet and logo"
            case .cockpit: return "F1 · Cockpit detail"
            case .track: return "F1 · Track detail"
            case .closeup: return "F1 · Driver close-up"
            case .tv: return "TV Sample"
            case .remote: return "Online artwork"
            }
        }

        var imageName: String? {
            switch self {
            case .racing, .portrait: return "F1"
            case .grid, .track, .closeup: return "F1-Grid"
            case .visor: return "F1-Visor"
            case .helmet: return "F1-Helmet"
            case .driver, .cockpit: return "F1-Driver"
            case .none, .tv, .remote: return nil
            }
        }
    }
}

struct Chapter: Identifiable, Equatable {
    let id = UUID()
    var time: String
    var title: String

    static func numbered(_ times: [String]) -> [Chapter] {
        times.enumerated().map { index, time in
            Chapter(time: time, title: String(format: "Chapter %02d", index + 1))
        }
    }
}

struct Track: Identifiable, Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case stereo = "Stereo Audio"
        case surround = "Surround Audio"
        case subtitle = "Subtitle Track"
        var id: Self { self }
    }

    let id = UUID()
    let kind: Kind
    let input: String
    var output = ""
    var enabled = true
    var language = "English"
    var encoding = "Unicode (UTF-8)"
    /// The stereo fallback of a surround track, or the forced track of a full subtitle.
    var linkedTrack: UUID?
    /// The subtitle to show with this audio track.
    var subtitleTrack: UUID?
    var forced = "No"
    var sourceLabel: String?
    // Ordinal in the source audio or subtitle streams, independent of queue edits.
    var sourceIndex: Int?
    var channels = 0
    /// A stereo mix made from a multichannel source, next to its surround track.
    var mixdown = false

    var codec: String {
        let name = input.prefix { $0 != "," }
        return (name.range(of: " (").map { String(name[..<$0.lowerBound]) } ?? String(name))
    }

    /// The same source track again, with its own identity.
    func duplicate() -> Track {
        var copy = Track(kind: kind, input: input, output: output, enabled: enabled, language: language, encoding: encoding)
        copy.sourceLabel = sourceLabel
        copy.sourceIndex = sourceIndex
        copy.channels = channels
        return copy
    }

    var title: String {
        guard let label = sourceLabel?.nonempty, label != kind.rawValue else { return kind.rawValue }
        return kind.rawValue + " · " + label
    }

    static func layout(_ channels: Int) -> String {
        [1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"][channels] ?? "\(channels) ch"
    }

    static func example(_ kind: Kind) -> Track {
        switch kind {
        case .stereo:
            return Track(kind: .stereo, input: "AAC (LC), stereo, 02:35:17.248, 160 kbps",
                         output: "AAC, 2 ch, 160kbps, 48000Hz")
        case .surround:
            let ac3 = "Dolby Digital (AC-3), 02:35:17.248, 6 ch"
            return Track(kind: .surround, input: ac3, output: ac3, enabled: false)
        case .subtitle:
            return Track(kind: .subtitle, input: "3GPP, 02:35:18.310")
        }
    }
}

struct VideoDraft {
    let sourceName: String
    var metadata: Metadata
    var chapterTimes: [String] = []
    var duration = "—"
    var stream = "—"
    var video: VideoStream?
    var sampleTracks: Bool = false
    var isFile = false
    /// Set when a rule read the title differently from the filename.
    var search: CatalogQuery?

    var seconds: Double? {
        EncodingPlan.milliseconds(duration).flatMap { $0 > 0 ? Double($0) / 1000 : nil }
    }

    // The local URL stays on QueueItem. Catalog lookups receive only this draft.
    static func placeholder(for filename: String) -> VideoDraft {
        let basename = (filename as NSString).lastPathComponent
        let parsed = MediaTitle.filename(basename)
        var info = Metadata(name: parsed.name, year: parsed.year)
        if let number = parsed.number {
            info.kind = "TV Show"
            info.show = parsed.name
            info.name = ""
            info.season = String(number.season)
            info.episode = String(number.episode)
        }
        return VideoDraft(sourceName: basename, metadata: info, isFile: true)
    }

    static var film: VideoDraft {
        var info = Metadata(name: "F1", year: "2025")
        info.tagline = "Let's ride."
        info.synopsis = "Racing legend Sonny Hayes is coaxed out of retirement to lead a struggling Formula 1 team—and mentor a young teammate."
        info.releaseDate = "6/25/25"
        info.rating = 4
        info.genre = "Action"
        info.contentRating = "PG-13"
        info.definition = "4K"
        info.artwork = .racing
        info.comment = "F1 (2025)\nSample metadata for the miFlicks interface."
        info.people = [
            .actors: ["Brad Pitt", "Damson Idris", "Javier Bardem", "Kerry Condon", "Tobias Menzies"],
            .directors: ["Joseph Kosinski"],
            .producers: ["Lewis Hamilton", "Joseph Kosinski", "Chad Oman", "Jerry Bruckheimer", "Brad Pitt"]
        ]
        info.advanced = ["Content ID": "911430", "Creation Date": "12/21/26"]
        return VideoDraft(
            sourceName: "F1.mkv", metadata: info,
            chapterTimes: [
                "00:00:00.000", "00:12:33.795", "00:20:37.862", "00:31:43.110",
                "00:39:03.675", "00:50:21.227", "01:00:11.942", "01:09:59.028",
                "01:20:14.268", "01:28:51.243", "01:41:04.809", "01:49:14.339",
                "01:59:51.768", "02:08:19.514", "02:18:47.650", "02:27:56.030"
            ],
            duration: "02:35:18.309", stream: "HEVC (Main 10), 02:35:18.309, 44 Mbps",
            video: VideoStream(codec: "HEVC", width: 3840, height: 2160), sampleTracks: true
        )
    }

    static var episode: VideoDraft {
        var info = Metadata(name: "First Light", year: "2026")
        info.show = "The Night Shift"
        info.kind = "TV Show"
        info.season = "1"
        info.episode = "2"
        info.definition = "HD 1080p"
        info.artwork = .tv
        info.synopsis = "An observatory crew follows an unexpected signal across the night sky."
        return VideoDraft(sourceName: "The.Night.Shift.S01E02.mp4", metadata: info,
                          chapterTimes: ["00:00:00.000", "00:01:52.100", "00:17:22.480"],
                          duration: "00:41:12.000", stream: "H.264, 00:41:12.000, 8 Mbps",
                          video: VideoStream(codec: "H.264", width: 1920, height: 1080))
    }
}

@Observable
final class QueueItem: Identifiable {
    let id = UUID()
    var sourceURL: URL? {
        didSet { sourceStamp = sourceURL.flatMap(FileStamp.init) }
    }
    private(set) var sourceStamp: FileStamp?
    var exportState: ExportState = .pending
    private(set) var original: VideoDraft
    let filenameMetadata: Metadata
    private(set) var originalChapters: [Chapter]
    private(set) var fileWarning: String?
    private(set) var embeddedMetadata: Metadata?
    private(set) var previousMetadata: Metadata?
    @ObservationIgnored var prefersWideArtwork = true
    @ObservationIgnored var searchHint: CatalogQuery?
    /// Runs the user's rules after a catalog match.
    @ObservationIgnored var metadataUpdated: ((QueueItem) -> Void)?
    var identifying = false
    var loading: Bool
    var lookupMessage: String?
    @ObservationIgnored var lookupTask: Task<Void, Never>?
    var output: OutputOptions { didSet { if output != oldValue { invalidateExport() } } }
    var metadata: Metadata { didSet { if metadata != oldValue { invalidateExport() } } }
    var chapters: [Chapter] { didSet { if chapters != oldValue { invalidateExport() } } }
    var tracks: [Track] = [] { didSet { if tracks != oldValue { invalidateExport() } } }
    var fastStart = false { didSet { if fastStart != oldValue { invalidateExport() } } }
    var largeFile = true { didSet { if largeFile != oldValue { invalidateExport() } } }

    private func invalidateExport() {
        if exportState != .pending { exportState = .pending }
    }

    init(_ draft: VideoDraft, loading: Bool = false) {
        original = draft
        filenameMetadata = VideoDraft.placeholder(for: draft.sourceName).metadata
        self.loading = loading
        metadata = draft.metadata
        output = OutputOptions()
        let initialChapters = Chapter.numbered(draft.chapterTimes)
        originalChapters = initialChapters
        chapters = initialChapters
        if draft.sampleTracks {
            let stereo = Track.example(.stereo)
            var surround = Track.example(.surround)
            surround.linkedTrack = stereo.id
            let languages = ["Arabic", "Danish", "Dutch", "French", "German", "Italian",
                             "Japanese", "Persian", "Portuguese", "Spanish", "Turkish"]
            tracks = [stereo, surround, .example(.subtitle),
                      Track(kind: .subtitle, input: "3GPP, 02:30:26.417", enabled: false)]
            tracks += languages.map {
                Track(kind: .subtitle, input: "3GPP, 02:35:18.310", enabled: false, language: $0)
            }
        }
    }

    func install(_ file: FileInspection) {
        original.duration = file.duration
        original.stream = file.stream
        original.video = file.videoStream
        original.chapterTimes = file.chapters.map(\.time)
        embeddedMetadata = file.embeddedMetadata
        // Embedded titles often hold a release group or website. Name comes from the
        // filename; Load Metadata from File still offers the embedded title.
        let name = original.metadata.name
        file.apply(to: &original.metadata)
        // An episode's title is only trusted from a file that also names its show.
        if name.nonempty != nil || (!original.metadata.show.isEmpty && file.tags["show"]?.nonempty == nil) {
            original.metadata.name = name
        }
        metadata = original.metadata
        tracks = file.tracks
        originalChapters = file.chapters
        chapters = file.chapters
        fileWarning = file.warning
    }

    func replaceMetadata(with updated: Metadata) {
        lookupTask?.cancel()
        lookupMessage = nil
        guard updated != metadata else { return }
        previousMetadata = metadata
        metadata = updated
    }

    /// A title picked by hand in the search popover.
    func applyMatch(_ match: Metadata) {
        var match = match
        if match.catalogID != metadata.catalogID { match.preferArtwork(wide: prefersWideArtwork) }
        replaceMetadata(with: match)
        metadataUpdated?(self)
    }

    func undoMetadataChange() {
        guard let previousMetadata else { return }
        metadata = previousMetadata
        self.previousMetadata = nil
    }

    var queueTitle: String {
        if original.isFile && metadata.source == nil && metadata.artwork == .none,
           loading || identifying || (metadata.name == filenameMetadata.name && metadata.year.isEmpty &&
                                      metadata.kind == "Movie" && previousMetadata == nil) {
            let stem = (original.sourceName as NSString).deletingPathExtension
            return stem.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        }
        return displayName
    }

    var displayName: String {
        if metadata.kind == "TV Show", let show = metadata.show.nonempty {
            let title = metadata.name == show ? nil : metadata.name.nonempty
            return [show, metadata.episodeNumber?.label, title].compactMap { $0 }.joined(separator: " · ")
        }
        return metadata.name.isEmpty ? original.sourceName : metadata.name
    }

    func removeTrack(id: UUID) {
        tracks.removeAll { $0.id == id }
        for index in tracks.indices {
            if tracks[index].linkedTrack == id { tracks[index].linkedTrack = nil }
            if tracks[index].subtitleTrack == id { tracks[index].subtitleTrack = nil }
        }
    }
}
