import AudioToolbox
import Foundation

/// Conditions and actions that run at one point of a video's way through the queue.
struct Rule: Codable, Hashable, Identifiable {
    enum Event: String, Codable, CaseIterable, Identifiable {
        case load = "On File Load", metadata = "After Metadata Update", processed = "After Processing"
        var id: Self { self }
    }

    var id = UUID()
    var name = "New Rule"
    var active = true
    var event: Event
    var matchAll = true
    var conditions: [Condition] = []
    var actions: [Action] = []

    struct Condition: Codable, Hashable, Identifiable {
        enum Field: String, Codable, CaseIterable, Identifiable {
            case filename = "Filename", folder = "Folder", name = "Name", show = "Show", kind = "Video Kind"
            case genre = "Genre", year = "Year", rating = "Content Rating"
            case resolution = "Resolution", codec = "Video Codec", minutes = "Duration (Minutes)"
            var id: Self { self }
        }

        enum Comparison: String, Codable, CaseIterable, Identifiable {
            case equals = "is", differs = "is not", contains = "contains", lacks = "does not contain"
            case begins = "begins with", ends = "ends with", above = "is greater than", below = "is less than"
            var id: Self { self }
        }

        var id = UUID()
        var field = Field.filename
        var comparison = Comparison.contains
        var value = ""

        func matches(_ item: QueueItem) -> Bool {
            let text = Self.fold(content(of: item)), target = Self.fold(value)
            switch comparison {
            case .equals: return text == target
            case .differs: return text != target
            case .contains: return !target.isEmpty && text.contains(target)
            case .lacks: return target.isEmpty || !text.contains(target)
            case .begins: return !target.isEmpty && text.hasPrefix(target)
            case .ends: return !target.isEmpty && text.hasSuffix(target)
            case .above, .below:
                guard let left = Double(text), let right = Double(target) else { return false }
                return comparison == .above ? left > right : left < right
            }
        }

        private func content(of item: QueueItem) -> String {
            switch field {
            case .filename: return item.original.sourceName
            case .folder: return item.sourceURL?.deletingLastPathComponent().path ?? ""
            case .name: return item.metadata.name
            case .show: return item.metadata.show
            case .kind: return item.metadata.kind
            case .genre: return item.metadata.genre
            case .year: return item.metadata.year
            case .rating: return item.metadata.contentRating
            case .resolution: return item.original.metadata.definition
            case .codec: return item.original.video?.codec ?? ""
            case .minutes: return item.original.seconds.map { String($0 / 60) } ?? ""
            }
        }

