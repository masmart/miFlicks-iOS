import SwiftUI

@main
struct MiFlicksApp: App {
    @State private var workspace = Workspace.atLaunch()
    private let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            WorkspaceView(workspace: workspace)
                .environment(\.catalog, workspace.connection.catalog)
                .environment(\.settings, workspace.settings)
                .environment(\.showSettings, { workspace.settingsVisible = true })
                .onOpenURL { url in
                    if !workspace.accept([url]) { workspace.importMessage = "miFlicks can’t add this file right now." }
                }
                .task { if !testing { await workspace.connection.restore() } }
        }
        .commands {
            CommandMenu("Controls") {
                Button(workspace.isEncoding ? "Stop Encoding" : "Start Encoding") { workspace.toggleEncoding() }
                    .disabled(!workspace.canToggle).keyboardShortcut(.return)
                Divider()
                Button("Previous Video") { workspace.step(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Video") { workspace.step(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Remove from Queue") { workspace.removeSelection() }
                    .keyboardShortcut(.delete).disabled(!workspace.canRemove)
                Divider()
                ForEach(Array(InspectorTab.allCases.enumerated()), id: \.element) { index, tab in
                    Button(tab.title) { workspace.show(tab) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
            }
        }
    }
}

extension Workspace {
    static func atLaunch(arguments: [String] = CommandLine.arguments) -> Workspace {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !testing { clearTemporaryFiles(includingDrops: true) }
        let model = Workspace(settings: AppSettings(defaults: testing ? nil : .standard))
        if arguments.contains("--sample") { model.insert([.film]) }
        if let position = arguments.firstIndex(of: "--tab"), position + 1 < arguments.count,
           let tab = InspectorTab.allCases.first(where: { $0.rawValue.lowercased() == arguments[position + 1].lowercased() }) {
            model.show(tab)
        }
        return model
    }

    /// A video that was dropped as a copy stays until the next launch because the queue still needs it.
    static func clearTemporaryFiles(includingDrops: Bool = false) {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: manager.temporaryDirectory.path)) ?? [] where name.hasPrefix("miFlicks-") {
            try? manager.removeItem(at: manager.temporaryDirectory.appendingPathComponent(name))
        }
        if includingDrops { try? manager.removeItem(at: dropFolder) }
    }
}
