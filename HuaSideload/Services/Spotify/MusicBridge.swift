import Foundation

// The watch's built-in Music card (Huawei service 0x25). The phone owns the card:
// the watch announces that it opened and sends transport/volume buttons, while the
// phone pushes artist, title, play state and volume. This bridge reuses the shared
// `sp` Spotify service for metadata and transport and the shared `mv` iPhone volume
// service for volume, because Spotify rejects volume writes on the local iPhone device.
//
// No second Spotify auth/session stack exists here: every request goes through the
// already attached CompanionService instances (the same objects the router uses).

@MainActor
protocol MusicCardPresenting: AnyObject {
    // The two lines, play/pause icon and volume (percent) on the watch's Music card.
    func showMusicCard(top: String, main: String, playing: Bool, volumePercent: Int)
    func logMusicCard(_ kind: LogKind, _ text: @autoclosure () -> String)
}

// The fields of an `sp/state` response that the built-in Music card needs.
struct MusicCardSnapshot: Equatable {
    var title: String
    var artist: String
    var isPlaying: Bool
    var nothingPlaying: Bool
    var spotifyVolume: Int
    var deviceID: String
    var nextPollMillis: Int

    init(payload: [String: Any]) {
        title = payload["ti"] as? String ?? ""
        artist = payload["ar"] as? String ?? ""
        isPlaying = Self.int(payload["p"]) == 1
        nothingPlaying = Self.int(payload["no"]) == 1
        spotifyVolume = Self.int(payload["vo"]) ?? -1
        deviceID = payload["di"] as? String ?? ""
        nextPollMillis = Self.int(payload["nx"]) ?? 0
    }

    // JSONSerialization returns NSNumber; a Swift Int dictionary value also bridges.
    private static func int(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber { return number.intValue }
        return raw as? Int
    }
}

// The watch reports volume on a 0...15 scale (the same maxVolume sent in 0x25/0x02),
// while `mv` uses percent. Rounding keeps the two directions consistent.
enum MusicCardVolume {
    static let watchSteps = 15

    static func percent(fromWatchVolume value: Int) -> Int {
        let clamped = min(max(value, 0), watchSteps)
        return Int((Double(clamped) * 100.0 / Double(watchSteps)).rounded())
    }

    static func watchVolume(fromPercent value: Int) -> Int {
        let clamped = min(max(value, 0), 100)
        return Int((Double(clamped) * Double(watchSteps) / 100.0).rounded())
    }
}

// A transport/volume action from the watch. Pure mapping so it is testable off-device.
enum MusicCardButtonAction: Equatable {
    case spotify(String)
    case volumeStep(Int)

    static func actions(for button: MusicControl.Button) -> [MusicCardButtonAction] {
        switch button {
        case .play: return [.spotify("play")]
        case .pause: return [.spotify("pause")]
        case .previous: return [.spotify("prev")]
        case .next: return [.spotify("next")]
        case .volumeUp: return [.volumeStep(1)]
        case .volumeDown: return [.volumeStep(-1)]
        }
    }
}

// Next-poll hint for the card. `sp/state` already carries the adaptive policy's `nx`
// (10 -> 30 s while playing, 0 when paused/nothing playing). A paused card still gets a
// slow resync so a track started on the iPhone appears on the watch without reopening.
enum MusicCardPoll {
    static let idleMillis = 60_000
    static let maximumMillis = AdaptivePollPolicy.maximumDelayMillis
    static let failureRetryMillis = 15_000

    static func delayMillis(for snapshot: MusicCardSnapshot) -> Int {
        if snapshot.nextPollMillis > 0 {
            return min(max(snapshot.nextPollMillis, AdaptivePollPolicy.minimumDelayMillis), maximumMillis)
        }
        return idleMillis
    }
}

@MainActor
final class MusicBridge {
    private enum Operation {
        case refresh(userAction: Bool, force: Bool)
        case spotify(String)
        case volumeStep(Int)
        case volumeSet(Int)
    }

