import Foundation
import Combine
import CryptoKit

// Foreground interactive auth session boundary. The live implementation wraps
// ASWebAuthenticationSession (SpotifyWebAuthSession.swift, app target only); tests inject a fake.
@MainActor
protocol SpotifyWebAuthHandle: AnyObject {
    func cancel()
}

@MainActor
protocol SpotifyWebAuthenticating: AnyObject {
    @discardableResult
    func start(url: URL,
               callbackScheme: String,
               completion: @escaping @MainActor (URL?, Error?) -> Void) -> SpotifyWebAuthHandle?
}

enum SpotifyAuthState: Equatable {
    case signedOut
    case authorizing
    case signedIn
    case needsReauth
    case error(String)

    var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }
}

@MainActor
final class SpotifyAuthManager: ObservableObject {
    let config: SpotifyConfig
    let store: SpotifyTokenStore
    let apiClient: SpotifyAPIClient
    private let webAuth: SpotifyWebAuthenticating
    private let wallNow: () -> Int64
    private let clock: PlatformClock

    @Published private(set) var state: SpotifyAuthState
    @Published private(set) var lastError: String?
    @Published private(set) var refreshCount: Int = 0
    var onTokensCleared: (() -> Void)?

    private struct PendingSignIn {
        let verifier: String
        let state: String
    }

    private final class RefreshJob {
        var task: Task<Result<SpotifyTokens, SpotifyAPIError>, Never>?
        var completed = false
    }

    private var activeWebSession: SpotifyWebAuthHandle?
    private var pendingSignIn: PendingSignIn?
    private var refreshJob: RefreshJob?
    private var refreshWaiters = 0

    static let proactiveReauthAgeSeconds: Int64 = 170 * 24 * 60 * 60
    private static let verifierAlphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    init(config: SpotifyConfig,
         store: SpotifyTokenStore,
         apiClient: SpotifyAPIClient? = nil,
         webAuth: SpotifyWebAuthenticating,
         clock: PlatformClock = .live,
         wallNow: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
        self.config = config
        self.store = store
        self.apiClient = apiClient ?? SpotifyAPIClient(config: config)
        self.webAuth = webAuth
        self.clock = clock
        self.wallNow = wallNow
        self.state = store.load() == nil ? .signedOut : .signedIn
    }

    var isConfigured: Bool { config.isConfigured }
    var hasStoredTokens: Bool { store.load() != nil }

    var isSignedIn: Bool {
        state == .signedIn && hasStoredTokens
    }

    // Refresh tokens last 6 months from original authorization; warn around day 170.
    var reauthSoon: Bool {
        guard let tokens = store.load(), tokens.authorizedAt > 0 else { return false }
        return wallNow() - tokens.authorizedAt >= Self.proactiveReauthAgeSeconds
    }

    var authorizedAt: Int64? {
        store.load()?.authorizedAt
    }

    // MARK: - PKCE helpers

    static func makeCodeVerifier(length: Int = 64) -> String {
        let count = min(max(length, 43), 128)
        var generator = SystemRandomNumberGenerator()
        var text = ""
        text.reserveCapacity(count)
        for _ in 0..<count {
            text.append(verifierAlphabet.randomElement(using: &generator) ?? "A")
        }
        return text
    }

    static func makeRandomText(length: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        var text = ""
        for _ in 0..<max(0, length) {
            text.append(alphabet.randomElement(using: &generator) ?? "a")
        }
        return text
    }

    static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Interactive sign-in (foreground only)

    func signIn() {
        guard config.isConfigured else {
            state = .error("Configuration")
            lastError = "Spotify Client ID is missing"
            return
        }
        activeWebSession?.cancel()
        activeWebSession = nil
        pendingSignIn = nil

        let verifier = Self.makeCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let stateValue = Self.makeRandomText(length: 16)
        guard let url = SpotifyConfig.authorizeURL(config: config, state: stateValue, codeChallenge: challenge) else {
            state = .error("Configuration")
            lastError = "Spotify Client ID is missing"
            return
        }
        state = .authorizing
        lastError = nil
        pendingSignIn = PendingSignIn(verifier: verifier, state: stateValue)
        let handle = webAuth.start(url: url, callbackScheme: SpotifyConfig.callbackScheme) { [weak self] callbackURL, error in
            guard let self else { return }
            Task { @MainActor in
                await self.finishSignIn(callbackURL: callbackURL, error: error)
            }
        }
        activeWebSession = handle
    }

