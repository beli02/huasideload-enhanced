import Foundation
import Combine

struct SpotifyUsageCounters: Equatable {
    var enter = 0
    var poll = 0
    var state = 0
    var command = 0
    var error = 0
    var staleFallback = 0
    var playlistRequests = 0
    var deviceRequests = 0
    var libraryRequests = 0
    var likedRequests = 0
    var albumRequests = 0
    var albumTrackRequests = 0
    var lastPollReason = ""

    var totalStateFetches: Int { enter + poll + state }

    var summary: String {
        "Fetches \(totalStateFetches) (enter \(enter), poll \(poll), state \(state)) · Commands \(command) · Stale \(staleFallback) · Lists \(playlistRequests) · Library \(likedRequests + albumRequests + albumTrackRequests) · Devices \(deviceRequests) · Errors \(error)"
    }
}

// Spotify companion service on the established platform. Tokens never leave the phone;
// the watch receives compact snapshots/pages of at most 1000 UTF-8 bytes per frame.
// Reads are single-flighted, commands are deduplicated by the router `cid`, and every
// network phase shares the request's remaining monotonic deadline.
@MainActor
final class SpotifyService: CompanionService, ObservableObject {
    let id = "sp"
    let displayName = "Spotify"
    let access: ServiceAccess = .perApp
    let mutatingOps: Set<String> = ["play", "pause", "next", "prev", "seek", "vol", "shuffle", "repeat", "like", "playpl"]

    let config: SpotifyConfig
    let auth: SpotifyAuthManager
    let api: SpotifyAPIClient
    let tracker: SpotifyPollTracker
    @Published private(set) var counters = SpotifyUsageCounters()

    private weak var host: CompanionServiceHost?
    private weak var registry: ServiceRegistry?
    private let pageLimit = 8
    // Track lists use 64px two-line rows on Fit 4, so only 4 items per page.
    private let trackPageLimit = 4
    private let maxLikedEntries = 16

    private struct PlaybackCache {
        var state: SpotifyPlaybackState
        var fetchedAtClock: Int64
        var liked: Int
    }

    private struct FetchedPlayback {
        let state: SpotifyPlaybackState
        let liked: Int
    }

    private final class FetchJob {
        let client: ServiceClient
        var task: Task<Result<FetchedPlayback, SpotifyAPIError>, Never>?
        var completed = false

        init(client: ServiceClient) {
            self.client = client
        }
    }

    private var lastPlayback: PlaybackCache?
    private var currentSessionID: String?
    private var likedCache: [String: Bool] = [:]
    private var likedOrder: [String] = []
    private var activeFetchJob: FetchJob?
    private var activeFetchWaiters = 0
    // Connect device IDs whose volume endpoint returned VOLUME_CONTROL_DISALLOW.
    // Kept for the app session so reopening the watch volume page cannot retry.
    private var volumeLatch: Set<String> = []

    init(config: SpotifyConfig,
         auth: SpotifyAuthManager,
         api: SpotifyAPIClient? = nil,
         tracker: SpotifyPollTracker = SpotifyPollTracker()) {
        self.config = config
        self.auth = auth
        self.api = api ?? auth.apiClient
        self.tracker = tracker
        auth.onTokensCleared = { [weak self] in
            self?.handleTokensCleared()
        }
    }

    var statusText: String {
        if !config.isConfigured && !auth.hasStoredTokens { return "Configuration needed" }
        switch auth.state {
        case .signedIn:
            return auth.reauthSoon ? "Signed in · reauth soon" : "Signed in"
        case .authorizing:
            return "Signing in…"
        case .needsReauth:
            return "Sign in again"
        case .signedOut:
            return "Not signed in"
        case .error(let message):
            return message
        }
    }

    func attach(host: CompanionServiceHost, registry: ServiceRegistry) {
        self.host = host
        self.registry = registry
    }

    func connectionLost() {
        cancelActiveFetch()
        resetSessionCaches()
        currentSessionID = nil
        auth.connectionLost()
    }

    private func handleTokensCleared() {
        // Do not cancel the active fetch here: invalid_grant is detected inside that fetch and
        // must still be returned to its caller as `reauth`; only cached playback state is cleared.
        // Auth reset also clears the per-device volume latch so a new account/authorization
        // starts clean. Session/page changes do not clear it.
        volumeLatch.removeAll()
        resetSessionCaches()
    }

    private func resetSessionCaches() {
        lastPlayback = nil
        likedCache.removeAll()
        likedOrder.removeAll()
        tracker.reset()
    }

    private func prepareSession(_ context: ServiceContext) {
        // The native Music card shares the account and caches but has no watch-app page
        // session. It must never rotate the watch session, reset the watch caches, or
        // cancel a WatchPlayer request.
        if context.client == .musicCard {
            if !auth.hasStoredTokens && lastPlayback != nil {
                resetSessionCaches()
            }
            return
        }
        if currentSessionID != context.sessionID {
            currentSessionID = context.sessionID
            // A music-card fetch or any multi-client fetch is shared work, not stale
            // watch-page work: let the new watch session wait for it instead of
            // cancelling it.
            let sharedWithCard = activeFetchJob?.client == .musicCard
            let hasOtherWaiter = activeFetchWaiters > 0
            if !sharedWithCard && !hasOtherWaiter {
                cancelActiveFetch()
            }
            resetSessionCaches()
        }
        if !auth.hasStoredTokens && lastPlayback != nil {
            resetSessionCaches()
        }
    }

