import Foundation

// Ephemeral URLSession transport. Every request timeout is set from the caller's remaining
// deadline; task cancellation cancels the URLSession task. No tokens or payloads are logged.
final class SpotifyURLSessionTransport: SpotifyHTTPTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = [:]
        session = URLSession(configuration: configuration)
    }

    func send(method: String,
              url: URL,
              headers: [String: String],
              body: Data?,
              timeoutMillis: Int64) async throws -> SpotifyHTTPResponse {
        guard timeoutMillis > 0 else { throw SpotifyAPIError.timeout }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.timeoutInterval = max(0.25, Double(timeoutMillis) / 1000.0)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw SpotifyAPIError.network }
            var responseHeaders: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let name = key as? String, let text = value as? String {
                    responseHeaders[name] = text
                }
            }
            return SpotifyHTTPResponse(status: http.statusCode, headers: responseHeaders, body: data)
        } catch let error as SpotifyAPIError {
            throw error
        } catch is CancellationError {
            throw SpotifyAPIError.canceled
        } catch let error as URLError {
            if error.code == .cancelled { throw SpotifyAPIError.canceled }
            if error.code == .timedOut { throw SpotifyAPIError.timeout }
            throw SpotifyAPIError.network
        } catch {
            if Task.isCancelled { throw SpotifyAPIError.canceled }
            throw SpotifyAPIError.network
        }
    }
}

final class SpotifyAPIClient {
    let config: SpotifyConfig
    let transport: SpotifyHTTPTransport

    init(config: SpotifyConfig, transport: SpotifyHTTPTransport = SpotifyURLSessionTransport()) {
        self.config = config
        self.transport = transport
    }

    // MARK: - OAuth token endpoint