    func cancelSignIn() {
        activeWebSession?.cancel()
        activeWebSession = nil
        pendingSignIn = nil
        if state == .authorizing {
            state = .signedOut
            lastError = "Sign-in canceled"
        }
    }

    func signOut() {
        activeWebSession?.cancel()
        activeWebSession = nil
        pendingSignIn = nil
        cancelRefreshJob()
        store.clear()
        lastError = nil
        state = .signedOut
        onTokensCleared?()
    }

    private func finishSignIn(callbackURL: URL?, error: Error?) async {
        activeWebSession = nil
        guard let pending = pendingSignIn else { return }
        pendingSignIn = nil

        if let error {
            if Self.isCancellation(error) {
                state = .signedOut
                lastError = "Sign-in canceled"
            } else {
                state = .error("Sign-in failed")
                lastError = "Sign-in failed"
            }
            return
        }
        guard let callbackURL,
              let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              components.scheme == SpotifyConfig.callbackScheme,
              let items = components.queryItems else {
            state = .error("Sign-in failed")
            lastError = "Invalid callback"
            return
        }
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard let returnedState = value("state") else {
            state = .error("Sign-in failed")
            lastError = "Invalid callback"
            return
        }
        guard returnedState == pending.state else {
            state = .error("Sign-in failed")
            lastError = "Sign-in state mismatch"
            return
        }
        if let authError = value("error") {
            if authError == "access_denied" {
                state = .signedOut
                lastError = "Access denied"
            } else {
                state = .error("Sign-in failed")
                lastError = "Authorization failed"
            }
            return
        }
        guard let code = value("code"), !code.isEmpty else {
            state = .error("Sign-in failed")
            lastError = "Missing authorization code"
            return
        }

        let budget = SpotifyBudget(millis: 8_000, clock: clock)
        do {
            let response = try await apiClient.exchangeCode(code: code,
                                                            codeVerifier: pending.verifier,
                                                            redirectURI: config.redirectURI,
                                                            budget: budget)
            guard !response.accessToken.isEmpty,
                  let refreshToken = response.refreshToken, !refreshToken.isEmpty else {
                state = .error("Sign-in failed")
                lastError = "Incomplete token response"
                return
            }
            let now = wallNow()
            let tokens = SpotifyTokens(accessToken: response.accessToken,
                                       refreshToken: refreshToken,
                                       expiresAt: now + max(0, response.expiresIn) - 60,
                                       authorizedAt: now,
                                       scope: (response.scope?.isEmpty == false ? response.scope! : config.scopeString))
            guard store.save(tokens) else {
                state = .error("Storage")
                lastError = "Secure storage unavailable"
                return
            }
            lastError = nil
            state = .signedIn
        } catch let error as SpotifyAPIError {
            switch error {
            case .invalidClient:
                state = .error("Configuration")
                lastError = "Configuration"
            case .invalidGrant:
                state = .error("Sign-in failed")
                lastError = "Authorization expired"
            case .canceled:
                state = .signedOut
                lastError = "Sign-in canceled"
            case .timeout:
                state = .error("Sign-in failed")
                lastError = "Sign-in timed out"
            case .network:
                state = .error("Sign-in failed")
                lastError = "Network error"
            default:
                state = .error("Sign-in failed")
                lastError = Self.message(for: error)
            }
        } catch {
            state = .error("Sign-in failed")
            lastError = "Network error"
        }
    }

    // MARK: - Access token + single-flight refresh

    /// Returns a usable access token, refreshing proactively when expired or on demand after
    /// a 401. Refresh waiters share one network request and each waits only up to its own
    /// deadline; the shared request is cancelled only when no waiter remains or on connection loss.
    func validAccessToken(budget: SpotifyBudget, forceRefresh: Bool = false) async throws -> String {
        guard config.isConfigured else { throw SpotifyAPIError.invalidClient }
        guard let tokens = store.load() else {
            if state != .needsReauth { state = .signedOut }
            throw SpotifyAPIError.auth
        }
        if state == .needsReauth { throw SpotifyAPIError.invalidGrant }
        if !forceRefresh && !tokens.accessToken.isEmpty && tokens.expiresAt > wallNow() + 60 {
            return tokens.accessToken
        }
        return try await refreshShared(budget: budget)
    }

