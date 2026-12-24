import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ExportResult: Equatable {
    var url: URL
    var warnings: [String] = []
}

enum M4VEncoder {
    static func encode(_ job: EncodingPlan, in folder: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> ExportResult {
        try Task.checkCancellation()
        let inputAccess = job.source.startAccessingSecurityScopedResource()
        let folderAccess = folder.startAccessingSecurityScopedResource()
        defer {
            if inputAccess { job.source.stopAccessingSecurityScopedResource() }
            if folderAccess { folder.stopAccessingSecurityScopedResource() }
        }

        await CloudFile.download(job.source)
        try Task.checkCancellation()
        let manager = FileManager.default
        guard try job.source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ExportFailure("The video is no longer available. Add it again.")
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let scratch = manager.temporaryDirectory.appendingPathComponent("miFlicks-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: scratch) }

        let target = scratch.appendingPathComponent("output.m4v")
        let tags = scratch.appendingPathComponent("metadata.txt")
        let movieTags = try AppleMovieTags(job.metadata, links: job.trackLinks)
        try job.metadataDocument(reservation: movieTags.reservation).write(to: tags, atomically: true, encoding: .utf8)
        var warnings: [String] = []
        if job.inspectionFailed {
            warnings.append("Source inspection failed. All available audio was included. Check chapters and subtitles.")
        }
        if job.hasBitmapSubtitles {
            warnings.append("Bitmap subtitles cannot be stored as selectable M4V text and were skipped.")
        }

        var cover: URL?
        do {
            cover = try await artwork(job.metadata.artwork, in: scratch)
        } catch {
            try Task.checkCancellation()
            warnings.append("The selected poster was unavailable. The video was saved without it.")
        }

        var plan = job
        if job.inspectionFailed || job.video == nil {
            // Read only stream headers on formats AVFoundation cannot inspect.
            // A missing header leaves the normal transcode fallback in place.
            let probe = scratch.appendingPathComponent("streams.txt")
            let options = ["-hide_banner", "-nostdin", "-loglevel", "error", "-n",
                           "-protocol_whitelist", "file", "-i", job.source.path, "-map", "0:V:0", "-map", "0:a?",
                           "-c", "copy", "-t", "0", "-f", "framecrc", probe.path]
            _ = try? await EncoderRun().run(options)
            try Task.checkCancellation()
            if let headers = try? String(contentsOf: probe, encoding: .utf8) { plan.applyStreamHeaders(headers) }
        }
        if plan.convertsVideo {
            plan.color = await color(of: job.source)
            try Task.checkCancellation()
            if plan.mapsToSDR {
                warnings.append("HDR was converted to SDR for H.264. Choose an HEVC preset to keep HDR.")
            }
        }
        let args = try plan.arguments(tags: tags, cover: cover, target: target)
        _ = try await EncoderRun().run(args, durationMS: job.durationMS, progress: progress)
        try Task.checkCancellation()
        try movieTags.install(in: target)
        let quality = try await M4VFile.validate(target, largeFile: job.largeFile)
        let name = M4VFile.name(job.exportTitle, quality: job.output.keepsSourceName ? nil : quality)
        let url = try M4VFile.publish(target, in: folder, filename: name)
        return ExportResult(url: url, warnings: warnings)
    }

    static func color(of source: URL) async -> VideoColor {
        let options = ["-hide_banner", "-nostdin", "-protocol_whitelist", "file", "-i", source.path,
                       "-map", "0:V:0", "-c", "copy", "-t", "0", "-f", "null", "-"]
        guard let report = try? await EncoderRun().run(options) else { return VideoColor() }
        return VideoColor(report: report)
    }

    private static func artwork(_ selection: Metadata.Artwork, in folder: URL) async throws -> URL? {
        if let name = selection.imageName { return Bundle.main.url(forResource: name, withExtension: "jpg") }
        guard case let .remote(url) = selection else { return nil }
        guard url.scheme == "https", let host = url.host?.lowercased(),
              host == "image.tmdb.org" || host == "thetvdb.com" || host.hasSuffix(".thetvdb.com") else {
            throw URLError(.badURL)
        }
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 15)
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 20_000_000,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let type = CGImageSourceGetType(source) else { throw URLError(.cannotDecodeContentData) }

        let ext: String
        switch type as String {
        case UTType.jpeg.identifier: ext = "jpg"
        case UTType.png.identifier: ext = "png"
        default: throw URLError(.cannotDecodeContentData)
        }
        let poster = folder.appendingPathComponent("cover." + ext)
        try FileManager.default.copyItem(at: file, to: poster)
        return poster
    }
}
