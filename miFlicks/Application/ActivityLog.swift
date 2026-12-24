import Foundation

/// Plain text history kept on this device. It lists files, results and errors, never credentials.
final class ActivityLog: @unchecked Sendable {
    static let app = ActivityLog()

    private static let limit = 1_000_000
    private let queue = DispatchQueue(label: "app.miflicks.log")
    private let file: URL?

    private init() {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        file = testing ? nil : URL.applicationSupportDirectory.appendingPathComponent("miFlicks Logs/miFlicks.log")
    }

    func write(_ message: String) {
        guard let file else { return }
        let line = Date().formatted(.iso8601) + "  " + message.replacingOccurrences(of: "\n", with: " ") + "\n"
        queue.async {
            let manager = FileManager.default
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = (try? Data(contentsOf: file)) ?? Data()
            if data.count > Self.limit { data = data.suffix(Self.limit / 2) }
            try? (data + Data(line.utf8)).write(to: file, options: .atomic)
        }
    }

    var report: String {
        let data = queue.sync { file.flatMap { try? Data(contentsOf: $0) } } ?? Data()
        let body = data.isEmpty ? "No activity recorded.\n" : String(decoding: data, as: UTF8.self)
        return "\(AppleMovieTags.encoder), \(ProcessInfo.processInfo.operatingSystemVersionString)\n\n" + body
    }
}
