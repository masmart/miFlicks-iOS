import SwiftUI

struct SettingsView: View {
    private static let countries = ["AU", "AT", "BR", "CA", "DK", "FI", "FR", "DE", "GR", "HU", "IN", "IE", "IT", "JP",
                                    "MX", "NL", "NZ", "NO", "PL", "PT", "RU", "ZA", "KR", "ES", "SE", "TR", "GB", "US"]
        .map { (code: $0, name: Locale(identifier: "en").localizedString(forRegionCode: $0) ?? $0) }
        .sorted { $0.name < $1.name }

    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var choosingFolder = false
    @State private var cleared = false

    private var connection: CatalogConnection { workspace.connection }

    private func preference<T>(_ key: WritableKeyPath<CatalogPreferences, T>) -> Binding<T> {
        Binding(get: { connection.catalog.preferences[keyPath: key] }, set: { value in
            var updated = connection.catalog.preferences
            updated[keyPath: key] = value
            Task { @MainActor in
                do {
                    try await connection.save(keys: connection.credentials, preferences: updated)
                    message = nil
                } catch { message = error.localizedDescription }
            }
        })
    }

    var body: some View {
        @Bindable var settings = workspace.settings
        NavigationStack {
            Form {
                Section {
                    Picker("Preset", selection: $settings.values.preset) {
                        ForEach(VideoPreset.listed) { Label($0.rawValue, systemImage: $0.symbol).tag($0.rawValue) }
                        ForEach(settings.customChoices) { Label($0.title, systemImage: $0.symbol).tag($0.id) }
                    }
                    .pickerStyle(.navigationLink)
                    LabeledContent("Destination") {
                        Menu(settings.values.folder?.name ?? "miFlicks Folder") {
                            Button("miFlicks Folder") { settings.values.folder = nil }
                            Button("Choose…") { choosingFolder = true }
                        }
                    }
                    Toggle("Optimize for Streaming", isOn: $settings.values.optimize)
                } header: { Text("New Videos") } footer: {
                    Text("These settings apply to videos you add from now on. The miFlicks folder is in Files under On My \(UIDevice.kind).")
                }
                Section {
                    NavigationLink("Presets") { PresetSettings(settings: settings) }
                    NavigationLink("Rules") { RuleSettings(settings: settings) }
                }
                Section {
                    Picker("Metadata Language", selection: preference(\.language)) { LanguageOptions() }
                    Picker("Content Ratings", selection: preference(\.country)) {
                        ForEach(Self.countries, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    Picker("Database for TV Shows", selection: preference(\.preferTVDB)) {
                        Text("TheMovieDB").tag(false)
                        Text("TheTVDB").tag(true)
                    }
                    .disabled(connection.credentials.tvdbKey.isEmpty || connection.credentials.tmdbToken.isEmpty)
                    NavigationLink("Metadata Services") { MetadataSettings(connection: connection) }
                } header: { Text("Metadata") } footer: {
                    if let text = message ?? connection.errorMessage { Text(text).foregroundStyle(.red) }
                }
                .disabled(!connection.loaded)
                Section {
                    ShareLink("Export Logs…", item: ActivityLog.app.report, preview: SharePreview("miFlicks Log"))
                    Button(cleared ? "Cache Cleared" : "Clear Cache") {
                        URLCache.shared.removeAllCachedResponses()
                        Workspace.clearTemporaryFiles()
                        cleared = true
                    }
                    .disabled(workspace.isEncoding || cleared)
                } header: { Text("Advanced") } footer: {
                    Text(AppleMovieTags.encoder + ". Uses FFmpeg under the LGPL 2.1 and zimg under the WTFPL.")
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .folderPicker(isPresented: $choosingFolder) { workspace.settings.values.folder = $0 }
        .task { await connection.restore() }
    }
}

private struct PresetSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        List {
            Section {
                ForEach($settings.values.presets) { $preset in
                    NavigationLink(preset.name.nonempty ?? "Untitled Preset") {
                        PresetForm(preset: $preset).navigationTitle(preset.name)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { settings.removePreset(preset.id) }
                    }
                }
                Menu("Add Preset", systemImage: "plus") {
                    Text("Start from")
                    ForEach(VideoPreset.listed) { preset in Button(preset.rawValue) { add(preset.template) } }
                }
            } header: { Text("Custom") } footer: { Text("Swipe left on a preset to delete it.") }
            Section("Built-in") {
                ForEach(VideoPreset.listed) { preset in
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Label(preset.rawValue, systemImage: preset.symbol)
                        Text(preset.summary)
                    }
                }
            }
        }
        .navigationTitle("Presets").navigationBarTitleDisplayMode(.inline)
    }

    private func add(_ template: CustomPreset) {
        var copy = template
        copy.id = UUID()
        copy.name += " Copy"
        settings.values.presets.append(copy)
    }
}

private struct PresetForm: View {
    @Binding var preset: CustomPreset

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") { TextField("Name", text: $preset.name).multilineTextAlignment(.trailing) }
                LabeledContent("Description") { TextField("Description", text: $preset.details).multilineTextAlignment(.trailing) }
            }
            Section {
                Picker("Resolution", selection: $preset.heightLimit) {
                    Text(CustomPreset.resolution(nil)).tag(Int?.none)
                    ForEach(CustomPreset.heights, id: \.self) { Text(CustomPreset.resolution($0)).tag(Int?.some($0)) }
                }
                Picker("Codec", selection: $preset.codec) {
                    ForEach(CustomPreset.Codec.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("Quality") {
                    Slider(value: $preset.quality, in: 0...1) { Text("Quality") } minimumValueLabel: {
                        Text("Small").font(.caption)
                    } maximumValueLabel: { Text("Best").font(.caption) }
                }
                Toggle("Allow Passthrough", isOn: $preset.passthrough)
            } header: { Text("Video") } footer: { Text("Passthrough copies video that already fits this preset instead of converting it.") }
            Section {
                Picker("Bitrate", selection: $preset.audioBitrate) {
                    ForEach(CustomPreset.bitrates, id: \.self) { Text("\($0) kbps").tag($0) }
                }
                Toggle("Allow Surround Audio", isOn: $preset.surround)
            } header: { Text("Audio") } footer: { Text("When surround is off, those tracks are mixed down to stereo.") }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