    func exchangeCode(code: String,
                      codeVerifier: String,
                      redirectURI: String,
                      budget: SpotifyBudget) async throws -> SpotifyTokenResponse {
        guard config.isConfigured else { throw SpotifyAPIError.invalidClient }
        let body = Self.formBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", config.normalizedClientID),
            ("code_verifier", codeVerifier)
        ])
        return try await tokenRequest(body: body, budget: budget)
    }

    func refreshToken(refreshToken: String,
                      clientID: String,
                      budget: SpotifyBudget) async throws -> SpotifyTokenResponse {
        let body = Self.formBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID)
        ])
        return try await tokenRequest(body: body, budget: budget)
    }

    private func tokenRequest(body: Data, budget: SpotifyBudget) async throws -> SpotifyTokenResponse {
        try budget.requireWork()
        let url = config.accountsBaseURL.appendingPathComponent("api/token")
        let headers = [
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json"
        ]
        let response = try await sendTransport(method: "POST", url: url, headers: headers, body: body, budget: budget)
        guard response.status == 200 else {
            throw tokenError(response: response)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty,
              let expiresIn = intValue(json["expires_in"]) else {
            throw SpotifyAPIError.api(status: response.status, reason: "token")
        }
        let refresh = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SpotifyTokenResponse(accessToken: access,
                                    refreshToken: refresh,
                                    expiresIn: Int64(max(0, expiresIn)),
                                    scope: json["scope"] as? String)
    }

    private func tokenError(response: SpotifyHTTPResponse) -> SpotifyAPIError {
        let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        let code = (json?["error"] as? String) ?? ((json?["error"] as? [String: Any])?["reason"] as? String)
        if code == "invalid_grant" { return .invalidGrant }
        if code == "invalid_client" { return .invalidClient }
        if response.status == 401 || response.status == 403 { return .invalidClient }
        if response.status == 429 {
            let after = Self.parseRetryAfterMillis(response.header("Retry-After"))
            if (json?["error"] as? [String: Any])?["reason"] as? String == "QUOTA_EXCEEDED" {
                return .quota(retryAfterMillis: after)
            }
            return .rate(retryAfterMillis: after)
        }
        if (500...599).contains(response.status) { return .server(status: response.status) }
        return .api(status: response.status, reason: code)
    }

    // MARK: - Player reads

    func fetchPlayback(token: String, budget: SpotifyBudget) async throws -> [String: Any]? {
        let response = try await sendAPI(token: token, method: "GET", path: "me/player",
                                         query: [URLQueryItem(name: "additional_types", value: "episode")],
                                         jsonBody: nil, budget: budget)
        if response.status == 204 || response.body.isEmpty { return nil }
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
            throw SpotifyAPIError.api(status: response.status, reason: "json")
        }
        return json
    }

    func fetchDevices(token: String, budget: SpotifyBudget) async throws -> [[String: Any]] {
        let response = try await sendAPI(token: token, method: "GET", path: "me/player/devices",
                                         query: [], jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let devices = json["devices"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "devices")
        }
        return devices
    }

    func fetchLikedTracks(token: String, offset: Int, limit: Int, budget: SpotifyBudget) async throws -> (items: [[String: Any]], more: Bool) {
        let response = try await sendAPI(token: token, method: "GET", path: "me/tracks",
                                         query: [URLQueryItem(name: "limit", value: String(limit)),
                                                 URLQueryItem(name: "offset", value: String(offset))],
                                         jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "liked")
        }
        return (items, pageHasMore(json: json, offset: offset, returned: items.count))
    }

    func fetchSavedAlbums(token: String, offset: Int, limit: Int, budget: SpotifyBudget) async throws -> (items: [[String: Any]], more: Bool) {
        let response = try await sendAPI(token: token, method: "GET", path: "me/albums",
                                         query: [URLQueryItem(name: "limit", value: String(limit)),
                                                 URLQueryItem(name: "offset", value: String(offset))],
                                         jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "albums")
        }
        return (items, pageHasMore(json: json, offset: offset, returned: items.count))
    }

    func fetchAlbumTracks(token: String, albumID: String, offset: Int, limit: Int, budget: SpotifyBudget) async throws -> (items: [[String: Any]], more: Bool) {
        let response = try await sendAPI(token: token, method: "GET", path: "albums/\(albumID)/tracks",
                                         query: [URLQueryItem(name: "limit", value: String(limit)),
                                                 URLQueryItem(name: "offset", value: String(offset))],
                                         jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "album_tracks")
        }
        return (items, pageHasMore(json: json, offset: offset, returned: items.count))
    }

    func fetchPlaylists(token: String, offset: Int, limit: Int, budget: SpotifyBudget) async throws -> (items: [[String: Any]], more: Bool) {
        let response = try await sendAPI(token: token, method: "GET", path: "me/playlists",
                                         query: [URLQueryItem(name: "limit", value: String(limit)),
                                                 URLQueryItem(name: "offset", value: String(offset))],
                                         jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "playlists")
        }
        let more = pageHasMore(json: json, offset: offset, returned: items.count)
        return (items, more)
    }

    func fetchPlaylistItems(token: String, playlistID: String, offset: Int, limit: Int, budget: SpotifyBudget) async throws -> (items: [[String: Any]], more: Bool) {
        let path = "playlists/\(playlistID)/items"
        let response = try await sendAPI(token: token, method: "GET", path: path,
                                         query: [URLQueryItem(name: "limit", value: String(limit)),
                                                 URLQueryItem(name: "offset", value: String(offset))],
                                         jsonBody: nil, budget: budget)
        guard let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SpotifyAPIError.api(status: response.status, reason: "playlist_items")
        }
        let more = pageHasMore(json: json, offset: offset, returned: items.count)
        return (items, more)
    }

    private func pageHasMore(json: [String: Any], offset: Int, returned: Int) -> Bool {
        if let rawNext = json["next"] {
            if let next = rawNext as? String { return !next.isEmpty }
            return false
        }
        if let total = intValue(json["total"]), total > offset + returned { return true }
        return false
    }

    // MARK: - Library

    func libraryContains(token: String, uri: String, budget: SpotifyBudget) async throws -> Bool {
        let response = try await sendAPI(token: token, method: "GET", path: "me/library/contains",
                                         query: [URLQueryItem(name: "uris", value: uri)],
                                         jsonBody: nil, budget: budget)
        guard let values = (try? JSONSerialization.jsonObject(with: response.body)) as? [Any], let first = values.first else {
            throw SpotifyAPIError.api(status: response.status, reason: "library")
        }
        return SpotifyPlaybackMapper.boolValue(first)
    }

    func modifyLibrary(token: String, uri: String, saved: Bool, budget: SpotifyBudget) async throws {
        _ = try await sendAPI(token: token, method: saved ? "PUT" : "DELETE", path: "me/library",
                              query: [URLQueryItem(name: "uris", value: uri)],
                              jsonBody: nil, budget: budget)
    }

    // MARK: - Player commands

    private func playerQuery(_ items: [URLQueryItem], deviceID: String?) -> [URLQueryItem] {
        var query = items
        if let deviceID, !deviceID.isEmpty {
            query.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        return query
    }

    func play(token: String, body: [String: Any]?, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/play",
                              query: playerQuery([], deviceID: deviceID),
                              jsonBody: body, budget: budget)
    }

    // Spotify Connect "Transfer Playback": make the selected device active without starting
    // playback. Used once when a watch-selected song hits NO_ACTIVE_DEVICE while the iPhone is
    // still listed as controllable.
    func transferPlayback(token: String, deviceID: String, play: Bool, budget: SpotifyBudget) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player",
                              query: [],
                              jsonBody: ["device_ids": [deviceID], "play": play], budget: budget)
    }

    func pause(token: String, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/pause",
                              query: playerQuery([], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func next(token: String, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "POST", path: "me/player/next",
                              query: playerQuery([], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func previous(token: String, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "POST", path: "me/player/previous",
                              query: playerQuery([], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func seek(token: String, positionMs: Int, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/seek",
                              query: playerQuery([URLQueryItem(name: "position_ms", value: String(positionMs))], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func setVolume(token: String, percent: Int, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/volume",
                              query: playerQuery([URLQueryItem(name: "volume_percent", value: String(percent))], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func setShuffle(token: String, on: Bool, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/shuffle",
                              query: playerQuery([URLQueryItem(name: "state", value: on ? "true" : "false")], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    func setRepeat(token: String, mode: String, budget: SpotifyBudget, deviceID: String? = nil) async throws {
        _ = try await sendAPI(token: token, method: "PUT", path: "me/player/repeat",
                              query: playerQuery([URLQueryItem(name: "state", value: mode)], deviceID: deviceID),
                              jsonBody: nil, budget: budget)
    }

    // MARK: - Low-level HTTP

    private func sendAPI(token: String,
                         method: String,
                         path: String,
                         query: [URLQueryItem],
                         jsonBody: [String: Any]?,
                         budget: SpotifyBudget) async throws -> SpotifyHTTPResponse {
        try budget.requireWork()
        guard let url = apiURL(path: path, query: query) else { throw SpotifyAPIError.badArguments }
        var headers = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json"
        ]
        var body: Data?
        if let jsonBody {
            guard JSONSerialization.isValidJSONObject(jsonBody),
                  let data = try? JSONSerialization.data(withJSONObject: jsonBody) else {
                throw SpotifyAPIError.badArguments
            }
            headers["Content-Type"] = "application/json"
            body = data
        }
        let response = try await sendTransport(method: method, url: url, headers: headers, body: body, budget: budget)
        guard (200...299).contains(response.status) else {
            throw mapAPIError(response: response, path: path)
        }
        return response
    }

    private func sendTransport(method: String,
                               url: URL,
                               headers: [String: String],
                               body: Data?,
                               budget: SpotifyBudget) async throws -> SpotifyHTTPResponse {
        do {
            try budget.requireWork()
            let remaining = budget.remaining()
            let timeout = max(1, min(remaining, ProtocolCodec.hardMaxDeadlineMillis * 2))
            let response = try await transport.send(method: method, url: url, headers: headers, body: body, timeoutMillis: timeout)
            if Task.isCancelled { throw SpotifyAPIError.canceled }
            return response
        } catch let error as SpotifyAPIError {
            throw error
        } catch is CancellationError {
            throw SpotifyAPIError.canceled
        } catch let error as URLError {
            if error.code == .cancelled { throw SpotifyAPIError.canceled }
            if error.code == .timedOut { throw SpotifyAPIError.timeout }
            throw SpotifyAPIError.network
        } catch {
            if Task.isCancelled { throw SpotifyAPIError.canceled }
            throw SpotifyAPIError.network
        }
    }

    private func apiURL(path: String, query: [URLQueryItem]) -> URL? {
        let baseText = config.apiBaseURL.absoluteString
        let base = baseText.hasSuffix("/") ? String(baseText.dropLast()) : baseText
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard var components = URLComponents(string: base + "/" + clean) else { return nil }
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    private func mapAPIError(response: SpotifyHTTPResponse, path: String) -> SpotifyAPIError {
        let json = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        var reason: String?
        var message = ""
        if let errorObject = json?["error"] as? [String: Any] {
            reason = errorObject["reason"] as? String
            message = (errorObject["message"] as? String) ?? ""
        } else if let errorText = json?["error"] as? String {
            reason = errorText
            message = (json?["error_description"] as? String) ?? ""
        }
        switch response.status {
        case 401:
            return .unauthorized
        case 403:
            // Only the exact volume-endpoint 403 reason means the device disallows volume.
            // Any other 403 (other endpoint, different reason) stays a generic API error.
            if path == "me/player/volume" && (reason ?? "") == "VOLUME_CONTROL_DISALLOW" {
                return .noVolume
            }
            let upper = (reason ?? "").uppercased()
            if upper.contains("PREMIUM") || message.lowercased().contains("premium") {
                return .premium
            }
            return .api(status: 403, reason: reason)
        case 404:
            let upper = (reason ?? "").uppercased()
            if upper == "NO_ACTIVE_DEVICE" || message.lowercased().contains("no active device") || path.hasPrefix("me/player") {
                return .noDevice
            }
            return .api(status: 404, reason: reason)
        case 429:
            let retryAfter = Self.parseRetryAfterMillis(response.header("Retry-After"))
            if (reason ?? "").uppercased() == "QUOTA_EXCEEDED" {
                return .quota(retryAfterMillis: retryAfter)
            }
            return .rate(retryAfterMillis: retryAfter)
        case 500...599:
            return .server(status: response.status)
        default:
            return .api(status: response.status, reason: reason)
        }
    }

    static func parseRetryAfterMillis(_ raw: String?) -> Int64? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let seconds = Double(text), seconds >= 0 {
            return Int64((seconds * 1000.0).rounded())
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: text) {
            return max(0, Int64(date.timeIntervalSinceNow * 1000.0))
        }
        return nil
    }

    static func formBody(_ items: [(String, String)]) -> Data {
        var components = URLComponents()
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        let text = components.percentEncodedQuery ?? items.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        return Data(text.utf8)
    }

    private func intValue(_ raw: Any?) -> Int? {
        SpotifyPlaybackMapper.intValue(raw)
    }
}
