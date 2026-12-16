import Foundation

// Bounded exponential backoff shared by reconnect and retry paths.
// Delays are deterministic (no jitter) so tests and logs are reproducible; callers must cap
// the number of attempts or the maximum delay so retries cannot become a busy loop or drain
// the battery while a watch is out of range.
struct BackoffPolicy: Equatable {
    let initialDelayMillis: Int64
    let multiplier: Double
    let maximumDelayMillis: Int64
    // nil means keep retrying at the capped delay (used for reconnecting while the user still wants the watch).
    let maxAttempts: Int?

    init(initialDelayMillis: Int64,
         multiplier: Double,
         maximumDelayMillis: Int64,
         maxAttempts: Int? = nil) {
        self.initialDelayMillis = max(1, initialDelayMillis)
        self.multiplier = max(1, multiplier)
        self.maximumDelayMillis = max(self.initialDelayMillis, maximumDelayMillis)
        self.maxAttempts = maxAttempts
    }

    // attempt is 1-based: 1 -> initial delay, 2 -> initial * multiplier, capped.
    func delayMillis(forAttempt attempt: Int) -> Int64 {
        if attempt <= 1 { return initialDelayMillis }
        let exponent = min(attempt - 1, 30)
        let raw = Double(initialDelayMillis) * pow(multiplier, Double(exponent))
        if !raw.isFinite || raw >= Double(maximumDelayMillis) { return maximumDelayMillis }
        return min(maximumDelayMillis, max(initialDelayMillis, Int64(raw.rounded())))
    }

    // True if another attempt may start after `attempt` attempts have already been made.
    func shouldRetry(afterAttempt attempt: Int) -> Bool {
        guard let maxAttempts else { return true }
        return attempt < maxAttempts
    }
}
