import Foundation

// Typed errors from Spotify Web API / OAuth handling. Mapped to protocol error codes in
// SpotifyService; no token material or response body is carried in an error.
enum SpotifyAPIError: Error, Equatable {
    case auth              // no stored tokens / sign-in required
    case invalidGrant      // refresh token expired/revoked -> reauth
    case invalidClient     // bad Client ID configuration
    case unauthorized      // API 401 (service refreshes once and retries)
    case premium           // playback control requires Premium
    case noDevice          // 404 NO_ACTIVE_DEVICE / no active device
    case noVolume          // device does not support volume
    case rate(retryAfterMillis: Int64?)
    case quota(retryAfterMillis: Int64?)
    case network
    case timeout
    case canceled
    case server(status: Int)
    case api(status: Int, reason: String?)
    case badArguments
    case tooBig

    var serviceCode: ServiceErrorCode {
        switch self {
        case .auth, .invalidClient: return .auth
        case .invalidGrant: return .reauth
        case .unauthorized: return .auth
        case .premium: return .premium
        case .noDevice: return .nodevice
        case .noVolume: return .novol
        case .rate: return .rate
        case .quota: return .quota
        case .network: return .net
        case .timeout: return .timeout
        case .canceled: return .canceled
        case .server, .api: return .api
        case .badArguments: return .bad
        case .tooBig: return .tooBig
        }
    }

    var isTransient: Bool {
        switch self {
        case .network, .server: return true
        default: return false
        }
    }

    // Diagnostics deliberately contain only status/reason metadata, never tokens, bodies or
    // user content. The service sanitizes the reason again before logging it.
    var diagnosticStatus: Int? {
        switch self {
        case .noDevice: return 404
        case .premium: return 403
        case .unauthorized: return 401
        case .rate, .quota: return 429
        case .server(let status): return status
        case .api(let status, _): return status
        default: return nil
        }
    }

    var diagnosticReason: String? {
        switch self {
        case .noDevice: return "NO_ACTIVE_DEVICE"
        case .premium: return "PREMIUM_REQUIRED"
        case .unauthorized: return "UNAUTHORIZED"
        case .invalidGrant: return "INVALID_GRANT"
        case .invalidClient: return "INVALID_CLIENT"
        case .rate: return "RATE_LIMITED"
        case .quota: return "QUOTA_EXCEEDED"
        case .network: return "NETWORK"
        case .timeout: return "TIMEOUT"
        case .canceled: return "CANCELED"
        case .server: return "SERVER_ERROR"
        case .api(_, let reason): return reason
        case .badArguments: return "BAD_ARGUMENTS"
        case .tooBig: return "TOO_BIG"
        case .noVolume: return "NO_VOLUME"
        case .auth: return "AUTH_REQUIRED"
        }
    }
}

// One shared deadline budget for every inner Spotify phase (token refresh, HTTP request,
// retry). All amounts are monotonic milliseconds from PlatformClock.
struct SpotifyBudget {
    let deadline: ServiceDeadline
    let clock: PlatformClock

    init(deadline: ServiceDeadline, clock: PlatformClock) {
        self.deadline = deadline
        self.clock = clock
    }

    init(millis: Int64, clock: PlatformClock) {
        let now = clock.now()
        self.deadline = ServiceDeadline(atMillis: now + max(0, millis))
        self.clock = clock
    }

    func remaining() -> Int64 {
        deadline.remainingMillis(clock: clock)
    }

    // Do not start a new network operation with less than ~250 ms left.
    func requireWork(_ minimum: Int64 = 250) throws {
        if Task.isCancelled { throw SpotifyAPIError.canceled }
        if remaining() < minimum { throw SpotifyAPIError.timeout }
    }
}

enum SpotifyAwaitResult<T> {
    case value(T)
    case timedOut
    case cancelled
}

