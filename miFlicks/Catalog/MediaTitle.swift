import Foundation

struct EpisodeNumber: Equatable, Hashable {
    let season: Int
    let episode: Int

    init?(season: String, episode: String) {
        guard let s = Int(season), let e = Int(episode),
              (0...999).contains(s), (1...9999).contains(e) else { return nil }
        self.season = s
        self.episode = e
    }

    var label: String { String(format: "S%02dE%02d", season, episode) }
}

struct MediaTitle: Equatable {
    let name: String
    let year: String
    let number: EpisodeNumber?

    // Parse the last component only. Keep a numeric title such as "1917" intact.
    init(_ title: String) {
        var value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        func match(_ expression: String) -> [String]? {
            let regex = try? NSRegularExpression(pattern: expression, options: .caseInsensitive)
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            guard let result = regex?.firstMatch(in: value, range: range) else { return nil }
            return (0..<result.numberOfRanges).map { (value as NSString).substring(with: result.range(at: $0)) }
        }
        if let part = match(#"(?:^|[\s._\-\[(])(?!\d{3}x\d{3})(?:s(?:eason)?[ ._-]*)?(\d{1,3})[ ._-]*(?:e(?:p(?:isode)?)?|x)[ ._-]*(\d{1,4})(?!\d)"#),
           let episode = EpisodeNumber(season: part[1], episode: part[2]) {
            number = episode
            value = value.components(separatedBy: part[0])[0]
        } else {
            number = nil
        }
        if let noise = value.range(of: #"(?i)[\s._\-\[(]+(?:\d{3,4}x\d{3,4}|2160p|1080[pi]|720p|480p|4k|uhd|hdr10?|hdr|dovi|blu[ ._-]?ray|b[dr]rip|web[ ._-]?(?:dl|rip)|hdtv|remux|x26[45]|h\.?26[45]|hevc|aac|ac3|dvdrip|av1|10[ ._-]?bit|dual[ ._-]?audio|multi[ ._-]?audio|dubbed|persian[ ._-]?dub|atmos|truehd|repack|proper|imax[ ._-]?enhanced|ddp\d|dts(?:[ ._-]?hd)?|amzn[ ._-]?web|nf[ ._-]?web)(?:\b|_)"#, options: .regularExpression) {
            value = String(value[..<noise.lowerBound])
        }
        if let date = match(#"[\s._\-\[(]+((?:19|20)\d{2})[\s._\-\])]*$"#),
           !value.dropLast(date[0].count).isEmpty {
            year = date[1]
            value.removeLast(date[0].count)
        } else {
            year = ""
        }
        name = value.replacingOccurrences(of: #"[._\s]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    static func filename(_ filename: String) -> MediaTitle {
        let stem = ((filename as NSString).lastPathComponent as NSString).deletingPathExtension
        let cleaned = stem.replacingOccurrences(of: #"^\s*(?:\[[^\]]+\][\s._-]*)+(?=[^\s._-])"#,
                                                with: "", options: .regularExpression)
        return MediaTitle(cleaned)
    }
}

enum MediaKind: String, CaseIterable {
    case movie = "Movie"
    case series = "TV Show"
}

enum MetadataSource: String {
    case tmdb = "TMDB"
    case tvdb = "TheTVDB"
    case apple = "Apple TV"
    case demo = "Demo"

    var website: URL {
        if self == .apple { return URL(string: "https://tv.apple.com/")! }
        return URL(string: self == .tvdb ? "https://thetvdb.com/" : "https://www.themoviedb.org/")!
    }
}

typealias CatalogLanguage = MetadataLookup.Language

extension MetadataLookup.Language {
    var locale: String { codes.locale }
    var threeLetterCode: String { codes.iso3 }

    private var codes: (locale: String, iso3: String) {
        switch self {
        case .english: return ("en-US", "eng")
        case .persian: return ("fa-IR", "fas")
        case .arabic: return ("ar-SA", "ara")
        case .bangla: return ("bn-BD", "ben")
        case .basque: return ("eu-ES", "eus")
        case .bulgarian: return ("bg-BG", "bul")
        case .catalan: return ("ca-ES", "cat")
        case .chamorro: return ("ch-GU", "cha")
        case .chinese: return ("zh-CN", "zho")
        case .czech: return ("cs-CZ", "ces")
        case .danish: return ("da-DK", "dan")
        case .dutch: return ("nl-NL", "nld")
        case .finnish: return ("fi-FI", "fin")
        case .french: return ("fr-FR", "fra")
        case .georgian: return ("ka-GE", "kat")
        case .german: return ("de-DE", "deu")
        case .greek: return ("el-GR", "ell")
        case .hebrew: return ("he-IL", "heb")
        case .hindi: return ("hi-IN", "hin")
        case .hungarian: return ("hu-HU", "hun")
        case .indonesian: return ("id-ID", "ind")
        case .italian: return ("it-IT", "ita")
        case .japanese: return ("ja-JP", "jpn")
        case .korean: return ("ko-KR", "kor")
        case .norwegian: return ("no-NO", "nor")
        case .norwegianBokmal: return ("nb-NO", "nob")
        case .polish: return ("pl-PL", "pol")
        case .portuguese: return ("pt-PT", "por")
        case .romanian: return ("ro-RO", "ron")
        case .russian: return ("ru-RU", "rus")
        case .serbian: return ("sr-RS", "srp")
        case .slovak: return ("sk-SK", "slk")
        case .slovenian: return ("sl-SI", "slv")
        case .spanish: return ("es-ES", "spa")
        case .swedish: return ("sv-SE", "swe")
        case .tamil: return ("ta-IN", "tam")
        case .thai: return ("th-TH", "tha")
        case .turkish: return ("tr-TR", "tur")
        case .ukrainian: return ("uk-UA", "ukr")
        case .urdu: return ("ur-PK", "urd")
        case .vietnamese: return ("vi-VN", "vie")
        }
    }
}

struct CatalogQuery: Hashable {
    var text: String
    var kind: MediaKind
    var language: CatalogLanguage
    var year = ""
    var number: EpisodeNumber?

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct CatalogHit: Identifiable {
    let source: MetadataSource
    let kind: MediaKind
    let key: Int
    let title: String
    let year: String
    var original = ""
    var overview = ""
    var sample: MetadataLookup.Match?
    var store: AppleCatalog.Record?
    /// Running time in seconds, when the provider lists one.
    var runtime: Double?
    var id: String { "\(source.rawValue)/\(kind.rawValue)/\(key)" }
    var label: String { year.isEmpty ? title : "\(title) (\(year))" }

    var runtimeLabel: String? {
        guard let runtime, runtime >= 60 else { return nil }
        let minutes = Int((runtime / 60).rounded())
        return String(format: "%d:%02d", minutes / 60, minutes % 60) + ":00"
    }

    /// Title and running time together, from 0 to 1. The title weighs more, so a film that
    /// only happens to be equally long stays below a good title match.
    func matchScore(for query: CatalogQuery, duration: Double?) -> Double {
        let title = similarity(to: query)
        guard let duration, kind == .movie, source != .demo else { return title }
        // An unlisted time counts like a film about 45 minutes off.
        var time = 0.25
        if let runtime { time = 900 / (900 + abs(runtime - duration)) }
        return title * 0.65 + time * 0.35
    }

    static func ranked(_ hits: [CatalogHit], for query: CatalogQuery, duration: Double?) -> [CatalogHit] {
        let scores: [Double] = hits.map { $0.matchScore(for: query, duration: duration) }
        let order = hits.indices.sorted { (left: Int, right: Int) -> Bool in
            if scores[left] != scores[right] { return scores[left] > scores[right] }
            return left < right
        }
        return order.map { hits[$0] }
    }

    // A display hint based on title overlap, never the provider's user rating.
    func similarity(to query: CatalogQuery) -> Double {
        if let sample { return sample.score }
        let target = query.text.comparisonTitle
        guard !target.isEmpty else { return 0 }
        let words = Set(target.split(separator: " "))
        let best = [title, original].map { text -> Double in
            let value = text.comparisonTitle
            if value == target { return 1 }
            let parts = Set(value.split(separator: " "))
            let overlap = Double(words.intersection(parts).count) / Double(words.union(parts).count)
            return max(value.hasPrefix(target) ? 0.7 : 0, overlap * 0.9)
        }.max() ?? 0
        return query.year.isEmpty || year == query.year ? best : best * 0.65
    }
}

extension String {
    var nonempty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
    var comparisonTitle: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ي", with: "ی")
            .replacingOccurrences(of: "ك", with: "ک")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
