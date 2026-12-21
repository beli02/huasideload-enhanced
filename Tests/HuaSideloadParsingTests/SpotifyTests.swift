import XCTest
@testable import HuaSideloadParsing

// MARK: - Test doubles

final class InMemoryTokenBackend: SpotifyTokenBackend {
    var data: Data?
    var deleteCount = 0
    var failSave = false

    func load() -> Data? { data }
    func save(_ data: Data) -> Bool {
        if failSave { return false }
        self.data = data
        return true
    }
    func delete() {
        data = nil
        deleteCount += 1
    }
}

final class MutableClock {
    var now: Int64

    init(_ now: Int64 = 1_000_000) {
        self.now = now
    }

    var clock: PlatformClock {
        PlatformClock(now: { [self] in self.now }, sleep: { millis in
            guard millis > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(millis) * 1_000_000)
        })
    }

    func advance(_ millis: Int64) {
        now += millis
    }
}

final class WallBox {
    var now: Int64
    init(_ now: Int64) { self.now = now }
}

struct RecordedHTTPRequest {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?
    let timeoutMillis: Int64
}

@MainActor
final class RecordingServiceHost: CompanionServiceHost {
    private(set) var lines: [String] = []

    func log(_ kind: LogKind, _ text: @autoclosure () -> String) {
        lines.append(text())
    }
}

final class MockTransport: SpotifyHTTPTransport {
    var requests: [RecordedHTTPRequest] = []
    var handler: (RecordedHTTPRequest) async throws -> SpotifyHTTPResponse

    init(handler: @escaping (RecordedHTTPRequest) async throws -> SpotifyHTTPResponse) {
        self.handler = handler
    }

    func send(method: String, url: URL, headers: [String: String], body: Data?, timeoutMillis: Int64) async throws -> SpotifyHTTPResponse {
        let request = RecordedHTTPRequest(method: method, url: url, headers: headers, body: body, timeoutMillis: timeoutMillis)
        requests.append(request)
        return try await handler(request)
    }

    func requests(matchingPath suffix: String) -> [RecordedHTTPRequest] {
        requests.filter { $0.url.path.hasSuffix(suffix) }
    }
}

@MainActor
final class FakeWebAuth: SpotifyWebAuthenticating {
    final class Handle: SpotifyWebAuthHandle {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    var startedURLs: [URL] = []
    var completion: (@MainActor (URL?, Error?) -> Void)?
    var handle = Handle()

    func start(url: URL, callbackScheme: String, completion: @escaping @MainActor (URL?, Error?) -> Void) -> SpotifyWebAuthHandle? {
        startedURLs.append(url)
        self.completion = completion
        return handle
    }

    func callback(code: String, state: String) -> URL {
        URL(string: "huasideload-spotify://callback?code=\(code)&state=\(state)")!
    }

    func complete(url: URL?, error: Error? = nil) {
        completion?(url, error)
    }
}

struct TestAuthFixture {
    let auth: SpotifyAuthManager
    let store: SpotifyTokenStore
    let backend: InMemoryTokenBackend
    let transport: MockTransport
    let api: SpotifyAPIClient
    let web: FakeWebAuth
    let wall: WallBox
    let config: SpotifyConfig
}

let testClientID = "0123456789abcdef0123456789abcdef"
let testScopes = SpotifyConfig.defaultScopes

func makeJSONResponse(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> SpotifyHTTPResponse {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    return SpotifyHTTPResponse(status: status, headers: headers, body: data)
}

func emptyResponse(status: Int = 204, headers: [String: String] = [:]) -> SpotifyHTTPResponse {
    SpotifyHTTPResponse(status: status, headers: headers, body: Data())
}

func errorResponse(status: Int, reason: String? = nil, message: String = "error", headers: [String: String] = [:]) -> SpotifyHTTPResponse {
    var error: [String: Any] = ["status": status, "message": message]
    if let reason { error["reason"] = reason }
    return makeJSONResponse(["error": error], status: status, headers: headers)
}

func tokenResponse(access: String = "ACCESS", refresh: String? = "REFRESH", expiresIn: Int = 3600, scope: String? = testScopes.joined(separator: " ")) -> SpotifyHTTPResponse {
    var dict: [String: Any] = ["access_token": access, "token_type": "Bearer", "expires_in": expiresIn]
    if let refresh { dict["refresh_token"] = refresh }
    if let scope { dict["scope"] = scope }
    return makeJSONResponse(dict)
}

func formValues(_ body: Data?) -> [String: String] {
    guard let body, let text = String(data: body, encoding: .utf8), !text.isEmpty else { return [:] }
    guard let components = URLComponents(string: "?" + text) else { return [:] }
    var values: [String: String] = [:]
    for item in components.queryItems ?? [] {
        values[item.name] = item.value ?? ""
    }
    return values
}

func queryValues(_ url: URL) -> [String: String] {
    var values: [String: String] = [:]
    for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
        values[item.name] = item.value ?? ""
    }
    return values
}

func playbackJSON(isPlaying: Bool = true,
                  title: String = "Track One",
                  artist: String = "Artist A",
                  duration: Int = 213_000,
                  progress: Int = 42_000,
                  deviceName: String = "iPhone",
                  volume: Int = 55,
                  supportsVolume: Bool = true,
                  restricted: Bool = false,
                  disallows: [String: Bool] = [:],
                  trackID: String = "track123",
                  currentlyPlayingType: String = "track",
                  includeItem: Bool = true) -> [String: Any] {
    var dict: [String: Any] = [
        "is_playing": isPlaying,
        "progress_ms": progress,
        "currently_playing_type": currentlyPlayingType,
        "device": [
            "id": "dev1",
            "name": deviceName,
            "type": "Smartphone",
            "volume_percent": volume,
            "supports_volume": supportsVolume,
            "is_active": true,
            "is_restricted": restricted
        ]
    ]
    if includeItem {
        if currentlyPlayingType == "episode" {
            dict["item"] = [
                "name": title,
                "duration_ms": duration,
                "uri": "spotify:episode:\(trackID)",
                "type": "episode",
                "show": ["name": "Podcast Show", "publisher": "Publisher"]
            ]
        } else {
            dict["item"] = [
                "name": title,
                "duration_ms": duration,
                "uri": "spotify:track:\(trackID)",
                "type": "track",
                "artists": [["name": artist], ["name": "Artist B"]]
            ]
        }
    }
    if !disallows.isEmpty {
        dict["actions"] = ["disallows": disallows]
    }
    return dict
}

func makeTokens(access: String = "ACCESS", refresh: String = "REFRESH",
                expiresAt: Int64 = 1_900_000_000, authorizedAt: Int64 = 1_800_000_000) -> SpotifyTokens {
    SpotifyTokens(accessToken: access, refreshToken: refresh, expiresAt: expiresAt,
                  authorizedAt: authorizedAt, scope: testScopes.joined(separator: " "))
}

func seedBackend(_ backend: InMemoryTokenBackend, _ tokens: SpotifyTokens) {
    backend.data = try? JSONEncoder().encode(tokens)
}

@MainActor
func seedValidTokens(_ store: SpotifyTokenStore, access: String = "ACCESS", refresh: String = "REFRESH",
                     expiresAt: Int64 = 1_900_000_000, authorizedAt: Int64 = 1_800_000_000) {
    _ = store.save(makeTokens(access: access, refresh: refresh, expiresAt: expiresAt, authorizedAt: authorizedAt))
}

@MainActor
func waitUntil(_ timeoutMillis: Int = 1500, _ condition: @escaping @MainActor () -> Bool) async {
    let start = Date()
    while !condition() {
        if Date().timeIntervalSince(start) > Double(timeoutMillis) / 1000.0 { return }
        try? await Task.sleep(nanoseconds: 3_000_000)
    }
}

@MainActor
func makeAuthFixture(clientID: String = testClientID,
                     wallNow: Int64 = 1_800_000_000,
                     initialTokens: SpotifyTokens? = nil,
                     handler: @escaping (RecordedHTTPRequest) async throws -> SpotifyHTTPResponse) -> TestAuthFixture {
    let config = SpotifyConfig(clientID: clientID)
    let transport = MockTransport(handler: handler)
    let api = SpotifyAPIClient(config: config, transport: transport)
    let backend = InMemoryTokenBackend()
    if let initialTokens { seedBackend(backend, initialTokens) }
    let store = SpotifyTokenStore(backend: backend)
    let web = FakeWebAuth()
    let wall = WallBox(wallNow)
    let auth = SpotifyAuthManager(config: config, store: store, apiClient: api, webAuth: web,
                                  clock: .live, wallNow: { wall.now })
    return TestAuthFixture(auth: auth, store: store, backend: backend, transport: transport, api: api, web: web, wall: wall, config: config)
}

@MainActor
func makeServiceFixture(clock: MutableClock = MutableClock(),
                        wallNow: Int64 = 1_800_000_000,
                        initialTokens: SpotifyTokens? = nil,
                        handler: @escaping (RecordedHTTPRequest) async throws -> SpotifyHTTPResponse) -> (SpotifyService, SpotifyAuthManager, MockTransport, SpotifyTokenStore, InMemoryTokenBackend, WallBox, MutableClock) {
    let config = SpotifyConfig(clientID: testClientID)
    let transport = MockTransport(handler: handler)
    let api = SpotifyAPIClient(config: config, transport: transport)
    let backend = InMemoryTokenBackend()
    if let initialTokens { seedBackend(backend, initialTokens) }
    let store = SpotifyTokenStore(backend: backend)
    let web = FakeWebAuth()
    let wall = WallBox(wallNow)
    let auth = SpotifyAuthManager(config: config, store: store, apiClient: api, webAuth: web,
                                  clock: clock.clock, wallNow: { wall.now })
    let service = SpotifyService(config: config, auth: auth, api: api)
    return (service, auth, transport, store, backend, wall, clock)
}

func makeContext(clock: PlatformClock, deadlineMillis: Int64 = 5000, sid: String = "sessionone",
                  client: ServiceClient = .watchApp) -> ServiceContext {
    let now = clock.now()
    return ServiceContext(identity: VerifiedAppIdentity(package: "com.vesstra.watchplayer", certificateFingerprint: "FP"),
                          sessionID: sid,
                          deadline: ServiceDeadline(atMillis: now + deadlineMillis),
                          clock: clock,
                          package: "com.vesstra.watchplayer",
                          client: client)
}

func request(_ op: String, args: [String: Any] = [:], cid: String? = "cmd12345", id: Int = 1, sid: String = "sessionone") -> ServiceRequest {
    ServiceRequest(version: 1, id: id, sid: sid, cid: cid, op: op, args: args)
}

func snapshotData(_ payload: ServicePayload) -> [String: Any]? {
    payload.data
}

// MARK: - Config, PKCE, token store

@MainActor
final class SpotifyCoreTests: XCTestCase {
    func testConfigAuthorizeURLValidationAndURIs() {
        let config = SpotifyConfig(clientID: testClientID)
        XCTAssertTrue(config.isConfigured)
        XCTAssertEqual(config.redirectURI, "huasideload-spotify://callback")
        XCTAssertEqual(config.scopeString, "user-read-playback-state user-modify-playback-state user-read-currently-playing playlist-read-private playlist-read-collaborative user-library-read user-library-modify")
        XCTAssertFalse(SpotifyConfig(clientID: "").isConfigured)
        XCTAssertFalse(SpotifyConfig(clientID: "$(SPOTIFY_CLIENT_ID)").isConfigured)
        XCTAssertFalse(SpotifyConfig(clientID: "not-a-hex-id").isConfigured)

        let url = SpotifyConfig.authorizeURL(config: config, state: "STATE123", codeChallenge: "CHALLENGE")
        XCTAssertNotNil(url)
        let query = queryValues(url!)
        XCTAssertEqual(url!.host, "accounts.spotify.com")
        XCTAssertEqual(url!.path, "/authorize")
        XCTAssertEqual(query["client_id"], testClientID)
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["redirect_uri"], "huasideload-spotify://callback")
        XCTAssertEqual(query["state"], "STATE123")
        XCTAssertEqual(query["scope"], config.scopeString)
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["code_challenge"], "CHALLENGE")

