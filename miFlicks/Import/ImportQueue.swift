import SwiftUI
import UniformTypeIdentifiers

extension Workspace {
    static let videoTypes = Set(["mp4", "m4v", "mov", "mkv", "avi", "webm", "mpg", "mpeg", "mts", "m2ts", "ts", "wmv"])

    @MainActor
    func accept(_ urls: [URL]) -> Bool {
        guard !isEncoding else { return false }
        let folders = urls.filter { Self.isFolder($0) }
        let videos = urls.filter { !folders.contains($0) && Self.isVideo($0) }
        guard !videos.isEmpty || !folders.isEmpty else { return false }
        if !videos.isEmpty { stageFiles(videos) }
        if !folders.isEmpty {
            Task { await acceptFolders(folders, skipping: videos) }
        }
        return true
    }

    @MainActor
    func acceptFolders(_ folders: [URL], skipping known: [URL] = []) async {
        // The access belongs to the folder, not to the files inside it. Keep it for
        // this session because queued videos are read again when they are encoded.
        for folder in folders { _ = folder.startAccessingSecurityScopedResource() }
        let found = await Task.detached(priority: .userInitiated) { Self.videos(in: folders) }.value
        let existing = Set(known.map(\.standardizedFileURL))
        let videos = found.filter { !existing.contains($0.standardizedFileURL) }
        guard !videos.isEmpty else {
            if known.isEmpty { importMessage = "No videos were found in this folder." }
            return
        }
        guard !isEncoding else {
            importMessage = "Encoding started before the folder was scanned. Add it again when encoding ends."
            return
        }
        stageFiles(videos)
    }

    @MainActor
    private func stageFiles(_ videos: [URL]) {
        for video in videos { ActivityLog.app.write("Added \(video.path)") }
        stageInputs(videos.map { (VideoDraft.placeholder(for: $0.lastPathComponent), $0) })
    }

    private static func isVideo(_ url: URL) -> Bool {
        url.isFileURL && videoTypes.contains(url.pathExtension.lowercased())
    }

    private static func isFolder(_ url: URL) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    /// Releases often include a short clip named "sample". A large file is a real film with that title.
    private static func isSample(_ path: ArraySlice<String>, size: Int) -> Bool {
        size < 300_000_000 && path.contains {
            $0.range(of: #"(?i)(?<![a-z])samples?(?![a-z])"#, options: .regularExpression) != nil
        }
    }

    /// Every video below the folders, in the name order of Files. Hidden files, packages, links and samples are skipped.
    static func videos(in folders: [URL]) -> [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for folder in folders {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var videos: [URL] = []
            let depth = folder.standardizedFileURL.pathComponents.count
            while let url = files?.nextObject() as? URL {
                guard isVideo(url), let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      !isSample(url.standardizedFileURL.pathComponents.dropFirst(depth), size: values.fileSize ?? 0),
                      seen.insert(url.standardizedFileURL).inserted else { continue }
                videos.append(url)
            }
            result += videos.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return result
    }

    @MainActor
    func stage(_ drafts: [VideoDraft]) {
        stageInputs(drafts.map { ($0, nil) })
    }

    @MainActor
    private func stageInputs(_ inputs: [(draft: VideoDraft, url: URL?)]) {
        let ids = insert(inputs.map { $0.draft }, loading: true)
        guard !ids.isEmpty else { return }
        // Limit concurrent lookups within a drop without blocking the first selection.
        var lanes = [Task<Void, Never>?](repeating: nil, count: 3)
        for (offset, item) in items.suffix(ids.count).enumerated() {
            let url = inputs[offset].url
            item.sourceURL = url
            if url != nil {
                item.output = settings.defaultOutput
                item.fastStart = settings.values.optimize
            }
            let rules = settings
            item.metadataUpdated = { RuleEngine.run(.metadata, on: $0, settings: rules) }
            let lane = offset % lanes.count
            let prior = lanes[lane]
            let task = Task<Void, Never> { @MainActor [weak self, weak item] in
                await prior?.value
                guard let self, let item, !Task.isCancelled else { return }
                defer {
                    item.lookupTask = nil
                    item.identifying = false
                    if item.loading { self.finishLoading([item.id]) }
                }
                guard let url else {
                    try? await Task.sleep(for: .milliseconds(850))
                    return
                }
                await CloudFile.download(url)
                let file = await FileInspection.read(url)
                guard !Task.isCancelled else { return }
                if !self.connection.loaded { await self.connection.restore() }
                guard !Task.isCancelled else { return }
                let catalog = self.connection.catalog
                let automatic = !catalog.isDemo && catalog.preferences.automatic
                item.install(file)
                RuleEngine.load(item, settings: rules)
                item.identifying = automatic
                self.finishLoading([item.id])
                guard automatic else {
                    item.lookupMessage = self.connection.errorMessage
                    return
                }
                // Chapters and tracks are editable while the catalog is responding.
                // A manual metadata edit, queue removal or provider change takes priority.
                let baseline = item.metadata
                var draft = item.original
                draft.metadata = baseline
                draft.search = item.searchHint
                guard let result = await Self.lookup(draft, using: catalog), !Task.isCancelled,
                      self.connection.catalog.revision == catalog.revision,
                      item.metadata == baseline else { return }
                switch result {
                case .success(var info):
                    info.keepFileFields(from: baseline)
                    // A title-only match should not erase people already embedded in this file.
                    for (role, names) in baseline.people where info.people[role]?.isEmpty != false {
                        info.people[role] = names
                    }
                    info.preferArtwork(wide: item.prefersWideArtwork)
                    item.metadata = info
                    item.metadataUpdated?(item)
                case .failure(let error):
                    item.lookupMessage = error.localizedDescription
                }
            }
            item.lookupTask = task
            lanes[lane] = task
        }
    }

    // A provider failure belongs to this item. Waiting for the lane must never throw.
    private static func lookup(_ draft: VideoDraft, using catalog: Catalog?) async -> Result<Metadata, Error>? {
        guard let catalog else { return nil }
        do {
            return .success(try await catalog.identify(draft))
        } catch {
            return .failure(error)
        }
    }
}

extension Workspace {
    static let importTypes: [UTType] = [.movie, .video] + videoTypes.sorted().compactMap { UTType(filenameExtension: $0) }

    /// Files dragged from another app. Files offers the original in place. Other apps may only give a temporary copy.
    func accept(_ providers: [NSItemProvider]) -> Bool {
        guard !isEncoding else { return false }
        let inputs = providers.compactMap { provider in
            provider.registeredTypeIdentifiers.first { id in
                guard let type = UTType(id) else { return false }
                return type.conforms(to: .folder) || type.conforms(to: .audiovisualContent)
                    || type.preferredFilenameExtension.map { Self.videoTypes.contains($0) } == true
            }.map { (provider, $0) }
        }
        guard !inputs.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for (provider, type) in inputs {
                if let url = await Self.original(of: provider, type: type) { urls.append(url) }
            }
            if !accept(urls) { importMessage = "These items could not be opened. Use the add button instead." }
        }
        return true
    }

    static let dropFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Dropped", isDirectory: true)

    private static func original(of provider: NSItemProvider, type: String) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, inPlace, _ in
                guard let url else { return continuation.resume(returning: nil) }
                if inPlace {
                    // Queued videos are read again when they are encoded.
                    _ = url.startAccessingSecurityScopedResource()
                    return continuation.resume(returning: url)
                }
                // The copy disappears when this block returns. Moving it is immediate.
                let folder = dropFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                let target = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: url, to: target)
                    continuation.resume(returning: target)
                } catch { continuation.resume(returning: nil) }
            }
        }
    }
}