    // MARK: - Request entry

    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        prepareSession(context)
        let budget = SpotifyBudget(deadline: context.deadline, clock: context.clock)
        switch request.op {
        case "auth":
            return .ok(["in": auth.isSignedIn ? 1 : 0,
                        "reauth": auth.state == .needsReauth ? 1 : 0])
        case "enter", "poll", "state":
            return await handleRead(op: request.op, context: context, budget: budget)
        case "devices":
            return await handleDevices(context: context, budget: budget)
        case "volstate":
            return await handleVolumeState(args: request.args, budget: budget)
        case "pls":
            return await handlePlaylists(args: request.args, context: context, budget: budget)
        case "pli":
            return await handlePlaylistItems(args: request.args, context: context, budget: budget)
        case "liked":
            return await handleLikedTracks(args: request.args, budget: budget)
        case "albs":
            return await handleSavedAlbums(args: request.args, budget: budget)
        case "albi":
            return await handleAlbumTracks(args: request.args, budget: budget)
        case "play", "pause", "next", "prev", "seek", "vol", "shuffle", "repeat", "like", "playpl":
            return await handleMutating(op: request.op, args: request.args, context: context, budget: budget)
        default:
            return .failure(code: .noop)
        }
    }

    // MARK: - Reads (enter / poll / state)

    private func handleRead(op: String, context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        switch op {
        case "enter": counters.enter += 1
        case "poll": counters.poll += 1
        default: counters.state += 1
        }
        counters.lastPollReason = op
        let userAction = op != "poll"
        do {
            let fetched = try await fetchPlaybackShared(budget: budget, client: context.client)
            let fetchedAt = context.clock.now()
            return freshPlaybackPayload(fetched: fetched, fetchedAt: fetchedAt, context: context, userAction: userAction)
        } catch let error as SpotifyAPIError {
            switch error {
            case .canceled:
                return .failure(code: .canceled)
            case .rate, .network, .server:
                if let cache = lastPlayback {
                    let now = context.clock.now()
                    let playing = cache.state.isPlaying && !cache.state.nothingPlaying
                    let nextPoll: Int
                    if case .rate(let retryAfter) = error {
                        nextPoll = tracker.recordRateLimit(retryAfterMillis: retryAfter, isPlaying: playing)
                    } else {
                        nextPoll = tracker.recordTransientFailure(isPlaying: playing)
                    }
                    return stalePayload(cache: cache, now: now, nextPoll: nextPoll)
                }
                return failurePayload(error, op: op)
            case .quota:
                _ = tracker.recordQuota()
                return failurePayload(error, op: op)
            case .auth, .invalidGrant, .invalidClient, .premium, .noDevice, .unauthorized, .timeout, .api, .badArguments, .tooBig, .noVolume:
                return failurePayload(error, op: op)
            }
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: op)
        }
    }

    private func freshPlaybackPayload(fetched: FetchedPlayback, fetchedAt: Int64, context: ServiceContext, userAction: Bool) -> ServicePayload {
        guard auth.hasStoredTokens else {
            resetSessionCaches()
            return .failure(code: .auth)
        }
        if fetched.state.trackKind == "track", let uri = fetched.state.trackURI, fetched.liked >= 0 {
            cacheLiked(uri: uri, liked: fetched.liked == 1)
        }
        lastPlayback = PlaybackCache(state: fetched.state, fetchedAtClock: fetchedAt, liked: fetched.liked)
        let now = context.clock.now()
        let progress = fetched.state.progress(atClock: now, fetchedAt: fetchedAt)
        let nextPoll = tracker.recordSuccess(state: fetched.state, progressMs: progress, userAction: userAction)
        let snapshot = SpotifySnapshot.make(from: fetched.state,
                                            progressMs: progress,
                                            stale: false,
                                            nextPollMillis: nextPoll,
                                            liked: fetched.liked)
        return .ok(snapshot.dictionary())
    }

    private func stalePayload(cache: PlaybackCache, now: Int64, nextPoll: Int) -> ServicePayload {
        counters.staleFallback += 1
        counters.lastPollReason = "stale"
        let progress = cache.state.progress(atClock: now, fetchedAt: cache.fetchedAtClock)
        let snapshot = SpotifySnapshot.make(from: cache.state,
                                            progressMs: progress,
                                            stale: true,
                                            nextPollMillis: nextPoll,
                                            liked: cache.liked)
        return .ok(snapshot.dictionary())
    }

    private func fetchPlaybackShared(budget: SpotifyBudget, client: ServiceClient) async throws -> FetchedPlayback {
        try budget.requireWork()
        let job: FetchJob
        if let existing = activeFetchJob, !existing.completed, existing.task != nil {
            job = existing
        } else {
            let newJob = FetchJob(client: client)
            let task = Task<Result<FetchedPlayback, SpotifyAPIError>, Never> { [weak self, weak newJob] in
                let result: Result<FetchedPlayback, SpotifyAPIError>
                if let self {
                    result = await self.fetchPlaybackFresh(budget: budget)
                } else {
                    result = .failure(.canceled)
                }
                newJob?.completed = true
                if let self, let newJob, self.activeFetchJob === newJob {
                    self.activeFetchJob = nil
                }
                return result
            }
            newJob.task = task
            activeFetchJob = newJob
            job = newJob
        }
        guard let task = job.task else { throw SpotifyAPIError.canceled }
        activeFetchWaiters += 1
        let awaited = await spotifyAwait(task, budget: budget)
        activeFetchWaiters = max(0, activeFetchWaiters - 1)
        if activeFetchWaiters == 0 && !job.completed {
            job.task?.cancel()
            if activeFetchJob === job { activeFetchJob = nil }
        }
        switch awaited {
        case .cancelled:
            throw SpotifyAPIError.canceled
        case .timedOut:
            throw SpotifyAPIError.timeout
        case .value(let result):
            switch result {
            case .success(let fetched): return fetched
            case .failure(let error): throw error
            }
        }
    }

    private func fetchPlaybackFresh(budget: SpotifyBudget) async -> Result<FetchedPlayback, SpotifyAPIError> {
        do {
            let json = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchPlayback(token: token, budget: requestBudget)
            }
            var state = SpotifyPlaybackMapper.map(json: json, liked: -1)
            var liked = -1
            if state.trackKind == "track", let uri = state.trackURI, SpotifyConfig.isValidSpotifyURI(uri) {
                if let cached = likedCache[uri] {
                    liked = cached ? 1 : 0
                } else if budget.remaining() >= 500 {
                    counters.libraryRequests += 1
                    do {
                        let saved = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                            try await api.libraryContains(token: token, uri: uri, budget: requestBudget)
                        }
                        cacheLiked(uri: uri, liked: saved)
                        liked = saved ? 1 : 0
                    } catch {
                        // Liked state is optional metadata; never fail the snapshot for it.
                    }
                }
            }
            state.liked = liked
            return .success(FetchedPlayback(state: state, liked: liked))
        } catch let error as SpotifyAPIError {
            return .failure(error)
        } catch {
            if Task.isCancelled { return .failure(.canceled) }
            return .failure(.network)
        }
    }

    private func cacheLiked(uri: String, liked: Bool) {
        if likedCache[uri] == nil {
            likedOrder.append(uri)
        }
        likedCache[uri] = liked
        while likedOrder.count > maxLikedEntries {
            let old = likedOrder.removeFirst()
            likedCache.removeValue(forKey: old)
        }
    }

    private func cancelActiveFetch() {
        if let job = activeFetchJob {
            job.task?.cancel()
            activeFetchJob = nil
        }
    }

    // MARK: - Devices

    private func volumePayload(for device: SpotifyDeviceSummary) -> [String: Any] {
        let latched = volumeLatch.contains(device.id)
        let known = device.supportsVolume || device.volume >= 0
        let supported = known && !latched && !device.isRestricted
        // Preserve the valid Spotify Connect id intact; volstate, write and readback must
        // refer to the exact same device.
        return ["di": device.id,
                "dn": ProtocolCodec.truncateUTF8(device.name, maxBytes: 60),
                "vo": device.volume,
                "xp": supported ? 1 : 0,
                "la": latched ? 1 : 0]
    }

    private func unverifiedVolumePayload(for device: SpotifyDeviceSummary, requested: Int) -> [String: Any] {
        ["di": device.id,
         "dn": ProtocolCodec.truncateUTF8(device.name, maxBytes: 60),
         "vo": -1,
         "xp": (device.supportsVolume || device.volume >= 0) && !device.isRestricted ? 1 : 0,
         "la": volumeLatch.contains(device.id) ? 1 : 0,
         "uv": 1,
         "rq": requested]
    }

    // Resolves the exact Connect device used for capability, write and readback. An explicit
    // `d` always selects that listed device, even when another device is active; without `d`
    // the active device is resolved once and its id is then reused for the write.
    private func resolveVolumeDevice(requestedID: String?, budget: SpotifyBudget) async throws -> SpotifyDeviceSummary {
        let devices = try await fetchDeviceSummaries(budget: budget)
        let candidate: SpotifyDeviceSummary?
        if let requestedID, !requestedID.isEmpty {
            guard SpotifyConfig.isValidDeviceID(requestedID) else { throw SpotifyAPIError.badArguments }
            candidate = devices.first(where: { $0.id == requestedID })
        } else {
            candidate = devices.first(where: { $0.isActive })
        }
        guard let device = candidate, SpotifyConfig.isValidDeviceID(device.id) else {
            throw SpotifyAPIError.noDevice
        }
        return device
    }

    private func handleVolumeState(args: [String: Any], budget: SpotifyBudget) async -> ServicePayload {
        var requestedID = ""
        if let raw = args["d"], !(raw is NSNull) {
            guard let value = raw as? String, SpotifyConfig.isValidDeviceID(value) else {
                return failurePayload(.badArguments, op: "volstate")
            }
            requestedID = value
        }
        counters.deviceRequests += 1
        do {
            let device = try await resolveVolumeDevice(requestedID: requestedID, budget: budget)
            return .ok(volumePayload(for: device))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "volstate")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "volstate")
        }
    }

    private func setVolumeVerified(volume: Int, deviceID: String?, budget: SpotifyBudget) async -> ServicePayload {
        if let deviceID, volumeLatch.contains(deviceID) {
            return failurePayload(.noVolume, op: "vol")
        }
        do {
            let target = try await resolveVolumeDevice(requestedID: deviceID, budget: budget)
            if volumeLatch.contains(target.id) {
                return failurePayload(.noVolume, op: "vol")
            }
            let known = target.supportsVolume || target.volume >= 0
            guard known, !target.isRestricted else {
                return failurePayload(.noVolume, op: "vol")
            }
            do {
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.setVolume(token: token, percent: volume, budget: requestBudget, deviceID: target.id)
                }
            } catch SpotifyAPIError.noVolume {
                volumeLatch.insert(target.id)
                host?.log(.info, "Spotify vol latched disallow device=\(sanitizeLogToken(target.name))")
                return failurePayload(.noVolume, op: "vol")
            }
            // Read back from the same resolved device, never from the active playback snapshot.
            // The PUT was accepted: if readback is unavailable, report unverified instead of
            // failing the write or substituting a value from another device.
            do {
                let after = try await fetchDeviceSummaries(budget: budget)
                guard let verified = after.first(where: { $0.id == target.id }), verified.volume >= 0 else {
                    host?.log(.info, "Spotify vol accepted readback unavailable device=\(sanitizeLogToken(target.name)) requested=\(volume)")
                    return .ok(unverifiedVolumePayload(for: target, requested: volume))
                }
                host?.log(.info, "Spotify vol ok device=\(sanitizeLogToken(verified.name)) before=\(target.volume) requested=\(volume) readback=\(verified.volume)")
                return .ok(volumePayload(for: verified))
            } catch let error as SpotifyAPIError {
                host?.log(.info, "Spotify vol accepted readback failed device=\(sanitizeLogToken(target.name)) \(failureDiagnostics(error)) requested=\(volume)")
                return .ok(unverifiedVolumePayload(for: target, requested: volume))
            } catch {
                host?.log(.info, "Spotify vol accepted readback failed device=\(sanitizeLogToken(target.name)) requested=\(volume)")
                return .ok(unverifiedVolumePayload(for: target, requested: volume))
            }
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "vol")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "vol")
        }
    }

    private func handleDevices(context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        counters.deviceRequests += 1
        do {
            let summaries = try await fetchDeviceSummaries(budget: budget)
            return .ok(SpotifyPageEncoder.devicesData(summaries))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "devices")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "devices")
        }
    }

    private func fetchDeviceSummaries(budget: SpotifyBudget) async throws -> [SpotifyDeviceSummary] {
        let raw = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
            try await api.fetchDevices(token: token, budget: requestBudget)
        }
        return raw.map { dict in
            let id = SpotifyPlaybackMapper.stringValue(dict["id"])
            let name = SpotifyPlaybackMapper.nonEmptyString(dict["name"]) ?? "Device"
            let type = SpotifyPlaybackMapper.stringValue(dict["type"])
            let active = SpotifyPlaybackMapper.boolValue(dict["is_active"])
            let restricted = SpotifyPlaybackMapper.boolValue(dict["is_restricted"])
            let volume = SpotifyPlaybackMapper.intValue(dict["volume_percent"]) ?? -1
            let supportsVolume = SpotifyPlaybackMapper.boolValue(dict["supports_volume"])
            return SpotifyDeviceSummary(id: id, name: name, type: type, isActive: active,
                                        isRestricted: restricted, volume: volume,
                                        supportsVolume: supportsVolume)
        }
    }

    // MARK: - Playlists

    private func handlePlaylists(args: [String: Any], context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        guard let offset = offsetArg(args["off"], defaultValue: 0) else {
            return failurePayload(.badArguments, op: "pls")
        }
        counters.playlistRequests += 1
        do {
            let page = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchPlaylists(token: token, offset: offset, limit: self.pageLimit, budget: requestBudget)
            }
            let summaries: [SpotifyPlaylistSummary] = page.items.prefix(self.pageLimit).compactMap { dict in
                guard let id = SpotifyPlaybackMapper.nonEmptyString(dict["id"]) else { return nil }
                let name = SpotifyPlaybackMapper.nonEmptyString(dict["name"]) ?? "Playlist"
                return SpotifyPlaylistSummary(id: id, name: name)
            }
            return .ok(SpotifyPageEncoder.playlistsData(summaries, offset: offset, more: page.more))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "pls")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "pls")
        }
    }

    private func handlePlaylistItems(args: [String: Any], context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        guard let playlistID = args["id"] as? String, SpotifyConfig.isValidPlaylistID(playlistID),
              let offset = offsetArg(args["off"], defaultValue: 0) else {
            return failurePayload(.badArguments, op: "pli")
        }
        counters.playlistRequests += 1
        do {
            let page = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchPlaylistItems(token: token, playlistID: playlistID, offset: offset,
                                                 limit: self.trackPageLimit, budget: requestBudget)
            }
            let entries: [SpotifyPlaylistItem] = page.items.prefix(self.trackPageLimit).map { entry in
                // December 2026 Personal tier: Get Playlist Items uses `item`; older payloads had `track`.
                let item = (entry["item"] as? [String: Any]) ?? (entry["track"] as? [String: Any])
                guard let item else {
                    return SpotifyPlaylistItem(id: "", name: "Unavailable", artist: "")
                }
                let isLocal = SpotifyPlaybackMapper.boolValue(item["is_local"])
                var id = SpotifyPlaybackMapper.stringValue(item["id"])
                if isLocal || !SpotifyConfig.isValidPlaylistID(id) { id = "" }
                let name = SpotifyPlaybackMapper.nonEmptyString(item["name"]) ?? "Unavailable"
                var artist = ""
                if let artists = item["artists"] as? [[String: Any]], !artists.isEmpty {
                    artist = artists.compactMap { SpotifyPlaybackMapper.nonEmptyString($0["name"]) }.joined(separator: ", ")
                } else if let show = item["show"] as? [String: Any] {
                    artist = SpotifyPlaybackMapper.nonEmptyString(show["name"]) ?? "Podcast"
                }
                return SpotifyPlaylistItem(id: id, name: name, artist: artist)
            }
            return .ok(SpotifyPageEncoder.playlistItemsData(entries, offset: offset, more: page.more))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "pli")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "pli")
        }
    }

    // MARK: - Library (liked songs, saved albums, album tracks)

    private func handleLikedTracks(args: [String: Any], budget: SpotifyBudget) async -> ServicePayload {
        guard let offset = offsetArg(args["off"], defaultValue: 0) else {
            return failurePayload(.badArguments, op: "liked")
        }
        counters.likedRequests += 1
        do {
            let page = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchLikedTracks(token: token, offset: offset, limit: self.trackPageLimit, budget: requestBudget)
            }
            let entries: [SpotifyPlaylistItem] = page.items.prefix(self.trackPageLimit).map { wrapper in
                let track = (wrapper["track"] as? [String: Any]) ?? (wrapper["item"] as? [String: Any])
                guard let track else {
                    return SpotifyPlaylistItem(id: "", name: "Unavailable", artist: "")
                }
                let isLocal = SpotifyPlaybackMapper.boolValue(track["is_local"])
                var id = SpotifyPlaybackMapper.stringValue(track["id"])
                if isLocal || !SpotifyConfig.isValidPlaylistID(id) { id = "" }
                let name = SpotifyPlaybackMapper.nonEmptyString(track["name"]) ?? "Unavailable"
                let artist = artistsLine(track)
                return SpotifyPlaylistItem(id: id, name: name, artist: artist)
            }
            return .ok(SpotifyPageEncoder.playlistItemsData(entries, offset: offset, more: page.more))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "liked")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "liked")
        }
    }

    private func handleSavedAlbums(args: [String: Any], budget: SpotifyBudget) async -> ServicePayload {
        guard let offset = offsetArg(args["off"], defaultValue: 0) else {
            return failurePayload(.badArguments, op: "albs")
        }
        counters.albumRequests += 1
        do {
            let page = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchSavedAlbums(token: token, offset: offset, limit: self.pageLimit, budget: requestBudget)
            }
            let entries: [SpotifyPlaylistItem] = page.items.prefix(self.pageLimit).map { wrapper in
                let album = (wrapper["album"] as? [String: Any]) ?? (wrapper["item"] as? [String: Any])
                guard let album else {
                    return SpotifyPlaylistItem(id: "", name: "Unavailable", artist: "")
                }
                var id = SpotifyPlaybackMapper.stringValue(album["id"])
                if !SpotifyConfig.isValidPlaylistID(id) { id = "" }
                let name = SpotifyPlaybackMapper.nonEmptyString(album["name"]) ?? "Unavailable"
                return SpotifyPlaylistItem(id: id, name: name, artist: artistsLine(album))
            }
            return .ok(SpotifyPageEncoder.playlistItemsData(entries, offset: offset, more: page.more))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "albs")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "albs")
        }
    }

    private func handleAlbumTracks(args: [String: Any], budget: SpotifyBudget) async -> ServicePayload {
        guard let albumID = args["id"] as? String, SpotifyConfig.isValidPlaylistID(albumID),
              let offset = offsetArg(args["off"], defaultValue: 0) else {
            return failurePayload(.badArguments, op: "albi")
        }
        counters.albumTrackRequests += 1
        do {
            let page = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.fetchAlbumTracks(token: token, albumID: albumID, offset: offset,
                                               limit: self.trackPageLimit, budget: requestBudget)
            }
            let entries: [SpotifyPlaylistItem] = page.items.prefix(self.trackPageLimit).map { track in
                let isLocal = SpotifyPlaybackMapper.boolValue(track["is_local"])
                var id = SpotifyPlaybackMapper.stringValue(track["id"])
                if isLocal || !SpotifyConfig.isValidPlaylistID(id) { id = "" }
                let name = SpotifyPlaybackMapper.nonEmptyString(track["name"]) ?? "Unavailable"
                return SpotifyPlaylistItem(id: id, name: name, artist: artistsLine(track))
            }
            return .ok(SpotifyPageEncoder.playlistItemsData(entries, offset: offset, more: page.more))
        } catch let error as SpotifyAPIError {
            return failurePayload(error, op: "albi")
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: "albi")
        }
    }

    private func artistsLine(_ object: [String: Any]) -> String {
        if let artists = object["artists"] as? [[String: Any]], !artists.isEmpty {
            return artists.compactMap { SpotifyPlaybackMapper.nonEmptyString($0["name"]) }.joined(separator: ", ")
        }
        if let show = object["show"] as? [String: Any] {
            return SpotifyPlaybackMapper.nonEmptyString(show["name"]) ?? "Podcast"
        }
        return ""
    }

    // MARK: - Mutating commands

    private func handleMutating(op: String, args: [String: Any], context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        counters.command += 1
        counters.lastPollReason = "command:\(op)"
        do {
            try budget.requireWork()
            // Optional explicit controllable/selected device id; validated once for player commands.
            var deviceID: String?
            if op != "like", let rawDevice = args["d"] {
                guard let value = rawDevice as? String, SpotifyConfig.isValidDeviceID(value) else {
                    throw SpotifyAPIError.badArguments
                }
                deviceID = value
            }
            switch op {
            case "play":
                let u = args["u"]
                let c = args["c"]
                if u != nil && c != nil { throw SpotifyAPIError.badArguments }
                if args["off"] != nil && c == nil { throw SpotifyAPIError.badArguments }
                let offset = offsetArg(args["off"], defaultValue: 0) ?? -1
                guard offset >= 0 else { throw SpotifyAPIError.badArguments }
                var body: [String: Any]?
                if let rawU = u {
                    guard let uri = rawU as? String, SpotifyConfig.isValidSpotifyURI(uri) else {
                        throw SpotifyAPIError.badArguments
                    }
                    let kind = SpotifyConfig.uriKind(uri)
                    if kind == "track" || kind == "episode" {
                        body = ["uris": [uri]]
                    } else {
                        body = ["context_uri": uri]
                    }
                } else if let rawC = c {
                    guard let uri = rawC as? String, SpotifyConfig.isValidSpotifyURI(uri) else {
                        throw SpotifyAPIError.badArguments
                    }
                    var value: [String: Any] = ["context_uri": uri]
                    if offset > 0 { value["offset"] = ["position": offset] }
                    body = value
                }
                try await playWithRecovery(op: "play", body: body, deviceID: deviceID, budget: budget)

            case "pause":
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.pause(token: token, budget: requestBudget, deviceID: deviceID)
                }

            case "next":
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.next(token: token, budget: requestBudget, deviceID: deviceID)
                }

            case "prev":
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.previous(token: token, budget: requestBudget, deviceID: deviceID)
                }

            case "seek":
                guard let position = intArg(args["p"]), position >= 0 else {
                    throw SpotifyAPIError.badArguments
                }
                var clamped = position
                if let duration = lastPlayback?.state.durationMs, duration > 0 {
                    clamped = min(position, Int(duration))
                }
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.seek(token: token, positionMs: clamped, budget: requestBudget, deviceID: deviceID)
                }

            case "vol":
                guard let volume = intArg(args["v"]), (0...100).contains(volume) else {
                    throw SpotifyAPIError.badArguments
                }
                // Capability, write and readback all use the same resolved Connect device.
                return await setVolumeVerified(volume: volume, deviceID: deviceID, budget: budget)

            case "shuffle":
                guard let on = intArg(args["on"]), on == 0 || on == 1 else {
                    throw SpotifyAPIError.badArguments
                }
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.setShuffle(token: token, on: on == 1, budget: requestBudget, deviceID: deviceID)
                }

            case "repeat":
                guard let mode = args["m"] as? String, ["off", "track", "context"].contains(mode) else {
                    throw SpotifyAPIError.badArguments
                }
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.setRepeat(token: token, mode: mode, budget: requestBudget, deviceID: deviceID)
                }

            case "like":
                guard let on = intArg(args["on"]), on == 0 || on == 1 else {
                    throw SpotifyAPIError.badArguments
                }
                let uri: String
                if let raw = args["u"] {
                    guard let value = raw as? String, SpotifyConfig.isValidSpotifyURI(value) else {
                        throw SpotifyAPIError.badArguments
                    }
                    uri = value
                } else if let cache = lastPlayback, cache.state.trackKind == "track",
                          let current = cache.state.trackURI, SpotifyConfig.isValidSpotifyURI(current) {
                    uri = current
                } else {
                    throw SpotifyAPIError.badArguments
                }
                let saved = on == 1
                _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                    try await api.modifyLibrary(token: token, uri: uri, saved: saved, budget: requestBudget)
                }
                cacheLiked(uri: uri, liked: saved)
                if var cache = lastPlayback, cache.state.trackURI == uri {
                    cache.liked = saved ? 1 : 0
                    cache.state.liked = saved ? 1 : 0
                    lastPlayback = cache
                }

            case "playpl":
                guard let uri = args["u"] as? String, SpotifyConfig.uriKind(uri) == "playlist" else {
                    throw SpotifyAPIError.badArguments
                }
                let offset = offsetArg(args["off"], defaultValue: 0) ?? -1
                guard offset >= 0 else { throw SpotifyAPIError.badArguments }
                var body: [String: Any] = ["context_uri": uri]
                if offset > 0 { body["offset"] = ["position": offset] }
                try await playWithRecovery(op: "playpl", body: body, deviceID: deviceID, budget: budget)

            default:
                return .failure(code: .noop)
            }
            host?.log(.info, "Spotify command \(op) ok")
            return await postCommandSnapshot(context: context, budget: budget)
        } catch let error as SpotifyAPIError {
            if error == .canceled { return .failure(code: .canceled) }
            return failurePayload(error, op: op)
        } catch {
            if Task.isCancelled { return .failure(code: .canceled) }
            return failurePayload(.network, op: op)
        }
    }

    // A watch-selected song can fail with NO_ACTIVE_DEVICE even though the selected iPhone is
    // still listed (for example after Spotify has been idle and the phone is locked). Recover
    // once: confirm the target is still controllable, transfer playback without starting it,
    // wait for the target to become active, then send the exact original selection once.
    private func playWithRecovery(op: String, body: [String: Any]?, deviceID: String?, budget: SpotifyBudget) async throws {
        do {
            try await sendPlay(body: body, deviceID: deviceID, budget: budget)
        } catch SpotifyAPIError.noDevice {
            guard let deviceID else { throw SpotifyAPIError.noDevice }
            try await recoverNoActiveDevice(op: op, body: body, deviceID: deviceID, budget: budget)
        }
    }

    private func sendPlay(body: [String: Any]?, deviceID: String?, budget: SpotifyBudget) async throws {
        _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
            try await api.play(token: token, body: body, budget: requestBudget, deviceID: deviceID)
        }
    }

    private func recoverNoActiveDevice(op: String, body: [String: Any]?, deviceID: String, budget: SpotifyBudget) async throws {
        host?.log(.info, "Spotify \(op) failed: status=404 reason=NO_ACTIVE_DEVICE")
        let devices: [SpotifyDeviceSummary]
        do {
            devices = try await fetchDeviceSummaries(budget: budget)
        } catch let error as SpotifyAPIError {
            host?.log(.info, "Spotify \(op) recovery stopped: devices_failed \(failureDiagnostics(error))")
            throw error
        } catch {
            host?.log(.info, "Spotify \(op) recovery stopped: devices_failed status=- reason=NETWORK")
            throw SpotifyAPIError.network
        }

        guard let target = devices.first(where: { $0.id == deviceID }) else {
            host?.log(.info, "Spotify \(op) recovery stopped: device_not_listed device=selected")
            throw SpotifyAPIError.noDevice
        }
        let name = sanitizeLogToken(target.name, fallback: "device")
        host?.log(.info, "Spotify \(op) recovery: device=\(name) controllable=\(target.isRestricted ? 0 : 1) active=\(target.isActive ? 1 : 0)")
        guard !target.isRestricted else {
            host?.log(.info, "Spotify \(op) recovery stopped: device_not_controllable device=\(name)")
            throw SpotifyAPIError.noDevice
        }

        do {
            _ = try await authorizedRequest(budget: budget) { [api] token, requestBudget in
                try await api.transferPlayback(token: token, deviceID: deviceID, play: false, budget: requestBudget)
            }
        } catch let error as SpotifyAPIError {
            host?.log(.info, "Spotify \(op) recovery stopped: transfer_failed \(failureDiagnostics(error))")
            throw error
        } catch {
            host?.log(.info, "Spotify \(op) recovery stopped: transfer_failed status=- reason=NETWORK")
            throw SpotifyAPIError.network
        }
        host?.log(.info, "Spotify \(op) recovery: transfer=ok device=\(name) play=0")

        switch await confirmActiveDevice(deviceID: deviceID, budget: budget) {
        case .active(let polls):
            host?.log(.info, "Spotify \(op) recovery: active=1 device=\(name) polls=\(polls)")
        case .timedOut(let polls):
            host?.log(.info, "Spotify \(op) recovery stopped: target_not_active device=\(name) polls=\(polls)")
            throw SpotifyAPIError.timeout
        case .failed(let error):
            host?.log(.info, "Spotify \(op) recovery stopped: active_check_failed \(failureDiagnostics(error))")
            throw error
        }

        do {
            try await sendPlay(body: body, deviceID: deviceID, budget: budget)
        } catch let error as SpotifyAPIError {
            host?.log(.info, "Spotify \(op) recovery stopped: retry_failed \(failureDiagnostics(error))")
            throw error
        } catch {
            host?.log(.info, "Spotify \(op) recovery stopped: retry_failed status=- reason=NETWORK")
            throw SpotifyAPIError.network
        }
        host?.log(.info, "Spotify \(op) recovery: retry=ok device=\(name)")
    }

    private enum ActivationCheck {
        case active(polls: Int)
        case timedOut(polls: Int)
        case failed(SpotifyAPIError)
    }

    private func confirmActiveDevice(deviceID: String, budget: SpotifyBudget) async -> ActivationCheck {
        var polls = 0
        while true {
            do {
                let devices = try await fetchDeviceSummaries(budget: budget)
                polls += 1
                if devices.first(where: { $0.id == deviceID })?.isActive == true {
                    return .active(polls: polls)
                }
            } catch let error as SpotifyAPIError {
                return .failed(error)
            } catch {
                if Task.isCancelled { return .failed(.canceled) }
                return .failed(.network)
            }
            let remaining = budget.remaining()
            if remaining < 500 || polls >= 25 { return .timedOut(polls: polls) }
            do {
                try await budget.clock.sleep(min(300, max(1, remaining - 350)))
            } catch {
                return .failed(Task.isCancelled ? .canceled : .timeout)
            }
        }
    }

    private func sanitizeLogToken(_ raw: String?, fallback: String = "-") -> String {
        guard let raw, !raw.isEmpty else { return fallback }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-")
        let scalars = raw.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(String(scalar)) : "_"
        }
        let text = String(scalars.prefix(72))
        return text.isEmpty ? fallback : text
    }

    private func failureDiagnostics(_ error: SpotifyAPIError) -> String {
        let status = error.diagnosticStatus.map(String.init) ?? "-"
        return "status=\(status) reason=\(sanitizeLogToken(error.diagnosticReason, fallback: "UNKNOWN"))"
    }

    private func postCommandSnapshot(context: ServiceContext, budget: SpotifyBudget) async -> ServicePayload {
        do {
            let fetched = try await fetchPlaybackShared(budget: budget, client: context.client)
            let fetchedAt = context.clock.now()
            return freshPlaybackPayload(fetched: fetched, fetchedAt: fetchedAt, context: context, userAction: true)
        } catch {
            // The mutation already succeeded. Never report it as failed because the follow-up
            // state read did not fit; return the freshest snapshot marked stale with nx=0 so the
            // watch refreshes state before the next control.
            _ = tracker.recordStop()
            if let cache = lastPlayback {
                let now = context.clock.now()
                let progress = cache.state.progress(atClock: now, fetchedAt: cache.fetchedAtClock)
                let snapshot = SpotifySnapshot.make(from: cache.state, progressMs: progress,
                                                    stale: true, nextPollMillis: 0, liked: cache.liked)
                counters.staleFallback += 1
                return .ok(snapshot.dictionary())
            }
            let snapshot = SpotifySnapshot.make(from: .empty, progressMs: 0, stale: true,
                                                nextPollMillis: 0, liked: -1)
            return .ok(snapshot.dictionary())
        }
    }

    // MARK: - Authorized request (refreshes once and retries once on 401)

    private func authorizedRequest<T>(budget: SpotifyBudget,
                                      _ operation: (String, SpotifyBudget) async throws -> T) async throws -> T {
        try budget.requireWork()
        var token = try await auth.validAccessToken(budget: budget)
        try budget.requireWork()
        do {
            return try await operation(token, budget)
        } catch SpotifyAPIError.unauthorized {
            try budget.requireWork()
            token = try await auth.validAccessToken(budget: budget, forceRefresh: true)
            try budget.requireWork()
            do {
                return try await operation(token, budget)
            } catch SpotifyAPIError.unauthorized {
                auth.invalidateAfterUnauthorized()
                throw SpotifyAPIError.invalidGrant
            }
        }
    }

    // MARK: - Failure mapping / helpers

    private func failurePayload(_ error: SpotifyAPIError, op: String) -> ServicePayload {
        let code = error.serviceCode
        if code != .canceled { counters.error += 1 }
        host?.log(.info, "Spotify \(op) failed: code=\(code.rawValue) \(failureDiagnostics(error))")
        return .failure(code: code)
    }

    private func intArg(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.intValue
        guard number.doubleValue == Double(value) else { return nil }
        return value
    }

    private func offsetArg(_ raw: Any?, defaultValue: Int) -> Int? {
        if raw == nil { return defaultValue }
        guard let value = intArg(raw), value >= 0, value <= 100_000 else { return nil }
        return value
    }
}
