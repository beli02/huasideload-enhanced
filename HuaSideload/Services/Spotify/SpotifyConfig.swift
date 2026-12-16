import Foundation

// Public configuration for Spotify Web API access. No client secret is used:
// mobile apps use Authorization Code + PKCE and the Client ID is public.
struct SpotifyConfig: Equatable {
    static let callbackScheme = "huasideload-spotify"
    static let redirectURI = "huasideload-spotify://callback"
    static let accountsBaseURL = URL(string: "https://accounts.spotify.com")!
    static let apiBaseURL = URL(string: "https://api.spotify.com/v1")!

    // Scopes verified against the Spotify Web API scope reference (2026-12-16):
    // playback read/control, current track, private/collaborative playlists, library read/modify.
    static let defaultScopes: [String] = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-read-currently-playing",
        "playlist-read-private",
        "playlist-read-collaborative",
        "user-library-read",
        "user-library-modify"
    ]

    var clientID: String
    var redirectURI: String
    var scopes: [String]
    var accountsBaseURL: URL
    var apiBaseURL: URL

    init(clientID: String,
         redirectURI: String = SpotifyConfig.redirectURI,
         scopes: [String] = SpotifyConfig.defaultScopes,
         accountsBaseURL: URL = SpotifyConfig.accountsBaseURL,
         apiBaseURL: URL = SpotifyConfig.apiBaseURL) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.accountsBaseURL = accountsBaseURL
        self.apiBaseURL = apiBaseURL
    }

    var normalizedClientID: String {
        clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isConfigured: Bool {
        let id = normalizedClientID
        guard !id.isEmpty else { return false }
        if id.contains("$(") || id.uppercased() == "YOUR_SPOTIFY_CLIENT_ID" { return false }
        // Spotify Client IDs are short hexadecimal strings; reject whitespace/placeholders early.
        return id.allSatisfy { $0.isHexDigit }
    }

    var scopeString: String {
        scopes.joined(separator: " ")
    }

    // The Client ID is configured in Config/local.env (SPOTIFY_CLIENT_ID) and injected into
    // Info.plist by generate.sh. Nothing here is secret.
    static func fromBundle(_ bundle: Bundle = .main) -> SpotifyConfig {
        let raw = (bundle.object(forInfoDictionaryKey: "SpotifyClientID") as? String) ?? ""
        return SpotifyConfig(clientID: raw)
    }

    static func authorizeURL(config: SpotifyConfig, state: String, codeChallenge: String) -> URL? {
        guard config.isConfigured else { return nil }
        var components = URLComponents(url: config.accountsBaseURL.appendingPathComponent("authorize"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: config.normalizedClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: config.scopeString),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge)
        ]
        return components?.url
    }

    // Only whitelisted Spotify URIs may be sent to the player/library endpoints.
    // Pattern from the plan: spotify:(track|playlist|album|artist|episode|show):[A-Za-z0-9]+
    static func isValidSpotifyURI(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "spotify" else { return false }
        let kind = String(parts[1])
        guard ["track", "playlist", "album", "artist", "episode", "show"].contains(kind) else { return false }
        let id = String(parts[2])
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func uriKind(_ value: String) -> String? {
        guard isValidSpotifyURI(value) else { return nil }
        return String(value.split(separator: ":")[1])
    }

    static func isValidPlaylistID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // Spotify device IDs are opaque printable tokens; keep them bounded and reject whitespace/
    // control characters. They are always percent-encoded as a query value by URLComponents.
    static func isValidDeviceID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 200 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x21 && scalar.value <= 0x7E
        }
    }
}
