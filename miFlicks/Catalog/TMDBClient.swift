import Foundation

struct TMDBClient {
    let token: String
    let http: CatalogHTTP
    private let runtimes = RuntimeCache()

    init(token: String, http: CatalogHTTP) {
        self.token = token
        self.http = http
    }

    private actor RuntimeCache {
        private var minutes: [Int: Int] = [:]
        func value(_ id: Int) -> Int? { minutes[id] }
        func store(_ value: Int, for id: Int) { minutes[id] = value }
    }

    func authenticate() async throws {
        struct Validation: Decodable { let success: Bool }
        let response = try await http.fetch(Validation.self, source: .tmdb, path: "authentication", token: token)
        guard response.success else { throw CatalogError.credentials(.tmdb) }
    }

    func search(_ query: CatalogQuery, page: Int) async throws -> CatalogPage {
        let movie = query.kind == .movie
        var params = ["query": query.trimmed, "language": query.language.locale,
                      "include_adult": "false", "page": String(page)]
        if !query.year.isEmpty { params[movie ? "primary_release_year" : "first_air_date_year"] = query.year }
        let response = try await http.fetch(Page.self, source: .tmdb, path: movie ? "search/movie" : "search/tv",
                                            query: params, token: token)
        let hits: [CatalogHit] = response.results.compactMap { entry in
            guard entry.id > 0, let title = entry.displayTitle else { return nil }
            return CatalogHit(source: .tmdb, kind: query.kind, key: entry.id, title: title,
                              year: String(entry.date.prefix(4)), original: entry.original,
                              overview: entry.overview ?? "")
        }
        return CatalogPage(hits: hits, hasMore: page < min(response.total_pages ?? 1, 500))
    }

