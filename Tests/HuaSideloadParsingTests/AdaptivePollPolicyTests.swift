import XCTest
@testable import HuaSideloadParsing

final class AdaptivePollPolicyTests: XCTestCase {
    private func playing(previous: Int? = nil, remaining: Int64? = nil, trackChanged: Bool = false,
                         userAction: Bool = false, failures: Int = 0, retryAfter: Int64? = nil,
                         quota: Bool = false) -> AdaptivePollState {
        AdaptivePollState(isPlaying: true, remainingTrackMillis: remaining, previousDelayMillis: previous,
                          trackChanged: trackChanged, userAction: userAction,
                          transientFailureCount: failures, retryAfterMillis: retryAfter, quotaExceeded: quota)
    }

    func testPausedAndIdleDoNotPoll() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(AdaptivePollState(isPlaying: false, previousDelayMillis: 10_000)), 0)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(quota: true)), 0)
    }

    func testPlayingStartsSlowAndBacksOffToCap() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing()), 10_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000)), 15_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 15_000)), 22_500)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 22_500)), 30_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000)), 30_000)
    }

    func testTrackChangeAndUserActionResetBackoff() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, trackChanged: true)), 10_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, userAction: true)), 10_000)
    }

    func testTrackEndClampsNextPollButNotBelowMinimum() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, remaining: 4_000)), 5_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, remaining: 200)), 1_200)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, remaining: 0)), 1_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 30_000, remaining: -50)), 1_000)
    }

    func testTransientFailuresUseBoundedExponentialBackoff() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000, failures: 1)), 5_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000, failures: 2)), 10_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000, failures: 3)), 20_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000, failures: 4)), 60_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: 10_000, failures: 99)), 60_000)
    }

    func testRetryAfterIsClampedToAllowedRange() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(retryAfter: 45_000)), 45_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(retryAfter: 100)), 1_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(retryAfter: 10_000_000)), 120_000)
    }

    func testInvalidOrHugePreviousDelayIsNormalised() {
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: -100)), 10_000)
        XCTAssertEqual(AdaptivePollPolicy.nextDelayMillis(playing(previous: Int.max)), 30_000)
    }
}
