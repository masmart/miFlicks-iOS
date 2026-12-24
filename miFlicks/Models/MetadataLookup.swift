import Foundation

/// A local search session. Moving the highlight never edits a queued video.
struct MetadataLookup {
    enum Language: String, CaseIterable, Codable {
        case english = "English"
        case persian = "Persian"
        case arabic = "Arabic"
        case bangla = "Bangla"
        case basque = "Basque"
        case bulgarian = "Bulgarian"
        case catalan = "Catalan"
        case chamorro = "Chamorro"
        case chinese = "Chinese"
        case czech = "Czech"
        case danish = "Danish"
        case dutch = "Dutch"
        case finnish = "Finnish"
        case french = "French"
        case georgian = "Georgian"
        case german = "German"
        case greek = "Greek"
        case hebrew = "Hebrew"
        case hindi = "Hindi"
        case hungarian = "Hungarian"
        case indonesian = "Indonesian"
        case italian = "Italian"
        case japanese = "Japanese"
        case korean = "Korean"
        case norwegian = "Norwegian"
        case norwegianBokmal = "Norwegian Bokmål"
        case polish = "Polish"
        case portuguese = "Portuguese"
        case romanian = "Romanian"
        case russian = "Russian"
        case serbian = "Serbian"
        case slovak = "Slovak"
        case slovenian = "Slovenian"
        case spanish = "Spanish"
        case swedish = "Swedish"
        case tamil = "Tamil"
        case thai = "Thai"
        case turkish = "Turkish"
        case ukrainian = "Ukrainian"
        case urdu = "Urdu"
        case vietnamese = "Vietnamese"
    }

    struct Match: Identifiable {
        enum Source { case film, short, episode }

        let title: String
        let language: Language
        let score: Double
        var source: Source = .film

        var id: String { title }
        var year: String {
            switch source {
            case .film: return "2025"
            case .short: return "2021"
            case .episode: return "2026"
            }
        }
        var label: String { "\(title) (\(year))" }

        func metadata(replacing previous: Metadata) -> Metadata {
            switch source {
            case .film:
                var info = VideoDraft.film.metadata
                info.name = title
                // Keep a chosen image when changing the language of the same film.
                if previous.advanced["Content ID"] == info.advanced["Content ID"] {
                    info.artwork = previous.artwork
                }
                return info
            case .short:
                return Metadata(name: title, year: year, kind: "Short Film")
            case .episode:
                return VideoDraft.episode.metadata
            }
        }
    }

    private static let films = [
        Match(title: "F1", language: .english, score: 0.70),
        Match(title: "F1®", language: .english, score: 0.70),
        Match(title: "F1-100", language: .english, score: 0.64, source: .short),
        Match(title: "F1® / エフワン", language: .japanese, score: 0.64),
        Match(title: "F1：狂飙飞车", language: .chinese, score: 0.64),
        Match(title: "F1: הסרט", language: .hebrew, score: 0.62),
        Match(title: "F1: فرمول یک", language: .persian, score: 0.60),
        Match(title: "F1 Le Film", language: .french, score: 0.58)
    ]

    var query: String { didSet { selection = 0 } }
    var language: Language = .english { didSet { selection = 0 } }
    let showsOnly: Bool
    private(set) var selection = 0

    init(query: String, showsOnly: Bool = false) {
        self.query = query
        self.showsOnly = showsOnly
    }

    var results: [Match] {
        let episode = Match(title: showsOnly ? "The Night Shift" : "First Light",
                            language: .english, score: 0.85, source: .episode)
        let candidates = showsOnly ? [episode] : Self.films + [episode]
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = candidates.filter { match in
            let alias = match.source == .episode ? " First Light The Night Shift" : ""
            return term.isEmpty || (match.label + alias).localizedCaseInsensitiveContains(term)
        }
        // The sample catalogue keeps alternate titles visible, like the reference.
        guard language != .english else { return filtered }
        return filtered.filter { $0.language == language } + filtered.filter { $0.language != language }
    }

    var selected: Match? {
        let matches = results
        return matches.indices.contains(selection) ? matches[selection] : nil
    }

    mutating func select(_ index: Int) {
        selection = max(0, min(index, results.count - 1))
    }
}