    private struct Update: Equatable {
        let top: String
        let main: String
        let playing: Bool
        let volumePercent: Int
    }

    // Production schedules a main-actor task that sleeps for the adaptive delay.
    // Tests inject a recorder so the policy can be checked without waiting.
    typealias PollScheduler = @MainActor (_ millis: Int, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never>

    private let spotify: CompanionService
    private let volume: CompanionService
    private let isServiceEnabled: (String) -> Bool
    private let clock: PlatformClock
    private let pollScheduler: PollScheduler
    private weak var presenter: MusicCardPresenting?

    private static let sessionID = "musiccard"
    private static let contextPackage = "com.huasideload.musiccard"
    private static let spotifyBudgetMillis: Int64 = 6_500
    private static let volumeBudgetMillis: Int64 = 6_500
    private static let volumeStateBudgetMillis: Int64 = 1_500

    private var cardActive = false
    private var generation = 0
    private var workerToken = 0
    private var pending: [Operation] = []
    private var worker: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var snapshot: MusicCardSnapshot?
    private var deviceID: String?
    private var lastVolumePercent: Int?
    private var lastUpdate: Update?

    init(spotify: CompanionService,
         volume: CompanionService,
         isServiceEnabled: @escaping (String) -> Bool = { _ in true },
         clock: PlatformClock = .live,
         pollScheduler: @escaping PollScheduler = MusicBridge.defaultPollScheduler) {
        self.spotify = spotify
        self.volume = volume
        self.isServiceEnabled = isServiceEnabled
        self.clock = clock
        self.pollScheduler = pollScheduler
    }

    nonisolated static let defaultPollScheduler: PollScheduler = { millis, work in
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: UInt64(max(1, millis)) * 1_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await work()
        }
    }

    func attach(presenter: MusicCardPresenting) {
        self.presenter = presenter
    }

    // A fresh connection has no open Music card.
    func watchPaired() {
        stopCard()
    }

    func musicScreenOpened() {
        stopCard()
        guard isServiceEnabled("sp") else {
            log(.info, "Music card left unchanged: Spotify service is off")
            return
        }
        cardActive = true
        log(.info, "Music card opened; loading Spotify state")
        if !isServiceEnabled("mv") {
            log(.info, "Music card: iPhone volume service is off; volume buttons will be ignored")
        }
        enqueue(.refresh(userAction: true, force: true))
    }

    // `button` and `volume` may arrive together (Huawei sends play/pause plus an absolute
    // volume). nil/nil is the card's exit/unknown button: stop polling until it reopens.
    func musicButton(_ button: MusicControl.Button?, volume watchVolume: Int?) {
        if button == nil, watchVolume == nil {
            log(.info, "Music card closed on the watch")
            stopCard()
            return
        }
        // The watch announces the card with 0x25/0x01 before sending buttons. Ignoring
        // buttons while no card is open also prevents work after disconnect or exit.
        guard cardActive else {
            log(.info, "Music card button ignored: the card is not open")
            return
        }
        if let button {
            for action in MusicCardButtonAction.actions(for: button) {
                switch action {
                case .spotify(let op):
                    guard isServiceEnabled("sp") else {
                        log(.info, "Music card stopped: Spotify service is off")
                        stopCard()
                        return
                    }
                    enqueue(.spotify(op))
                case .volumeStep(let direction):
                    guard isServiceEnabled("mv") else {
                        log(.info, "Music card volume ignored: iPhone volume service is off")
                        continue
                    }
                    enqueue(.volumeStep(direction))
                }
            }
        }
        if let watchVolume {
            guard isServiceEnabled("mv") else {
                log(.info, "Music card volume ignored: iPhone volume service is off")
                return
            }
            enqueue(.volumeSet(MusicCardVolume.percent(fromWatchVolume: watchVolume)))
        }
    }

    func connectionLost() {
        stopCard()
    }