        XCTAssertTrue(SpotifyConfig.isValidSpotifyURI("spotify:track:abc123"))
        XCTAssertTrue(SpotifyConfig.isValidSpotifyURI("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertFalse(SpotifyConfig.isValidSpotifyURI("http://evil.example/track"))
        XCTAssertFalse(SpotifyConfig.isValidSpotifyURI("spotify:track:abc/../../x"))
        XCTAssertFalse(SpotifyConfig.isValidSpotifyURI("spotify:unknown:abc"))
        XCTAssertEqual(SpotifyConfig.uriKind("spotify:playlist:abc"), "playlist")
        XCTAssertTrue(SpotifyConfig.isValidPlaylistID("37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertFalse(SpotifyConfig.isValidPlaylistID("abc/def"))
    }

    func testPKCEVerifierChallengeAndState() {
        let verifier = SpotifyAuthManager.makeCodeVerifier()
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertLessThanOrEqual(verifier.count, 128)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        XCTAssertEqual(verifier.unicodeScalars.filter { !allowed.contains($0) }.count, 0)
        XCTAssertNotEqual(verifier, SpotifyAuthManager.makeCodeVerifier())

        // RFC 7636 Appendix B vector.
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(SpotifyAuthManager.codeChallenge(for: rfcVerifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let challenge = SpotifyAuthManager.codeChallenge(for: verifier)
        XCTAssertFalse(challenge.contains("+"))
        XCTAssertFalse(challenge.contains("/"))
        XCTAssertFalse(challenge.contains("="))
        XCTAssertEqual(challenge.count, 43)

        let state1 = SpotifyAuthManager.makeRandomText(length: 16)
        let state2 = SpotifyAuthManager.makeRandomText(length: 16)
        XCTAssertEqual(state1.count, 16)
        XCTAssertNotEqual(state1, state2)
    }

    func testTokenStoreSaveLoadClearAndCorruptData() {
        let backend = InMemoryTokenBackend()
        let store = SpotifyTokenStore(backend: backend)
        XCTAssertNil(store.load())
        let tokens = SpotifyTokens(accessToken: "A", refreshToken: "R", expiresAt: 100, authorizedAt: 50, scope: "s")
        XCTAssertTrue(store.save(tokens))
        XCTAssertEqual(store.load(), tokens)
        store.clear()
        XCTAssertNil(store.load())
        XCTAssertEqual(backend.deleteCount, 1)

        backend.data = Data("not-json".utf8)
        XCTAssertNil(store.load())
        let empty = SpotifyTokens(accessToken: "", refreshToken: "R", expiresAt: 1, authorizedAt: 1, scope: "")
        XCTAssertFalse(store.save(empty))
        XCTAssertNil(store.load())
    }

    @MainActor
    func testSignInPKCEExchangeAndBadState() async {
        let fixture = makeAuthFixture { request in
            if request.url.path.hasSuffix("/api/token") {
                return tokenResponse(access: "ACCESS_NEW", refresh: "REFRESH_NEW", expiresIn: 3600, scope: "scope1")
            }
            return errorResponse(status: 500)
        }
        fixture.auth.signIn()
        XCTAssertEqual(fixture.auth.state, .authorizing)
        XCTAssertEqual(fixture.web.startedURLs.count, 1)
        let url = fixture.web.startedURLs[0]
        let query = queryValues(url)
        let verifierChallenge = SpotifyAuthManager.codeChallenge(for: "placeholder")
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["code_challenge"]?.count, 43)
        XCTAssertNotEqual(query["code_challenge"], verifierChallenge)
        let stateValue = query["state"]!
        fixture.web.complete(url: fixture.web.callback(code: "CODE123", state: stateValue))
        await waitUntil { fixture.auth.state != .authorizing }

        XCTAssertEqual(fixture.auth.state, .signedIn)
        XCTAssertNil(fixture.auth.lastError)
        let tokenCalls = fixture.transport.requests(matchingPath: "/api/token")
        XCTAssertEqual(tokenCalls.count, 1)
        let form = formValues(tokenCalls[0].body)
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], "CODE123")
        XCTAssertEqual(form["redirect_uri"], "huasideload-spotify://callback")
        XCTAssertEqual(form["client_id"], testClientID)
        let verifier = form["code_verifier"] ?? ""
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertEqual(SpotifyAuthManager.codeChallenge(for: verifier), query["code_challenge"])
        XCTAssertNil(form["client_secret"])
        XCTAssertNil(tokenCalls[0].headers["Authorization"])

        let stored = fixture.store.load()
        XCTAssertEqual(stored?.accessToken, "ACCESS_NEW")
        XCTAssertEqual(stored?.refreshToken, "REFRESH_NEW")
        XCTAssertEqual(stored?.expiresAt, fixture.wall.now + 3600 - 60)
        XCTAssertEqual(stored?.authorizedAt, fixture.wall.now)
        XCTAssertEqual(stored?.scope, "scope1")
        XCTAssertFalse(fixture.auth.reauthSoon)
        // No token/code leaked into error text.
        XCTAssertFalse((fixture.auth.lastError ?? "").contains("CODE123"))
        XCTAssertFalse((fixture.auth.lastError ?? "").contains("ACCESS_NEW"))

        // Bad state is rejected before token exchange.
        let fixture2 = makeAuthFixture { _ in tokenResponse() }
        fixture2.auth.signIn()
        let q2 = queryValues(fixture2.web.startedURLs[0])
        fixture2.web.complete(url: fixture2.web.callback(code: "CODE", state: "wrong"))
        await waitUntil { fixture2.auth.state != .authorizing }
        XCTAssertEqual(fixture2.auth.state, .error("Sign-in failed"))
        XCTAssertEqual(fixture2.auth.lastError, "Sign-in state mismatch")
        XCTAssertTrue(fixture2.transport.requests.isEmpty)
        XCTAssertNil(fixture2.store.load())
    }

    @MainActor
    func testSignInCancelAccessDeniedAndInvalidClient() async {
        let fixture = makeAuthFixture { _ in errorResponse(status: 400, reason: "invalid_client") }
        fixture.auth.signIn()
        fixture.web.complete(url: nil, error: NSError(domain: "com.apple.AuthenticationServices.WebAuthenticationSession", code: 1))
        await waitUntil { fixture.auth.state != .authorizing }
        XCTAssertEqual(fixture.auth.state, .signedOut)
        XCTAssertEqual(fixture.auth.lastError, "Sign-in canceled")
        XCTAssertTrue(fixture.transport.requests.isEmpty)

        fixture.auth.signIn()
        let q = queryValues(fixture.web.startedURLs.last!)
        fixture.web.complete(url: URL(string: "huasideload-spotify://callback?error=access_denied&state=\(q["state"]!)")!)
        await waitUntil { fixture.auth.state != .authorizing }
        XCTAssertEqual(fixture.auth.state, .signedOut)
        XCTAssertEqual(fixture.auth.lastError, "Access denied")

        fixture.auth.signIn()
        let q2 = queryValues(fixture.web.startedURLs.last!)
        fixture.web.complete(url: fixture.web.callback(code: "C", state: q2["state"]!))
        await waitUntil { fixture.auth.state != .authorizing }
        XCTAssertEqual(fixture.auth.state, .error("Configuration"))
        XCTAssertNil(fixture.store.load())
        XCTAssertFalse((fixture.auth.lastError ?? "").contains("C\n"))

        // Missing configuration never starts a web session.
        let unconfigured = makeAuthFixture(clientID: "") { _ in tokenResponse() }
        unconfigured.auth.signIn()
        XCTAssertEqual(unconfigured.auth.state, .error("Configuration"))
        XCTAssertTrue(unconfigured.web.startedURLs.isEmpty)
    }

    @MainActor
    func testRefreshProactiveRotationAndErrors() async {
        // Proactive refresh: rotated refresh token, authorizedAt preserved.
        let fixture = makeAuthFixture(wallNow: 2_000_000_000,
                                      initialTokens: makeTokens(access: "OLD_ACCESS", refresh: "OLD_REFRESH",
                                                                expiresAt: 1_999_999_000, authorizedAt: 1_900_000_000)) { request in
            if request.url.path.hasSuffix("/api/token") {
                let form = formValues(request.body)
                XCTAssertEqual(form["grant_type"], "refresh_token")
                XCTAssertEqual(form["refresh_token"], "OLD_REFRESH")
                XCTAssertEqual(form["client_id"], testClientID)
                XCTAssertNil(form["client_secret"])
                XCTAssertNil(request.headers["Authorization"])
                return tokenResponse(access: "NEW_ACCESS", refresh: "ROTATED", expiresIn: 3600, scope: "scope2")
            }
            return errorResponse(status: 500)
        }
        XCTAssertEqual(fixture.auth.state, .signedIn)
        let clock = PlatformClock.live
        let budget = SpotifyBudget(millis: 5000, clock: clock)
        let token = try? await fixture.auth.validAccessToken(budget: budget)
        XCTAssertEqual(token, "NEW_ACCESS")
        XCTAssertEqual(fixture.transport.requests.count, 1)
        let stored = fixture.store.load()
        XCTAssertEqual(stored?.accessToken, "NEW_ACCESS")
        XCTAssertEqual(stored?.refreshToken, "ROTATED")
        XCTAssertEqual(stored?.authorizedAt, 1_900_000_000)
        XCTAssertEqual(stored?.expiresAt, fixture.wall.now + 3600 - 60)
        XCTAssertEqual(stored?.scope, "scope2")
        XCTAssertEqual(fixture.auth.refreshCount, 1)

        // Valid access token is returned without any network request.
        let cached = try? await fixture.auth.validAccessToken(budget: SpotifyBudget(millis: 5000, clock: clock))
        XCTAssertEqual(cached, "NEW_ACCESS")
        XCTAssertEqual(fixture.transport.requests.count, 1)

        // invalid_grant clears tokens and marks needsReauth.
        let invalidGrant = makeAuthFixture(wallNow: 2_000_000_000,
                                           initialTokens: makeTokens(expiresAt: 1_999_999_000, authorizedAt: 1_900_000_000)) { _ in
            makeJSONResponse(["error": "invalid_grant", "error_description": "Refresh token revoked"], status: 400)
        }
        do {
            _ = try await invalidGrant.auth.validAccessToken(budget: SpotifyBudget(millis: 5000, clock: clock))
            XCTFail("expected invalidGrant")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .invalidGrant)
        } catch { XCTFail("unexpected error") }
        XCTAssertNil(invalidGrant.store.load())
        XCTAssertEqual(invalidGrant.auth.state, .needsReauth)
        XCTAssertEqual(invalidGrant.auth.lastError, "Sign-in expired")

        // invalid_client keeps tokens and reports configuration.
        let invalidClient = makeAuthFixture(wallNow: 2_000_000_000,
                                            initialTokens: makeTokens(expiresAt: 1_999_999_000, authorizedAt: 1_900_000_000)) { _ in
            makeJSONResponse(["error": "invalid_client"], status: 400)
        }
        do {
            _ = try await invalidClient.auth.validAccessToken(budget: SpotifyBudget(millis: 5000, clock: clock))
            XCTFail("expected invalidClient")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .invalidClient)
        } catch { XCTFail("unexpected error") }
        XCTAssertNotNil(invalidClient.store.load())
        XCTAssertEqual(invalidClient.auth.state, .error("Configuration"))

        // Network/5xx keeps tokens, no clearing.
        let network = makeAuthFixture(wallNow: 2_000_000_000,
                                      initialTokens: makeTokens(expiresAt: 1_999_999_000, authorizedAt: 1_900_000_000)) { _ in
            throw SpotifyAPIError.network
        }
        do {
            _ = try await network.auth.validAccessToken(budget: SpotifyBudget(millis: 5000, clock: clock))
            XCTFail("expected network")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .network)
        } catch { XCTFail("unexpected error") }
        XCTAssertNotNil(network.store.load())
        XCTAssertEqual(network.auth.state, .signedIn)

        // Missing tokens -> auth without HTTP.
        let missing = makeAuthFixture { _ in tokenResponse() }
        do {
            _ = try await missing.auth.validAccessToken(budget: SpotifyBudget(millis: 5000, clock: clock))
            XCTFail("expected auth")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .auth)
        } catch { XCTFail("unexpected error") }
        XCTAssertTrue(missing.transport.requests.isEmpty)

        // Proactive reauth warning after 170 days.
        let old = makeAuthFixture(wallNow: 1_800_000_000 + 171 * 86400,
                                  initialTokens: makeTokens(expiresAt: 1_800_000_000 + 400 * 86400, authorizedAt: 1_800_000_000)) { _ in tokenResponse() }
        XCTAssertTrue(old.auth.reauthSoon)
    }

    @MainActor
    func testSingleFlightRefreshSharedWaitersAndConnectionLoss() async {
        // Two waiters share one refresh; a short waiter times out without cancelling the long one.
        let fixture = makeAuthFixture(initialTokens: makeTokens(access: "OLD", refresh: "R", expiresAt: 0, authorizedAt: 1_700_000_000)) { request in
            if request.url.path.hasSuffix("/api/token") {
                try await Task.sleep(nanoseconds: 200_000_000)
                return tokenResponse(access: "SHARED_ACCESS", refresh: "SHARED_REFRESH")
            }
            return errorResponse(status: 500)
        }
        let longTask = Task { @MainActor in
            try await fixture.auth.validAccessToken(budget: SpotifyBudget(millis: 3000, clock: .live))
        }
        let start = Date()
        while fixture.transport.requests.isEmpty && Date().timeIntervalSince(start) < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(fixture.transport.requests.count, 1)
        let shortStart = Date()
        do {
            _ = try await fixture.auth.validAccessToken(budget: SpotifyBudget(millis: 50, clock: .live))
            XCTFail("short waiter should time out")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .timeout)
        } catch { XCTFail("unexpected error") }
        let shortElapsed = Date().timeIntervalSince(shortStart)
        XCTAssertLessThan(shortElapsed, 0.18)
        let longToken = try? await longTask.value
        XCTAssertEqual(longToken, "SHARED_ACCESS")
        XCTAssertEqual(fixture.transport.requests.count, 1)
        XCTAssertEqual(fixture.store.load()?.refreshToken, "SHARED_REFRESH")
        XCTAssertEqual(fixture.auth.refreshCount, 1)

        // connectionLost cancels a shared refresh; tokens stay unchanged and the waiter ends quickly.
        let lost = makeAuthFixture(initialTokens: makeTokens(access: "OLD", refresh: "R", expiresAt: 0, authorizedAt: 1_700_000_000)) { request in
            if request.url.path.hasSuffix("/api/token") {
                try await Task.sleep(nanoseconds: 600_000_000)
                return tokenResponse(access: "SHOULD_NOT_COMMIT", refresh: "R2")
            }
            return errorResponse(status: 500)
        }
        let lostTask = Task { @MainActor in
            do {
                _ = try await lost.auth.validAccessToken(budget: SpotifyBudget(millis: 3000, clock: .live))
                return "unexpected"
            } catch let error as SpotifyAPIError {
                return "\(error)"
            } catch {
                return "other"
            }
        }
        let waitStart = Date()
        while lost.transport.requests.isEmpty && Date().timeIntervalSince(waitStart) < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        lost.auth.connectionLost()
        let outcome = await lostTask.value
        XCTAssertEqual(outcome, "canceled")
        XCTAssertEqual(lost.store.load()?.accessToken, "OLD")
        XCTAssertEqual(lost.auth.refreshCount, 0)
        XCTAssertLessThan(Date().timeIntervalSince(waitStart), 0.5)
    }
}

// MARK: - Snapshot mapping, polling, paging