    /// Search results omit running times, so read them from each movie's record.
    /// A slow or failed request leaves that movie without one instead of failing the search.
    func addRuntimes(to hits: [CatalogHit], timeout: Duration = .seconds(6)) async -> [CatalogHit] {
        let ids = hits.filter { $0.kind == .movie }.map(\.key)
        guard !ids.isEmpty else { return hits }
        let found = await withTaskGroup(of: (id: Int, minutes: Int?)?.self) { group -> [Int: Int] in
            var pending = ids.makeIterator()
            var values: [Int: Int] = [:]
            var remaining = ids.count
            func startNext() {
                guard let id = pending.next() else { return }
                group.addTask { (id, await runtime(of: id)) }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            for _ in 0..<8 { startNext() }
            while remaining > 0, let result = await group.next() {
                guard let result else { break }
                remaining -= 1
                values[result.id] = result.minutes
                startNext()
            }
            group.cancelAll()
            return values
        }
        return hits.map { hit in
            var hit = hit
            if hit.kind == .movie, let minutes = found[hit.key] { hit.runtime = Double(minutes) * 60 }
            return hit
        }
    }

    private func runtime(of id: Int) async -> Int? {
        struct Length: Decodable { let id: Int; let runtime: Int? }
        if let known = await runtimes.value(id) { return known > 0 ? known : nil }
        guard let item = try? await http.fetch(Length.self, source: .tmdb, path: "movie/\(id)", token: token),
              item.id == id else { return nil }
        let minutes = item.runtime ?? 0
        await runtimes.store(minutes, for: id)
        return minutes > 0 ? minutes : nil
    }

    func details(_ hit: CatalogHit, language: CatalogLanguage, number: EpisodeNumber?,
                 country: String = "US") async throws -> Metadata {
        let movie = hit.kind == .movie
        let path = (movie ? "movie/" : "tv/") + String(hit.key)
        let includes = movie ? "credits,images,release_dates" : "credits,images,content_ratings"
        let languages = String(language.locale.prefix(2)) + (language == .english ? ",null" : ",en,null")
        let params = ["language": language.locale, "include_image_language": languages, "append_to_response": includes]
        let item = try await http.fetch(Record.self, source: .tmdb, path: path, query: params, token: token)
        guard item.id == hit.key else { throw CatalogError.badResponse }

        var episode: Record?
        if let number, !movie {
            let episodePath = "\(path)/season/\(number.season)/episode/\(number.episode)"
            do {
                let result = try await http.fetch(Record.self, source: .tmdb, path: episodePath,
                                                  query: ["language": language.locale,
                                                          "append_to_response": "credits,images"], token: token)
                guard result.season_number == number.season, result.episode_number == number.episode else {
                    throw CatalogError.episodeNotFound(number)
                }
                episode = result
            } catch CatalogError.noMatch { throw CatalogError.episodeNotFound(number) }
        }
        let title = item.displayTitle ?? hit.title
        let date = episode?.air_date?.nonempty ?? item.date
        var info = Metadata(name: movie ? title : episode?.displayTitle ?? "",
                            year: date.isEmpty ? hit.year : String(date.prefix(4)))
        info.kind = hit.kind.rawValue
        info.show = movie ? "" : title
        let overview = item.overview?.nonempty ?? hit.overview
        if movie {
            info.synopsis = overview
            info.tagline = item.tagline?.nonempty ?? String(overview.prefix(120))
        } else {
            info.synopsis = episode?.overview ?? ""
            let season = item.seasons?.first { $0.season_number == number?.season }
            info.seasonSynopsis = season?.overview?.nonempty ?? overview
            info.albumRating = Self.stars(item.vote_average)
        }
        info.sorting["Studio"] = item.production_companies?.first?.name.nonempty
        info.sorting["TV Network"] = item.networks?.first?.name.nonempty
        info.releaseDate = date
        info.genre = item.genres?.first?.name ?? ""
        info.rating = Self.stars(movie ? item.vote_average : episode?.vote_average)
        if movie {
            let ratings = [country, "US"].compactMap { code in
                item.release_dates?.results.first { $0.iso_3166_1 == code }?
                    .release_dates.compactMap { $0.certification?.nonempty }.first
            }
            info.contentRating = ratings.first ?? "None"
        } else {
            let ratings = [country, "US"].compactMap { code in
                item.content_ratings?.results.first { $0.iso_3166_1 == code }?.rating?.nonempty
            }
            info.contentRating = ratings.first ?? "None"
        }
        let crew = (episode?.credits?.crew ?? []) + (item.credits?.crew ?? [])
        let cast = (item.credits?.cast ?? []) + (episode?.credits?.cast ?? []) + (episode?.credits?.guest_stars ?? [])
        info.people[.actors] = names(cast)
        info.people[.directors] = names(crew.filter { $0.job == "Director" })
        info.people[.coDirectors] = names(crew.filter { $0.job == "Co-Director" })
        info.people[.producers] = names(crew.filter { ["Producer", "Executive Producer"].contains($0.job ?? "") })
        info.people[.writers] = names(crew.filter { ["Screenplay", "Writer", "Story", "Teleplay"].contains($0.job ?? "") })
        info.people[.composers] = names(crew.filter { $0.job == "Original Music Composer" })

        // The first image becomes the cover, so landscape images come before posters.
        let code = String(language.locale.prefix(2))
        let stills = Self.ranked(episode?.images?.stills, primary: episode?.still_path, language: code)
        let backdrops = Self.ranked(item.images?.backdrops, primary: item.backdrop_path, language: code)
        let posters = Self.ranked(item.images?.posters, primary: item.poster_path, language: code)
        let sceneURLs = stills.prefix(8).compactMap { image($0, size: "w300") }
        let wideURLs = backdrops.prefix(30).compactMap { image($0, size: "w780") }
        let posterURLs = posters.prefix(24).compactMap { image($0, size: "w500") }
        // Episodes share the show's cover. Their stills follow it in the gallery.
        var images = wideURLs
        images.insert(contentsOf: sceneURLs, at: min(1, images.count))
        info.setImages(images, posters: posterURLs)
        return info
    }

    /// Best cover first. Votes are averaged with a neutral prior, so one enthusiastic vote
    /// can't win alone. Artwork that shows the title in the chosen language is preferred.
    private static func ranked(_ images: [Still]?, primary: String?, language: String) -> [String] {
        var images = images ?? []
        if let primary, !images.contains(where: { $0.file_path == primary }) {
            images.append(Still(file_path: primary, iso_639_1: nil,
                                vote_average: nil, vote_count: nil, width: nil))
        }
        let scores: [Double] = images.map { image in
            let votes = Double(max(0, image.vote_count ?? 0))
            var score = (votes * (image.vote_average ?? 0) + 3 * 5) / (votes + 3)
            if image.iso_639_1 == language { score += 1.5 } else if image.iso_639_1 == "en" { score += 1 }
            if image.file_path == primary { score += 0.5 }
            if let width = image.width, width < 780 { score -= 2 }
            return score
        }
        let order = images.indices.sorted { (left: Int, right: Int) -> Bool in
            if scores[left] != scores[right] { return scores[left] > scores[right] }
            return left < right
        }
        return order.compactMap { images[$0].file_path }
    }

    private static func stars(_ average: Double?) -> Int {
        average.map { Int((min(10, max(0, $0)) / 2).rounded()) } ?? 0
    }

    private func names(_ people: [Person]) -> [String] {
        var seen = Set<String>()
        return Array(people.compactMap { $0.name?.nonempty }.filter { seen.insert($0).inserted }.prefix(25))
    }

    private func image(_ path: String?, size: String) -> URL? {
        guard let path, path.range(of: #"^/[a-zA-Z0-9_-]+\.(?:jpg|png|webp)$"#,
                                   options: .regularExpression) != nil else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/" + size + path)
    }

    private struct Page: Decodable {
        let results: [Record]
        let total_pages: Int?
    }
    private struct Genre: Decodable { let name: String }
    private struct Still: Decodable {
        let file_path, iso_639_1: String?
        let vote_average: Double?
        let vote_count, width: Int?
    }
    private struct Images: Decodable { let backdrops, posters, stills: [Still]? }
    private struct Person: Decodable { let name, job: String? }
    private struct Credits: Decodable { let cast, crew, guest_stars: [Person]? }
    private struct Release: Decodable { let certification: String? }
    private struct Territory: Decodable {
        let iso_3166_1: String
        let release_dates: [Release]
    }
    private struct Releases: Decodable { let results: [Territory] }
    private struct Season: Decodable {
        let season_number: Int?
        let overview: String?
    }
    private struct Rating: Decodable { let iso_3166_1, rating: String? }
    private struct Ratings: Decodable { let results: [Rating] }

    private struct Record: Decodable {
        let id: Int
        let title, original_title, name, original_name: String?
        let release_date, first_air_date, air_date, tagline, overview: String?
        let poster_path, backdrop_path, still_path: String?
        let season_number, episode_number: Int?
        let genres, production_companies, networks: [Genre]?
        let vote_average: Double?
        let credits: Credits?
        let images: Images?
        let release_dates: Releases?
        let content_ratings: Ratings?
        let seasons: [Season]?

        var original: String { original_title?.nonempty ?? original_name?.nonempty ?? "" }
        var displayTitle: String? { title?.nonempty ?? name?.nonempty ?? original.nonempty }
        var date: String { release_date?.nonempty ?? first_air_date?.nonempty ?? "" }
    }
}
