import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

extension CatalogCredentials {
    static func openProfile(_ data: Data, code: String) throws -> CatalogCredentials {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard data.count <= 8192, let key = Data(base64Encoded: trimmed), key.count == 16 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let box = try AES.GCM.SealedBox(combined: data)
        let clear = try AES.GCM.open(box, using: SymmetricKey(data: key))
        let credentials = try JSONDecoder().decode(CatalogCredentials.self, from: clear)
        guard !credentials.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return credentials
    }
}

private struct CatalogKey: EnvironmentKey {
    static let defaultValue = Catalog()
}

extension EnvironmentValues {
    var catalog: Catalog {
        get { self[CatalogKey.self] }
        set { self[CatalogKey.self] = newValue }
    }
}

/// Provider keys and lookup options, opened from Settings.
struct MetadataSettings: View {
    let connection: CatalogConnection
    @State private var keys = CatalogCredentials()
    @State private var preferences = CatalogPreferences()
    @State private var message: String?
    @State private var busy = false
    @State private var failed = false
    @State private var importing = false
    @State private var askingCode = false
    @State private var profile: URL?
    @State private var code = ""
    @Environment(\.dismiss) private var dismiss

    private var cleaned: CatalogCredentials {
        var value = keys
        value.tmdbToken = keys.tmdbToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.tmdbToken.lowercased().hasPrefix("bearer ") { value.tmdbToken.removeFirst(7) }
        value.tvdbKey = keys.tvdbKey.trimmingCharacters(in: .whitespacesAndNewlines)
        value.tvdbPIN = value.tvdbKey.isEmpty ? "" : keys.tvdbPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        return value
    }

    var body: some View {
        Group {
            if let error = connection.errorMessage {
                ContentUnavailableView {
                    Text("Keys Unavailable")
                } description: { Text(error) } actions: { Button("Try Again") { Task { await load() } } }
            } else if !connection.loaded {
                ProgressView()
            } else {
                Form {
                    Section {
                        SecureField("API Read Access Token", text: $keys.tmdbToken, prompt: Text("Bearer token"))
                        Link("Get a TMDB token", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                    } header: {
                        Text("TMDB · Movies and TV shows")
                    } footer: {
                        Text("One TMDB token covers movies, shows, episodes, credits and artwork.")
                    }
                    Section("TheTVDB · Optional TV provider") {
                        SecureField("v4 API key", text: $keys.tvdbKey)
                        SecureField("Subscriber PIN", text: $keys.tvdbPIN, prompt: Text("If required by your key"))
                            .disabled(keys.tvdbKey.isEmpty)
                        Link("TheTVDB API access", destination: URL(string: "https://thetvdb.com/api-information")!)
                    }
                    Section {
                        if cleaned.isEmpty {
                            Toggle("Search Apple TV titles without a key (US store)", isOn: $preferences.useApple)
                            Text(preferences.useApple ? "English titles and episode names. Connect TMDB for artwork and additional languages." : "Offline demo using local samples.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Identify videos when added", isOn: $preferences.automatic)
                            .disabled(cleaned.isEmpty && !preferences.useApple)
                    } header: {
                        Text("Search")
                    } footer: {
                        Text("Automatic lookup sends a cleaned title and episode information to the selected service. Your video and folder path stay on your \(UIDevice.kind). Credentials are stored in Keychain.")
                    }
                    Section {
                        Button("Import Keys…") { importing = true }
                        Button("Test Connection") { run(test: true) }.disabled(cleaned.isEmpty && !preferences.useApple)
                    } footer: {
                        if let message { Text(message).foregroundStyle(failed ? Color.red : Color.secondary) }
                    }
                    Section("Credits") {
                        HStack(spacing: 12) {
                            Link(destination: MetadataSource.tmdb.website) {
                                Image("TMDBLogo").resizable().scaledToFit().frame(width: 90)
                                    .accessibilityLabel("TMDB")
                            }
                            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                        Link("TV metadata provided by TheTVDB", destination: MetadataSource.tvdb.website)
                    }
                }
                .disabled(busy)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { run(test: false) }.disabled(busy) }
                }
            }
        }
        .navigationTitle("Metadata Services").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: keys) { _, _ in message = nil }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "miflickskeys") ?? .data, .data]) { result in
            guard case .success(let url) = result else { return }
            profile = url
            askingCode = true
        }
        .alert("Unlock Keys", isPresented: $askingCode) {
            SecureField("Unlock code", text: $code)
            Button("Unlock") { unlock() }
            Button("Cancel", role: .cancel) { code = "" }
        } message: { Text("Enter the unlock code of the keys file, then save.") }
    }

    @MainActor private func load() async {
        await connection.restore()
        keys = connection.credentials
        preferences = connection.catalog.preferences
        message = nil
    }

    @MainActor private func unlock() {
        defer { code = "" }
        guard let url = profile else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            keys = try CatalogCredentials.openProfile(try file.read(upToCount: 8193) ?? Data(), code: code)
            message = nil
        } catch {
            failed = true
            message = "Check the file and unlock code."
        }
    }

    private func run(test: Bool) {
        busy = true
        message = nil
        let value = cleaned
        var options = preferences
        if !connection.credentials.isEmpty && value.isEmpty { options.automatic = false }
        Task { @MainActor in
            defer { busy = false }
            do {
                if test {
                    try await Catalog(credentials: value, preferences: options).testConnections()
                    failed = false
                    message = "Connected"
                } else {
                    try await connection.save(keys: value, preferences: options)
                    dismiss()
                }
            } catch {
                failed = true
                message = error.localizedDescription
            }
        }
    }
}
