import XCTest
@testable import HuaSideloadParsing

enum FakeAudioSessionError: Error, Equatable {
    case configure
    case activate
    case deactivate
    case restore
}

@MainActor
final class FakeMediaVolumeAudioSession: MediaVolumeAudioSession {
    static let prior = MediaVolumeAudioConfiguration(category: "prior-category", mode: "prior-mode", options: 0)
    static let probe = MediaVolumeAudioConfiguration(category: "AVAudioSessionCategoryPlayback",
                                                     mode: "AVAudioSessionModeDefault", options: 1)

    var current = FakeMediaVolumeAudioSession.prior
    var active = false
    var configureError: Error?
    var activateError: Error?
    var deactivateError: Error?
    var restoreError: Error?
    var onActivate: (() -> Void)?
    var onRestore: (() -> Void)?
    private(set) var events: [String] = []
    private(set) var restored: [MediaVolumeAudioConfiguration] = []
    private(set) var probeConfigurations: [MediaVolumeAudioConfiguration] = []

    func configuration() -> MediaVolumeAudioConfiguration {
        current
    }

    func configureProbe() throws {
        events.append("configure")
        if let configureError { throw configureError }
        probeConfigurations.append(Self.probe)
        current = Self.probe
    }

    func activate() throws {
        events.append("activate")
        if let activateError { throw activateError }
        active = true
        onActivate?()
    }

    func deactivate() throws {
        events.append("deactivate")
        if let deactivateError { throw deactivateError }
        active = false
    }

    func restore(_ configuration: MediaVolumeAudioConfiguration) throws {
        events.append("restore")
        restored.append(configuration)
        if let restoreError { throw restoreError }
        current = configuration
        onRestore?()
    }
}

final class FakeMediaVolumeSystem: MediaVolumeSystem {
    var current: MediaVolumeReading
    var missingSlider = false
    var applyWrites = true
    var routeAfterWrite: String?
    var readbackPercent: Int?
    let ownership = AudioSessionOwnership()
    let audio = FakeMediaVolumeAudioSession()
    var beforeAssignment: (@MainActor () async -> Void)?
    private(set) var writes: [Int] = []
    private(set) var lastVerifyForMillis: Int64?
    private(set) var readbacksWhileActive: [Bool] = []

    init(percent: Int = 40, route: String = "Speaker:iPhone") {
        current = MediaVolumeReading(percent: percent, route: route, available: true)
    }

    func reading() -> MediaVolumeReading {
        if !writes.isEmpty { readbacksWhileActive.append(audio.active) }
        return current
    }

    func step(_ direction: Int, matching expected: MediaVolumeReading,
                    verifyForMillis: Int64,
                    requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        await change(expected: expected, verifyForMillis: verifyForMillis,
                     targetPercent: { MediaVolumeMath.requested(before: $0, direction: direction) },
                     requestIsValid: requestIsValid)
    }

    func set(_ target: Int, matching expected: MediaVolumeReading,
             verifyForMillis: Int64,
             requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        let clamped = MediaVolumeMath.clampPercent(target)
        return await change(expected: expected, verifyForMillis: verifyForMillis,
                            targetPercent: { _ in clamped },
                            requestIsValid: requestIsValid)
    }

    private func change(expected: MediaVolumeReading, verifyForMillis: Int64,
                        targetPercent: @escaping (Int) -> Int,
                        requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        lastVerifyForMillis = verifyForMillis
        return await MediaVolumeAssignment.perform(session: audio, ownership: ownership,
                                                   expected: expected, targetPercent: targetPercent,
                                                   verifyForMillis: verifyForMillis,
                                                   reading: reading, requestIsValid: requestIsValid) {
            await Task.yield()
            await beforeAssignment?()
            guard !missingSlider else { return nil }
            return { percent in
                self.writes.append(percent)
                if self.applyWrites {
                    self.current.percent = self.readbackPercent ?? percent
                    if let route = self.routeAfterWrite { self.current.route = route }
                }
            }
        }
    }
}

@MainActor
final class MediaVolumeTests: XCTestCase {
    private func makeService(_ system: FakeMediaVolumeSystem,
                             delay: Int64 = 0) -> MediaVolumeService {
        MediaVolumeService(system: system, readbackDelayMillis: delay)
    }

