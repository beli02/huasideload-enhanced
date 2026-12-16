import Foundation

// Pure next-poll hint (`nx`) policy. The watch schedules the next request using this value;
// the phone never owns a polling timer. Kept independent from Spotify so it can be unit-tested
// now and reused by later services with adaptive state.
struct AdaptivePollState: Equatable {
    var isPlaying: Bool = false
    var remainingTrackMillis: Int64? = nil
    var previousDelayMillis: Int? = nil
    var trackChanged: Bool = false
    var userAction: Bool = false
    var transientFailureCount: Int = 0
    var retryAfterMillis: Int64? = nil
    var quotaExceeded: Bool = false
}

enum AdaptivePollPolicy {
    static let minimumDelayMillis = 1000
    static let maximumDelayMillis = 120_000
    static let initialPlayingDelayMillis = 10_000
    static let maximumPlayingDelayMillis = 30_000
    static let transientBackoffMillis: [Int] = [5_000, 10_000, 20_000, 60_000]

    static func nextDelayMillis(_ state: AdaptivePollState) -> Int {
        if state.quotaExceeded || !state.isPlaying { return 0 }
        if let retryAfter = state.retryAfterMillis, retryAfter > 0 {
            return clamp(Int(min(retryAfter, Int64(maximumDelayMillis))))
        }
        if state.transientFailureCount > 0 {
            let index = min(state.transientFailureCount - 1, transientBackoffMillis.count - 1)
            return clamp(transientBackoffMillis[index])
        }

        var delay: Int64
        if state.userAction || state.trackChanged || (state.previousDelayMillis ?? 0) <= 0 {
            delay = Int64(initialPlayingDelayMillis)
        } else {
            let previous = min(state.previousDelayMillis ?? initialPlayingDelayMillis, maximumPlayingDelayMillis)
            delay = min(Int64(previous) * 3 / 2, Int64(maximumPlayingDelayMillis))
        }

        if let remaining = state.remainingTrackMillis {
            let untilEnd = max(0, remaining) + 1000
            delay = min(delay, untilEnd)
        }
        return clamp(Int(min(delay, Int64(maximumDelayMillis))))
    }

    private static func clamp(_ value: Int) -> Int {
        min(max(value, minimumDelayMillis), maximumDelayMillis)
    }
}