private final class SpotifyWaitBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SpotifyAwaitResult<T>, Never>?
    private var finished = false
    private var result: SpotifyAwaitResult<T>?
    private var timerTask: Task<Void, Never>?

    func attach(_ continuation: CheckedContinuation<SpotifyAwaitResult<T>, Never>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(returning: result)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func setTimer(_ task: Task<Void, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            task.cancel()
            return
        }
        timerTask = task
        lock.unlock()
    }

    func finish(_ result: SpotifyAwaitResult<T>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let timer = timerTask
        timerTask = nil
        self.result = result
        lock.unlock()
        timer?.cancel()
        continuation?.resume(returning: result)
    }
}

// Wait for a shared task only up to this caller's remaining deadline, and stop immediately
// when the caller's task is cancelled. A timed-out waiter never cancels the shared task.
func spotifyAwait<T>(_ task: Task<T, Never>, budget: SpotifyBudget) async -> SpotifyAwaitResult<T> {
    if Task.isCancelled { return .cancelled }
    let remaining = budget.remaining()
    if remaining <= 0 { return .timedOut }
    let box = SpotifyWaitBox<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            box.attach(continuation)
            Task {
                let value = await task.value
                box.finish(.value(value))
            }
            let timer = Task { [clock = budget.clock] in
                do {
                    try await clock.sleep(remaining)
                } catch {
                    return
                }
                box.finish(.timedOut)
            }
            box.setTimer(timer)
        }
    } onCancel: {
        box.finish(.cancelled)
    }
}

struct SpotifyTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Int64       // epoch seconds, with a 60 s safety margin
    var authorizedAt: Int64    // epoch seconds of original user authorization
    var scope: String
}

struct SpotifyTokenResponse: Equatable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int64
    let scope: String?
}

struct SpotifyHTTPResponse: Equatable {
    let status: Int
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        if let direct = headers[name] { return direct }
        return headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

protocol SpotifyHTTPTransport {
    func send(method: String,
              url: URL,
              headers: [String: String],
              body: Data?,
              timeoutMillis: Int64) async throws -> SpotifyHTTPResponse
}

// MARK: - Playback state and compact snapshot

struct SpotifyPlaybackState: Equatable {
    var isPlaying: Bool
    var title: String
    var artist: String
    var durationMs: Int64
    var progressMs: Int64           // anchor from Spotify at fetch time
    var volume: Int
    var deviceName: String
    var deviceID: String
    var supportsVolume: Bool
    var activeDevice: Bool
    var nothingPlaying: Bool
    var isAd: Bool
    var disallowMask: Int
    var currentlyPlayingType: String
    var trackURI: String?
    var trackKind: String?          // "track", "episode", ...
    var liked: Int                  // 0 no, 1 yes, -1 unknown

    static let empty = SpotifyPlaybackState(isPlaying: false, title: "", artist: "", durationMs: 0,
                                            progressMs: 0, volume: -1, deviceName: "", deviceID: "", supportsVolume: false,
                                            activeDevice: false, nothingPlaying: true, isAd: false,
                                            disallowMask: 0, currentlyPlayingType: "unknown",
                                            trackURI: nil, trackKind: nil, liked: -1)

    func progress(atClock now: Int64, fetchedAt: Int64) -> Int64 {
        guard !nothingPlaying else { return 0 }
        var value = progressMs
        if isPlaying {
            value += max(0, now - fetchedAt)
        }
        if durationMs > 0 {
            value = min(value, durationMs)
        }
        return max(0, value)
    }
}

struct SpotifySnapshot: Equatable {
    var isPlaying: Bool
    var title: String
    var artist: String
    var durationMs: Int64
    var progressMs: Int64
    var volume: Int
    var deviceName: String
    var deviceID: String
    var supportsVolume: Bool
    var activeDevice: Bool
    var nothingPlaying: Bool
    var isAd: Bool
    var liked: Int
    var disallowMask: Int
    var stale: Bool
    var nextPollMillis: Int

    func dictionary() -> [String: Any] {
        [
            "p": isPlaying ? 1 : 0,
            "ti": title,
            "ar": artist,
            "du": Int(durationMs),
            "po": Int(progressMs),
            "vo": volume,
            "dv": deviceName,
            "di": deviceID,
            "xp": supportsVolume ? 1 : 0,
            "av": activeDevice ? 1 : 0,
            "no": nothingPlaying ? 1 : 0,
            "ad": isAd ? 1 : 0,
            "lk": liked,
            "x": disallowMask,
            "st": stale ? 1 : 0,
            "nx": nextPollMillis
        ]
    }