    private func step(_ service: MediaVolumeService,
                      direction: Int,
                      cid: String = "cmd12345") async -> ServicePayload {
        await service.handle(request("step", args: ["d": direction], cid: cid),
                             context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
    }

    private func setVolume(_ service: MediaVolumeService,
                           percent: Int,
                           cid: String = "cmdset01") async -> ServicePayload {
        await service.handle(request("set", args: ["v": percent], cid: cid),
                             context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
    }

    private func attachRecordingHost(to service: MediaVolumeService) -> (RecordingServiceHost, () -> Void) {
        let suite = "MediaVolumeTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let registry = ServiceRegistry(services: [service], defaults: defaults)
        let host = RecordingServiceHost()
        service.attach(host: host, registry: registry)
        return (host, { defaults.removePersistentDomain(forName: suite) })
    }

    // MARK: - Session ownership / activation / cleanup

    func testSessionLeaseRejectsWhenAnotherHuaFeatureIsUsingSession() {
        let audio = FakeMediaVolumeAudioSession()
        let ownership = AudioSessionOwnership()
        guard let reservation = ownership.acquire() else { return XCTFail("expected an available session") }
        defer { ownership.release(reservation) }
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: ownership)
        guard case .failure(let outcome) = result else {
            return XCTFail("busy session must not acquire a lease")
        }
        XCTAssertEqual(outcome, .sessionBusy)
        XCTAssertTrue(audio.events.isEmpty, "busy session must not be configured or activated")
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(audio.active)
    }

    func testSessionLeaseConfiguresPlaybackMixWithOthersBeforeActivateAndRestoresPrior() {
        let audio = FakeMediaVolumeAudioSession()
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: AudioSessionOwnership())
        guard case .success(let lease) = result else {
            return XCTFail("free session should acquire")
        }
        XCTAssertEqual(audio.events, ["configure", "activate"])
        XCTAssertEqual(audio.probeConfigurations, [FakeMediaVolumeAudioSession.probe])
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.probe)
        XCTAssertTrue(audio.active)

        XCTAssertNil(lease.release())
        XCTAssertEqual(audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(audio.restored, [FakeMediaVolumeAudioSession.prior])
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(audio.active)
        XCTAssertTrue(lease.isReleased)
        XCTAssertNil(lease.release(), "release is idempotent for the lease this probe acquired")
        XCTAssertEqual(audio.events, ["configure", "activate", "deactivate", "restore"])
    }

