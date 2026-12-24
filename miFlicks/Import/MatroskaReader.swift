import Foundation

/// Reads Matroska/WebM headers without decoding frames. Element IDs follow
/// https://www.matroska.org/technical/elements.html
final class MatroskaReader {
    private struct Element {
        let id: UInt64
        let payload: Range<UInt64>
    }

    private let handle: FileHandle
    private var budget = 200_000
    private var textBudget = 2_000_000
    private var file = FileInspection()
    private var videoFound = false
    private var tracksRead = false
    private var index: [UInt64] = []

    private init(handle: FileHandle) { self.handle = handle }

    static func read(_ url: URL) throws -> FileInspection {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let reader = MatroskaReader(handle: handle)
        let end = try handle.seekToEnd()
        var position: UInt64 = 0
        while position < end {
            let item = try reader.element(at: position, end: end)
            if item.id == 0x18538067 {
                try reader.segment(item.payload)
                // An incomplete list would silently drop audio or subtitles.
                guard reader.tracksRead, reader.videoFound || !reader.file.tracks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                return reader.file
            }
            position = item.payload.upperBound
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    private func bytes(at offset: UInt64, count: Int) throws -> [UInt8] {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Array(data)
    }

    private func element(at offset: UInt64, end: UInt64) throws -> Element {
        try Task.checkCancellation()
        guard budget > 0, offset < end else { throw CocoaError(.fileReadCorruptFile) }
        budget -= 1
        let header = try bytes(at: offset, count: Int(min(12, end - offset)))
        var cursor = 0
        func vint(isID: Bool) throws -> UInt64 {
            guard cursor < header.count else { throw CocoaError(.fileReadCorruptFile) }
            let head = header[cursor]
            let length = head.leadingZeroBitCount + 1
            guard length <= (isID ? 4 : 8), cursor + length <= header.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var value = UInt64(isID ? head : head & (0xFF >> length))
            for byte in header[(cursor + 1)..<(cursor + length)] { value = (value << 8) | UInt64(byte) }
            cursor += length
            if !isID && value == (UInt64(1) << (7 * length)) - 1 { return UInt64.max }
            return value
        }
        let id = try vint(isID: true)
        let size = try vint(isID: false)
        let start = offset + UInt64(cursor)
        let length = size == UInt64.max ? end - start : size
        // A file that was cut off ends before its last elements do.
        return Element(id: id, payload: start..<(start + min(length, end - start)))
    }

    private func children(_ item: Element?) throws -> [Element] {
        guard let item else { return [] }
        var result = [Element]()
        var offset = item.payload.lowerBound
        while offset < item.payload.upperBound {
            let child = try element(at: offset, end: item.payload.upperBound)
            result.append(child)
            offset = child.payload.upperBound
        }
        return result
    }

    private func integer(_ items: [Element], _ id: UInt64) throws -> UInt64? {
        guard let range = items.first(where: { $0.id == id })?.payload, (1...8).contains(range.count)
        else { return nil }
        return try bytes(at: range.lowerBound, count: range.count).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private func real(_ items: [Element], _ id: UInt64) throws -> Double? {
        guard let value = try integer(items, id) else { return nil }
        switch items.first(where: { $0.id == id })?.payload.count {
        case 4: return Double(Float(bitPattern: UInt32(truncatingIfNeeded: value)))
        case 8: return Double(bitPattern: value)
        default: return nil
        }
    }

    private func string(_ items: [Element], _ id: UInt64) throws -> String? {
        guard let range = items.first(where: { $0.id == id })?.payload, !range.isEmpty else { return nil }
        let count = min(range.count, 4096)
        textBudget -= count
        guard textBudget >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        let data = try bytes(at: range.lowerBound, count: count)
        return String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).nonempty
    }

    private func segment(_ range: Range<UInt64>) throws {
        var offset = range.lowerBound
        var visited = Set<UInt64>()
        do {
            while offset < range.upperBound {
                let item = try element(at: offset, end: range.upperBound)
                visited.insert(offset)
                offset = item.payload.upperBound
                try section(item)
            }
        } catch {
            try Task.checkCancellation()
            // One damaged place must not hide the rest. The index at the start lists the other sections.
            ActivityLog.app.write("Matroska data at \(offset) is damaged.")
            budget = max(budget, 50_000)
            for position in index where position < range.upperBound - range.lowerBound {
                let target = range.lowerBound + position
                guard visited.insert(target).inserted, let item = try? element(at: target, end: range.upperBound) else { continue }
                try? section(item)
            }
        }
    }

    private func section(_ item: Element) throws {
        switch item.id {
        case 0x114D9B74:
            for entry in try children(item) where entry.id == 0x4DBB {
                if let position = try integer(try children(entry), 0x53AC) { index.append(position) }
            }
        case 0x1549A966:
            let info = try children(item)
            if let ticks = try real(info, 0x4489) {
                let scale = try integer(info, 0x2AD7B1) ?? 1_000_000
                file.duration = FileInspection.timestamp(ticks * Double(scale) / 1e9)
            }
            file.tags["title"] = try string(info, 0x7BA9)
            file.tags["encoder"] = try string(info, 0x5741)
            if let raw = try integer(info, 0x4461) {
                let date = Date(timeIntervalSinceReferenceDate: Double(Int64(bitPattern: raw)) / 1e9)
                file.tags["creation"] = ISO8601DateFormatter().string(from: date)
            }
        case 0x1654AE6B:
            for entry in try children(item) where entry.id == 0xAE { try track(entry) }
            tracksRead = true
        case 0x1043A770:
            var chosen: [Element]?
            for edition in try children(item) where edition.id == 0x45B9 {
                let fields = try children(edition)
                if try integer(fields, 0x45BD) == 1 { continue }
                if chosen == nil { chosen = fields }
                if try integer(fields, 0x45DB) == 1 { chosen = fields; break }
            }
            if let chosen { try chapters(chosen, depth: 0) }
        case 0x1254C367:
            for entry in try children(item) where entry.id == 0x7373 { try tags(entry) }
        default: break // Skip clusters, attachments and cues by size.
        }
    }

    private func track(_ item: Element) throws {
        let fields = try children(item)
        guard let type = try integer(fields, 0x83), [1, 2, 17].contains(type) else { return }
        let id = try string(fields, 0x86) ?? "Unknown"
        let codec = ["V_MPEG4/ISO/AVC": "H.264", "V_MPEGH/ISO/HEVC": "HEVC", "V_AV1": "AV1",
                     "V_VP9": "VP9", "A_AAC": "AAC", "A_OPUS": "Opus", "A_AC3": "Dolby Digital",
                     "A_EAC3": "Dolby Digital Plus", "A_DTS": "DTS", "A_TRUEHD": "TrueHD",
                     "S_TEXT/UTF8": "SubRip", "S_TEXT/ASS": "ASS", "S_TEXT/SSA": "SSA",
                     "S_HDMV/PGS": "PGS", "S_VOBSUB": "VobSub"][id] ?? id
        if type == 1 {
            videoFound = true
            let video = try children(fields.first { $0.id == 0xE0 })
            let width = try integer(video, 0xB0) ?? 0
            let height = try integer(video, 0xBA) ?? 0
            let interval = try integer(fields, 0x23E383) ?? 0
            var avcHeader: [UInt8] = []
            if codec == "H.264", let data = fields.first(where: { $0.id == 0x63A2 })?.payload,
               data.upperBound - data.lowerBound >= 4 {
                avcHeader = try bytes(at: data.lowerBound, count: 4)
            }
            file.video(codec: codec, width: Int(clamping: width), height: Int(clamping: height),
                       rate: interval > 0 ? 1e9 / Double(interval) : 0,
                       name: try string(fields, 0x536E), avcHeader: avcHeader)
            return
        }
        guard file.tracks.count < 512 else { throw CocoaError(.fileReadCorruptFile) }
        let audio = try children(fields.first { $0.id == 0xE1 })
        let channels = try integer(audio, 0x9F) ?? (type == 2 ? 1 : 0)
        let sampleRate = try real(audio, 0x78B5) ?? real(audio, 0xB5) ?? 0
        let language = try string(fields, 0x22B59D) ?? string(fields, 0x22B59C)
        let enabled = try integer(fields, 0xB9) != 0
        let forced = try integer(fields, 0x55AA) == 1
        let encoding = id.hasPrefix("S_TEXT/") ? "Unicode (UTF-8)" :
            (["PGS", "VobSub"].contains(codec) ? "Bitmap" : "Unknown")
        file.addTrack(subtitle: type == 17, codec: codec, language: language, name: try string(fields, 0x536E),
                      channels: Int(clamping: channels), sampleRate: sampleRate, enabled: enabled,
                      forced: forced, encoding: encoding)
    }

    private func chapters(_ fields: [Element], depth: Int) throws {
        guard depth < 16 else { throw CocoaError(.fileReadCorruptFile) }
        for atom in fields where atom.id == 0xB6 {
            let parts = try children(atom)
            if try integer(parts, 0x4598) == 0 { continue }
            if let time = try integer(parts, 0x91), try integer(parts, 0x98) != 1 {
                guard file.chapters.count < 10_000 else { throw CocoaError(.fileReadCorruptFile) }
                let display = try children(parts.first { $0.id == 0x80 })
                file.addChapter(seconds: Double(time) / 1e9, title: try string(display, 0x85))
            }
            if parts.contains(where: { $0.id == 0xB6 }) { try chapters(parts, depth: depth + 1) }
        }
    }

    private func tags(_ item: Element) throws {
        let fields = try children(item)
        let targets = try children(fields.first { $0.id == 0x63C0 })
        guard !targets.contains(where: { [0x63C5, 0x63C4, 0x63C6, 0x63C9].contains($0.id) }) else { return }
        for tag in fields where tag.id == 0x67C8 {
            let pair = try children(tag)
            if let name = try string(pair, 0x45A3)?.lowercased(),
               let key = ["genre": "genre", "description": "description", "summary": "description",
                          "comment": "comment", "copyright": "copyright", "date_released": "date",
                          "date": "date", "encoded_by": "encodedby", "encoder": "encoder",
                          "title": "title", "album": "Album", "artist": "Artist", "album_artist": "Album Artist",
                          "albumartist": "Album Artist", "composer": "Composer", "grouping": "Grouping",
                          "production_studio": "Studio", "studio": "Studio", "network": "TV Network",
                          "show": "show", "season_number": "season", "episode_number": "episode",
                          "disc": "Disc Number", "track": "Track Number", "tracktotal": "Track Count",
                          "disctotal": "Disc Count", "sort_title": "Sort Name", "sort_artist": "Sort Artist"][name],
               let value = try string(pair, 0x4487) {
                if key == "Disc Number" || key == "Track Number" {
                    let parts = value.split(separator: "/")
                    if let first = parts.first { file.tags[key] = String(first) }
                    if parts.count == 2 { file.tags[key == "Disc Number" ? "Disc Count" : "Track Count"] = String(parts[1]) }
                } else {
                    file.tags[key] = value
                }
            }
        }
    }
}
