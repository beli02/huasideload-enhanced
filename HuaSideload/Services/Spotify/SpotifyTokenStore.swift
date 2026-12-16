import Foundation
import Security

// Secure storage boundary. Production uses Keychain only; tests inject an in-memory backend.
protocol SpotifyTokenBackend {
    func load() -> Data?
    func save(_ data: Data) -> Bool
    func delete()
}

// Dedicated Keychain service for Spotify tokens. Never uses UserDefaults or the existing
// CredentialStore (which has a UserDefaults fallback). Readable after first unlock so a
// locked-phone BLE wake-up can use/refresh tokens, device-only so they never sync/back up.
final class KeychainSpotifyTokenBackend: SpotifyTokenBackend {
    static let defaultService = "HuaSideloadSpotify"
    static let defaultAccount = "tokens"

    private let service: String
    private let account: String

    init(service: String = KeychainSpotifyTokenBackend.defaultService,
         account: String = KeychainSpotifyTokenBackend.defaultAccount) {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func load() -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    func save(_ data: Data) -> Bool {
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

final class SpotifyTokenStore {
    private let backend: SpotifyTokenBackend

    init(backend: SpotifyTokenBackend = KeychainSpotifyTokenBackend()) {
        self.backend = backend
    }

    func load() -> SpotifyTokens? {
        guard let data = backend.load() else { return nil }
        guard let tokens = try? JSONDecoder().decode(SpotifyTokens.self, from: data) else { return nil }
        guard !tokens.accessToken.isEmpty, !tokens.refreshToken.isEmpty else { return nil }
        return tokens
    }

    @discardableResult
    func save(_ tokens: SpotifyTokens) -> Bool {
        guard !tokens.accessToken.isEmpty, !tokens.refreshToken.isEmpty,
              let data = try? JSONEncoder().encode(tokens) else { return false }
        return backend.save(data)
    }

    func clear() {
        backend.delete()
    }
}