        private static func fold(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    struct Action: Codable, Hashable, Identifiable {
        enum Kind: String, Codable, CaseIterable, Identifiable {
            case definition = "Set Definition", name = "Set Name", show = "Set Show", kind = "Set Video Kind"
            case genre = "Set Genre", comment = "Set Comment"
            case threeDigits = "Read 3-Digit Episode Number", wideArtwork = "Use Wide Artwork"
            case tagline = "Use Description as Tagline", filename = "Set Filename"
            case preset = "Set Preset", optimize = "Optimize for Streaming"
            case subfolder = "Move to Subfolder", sound = "Play Sound"
            var id: Self { self }

            enum Input: Equatable { case none, toggle, preset, text(String), choice([String]) }

            var input: Input {
                switch self {
                case .definition: return .choice(["SD", "HD 720p", "HD 1080p", "4K"])
                case .kind: return .choice(["Movie", "TV Show", "Music Video", "Home Video", "Short Film"])
                case .name, .show, .genre, .comment: return .text("Value")
                case .filename: return .text("{name} ({year})")
                case .subfolder: return .text("{show}/Season {season}")
                case .preset: return .preset
                case .optimize: return .toggle
                case .threeDigits, .wideArtwork, .tagline, .sound: return .none
                }
            }

            var initialValue: String {
                switch input {
                case .toggle: return "On"
                case .preset: return VideoPreset.apple.rawValue
                case .choice(let options): return options[0]
                case .text(let sample): return sample.contains("{") ? sample : ""
                case .none: return ""
                }
            }

            static func available(for event: Event) -> [Kind] {
                switch event {
                case .load:
                    return [.definition, .name, .show, .kind, .genre, .comment, .threeDigits, .wideArtwork,
                            .filename, .preset, .optimize]
                case .metadata:
                    return [.tagline, .filename, .definition, .genre, .comment, .preset, .optimize]
                case .processed: return [.subfolder, .sound]
                }
            }
        }

        var id = UUID()
        var kind: Kind
        var value = ""
    }

    func matches(_ item: QueueItem) -> Bool {
        if conditions.isEmpty { return true }
        return matchAll ? conditions.allSatisfy { $0.matches(item) } : conditions.contains { $0.matches(item) }
    }

    static var builtIn: [Rule] {
        func tag(_ label: String, _ definition: String) -> Rule {
            Rule(name: "Add \(label) Tag", event: .load,
                 conditions: [Condition(field: .resolution, comparison: .equals, value: definition)],
                 actions: [Action(kind: .definition, value: definition)])
        }
        func only(_ kind: String) -> [Condition] { [Condition(field: .kind, comparison: .equals, value: kind)] }
        return [
            tag("HD 720p", "HD 720p"), tag("HD 1080p", "HD 1080p"), tag("HD 4K", "4K"),
            Rule(name: "3-digit TV Show Episode Numbers", active: false, event: .load, actions: [Action(kind: .threeDigits)]),
            Rule(name: "Use wide artwork", event: .load, actions: [Action(kind: .wideArtwork)]),
            Rule(name: "Use description as tagline", active: false, event: .metadata, actions: [Action(kind: .tagline)]),
            Rule(name: "Set filename of Movies", active: false, event: .metadata, conditions: only("Movie"),
                 actions: [Action(kind: .filename, value: "{name} ({year})")]),
            Rule(name: "Set filename of TV Shows", active: false, event: .metadata, conditions: only("TV Show"),
                 actions: [Action(kind: .filename, value: "{show} - S{season}E{episode} - {name}")])
        ]
    }
}

enum RuleEngine {
    static let placeholders = ["{name}", "{year}", "{show}", "{season}", "{episode}", "{genre}", "{resolution}", "{source}"]