@MainActor
final class SpotifyModelTests: XCTestCase {
    func testSnapshotMapperTrackDisallowsRestrictedAndInterpolation() {
        let json = playbackJSON(isPlaying: true,
                                disallows: ["pausing": true, "skipping_next": true, "seeking": true, "toggling_shuffle": true])
        let state = SpotifyPlaybackMapper.map(json: json, liked: 1)
        XCTAssertTrue(state.isPlaying)
        XCTAssertEqual(state.title, "Track One")
        XCTAssertEqual(state.artist, "Artist A, Artist B")
        XCTAssertEqual(state.durationMs, 213_000)
        XCTAssertEqual(state.progressMs, 42_000)
        XCTAssertEqual(state.volume, 55)
        XCTAssertEqual(state.deviceName, "iPhone")
        XCTAssertEqual(state.deviceID, "dev1")
        XCTAssertTrue(state.supportsVolume)
        XCTAssertTrue(state.activeDevice)
        XCTAssertFalse(state.nothingPlaying)
        XCTAssertEqual(state.trackURI, "spotify:track:track123")
        XCTAssertEqual(state.trackKind, "track")
        XCTAssertEqual(state.liked, 1)
        XCTAssertEqual(state.disallowMask, 1 | 4 | 16 | 32)

        // Missing actions defaults to 0; restricted device blocks core controls.
        let restricted = SpotifyPlaybackMapper.map(json: playbackJSON(restricted: true), liked: 0)
        XCTAssertEqual(restricted.disallowMask, 1 | 2 | 4 | 8 | 16)
        let plain = SpotifyPlaybackMapper.map(json: playbackJSON(), liked: 0)
        XCTAssertEqual(plain.disallowMask, 0)

        // Episode and ad/empty states.
        let episode = SpotifyPlaybackMapper.map(json: playbackJSON(title: "Ep 1", artist: "", trackID: "ep1",
                                                                  currentlyPlayingType: "episode"), liked: 1)
        XCTAssertEqual(episode.title, "Ep 1")
        XCTAssertEqual(episode.artist, "Podcast Show")
        XCTAssertEqual(episode.trackKind, "episode")
        XCTAssertEqual(episode.liked, -1)

        let ad = SpotifyPlaybackMapper.map(json: playbackJSON(currentlyPlayingType: "ad", includeItem: false), liked: -1)
        XCTAssertTrue(ad.nothingPlaying)
        XCTAssertTrue(ad.isAd)
        XCTAssertEqual(ad.title, "")
        XCTAssertEqual(ad.durationMs, 0)
        XCTAssertEqual(ad.progressMs, 0)

        let none = SpotifyPlaybackMapper.map(json: nil, liked: -1)
        XCTAssertTrue(none.nothingPlaying)
        XCTAssertFalse(none.isAd)
        XCTAssertFalse(none.activeDevice)

        let paused = SpotifyPlaybackMapper.map(json: playbackJSON(isPlaying: false, progress: 100_000), liked: -1)
        let snapPlaying = SpotifySnapshot.make(from: state, progressMs: state.progress(atClock: 1_060_000, fetchedAt: 1_000_000),
                                               stale: false, nextPollMillis: 10_000, liked: 1)
        XCTAssertEqual(snapPlaying.progressMs, 102_000)
        XCTAssertEqual(snapPlaying.title, "Track One")
        XCTAssertEqual(snapPlaying.dictionary()["p"] as? Int, 1)
        XCTAssertEqual(snapPlaying.dictionary()["lk"] as? Int, 1)
        XCTAssertEqual(snapPlaying.dictionary()["st"] as? Int, 0)
        XCTAssertEqual(snapPlaying.dictionary()["nx"] as? Int, 10_000)
        XCTAssertEqual(snapPlaying.dictionary()["di"] as? String, "dev1")

        // Paused progress does not advance; playing progress clamps to duration.
        let pausedState = SpotifyPlaybackMapper.map(json: playbackJSON(isPlaying: false, progress: 100_000), liked: -1)
        XCTAssertEqual(pausedState.progress(atClock: 2_000_000, fetchedAt: 1_000_000), 100_000)
        XCTAssertEqual(state.progress(atClock: 9_000_000, fetchedAt: 1_000_000), 213_000)
        _ = paused
    }

    func testSnapshotUTF8TruncationAndWireSize() {
        let longTitle = String(repeating: "€", count: 300) + "😀" + String(repeating: "a", count: 200)
        let longArtist = String(repeating: "音", count: 200)
        let longDevice = String(repeating: "é", count: 100)
        let state = SpotifyPlaybackMapper.map(json: playbackJSON(title: longTitle, artist: longArtist, deviceName: longDevice), liked: 1)
        let snap = SpotifySnapshot.make(from: state, progressMs: 1_000, stale: false, nextPollMillis: 10_000, liked: 1)
        XCTAssertLessThanOrEqual(snap.title.utf8.count, 180)
        XCTAssertLessThanOrEqual(snap.artist.utf8.count, 120)
        XCTAssertLessThanOrEqual(snap.deviceName.utf8.count, 60)
        XCTAssertFalse(snap.title.isEmpty)
        XCTAssertNotNil(snap.title.data(using: .utf8).flatMap { String(data: $0, encoding: .utf8) })
        // Re-encoding via JSON/ProtocolCodec remains valid UTF-8 JSON.
        let payload = ServicePayload.ok(snap.dictionary())
        let data = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: payload)
        XCTAssertNotNil(data)
        XCTAssertLessThanOrEqual(data!.count, 1000)
    }

    func testPollTrackerAdaptivePolicyAndThirtyMinuteSimulation() {
        let tracker = SpotifyPollTracker()
        let base = SpotifyPlaybackMapper.map(json: playbackJSON(duration: 213_000, progress: 42_000), liked: -1)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 42_000, userAction: false), 10_000)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 52_000, userAction: false), 15_000)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 67_000, userAction: false), 22_500)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 89_500, userAction: false), 30_000)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 119_500, userAction: false), 30_000)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 130_000, userAction: true), 10_000)

        // Track change resets the backoff.
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 140_000, userAction: false), 15_000)
        let changed = SpotifyPlaybackMapper.map(json: playbackJSON(progress: 0, trackID: "track999"), liked: -1)
        XCTAssertEqual(tracker.recordSuccess(state: changed, progressMs: 0, userAction: false), 10_000)

        // Near track end clamps to remaining + 1 s, minimum 1 s.
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 209_000, userAction: false), 5_000)
        XCTAssertEqual(tracker.recordSuccess(state: base, progressMs: 212_500, userAction: false), 1_500)

        // Paused / nothing playing / no device stop automatic polling.
        let paused = SpotifyPlaybackMapper.map(json: playbackJSON(isPlaying: false), liked: -1)
        XCTAssertEqual(tracker.recordSuccess(state: paused, progressMs: 42_000, userAction: false), 0)
        let empty = SpotifyPlaybackState.empty
        XCTAssertEqual(tracker.recordSuccess(state: empty, progressMs: 0, userAction: false), 0)

        // Transient failures back off 5/10/20/60 s; paused stays 0.
        let failures = SpotifyPollTracker()
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: true), 5_000)
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: true), 10_000)
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: true), 20_000)
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: true), 60_000)
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: true), 60_000)
        XCTAssertEqual(failures.recordTransientFailure(isPlaying: false), 0)
        // Success resets transient counter.
        XCTAssertEqual(failures.recordSuccess(state: base, progressMs: 42_000, userAction: false), 10_000)

        // 429 Retry-After clamps; shorter than minimum clamps up; quota/stop returns 0.
        let rate = SpotifyPollTracker()
        XCTAssertEqual(rate.recordRateLimit(retryAfterMillis: 45_000, isPlaying: true), 45_000)
        XCTAssertEqual(rate.recordRateLimit(retryAfterMillis: 100, isPlaying: true), 1_000)
        XCTAssertEqual(rate.recordRateLimit(retryAfterMillis: nil, isPlaying: true), 5_000)
        XCTAssertEqual(rate.recordRateLimit(retryAfterMillis: 5_000, isPlaying: false), 0)
        XCTAssertEqual(rate.recordQuota(), 0)
        XCTAssertEqual(rate.recordStop(), 0)

        // Deterministic 30-minute simulated playback: adaptive polling count is far below a 3 s cadence (600).
        let sim = SpotifyPollTracker()
        var now: Int64 = 0
        var trackStart: Int64 = 0
        var polls = 0
        let horizon: Int64 = 30 * 60 * 1000
        let trackLength: Int64 = 210_000
        let startedAt = now
        while now - startedAt < horizon {
            let progress = now - trackStart
            let trackIndex = Int(now / trackLength)
            let state = SpotifyPlaybackMapper.map(json: playbackJSON(duration: Int(trackLength), progress: Int(progress),
                                                                    trackID: "track\(trackIndex)"), liked: -1)
            let delay = sim.recordSuccess(state: state, progressMs: progress, userAction: false)
            if delay <= 0 { break }
            polls += 1
            now += Int64(delay)
            if now - trackStart >= trackLength { trackStart += trackLength }
        }
        XCTAssertGreaterThan(polls, 20)
        XCTAssertLessThan(polls, 150, "adaptive polling should be far below fixed 3 s polling (600)")
    }

    func testPageEncodersFitByteBudgetAndPreserveUTF8() {
        let longName = String(repeating: "🎵", count: 40) + String(repeating: "名", count: 60)
        let playlists = (0..<8).map { SpotifyPlaylistSummary(id: "id\($0)", name: longName) }
        let pls = SpotifyPageEncoder.playlistsData(playlists, offset: 16, more: true)
        XCTAssertLessThanOrEqual(SpotifyPageEncoder.size(pls), SpotifyPageEncoder.maxDataBytes)
        XCTAssertEqual((pls["it"] as? [[String: Any]])?.count, 8)
        XCTAssertEqual(pls["off"] as? Int, 16)
        XCTAssertEqual(pls["mr"] as? Int, 1)
        let full = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: .ok(pls))
        XCTAssertNotNil(full)
        XCTAssertLessThanOrEqual(full!.count, 1000)
        let first = (pls["it"] as? [[String: Any]])?.first
        let name = first?["n"] as? String ?? ""
        XCTAssertEqual(name.data(using: .utf8).flatMap { String(data: $0, encoding: .utf8) }, name)

        let items = (0..<8).map { _ in SpotifyPlaylistItem(id: "abcdefghijklmnopqrstuv", name: longName, artist: longName) }
        let pli = SpotifyPageEncoder.playlistItemsData(items, offset: 8, more: false)
        XCTAssertLessThanOrEqual(SpotifyPageEncoder.size(pli), SpotifyPageEncoder.maxDataBytes)
        XCTAssertEqual((pli["it"] as? [[String: Any]])?.count, 8)
        XCTAssertEqual(pli["mr"] as? Int, 0)
        let fullPli = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: .ok(pli))
        XCTAssertLessThanOrEqual(fullPli!.count, 1000)

        let devices = (0..<7).map { SpotifyDeviceSummary(id: "deviceid\($0)", name: "Device \($0) long name", type: "Smartphone", isActive: $0 == 0) }
        let dev = SpotifyPageEncoder.devicesData(devices)
        XCTAssertLessThanOrEqual(SpotifyPageEncoder.size(dev), SpotifyPageEncoder.maxDataBytes)
        XCTAssertEqual((dev["ds"] as? [[String: Any]])?.count, 5)
        XCTAssertEqual(dev["mr"] as? Int, 1)
        let fullDev = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: .ok(dev))
        XCTAssertLessThanOrEqual(fullDev!.count, 1000)
    }
}

// MARK: - API client

@MainActor
final class SpotifyAPIClientTests: XCTestCase {
    func testAPIErrorMappingAndQueryEncoding() async throws {
        func fixture(status: Int, reason: String? = nil, message: String = "m", headers: [String: String] = [:], pathError: Bool = true) -> (SpotifyAPIClient, MockTransport) {
            let config = SpotifyConfig(clientID: testClientID)
            let transport = MockTransport { request in
                if pathError {
                    return errorResponse(status: status, reason: reason, message: message, headers: headers)
                }
                return tokenResponse()
            }
            return (SpotifyAPIClient(config: config, transport: transport), transport)
        }
        let budget = { SpotifyBudget(millis: 3000, clock: .live) }

        do {
            let (api, _) = fixture(status: 429, reason: "QUOTA_EXCEEDED", headers: ["Retry-After": "7200"])
            _ = try await api.fetchPlayback(token: "T", budget: budget())
            XCTFail("expected quota")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .quota(retryAfterMillis: 7_200_000))
        } catch { XCTFail("unexpected") }

