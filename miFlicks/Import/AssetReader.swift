import AVFoundation
import Foundation

enum AssetReader {
    static func read(_ url: URL) async throws -> FileInspection {
        let asset = AVURLAsset(url: url)
        var file = FileInspection()
        let tracks = try await asset.load(.tracks)
        guard !tracks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let time = try? await asset.load(.duration)
        if let duration = time {
            file.duration = FileInspection.timestamp(duration.seconds)
        }
        for track in tracks {
            try Task.checkCancellation()
            let type = track.mediaType
            let characteristics = (try? await track.load(.mediaCharacteristics)) ?? []
            guard [AVMediaType.video, .audio, .subtitle, .closedCaption, .text].contains(type) else { continue }
            let formats = try? await track.load(.formatDescriptions)
            let format = formats?.first
            let codec = format.map { codecName(CMFormatDescriptionGetMediaSubType($0)) } ?? "Unknown"
            // Plain QuickTime text tracks can carry chapter markers.
            if type == .text && !["Timed Text", "WebVTT"].contains(codec) { continue }
            let subtitle = type != .video && type != .audio
            let fields = (try? await track.load(.commonMetadata)) ?? []
            let name = await title(in: fields)
            if type == .video {
                let dimensions = format.map { CMVideoFormatDescriptionGetDimensions($0) }
                let fps = (try? await track.load(.nominalFrameRate)) ?? 0
                var header: [UInt8] = []
                if codec == "H.264", let format,
                   let atoms = CMFormatDescriptionGetExtension(format,
                       extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                   let configuration = atoms["avcC"] as? Data {
                    header = Array(configuration.prefix(4))
                }
                file.video(codec: codec, width: Int(dimensions?.width ?? 0),
                           height: Int(dimensions?.height ?? 0), rate: Double(fps), name: name, avcHeader: header)
                continue
            }
            let tag = try? await track.load(.extendedLanguageTag)
            let language = try? await track.load(.languageCode)
            let enabled = (try? await track.load(.isEnabled)) ?? true
            var channels = 0, sampleRate = 0.0
            let bitrate = type == .audio ? Double((try? await track.load(.estimatedDataRate)) ?? 0) : 0
            if type == .audio, let format, let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                channels = Int(description.pointee.mChannelsPerFrame)
                sampleRate = description.pointee.mSampleRate
            }
            file.addTrack(subtitle: subtitle, codec: codec, language: tag ?? language, name: name,
                          channels: channels, sampleRate: sampleRate, enabled: enabled,
                          forced: characteristics.contains(.containsOnlyForcedSubtitles),
                          encoding: "Unicode (UTF-8)", bitrate: bitrate)
        }
        let languages = Locale.preferredLanguages + ["en", "und"]
        var chapters = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages)
        if chapters?.isEmpty != false {
            let locales = try? await asset.load(.availableChapterLocales)
            if let locale = locales?.first {
                chapters = try? await asset.loadChapterMetadataGroups(withTitleLocale: locale,
                                                                     containingItemsWithCommonKeys: [.commonKeyTitle])
            }
        }
        if let groups = chapters {
            for group in groups {
                try Task.checkCancellation()
                let label = await title(in: group.items)
                file.addChapter(seconds: group.timeRange.start.seconds, title: label)
            }
        }
        let fields = (try? await asset.load(.commonMetadata)) ?? []
        for field in fields {
            guard let key = field.commonKey?.rawValue.lowercased(),
                  let mapped = ["title": "title", "description": "description", "copyright": "copyright",
                                "creationdate": "creation", "software": "encoder", "type": "genre",
                                "artist": "Artist", "albumname": "Album", "creator": "Artist"][key],
                  let value = try? await field.load(.stringValue), !value.isEmpty else { continue }
            file.tags[mapped] = String(value.prefix(4096))
        }
        // iTunes container tags not covered by the common key space.
        let metadata = (try? await asset.load(.metadata)) ?? []
        let keys = [
            "©nam": "title", "©cmt": "comment", "©gen": "genre", "©day": "date", "©too": "encoder",
            "ldes": "description", "desc": "description", "sdes": "seasonDescription", "©enc": "encodedby", "©alb": "Album",
            "©grp": "Grouping", "©ART": "Artist", "aART": "Album Artist", "©wrt": "Composer",
            "tvnn": "TV Network", "tvsh": "show", "tvsn": "season", "tves": "episode",
            "soal": "Sort Album", "soaa": "Sort Album Artist", "soar": "Sort Artist",
            "soco": "Sort Composer", "sonm": "Sort Name", "sosn": "Sort Show"
        ]
        for field in metadata {
            guard let identifier = field.identifier?.rawValue, identifier.hasPrefix("itsk/") else { continue }
            let atom = String(identifier.dropFirst(5)).replacingOccurrences(of: "%A9", with: "©", options: .caseInsensitive)
            if atom == "trkn" || atom == "disk" {
                let payload = try? await field.load(.dataValue)
                if let data = payload {
                    file.setIndex(Array(data.prefix(6)), prefix: atom == "trkn" ? "Track" : "Disc")
                }
                continue
            }
            guard let key = keys[atom] else { continue }
            let text = try? await field.load(.stringValue)
            if let value = text, !value.isEmpty {
                file.tags[key] = String(value.prefix(4096))
            } else if key == "season" || key == "episode" {
                let number = try? await field.load(.numberValue)
                file.tags[key] = number?.stringValue
            }
        }
        if ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) {
            file.people = (try? AppleMovieTags.readCredits(from: url)) ?? [:]
        }
        return file
    }

    private static func title(in items: [AVMetadataItem]) async -> String? {
        for item in items where item.commonKey == .commonKeyTitle {
            let string = try? await item.load(.stringValue)
            if let value = string { return String(value.prefix(1024)) }
        }
        return nil
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        let name = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return ["avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "mp4a": "AAC", "aac": "AAC",
                "ac-3": "Dolby Digital", "ec-3": "Dolby Digital Plus", "tx3g": "Timed Text",
                "wvtt": "WebVTT", "c608": "CEA-608", "c708": "CEA-708"][name] ?? name
    }
}
