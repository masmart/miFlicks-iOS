import Foundation
import Observation

/// A user preset. Built-in presets stay in VideoPreset and can't be edited.
struct CustomPreset: Codable, Hashable, Identifiable {
    enum Codec: String, Codable, CaseIterable {
        case automatic = "H.264 or HEVC", h264 = "H.264", hevc = "HEVC"
    }

    static let heights = [2160, 1080, 720, 480]
    static let bitrates = [96, 128, 160, 192, 256, 320]

    var id = UUID()
    var name = "New Preset"
    var details = ""
    var heightLimit: Int?
    var codec = Codec.automatic
    /// 0 is the smallest file and 1 the best picture. 0.5 matches the standard presets.
    var quality = 0.5
    var passthrough = true
    var audioBitrate = 160
    var surround = true

    func rateFactor(hevc: Bool) -> Int {
        let value = min(1, max(0, quality))
        return Int(((hevc ? 32.0 : 28.0) - 16 * value).rounded())
    }

    static func resolution(_ limit: Int?) -> String {
        guard let limit else { return "Original" }
        return "Up to \(limit == 480 ? 854 : limit * 16 / 9) x \(limit)"
    }
}

/// Either kind of preset, with an identifier that can be saved in settings and rules.
enum PresetChoice: Hashable, Identifiable {
    case builtIn(VideoPreset)
    case custom(CustomPreset)

    var id: String {
        switch self {
        case .builtIn(let preset): return preset.rawValue
        case .custom(let preset): return "custom:" + preset.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .builtIn(let preset): return preset.rawValue
        case .custom(let preset): return preset.name.nonempty ?? "Untitled Preset"
        }
    }

    var symbol: String {
        switch self {
        case .builtIn(let preset): return preset.symbol
        case .custom: return "slider.horizontal.3"
        }
    }
}

/// A folder picked by the user. The bookmark opens it again after a relaunch.
struct FolderBookmark: Codable, Hashable {
    let data: Data
    let path: String

    init(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        path = url.path
    }

    func resolve() -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: .withoutUI,
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    var name: String { (path as NSString).lastPathComponent }
}

@Observable
final class AppSettings {
    struct Values: Codable, Equatable {
        var preset = VideoPreset.apple.rawValue
        var optimize = false
        var folder: FolderBookmark?
        var presets: [CustomPreset] = []
        var rules = Rule.builtIn
    }

    private static let key = "appSettings"

    var values: Values {
        didSet {
            guard values != oldValue, let defaults, let data = try? JSONEncoder().encode(values) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults?

    /// Without a store, settings last as long as this object. Tests and previews use that.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        values = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Values.self, from: $0) } ?? Values()
    }

    var customChoices: [PresetChoice] { values.presets.map(PresetChoice.custom) }

    func choice(_ id: String) -> PresetChoice? {
        if let preset = VideoPreset(rawValue: id) { return .builtIn(preset) }
        return customChoices.first { $0.id == id }
    }

    var defaultOutput: OutputOptions {
        var output = OutputOptions()
        output.choice = choice(values.preset) ?? .builtIn(.apple)
        output.folder = values.folder
        return output
    }

    func removePreset(_ id: UUID) {
        guard let preset = values.presets.first(where: { $0.id == id }) else { return }
        if values.preset == PresetChoice.custom(preset).id { values.preset = VideoPreset.apple.rawValue }
        values.presets.removeAll { $0.id == id }
    }
}

extension AppSettings.Values {
    // Settings saved by another version keep every field that is still readable.
    init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let found = try? saved.decode(T.self, forKey: key) { value = found }
        }
        read(.preset, &preset)
        read(.optimize, &optimize)
        folder = try? saved.decode(FolderBookmark.self, forKey: .folder)
        read(.presets, &presets)
        read(.rules, &rules)
    }
}