        do {
            let (api, _) = fixture(status: 429, headers: ["Retry-After": "12"])
            _ = try await api.fetchPlayback(token: "T", budget: budget())
            XCTFail("expected rate")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .rate(retryAfterMillis: 12_000))
        } catch { XCTFail("unexpected") }

        do {
            let (api, _) = fixture(status: 403, reason: "PREMIUM_REQUIRED", message: "Premium required")
            try await api.pause(token: "T", budget: budget())
            XCTFail("expected premium")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .premium)
        } catch { XCTFail("unexpected") }

        do {
            let (api, _) = fixture(status: 403, reason: "UNKNOWN", message: "Restricted")
            try await api.pause(token: "T", budget: budget())
            XCTFail("expected api")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .api(status: 403, reason: "UNKNOWN"))
        } catch { XCTFail("unexpected") }

        // Only the exact volume-endpoint 403 reason maps to novol.
        do {
            let (api, _) = fixture(status: 403, reason: "VOLUME_CONTROL_DISALLOW")
            try await api.setVolume(token: "T", percent: 50, budget: budget())
            XCTFail("expected novol")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .noVolume)
        } catch { XCTFail("unexpected") }
        do {
            let (api, _) = fixture(status: 403, reason: "VOLUME_CONTROL_DISALLOW")
            try await api.setVolume(token: "T", percent: 50, budget: budget(), deviceID: "devB")
            XCTFail("expected novol")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .noVolume)
        } catch { XCTFail("unexpected") }
        do {
            let (api, _) = fixture(status: 403, reason: "VOLUME_CONTROL_DISALLOW")
            try await api.pause(token: "T", budget: budget())
            XCTFail("expected api")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .api(status: 403, reason: "VOLUME_CONTROL_DISALLOW"))
        } catch { XCTFail("unexpected") }
        do {
            let (api, _) = fixture(status: 403, reason: "VOLUME_CONTROL_DISALLOWED")
            try await api.setVolume(token: "T", percent: 50, budget: budget())
            XCTFail("expected api")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .api(status: 403, reason: "VOLUME_CONTROL_DISALLOWED"))
        } catch { XCTFail("unexpected") }

        do {
            let (api, _) = fixture(status: 404, reason: "NO_ACTIVE_DEVICE", message: "No active device")
            try await api.play(token: "T", body: nil, budget: budget())
            XCTFail("expected nodevice")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .noDevice)
        } catch { XCTFail("unexpected") }

        // Playlist 404 is not mapped to no active device.
        do {
            let (api, _) = fixture(status: 404, message: "Not found")
            _ = try await api.fetchPlaylistItems(token: "T", playlistID: "abc", offset: 0, limit: 8, budget: budget())
            XCTFail("expected api")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .api(status: 404, reason: nil))
        } catch { XCTFail("unexpected") }

        do {
            let (api, _) = fixture(status: 500)
            _ = try await api.fetchPlayback(token: "T", budget: budget())
            XCTFail("expected server")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .server(status: 500))
        } catch { XCTFail("unexpected") }

        // Token endpoint maps invalid_grant / invalid_client / errors.
        do {
            let (api, _) = fixture(status: 400, reason: nil, pathError: false)
            // Use a dedicated transport returning token error body.
            let config = SpotifyConfig(clientID: testClientID)
            let t = MockTransport { _ in makeJSONResponse(["error": "invalid_grant"], status: 400) }
            let a = SpotifyAPIClient(config: config, transport: t)
            _ = try await a.refreshToken(refreshToken: "R", clientID: testClientID, budget: budget())
            XCTFail("expected invalidGrant")
            _ = api
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .invalidGrant)
        } catch { XCTFail("unexpected") }

        // Query/body/header construction + 401 mapping.
        let config = SpotifyConfig(clientID: testClientID)
        let transport = MockTransport { request in
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON())
            }
            if request.url.path.hasSuffix("/me/player/play") {
                return emptyResponse(status: 204)
            }
            return emptyResponse(status: 204)
        }
        let api = SpotifyAPIClient(config: config, transport: transport)
        _ = try await api.play(token: "TOKEN", body: ["uris": ["spotify:track:abc"]], budget: budget())
        let playReq = transport.requests.last!
        XCTAssertEqual(playReq.method, "PUT")
        XCTAssertEqual(playReq.headers["Authorization"], "Bearer TOKEN")
        XCTAssertEqual(playReq.headers["Content-Type"], "application/json")
        let body = (try? JSONSerialization.jsonObject(with: playReq.body ?? Data())) as? [String: Any]
        XCTAssertEqual((body?["uris"] as? [String])?.first, "spotify:track:abc")
        XCTAssertGreaterThan(playReq.timeoutMillis, 0)
        XCTAssertLessThanOrEqual(playReq.timeoutMillis, 3000)

        _ = try await api.seek(token: "TOKEN", positionMs: 1234, budget: budget())
        XCTAssertEqual(queryValues(transport.requests.last!.url)["position_ms"], "1234")
        _ = try await api.setVolume(token: "TOKEN", percent: 42, budget: budget())
        XCTAssertEqual(queryValues(transport.requests.last!.url)["volume_percent"], "42")
        _ = try await api.setShuffle(token: "TOKEN", on: true, budget: budget())
        XCTAssertEqual(queryValues(transport.requests.last!.url)["state"], "true")
        _ = try await api.setRepeat(token: "TOKEN", mode: "context", budget: budget())
        XCTAssertEqual(queryValues(transport.requests.last!.url)["state"], "context")
        _ = try await api.modifyLibrary(token: "TOKEN", uri: "spotify:track:abc", saved: true, budget: budget())
        XCTAssertEqual(transport.requests.last!.method, "PUT")
        XCTAssertEqual(transport.requests.last!.url.path, "/v1/me/library")
        XCTAssertEqual(queryValues(transport.requests.last!.url)["uris"], "spotify:track:abc")

        // Insufficient remaining time does not call transport.
        let before = transport.requests.count
        do {
            _ = try await api.fetchPlayback(token: "TOKEN", budget: SpotifyBudget(millis: 100, clock: .live))
            XCTFail("expected timeout")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .timeout)
        } catch { XCTFail("unexpected") }
        XCTAssertEqual(transport.requests.count, before)

        // 401 maps to unauthorized for the service retry layer.
        let unauthTransport = MockTransport { _ in errorResponse(status: 401, message: "expired") }
        let unauthAPI = SpotifyAPIClient(config: config, transport: unauthTransport)
        do {
            _ = try await unauthAPI.fetchPlayback(token: "T", budget: budget())
            XCTFail("expected unauthorized")
        } catch let error as SpotifyAPIError {
            XCTAssertEqual(error, .unauthorized)
        } catch { XCTFail("unexpected") }
    }
}

// MARK: - Service reads / commands / router integration

