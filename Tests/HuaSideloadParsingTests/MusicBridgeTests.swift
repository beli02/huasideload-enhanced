import XCTest
@testable import HuaSideloadParsing

@MainActor
final class RecordingMusicCardPresenter: MusicCardPresenting {
    struct Update: Equatable {
        let top: String
        let main: String
        let playing: Bool
        let volumePercent: Int
    }

    private(set) var updates: [Update] = []
    private(set) var logs: [String] = []

    func showMusicCard(top: String, main: String, playing: Bool, volumePercent: Int) {
        updates.append(Update(top: top, main: main, playing: playing, volumePercent: volumePercent))
    }

    func logMusicCard(_ kind: LogKind, _ text: @autoclosure () -> String) {
        logs.append(text())
    }
}

@MainActor
final class GatedMusicService: CompanionService {
    let id: String
    let displayName: String
    let access: ServiceAccess = .open
    let mutatingOps: Set<String> = []
    var handler: @MainActor (ServiceRequest, ServiceContext) async -> ServicePayload
    private(set) var calls: [ServiceRequest] = []

    private var blockNext = false
    private var gates: [CheckedContinuation<Void, Never>] = []

    init(id: String, handler: @escaping @MainActor (ServiceRequest, ServiceContext) async -> ServicePayload) {
        self.id = id
        self.displayName = id
        self.handler = handler
    }

    var blockedCount: Int { gates.count }

    func blockNextCall() {
        blockNext = true
    }

    func releaseFirst() {
        guard !gates.isEmpty else { return }
        gates.removeFirst().resume()
    }

    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        calls.append(request)
        if blockNext {
            blockNext = false
            await withCheckedContinuation { gates.append($0) }
        }
        return await handler(request, context)
    }
}

@MainActor
final class MusicBridgeTests: XCTestCase {
    private func snapshotPayload(title: String = "Song",
                                 artist: String = "Artist",
                                 playing: Bool = true,
                                 nothing: Bool = false,
                                 volume: Int = -1,
                                 deviceID: String = "",
                                 next: Int = 10_000) -> [String: Any] {
        ["ti": title, "ar": artist, "p": playing ? 1 : 0, "no": nothing ? 1 : 0,
         "vo": volume, "di": deviceID, "nx": next]
    }