    static func make(from state: SpotifyPlaybackState,
                     progressMs: Int64,
                     stale: Bool,
                     nextPollMillis: Int,
                     liked: Int) -> SpotifySnapshot {
        let title = ProtocolCodec.truncateUTF8(state.title, maxBytes: 180)
        let artist = ProtocolCodec.truncateUTF8(state.artist, maxBytes: 120)
        let device = ProtocolCodec.truncateUTF8(state.deviceName, maxBytes: 60)
        let deviceID = ProtocolCodec.truncateUTF8(state.deviceID, maxBytes: 80)
        return SpotifySnapshot(
            isPlaying: state.isPlaying && !state.nothingPlaying,
            title: state.nothingPlaying ? "" : title,
            artist: state.nothingPlaying ? "" : artist,
            durationMs: state.nothingPlaying ? 0 : max(0, state.durationMs),
            progressMs: state.nothingPlaying ? 0 : max(0, progressMs),
            volume: state.volume,
            deviceName: device,
            deviceID: deviceID,
            supportsVolume: state.supportsVolume,
            activeDevice: state.activeDevice,
            nothingPlaying: state.nothingPlaying,
            isAd: state.isAd,
            liked: state.nothingPlaying ? -1 : liked,
            disallowMask: state.disallowMask,
            stale: stale,
            nextPollMillis: max(0, nextPollMillis)
        )
    }
}

enum SpotifyPlaybackMapper {
    static func map(json: Any?, liked: Int) -> SpotifyPlaybackState {
        guard let dict = json as? [String: Any] else {
            return SpotifyPlaybackState.empty
        }
        let device = dict["device"] as? [String: Any]
        let item = dict["item"] as? [String: Any]
        let type = (dict["currently_playing_type"] as? String) ?? "unknown"
        let isPlaying = boolValue(dict["is_playing"])
        let progress = intValue(dict["progress_ms"]) ?? 0

        var state = SpotifyPlaybackState.empty
        state.isPlaying = isPlaying
        state.progressMs = Int64(max(0, progress))
        state.currentlyPlayingType = type
        state.activeDevice = device != nil

        if let device {
            state.deviceName = stringValue(device["name"])
            state.deviceID = stringValue(device["id"])
            state.volume = intValue(device["volume_percent"]) ?? -1
            state.supportsVolume = boolValue(device["supports_volume"])
            if boolValue(device["is_restricted"]) {
                state.disallowMask |= 1 | 2 | 4 | 8 | 16
            }
        } else {
            state.volume = -1
            state.deviceID = ""
            state.supportsVolume = false
        }

        if let item {
            state.nothingPlaying = false
            state.isAd = false
            state.title = stringValue(item["name"])
            state.durationMs = Int64(max(0, intValue(item["duration_ms"]) ?? 0))
            state.trackURI = nonEmptyString(item["uri"])
            state.trackKind = nonEmptyString(item["type"]) ?? (type == "episode" ? "episode" : "track")

            if let artists = item["artists"] as? [[String: Any]], !artists.isEmpty {
                state.artist = artists.compactMap { nonEmptyString($0["name"]) }.joined(separator: ", ")
            } else if let show = item["show"] as? [String: Any] {
                state.artist = nonEmptyString(show["name"]) ?? nonEmptyString(show["publisher"]) ?? "Podcast"
            } else if type == "episode" {
                state.artist = "Podcast"
            }
            let trackLike = state.trackKind == "track"
            state.liked = trackLike ? clampLiked(liked) : -1
        } else {
            state.nothingPlaying = true
            state.isAd = (type == "ad" || type == "unknown")
            state.title = ""
            state.artist = ""
            state.durationMs = 0
            state.progressMs = 0
            state.trackURI = nil
            state.trackKind = nil
            state.liked = -1
        }

        if let actions = dict["actions"] as? [String: Any],
           let disallows = actions["disallows"] as? [String: Any] {
            var mask = 0
            if boolValue(disallows["pausing"]) { mask |= 1 }
            if boolValue(disallows["resuming"]) { mask |= 2 }
            if boolValue(disallows["skipping_next"]) { mask |= 4 }
            if boolValue(disallows["skipping_prev"]) { mask |= 8 }
            if boolValue(disallows["seeking"]) { mask |= 16 }
            if boolValue(disallows["toggling_shuffle"]) { mask |= 32 }
            if boolValue(disallows["toggling_repeat_context"]) || boolValue(disallows["toggling_repeat_track"]) { mask |= 64 }
            state.disallowMask |= mask
        }
        return state
    }