    // MARK: - Queue

    private func enqueue(_ operation: Operation) {
        guard cardActive else { return }
        // A crown turn produces many absolute targets. Keep the in-flight write and
        // replace every older pending target with the latest one.
        if case .volumeSet = operation {
            pending.removeAll { pendingOperation in
                if case .volumeSet = pendingOperation { return true }
                return false
            }
        }
        pending.append(operation)
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, !pending.isEmpty else { return }
        let current = generation
        workerToken &+= 1
        let token = workerToken
        worker = Task { [weak self] in
            guard let self else { return }
            await self.drain(generation: current, token: token)
        }
    }

    private func drain(generation current: Int, token: Int) async {
        while cardActive, current == generation, token == workerToken, !pending.isEmpty {
            let operation = pending.removeFirst()
            await perform(operation, generation: current)
        }
        // A closed/reopened card may already have a new worker. Only the worker
        // that still owns this generation and token may clear the handle.
        guard current == generation, token == workerToken else { return }
        worker = nil
        if cardActive, !pending.isEmpty {
            startWorkerIfNeeded()
        }
    }

    private func perform(_ operation: Operation, generation current: Int) async {
        guard cardActive, current == generation else { return }
        switch operation {
        case .refresh(let userAction, let force):
            guard isServiceEnabled("sp") else {
                log(.info, "Music card stopped: Spotify service is off")
                stopCard()
                return
            }
            await refresh(userAction: userAction, force: force, generation: current)
        case .spotify(let op):
            guard isServiceEnabled("sp") else {
                log(.info, "Music card stopped: Spotify service is off")
                stopCard()
                return
            }
            await sendSpotify(op, generation: current)
        case .volumeStep(let direction):
            guard isServiceEnabled("mv") else {
                log(.info, "Music card volume ignored: iPhone volume service is off")
                return
            }
            await changeVolume(op: "step", args: ["d": direction], generation: current)
        case .volumeSet(let percent):
            guard isServiceEnabled("mv") else {
                log(.info, "Music card volume ignored: iPhone volume service is off")
                return
            }
            await changeVolume(op: "set", args: ["v": percent], generation: current)
        }
    }

    // MARK: - Spotify state and transport

    private func refresh(userAction: Bool, force: Bool, generation current: Int) async {
        pollTask?.cancel()
        pollTask = nil
        let payload = await send(spotify, op: userAction ? "enter" : "poll", args: [:],
                                 budgetMillis: Self.spotifyBudgetMillis)
        guard cardActive, current == generation, !Task.isCancelled else { return }
        guard isServiceEnabled("sp") else {
            log(.info, "Music card stopped: Spotify service is off")
            stopCard()
            return
        }
        switch payload {
        case .ok(let data):
            let state = MusicCardSnapshot(payload: data)
            snapshot = state
            if !state.deviceID.isEmpty { deviceID = state.deviceID }
            await publish(state, force: force, generation: current)
            schedulePoll(after: MusicCardPoll.delayMillis(for: state), generation: current)
        case .failure(let code, _):
            log(.error, "Music card: Spotify state failed (\(code.rawValue))")
            if code == .auth || code == .reauth || code == .premium {
                // Reopening the card or pressing a button retries; do not hammer auth.
                pollTask?.cancel()
                pollTask = nil
            } else {
                schedulePoll(after: MusicCardPoll.failureRetryMillis, generation: current)
            }
        }
    }