    private func settle() async {
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    // MARK: - Pure parsing / mapping

    func testSnapshotParsesSpotifyFieldsAndDefaults() {
        let snapshot = MusicCardSnapshot(payload: snapshotPayload(title: "Track", artist: "Band",
                                                                   playing: true, nothing: false,
                                                                   volume: -1, deviceID: "dev1",
                                                                   next: 12_000))
        XCTAssertEqual(snapshot.title, "Track")
        XCTAssertEqual(snapshot.artist, "Band")
        XCTAssertTrue(snapshot.isPlaying)
        XCTAssertFalse(snapshot.nothingPlaying)
        XCTAssertEqual(snapshot.spotifyVolume, -1)
        XCTAssertEqual(snapshot.deviceID, "dev1")
        XCTAssertEqual(snapshot.nextPollMillis, 12_000)

        let empty = MusicCardSnapshot(payload: [:])
        XCTAssertEqual(empty.title, "")
        XCTAssertEqual(empty.artist, "")
        XCTAssertFalse(empty.isPlaying)
        XCTAssertFalse(empty.nothingPlaying)
        XCTAssertEqual(empty.spotifyVolume, -1)
        XCTAssertEqual(empty.deviceID, "")
        XCTAssertEqual(empty.nextPollMillis, 0)
    }

    func testVolumeConversionRoundTripsEveryWatchStep() {
        XCTAssertEqual(MusicCardVolume.percent(fromWatchVolume: 0), 0)
        XCTAssertEqual(MusicCardVolume.percent(fromWatchVolume: 8), 53)
        XCTAssertEqual(MusicCardVolume.percent(fromWatchVolume: 15), 100)
        XCTAssertEqual(MusicCardVolume.percent(fromWatchVolume: -3), 0)
        XCTAssertEqual(MusicCardVolume.percent(fromWatchVolume: 99), 100)
        XCTAssertEqual(MusicCardVolume.watchVolume(fromPercent: 47), 7)
        XCTAssertEqual(MusicCardVolume.watchVolume(fromPercent: 100), 15)
        for step in 0...MusicCardVolume.watchSteps {
            let percent = MusicCardVolume.percent(fromWatchVolume: step)
            XCTAssertEqual(MusicCardVolume.watchVolume(fromPercent: percent), step,
                           "watch step \(step) through \(percent)% must round-trip")
        }
    }

    func testButtonMappingSendsTransportToSpotifyAndVolumeToMV() {
        XCTAssertEqual(MusicCardButtonAction.actions(for: .play), [.spotify("play")])
        XCTAssertEqual(MusicCardButtonAction.actions(for: .pause), [.spotify("pause")])
        XCTAssertEqual(MusicCardButtonAction.actions(for: .previous), [.spotify("prev")])
        XCTAssertEqual(MusicCardButtonAction.actions(for: .next), [.spotify("next")])
        XCTAssertEqual(MusicCardButtonAction.actions(for: .volumeUp), [.volumeStep(1)])
        XCTAssertEqual(MusicCardButtonAction.actions(for: .volumeDown), [.volumeStep(-1)])
    }

    func testPollDelayHonorsAdaptiveNXAndSlowPausedResync() {
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(next: 10_000))), 10_000)
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(next: 30_000))), 30_000)
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(next: 250))), 1_000)
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(next: 999_999))), 120_000)
        // nx = 0 means paused / nothing playing; keep a slow resync while the card is open.
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(playing: false, next: 0))), 60_000)
        XCTAssertEqual(MusicCardPoll.delayMillis(for: MusicCardSnapshot(payload: snapshotPayload(nothing: true, next: 0))), 60_000)
    }

    // MARK: - Card lifecycle

    func testOpeningCardPushesSpotifyMetadataUsingMVVolume() async {
        let payload = snapshotPayload(title: "Real Song", artist: "Real Artist", playing: true,
                                      volume: -1, next: 10_000)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { request, _ in
            XCTAssertEqual(request.op, "state")
            return .ok(["vo": 47])
        }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }

        // Opening is a user action (`enter`), not a background poll.
        XCTAssertEqual(spotify.calls.map(\.request.op), ["enter"])
        XCTAssertEqual(volume.calls.map(\.request.op), ["state"])
        XCTAssertEqual(presenter.updates, [.init(top: "Real Artist", main: "Real Song",
                                                 playing: true, volumePercent: 47)])
        XCTAssertEqual(delays, [10_000], "the next poll uses the snapshot's adaptive nx")
    }

    func testNothingPlayingPushesStoppedStateAndKeepsIdleResync() async {
        let payload = snapshotPayload(title: "", artist: "", playing: true, nothing: true,
                                      volume: -1, next: 0)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .failure(code: .novol) }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }

        XCTAssertEqual(presenter.updates.first?.playing, false)
        XCTAssertEqual(presenter.updates.first?.top, "")
        XCTAssertEqual(presenter.updates.first?.main, "")
        XCTAssertEqual(delays, [60_000])
    }

    func testSnapshotVolumeIsFallbackWhenMVIsUnavailable() async {
        let payload = snapshotPayload(title: "Song", artist: "Artist", playing: true,
                                      volume: 63, next: 10_000)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .failure(code: .novol) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }

        XCTAssertEqual(presenter.updates.first?.volumePercent, 63)
    }

    // MARK: - Transport buttons

    func testPlayButtonSendsSpotifyCommandAndPushesNewState() async {
        let paused = snapshotPayload(playing: false, next: 0)
        let playing = snapshotPayload(playing: true, next: 10_000)
        let spotify = SpyService(id: "sp", mutatingOps: ["play", "pause", "next", "prev"]) { request, _ in
            request.op == "enter" ? .ok(paused) : .ok(playing)
        }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        XCTAssertEqual(presenter.updates.first?.playing, false)

        bridge.musicButton(.play, volume: nil)
        await waitUntil { presenter.updates.count == 2 }

        XCTAssertEqual(spotify.calls.map(\.request.op), ["enter", "play"])
        XCTAssertEqual(presenter.updates.last?.playing, true)
        XCTAssertEqual(delays, [60_000, 10_000])
    }

    func testNextButtonUsesNextSpotifyOp() async {
        let payload = snapshotPayload(next: 0)
        let spotify = SpyService(id: "sp", mutatingOps: ["next"]) { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        bridge.musicButton(.next, volume: nil)
        await waitUntil { spotify.calls.map(\.request.op).contains("next") }
        await waitUntil { spotify.calls.count == 2 }

        XCTAssertEqual(spotify.calls.map(\.request.op), ["enter", "next"])
        XCTAssertEqual(presenter.updates.first?.playing, true)
    }

    func testTransportFailureTriggersAuthoritativeRefresh() async {
        let payload = snapshotPayload(next: 0)
        var nextFails = true
        let spotify = SpyService(id: "sp", mutatingOps: ["next"]) { request, _ in
            if request.op == "next", nextFails {
                nextFails = false
                return .failure(code: .nodevice)
            }
            return .ok(payload)
        }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        bridge.musicButton(.next, volume: nil)
        await waitUntil { spotify.calls.count == 4 }

        // `next` failed with no active device: the bridge resolves the current device
        // once, then refreshes authoritative state for the card.
        XCTAssertEqual(spotify.calls.map(\.request.op), ["enter", "next", "devices", "poll"])
        await waitUntil { presenter.updates.count == 2 }
        XCTAssertTrue(presenter.logs.contains { $0.contains("Spotify next failed") })
    }

    // MARK: - Volume buttons (mv, never sp/vol)

    func testVolumeUpAndAbsoluteVolumeUseMVAndPublishVerifiedValue() async {
        let payload = snapshotPayload(next: 0)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        var mvPercent = 40
        var stateIsStaleAfterWrite = false
        let volume = SpyService(id: "mv", mutatingOps: ["step", "set"]) { request, _ in
            switch request.op {
            case "state":
                return .ok(["vo": stateIsStaleAfterWrite ? 0 : mvPercent])
            case "step":
                let direction = request.args["d"] as? Int ?? 0
                mvPercent = min(100, max(0, mvPercent + direction * 6))
                stateIsStaleAfterWrite = true
                return .ok(["vo": mvPercent])
            case "set":
                mvPercent = request.args["v"] as? Int ?? mvPercent
                stateIsStaleAfterWrite = true
                return .ok(["vo": mvPercent])
            default:
                return .failure(code: .noop)
            }
        }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        XCTAssertEqual(presenter.updates.last?.volumePercent, 40)

        bridge.musicButton(.volumeUp, volume: nil)
        await waitUntil { presenter.updates.count == 2 }
        XCTAssertEqual(presenter.updates.last?.volumePercent, 46)
        XCTAssertEqual(volume.calls.last { $0.request.op == "step" }?.request.args["d"] as? Int, 1)

        bridge.musicButton(nil, volume: 8)
        await waitUntil { presenter.updates.count == 3 }
        XCTAssertEqual(presenter.updates.last?.volumePercent, 53)
        XCTAssertEqual(volume.calls.last { $0.request.op == "set" }?.request.args["v"] as? Int, 53)

        // Transport stays on sp; volume never goes to sp/vol.
        XCTAssertTrue(spotify.calls.allSatisfy { $0.request.op == "enter" })
        XCTAssertFalse(spotify.calls.contains { $0.request.op == "vol" })
        // The verified mv readback is published directly; no stale post-restore mv/state read.
        XCTAssertEqual(volume.calls.map(\.request.op), ["state", "step", "set"])
    }

    func testCombinedButtonAndAbsoluteVolumeRunsInOrder() async {
        let playing = snapshotPayload(playing: true, next: 0)
        let paused = snapshotPayload(playing: false, next: 0)
        var mvPercent = 40
        let spotify = SpyService(id: "sp", mutatingOps: ["pause"]) { request, _ in
            request.op == "pause" ? .ok(paused) : .ok(playing)
        }
        let volume = SpyService(id: "mv", mutatingOps: ["set"]) { request, _ in
            switch request.op {
            case "set":
                mvPercent = request.args["v"] as? Int ?? mvPercent
                return .ok(["vo": mvPercent])
            default:
                return .ok(["vo": mvPercent])
            }
        }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        XCTAssertEqual(presenter.updates.first?.playing, true)

        bridge.musicButton(.pause, volume: 0)
        await waitUntil { presenter.updates.count == 3 }

        XCTAssertEqual(spotify.calls.map(\.request.op), ["enter", "pause"])
        XCTAssertEqual(volume.calls.map(\.request.op), ["state", "state", "set"])
        XCTAssertEqual(presenter.updates[1].playing, false)
        XCTAssertEqual(presenter.updates.last?.playing, false)
        XCTAssertEqual(presenter.updates.last?.volumePercent, 0)
    }

    // MARK: - Exit / disconnect / auth failure

    func testCardExitStopsScheduledPollAndIgnoresClosedCardWork() async {
        let payload = snapshotPayload(next: 10_000)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        var scheduled: [(Int, @MainActor () async -> Void)] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, work in
            scheduled.append((millis, work))
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }
        XCTAssertEqual(scheduled.map(\.0), [10_000])

        // Huawei's exit/unknown music-screen button arrives as nil/nil.
        bridge.musicButton(nil, volume: nil)
        XCTAssertEqual(presenter.logs.last, "Music card closed on the watch")

        // The old poll callback must not enqueue work after the card closed.
        await scheduled[0].1()
        await settle()
        XCTAssertEqual(spotify.calls.count, 1)
    }

    func testConnectionLostStopsCardAndScheduledPoll() async {
        let payload = snapshotPayload(next: 10_000)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        var scheduled: [(Int, @MainActor () async -> Void)] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, work in
            scheduled.append((millis, work))
            return Task { }
        }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }
        let updatesBefore = presenter.updates.count

        bridge.connectionLost()
        await scheduled[0].1()
        bridge.musicButton(.play, volume: nil)
        await settle()

        // No work is enqueued after connection loss and buttons do not resurrect the card silently.
        XCTAssertEqual(spotify.calls.count, 1)
        XCTAssertEqual(presenter.updates.count, updatesBefore)
    }

    func testAuthFailureStopsAutomaticPolling() async {
        let spotify = SpyService(id: "sp") { _, _ in .failure(code: .auth) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.logs.contains { $0.contains("Spotify state failed") } }
        await settle()

        XCTAssertTrue(delays.isEmpty)
        XCTAssertTrue(presenter.updates.isEmpty)
    }

    func testTransientStateFailureSchedulesBoundedRetry() async {
        let spotify = SpyService(id: "sp") { _, _ in .failure(code: .net) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !delays.isEmpty }

        XCTAssertEqual(delays, [MusicCardPoll.failureRetryMillis])
    }

    // MARK: - Real SpotifyService end-to-end

    func testBridgeDrivesRealSpotifyServiceWithoutSecondSession() async {
        let playback = playbackJSON(isPlaying: true, title: "Bridge Song", artist: "Bridge Artist",
                                    duration: 180_000, progress: 1_000, deviceName: "iPhone",
                                    volume: 55, supportsVolume: false, trackID: "bridge123")
        let fixture = makeServiceFixture { request in
            if request.url.path.hasSuffix("/me/player") {
                return makeJSONResponse(playback)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (spotify, _, transport, store, _, _, clock) = fixture
        seedValidTokens(store)

        var mvPercent = 42
        let volume = SpyService(id: "mv", mutatingOps: ["step", "set"]) { request, _ in
            switch request.op {
            case "state":
                return .ok(["vo": mvPercent])
            case "step":
                let direction = request.args["d"] as? Int ?? 0
                mvPercent = min(100, max(0, mvPercent + direction * 6))
                return .ok(["vo": mvPercent])
            case "set":
                mvPercent = request.args["v"] as? Int ?? mvPercent
                return .ok(["vo": mvPercent])
            default:
                return .failure(code: .noop)
            }
        }
        let presenter = RecordingMusicCardPresenter()
        var delays: [Int] = []
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: clock.clock) { millis, _ in
            delays.append(millis)
            return Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        XCTAssertEqual(presenter.updates.first?.top, "Bridge Artist, Artist B")
        XCTAssertEqual(presenter.updates.first?.main, "Bridge Song")
        XCTAssertEqual(presenter.updates.first?.playing, true)
        // iPhone volume comes from mv, not Spotify's snapshot volume (55).
        XCTAssertEqual(presenter.updates.first?.volumePercent, 42)
        XCTAssertEqual(delays.first, 10_000)

        bridge.musicButton(.pause, volume: nil)
        bridge.musicButton(.play, volume: nil)
        bridge.musicButton(.previous, volume: nil)
        bridge.musicButton(.next, volume: nil)
        await waitUntil { presenter.updates.count == 5 }

        XCTAssertEqual(transport.requests(matchingPath: "/me/player/pause").last?.method, "PUT")
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/play").last?.method, "PUT")
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/previous").last?.method, "POST")
        XCTAssertEqual(transport.requests(matchingPath: "/me/player/next").last?.method, "POST")

        bridge.musicButton(.volumeUp, volume: nil)
        await waitUntil { presenter.updates.count == 6 }
        XCTAssertEqual(presenter.updates.last?.volumePercent, 48)
        XCTAssertTrue(transport.requests(matchingPath: "/me/player/volume").isEmpty,
                      "Music card volume must use mv, never sp/vol")
    }

    // MARK: - Service switches

    func testSpotifySwitchOffLeavesCardInactive() async {
        let payload = snapshotPayload()
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume,
                                 isServiceEnabled: { $0 != "sp" },
                                 clock: MutableClock().clock) { _, _ in Task { } }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await settle()

        XCTAssertTrue(spotify.calls.isEmpty)
        XCTAssertTrue(volume.calls.isEmpty)
        XCTAssertTrue(presenter.updates.isEmpty)
        XCTAssertTrue(presenter.logs.contains { $0.contains("Spotify service is off") })
    }

    func testVolumeSwitchOffBlocksMVAndUsesSnapshotVolume() async {
        let payload = snapshotPayload(volume: 63)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume,
                                 isServiceEnabled: { $0 != "mv" },
                                 clock: MutableClock().clock) { _, _ in Task { } }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { !presenter.updates.isEmpty }
        XCTAssertEqual(presenter.updates.first?.volumePercent, 63)

        bridge.musicButton(.volumeUp, volume: nil)
        await settle()

        XCTAssertTrue(volume.calls.isEmpty, "mv off must not read or write iPhone volume")
        XCTAssertTrue(presenter.logs.contains { $0.contains("iPhone volume service is off") })
    }

    // MARK: - Queue generation safety

    func testCloseReopenLateReplyDoesNotStealNewWorker() async {
        let payload = snapshotPayload(next: 0)
        let spotify = GatedMusicService(id: "sp") { _, _ in .ok(payload) }
        let volume = GatedMusicService(id: "mv") { _, _ in .ok(["vo": 40]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        spotify.blockNextCall()
        bridge.musicScreenOpened()
        await waitUntil { spotify.blockedCount == 1 }

        bridge.musicButton(nil, volume: nil) // old card closes
        spotify.blockNextCall()
        bridge.musicScreenOpened() // new card opens
        await waitUntil { spotify.calls.count == 2 && spotify.blockedCount == 2 }

        bridge.musicButton(.next, volume: nil)
        await settle()
        XCTAssertEqual(spotify.calls.map(\.op), ["enter", "enter"])

        // Finish the old request. Without generation/token-guarded cleanup this
        // clears the new worker handle and lets `next` start too early.
        spotify.releaseFirst()
        await settle()
        XCTAssertEqual(spotify.calls.map(\.op), ["enter", "enter"])

        // Finish the new refresh. Only now may the queued command run.
        spotify.releaseFirst()
        await waitUntil { spotify.calls.map(\.op).contains("next") }
        XCTAssertEqual(spotify.calls.map(\.op), ["enter", "enter", "next"])
    }

    // MARK: - Crown coalescing

    func testCrownBurstKeepsOnlyTheLatestPendingTarget() async {
        let payload = snapshotPayload(next: 0)
        let spotify = SpyService(id: "sp") { _, _ in .ok(payload) }
        var mvPercent = 40
        var setCalls: [Int] = []
        var blockNextSet = false
        var setGate: CheckedContinuation<Void, Never>?
        let volume = SpyService(id: "mv", mutatingOps: ["set"]) { request, _ in
            switch request.op {
            case "state":
                return .ok(["vo": mvPercent])
            case "set":
                let target = request.args["v"] as? Int ?? 0
                setCalls.append(target)
                if blockNextSet {
                    blockNextSet = false
                    await withCheckedContinuation { setGate = $0 }
                }
                mvPercent = target
                return .ok(["vo": target])
            default:
                return .failure(code: .noop)
            }
        }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: MutableClock().clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }

        blockNextSet = true
        bridge.musicButton(nil, volume: 3) // 20%, starts and blocks
        await waitUntil { setCalls.count == 1 }
        for step in 4...15 {
            bridge.musicButton(nil, volume: step)
        }

        setGate?.resume()
        setGate = nil
        await waitUntil { presenter.updates.count == 3 }

        XCTAssertEqual(setCalls, [20, 100], "intermediate crown targets must be replaced by the latest")
        XCTAssertEqual(presenter.updates.last?.volumePercent, 100)
    }

    // MARK: - Spotify client isolation

    func testMusicCardReadSurvivesWatchSessionChange() async {
        let playback = playbackJSON(isPlaying: true, title: "Shared Song", artist: "Shared Artist",
                                    deviceName: "iPhone")
        var playbackGets = 0
        var gate: CheckedContinuation<Void, Never>?
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/player") {
                playbackGets += 1
                await withCheckedContinuation { gate = $0 }
                return makeJSONResponse(playback)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (spotify, _, _, _, _, _, clock) = fixture
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 42]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: clock.clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { gate != nil }

        let watch = Task {
            await spotify.handle(request("poll", sid: "watchsid"),
                                 context: makeContext(clock: clock.clock, deadlineMillis: 5000,
                                                      sid: "watchsid", client: .watchApp))
        }
        await settle()
        gate?.resume()
        gate = nil

        let watchResult = await watch.value
        await waitUntil { !presenter.updates.isEmpty }

        XCTAssertTrue(watchResult.isSuccess)
        XCTAssertEqual(playbackGets, 1, "the watch session must join, not cancel, the card's Spotify read")
        XCTAssertEqual(presenter.updates.first?.main, "Shared Song")
    }

    // MARK: - Idle resume / exact Connect device

    func testIdleResumeUsesExactDeviceAndTransferRecovery() async {
        var playAttempts = 0
        var recovered = false
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "iPhone", "type": "Smartphone",
                     "is_active": recovered, "is_restricted": false,
                     "volume_percent": 55, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") {
                if request.method == "PUT" {
                    recovered = true
                    return emptyResponse(status: 204)
                }
                return makeJSONResponse(playbackJSON(isPlaying: true))
            }
            if request.url.path.hasSuffix("/me/player/play") {
                playAttempts += 1
                if playAttempts == 1 {
                    return errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE")
                }
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (spotify, _, transport, _, _, _, clock) = fixture
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 42]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: clock.clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        bridge.musicButton(.play, volume: nil)
        await waitUntil { presenter.updates.count == 2 }

        let plays = transport.requests(matchingPath: "/me/player/play")
        XCTAssertEqual(plays.count, 2)
        XCTAssertEqual(plays.map { queryValues($0.url)["device_id"] }, ["dev1", "dev1"])
        let transfers = transport.requests.filter {
            $0.url.path.hasSuffix("/me/player") && $0.method == "PUT"
        }
        XCTAssertEqual(transfers.count, 1)
        let body = (try? JSONSerialization.jsonObject(with: transfers[0].body ?? Data())) as? [String: Any]
        XCTAssertEqual(body?["device_ids"] as? [String], ["dev1"])
        XCTAssertEqual(body?["play"] as? Bool, false)
        XCTAssertEqual(presenter.updates.last?.playing, true)
    }

    func testIdleResumeMissingDeviceFailsCleanly() async {
        var playQueries: [String] = []
        let fixture = makeServiceFixture(initialTokens: makeTokens()) { request in
            if request.url.path.hasSuffix("/me/player/devices") {
                return makeJSONResponse(["devices": [
                    ["id": "dev1", "name": "Old iPhone", "type": "Smartphone",
                     "is_active": false, "is_restricted": true,
                     "volume_percent": 55, "supports_volume": true],
                    ["id": "dev2", "name": "Mac", "type": "Computer",
                     "is_active": false, "is_restricted": false,
                     "volume_percent": 55, "supports_volume": true]
                ]])
            }
            if request.url.path.hasSuffix("/me/player") && request.method == "GET" {
                return makeJSONResponse(playbackJSON(isPlaying: false))
            }
            if request.url.path.hasSuffix("/me/player/play") {
                playQueries.append(queryValues(request.url)["device_id"] ?? "")
                if playQueries.count == 1 {
                    return errorResponse(status: 404, reason: "NO_ACTIVE_DEVICE")
                }
                return emptyResponse(status: 204)
            }
            if request.url.path.hasSuffix("/me/library/contains") {
                return makeJSONResponse([false])
            }
            return emptyResponse(status: 204)
        }
        let (spotify, _, _, _, _, _, clock) = fixture
        let volume = SpyService(id: "mv") { _, _ in .ok(["vo": 42]) }
        let presenter = RecordingMusicCardPresenter()
        let bridge = MusicBridge(spotify: spotify, volume: volume, clock: clock.clock) { _, _ in
            Task { }
        }
        defer { bridge.connectionLost() }
        bridge.attach(presenter: presenter)

        bridge.musicScreenOpened()
        await waitUntil { presenter.updates.count == 1 }
        bridge.musicButton(.play, volume: nil)
        await waitUntil { presenter.logs.contains { $0.contains("Spotify play failed") } }

        XCTAssertEqual(playQueries, ["dev1"],
                       "a missing/restricted remembered device must not move playback to another device")
    }
}