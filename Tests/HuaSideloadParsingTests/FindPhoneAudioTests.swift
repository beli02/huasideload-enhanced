import XCTest
@testable import HuaSideloadParsing

final class FindPhoneAudioTests: XCTestCase {
    func testRingOnArmedSessionStartsToneWithoutReactivation() {
        var a = FindPhoneAudioArbiter()
        _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.ringRequested(), [.startTone])
        XCTAssertEqual(a.hold, .ringing)
    }

    func testRingOnUnarmedSessionActivatesThenStarts() {
        var a = FindPhoneAudioArbiter()
        XCTAssertEqual(a.ringRequested(), [.activateSession, .startTone])
    }

    func testStopKeepsSessionArmedForNextBackgroundRing() {
        var a = FindPhoneAudioArbiter()
        _ = a.ringRequested(); _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.ringEnded(), [.stopTone])
        XCTAssertTrue(a.isArmed)
        XCTAssertEqual(a.hold, .armed)
        XCTAssertFalse(a.wantsRing)
    }

    func testInterruptionEndedReArmsWhileRinging() {
        var a = FindPhoneAudioArbiter()
        _ = a.ringRequested(); _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.handle(.interruptionBegan), [.stopTone])
        XCTAssertEqual(a.hold, .suspended)
        XCTAssertFalse(a.isArmed)
        XCTAssertEqual(a.handle(.interruptionEnded(wantsResume: false)),
                       [.activateSession, .startTone])
    }

    func testInterruptionEndedReArmsWhenNotRinging() {
        var a = FindPhoneAudioArbiter()
        _ = a.handle(.sessionArmed)
        _ = a.handle(.interruptionBegan)
        XCTAssertEqual(a.handle(.interruptionEnded(wantsResume: true)), [.activateSession])
        XCTAssertEqual(a.handle(.sessionArmed), [])
        XCTAssertEqual(a.hold, .armed)
    }

    func testRouteLossRestartsRingOrReArms() {
        var a = FindPhoneAudioArbiter()
        _ = a.ringRequested(); _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.handle(.routeLost), [.stopTone, .activateSession, .startTone])
        _ = a.handle(.sessionArmed); _ = a.ringEnded()
        XCTAssertEqual(a.handle(.routeLost), [.activateSession])
    }

    func testDeviceAvailableOnlyReArmsWhenNotArmed() {
        var a = FindPhoneAudioArbiter()
        _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.handle(.deviceAvailable), [])
        _ = a.handle(.interruptionBegan)
        XCTAssertEqual(a.handle(.deviceAvailable), [.activateSession])
    }

    func testElsewhereDeactivationReArms() {
        var a = FindPhoneAudioArbiter()
        _ = a.handle(.sessionArmed)
        XCTAssertEqual(a.handle(.sessionDeactivatedElsewhere), [.activateSession])
    }

    func testRetryLadder() {
        XCTAssertNil(FindPhoneAudioRetry.delayAfterFailure(0))
        XCTAssertEqual(FindPhoneAudioRetry.delayAfterFailure(1), 150)
        XCTAssertEqual(FindPhoneAudioRetry.delayAfterFailure(2), 400)
        XCTAssertEqual(FindPhoneAudioRetry.delayAfterFailure(3), 900)
        XCTAssertNil(FindPhoneAudioRetry.delayAfterFailure(4))
        XCTAssertEqual(FindPhoneAudioRetry.maxAttempts, 4)
    }

    func testActivationFailuresRetryThenGiveUp() {
        var a = FindPhoneAudioArbiter()
        _ = a.ringRequested()
        XCTAssertEqual(a.handle(.activationFailed),
                       [.retryActivation(attempt: 1, afterMillis: 150)])
        XCTAssertEqual(a.handle(.activationFailed),
                       [.retryActivation(attempt: 2, afterMillis: 400)])
        XCTAssertEqual(a.handle(.activationFailed),
                       [.retryActivation(attempt: 3, afterMillis: 900)])
        XCTAssertEqual(a.handle(.activationFailed), [])
        XCTAssertFalse(a.isArmed)
        XCTAssertEqual(a.hold, .suspended)
    }

    func testSuccessResetsFailureCount() {
        var a = FindPhoneAudioArbiter()
        _ = a.ringRequested()
        _ = a.handle(.activationFailed)
        XCTAssertEqual(a.handle(.sessionArmed), [])
        XCTAssertTrue(a.isArmed)
        XCTAssertEqual(a.activationFailures, 0)
        XCTAssertEqual(a.hold, .ringing)
    }

    @MainActor
    func testHoldBlocksDeactivationOfHeldSession() throws {
        defer { FindPhoneAudioHold.reset() }
        FindPhoneAudioHold.reset()
        let session = FakeMediaVolumeAudioSession()
        let lease = try MediaVolumeAudioSessionLease.acquire(session: session, ownership: AudioSessionOwnership()).get()
        var reasons: [String] = []
        let id = FindPhoneAudioHold.addReArmObserver { reasons.append($0) }
        FindPhoneAudioHold.setHolding(true)
        XCTAssertNil(lease.release())
        XCTAssertFalse(session.events.contains("deactivate"))
        XCTAssertEqual(reasons, ["media volume probe"])
        XCTAssertEqual(session.current, FakeMediaVolumeAudioSession.prior)
        FindPhoneAudioHold.removeObserver(id)
    }
}
