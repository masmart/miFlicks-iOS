import Foundation

enum ExportState: Equatable {
    case pending, encoding, cancelled
    case failed(String)
    case completed(ExportResult)

    var saved: Bool {
        if case .completed = self { return true }
        return false
    }
}

extension OutputOptions {
    /// Shown in Files as On My iPhone or On My iPad › miFlicks.
    static var library: URL { URL.documentsDirectory }

    /// Never fall back to another folder silently. The user expects the video in the one they chose.
    func destination(in library: URL) throws -> URL {
        guard let folder else { return library }
        guard let url = folder.resolve() else {
            throw ExportFailure("The destination “\(folder.name)” is not available. Connect its drive or choose another folder.")
        }
        return url
    }
}

extension Workspace {
    typealias Encode = (EncodingPlan, URL, @escaping @Sendable (Double) -> Void) async throws -> ExportResult

    @MainActor
    func toggleEncoding() {
        if isEncoding {
            stopEncoding()
            return
        }
        beginEncoding()
    }

    @MainActor
    func beginEncoding() {
        guard canStart else { return }
        let presence = AppPresence.shared
        startEncoding(in: OutputOptions.library) { job, folder, progress in
            while true {
                let departures = presence.departures
                do {
                    return try await M4VEncoder.encode(job, in: folder, progress: progress)
                } catch {
                    // The system can take the encoder away from an app in the background. Repeat that video later.
                    guard !Task.isCancelled, !(error is CancellationError), presence.departures != departures else { throw error }
                    ActivityLog.app.write("Interrupted \(job.source.lastPathComponent). \(error.localizedDescription)")
                    try await presence.waitUntilActive()
                }
            }
        }
        guard isEncoding else { return }
        presence.keepAwake(true)
        BackgroundActivity.shared.start { [weak self] in self?.stopEncoding() }
        Task { @MainActor [weak self] in
            await self?.encodingTask?.value
            presence.keepAwake(false)
            BackgroundActivity.shared.finish(success: self?.pendingItems.isEmpty ?? true)
        }
    }

    @MainActor
    func startEncoding(in library: URL, encode: @escaping Encode) {
        guard canStart else { return }
        let items = pendingItems
        guard let first = items.first else { return }
        encodingMessage = nil
        batchCount = items.count
        position = 1
        currentID = first.id
        encodingTask = Task<Void, Never> { @MainActor in
            defer {
                self.currentID = nil
                self.progress = nil
                self.stopping = false
                self.encodingTask = nil
            }
            var issues: [String] = []
            for (index, item) in items.enumerated() {
                if Task.isCancelled { break }
                guard let job = EncodingPlan(item) else { continue }
                self.position = index + 1
                self.currentID = item.id
                self.progress = job.durationMS == nil ? nil : 0
                item.exportState = .encoding
                let id = item.id
                do {
                    let folder = try item.output.destination(in: library)
                    var result = try await encode(job, folder) { [weak self] value in
                        Task { @MainActor [weak self] in
                            guard let self, self.currentID == id, !self.stopping else { return }
                            self.progress = min(1, max(self.progress ?? 0, value))
                            BackgroundActivity.shared.update(self)
                        }
                    }
                    result = RuleEngine.finish(result, item: item, folder: folder, settings: self.settings)
                    ActivityLog.app.write("Saved \(result.url.path) " + result.warnings.joined(separator: " "))
                    // If an outstanding inspector action changed the draft, keep it unsaved.
                    if item.exportState == .encoding { item.exportState = .completed(result) }
                    if !result.warnings.isEmpty {
                        issues.append(result.url.lastPathComponent + "\n" + result.warnings.joined(separator: "\n"))
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        item.exportState = .cancelled
                        break
                    }
                    item.exportState = .failed(error.localizedDescription)
                    ActivityLog.app.write("Failed \(job.source.path). \(error.localizedDescription)")
                    issues.append(job.source.lastPathComponent + "\n" + error.localizedDescription)
                }
            }
            if !issues.isEmpty && !Task.isCancelled {
                let other = issues.count > 3 ? "\n\nCheck the queue for \(issues.count - 3) more." : ""
                self.encodingMessage = issues.prefix(3).joined(separator: "\n\n") + other
            }
        }
    }

    @MainActor
    func stopEncoding() {
        guard isEncoding, !stopping else { return }
        stopping = true
        encodingTask?.cancel()
    }
}
