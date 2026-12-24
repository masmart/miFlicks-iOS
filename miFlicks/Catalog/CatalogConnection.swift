import Foundation
import Observation
import Security

private enum CredentialStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.miflicks.desktop.metadata",
         kSecAttrAccount as String: "catalog"]
    }

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain access failed (\(status)). Check access and try again." }
    }

    static func read() throws -> CatalogCredentials {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return CatalogCredentials() }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(CatalogCredentials.self, from: data)
    }

    static func save(_ keys: CatalogCredentials) throws {
        if keys.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let data = try JSONEncoder().encode(keys)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "miFlicks metadata services"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}

@Observable
final class CatalogConnection {
    private static let preferencesKey = "catalogPreferences"
    private(set) var catalog = Catalog()
    private(set) var credentials = CatalogCredentials()
    private(set) var errorMessage: String?
    private(set) var loaded = false
    @ObservationIgnored private var restoring: Task<CatalogCredentials, Error>?

    init(catalog: Catalog? = nil) {
        if let catalog {
            self.catalog = catalog
            loaded = true
        }
    }

    @MainActor
    func restore() async {
        guard !loaded else { return }
        let task = restoring ?? Task.detached { try CredentialStore.read() }
        restoring = task
        defer { restoring = nil }
        do {
            let keys = try await task.value
            guard !loaded else { return }
            var preferences = CatalogPreferences(automatic: true, useApple: true)
            if let data = UserDefaults.standard.data(forKey: Self.preferencesKey),
               let saved = try? JSONDecoder().decode(CatalogPreferences.self, from: data) {
                preferences = saved
            }
            credentials = keys
            catalog = Catalog(credentials: keys, preferences: preferences)
            errorMessage = nil
            loaded = true
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor
    func save(keys: CatalogCredentials, preferences: CatalogPreferences) async throws {
        let data = try JSONEncoder().encode(preferences)
        if credentials != keys { try await Task.detached { try CredentialStore.save(keys) }.value }
        UserDefaults.standard.set(data, forKey: Self.preferencesKey)
        credentials = keys
        catalog = Catalog(credentials: keys, preferences: preferences)
        errorMessage = nil
        loaded = true
    }
}
