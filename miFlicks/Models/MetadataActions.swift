import Foundation

/// Store numeric iTunes IDs separately from the free-form, often localized genre.
struct MovieGenre: Identifiable {
    let id: String
    let name: String

    private init(_ id: String, _ name: String) {
        self.id = id
        self.name = name
    }

    static let all: [MovieGenre] = [
        .init("4401", "Action & Adventure"), .init("4402", "Anime"), .init("4403", "Classics"),
        .init("4404", "Comedy"), .init("4422", "Concert Films"), .init("4405", "Documentary"),
        .init("4406", "Drama"), .init("4407", "Foreign"), .init("4420", "Holiday"),
        .init("4408", "Horror"), .init("4409", "Independent"), .init("4425", "Japanese Cinema"),
        .init("4426", "Jidaigeki"), .init("4410", "Kids & Family"), .init("4428", "Korean Cinema"),
        .init("4421", "Made for TV"), .init("4423", "Music Documentaries"),
        .init("4424", "Music Feature Films"), .init("4411", "Musicals"), .init("4412", "Romance"),
        .init("4413", "Sci-Fi & Fantasy"), .init("4414", "Short Films"), .init("4415", "Special Interest"),
        .init("4417", "Sports"), .init("4416", "Thriller"), .init("4427", "Tokusatsu"),
        .init("4419", "Urban"), .init("4418", "Western")
    ]

    static func id(for genre: String) -> String? {
        let key = genre.comparisonTitle
        let aliases = ["action": "4401", "adventure": "4401", "family": "4410",
                       "science fiction": "4413", "sci fi": "4413", "fantasy": "4413",
                       "tv movie": "4421", "short": "4414"]
        return aliases[key] ?? all.first { $0.name.comparisonTitle == key }?.id
    }
}

extension Metadata {
    static let sortText = ["Album", "Grouping", "Artist", "Album Artist", "Composer", "Studio", "TV Network",
                           "Sort Album", "Sort Album Artist", "Sort Artist", "Sort Composer", "Sort Name", "Sort Show"]
    static let sortNumbers = ["Disc Number", "Disc Count", "Track Number", "Track Count"]
    static let dvdNumbers = ["DVD Season Number", "DVD Episode Number", "Absolute Episode Number"]
    static let sortingFields = sortText + sortNumbers + dvdNumbers

    var dvdNumber: EpisodeNumber? {
        EpisodeNumber(season: sorting["DVD Season Number"] ?? "", episode: sorting["DVD Episode Number"] ?? "")
    }

    var hasDVDFields: Bool {
        sorting["DVD Season Number"]?.nonempty != nil || sorting["DVD Episode Number"]?.nonempty != nil
    }

    var episodeNumber: EpisodeNumber? {
        if useDVDOrder && hasDVDFields { return dvdNumber }
        return EpisodeNumber(season: season, episode: episode)
    }

    /// The title of a film becomes the show of a series, whose name is the episode title.
    mutating func changeKind(to value: String) {
        let wasSeries = kind == "TV Show"
        kind = value
        if value == "TV Show" && !wasSeries && show.nonempty == nil {
            show = name
            name = ""
        } else if value != "TV Show" && wasSeries && name.nonempty == nil {
            name = show
            show = ""
        }
    }

    /// Local sources contain no remote identities, images or user ratings.
    mutating func fillMissing(from incoming: Metadata) {
        let canAdoptSeries = kind == "Movie" && catalogID == nil && show.isEmpty
        if incoming.kind == "TV Show" && canAdoptSeries { kind = "TV Show" }
        let fields: [WritableKeyPath<Metadata, String>] = [
            \.name, \.year, \.tagline, \.synopsis, \.seasonSynopsis, \.releaseDate,
            \.genre, \.comment, \.definition
        ]
        for key in fields where self[keyPath: key].nonempty == nil && incoming[keyPath: key].nonempty != nil {
            self[keyPath: key] = incoming[keyPath: key]
        }
        if kind == "TV Show" {
            if show.nonempty == nil { show = incoming.show }
            if season.nonempty == nil { season = incoming.season }
            if episode.nonempty == nil { episode = incoming.episode }
        }
        for (role, names) in incoming.people where people[role]?.isEmpty != false { people[role] = names }
        sorting.merge(incoming.sorting) { $0.nonempty ?? $1 }
        advanced.merge(incoming.advanced) { $0.nonempty ?? $1 }
    }

    mutating func inferGenreID() {
        guard kind == "Movie", advanced["Genre ID"]?.nonempty == nil,
              let id = MovieGenre.id(for: genre) else { return }
        advanced["Genre ID"] = id
    }

    /// Explicit, repeatable rules. Leave custom sort keys and numbering alone.
    mutating func applyRules() {
        if year.nonempty == nil, let date = releaseDate.nonempty {
            let parts = date.split(whereSeparator: { $0 == "/" || $0 == "-" })
            if let value = parts.first(where: { $0.count == 4 && Int($0) != nil }) {
                year = String(value)
            }
        }
        inferGenreID()
        if sorting["Composer"]?.nonempty == nil, let composers = people[.composers], !composers.isEmpty {
            sorting["Composer"] = composers.joined(separator: ", ")
        }
        if kind == "TV Show", let part = episodeNumber {
            if sorting["Track Number"]?.nonempty == nil { sorting["Track Number"] = String(part.episode) }
            if sorting["Disc Number"]?.nonempty == nil { sorting["Disc Number"] = String(part.season) }
        }
        for key in ["Name", "Show", "Album", "Artist", "Album Artist", "Composer"] {
            let value = key == "Name" ? name : (key == "Show" ? show : (sorting[key] ?? ""))
            let target = "Sort " + key
            guard sorting[target]?.nonempty == nil, value.nonempty != nil else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let article = ["the ", "an ", "a "].first { trimmed.lowercased().hasPrefix($0) }
            sorting[target] = String(trimmed.dropFirst(article?.count ?? 0))
        }
    }
}

extension QueueItem {
    enum LocalSource { case filename, file }
    enum ImportMode { case load, merge }

    func applyMetadata(from source: LocalSource, mode: ImportMode) {
        var incoming: Metadata
        switch source {
        case .filename:
            incoming = filenameMetadata
            incoming.definition = original.metadata.definition
        case .file:
            guard let embeddedMetadata else { return }
            incoming = embeddedMetadata
        }
        if mode == .merge {
            var combined = metadata
            combined.fillMissing(from: incoming)
            incoming = combined
        }
        replaceMetadata(with: incoming)
    }

    func executeMetadataRules() {
        var updated = metadata
        updated.applyRules()
        replaceMetadata(with: updated)
        metadataUpdated?(self)
    }
}