    func testActivationFailureRestoresPriorConfigurationWithoutDeactivation() {
        let audio = FakeMediaVolumeAudioSession()
        audio.activateError = FakeAudioSessionError.activate
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: AudioSessionOwnership())
        guard case .failure(let outcome) = result else {
            return XCTFail("failed activation must not acquire a lease")
        }
        XCTAssertEqual(outcome, .activationFailed)
        XCTAssertEqual(audio.events, ["configure", "activate", "restore"])
        XCTAssertEqual(audio.restored, [FakeMediaVolumeAudioSession.prior])
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(audio.active)
    }

    func testConfigureFailureRestoresPriorWithoutActivation() {
        let audio = FakeMediaVolumeAudioSession()
        audio.configureError = FakeAudioSessionError.configure
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: AudioSessionOwnership())
        guard case .failure(let outcome) = result else {
            return XCTFail("failed configuration must not acquire a lease")
        }
        XCTAssertEqual(outcome, .activationFailed)
        XCTAssertEqual(audio.events, ["configure", "restore"])
        XCTAssertEqual(audio.restored, [FakeMediaVolumeAudioSession.prior])
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(audio.active)
    }

    func testCleanupFailureOnDeactivationStillRestoresAndReportsCleanupFailed() {
        let audio = FakeMediaVolumeAudioSession()
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: AudioSessionOwnership())
        guard case .success(let lease) = result else {
            return XCTFail("free session should acquire")
        }
        audio.deactivateError = FakeAudioSessionError.deactivate
        XCTAssertEqual(lease.release(), .cleanupFailed)
        XCTAssertEqual(audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(audio.restored, [FakeMediaVolumeAudioSession.prior])
        XCTAssertEqual(audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertTrue(lease.isReleased)
    }

    func testCleanupFailureOnRestoreReportsCleanupFailed() {
        let audio = FakeMediaVolumeAudioSession()
        let result = MediaVolumeAudioSessionLease.acquire(session: audio, ownership: AudioSessionOwnership())
        guard case .success(let lease) = result else {
            return XCTFail("free session should acquire")
        }
        audio.restoreError = FakeAudioSessionError.restore
        XCTAssertEqual(lease.release(), .cleanupFailed)
        XCTAssertEqual(audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertFalse(audio.active)
    }

    func testSessionBusyBlocksAssignmentAndLogsExactReason() async {
        let system = FakeMediaVolumeSystem(percent: 50)
        guard let reservation = system.ownership.acquire() else { return XCTFail("expected an available session") }
        defer { system.ownership.release(reservation) }
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvsessionbusy")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue(system.audio.events.isEmpty)
        XCTAssertTrue((host.lines.last ?? "").contains("audio session in use by another Hua feature"), host.lines.last ?? "")
    }

    func testActivationFailureBlocksAssignmentAndLogsExactReason() async {
        let system = FakeMediaVolumeSystem(percent: 50)
        system.audio.activateError = FakeAudioSessionError.activate
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvactivatefail")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertEqual(system.audio.events, ["configure", "activate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertTrue((host.lines.last ?? "").contains("audio session activation failed"), host.lines.last ?? "")
    }

    func testCleanupFailureReportsFailureAndNextExplicitTapWritesOnce() async {
        let system = FakeMediaVolumeSystem(percent: 50)
        system.audio.deactivateError = FakeAudioSessionError.deactivate
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let first = await step(service, direction: -1, cid: "mvcleanupfail")
        XCTAssertEqual(first.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [44], "assignment happens once before cleanup failure")
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertTrue((host.lines.last ?? "").contains("audio session cleanup failed"), host.lines.last ?? "")

        system.audio.deactivateError = nil
        let second = await step(service, direction: -1, cid: "mvcleanupafter")
        XCTAssertTrue(second.isSuccess, "a later explicit tap gets its own single write")
        XCTAssertEqual(system.writes, [44, 38], "no automatic retry and no one-attempt latch")
        XCTAssertEqual(system.audio.events,
                       ["configure", "activate", "deactivate", "restore",
                        "configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(system.audio.active)
    }

    func testVolumeSourceResolverRecoversStaleZeroFromSliderOrNotification() {
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: 30, session: 0, notified: nil), 30)
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: 0, session: 0, notified: 30), 30)
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: 0, session: 30, notified: nil), 30)
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: 0, session: 30, notified: 0), 0,
                       "a notified real zero must not fall back to a stale session value")
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: 25, session: 0, notified: 30), 25,
                       "slider is primary when it has a current value")
        XCTAssertEqual(MediaVolumeSourceResolver.percent(slider: nil, session: 42, notified: nil), 42)
    }

    func testStepChangesVolumeAndReportsReadback() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep01")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(system.writes, [34], "valid path assigns exactly once")
        XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(system.audio.active)
        XCTAssertEqual(result.data?["bf"] as? Int, 40)
        XCTAssertEqual(result.data?["rq"] as? Int, 34)
        XCTAssertEqual(result.data?["af"] as? Int, 34)
        XCTAssertEqual(result.data?["rt"] as? String, "Speaker:iPhone")
    }

    func testLeaseIsHeldThroughBoundedVerificationThenRestored() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system, delay: 15)
        let result = await step(service, direction: -1, cid: "mvleaseverify")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(system.writes, [34])
        XCTAssertGreaterThan(system.lastVerifyForMillis ?? 0, 0)
        XCTAssertLessThanOrEqual(system.lastVerifyForMillis ?? 0, 15)
        XCTAssertEqual(system.readbacksWhileActive, [true, false])
        XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.restored, [FakeMediaVolumeAudioSession.prior])
        XCTAssertFalse(system.audio.active)
    }

    func testSuspendedAssignmentAndCleanupExcludeOtherAudioOwners() async {
        let system = FakeMediaVolumeSystem(percent: 50)
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }

        system.beforeAssignment = { [weak self, weak system] in
            guard let self, let system else { return }
            system.beforeAssignment = nil
            // A second router package can reach the same provider while the first is suspended.
            let second = await self.step(service, direction: -1, cid: "mvsecond")
            XCTAssertEqual(second.errorCode, .volfail)
            XCTAssertTrue((host.lines.last ?? "").contains("audio session in use"))
            XCTAssertTrue(system.writes.isEmpty)
            XCTAssertEqual(system.audio.events, ["configure", "activate"])
            XCTAssertTrue(system.audio.active)
        }
        system.audio.onRestore = { [weak system] in
            guard let ownership = system?.ownership else { return }
            if let unexpected = ownership.acquire() {
                ownership.release(unexpected)
                XCTFail("WatchSpeaker must not acquire the session during restoration")
            }
        }

        let first = await step(service, direction: -1, cid: "mvfirst")
        XCTAssertTrue(first.isSuccess)
        XCTAssertEqual(system.writes, [44])
        XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        guard let nextOwner = system.ownership.acquire() else {
            return XCTFail("the session should be available after cleanup")
        }
        system.ownership.release(nextOwner)
    }

    func testPostRestoreStaleInactiveReadbackIsDiagnosticOnly() async {
        for changeRoute in [false, true] {
            let system = FakeMediaVolumeSystem(percent: 50)
            system.current.outputUIDs = ["original"]
            system.audio.onRestore = { [weak system] in
                if changeRoute {
                    system?.current.outputUIDs = ["replacement"]
                } else {
                    // Simulates the locked phone: an inactive session reads stale 0.
                    system?.current.percent = 0
                }
            }
            let service = makeService(system)
            let (host, cleanup) = attachRecordingHost(to: service)
            defer { cleanup() }

            let result = await step(service, direction: -1, cid: "mvfinalreadback")
            XCTAssertTrue(result.isSuccess, "active-session readback is authoritative")
            XCTAssertEqual(system.writes, [44])
            XCTAssertEqual(system.readbacksWhileActive, [true, false])
            XCTAssertEqual(service.stepCount, 1)
            XCTAssertEqual(result.data?["bf"] as? Int, 50)
            XCTAssertEqual(result.data?["rq"] as? Int, 44)
            XCTAssertEqual(result.data?["af"] as? Int, 44)
            XCTAssertEqual(result.data?["rt"] as? String, "Speaker:iPhone")
            XCTAssertTrue(host.lines.contains { $0.contains("post-restore diagnostic") },
                          "post-restore mismatch is logged only as a diagnostic")
        }
    }

    func testLockedStaleZeroRecoversAcrossConsecutiveTaps() async {
        let system = FakeMediaVolumeSystem(percent: 0)
        var activeLevel = 30
        system.audio.onActivate = { [weak system] in
            DispatchQueue.main.async { system?.current.percent = activeLevel }
        }
        system.audio.onRestore = { [weak system] in
            if let level = system?.current.percent { activeLevel = level }
            system?.current.percent = 0
        }
        let service = makeService(system)

        let first = await step(service, direction: -1, cid: "mvstale01")
        XCTAssertTrue(first.isSuccess)
        XCTAssertEqual(system.writes, [24])
        XCTAssertEqual(first.data?["bf"] as? Int, 30)
        XCTAssertEqual(first.data?["af"] as? Int, 24)

        let second = await step(service, direction: -1, cid: "mvstale02")
        XCTAssertTrue(second.isSuccess, "the next tap must recover the active level again")
        XCTAssertEqual(system.writes, [24, 18])
        XCTAssertEqual(second.data?["bf"] as? Int, 24)
        XCTAssertEqual(second.data?["af"] as? Int, 18)
        XCTAssertEqual(service.stepCount, 2)
    }

    func testStaleInactiveZeroSupportsUpwardStep() async {
        let system = FakeMediaVolumeSystem(percent: 0)
        system.audio.onActivate = { [weak system] in
            DispatchQueue.main.async { system?.current.percent = 30 }
        }
        let service = makeService(system)
        let result = await step(service, direction: 1, cid: "mvstaleup")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(system.writes, [36])
        XCTAssertEqual(result.data?["bf"] as? Int, 30)
        XCTAssertEqual(result.data?["af"] as? Int, 36)
    }

    func testReadbackWithinOneHardwareStepIsVerified() async {
        let system = FakeMediaVolumeSystem(percent: 60)
        system.readbackPercent = 56
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep01b")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(system.writes, [54])
        XCTAssertEqual(result.data?["af"] as? Int, 56)
    }

    func testWrongDirectionIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 60)
        system.readbackPercent = 66
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep01c")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [54], "one explicit write, no retry")
        XCTAssertEqual(service.stepCount, 0)
    }

    func testOvershootIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 60)
        system.readbackPercent = 100
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep01d")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [54], "a jump to max is one write and never retried")
        XCTAssertEqual(service.stepCount, 0)
    }

    func testOvershootJustOutsideHardwareStepToleranceIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 60)
        system.readbackPercent = 47
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep01e")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [54])
    }

    func testUnchangedReadbackIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        system.applyWrites = false
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep02")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [34], "a failing readback must still be one explicit write")
        XCTAssertEqual(service.stepCount, 0)
    }

    func testRouteChangeIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        system.routeAfterWrite = "BluetoothA2DP:Headphones"
        let service = makeService(system)
        let result = await step(service, direction: -1, cid: "mvstep03")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [34])
    }

    func testMissingSliderBlocksAssignmentLogsExactReasonAndCleansUp() async {
        let system = FakeMediaVolumeSystem(percent: 65)
        system.missingSlider = true
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvmissingslide")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertTrue(system.writes.isEmpty, "missing slider must make zero assignments")
        XCTAssertTrue((host.lines.last ?? "").contains("missing slider"), host.lines.last ?? "")
        XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(system.audio.active)
    }

    func testConsecutiveExplicitTapsEachWriteOnce() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let first = await step(service, direction: -1, cid: "mvconsec01")
        let second = await step(service, direction: -1, cid: "mvconsec02")
        let third = await step(service, direction: -1, cid: "mvconsec03")
        XCTAssertTrue(first.isSuccess)
        XCTAssertTrue(second.isSuccess)
        XCTAssertTrue(third.isSuccess)
        XCTAssertEqual(system.writes, [34, 28, 22], "each explicit tap writes exactly once")
        XCTAssertEqual(service.stepCount, 3)
        XCTAssertEqual(system.audio.events,
                       ["configure", "activate", "deactivate", "restore",
                        "configure", "activate", "deactivate", "restore",
                        "configure", "activate", "deactivate", "restore"])
        XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
        XCTAssertFalse(system.audio.active)
    }

    func testSetAbsoluteVolumeAndEndpointNoWrite() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let first = await setVolume(service, percent: 22, cid: "mvset01")
        XCTAssertTrue(first.isSuccess)
        XCTAssertEqual(system.writes, [22])
        XCTAssertEqual(first.data?["bf"] as? Int, 40)
        XCTAssertEqual(first.data?["rq"] as? Int, 22)
        XCTAssertEqual(first.data?["af"] as? Int, 22)

        let same = await setVolume(service, percent: 22, cid: "mvset02")
        XCTAssertTrue(same.isSuccess)
        XCTAssertEqual(same.data?["ap"] as? Int, 0)
        XCTAssertEqual(system.writes, [22], "same target is a no-op")

        let up = await setVolume(service, percent: 90, cid: "mvset03")
        XCTAssertTrue(up.isSuccess)
        XCTAssertEqual(system.writes, [22, 90])
        XCTAssertEqual(up.data?["af"] as? Int, 90)
    }

    func testSetRejectsBadTargetAndDuplicateCidWritesOnce() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let bad = await setVolume(service, percent: 101, cid: "mvsetbad")
        XCTAssertEqual(bad.errorCode, ServiceErrorCode.bad)
        XCTAssertTrue(system.writes.isEmpty)

        let h = Harness(services: [service], knownPackages: ["com.vesstra.watchplayer"])
        defer { h.cleanup() }
        let identity = h.verify("com.vesstra.watchplayer")
        h.registry.setEnabled(true, serviceID: "mv")
        h.permissions.setGrant(true, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "set", args: ["v": 30], cid: "mvsetcid"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        _ = await h.router.handle(h.message(svc: "mv", op: "set", args: ["v": 30], cid: "mvsetcid"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(system.writes, [30], "duplicate cid must not write twice")
    }

    func testUpwardAndDownwardTapsAreBothOneWriteEach() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let up = await step(service, direction: 1, cid: "mvdirection01")
        let down = await step(service, direction: -1, cid: "mvdirection02")
        XCTAssertTrue(up.isSuccess)
        XCTAssertTrue(down.isSuccess)
        XCTAssertEqual(system.writes, [46, 40])
        XCTAssertEqual(service.stepCount, 2)
    }

    func testFailedExplicitTapDoesNotLatchNextExplicitTap() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        system.applyWrites = false
        let service = makeService(system)
        let first = await step(service, direction: -1, cid: "mvfailed01")
        XCTAssertEqual(first.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [34], "meaningful first write")

        system.applyWrites = true
        let second = await step(service, direction: -1, cid: "mvfailed02")
        XCTAssertTrue(second.isSuccess, "a failed tap does not consume a future explicit tap")
        XCTAssertEqual(system.writes, [34, 34], "one write for each explicit tap, no automatic retry")
        XCTAssertEqual(service.stepCount, 1)
    }

    func testEndpointTapDoesNotWrite() async {
        let system = FakeMediaVolumeSystem(percent: 0)
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvendpoint")
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(result.data?["ap"] as? Int, 0)
        XCTAssertEqual(result.data?["bf"] as? Int, 0)
        XCTAssertEqual(result.data?["rq"] as? Int, 0)
        XCTAssertEqual(result.data?["af"] as? Int, 0)
        XCTAssertEqual(service.lastResult, "At limit: 0%")
        XCTAssertTrue((host.lines.last ?? "").contains("step at limit"))
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
    }

    func testStepUsesActiveLevelInsteadOfStaleInactiveMuteOrNearMute() async {
        for staleLevel in [0, 5] {
            let system = FakeMediaVolumeSystem(percent: staleLevel)
            system.audio.onActivate = { [weak system] in
                DispatchQueue.main.async { system?.current.percent = 30 }
            }
            let service = makeService(system)

            let result = await step(service, direction: -1, cid: "mvrefreshed")
            XCTAssertTrue(result.isSuccess)
            XCTAssertEqual(system.writes, [24])
            XCTAssertEqual(result.data?["bf"] as? Int, 30)
            XCTAssertEqual(result.data?["rq"] as? Int, 24)
            XCTAssertEqual(result.data?["af"] as? Int, 24)
        }
    }

    func testReplacingOutputWithSameNameDuringWriteSetupPreventsAssignment() async {
        let system = FakeMediaVolumeSystem(percent: 65)
        system.current.outputUIDs = ["original"]
        system.beforeAssignment = { [weak system] in system?.current.outputUIDs = ["replacement"] }
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvoutput")
        XCTAssertEqual(result.errorCode, .volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue((host.lines.last ?? "").contains("output changed"), host.lines.last ?? "")
    }

    func testStartingLevelChangeDuringWriteSetupPreventsAssignment() async {
        let system = FakeMediaVolumeSystem(percent: 65)
        system.beforeAssignment = { [weak system] in system?.current.percent = 64 }
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await step(service, direction: -1, cid: "mvlevel")
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue((host.lines.last ?? "").contains("starting level changed"), host.lines.last ?? "")
    }

    func testExpiredRequestDuringWriteSetupPreventsAssignment() async {
        let system = FakeMediaVolumeSystem(percent: 65)
        let clock = MutableClock()
        let context = makeContext(clock: clock.clock, deadlineMillis: 100)
        system.beforeAssignment = { clock.advance(101) }
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let result = await service.handle(request("step", args: ["d": -1], cid: "mvexpire"), context: context)
        XCTAssertEqual(result.errorCode, .volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue((host.lines.last ?? "").contains("expired"), host.lines.last ?? "")
    }

    func testCanceledRequestDuringWriteSetupPreventsAssignment() async {
        let system = FakeMediaVolumeSystem(percent: 65)
        system.beforeAssignment = {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }
        let task = Task { @MainActor in
            await service.handle(request("step", args: ["d": -1], cid: "mvcancel"),
                                 context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        }
        let result = await task.value
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue((host.lines.last ?? "").contains("canceled"), host.lines.last ?? "")
    }

    func testChangesDuringActivationPreventAssignmentAndReleaseLease() async {
        let cases: [(MediaVolumeWriteOutcome, (FakeMediaVolumeSystem, MutableClock) -> Void)] = [
            (.outputChanged, { system, _ in system.current.outputUIDs = ["replacement"] }),
            (.expired, { _, clock in clock.advance(101) }),
            (.canceled, { _, _ in withUnsafeCurrentTask { $0?.cancel() } })
        ]

        for (expectedOutcome, changeDuringActivation) in cases {
            let system = FakeMediaVolumeSystem(percent: 65)
            system.current.outputUIDs = ["original"]
            let before = system.reading()
            let clock = MutableClock()
            let context = makeContext(clock: clock.clock, deadlineMillis: 100)
            system.audio.onActivate = { [weak system] in
                guard let system else { return }
                changeDuringActivation(system, clock)
            }

            let task = Task { @MainActor in
                await system.step(-1, matching: before, verifyForMillis: 0) {
                    context.remainingMillis() > 0
                }
            }
            let outcome = await task.value

            XCTAssertEqual(outcome.outcome, expectedOutcome)
            XCTAssertTrue(system.writes.isEmpty, "\(expectedOutcome) must block assignment after activation")
            XCTAssertEqual(system.audio.events, ["configure", "activate", "deactivate", "restore"])
            XCTAssertEqual(system.audio.restored, [FakeMediaVolumeAudioSession.prior])
            XCTAssertEqual(system.audio.current, FakeMediaVolumeAudioSession.prior)
            XCTAssertFalse(system.audio.active)
        }
    }

    func testStepLogsBeforeTargetAfterAndRoute() async {
        let system = FakeMediaVolumeSystem(percent: 60)
        system.readbackPercent = 54
        let service = makeService(system)
        let (host, cleanup) = attachRecordingHost(to: service)
        defer { cleanup() }

        let result = await step(service, direction: -1, cid: "mvstep03g")
        XCTAssertTrue(result.isSuccess)
        let line = host.lines.last ?? ""
        XCTAssertTrue(line.contains("before=60"), line)
        XCTAssertTrue(line.contains("target=54"), line)
        XCTAssertTrue(line.contains("after=54"), line)
        XCTAssertTrue(line.contains("route=Speaker:iPhone"), line)
    }

    func testDefaultOffDeniedAndEnabledRouterGates() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let h = Harness(services: [service], knownPackages: ["com.vesstra.watchplayer"])
        defer { h.cleanup() }
        let identity = h.verify("com.vesstra.watchplayer")
        XCTAssertFalse(h.registry.isEnabled(serviceID: "mv"), "provider must be off by default")
        h.permissions.setGrant(true, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": -1], cid: "mvstep04"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response()["e"] as? String, "disabled")
        XCTAssertTrue(system.writes.isEmpty)

        h.registry.setEnabled(true, serviceID: "mv")
        h.permissions.setGrant(false, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": -1], cid: "mvstep06"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response(at: h.outbound.sent.count - 1)["e"] as? String, "denied")
        XCTAssertTrue(system.writes.isEmpty)

        h.permissions.setGrant(true, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": -1], cid: "mvstep07"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response(at: h.outbound.sent.count - 1)["ok"] as? Int, 1)
        XCTAssertEqual(system.writes, [34])
    }

    func testDuplicateCidExecutesOneStep() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let h = Harness(services: [service], knownPackages: ["com.vesstra.watchplayer"])
        defer { h.cleanup() }
        let identity = h.verify("com.vesstra.watchplayer")
        h.registry.setEnabled(true, serviceID: "mv")
        h.permissions.setGrant(true, identity: identity, serviceID: "mv")

        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": -1], cid: "mvstep08"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": -1], cid: "mvstep08"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(system.writes, [34], "duplicate cid must not move volume twice")
    }

    func testUnavailableProviderAndBadDirection() async {
        let service = MediaVolumeService(system: nil, readbackDelayMillis: 0)
        let unavailable = await service.handle(request("step", args: ["d": 1], cid: "mvstep09"),
                                               context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(unavailable.errorCode, ServiceErrorCode.novol)

        let system = FakeMediaVolumeSystem()
        let ready = makeService(system)
        let bad = await ready.handle(request("step", args: ["d": 0], cid: "mvstep10"),
                                     context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(bad.errorCode, ServiceErrorCode.bad)
        XCTAssertTrue(system.writes.isEmpty)
    }

}