    static func clampLiked(_ value: Int) -> Int {
        if value < 0 { return -1 }
        return value > 0 ? 1 : 0
    }

    static func boolValue(_ raw: Any?) -> Bool {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        if let value = raw as? Bool { return value }
        return false
    }

    static func intValue(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.intValue
        guard number.doubleValue == Double(value) else { return nil }
        return value
    }

    static func stringValue(_ raw: Any?) -> String {
        (raw as? String) ?? ""
    }

    static func nonEmptyString(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.isEmpty else { return nil }
        return value
    }
}

// Pure adaptive next-poll (`nx`) tracker for Spotify responses. The watch schedules the
// timer from `nx`; no phone timer exists.
final class SpotifyPollTracker {
    private(set) var previousDelayMillis: Int?
    private(set) var lastTrackURI: String?
    private(set) var lastPlaying = false
    private(set) var transientFailureCount = 0

    func reset() {
        previousDelayMillis = nil
        lastTrackURI = nil
        lastPlaying = false
        transientFailureCount = 0
    }

    func recordSuccess(state: SpotifyPlaybackState, progressMs: Int64, userAction: Bool) -> Int {
        transientFailureCount = 0
        if !state.isPlaying || state.nothingPlaying {
            previousDelayMillis = nil
            lastTrackURI = state.trackURI
            lastPlaying = false
            return 0
        }
        let changed = state.trackURI != lastTrackURI
        let reset = changed || userAction || previousDelayMillis == nil
        let remaining: Int64? = state.durationMs > 0 ? max(0, state.durationMs - progressMs) : nil
        let pollState = AdaptivePollState(
            isPlaying: true,
            remainingTrackMillis: remaining,
            previousDelayMillis: reset ? nil : previousDelayMillis,
            trackChanged: changed || userAction,
            userAction: userAction,
            transientFailureCount: 0,
            retryAfterMillis: nil,
            quotaExceeded: false
        )
        let delay = AdaptivePollPolicy.nextDelayMillis(pollState)
        previousDelayMillis = delay
        lastTrackURI = state.trackURI
        lastPlaying = true
        return delay
    }

    func recordTransientFailure(isPlaying: Bool) -> Int {
        transientFailureCount = min(transientFailureCount + 1, 99)
        guard isPlaying else { return 0 }
        let pollState = AdaptivePollState(
            isPlaying: true,
            remainingTrackMillis: nil,
            previousDelayMillis: previousDelayMillis,
            trackChanged: false,
            userAction: false,
            transientFailureCount: transientFailureCount,
            retryAfterMillis: nil,
            quotaExceeded: false
        )
        let delay = AdaptivePollPolicy.nextDelayMillis(pollState)
        previousDelayMillis = delay
        lastPlaying = true
        return delay
    }

    func recordRateLimit(retryAfterMillis: Int64?, isPlaying: Bool) -> Int {
        guard isPlaying else { return 0 }
        let bounded = min(max(retryAfterMillis ?? 5_000, Int64(AdaptivePollPolicy.minimumDelayMillis)),
                          Int64(AdaptivePollPolicy.maximumDelayMillis))
        let pollState = AdaptivePollState(
            isPlaying: true,
            remainingTrackMillis: nil,
            previousDelayMillis: previousDelayMillis,
            trackChanged: false,
            userAction: false,
            transientFailureCount: 0,
            retryAfterMillis: bounded,
            quotaExceeded: false
        )
        let delay = AdaptivePollPolicy.nextDelayMillis(pollState)
        previousDelayMillis = delay
        lastPlaying = true
        return delay
    }