@MainActor
final class SpotifyServiceTests: XCTestCase {
    func testReadSnapshotAdaptiveLikedCacheAndStaleBackoff() async {
        var playback = playbackJSON()
        var failPlayback = false
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") {
                if failPlayback { throw SpotifyAPIError.network }
                return makeJSONResponse(playback)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([true])
            }
            return emptyResponse()
        }
        let (service, _, transport, _, _, _, clock) = fixture
        seedValidTokens(fixture.3)
        let context = makeContext(clock: clock.clock, deadlineMillis: 5000)
        let first = await service.handle(request("enter"), context: context)
        XCTAssertTrue(first.isSuccess)
        let snap = snapshotData(first)
        XCTAssertEqual(snap?["p"] as? Int, 1)
        XCTAssertEqual(snap?["ti"] as? String, "Track One")
        XCTAssertEqual(snap?["ar"] as? String, "Artist A, Artist B")
        XCTAssertEqual(snap?["du"] as? Int, 213_000)
        XCTAssertEqual(snap?["po"] as? Int, 42_000)
        XCTAssertEqual(snap?["vo"] as? Int, 55)
        XCTAssertEqual(snap?["dv"] as? String, "iPhone")
        XCTAssertEqual(snap?["xp"] as? Int, 1)
        XCTAssertEqual(snap?["av"] as? Int, 1)
        XCTAssertEqual(snap?["no"] as? Int, 0)
        XCTAssertEqual(snap?["ad"] as? Int, 0)
        XCTAssertEqual(snap?["lk"] as? Int, 1)
        XCTAssertEqual(snap?["x"] as? Int, 0)
        XCTAssertEqual(snap?["st"] as? Int, 0)
        XCTAssertEqual(snap?["nx"] as? Int, 10_000)
        XCTAssertEqual(transport.requests(matchingPath: "/me/library/contains").count, 1)
        XCTAssertEqual(service.counters.enter, 1)
        XCTAssertEqual(service.counters.libraryRequests, 1)

        // Second fetch same track uses liked cache (no extra contains call) and backs off nx.
        clock.advance(10_000)
        let second = await service.handle(request("poll"), context: makeContext(clock: clock.clock, deadlineMillis: 5000))
        XCTAssertEqual(snapshotData(second)?["nx"] as? Int, 15_000)
        XCTAssertEqual(transport.requests(matchingPath: "/me/library/contains").count, 1)
        XCTAssertEqual(service.counters.poll, 1)

        // Network failure returns last snapshot stale with interpolated progress and 5 s backoff.
        failPlayback = true
        clock.advance(5_000)
        let stale = await service.handle(request("state"), context: makeContext(clock: clock.clock, deadlineMillis: 5000))
        XCTAssertTrue(stale.isSuccess)
        let staleSnap = snapshotData(stale)
        XCTAssertEqual(staleSnap?["st"] as? Int, 1)
        XCTAssertEqual(staleSnap?["po"] as? Int, 47_000)
        XCTAssertEqual(staleSnap?["nx"] as? Int, 5_000)
        XCTAssertEqual(service.counters.staleFallback, 1)

        // Repeated transient failure backs off to 10 s.
        clock.advance(5_000)
        let stale2 = await service.handle(request("poll"), context: makeContext(clock: clock.clock, deadlineMillis: 5000))
        XCTAssertEqual(snapshotData(stale2)?["nx"] as? Int, 10_000)
        XCTAssertEqual(snapshotData(stale2)?["st"] as? Int, 1)

        // Paused state stops automatic polling; no active device returns no/av flags.
        failPlayback = false
        playback = playbackJSON(isPlaying: false)
        clock.advance(10_000)
        let paused = await service.handle(request("state"), context: makeContext(clock: clock.clock, deadlineMillis: 5000))
        XCTAssertEqual(snapshotData(paused)?["p"] as? Int, 0)
        XCTAssertEqual(snapshotData(paused)?["nx"] as? Int, 0)
        playback = ["is_playing": false, "currently_playing_type": "unknown"]
        let none = await service.handle(request("enter"), context: makeContext(clock: clock.clock, deadlineMillis: 5000))
        XCTAssertEqual(snapshotData(none)?["no"] as? Int, 1)
        XCTAssertEqual(snapshotData(none)?["av"] as? Int, 0)
        XCTAssertEqual(snapshotData(none)?["nx"] as? Int, 0)
    }

    func testConcurrentReadsShareSingleFlightStateFetch() async {
        var playbackGets = 0
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/player") {
                playbackGets += 1
                try await Task.sleep(nanoseconds: 150_000_000)
                return makeJSONResponse(playbackJSON())
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse()
        }
        let (service, _, _, _, _, _, clock) = fixture
        let ctxA = makeContext(clock: clock.clock, deadlineMillis: 3000)
        let ctxB = makeContext(clock: clock.clock, deadlineMillis: 3000)
        async let a: ServicePayload = service.handle(request("enter", cid: nil), context: ctxA)
        async let b: ServicePayload = service.handle(request("poll", cid: nil, sid: "sessionone"), context: ctxB)
        let results = await [a, b]
        XCTAssertTrue(results[0].isSuccess)
        XCTAssertTrue(results[1].isSuccess)
        XCTAssertEqual(playbackGets, 1, "simultaneous reads coalesce into one Spotify state fetch")
        XCTAssertEqual(service.counters.enter, 1)
        XCTAssertEqual(service.counters.poll, 1)
    }

    func testReadErrorMappingAndQuotaRateNoStale() async {
        let fixture = makeServiceFixture { request in
            throw SpotifyAPIError.network
        }
        let (service, auth, _, store, _, _, clock) = fixture
        // No tokens -> auth.
        let unauth = await service.handle(request("enter"), context: makeContext(clock: clock.clock))
        XCTAssertEqual(unauth.errorCode, .auth)
        XCTAssertEqual(auth.state, .signedOut)

        // Route errors via transport.
        var response: () throws -> SpotifyHTTPResponse = { errorResponse(status: 403, reason: "PREMIUM_REQUIRED", message: "Premium required") }
        let fixture2 = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") { return try response() }
            return emptyResponse()
        }
        seedValidTokens(fixture2.3)
        let service2 = fixture2.0
        let ctx = { makeContext(clock: fixture2.6.clock, deadlineMillis: 5000) }
        let premium = await service2.handle(request("enter"), context: ctx())
        XCTAssertEqual(premium.errorCode, .premium)

        response = { errorResponse(status: 429, reason: "QUOTA_EXCEEDED", headers: ["Retry-After": "3600"]) }
        let quota = await service2.handle(request("enter"), context: ctx())
        XCTAssertEqual(quota.errorCode, .quota)

        response = { errorResponse(status: 429, headers: ["Retry-After": "7"]) }
        let rate = await service2.handle(request("enter"), context: ctx())
        XCTAssertEqual(rate.errorCode, .rate)

        response = { errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE") }
        let noDevice = await service2.handle(request("enter"), context: ctx())
        XCTAssertEqual(noDevice.errorCode, .nodevice)

        response = { errorResponse(status: 500) }
        let server = await service2.handle(request("enter"), context: ctx())
        XCTAssertEqual(server.errorCode, .api)

        // timeout when budget is too small; no API request is made.
        let before = fixture2.2.requests.count
        let timed = await service2.handle(request("enter"), context: makeContext(clock: fixture2.6.clock, deadlineMillis: 100))
        XCTAssertEqual(timed.errorCode, .timeout)
        XCTAssertEqual(fixture2.2.requests.count, before)

        // Unknown op -> noop.
        let noop = await service2.handle(request("nope"), context: ctx())
        XCTAssertEqual(noop.errorCode, .noop)

        // invalid_grant during refresh -> reauth and tokens cleared.
        let fixture3 = makeServiceFixture { request in
            if request.url.path.hasSuffix("/api/token") {
                return makeJSONResponse(["error": "invalid_grant"], status: 400)
            }
            return emptyResponse()
        }
        seedValidTokens(fixture3.3, expiresAt: 0, authorizedAt: 1_000)
        let reauth = await fixture3.0.handle(request("enter"), context: makeContext(clock: fixture3.6.clock))
        XCTAssertEqual(reauth.errorCode, .reauth)
        XCTAssertNil(fixture3.3.load())
        XCTAssertEqual(fixture3.1.state, .needsReauth)
        _ = service; _ = store; _ = response
    }

    func test401RefreshesOnceAndRetriesOnceIncludingSecond401() async {
        var calls = 0
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/api/token") {
                return tokenResponse(access: "FRESH", refresh: "REFRESH2")
            }
            if request.url.path.hasSuffix("/me/player") {
                calls += 1
                let auth = request.headers["Authorization"]
                if auth == "Bearer FRESH" { return makeJSONResponse(playbackJSON()) }
                return errorResponse(status: 401)
            }
            return emptyResponse()
        }
        seedValidTokens(fixture.3, access: "OLD", expiresAt: 9_999_999_999)
        let result = await fixture.0.handle(request("enter"), context: makeContext(clock: fixture.6.clock))
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(fixture.2.requests(matchingPath: "/api/token").count, 1)
        XCTAssertEqual(fixture.3.load()?.accessToken, "FRESH")

        // Refresh succeeds but retried request is still 401 -> reauth, at most one refresh.
        var refreshCalls = 0
        let twice = makeServiceFixture { request in
            if request.url.path.hasSuffix("/api/token") {
                refreshCalls += 1
                return tokenResponse(access: "FRESH", refresh: "REFRESH2")
            }
            return errorResponse(status: 401)
        }
        seedValidTokens(twice.3, access: "OLD", expiresAt: 9_999_999_999)
        let failed = await twice.0.handle(request("enter"), context: makeContext(clock: twice.6.clock))
        XCTAssertEqual(failed.errorCode, .reauth)
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(twice.2.requests(matchingPath: "/me/player").count, 2)
        XCTAssertNil(twice.3.load())
        XCTAssertEqual(twice.1.state, .needsReauth)
    }

    func testCommandsBuildExpectedRequestsAndFreshSnapshots() async {
        var requestsLog: [RecordedHTTPRequest] = []
        var disallowPause = false
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") {
                let json = playbackJSON(disallows: disallowPause ? ["pausing": true] : [:])
                return makeJSONResponse(json)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            if request.url.path.hasSuffix("/me/library") {
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": 55, "supports_volume": true]
                ]])
            }
            if request.url.containsPlayerCommand {
                return emptyResponse(status: 204)
            }
            return emptyResponse(status: 204)
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
        let budget = { SpotifyBudget(millis: 7000, clock: clock.clock) }

        // Seed cached playback (duration, supportsVolume, current track).
        _ = await service.handle(request("enter"), context: ctx())

        // play (resume), play track, play context.
        let play = await service.handle(request("play", cid: "cmd00001"), context: ctx())
        XCTAssertTrue(play.isSuccess)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/play").last?.method, "PUT")
        XCTAssertNil(transport.requests(matchingPath: "/me/player/play").last?.body)

        let playTrack = await service.handle(request("play", args: ["u": "spotify:track:abc123"], cid: "cmd00002"), context: ctx())
        XCTAssertTrue(playTrack.isSuccess)
        let trackBody = (try? JSONSerialization.jsonObject(with: transport.requests(matchingPath: "/me/player/play").last!.body ?? Data())) as? [String: Any]
        XCTAssertEqual((trackBody?["uris"] as? [String])?.first, "spotify:track:abc123")

        let playContext = await service.handle(request("play", args: ["c": "spotify:playlist:pl123"], cid: "cmd00003"), context: ctx())
        XCTAssertTrue(playContext.isSuccess)
        let contextBody = (try? JSONSerialization.jsonObject(with: transport.requests(matchingPath: "/me/player/play").last!.body ?? Data())) as? [String: Any]
        XCTAssertEqual(contextBody?["context_uri"] as? String, "spotify:playlist:pl123")

        // pause, next, previous.
        let pause = await service.handle(request("pause", cid: "cmd00004"), context: ctx())
        XCTAssertTrue(pause.isSuccess)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/pause").last?.method, "PUT")
        let next = await service.handle(request("next", cid: "cmd00005"), context: ctx())
        XCTAssertTrue(next.isSuccess)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/next").last?.method, "POST")
        let prev = await service.handle(request("prev", cid: "cmd00006"), context: ctx())
        XCTAssertTrue(prev.isSuccess)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/previous").last?.method, "POST")

        // seek clamps to cached duration.
        let seekHigh = await service.handle(request("seek", args: ["p": 999_999], cid: "cmd00007"), context: ctx())
        XCTAssertTrue(seekHigh.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/seek").last!.url)["position_ms"], "213000")
        let seekLow = await service.handle(request("seek", args: ["p": 500], cid: "cmd00008"), context: ctx())
        XCTAssertTrue(seekLow.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/seek").last!.url)["position_ms"], "500")

        // volume reflects supports_volume; shuffle/repeat query.
        let volume = await service.handle(request("vol", args: ["v": 30], cid: "cmd00009"), context: ctx())
        XCTAssertTrue(volume.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/volume").last!.url)["volume_percent"], "30")
        let shuffle = await service.handle(request("shuffle", args: ["on": 1], cid: "cmd00010"), context: ctx())
        XCTAssertTrue(shuffle.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/shuffle").last!.url)["state"], "true")
        let repeatMode = await service.handle(request("repeat", args: ["m": "track"], cid: "cmd00011"), context: ctx())
        XCTAssertTrue(repeatMode.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/repeat").last!.url)["state"], "track")

        // like current track + supplied URI.
        let like = await service.handle(request("like", args: ["on": 1], cid: "cmd00012"), context: ctx())
        XCTAssertTrue(like.isSuccess)
        let likeRequest = transport.requests(matchingPath: "/me/library").last
        XCTAssertEqual(likeRequest?.method, "PUT")
        XCTAssertEqual(queryValues(likeRequest!.url)["uris"], "spotify:track:track123")
        let unlike = await service.handle(request("like", args: ["on": 0, "u": "spotify:track:other9"], cid: "cmd00013"), context: ctx())
        XCTAssertTrue(unlike.isSuccess)
        let unlikeRequest = transport.requests(matchingPath: "/me/library").last
        XCTAssertEqual(unlikeRequest?.method, "DELETE")
        XCTAssertEqual(queryValues(unlikeRequest!.url)["uris"], "spotify:track:other9")

        // playlist playback with offset.
        let playpl = await service.handle(request("playpl", args: ["u": "spotify:playlist:pl123", "off": 3], cid: "cmd00014"), context: ctx())
        XCTAssertTrue(playpl.isSuccess)
        let plBody = (try? JSONSerialization.jsonObject(with: transport.requests(matchingPath: "/me/player/play").last!.body ?? Data())) as? [String: Any]
        XCTAssertEqual(plBody?["context_uri"] as? String, "spotify:playlist:pl123")
        XCTAssertEqual((plBody?["offset"] as? [String: Any])?["position"] as? Int, 3)

        // Invalid arguments never hit the network.
        let countBefore = transport.requests.count
        let invalidPlay = await service.handle(request("play", args: ["u": "http://bad"], cid: "cmd00015"), context: ctx())
        XCTAssertEqual(invalidPlay.errorCode, .bad)
        let invalidPlaypl = await service.handle(request("playpl", args: ["u": "spotify:track:abc"], cid: "cmd00016"), context: ctx())
        XCTAssertEqual(invalidPlaypl.errorCode, .bad)
        let invalidSeek = await service.handle(request("seek", args: ["p": -1], cid: "cmd00017"), context: ctx())
        XCTAssertEqual(invalidSeek.errorCode, .bad)
        let invalidVol = await service.handle(request("vol", args: ["v": 101], cid: "cmd00018"), context: ctx())
        XCTAssertEqual(invalidVol.errorCode, .bad)
        let invalidShuffle = await service.handle(request("shuffle", args: ["on": 2], cid: "cmd00019"), context: ctx())
        XCTAssertEqual(invalidShuffle.errorCode, .bad)
        let invalidRepeat = await service.handle(request("repeat", args: ["m": "all"], cid: "cmd00020"), context: ctx())
        XCTAssertEqual(invalidRepeat.errorCode, .bad)
        let invalidLike = await service.handle(request("like", args: ["on": 1, "u": "spotify::"], cid: "cmd00021"), context: ctx())
        XCTAssertEqual(invalidLike.errorCode, .bad)
        let expiredNext = await service.handle(request("next", cid: "cmd00022"), context: makeContext(clock: clock.clock, deadlineMillis: 100))
        XCTAssertEqual(expiredNext.errorCode, .timeout)
        XCTAssertEqual(transport.requests.count, countBefore)

        // Resolved device has no supports_volume and no volume_percent -> novol without a write.
        let noVol = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": -1, "supports_volume": false]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON(volume: -1, supportsVolume: false))
            }
            return emptyResponse()
        }
        seedValidTokens(noVol.3)
        let ctxVol = { makeContext(clock: noVol.6.clock, deadlineMillis: 7000) }
        _ = await noVol.0.handle(request("enter"), context: ctxVol())
        let volResult = await noVol.0.handle(request("vol", args: ["v": 50], cid: "cmd00023"), context: ctxVol())
        XCTAssertEqual(volResult.errorCode, ServiceErrorCode.novol)
        XCTAssertTrue(noVol.2.requests(matchingPath: "/me/player/volume").isEmpty)

        // supports_volume=false but a real volume_percent exists: try vol once and let
        // Spotify be the authority instead of rejecting it locally.
        var volumeOnlyCurrent = 55
        let volumeOnly = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/volume") {
                volumeOnlyCurrent = Int(queryValues(request.url)["volume_percent"] ?? "") ?? volumeOnlyCurrent
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": volumeOnlyCurrent, "supports_volume": false]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON(volume: 55, supportsVolume: false))
            }
            if request.url.path.hasSuffix("/me/library/contains") { return makeJSONResponse([false]) }
            return emptyResponse()
        }
        seedValidTokens(volumeOnly.3)
        let ctxVolumeOnly = { makeContext(clock: volumeOnly.6.clock, deadlineMillis: 7000) }
        _ = await volumeOnly.0.handle(request("enter"), context: ctxVolumeOnly())
        let volumeOnlyResult = await volumeOnly.0.handle(request("vol", args: ["v": 50], cid: "cmd00024"), context: ctxVolumeOnly())
        XCTAssertTrue(volumeOnlyResult.isSuccess)
        XCTAssertEqual(queryValues(volumeOnly.2.requests(matchingPath: "/me/player/volume").last!.url)["volume_percent"], "50")
        _ = requestsLog; _ = budget; _ = disallowPause
    }

    func testVolumeDisallowMapsToNovolAndLatchesPerDevice() async {
        var volumeWrites = 0
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev123", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": 40, "supports_volume": true],
                    ["id": "dev456", "name": "Speaker", "type": "Speaker", "is_active": false,
                     "is_restricted": false, "volume_percent": 70, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/volume") {
                volumeWrites += 1
                return errorResponse(status: 403, reason: "VOLUME_CONTROL_DISALLOW",
                                     message: "Cannot control volume")
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON())
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse()
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        // Capability and displayed volume come from the same device as the write target.
        let state = await service.handle(request("volstate", args: ["d": "dev123"], cid: nil), context: ctx())
        XCTAssertTrue(state.isSuccess)
        XCTAssertEqual(state.data?["xp"] as? Int, 1)
        XCTAssertEqual(state.data?["vo"] as? Int, 40)
        XCTAssertEqual(state.data?["la"] as? Int, 0)
        XCTAssertEqual(state.data?["di"] as? String, "dev123")

        // The endpoint's 403 maps to novol (not a generic api error).
        let first = await service.handle(request("vol", args: ["v": 50, "d": "dev123"], cid: "volcmd01"), context: ctx())
        XCTAssertEqual(first.errorCode, ServiceErrorCode.novol)
        XCTAssertEqual(volumeWrites, 1)

        // Latched: no further network write for this device.
        let second = await service.handle(request("vol", args: ["v": 55, "d": "dev123"], cid: "volcmd02"), context: ctx())
        XCTAssertEqual(second.errorCode, ServiceErrorCode.novol)
        XCTAssertEqual(volumeWrites, 1, "a rejected device must not be retried")

        let latched = await service.handle(request("volstate", args: ["d": "dev123"], cid: nil), context: ctx())
        XCTAssertEqual(latched.data?["xp"] as? Int, 0)
        XCTAssertEqual(latched.data?["la"] as? Int, 1)

        // Another Connect device is unaffected by the iPhone's rejection.
        let other = await service.handle(request("volstate", args: ["d": "dev456"], cid: nil), context: ctx())
        XCTAssertEqual(other.data?["xp"] as? Int, 1)
        XCTAssertEqual(other.data?["vo"] as? Int, 70)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/volume").count, 1)
    }

    func testSelectedDeviceBWhileAActiveUsesBForCapabilityWriteAndReadback() async {
        var bVolume = 35
        var writes: [(id: String?, value: Int)] = []
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "devA", "name": "Phone A", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": -1, "supports_volume": false],
                    ["id": "devB", "name": "Speaker B", "type": "Speaker", "is_active": false,
                     "is_restricted": false, "volume_percent": bVolume, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/volume") {
                let query = queryValues(request.url)
                let value = Int(query["volume_percent"] ?? "") ?? -1
                writes.append((query["device_id"], value))
                bVolume = value
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player") {
                // Active A's playback snapshot has no usable volume; it must not be used for B.
                return makeJSONResponse(playbackJSON(volume: -1, supportsVolume: false))
            }
            if request.url.path.hasSuffix("/me/library/contains") { return makeJSONResponse([false]) }
            return emptyResponse()
        }
        let (service, _, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
        _ = await service.handle(request("enter"), context: ctx())

        let stateB = await service.handle(request("volstate", args: ["d": "devB"], cid: nil), context: ctx())
        XCTAssertEqual(stateB.data?["di"] as? String, "devB")
        XCTAssertEqual(stateB.data?["vo"] as? Int, 35)
        XCTAssertEqual(stateB.data?["xp"] as? Int, 1)

        let writeB = await service.handle(request("vol", args: ["v": 41, "d": "devB"], cid: "volselb1"), context: ctx())
        XCTAssertTrue(writeB.isSuccess)
        XCTAssertEqual(writeB.data?["di"] as? String, "devB")
        XCTAssertEqual(writeB.data?["vo"] as? Int, 41)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.id, "devB")
        XCTAssertEqual(writes.first?.value, 41)

        // Auto resolves active A and reports/uses A's own capability, not B's or a snapshot.
        let stateA = await service.handle(request("volstate", args: [:], cid: nil), context: ctx())
        XCTAssertEqual(stateA.data?["di"] as? String, "devA")
        XCTAssertEqual(stateA.data?["xp"] as? Int, 0)
        let writeA = await service.handle(request("vol", args: ["v": 50], cid: "volsela1"), context: ctx())
        XCTAssertEqual(writeA.errorCode, ServiceErrorCode.novol)
        XCTAssertEqual(writes.count, 1)
    }

    func testVolumeRejectsMissingOrInvalidResolvedIDsBeforePut() async {
        for badID in ["", "bad id", String(repeating: "x", count: 201)] {
            var volumeWrites = 0
            let fixture = makeServiceFixture { request in
                if request.url.path.hasSuffix("/me/player/devices") {
                    return makeJSONResponse(["devices": [
                        ["id": badID, "name": "Broken", "type": "Speaker", "is_active": true,
                         "is_restricted": false, "volume_percent": 50, "supports_volume": true]
                    ]])
                }
                if request.url.path.hasSuffix("/me/player/volume") {
                    volumeWrites += 1
                    return emptyResponse(status: 204)
                }
                return emptyResponse()
            }
            let (service, _, _, store, _, _, clock) = fixture
            seedValidTokens(store)
            let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
            let state = await service.handle(request("volstate", args: [:], cid: nil), context: ctx())
            XCTAssertEqual(state.errorCode, ServiceErrorCode.nodevice)
            let write = await service.handle(request("vol", args: ["v": 50], cid: "volbadid1"), context: ctx())
            XCTAssertEqual(write.errorCode, ServiceErrorCode.nodevice)
            XCTAssertEqual(volumeWrites, 0, "invalid resolved device id must be rejected before PUT")
        }
    }

    func testVolumePreservesLongValidDeviceIDAcrossStateWriteAndReadback() async {
        let longID = "dev:" + String(repeating: "A-b_", count: 35)
        XCTAssertTrue(SpotifyConfig.isValidDeviceID(longID))
        XCTAssertGreaterThan(longID.utf8.count, 64)
        var deviceVolume = 30
        var writtenIDs: [String] = []
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": longID, "name": "Long Speaker", "type": "Speaker", "is_active": true,
                     "is_restricted": false, "volume_percent": deviceVolume, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/volume") {
                let query = queryValues(request.url)
                writtenIDs.append(query["device_id"] ?? "")
                deviceVolume = Int(query["volume_percent"] ?? "") ?? deviceVolume
                return emptyResponse(status: 204)
            }
            return emptyResponse()
        }
        let (service, _, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let state = await service.handle(request("volstate", args: ["d": longID], cid: nil), context: ctx())
        XCTAssertEqual(state.data?["di"] as? String, longID)
        let write = await service.handle(request("vol", args: ["v": 36, "d": longID], cid: "vollong1"), context: ctx())
        XCTAssertTrue(write.isSuccess)
        XCTAssertEqual(writtenIDs, [longID])
        XCTAssertEqual(write.data?["di"] as? String, longID, "readback must keep the exact id")
        XCTAssertEqual(write.data?["vo"] as? Int, 36)
    }

    func testAcceptedPutWithUnavailableReadbackReturnsUnverifiedWithoutRepeatPut() async {
        var devicesCalls = 0
        var volumeWrites = 0
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                devicesCalls += 1
                if devicesCalls == 1 {
                    return makeJSONResponse(["devices": [
                        ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                         "is_restricted": false, "volume_percent": 40, "supports_volume": true]
                    ]])
                }
                // Accepted PUT, but the readback list has no volume for this device yet.
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": -1, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/volume") {
                volumeWrites += 1
                return emptyResponse(status: 204)
            }
            return emptyResponse()
        }
        let (service, _, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let write = await service.handle(request("vol", args: ["v": 46, "d": "dev1"], cid: "volunver1"), context: ctx())
        XCTAssertTrue(write.isSuccess, "accepted PUT must not become a failed command")
        XCTAssertEqual(write.data?["uv"] as? Int, 1)
        XCTAssertEqual(write.data?["vo"] as? Int, -1)
        XCTAssertEqual(write.data?["rq"] as? Int, 46)
        XCTAssertEqual(write.data?["di"] as? String, "dev1")
        XCTAssertEqual(volumeWrites, 1)

        // Refreshing the same device is read-only and must not repeat the PUT.
        let refresh = await service.handle(request("volstate", args: ["d": "dev1"], cid: nil), context: ctx())
        XCTAssertEqual(refresh.data?["di"] as? String, "dev1")
        XCTAssertEqual(refresh.data?["vo"] as? Int, -1)
        XCTAssertEqual(refresh.data?["xp"] as? Int, 1)
        XCTAssertEqual(volumeWrites, 1)

        // A readback fetch error after an accepted PUT is also unverified, not a failed write.
        var calls = 0
        let failing = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                calls += 1
                if calls == 1 {
                    return makeJSONResponse(["devices": [
                        ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                         "is_restricted": false, "volume_percent": 40, "supports_volume": true]
                    ]])
                }
                return errorResponse(status: 500)
            }
            if request.url.path.hasSuffix("/me/player/volume") { return emptyResponse(status: 204) }
            return emptyResponse()
        }
        seedValidTokens(failing.3)
        let fctx = { makeContext(clock: failing.6.clock, deadlineMillis: 7000) }
        let unverified = await failing.0.handle(request("vol", args: ["v": 46, "d": "dev1"], cid: "volunver2"), context: fctx())
        XCTAssertTrue(unverified.isSuccess)
        XCTAssertEqual(unverified.data?["uv"] as? Int, 1)
        XCTAssertEqual(unverified.data?["di"] as? String, "dev1")
    }

    func testVolumeLatchSurvivesReopenAndClearsOnSignOut() async {
        var allowWrite = false
        var volumeWrites = 0
        var deviceVolume = 40
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": deviceVolume, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/volume") {
                volumeWrites += 1
                if allowWrite {
                    deviceVolume = Int(queryValues(request.url)["volume_percent"] ?? "") ?? deviceVolume
                    return emptyResponse(status: 204)
                }
                return errorResponse(status: 403, reason: "VOLUME_CONTROL_DISALLOW",
                                     message: "Cannot control volume")
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON(volume: deviceVolume))
            }
            if request.url.path.hasSuffix("/me/library/contains") { return makeJSONResponse([false]) }
            return emptyResponse()
        }
        let (service, auth, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let firstCtx = { makeContext(clock: clock.clock, deadlineMillis: 7000, sid: "sessionone") }
        let reopenCtx = { makeContext(clock: clock.clock, deadlineMillis: 7000, sid: "sessiontwo") }

        let initial = await service.handle(request("volstate", args: ["d": "dev1"], cid: nil, sid: "sessionone"), context: firstCtx())
        XCTAssertEqual(initial.data?["la"] as? Int, 0)
        let rejected = await service.handle(request("vol", args: ["v": 50, "d": "dev1"], cid: "volreject1", sid: "sessionone"), context: firstCtx())
        XCTAssertEqual(rejected.errorCode, ServiceErrorCode.novol)
        XCTAssertEqual(volumeWrites, 1)

        // Page reopen rotates some state, but the phone latch stays for this device.
        let reopened = await service.handle(request("volstate", args: ["d": "dev1"], cid: nil, sid: "sessiontwo"), context: reopenCtx())
        XCTAssertEqual(reopened.data?["la"] as? Int, 1)
        XCTAssertEqual(reopened.data?["xp"] as? Int, 0)
        let retry = await service.handle(request("vol", args: ["v": 55, "d": "dev1"], cid: "volreject2", sid: "sessiontwo"), context: reopenCtx())
        XCTAssertEqual(retry.errorCode, ServiceErrorCode.novol)
        XCTAssertEqual(volumeWrites, 1, "reopen must not retry a latched device")

        // Sign-out/auth reset clears the latch.
        auth.signOut()
        seedValidTokens(store)
        allowWrite = true
        let resetCtx = { makeContext(clock: clock.clock, deadlineMillis: 7000, sid: "sessionthree") }
        let afterReset = await service.handle(request("volstate", args: ["d": "dev1"], cid: nil, sid: "sessionthree"), context: resetCtx())
        XCTAssertEqual(afterReset.data?["la"] as? Int, 0)
        XCTAssertEqual(afterReset.data?["xp"] as? Int, 1)
        let allowed = await service.handle(request("vol", args: ["v": 55, "d": "dev1"], cid: "volreject3", sid: "sessionthree"), context: resetCtx())
        XCTAssertTrue(allowed.isSuccess)
        XCTAssertEqual(volumeWrites, 2)
        XCTAssertEqual(allowed.data?["vo"] as? Int, 55)
    }

    func testVolumeStateWithoutActiveDeviceFailsCleanly() async {
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev123", "name": "iPhone", "type": "Smartphone", "is_active": false,
                     "is_restricted": false, "volume_percent": 40, "supports_volume": true]
                ]])
            }
            return emptyResponse()
        }
        let (service, _, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
        let none = await service.handle(request("volstate", args: [:], cid: nil), context: ctx())
        XCTAssertEqual(none.errorCode, ServiceErrorCode.nodevice)
        let missing = await service.handle(request("volstate", args: ["d": "dev999"], cid: nil), context: ctx())
        XCTAssertEqual(missing.errorCode, ServiceErrorCode.nodevice)
    }

    func testSelectedDeviceIDResumeAlbumContextAndRestrictedDeviceFlag() async {
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev123", "name": "iPhone", "type": "Smartphone", "is_active": true,
                     "is_restricted": false, "volume_percent": 55, "supports_volume": true],
                    ["id": "restricted9", "name": "Restricted", "type": "Speaker", "is_active": false,
                     "is_restricted": true, "volume_percent": 20, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON(isPlaying: false))
            }
            if request.url.containsPlayerCommand {
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (service, _, transport, _, _, _, clock) = fixture
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
        let entered = await service.handle(request("enter", cid: nil), context: ctx())
        XCTAssertTrue(entered.isSuccess)

        // Resume with an explicit device_id: no body, query carries device_id.
        let resume = await service.handle(request("play", args: ["d": "dev123"], cid: "devcmd01"), context: ctx())
        XCTAssertTrue(resume.isSuccess)
        let resumeReq = transport.requests(matchingPath: "/me/player/play").last!
        XCTAssertNil(resumeReq.body)
        XCTAssertEqual(queryValues(resumeReq.url)["device_id"], "dev123")
        XCTAssertTrue(resumeReq.url.absoluteString.contains("device_id=dev123"))

        // Album context + offset + device_id (used by Library saved albums/1.0.6).
        let album = await service.handle(request("play", args: ["c": "spotify:album:album1", "off": 2, "d": "dev123"], cid: "devcmd02"), context: ctx())
        XCTAssertTrue(album.isSuccess)
        let albumReq = transport.requests(matchingPath: "/me/player/play").last!
        let albumBody = (try? JSONSerialization.jsonObject(with: albumReq.body ?? Data())) as? [String: Any]
        XCTAssertEqual(albumBody?["context_uri"] as? String, "spotify:album:album1")
        XCTAssertEqual((albumBody?["offset"] as? [String: Any])?["position"] as? Int, 2)
        XCTAssertEqual(queryValues(albumReq.url)["device_id"], "dev123")

        // Other player controls also propagate the selected device_id.
        let pause = await service.handle(request("pause", args: ["d": "dev123"], cid: "devcmd03"), context: ctx())
        XCTAssertTrue(pause.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/pause").last!.url)["device_id"], "dev123")
        let next = await service.handle(request("next", args: ["d": "dev123"], cid: "devcmd04"), context: ctx())
        XCTAssertTrue(next.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/next").last!.url)["device_id"], "dev123")
        let prev = await service.handle(request("prev", args: ["d": "dev123"], cid: "devcmd05"), context: ctx())
        XCTAssertTrue(prev.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/previous").last!.url)["device_id"], "dev123")
        let seek = await service.handle(request("seek", args: ["p": 1000, "d": "dev123"], cid: "devcmd06"), context: ctx())
        XCTAssertTrue(seek.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/seek").last!.url)["device_id"], "dev123")
        let vol = await service.handle(request("vol", args: ["v": 40, "d": "dev123"], cid: "devcmd07"), context: ctx())
        XCTAssertTrue(vol.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/volume").last!.url)["device_id"], "dev123")
        let shuffle = await service.handle(request("shuffle", args: ["on": 1, "d": "dev123"], cid: "devcmd08"), context: ctx())
        XCTAssertTrue(shuffle.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/shuffle").last!.url)["device_id"], "dev123")
        let repeatMode = await service.handle(request("repeat", args: ["m": "off", "d": "dev123"], cid: "devcmd09"), context: ctx())
        XCTAssertTrue(repeatMode.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/repeat").last!.url)["device_id"], "dev123")
        let playpl = await service.handle(request("playpl", args: ["u": "spotify:playlist:pl1", "off": 1, "d": "dev123"], cid: "devcmd10"), context: ctx())
        XCTAssertTrue(playpl.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/play").last!.url)["device_id"], "dev123")

        // Invalid device IDs are rejected without network calls; off without context is rejected.
        let before = transport.requests.count
        let badDevice = await service.handle(request("play", args: ["d": "bad device"], cid: "devcmd11"), context: ctx())
        XCTAssertEqual(badDevice.errorCode, .bad)
        let tooLong = await service.handle(request("play", args: ["d": String(repeating: "a", count: 201)], cid: "devcmd12"), context: ctx())
        XCTAssertEqual(tooLong.errorCode, .bad)
        let badOff = await service.handle(request("play", args: ["u": "spotify:track:abc", "off": 2], cid: "devcmd13"), context: ctx())
        XCTAssertEqual(badOff.errorCode, .bad)
        XCTAssertEqual(transport.requests.count, before)

        // Devices page exposes restricted flag so the watch only offers controllable devices.
        let devices = await service.handle(request("devices", cid: nil), context: ctx())
        XCTAssertTrue(devices.isSuccess)
        let ds = devices.data?["ds"] as? [[String: Any]]
        XCTAssertEqual(ds?[0]["i"] as? String, "dev123")
        XCTAssertEqual(ds?[0]["r"] as? Int, 0)
        XCTAssertEqual(ds?[1]["r"] as? Int, 1)
        XCTAssertTrue(SpotifyConfig.isValidDeviceID("dev-A_1:2"))
        XCTAssertFalse(SpotifyConfig.isValidDeviceID(""))
        XCTAssertFalse(SpotifyConfig.isValidDeviceID("has space"))
    }

    func testNoActiveDeviceRecoveryTransfersPlaybackAndReplaysExactSelectionOnce() async {
        var playAttempts = 0
        var devicePolls = 0
        var transferBodies: [[String: Any]] = []
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/play") {
                playAttempts += 1
                if playAttempts == 1 {
                    return errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE", message: "No active device")
                }
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                devicePolls += 1
                return makeJSONResponse(["devices": [
                    ["id": "dev123", "name": "iPhone", "type": "Smartphone",
                     "is_active": devicePolls > 1, "is_restricted": false]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") && request.method == "PUT" {
                let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
                transferBodies.append(body)
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON())
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse()
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let host = RecordingServiceHost()
        let suite = "SpotifyRecovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = ServiceRegistry(services: [service], defaults: defaults)
        service.attach(host: host, registry: registry)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let result = await service.handle(request("play",
                                                 args: ["u": "spotify:track:abc123", "d": "dev123"],
                                                 cid: "recover01"), context: ctx())
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(playAttempts, 2, "the exact selection is retried once after activation")
        let plays = transport.requests(matchingPath: "/me/player/play")
        XCTAssertEqual(plays.count, 2)
        for play in plays {
            XCTAssertEqual(queryValues(play.url)["device_id"], "dev123")
            let body = (try? JSONSerialization.jsonObject(with: play.body ?? Data())) as? [String: Any]
            XCTAssertEqual(body?["uris"] as? [String], ["spotify:track:abc123"])
        }
        XCTAssertEqual(transferBodies.count, 1, "Transfer Playback is called once")
        XCTAssertEqual((transferBodies.first?["device_ids"] as? [String]), ["dev123"])
        XCTAssertEqual(transferBodies.first?["play"] as? Bool, false)
        XCTAssertTrue(host.lines.contains { $0.contains("status=404 reason=NO_ACTIVE_DEVICE") })
        XCTAssertTrue(host.lines.contains { $0.contains("device=iPhone controllable=1 active=0") })
        XCTAssertTrue(host.lines.contains { $0.contains("transfer=ok device=iPhone play=0") })
        XCTAssertTrue(host.lines.contains { $0.contains("active=1 device=iPhone") })
        XCTAssertTrue(host.lines.contains { $0.contains("retry=ok device=iPhone") })
        XCTAssertGreaterThanOrEqual(devicePolls, 2)
    }

    func testNoActiveDeviceRecoveryStopsBeforeTransferWhenSelectedDeviceIsRestricted() async {
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/play") {
                return errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE", message: "No active device")
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev123", "name": "iPhone", "type": "Smartphone",
                     "is_active": false, "is_restricted": true]
                ]])
            }
            return emptyResponse()
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let host = RecordingServiceHost()
        let suite = "SpotifyRecovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = ServiceRegistry(services: [service], defaults: defaults)
        service.attach(host: host, registry: registry)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let result = await service.handle(request("play",
                                                 args: ["u": "spotify:track:abc123", "d": "dev123"],
                                                 cid: "recover02"), context: ctx())
        XCTAssertEqual(result.errorCode, .nodevice)
        XCTAssertTrue(transport.requests(matchingPath: "/me/player/play").count == 1)
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasSuffix("/me/player") && $0.method == "PUT" }.count, 0)
        XCTAssertTrue(host.lines.contains { $0.contains("device=iPhone controllable=0 active=0") })
        XCTAssertTrue(host.lines.contains { $0.contains("recovery stopped: device_not_controllable device=iPhone") })
    }

    func testNoActiveDeviceRecoveryStopsWhenDeviceListCannotBeRead() async {
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player/play") {
                return errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE", message: "No active device")
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                return errorResponse(status: 500)
            }
            return emptyResponse()
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let host = RecordingServiceHost()
        let suite = "SpotifyRecovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = ServiceRegistry(services: [service], defaults: defaults)
        service.attach(host: host, registry: registry)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let result = await service.handle(request("play",
                                                 args: ["u": "spotify:track:abc123", "d": "dev123"],
                                                 cid: "recover03"), context: ctx())
        XCTAssertEqual(result.errorCode, .api)
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/play").count, 1)
        XCTAssertTrue(host.lines.contains { $0.contains("recovery stopped: devices_failed status=500 reason=SERVER_ERROR") })
    }

    func testCommandPostFetchFailureReturnsStaleOkAndNoMutationRetry() async {
        var playbackCount = 0
        var mutationCount = 0
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") {
                playbackCount += 1
                if playbackCount == 1 { return makeJSONResponse(playbackJSON()) }
                throw SpotifyAPIError.network
            }
            if request.url.containsPlayerCommand {
                mutationCount += 1
                return emptyResponse(status: 204)
            }
            return emptyResponse()
        }
        let (service, _, _, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }
        _ = await service.handle(request("enter"), context: ctx())
        let result = await service.handle(request("pause", cid: "cmd00001"), context: ctx())
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(snapshotData(result)?["st"] as? Int, 1)
        XCTAssertEqual(snapshotData(result)?["nx"] as? Int, 0)
        XCTAssertEqual(mutationCount, 1)
        XCTAssertEqual(playbackCount, 2)

        // Mutation failure returns error and is not retried by the service.
        var failedMutations = 0
        let failing = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") { return makeJSONResponse(playbackJSON()) }
            if request.url.containsPlayerCommand {
                failedMutations += 1
                return errorResponse(status: 500)
            }
            return emptyResponse()
        }
        seedValidTokens(failing.3)
        let failCtx = { makeContext(clock: failing.6.clock, deadlineMillis: 7000) }
        _ = await failing.0.handle(request("enter"), context: failCtx())
        let failed = await failing.0.handle(request("next", cid: "cmd00002"), context: failCtx())
        XCTAssertEqual(failed.errorCode, .api)
        XCTAssertEqual(failedMutations, 1)
    }

    func testPlaylistsDevicesAndEditorial404Separation() async {
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/playlists") {
                let offset = Int(queryValues(request.url)["offset"] ?? "0") ?? 0
                XCTAssertEqual(queryValues(request.url)["limit"], "8")
                if offset == 0 {
                    return makeJSONResponse([
                        "items": [["id": "pl1", "name": "Road Trip"], ["id": "pl2", "name": "🎵 Focus 名"]],
                        "next": "https://api.spotify.com/v1/me/playlists?offset=8&limit=8",
                        "total": 20
                    ])
                }
            }
            if request.url.path.hasSuffix("/playlists/pl1/items") {
                XCTAssertEqual(queryValues(request.url)["limit"], "4")
                XCTAssertEqual(queryValues(request.url)["offset"], "0")
                return makeJSONResponse([
                    "items": [
                        ["item": ["id": "t1", "name": "Song 1", "duration_ms": 1000, "type": "track", "artists": [["name": "A1"]], "is_local": false]],
                        ["track": ["id": "t2", "name": "Old Shape", "duration_ms": 1000, "type": "track", "artists": [["name": "A2"]], "is_local": false]],
                        ["item": ["id": "t3", "name": "Local File", "duration_ms": 1000, "type": "track", "artists": [["name": "A3"]], "is_local": true]],
                        ["item": NSNull()]
                    ],
                    "next": nil,
                    "total": 4
                ])
            }
            if request.url.path.hasSuffix("/playlists/editorial/items") {
                return errorResponse(status: 404, message: "Not found")
            }
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "d1", "name": "iPhone", "type": "Smartphone", "is_active": true],
                    ["id": "d2", "name": "Living Room", "type": "Speaker", "is_active": false],
                    ["id": "d3", "name": "D3", "type": "Speaker", "is_active": false],
                    ["id": "d4", "name": "D4", "type": "Speaker", "is_active": false],
                    ["id": "d5", "name": "D5", "type": "Speaker", "is_active": false],
                    ["id": "d6", "name": "D6", "type": "Speaker", "is_active": false]
                ]])
            }
            if request.url.path.hasSuffix("/me/player/play") {
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON())
            }
            return emptyResponse()
        }
        let (service, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 6000) }

        let pls = await service.handle(request("pls", args: ["off": 0], cid: nil), context: ctx())
        XCTAssertTrue(pls.isSuccess)
        let it = pls.data?["it"] as? [[String: Any]]
        XCTAssertEqual(it?.count, 2)
        XCTAssertEqual(it?[0]["i"] as? String, "pl1")
        XCTAssertEqual(pls.data?["mr"] as? Int, 1)
        XCTAssertEqual(pls.data?["off"] as? Int, 0)

        let pli = await service.handle(request("pli", args: ["id": "pl1", "off": 0], cid: nil), context: ctx())
        XCTAssertTrue(pli.isSuccess)
        let tracks = pli.data?["it"] as? [[String: Any]]
        XCTAssertEqual(tracks?.count, 4)
        XCTAssertEqual(tracks?[0]["i"] as? String, "t1")
        XCTAssertEqual(tracks?[0]["a"] as? String, "A1")
        XCTAssertEqual(tracks?[1]["n"] as? String, "Old Shape")
        XCTAssertEqual(tracks?[2]["i"] as? String, "")
        XCTAssertEqual(tracks?[3]["n"] as? String, "Unavailable")
        XCTAssertEqual(pli.data?["mr"] as? Int, 0)
        let frame = ProtocolCodec.responseData(svc: "sp", sid: "sessionone", id: 99, payload: pli)
        XCTAssertLessThanOrEqual(frame!.count, 1000)

        // Editorial playlist items 404 is a friendly API error for browsing, but playpl is independent.
        let editorial = await service.handle(request("pli", args: ["id": "editorial"], cid: nil), context: ctx())
        XCTAssertEqual(editorial.errorCode, .api)
        let playEditorial = await service.handle(request("playpl", args: ["u": "spotify:playlist:editorial"], cid: "cmd00001"), context: ctx())
        XCTAssertTrue(playEditorial.isSuccess)
        XCTAssertTrue(transport.requests.contains { $0.url.path.hasSuffix("/me/player/play") })

        let devices = await service.handle(request("devices", cid: nil), context: ctx())
        XCTAssertTrue(devices.isSuccess)
        let ds = devices.data?["ds"] as? [[String: Any]]
        XCTAssertEqual(ds?.count, 5)
        XCTAssertEqual(ds?[0]["n"] as? String, "iPhone")
        XCTAssertEqual(ds?[0]["a"] as? Int, 1)
        XCTAssertEqual(devices.data?["mr"] as? Int, 1)

        let badId = await service.handle(request("pli", args: ["id": "bad/id"], cid: nil), context: ctx())
        XCTAssertEqual(badId.errorCode, .bad)
        let badOff = await service.handle(request("pls", args: ["off": -1], cid: nil), context: ctx())
        XCTAssertEqual(badOff.errorCode, .bad)
    }

    func testLibraryLikedSongsSavedAlbumsAndAlbumTracks() async {
        let longAlbumName = String(repeating: "名", count: 40)
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/tracks") {
                let offset = Int(queryValues(request.url)["offset"] ?? "0") ?? 0
                XCTAssertEqual(queryValues(request.url)["limit"], "4")
                if offset == 0 {
                    return makeJSONResponse([
                        "items": [
                            ["track": ["id": "t1", "name": "Liked One", "artists": [["name": "Artist A"]], "is_local": false]],
                            ["track": ["id": "t2", "name": longAlbumName, "artists": [["name": "Artist B"], ["name": "Artist C"]], "is_local": false]],
                            ["track": ["id": "local1", "name": "Local Song", "artists": [["name": "Artist L"]], "is_local": true]],
                            ["track": NSNull()]
                        ],
                        "next": "https://api.spotify.com/v1/me/tracks?offset=8&limit=8",
                        "total": 12
                    ])
                }
                return makeJSONResponse(["items": [], "next": nil, "total": 12])
            }
            if request.url.path.hasSuffix("/me/albums") {
                let offset = Int(queryValues(request.url)["offset"] ?? "0") ?? 0
                XCTAssertEqual(queryValues(request.url)["limit"], "8")
                if offset == 0 {
                    return makeJSONResponse([
                        "items": [
                            ["album": ["id": "alb1", "name": "Saved Album", "artists": [["name": "Album Artist"]]]],
                            ["album": ["id": "alb2", "name": longAlbumName, "artists": [["name": "Artist 2"]]]]
                        ],
                        "next": nil,
                        "total": 2
                    ])
                }
            }
            if request.url.path.hasSuffix("/albums/alb1/tracks") {
                let offset = Int(queryValues(request.url)["offset"] ?? "0") ?? 0
                XCTAssertEqual(queryValues(request.url)["limit"], "4")
                if offset == 0 {
                    return makeJSONResponse([
                        "items": [
                            ["id": "track1", "name": "Track One", "artists": [["name": "Album Artist"]], "is_local": false],
                            ["id": "track2", "name": longAlbumName, "artists": [["name": "Album Artist"]], "is_local": false],
                            ["id": "", "name": "Ghost", "artists": [], "is_local": true]
                        ],
                        "next": "https://api.spotify.com/v1/albums/alb1/tracks?offset=8&limit=8",
                        "total": 11
                    ])
                }
                return makeJSONResponse(["items": [], "next": nil, "total": 11])
            }
            if request.url.path.hasSuffix("/albums/missing/tracks") {
                return errorResponse(status: 404, message: "Not found")
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJSON())
            }
            if request.url.containsPlayerCommand {
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (service, _, transport, _, _, _, clock) = fixture
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 7000) }

        let liked = await service.handle(request("liked", args: ["off": 0], cid: nil), context: ctx())
        XCTAssertTrue(liked.isSuccess)
        let likedRows = liked.data?["it"] as? [[String: Any]]
        XCTAssertEqual(likedRows?.count, 4)
        XCTAssertEqual(likedRows?[0]["i"] as? String, "t1")
        XCTAssertEqual(likedRows?[0]["n"] as? String, "Liked One")
        XCTAssertEqual(likedRows?[0]["a"] as? String, "Artist A")
        XCTAssertEqual(likedRows?[1]["a"] as? String, "Artist B, Artist C")
        XCTAssertEqual(likedRows?[2]["i"] as? String, "")
        XCTAssertEqual(likedRows?[3]["n"] as? String, "Unavailable")
        XCTAssertEqual(liked.data?["mr"] as? Int, 1)
        XCTAssertEqual(liked.data?["off"] as? Int, 0)
        let likedFrame = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: liked)
        XCTAssertLessThanOrEqual(likedFrame!.count, 1000)

        let likedPage2 = await service.handle(request("liked", args: ["off": 4], cid: nil), context: ctx())
        XCTAssertTrue(likedPage2.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/tracks").last!.url)["offset"], "4")
        XCTAssertEqual(likedPage2.data?["mr"] as? Int, 0)

        let albums = await service.handle(request("albs", args: ["off": 0], cid: nil), context: ctx())
        XCTAssertTrue(albums.isSuccess)
        let albumRows = albums.data?["it"] as? [[String: Any]]
        XCTAssertEqual(albumRows?.count, 2)
        XCTAssertEqual(albumRows?[0]["i"] as? String, "alb1")
        XCTAssertEqual(albumRows?[0]["n"] as? String, "Saved Album")
        XCTAssertEqual(albumRows?[0]["a"] as? String, "Album Artist")
        XCTAssertEqual(albums.data?["mr"] as? Int, 0)

        let albumTracks = await service.handle(request("albi", args: ["id": "alb1", "off": 0], cid: nil), context: ctx())
        XCTAssertTrue(albumTracks.isSuccess)
        let trackRows = albumTracks.data?["it"] as? [[String: Any]]
        XCTAssertEqual(trackRows?.count, 3)
        XCTAssertEqual(trackRows?[0]["i"] as? String, "track1")
        XCTAssertEqual(trackRows?[0]["n"] as? String, "Track One")
        XCTAssertEqual(trackRows?[0]["a"] as? String, "Album Artist")
        XCTAssertEqual(trackRows?[2]["i"] as? String, "")
        XCTAssertEqual(albumTracks.data?["mr"] as? Int, 1)
        let albumFrame = ProtocolCodec.responseData(svc: "sp", sid: "123456789012", id: 32767, payload: albumTracks)
        XCTAssertLessThanOrEqual(albumFrame!.count, 1000)

        let albumPage2 = await service.handle(request("albi", args: ["id": "alb1", "off": 4], cid: nil), context: ctx())
        XCTAssertTrue(albumPage2.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/albums/alb1/tracks").last!.url)["offset"], "4")
        XCTAssertEqual(albumPage2.data?["mr"] as? Int, 0)

        // Play liked song and album from selected track using device_id; browsing errors stay mapped.
        let likedPlay = await service.handle(request("play", args: ["u": "spotify:track:t1", "d": "dev123"], cid: "libcmd01"), context: ctx())
        XCTAssertTrue(likedPlay.isSuccess)
        XCTAssertEqual(queryValues(transport.requests(matchingPath: "/me/player/play").last!.url)["device_id"], "dev123")
        let likedBody = (try? JSONSerialization.jsonObject(with: transport.requests(matchingPath: "/me/player/play").last!.body ?? Data())) as? [String: Any]
        XCTAssertEqual((likedBody?["uris"] as? [String])?.first, "spotify:track:t1")

        let albumPlay = await service.handle(request("play", args: ["c": "spotify:album:alb1", "off": 2, "d": "dev123"], cid: "libcmd02"), context: ctx())
        XCTAssertTrue(albumPlay.isSuccess)
        let albumBody = (try? JSONSerialization.jsonObject(with: transport.requests(matchingPath: "/me/player/play").last!.body ?? Data())) as? [String: Any]
        XCTAssertEqual(albumBody?["context_uri"] as? String, "spotify:album:alb1")
        XCTAssertEqual((albumBody?["offset"] as? [String: Any])?["position"] as? Int, 2)

        let missing = await service.handle(request("albi", args: ["id": "missing", "off": 0], cid: nil), context: ctx())
        XCTAssertEqual(missing.errorCode, .api)
        let badId = await service.handle(request("albi", args: ["id": "bad/id"], cid: nil), context: ctx())
        XCTAssertEqual(badId.errorCode, .bad)
        let badOff = await service.handle(request("liked", args: ["off": -1], cid: nil), context: ctx())
        XCTAssertEqual(badOff.errorCode, .bad)
        XCTAssertEqual(service.counters.likedRequests, 2)
        XCTAssertEqual(service.counters.albumRequests, 1)
        XCTAssertEqual(service.counters.albumTrackRequests, 3)
    }

    func testAuthOpSessionResetCountersAndSignOut() async {
        var fetches = 0
        var likedCalls = 0
        func handler(_ request: RecordedHTTPRequest) async throws -> SpotifyHTTPResponse {
            if request.url.path.hasSuffix("/me/player") {
                fetches += 1
                return makeJSONResponse(playbackJSON(progress: 1000 * fetches))
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                likedCalls += 1
                return makeJSONResponse([false])
            }
            return emptyResponse()
        }

        // Signed out -> auth op reports no tokens/reauth, no token material.
        let signedOutFixture = makeServiceFixture(handler: handler)
        let signedOutCtx = makeContext(clock: signedOutFixture.6.clock)
        let signedOut = await signedOutFixture.0.handle(request("auth", cid: nil), context: signedOutCtx)
        XCTAssertEqual(signedOut.data?["in"] as? Int, 0)
        XCTAssertEqual(signedOut.data?["reauth"] as? Int, 0)
        XCTAssertNil(signedOut.data?["access_token"])

        let fixture = makeServiceFixture(initialTokens: makeTokens(), handler: handler)
        let (service, auth, _, store, _, _, clock) = fixture
        let ctx = { makeContext(clock: clock.clock, deadlineMillis: 5000) }

        let signedIn = await service.handle(request("auth", cid: nil), context: ctx())
        XCTAssertEqual(signedIn.data?["in"] as? Int, 1)

        _ = await service.handle(request("enter", sid: "sessionone"), context: ctx())
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(likedCalls, 1)

        // New page session clears snapshot, tracker, liked cache -> fresh fetch + liked re-check.
        _ = await service.handle(request("enter", sid: "sessiontwo"), context: makeContext(clock: clock.clock, deadlineMillis: 5000, sid: "sessiontwo"))
        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(likedCalls, 2)

        // connectionLost clears cache; next enter refetches.
        service.connectionLost()
        _ = await service.handle(request("enter", sid: "sessionthree"), context: makeContext(clock: clock.clock, deadlineMillis: 5000, sid: "sessionthree"))
        XCTAssertEqual(fetches, 3)

        // Sign out clears tokens/cache and auth op reports signed out.
        auth.signOut()
        XCTAssertNil(store.load())
        let afterSignOut = await service.handle(request("auth", cid: nil), context: ctx())
        XCTAssertEqual(afterSignOut.data?["in"] as? Int, 0)
        XCTAssertEqual(service.statusText, "Not signed in")

        // Counters summary contains no token material.
        XCTAssertTrue(service.counters.totalStateFetches >= 3)
        XCTAssertTrue(service.counters.summary.contains("Fetches"))
        XCTAssertFalse(service.counters.summary.contains("ACCESS"))
        XCTAssertFalse(service.counters.summary.contains("REFRESH"))
    }
}

