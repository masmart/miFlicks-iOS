import Foundation

/// A QuickTime track reference. Positions count the audio and subtitle tracks after the video.
struct TrackLink: Equatable {
    enum Kind: String { case fallback = "fall", subtitle = "folw", forced = "forc" }
    let from: Int
    let to: Int
    let kind: Kind
}

/// Apple TV reads people from the com.apple.iTunes / iTunMOVI property list.
/// The MP4 muxer cannot write that freeform tag. Reserve an equal-sized text
/// item, then replace it in the private output before validation. This keeps
/// every media offset intact, including moov-first files and 64-bit mdat boxes.
struct AppleMovieTags {
    static let encoder: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "miFlicks " + (version?.nonempty ?? "development")
    }()

    private static let roles: [(key: String, field: PeopleField)] = [
        ("cast", .actors), ("directors", .directors), ("screenwriters", .writers), ("producers", .producers)
    ]
    private static let limit = 2 * 1024 * 1024
    private static let invalid = ExportFailure("Could not verify the M4V metadata. The original was kept.")
    private static let domain = Data("com.apple.iTunes".utf8)
    private static let movieKey = Data("iTunMOVI".utf8)
    private let replacement: Data
    private let links: [TrackLink]

    init(_ metadata: Metadata, links: [TrackLink] = []) throws {
        self.links = links
        let tool = metadata.advanced["Encoding Tool"]?.nonempty ?? Self.encoder
        var tags = Self.atom("©too", Self.textData(Data(tool.utf8)))
        // The MP4 muxer has no season description either.
        if metadata.kind == "TV Show", let text = metadata.seasonSynopsis.nonempty {
            tags += Self.atom("sdes", Self.textData(Data(text.utf8)))
        }
        var credits: [String: Any] = [:]
        for (key, role) in Self.roles {
            var names = metadata.people[role] ?? []
            if role == .directors { names += metadata.people[.coDirectors] ?? [] }
            var seen = Set<String>()
            let entries = names.compactMap { $0.nonempty }.filter { seen.insert($0).inserted }
            if !entries.isEmpty { credits[key] = entries.map { ["name": $0] } }
        }
        credits["studio"] = metadata.sorting["Studio"]?.nonempty
        if !credits.isEmpty {
            let xml = try PropertyListSerialization.data(fromPropertyList: credits, format: .xml, options: 0)
            guard xml.count < Self.limit else { throw Self.invalid }
            let domain = Self.atom("mean", Data(count: 4) + Self.domain)
            let name = Self.atom("name", Data(count: 4) + Self.movieKey)
            tags += Self.atom("----", domain + name + Self.textData(xml))
        }
        guard tags.count <= Self.limit else { throw Self.invalid }
        replacement = tags
    }

    // One 8-byte item header plus the 16-byte UTF-8 data header.
    var reservation: String {
        // Without other tags the slot is only as long as the encoding tool.
        let length = replacement.count - 24 + linkBytes
        return "miFlicks-reserved-".padding(toLength: length, withPad: "x", startingAt: 0)
    }

    // The muxer can't write these references either. Reserve their size in the same text
    // item, then move the space into the track headers. The movie header keeps its length.
    private var linkBytes: Int { links.count * 12 + Set(links.map(\.from)).count * 8 }

    private static func atom(_ type: String, _ payload: Data) -> Data {
        var size = UInt32(payload.count + 8).bigEndian
        let header = withUnsafeBytes(of: &size) { Data($0) }
        return header + Data(type.unicodeScalars.map { UInt8($0.value) }) + payload
    }

    private static func textData(_ value: Data) -> Data {
        atom("data", Data([0, 0, 0, 1, 0, 0, 0, 0]) + value)
    }

    func install(in url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let items = try Self.items(in: file)
        let expected = Self.atom("©lyr", Self.textData(Data(reservation.utf8)))
        guard let slot = items.first(where: { $0.type == "©lyr" }),
              slot.size == UInt64(replacement.count + linkBytes),
              try Self.read(file, at: slot.start, count: expected.count) == expected else {
            throw Self.invalid
        }
        guard links.isEmpty else {
            try installLinks(in: file, slot: slot)
            return
        }
        try file.seek(toOffset: slot.start)
        try file.write(contentsOf: replacement)
        guard try Self.read(file, at: slot.start, count: replacement.count) == replacement else {
            throw Self.invalid
        }
    }

    private func installLinks(in file: FileHandle, slot: Box) throws {
        guard let movie = try Self.boxes(file, in: 0..<(try file.seekToEnd())).first(where: { $0.type == "moov" }),
              movie.size <= 256 * 1024 * 1024 else { throw Self.invalid }
        var edits: [(range: Range<UInt64>, data: Data)] = [(slot.start..<slot.payload.upperBound, replacement)]
        func resize(_ box: Box, by delta: Int) throws {
            // Every header changed here uses the ordinary 32-bit size.
            guard box.payload.lowerBound - box.start == 8 else { throw Self.invalid }
            edits.append((box.start..<(box.start + 4), Self.integer(UInt32(Int(box.size) + delta))))
        }
        var parent = movie
        for name in ["udta", "meta", "ilst"] {
            let region = parent.type == "meta" ? (parent.payload.lowerBound + 4)..<parent.payload.upperBound : parent.payload
            guard let child = try Self.boxes(file, in: region).first(where: { $0.type == name }) else { throw Self.invalid }
            try resize(child, by: -linkBytes)
            parent = child
        }
        let tracks = try Self.boxes(file, in: movie.payload).filter { $0.type == "trak" }.map { track -> (box: Box, parts: [Box], id: Data) in
            let parts = try Self.boxes(file, in: track.payload)
            guard let header = parts.first(where: { $0.type == "tkhd" }) else { throw Self.invalid }
            // Version 1 headers store 64-bit dates before the track ID.
            let version = try Self.read(file, at: header.payload.lowerBound, count: 1)[0]
            return (track, parts, try Self.read(file, at: header.payload.lowerBound + (version == 1 ? 20 : 12), count: 4))
        }
        for from in Set(links.map(\.from)) {
            let own = links.filter { $0.from == from }
            guard tracks.indices.contains(from + 1), own.allSatisfy({ tracks.indices.contains($0.to + 1) }) else { throw Self.invalid }
            let track = tracks[from + 1]
            let references = own.reduce(Data()) { $0 + Self.atom($1.kind.rawValue, tracks[$1.to + 1].id) }
            if let existing = track.parts.first(where: { $0.type == "tref" }) {
                // Keep the chapter reference and use up the spare header with an empty box.
                try resize(existing, by: references.count)
                let end = existing.payload.upperBound
                edits.append((end..<end, references + Self.atom("free", Data())))
            } else {
                guard let header = track.parts.first(where: { $0.type == "tkhd" }) else { throw Self.invalid }
                let end = header.payload.upperBound
                edits.append((end..<end, Self.atom("tref", references)))
            }
            try resize(track.box, by: references.count + 8)
        }
        let original = try Self.read(file, at: movie.start, count: Int(movie.size))
        var updated = Data(capacity: original.count)
        var cursor = movie.start
        func copy(to end: UInt64) {
            let base = original.startIndex
            updated.append(original[(base + Int(cursor - movie.start))..<(base + Int(end - movie.start))])
        }
        for edit in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard edit.range.lowerBound >= cursor else { throw Self.invalid }
            copy(to: edit.range.lowerBound)
            updated.append(edit.data)
            cursor = edit.range.upperBound
        }
        copy(to: movie.payload.upperBound)
        // The same length means every sample offset in the file is still correct.
        guard updated.count == original.count else { throw Self.invalid }
        try file.seek(toOffset: movie.start)
        try file.write(contentsOf: updated)
        guard try Self.items(in: file).contains(where: { $0.start == slot.start + UInt64(linkBytes) }) else { throw Self.invalid }
    }

    private static func integer(_ value: UInt32) -> Data {
        var value = value.bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    // Recover credits on a later import, including files with other freeform tags.
    static func readCredits(from url: URL) throws -> [PeopleField: [String]] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        for item in try items(in: file) where item.type == "----" && item.size <= UInt64(limit) {
            let children = try boxes(file, in: item.payload)
            func value(_ name: String, skipping prefix: Int) throws -> Data? {
                guard let part = children.first(where: { $0.type == name }),
                      part.payload.count >= prefix else { return nil }
                return try read(file, at: part.payload.lowerBound + UInt64(prefix), count: part.payload.count - prefix)
            }
            guard try value("mean", skipping: 4) == domain, try value("name", skipping: 4) == movieKey,
                  let xml = try value("data", skipping: 8),
                  let info = try PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any]
            else { continue }
            var people: [PeopleField: [String]] = [:]
            for (key, role) in roles {
                guard let entries = info[key] as? [[String: Any]] else { continue }
                people[role] = entries.compactMap { ($0["name"] as? String)?.nonempty }
            }
            return people
        }
        return [:]
    }

    private struct Box {
        let type: String
        let start: UInt64
        let payload: Range<UInt64>
        var size: UInt64 { payload.upperBound - start }
    }

    private static func items(in file: FileHandle) throws -> [Box] {
        var region: Range<UInt64> = 0..<(try file.seekToEnd())
        for name in ["moov", "udta", "meta", "ilst"] {
            guard let box = try boxes(file, in: region).first(where: { $0.type == name }) else { return [] }
            region = box.payload
            if name == "meta" {
                guard region.count >= 4 else { throw invalid }
                region = (region.lowerBound + 4)..<region.upperBound
            }
        }
        return try boxes(file, in: region)
    }

    // Skip payloads by seeking. Clamp sizes to the parent before adding offsets.
    private static func boxes(_ file: FileHandle, in region: Range<UInt64>) throws -> [Box] {
        var result: [Box] = []
        var cursor = region.lowerBound
        while cursor < region.upperBound {
            let remaining = region.upperBound - cursor
            guard remaining >= 8, result.count < 4096 else { throw invalid }
            let header = try read(file, at: cursor, count: 8)
            let type = String(decoding: header.suffix(4).map { UInt16($0) }, as: UTF16.self)
            var size = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            var length: UInt64 = 8
            if size == 1 {
                guard remaining >= 16 else { throw invalid }
                size = try read(file, at: cursor + 8, count: 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                length = 16
            } else if size == 0 {
                size = remaining
            }
            guard size >= length, size <= remaining else { throw invalid }
            result.append(Box(type: type, start: cursor, payload: (cursor + length)..<(cursor + size)))
            cursor += size
        }
        return result
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try file.seek(toOffset: offset)
        guard let bytes = try file.read(upToCount: count), bytes.count == count else { throw invalid }
        return bytes
    }
}