    private func sendSpotify(_ op: String, generation current: Int) async {
        guard isServiceEnabled("sp") else {
            log(.info, "Music card stopped: Spotify service is off")
            stopCard()
            return
        }
        let hadDevice = deviceID.map { SpotifyConfig.isValidDeviceID($0) } ?? false
        var payload = await sendTransport(op)
        guard cardActive, current == generation, !Task.isCancelled else { return }
        guard isServiceEnabled("sp") else {
            log(.info, "Music card stopped: Spotify service is off")
            stopCard()
            return
        }

        // A paused Spotify Connect device can disappear as the active target. With a
        // remembered id the service's existing one-transfer recovery already ran; an
        // absent or restricted device fails cleanly rather than moving playback.
        // Without an id, resolve the exact Connect device once and retry.
        if payload.errorCode == .nodevice, !hadDevice, op == "play" || op == "next" || op == "prev" {
            if let resolved = await resolveDeviceID(forceRefresh: true) {
                deviceID = resolved
                payload = await sendTransport(op)
                guard cardActive, current == generation, !Task.isCancelled else { return }
            }
        }

        switch payload {
        case .ok(let data):
            let state = MusicCardSnapshot(payload: data)
            snapshot = state
            if !state.deviceID.isEmpty { deviceID = state.deviceID }
            await publish(state, force: true, generation: current)
            schedulePoll(after: MusicCardPoll.delayMillis(for: state), generation: current)
        case .failure(let code, _):
            log(.error, "Music card: Spotify \(op) failed (\(code.rawValue))")
            if code != .canceled {
                enqueue(.refresh(userAction: false, force: true))
            }
        }
    }

    private func sendTransport(_ op: String) async -> ServicePayload {
        var args: [String: Any] = [:]
        if let deviceID, SpotifyConfig.isValidDeviceID(deviceID) {
            args["d"] = deviceID
        }
        return await send(spotify, op: op, args: args, budgetMillis: Self.spotifyBudgetMillis)
    }

    // Exact Connect id from the device list, used only when no remembered id exists or
    // the remembered target has disappeared. Prefer the current active device, then a
    // controllable smartphone, and never a restricted device.
    private func resolveDeviceID(forceRefresh: Bool) async -> String? {
        guard isServiceEnabled("sp") else { return nil }
        if !forceRefresh, let deviceID, SpotifyConfig.isValidDeviceID(deviceID) {
            return deviceID
        }
        let payload = await send(spotify, op: "devices", args: [:], budgetMillis: Self.spotifyBudgetMillis)
        guard case .ok(let data) = payload, let list = data["ds"] as? [[String: Any]] else {
            return nil
        }
        let devices = list.compactMap { item -> (id: String, type: String, active: Bool, restricted: Bool)? in
            guard let id = item["i"] as? String, SpotifyConfig.isValidDeviceID(id) else { return nil }
            let active = Self.int(item["a"]) == 1
            let restricted = Self.int(item["r"]) == 1
            let type = item["t"] as? String ?? ""
            return (id, type, active, restricted)
        }
        // Never silently move playback to a different device when the remembered one is
        // gone. That would make crown volume (always iPhone mv) control the wrong route.
        if let remembered = deviceID, SpotifyConfig.isValidDeviceID(remembered) {
            guard let match = devices.first(where: { $0.id == remembered && !$0.restricted }) else {
                log(.info, "Music card: remembered Spotify device is missing or restricted")
                return nil
            }
            return match.id
        }
        let target = devices.first { $0.active && !$0.restricted }
            ?? devices.first { $0.type == "Smartphone" && !$0.restricted }
            ?? devices.first { !$0.restricted }
        if let target { deviceID = target.id }
        return target?.id
    }

    private static func int(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber { return number.intValue }
        return raw as? Int
    }

    // MARK: - iPhone volume (mv)

