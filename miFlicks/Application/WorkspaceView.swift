import SwiftUI

struct WorkspaceView: View {
    private enum Source { case files, folder }

    @Bindable var workspace: Workspace
    @State private var importing = false
    @State private var source = Source.files
    @State private var confirmClear = false
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.colorScheme) private var appearance

    @State private var space: CGFloat = 1000

    /// An iPhone, an upright iPad mini or a narrow window shows the details on a second screen instead of beside
    /// the queue. Below this width the system would cover the queue with them.
    private var compact: Bool { width == .compact || space < 780 }

    var body: some View {
        NavigationStack {
            QueueView(workspace: workspace, compact: compact, add: { add(.files) })
                .navigationTitle("miFlicks")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .navigationDestination(isPresented: Binding(
                    get: { compact && workspace.detailVisible }, set: { workspace.detailVisible = $0 }
                )) {
                    InspectorPanel(workspace: workspace)
                        .navigationTitle(workspace.selected?.queueTitle ?? "")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarColorScheme(appearance, for: .navigationBar)
                        .environment(\.colorScheme, appearance)
                }
        }
        // The queue is dark in both appearances, so its buttons and title must be light.
        .environment(\.colorScheme, .dark)
        .inspector(isPresented: Binding(
            get: { !compact && workspace.inspectorVisible }, set: { if !compact { workspace.inspectorVisible = $0 } }
        )) {
            InspectorPanel(workspace: workspace)
                .inspectorColumnWidth(min: 340, ideal: Layout.inspector, max: 460)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: source == .files ? Workspace.importTypes : [.folder],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                if !urls.isEmpty && !workspace.accept(urls) { workspace.importMessage = "These files are not supported videos." }
            case .failure(let error): workspace.importMessage = error.localizedDescription
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { space = $0 }
        .sheet(isPresented: $workspace.settingsVisible) { SettingsView(workspace: workspace) }
        .alert("Add Videos", isPresented: shown(\.importMessage)) {
            Button("OK") {}
        } message: { Text(workspace.importMessage ?? "") }
        .alert("M4V Export", isPresented: shown(\.encodingMessage)) {
            Button("OK") {}
        } message: { Text(workspace.encodingMessage ?? "") }
    }

    private func shown(_ message: ReferenceWritableKeyPath<Workspace, String?>) -> Binding<Bool> {
        Binding(get: { workspace[keyPath: message] != nil }, set: { if !$0 { workspace[keyPath: message] = nil } })
    }

    private func add(_ kind: Source) {
        source = kind
        importing = true
    }

    /// Draws its own background. Some system versions replace the tint of a toolbar button with white,
    /// which made the white title invisible.
    private var startButton: some View {
        Button { workspace.toggleEncoding() } label: {
            Text(workspace.isEncoding ? "Stop" : "Start").fontWeight(.semibold)
                .foregroundStyle(.white.opacity(workspace.canToggle ? 1 : 0.5))
                .padding(.horizontal, 16).frame(height: 40)
                .background(workspace.canToggle ? (workspace.isEncoding ? Color.red : Color.blue) : Color(white: 0.34), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!workspace.canToggle)
        .accessibilityIdentifier("start")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Menu {
                Button("Add Videos…", systemImage: "film") { add(.files) }.keyboardShortcut("o")
                Button("Add Folder…", systemImage: "folder") { add(.folder) }
            } label: { Label("Add", systemImage: "plus") }
                .disabled(workspace.isEncoding)
            Menu {
                Button("Remove from Queue", systemImage: "minus.circle") { workspace.removeSelection() }
                    .disabled(!workspace.canRemove)
                Button("Clear Queue", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(workspace.items.isEmpty || workspace.isEncoding)
                Divider()
                Button("Settings…", systemImage: "gearshape") { workspace.settingsVisible = true }
                    .keyboardShortcut(",")
            } label: { Label("More", systemImage: "ellipsis.circle") }
                .confirmationDialog("Remove all videos from the queue?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear Queue", role: .destructive) { workspace.clear() }
                } message: { Text("The video files stay in place.") }
        }
        if #available(iOS 26, *) {
            ToolbarItem(placement: .topBarTrailing) { startButton }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarTrailing) { startButton }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if !compact {
                Button { workspace.inspectorVisible.toggle() } label: {
                    Label(workspace.inspectorVisible ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.right")
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }
}

private struct InspectorPanel: View {
    @Bindable var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $workspace.inspector) {
                ForEach(InspectorTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 16).padding(.vertical, 10)
            if let item = workspace.selected {
                InspectorContent(item: item, tab: workspace.inspector)
                    .id(item.id)
                    .disabled(workspace.isEncoding)
            } else {
                Text("No video selected").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}