    func recordQuota() -> Int {
        previousDelayMillis = nil
        return 0
    }

    func recordStop() -> Int {
        previousDelayMillis = nil
        lastPlaying = false
        return 0
    }
}

// MARK: - Playlist / device paging (UTF-8 byte-safe, fits inside the 1000-byte frame budget)

struct SpotifyPlaylistSummary: Equatable {
    let id: String
    let name: String
}

struct SpotifyPlaylistItem: Equatable {
    let id: String
    let name: String
    let artist: String
}

struct SpotifyDeviceSummary: Equatable {
    let id: String
    let name: String
    let type: String
    let isActive: Bool
    var isRestricted: Bool = false
    var volume: Int = -1
    var supportsVolume: Bool = false
}

enum SpotifyPageEncoder {
    // Worst-case response envelope (v, svc, t, sid(12), id(5 digits), ok, d) is < 100 bytes,
    // so keeping the service data under 880 bytes guarantees the final frame <= 1000 UTF-8 bytes.
    static let maxDataBytes = 880

    static func playlistsData(_ items: [SpotifyPlaylistSummary], offset: Int, more: Bool) -> [String: Any] {
        let capped = Array(items.prefix(8))
        let budgets = [64, 56, 48, 40, 32, 24, 16, 12, 8, 4, 0]
        var data: [String: Any] = [:]
        for budget in budgets {
            let encodedItems: [[String: Any]] = capped.map { item in
                ["i": ProtocolCodec.truncateUTF8(item.id, maxBytes: 64),
                 "n": ProtocolCodec.truncateUTF8(item.name, maxBytes: budget)]
            }
            data = ["it": encodedItems, "mr": more ? 1 : 0, "off": offset]
            if size(data) <= maxDataBytes { return data }
        }
        return data
    }

    static func playlistItemsData(_ items: [SpotifyPlaylistItem], offset: Int, more: Bool) -> [String: Any] {
        let capped = Array(items.prefix(8))
        let budgets: [(name: Int, artist: Int)] = [
            (48, 24), (40, 20), (32, 16), (24, 12), (16, 8), (12, 6), (8, 4), (4, 2), (0, 0)
        ]
        var data: [String: Any] = [:]
        for pair in budgets {
            let encodedItems: [[String: Any]] = capped.map { item in
                ["i": ProtocolCodec.truncateUTF8(item.id, maxBytes: 64),
                 "n": ProtocolCodec.truncateUTF8(item.name, maxBytes: pair.name),
                 "a": ProtocolCodec.truncateUTF8(item.artist, maxBytes: pair.artist)]
            }
            data = ["it": encodedItems, "mr": more ? 1 : 0, "off": offset]
            if size(data) <= maxDataBytes { return data }
        }
        return data
    }

    static func devicesData(_ devices: [SpotifyDeviceSummary]) -> [String: Any] {
        let capped = Array(devices.prefix(5))
        let more = devices.count > 5
        let budgets = [48, 40, 32, 24, 16, 12, 8, 4, 0]
        var data: [String: Any] = [:]
        for budget in budgets {
            let encoded: [[String: Any]] = capped.map { device in
                ["i": ProtocolCodec.truncateUTF8(device.id, maxBytes: 64),
                 "n": ProtocolCodec.truncateUTF8(device.name, maxBytes: budget),
                 "t": ProtocolCodec.truncateUTF8(device.type, maxBytes: 16),
                 "a": device.isActive ? 1 : 0,
                 "r": device.isRestricted ? 1 : 0]
            }
            data = ["ds": encoded, "mr": more ? 1 : 0]
            if size(data) <= maxDataBytes { return data }
        }
        return data
    }

    static func size(_ data: [String: Any]) -> Int {
        ProtocolCodec.encode(data)?.count ?? Int.max
    }
}