    /// Fill placeholders, then drop the brackets and separators an empty value leaves behind.
    static func expand(_ template: String, for item: QueueItem) -> String {
        let info = item.metadata
        func padded(_ value: Int?) -> String { value.map { String(format: "%02d", $0) } ?? "" }
        let values = [
            "{name}": info.name, "{year}": info.year, "{show}": info.show, "{genre}": info.genre,
            "{season}": padded(info.episodeNumber?.season), "{episode}": padded(info.episodeNumber?.episode),
            "{resolution}": item.original.metadata.definition,
            "{source}": (item.original.sourceName as NSString).deletingPathExtension
        ]
        // Read the template once. A title containing "{year}" must stay as it is.
        var result = "", rest = Substring(template)
        while let first = rest.first {
            if let key = values.keys.first(where: { rest.hasPrefix($0) }) {
                result += values[key]!.replacingOccurrences(of: "/", with: "-")
                rest = rest.dropFirst(key.count)
            } else {
                result.append(first)
                rest = rest.dropFirst()
            }
        }
        return result.replacingOccurrences(of: #"\(\s*\)|\[\s*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    static func run(_ event: Rule.Event, on item: QueueItem, settings: AppSettings) {
        for rule in settings.values.rules where rule.active && rule.event == event && rule.matches(item) {
            for action in rule.actions { apply(action, to: item, settings: settings) }
        }
    }

    /// The HD tag and the preference for wide covers come from rules, so clear both first.
    static func load(_ item: QueueItem, settings: AppSettings) {
        if item.metadata.definition != "SD" { item.metadata.definition = "" }
        item.prefersWideArtwork = false
        let before = item.metadata
        run(.load, on: item, settings: settings)
        let info = item.metadata
        // The catalog normally searches for the filename. Follow a rule that changed the title.
        if info.name != before.name || info.show != before.show || info.kind != before.kind
            || info.season != before.season || info.episode != before.episode {
            let series = info.kind == "TV Show"
            item.searchHint = CatalogQuery(text: series ? info.show.nonempty ?? info.name : info.name,
                                           kind: series ? .series : .movie, language: .english,
                                           year: series ? "" : info.year, number: series ? info.episodeNumber : nil)
        }
    }

    private static func apply(_ action: Rule.Action, to item: QueueItem, settings: AppSettings) {
        switch action.kind {
        case .definition: item.metadata.definition = action.value
        case .name: item.metadata.name = expand(action.value, for: item)
        case .show: item.metadata.show = expand(action.value, for: item)
        case .kind: item.metadata.changeKind(to: action.value)
        case .genre: item.metadata.genre = expand(action.value, for: item)
        case .comment: item.metadata.comment = expand(action.value, for: item)
        case .threeDigits:
            guard let match = MediaTitle.threeDigitEpisode(item.original.sourceName) else { return }
            item.metadata.kind = "TV Show"
            item.metadata.show = match.show
            item.metadata.name = ""
            item.metadata.season = String(match.number.season)
            item.metadata.episode = String(match.number.episode)
        case .wideArtwork: item.prefersWideArtwork = true
        case .tagline:
            if let text = item.metadata.synopsis.nonempty { item.metadata.tagline = text }
        case .filename: item.output.titleOverride = expand(action.value, for: item).nonempty
        case .preset:
            if let choice = settings.choice(action.value) { item.output.choice = choice }
        case .optimize: item.fastStart = action.value != "Off"
        case .subfolder, .sound: break
        }
    }

    /// Runs after a verified export. A failed action adds a warning and never touches the video.
    @MainActor
    static func finish(_ export: ExportResult, item: QueueItem, folder: URL, settings: AppSettings) -> ExportResult {
        var result = export
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        for rule in settings.values.rules where rule.active && rule.event == .processed && rule.matches(item) {
            for action in rule.actions {
                do {
                    switch action.kind {
                    case .subfolder:
                        result.url = try move(result.url, into: action.value, item: item, folder: folder)
                    case .sound: AudioServicesPlaySystemSound(1025)
                    default: break
                    }
                } catch {
                    result.warnings.append("Rule “\(rule.name)” failed. \(error.localizedDescription)")
                }
            }
        }
        return result
    }

    private static func move(_ url: URL, into template: String, item: QueueItem, folder: URL) throws -> URL {
        let parts = template.split(separator: "/").compactMap { part -> String? in
            let name = expand(String(part), for: item).replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return name.isEmpty ? nil : String(name.prefix(80))
        }
        guard !parts.isEmpty else { return url }
        let target = parts.reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return try M4VFile.publish(url, in: target, filename: url.lastPathComponent)
    }
}

extension MediaTitle {
    /// "Show 102" means season 1, episode 2. Off by default because film titles can look the same.
    static func threeDigitEpisode(_ filename: String) -> (show: String, number: EpisodeNumber)? {
        let parsed = MediaTitle.filename(filename)
        guard parsed.number == nil,
              let match = parsed.name.range(of: #" [1-9]\d{2}(?= |$)"#, options: .regularExpression),
              match.lowerBound > parsed.name.startIndex else { return nil }
        let digits = parsed.name[match].dropFirst()
        guard let number = EpisodeNumber(season: String(digits.prefix(1)), episode: String(digits.suffix(2))),
              let show = String(parsed.name[..<match.lowerBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: " -")).nonempty else { return nil }
        return (show, number)
    }
}