    private func changeVolume(op: String, args: [String: Any], generation current: Int) async {
        guard isServiceEnabled("mv") else {
            log(.info, "Music card volume ignored: iPhone volume service is off")
            return
        }
        let payload = await send(volume, op: op, args: args, budgetMillis: Self.volumeBudgetMillis)
        guard cardActive, current == generation, !Task.isCancelled else { return }
        switch payload {
        case .ok(let data):
            // `mv` returns its verified active-session readback. Use it directly:
            // reading the system again after restore can be stale on a locked iPhone.
            let verified = (data["vo"] as? NSNumber).map { min(100, max(0, $0.intValue)) }
            if let verified { lastVolumePercent = verified }
            if let state = snapshot {
                await publish(state, force: true, volumeOverride: verified, generation: current)
            } else {
                enqueue(.refresh(userAction: false, force: true))
            }
        case .failure(let code, _):
            log(.error, "Music card: iPhone volume \(op) failed (\(code.rawValue))")
            // Reassert the last authoritative value instead of leaving the watch's optimistic level.
            if let state = snapshot {
                await publish(state, force: true, volumeOverride: lastVolumePercent, generation: current)
            }
        }
    }

    private func readVolumePercent() async -> Int? {
        guard isServiceEnabled("mv") else { return nil }
        let payload = await send(volume, op: "state", args: [:], budgetMillis: Self.volumeStateBudgetMillis)
        guard case .ok(let data) = payload, let number = data["vo"] as? NSNumber else { return nil }
        return min(100, max(0, number.intValue))
    }

    // MARK: - Presentation

    private func publish(_ state: MusicCardSnapshot, force: Bool, volumeOverride: Int? = nil,
                         generation current: Int) async {
        let percent: Int
        if let volumeOverride {
            percent = min(100, max(0, volumeOverride))
        } else {
            percent = await resolveVolumePercent(for: state)
        }
        guard cardActive, current == generation, !Task.isCancelled else { return }
        let update = Update(top: state.artist,
                            main: state.title,
                            playing: state.isPlaying && !state.nothingPlaying,
                            volumePercent: percent)
        guard force || update != lastUpdate else { return }
        lastUpdate = update
        presenter?.showMusicCard(top: update.top, main: update.main,
                                 playing: update.playing, volumePercent: update.volumePercent)
    }

    private func resolveVolumePercent(for state: MusicCardSnapshot) async -> Int {
        // The iPhone route volume is authoritative for local Spotify playback; the
        // Spotify snapshot's `vo` is usually -1 for the local iPhone (NO_VOLUME).
        if let percent = await readVolumePercent() {
            lastVolumePercent = percent
            return percent
        }
        if state.spotifyVolume >= 0 {
            let percent = min(100, max(0, state.spotifyVolume))
            lastVolumePercent = percent
            return percent
        }
        return lastVolumePercent ?? 50
    }

    // MARK: - Polling / teardown

    private func schedulePoll(after millis: Int, generation current: Int) {
        pollTask?.cancel()
        pollTask = nil
        guard cardActive, current == generation else { return }
        let delay = max(1, millis)
        pollTask = pollScheduler(delay) { [weak self] in
            guard let self, !Task.isCancelled, self.cardActive, self.generation == current else { return }
            self.pollTask = nil
            self.enqueue(.refresh(userAction: false, force: false))
        }
    }

    private func stopCard() {
        cardActive = false
        generation &+= 1
        workerToken &+= 1
        pending.removeAll()
        worker?.cancel()
        worker = nil
        pollTask?.cancel()
        pollTask = nil
        snapshot = nil
        deviceID = nil
        lastVolumePercent = nil
        lastUpdate = nil
    }

    // MARK: - Helpers

    private func send(_ service: CompanionService, op: String, args: [String: Any],
                      budgetMillis: Int64) async -> ServicePayload {
        let now = clock.now()
        let context = ServiceContext(identity: nil,
                                     sessionID: Self.sessionID,
                                     deadline: ServiceDeadline(atMillis: now + max(1, budgetMillis)),
                                     clock: clock,
                                     package: Self.contextPackage,
                                     client: .musicCard)
        let request = ServiceRequest(version: ProtocolCodec.version, id: 1, sid: Self.sessionID,
                                     cid: nil, op: op, args: args)
        return await service.handle(request, context: context)
    }

    private func log(_ kind: LogKind, _ text: @autoclosure () -> String) {
        presenter?.logMusicCard(kind, text())
    }
}