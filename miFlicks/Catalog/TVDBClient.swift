import Foundation

/// One shared, in-memory login per configuration. PINs are only sent to /login.
actor TVDBClient {
    let apiKey: String
    let pin: String?
    let http: CatalogHTTP
    private var session: Task<String, Error>?

    init(apiKey: String, pin: String?, http: CatalogHTTP) {
        self.apiKey = apiKey
        self.pin = pin
        self.http = http
    }

    func authenticate() async throws { _ = try await token() }

    private func token() async throws -> String {
        if let session { return try await session.value }
        let login = Task<String, Error> { [apiKey, pin, http] in
            var body = ["apikey": apiKey]
            if let pin { body["pin"] = pin }
            let data = try JSONEncoder().encode(body)
            let result = try await http.fetch(Envelope<Login>.self, source: .tvdb, path: "login", body: data)
            guard let value = result.data?.token.nonempty else { throw CatalogError.credentials(.tvdb) }
            return value
        }
        session = login
        do { return try await login.value }
        catch {
            session = nil
            throw error
        }
    }

    private func get<T: Decodable>(_ type: T.Type, path: String, query: [String: String] = [:]) async throws -> T {
        for attempt in 0...1 {
            let access = try await token()
            try Task.checkCancellation()
            do {
                let response = try await http.fetch(Envelope<T>.self, source: .tvdb, path: path,
                                                    query: query, token: access)
                guard let value = response.data else { throw CatalogError.noMatch }
                return value
            } catch CatalogError.credentials(_) where attempt == 0 {
                session = nil
            }
        }
        throw CatalogError.credentials(.tvdb)
    }

    func search(_ query: CatalogQuery, page: Int) async throws -> CatalogPage {
        let limit = 25
        var params = ["query": query.trimmed, "type": "series", "limit": String(limit),
                      "offset": String((page - 1) * limit)]
        if !query.year.isEmpty { params["year"] = query.year }
        let records = try await get([Result].self, path: "search", query: params)
        let lang = query.language.threeLetterCode
        let hits: [CatalogHit] = records.compactMap { record in
            guard let id = record.key, id > 0,
                  let name = record.translations[lang]?.nonempty ?? record.name?.nonempty else { return nil }
            let year = record.year?.nonempty ?? String((record.firstAir ?? "").prefix(4))
            return CatalogHit(source: .tvdb, kind: .series, key: id, title: name, year: year,
                              original: record.name ?? "",
                              overview: record.overviews[lang]?.nonempty ?? record.overview ?? "")
        }
        return CatalogPage(hits: hits, hasMore: records.count == limit && page < 200)
    }

    func details(_ hit: CatalogHit, language: CatalogLanguage, number: EpisodeNumber?,
                 dvdOrder: Bool = false) async throws -> Metadata {
        let path = "series/\(hit.key)"
        let series = try await get(Series.self, path: path + "/extended")
        guard series.id == hit.key else { throw CatalogError.badResponse }
        var info = Metadata(name: "", year: hit.year)
        info.show = hit.title
        info.kind = MediaKind.series.rawValue
        info.releaseDate = series.firstAired ?? ""
        info.genre = series.genres?.first?.name ?? ""
        info.seasonSynopsis = hit.overview.nonempty ?? series.overview ?? ""
        var seen = Set<String>()
        let names = (series.characters ?? []).compactMap { $0.personName?.nonempty }
        info.people[.actors] = Array(names.filter { seen.insert($0).inserted }.prefix(25))
        var still: URL?

        if let number {
            let params = ["season": String(number.season), "episodeNumber": String(number.episode), "page": "0"]
            let page: Episodes
            let order = dvdOrder ? "dvd" : "default"
            do { page = try await get(Episodes.self, path: path + "/episodes/" + order, query: params) }
            catch CatalogError.noMatch { throw CatalogError.episodeNotFound(number) }
            guard let episode = page.episodes?.first(where: {
                $0.seasonNumber == number.season && $0.number == number.episode
            }) else { throw CatalogError.episodeNotFound(number) }

            let lang = language.threeLetterCode
            var translation: Translation?
            if episode.nameTranslations?.contains(lang) == true || episode.overviewTranslations?.contains(lang) == true {
                do { translation = try await get(Translation.self, path: "episodes/\(episode.id)/translations/\(lang)") }
                catch CatalogError.noMatch { translation = nil }
            }
            if let absolute = episode.absoluteNumber, absolute > 0 {
                info.sorting["Absolute Episode Number"] = String(absolute)
            }
            info.name = translation?.name?.nonempty ?? episode.name?.nonempty ?? ""
            info.synopsis = translation?.overview?.nonempty ?? episode.overview?.nonempty ?? ""
            info.releaseDate = episode.aired?.nonempty ?? info.releaseDate
            still = image(episode.image)
        }
        if info.releaseDate.count >= 4 { info.year = String(info.releaseDate.prefix(4)) }

        let candidates = (series.artworks ?? []).filter { art in
            guard let w = art.width, let h = art.height, h > 0 else { return false }
            return (0.55...1.95).contains(Double(w) / Double(h))
        }
        // TheTVDB scores artwork by popularity. Landscape images come first.
        .enumerated().sorted { (left, right) -> Bool in
            let a = left.element.score ?? 0, b = right.element.score ?? 0
            return a == b ? left.offset < right.offset : a > b
        }.map { $0.element }
        let wide = candidates.filter { ($0.width ?? 0) > ($0.height ?? 0) }
        // Episodes share the show's cover. The still follows it in the gallery.
        var images = wide.compactMap { image($0.image) }
        if let still { images.insert(still, at: min(1, images.count)) }
        let posters = [image(series.image)].compactMap { $0 } + candidates.compactMap { image($0.image) }
        info.setImages(images, posters: posters)
        return info
    }

    private func image(_ path: String?) -> URL? {
        guard let path, let url = URL(string: path), url.scheme == "https", let host = url.host,
              host == "thetvdb.com" || host.hasSuffix(".thetvdb.com"),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    private struct Envelope<T: Decodable>: Decodable { let data: T? }
    private struct Login: Decodable { let token: String }
    private struct Translation: Decodable { let name, overview: String? }
    private struct Genre: Decodable { let name: String? }
    private struct Role: Decodable { let personName: String? }
    private struct Art: Decodable {
        let image: String?
        let width, height: Int?
        let score: Double?
    }
    private struct Series: Decodable {
        let id: Int
        let firstAired, overview, image: String?
        let genres: [Genre]?
        let characters: [Role]?
        let artworks: [Art]?
    }
    private struct Episodes: Decodable { let episodes: [Episode]? }
    private struct Episode: Decodable {
        let id, seasonNumber, number: Int
        let absoluteNumber: Int?
        let name, aired, image, overview: String?
        let nameTranslations, overviewTranslations: [String]?
    }

    private struct Result: Decodable {
        let key: Int?
        let year, name, firstAir, overview: String?
        let translations, overviews: [String: String]

        enum CodingKeys: String, CodingKey {
            case tvdb_id, id, year, name, first_air_time, overview, translations, overviews
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func string(_ key: CodingKeys) -> String? {
                if let value = try? c.decode(String.self, forKey: key) { return value }
                if let value = try? c.decode(Int.self, forKey: key) { return String(value) }
                return nil
            }
            let id = string(.tvdb_id) ?? string(.id)?.replacingOccurrences(of: "series-", with: "")
            key = id.flatMap { Int($0) }
            year = string(.year)
            firstAir = string(.first_air_time)
            name = string(.name)
            overview = string(.overview)
            translations = (try? c.decode([String: String].self, forKey: .translations)) ?? [:]
            overviews = (try? c.decode([String: String].self, forKey: .overviews)) ?? [:]
        }
    }
}