// MARK: - Router / registry / permission integration

@MainActor
final class SpotifyPlatformIntegrationTests: XCTestCase {
    func testRegistryPermissionGateAndCommandDedupeThroughRouter() async {
        var postNextCount = 0
        var playbackJson = playbackJSON()
        let clock = MutableClock()
        let config = SpotifyConfig(clientID: testClientID)
        let transport = MockTransport { request in
            if request.url.path.hasSuffix("/me/player/next") {
                postNextCount += 1
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playbackJson)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            if request.url.path.hasSuffix("/api/token") {
                return tokenResponse(access: "FRESH", refresh: "REFRESH")
            }
            return emptyResponse(status: 204)
        }
        let api = SpotifyAPIClient(config: config, transport: transport)
        let backend = InMemoryTokenBackend()
        let store = SpotifyTokenStore(backend: backend)
        let web = FakeWebAuth()
        let auth = SpotifyAuthManager(config: config, store: store, apiClient: api, webAuth: web,
                                      clock: clock.clock, wallNow: { 1_800_000_000 })
        let spotify = SpotifyService(config: config, auth: auth, api: api)
        seedValidTokens(store)

        let suite = "SpotifyPlatform." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let verifier = StubIdentityVerifier()
        let permissions = PermissionStore(defaults: defaults)
        let registry = ServiceRegistry(services: [EchoService(), spotify], defaults: defaults)
        let router = ServiceRouter(registry: registry, permissions: permissions, identityVerifier: verifier,
                                   clock: clock.clock, knownPackages: ["com.vesstra.watchplayer"])
        let outbound = RecorderOutbound()
        router.outbound = outbound

        XCTAssertEqual(spotify.access, .perApp)
        XCTAssertEqual(registry.service(id: "sp")?.displayName, "Spotify")
        XCTAssertTrue(spotify.mutatingOps.contains("next"))
        XCTAssertTrue(spotify.mutatingOps.contains("playpl"))

        func message(_ op: String, sid: String = "s1", id: Int = 1, args: [String: Any] = [:], cid: String? = nil) -> [String: Any] {
            var msg: [String: Any] = ["v": 1, "svc": "sp", "t": "req", "sid": sid, "id": id, "dl": 5000, "op": op, "a": args]
            if let cid { msg["cid"] = cid }
            return msg
        }

        // 1. Unverified identity fails closed even if a grant was manually present.
        let identity = VerifiedAppIdentity(package: "com.vesstra.watchplayer", certificateFingerprint: "CERTFP")
        permissions.setGrant(true, identity: identity, serviceID: "sp")
        _ = await router.handle(message("enter"), from: "com.vesstra.watchplayer", claimedFingerprint: nil)
        let firstReply = decodeReply(outbound.sent.last!.data)
        XCTAssertEqual(firstReply["ok"] as? Int, 0)
        XCTAssertEqual(firstReply["e"] as? String, "unverified")
        XCTAssertTrue(transport.requests.isEmpty)

        // 2. Verified identity without grant -> denied.
        verifier.statuses["com.vesstra.watchplayer"] = .verified(identity)
        permissions.setGrant(false, identity: identity, serviceID: "sp")
        _ = await router.handle(message("enter"), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        let denied = decodeReply(outbound.sent.last!.data)
        XCTAssertEqual(denied["e"] as? String, "denied")
        XCTAssertTrue(transport.requests.isEmpty)

        // 3. Verified + grant -> enter works with snapshot data.
        permissions.setGrant(true, identity: identity, serviceID: "sp")
        _ = await router.handle(message("enter"), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        let ok = decodeReply(outbound.sent.last!.data)
        XCTAssertEqual(ok["ok"] as? Int, 1)
        let data = ok["d"] as? [String: Any]
        XCTAssertEqual(data?["ti"] as? String, "Track One")
        XCTAssertEqual(data?["nx"] as? Int, 10_000)

        // 4. Global service disable -> disabled.
        registry.setEnabled(false, serviceID: "sp")
        _ = await router.handle(message("enter", id: 2), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(decodeReply(outbound.sent.last!.data)["e"] as? String, "disabled")
        registry.setEnabled(true, serviceID: "sp")

        // 5. Mutating command requires cid.
        _ = await router.handle(message("next", id: 3), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(decodeReply(outbound.sent.last!.data)["e"] as? String, "bad")
        XCTAssertEqual(postNextCount, 0)

        // 6. Duplicate cid returns cached response without executing next twice.
        _ = await router.handle(message("next", id: 4, cid: "cmdnext1"), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        let nextFirst = decodeReply(outbound.sent.last!.data)
        XCTAssertEqual(nextFirst["ok"] as? Int, 1)
        XCTAssertEqual(postNextCount, 1)
        let sentAfterFirst = outbound.sent.count
        _ = await router.handle(message("next", id: 5, cid: "cmdnext1"), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        let nextSecond = decodeReply(outbound.sent.last!.data)
        XCTAssertEqual(nextSecond["ok"] as? Int, 1)
        XCTAssertEqual(postNextCount, 1, "duplicate cid must not call Spotify next again")
        XCTAssertEqual(outbound.sent.count, sentAfterFirst + 1)

        // 7. Connection loss clears service snapshot cache; next enter fetches fresh state.
        let fetchesBefore = transport.requests(matchingPath: "/me/player").count
        router.connectionLost()
        _ = await router.handle(message("enter", sid: "s2", id: 6), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(transport.requests(matchingPath: "/me/player").count, fetchesBefore + 1)

        // 8. Refreshing state / playback data stays bounded.
        playbackJson = playbackJSON(title: String(repeating: "名", count: 100))
        _ = await router.handle(message("enter", sid: "s2", id: 7), from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertLessThanOrEqual(outbound.sent.last!.data.count, 1000)
    }
}

private func decodeReply(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

private extension URL {
    var containsPlayerCommand: Bool {
        path.contains("/me/player/")
    }
}