    private func refreshShared(budget: SpotifyBudget) async throws -> String {
        try budget.requireWork()
        let job: RefreshJob
        if let existing = refreshJob, !existing.completed, existing.task != nil {
            job = existing
        } else {
            let newJob = RefreshJob()
            let task = Task<Result<SpotifyTokens, SpotifyAPIError>, Never> { [weak self, weak newJob] in
                let result: Result<SpotifyTokens, SpotifyAPIError>
                if let self {
                    result = await self.performRefresh(budget: budget)
                } else {
                    result = .failure(.canceled)
                }
                newJob?.completed = true
                if let self, let newJob, self.refreshJob === newJob {
                    self.refreshJob = nil
                }
                return result
            }
            newJob.task = task
            refreshJob = newJob
            job = newJob
        }
        guard let task = job.task else { throw SpotifyAPIError.canceled }
        refreshWaiters += 1
        let awaited = await spotifyAwait(task, budget: budget)
        refreshWaiters = max(0, refreshWaiters - 1)
        if refreshWaiters == 0 && !job.completed {
            job.task?.cancel()
            if refreshJob === job { refreshJob = nil }
        }
        switch awaited {
        case .cancelled:
            throw SpotifyAPIError.canceled
        case .timedOut:
            throw SpotifyAPIError.timeout
        case .value(let result):
            switch result {
            case .success(let tokens):
                return tokens.accessToken
            case .failure(let error):
                throw error
            }
        }
    }

    private func performRefresh(budget: SpotifyBudget) async -> Result<SpotifyTokens, SpotifyAPIError> {
        guard let existing = store.load() else { return .failure(.auth) }
        do {
            try budget.requireWork()
            let response = try await apiClient.refreshToken(refreshToken: existing.refreshToken,
                                                            clientID: config.normalizedClientID,
                                                            budget: budget)
            guard !response.accessToken.isEmpty else {
                return .failure(.api(status: 200, reason: "token"))
            }
            let now = wallNow()
            let updated = SpotifyTokens(
                accessToken: response.accessToken,
                refreshToken: (response.refreshToken?.isEmpty == false ? response.refreshToken! : existing.refreshToken),
                expiresAt: now + max(0, response.expiresIn) - 60,
                authorizedAt: existing.authorizedAt > 0 ? existing.authorizedAt : now,
                scope: (response.scope?.isEmpty == false ? response.scope! : existing.scope)
            )
            guard store.save(updated) else {
                return .failure(.api(status: 500, reason: "storage"))
            }
            refreshCount += 1
            if state != .authorizing { state = .signedIn }
            lastError = nil
            return .success(updated)
        } catch let error as SpotifyAPIError {
            switch error {
            case .invalidGrant:
                store.clear()
                state = .needsReauth
                lastError = "Sign-in expired"
                onTokensCleared?()
            case .invalidClient:
                state = .error("Configuration")
                lastError = "Configuration"
            case .canceled:
                break
            default:
                if state == .signedOut { state = .signedIn }
                lastError = Self.message(for: error)
            }
            return .failure(error)
        } catch {
            if Task.isCancelled { return .failure(.canceled) }
            return .failure(.network)
        }
    }

    // Called when a request still returns 401 after one forced refresh: ask again to sign in.
    func invalidateAfterUnauthorized() {
        store.clear()
        state = .needsReauth
        lastError = "Sign-in expired"
        onTokensCleared?()
    }

    func connectionLost() {
        if let job = refreshJob, !job.completed {
            job.task?.cancel()
            refreshJob = nil
        }
    }

    private func cancelRefreshJob() {
        if let job = refreshJob {
            job.task?.cancel()
            refreshJob = nil
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain.contains("AuthenticationServices") && ns.code == 1 { return true }
        let text = error.localizedDescription.lowercased()
        return text.contains("cancel")
    }

    static func message(for error: SpotifyAPIError) -> String {
        switch error {
        case .auth: return "Sign in required"
        case .invalidGrant: return "Sign-in expired"
        case .invalidClient: return "Configuration"
        case .unauthorized: return "Authorization failed"
        case .premium: return "Spotify Premium required"
        case .noDevice: return "No active Spotify device"
        case .noVolume: return "Volume not supported"
        case .rate: return "Spotify busy, try again"
        case .quota: return "Spotify quota exceeded"
        case .network: return "Network error"
        case .timeout: return "Timed out"
        case .canceled: return "Canceled"
        case .server(let status): return "Spotify server error (\(status))"
        case .api(let status, _): return "Spotify error (\(status))"
        case .badArguments: return "Invalid request"
        case .tooBig: return "Too much data"
        }
    }
}
