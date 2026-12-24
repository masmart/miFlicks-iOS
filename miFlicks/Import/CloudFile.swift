import Foundation

enum CloudFile {
    /// Downloads a file that exists only in iCloud Drive or another file provider. A local file returns at once.
    static func download(_ url: URL) async {
        await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil) { _ in }
        }.value
    }
}
