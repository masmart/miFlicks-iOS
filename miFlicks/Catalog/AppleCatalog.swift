import Foundation

/// Title lookup against Apple's US iTunes Search API. No artwork or media previews.
actor AppleCatalog {
    private let http: CatalogHTTP
    private var calls = [Date]()
    private var cache: [String: (time: Date, records: [Record])] = [:]

    init(http: CatalogHTTP) { self.http = http }

    private struct Response: Decodable { let results: [Record] }

    struct Record: Decodable {
        let collectionId, trackId, trackNumber, trackTimeMillis: Int?
        let artistName, collectionName, trackName, releaseDate: String?
        let primaryGenreName, contentAdvisoryRating: String?
        let longDescription, shortDescription: String?
        let collectionViewUrl, trackViewUrl: String?

        var season: Int? {
            guard let name = collectionName,
                  let marker = name.range(of: #"(?i)\bseason\s+\d+\b"#, options: .regularExpression)
            else { return nil }
            return Int(name[marker].filter { $0.isNumber })
        }

        var storeLink: URL? {
            guard let string = trackViewUrl ?? collectionViewUrl, let url = URL(string: string),
                  url.scheme == "https", let host = url.host, host.hasSuffix(".apple.com"),
                  url.user == nil, url.password == nil, url.port == nil else { return nil }
            return url
        }
    }

    private func request(_ path: String, parameters: [String: String]) async throws -> [Record] {
        let key = path + parameters.keys.sorted().map { "\($0)=\(parameters[$0] ?? "")" }.joined(separator: "&")
        let now = Date()
        if let item = cache[key], now.timeIntervalSince(item.time) < 300 { return item.records }
        calls.removeAll { now.timeIntervalSince($0) >= 60 }
        guard calls.count < 20 else { throw CatalogError.rateLimit }
        calls.append(now)
        let result = try await http.fetch(Response.self, source: .apple, path: path, query: parameters)
        if cache.count >= 40 { cache.removeAll() }
        cache[key] = (now, result.results)
        return result.results
    }

    func test() async throws {
        _ = try await request("search", parameters: ["term": "Dune", "media": "movie", "country": "US", "limit": "1"])
    }

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        let show = query.kind == .series
        let rows = try await request("search", parameters: [
            "term": query.trimmed, "country": "US", "lang": "en_us", "limit": "50",
            "media": show ? "tvShow" : "movie", "entity": show ? "tvSeason" : "movie",
            "attribute": show ? "showTerm" : "movieTerm"
        ])
        let hits: [CatalogHit] = rows.compactMap { row in
            guard let key = show ? row.collectionId : row.trackId,
                  let title = show ? row.collectionName?.nonempty : row.trackName?.nonempty else { return nil }
            if show, let number = query.number, row.season != number.season { return nil }
            let year = String((row.releaseDate ?? "").prefix(4))
            if !show && !query.year.isEmpty && year != query.year { return nil }
            return CatalogHit(source: .apple, kind: query.kind, key: key, title: title, year: year,
                              original: show ? (row.artistName ?? "") : "",
                              overview: row.longDescription ?? row.shortDescription ?? "", store: row,
                              runtime: show ? nil : row.trackTimeMillis.flatMap { $0 > 0 ? Double($0) / 1000 : nil })
        }
        return CatalogPage(hits: hits)
    }

    func details(_ hit: CatalogHit, number: EpisodeNumber?) async throws -> Metadata {
        guard let parent = hit.store else { throw CatalogError.badResponse }
        var record = parent
        if let number {
            guard parent.season == number.season else { throw CatalogError.episodeNotFound(number) }
            let rows = try await request("lookup", parameters: [
                "id": String(hit.key), "entity": "tvEpisode", "country": "US", "limit": "200"
            ])
            let candidates = rows.filter {
                $0.collectionId == hit.key && $0.trackNumber == number.episode && $0.trackName?.nonempty != nil
            }
            guard candidates.count == 1, let episode = candidates.first else {
                throw CatalogError.episodeNotFound(number)
            }
            record = episode
        }
        let title = record.trackName?.nonempty ?? (hit.kind == .series ? "" : parent.artistName?.nonempty ?? hit.title)
        let date = String((record.releaseDate ?? "").prefix(10))
        var info = Metadata(name: title, year: date.isEmpty ? hit.year : String(date.prefix(4)))
        info.kind = hit.kind.rawValue
        if hit.kind == .series {
            info.show = parent.artistName?.nonempty ?? hit.title
            if let season = parent.season, number == nil { info.season = String(season) }
        }
        let overview = record.longDescription?.nonempty ?? record.shortDescription ?? ""
        if hit.kind == .series && number == nil { info.seasonSynopsis = overview } else { info.synopsis = overview }
        info.releaseDate = date
        info.genre = record.primaryGenreName ?? parent.primaryGenreName ?? ""
        info.contentRating = record.contentAdvisoryRating ?? parent.contentAdvisoryRating ?? "None"
        info.storeLink = record.storeLink ?? parent.storeLink
        return info
    }
}
