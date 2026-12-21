import Foundation

// Find-phone ring: recovery policy for the shared AVAudioSession.
//
// Field behaviour this exists for (build 19 log): the ring is prepared at launch with
// `.playback` + `.duckOthers` and then sits silent. The moment *any* audio takes the hardware
// (Spotify over the music card, the watch speaker/call teardown, a crown volume step) the session
// stops being "active audio"; iOS hands it to the new player. Our code never noticed, so the next
// ring from a background BLE wake called setActive/engine.start() on a dead session, failed
// silently, and logged "ringing". The manual in-app ring fixed it only because it re-activates the
// session in the foreground.
//
// The policy therefore is: notice every moment the session is taken away (interruption, route
// loss, one of our own features deactivating it, or a failed start) and re-arm it, retrying a few
// times. Everything here is plain Swift so `swift test` covers the whole state machine; the tone
// in FindMyPhoneFeature.swift only executes the returned actions.

/// What the ring learns about the shared audio session.
enum FindPhoneAudioEvent: Equatable {
    /// setCategory + setActive succeeded: the session is ours again.
    case sessionArmed
    /// setCategory/setActive (or the engine start that needed them) failed.
    case activationFailed
    /// iOS took the hardware for another app (AVAudioSession.interruptionNotification .began).
    case interruptionBegan
    /// That other audio ended (interruption .ended). `wantsResume` is the system's `.shouldResume`
    /// hint; it is recorded but not acted on: re-arming is wanted either way, because a session that
    /// is merely "not interrupted" is still not active audio and cannot ring from the background.
    case interruptionEnded(wantsResume: Bool)
    /// The output device went away (route change .oldDeviceUnavailable).
    case routeLost
    /// An output device came back (route change .newDeviceAvailable): try to take the session again.
    case deviceAvailable
    /// Another Hua feature (or our own volume probe) deactivated or retook the shared session.
    case sessionDeactivatedElsewhere
}

/// What the tone has to do. One action per step, in order.
enum FindPhoneAudioAction: Equatable {
    /// setCategory(.playback, .duckOthers) + setActive(true), then report .sessionArmed/.activationFailed.
    case activateSession
    /// Start (or keep) the alarm engine.
    case startTone
    /// Stop the alarm engine, keeping the session armed.
    case stopTone
    /// Wait, then activate again. `attempt` counts the failures so far (1 = the first retry).
    case retryActivation(attempt: Int, afterMillis: Int)
}

/// How the ring currently sees the session.
enum FindPhoneSessionHold: Equatable {
    /// Nothing to protect (never armed).
    case idle
    /// Session active and not sounding: ready for a background BLE wake.
    case armed
    /// The ring is sounding; our own features must not deactivate the session.
    case ringing
    /// The hardware was taken from us; waiting to re-arm.
    case suspended
}

/// Retry ladder for taking the session back. A background BLE wake grants seconds, not minutes, so
/// the ladder is short and quick; each step is logged so a field log shows which attempt worked.
enum FindPhoneAudioRetry {
    static let delaysMillis: [Int] = [150, 400, 900]

    /// Delay before the next activation attempt, or nil when the ladder is spent.
    static func delayAfterFailure(_ failures: Int) -> Int? {
        guard failures >= 1, failures <= delaysMillis.count else { return nil }
        return delaysMillis[failures - 1]
    }

    /// The first try plus every retry.
    static var maxAttempts: Int { delaysMillis.count + 1 }
}

/// The whole recovery policy, free of AVFoundation so it can be unit-tested.
struct FindPhoneAudioArbiter {
    private(set) var hold: FindPhoneSessionHold = .idle
    private(set) var isArmed = false
    /// The user asked to ring and no stop has come yet.
    private(set) var wantsRing = false
    /// Activation failures in the current attempt (reset by a successful activation or a new ring).
    private(set) var activationFailures = 0
    /// The last event handled, for the Log tab and for tests.
    private(set) var lastEvent: FindPhoneAudioEvent?

    /// The user (or the watch) asked to ring.
    mutating func ringRequested() -> [FindPhoneAudioAction] {
        wantsRing = true
        activationFailures = 0
        if isArmed {
            hold = .ringing
            return [.startTone]
        }
        return [.activateSession, .startTone]
    }

    /// The ring ended. The session stays armed: stop no longer deactivates it (D-065).
    mutating func ringEnded() -> [FindPhoneAudioAction] {
        wantsRing = false
        activationFailures = 0
        hold = isArmed ? .armed : .idle
        return [.stopTone]
    }

    mutating func handle(_ event: FindPhoneAudioEvent) -> [FindPhoneAudioAction] {
        lastEvent = event
        switch event {
        case .sessionArmed:
            isArmed = true
            activationFailures = 0
            hold = wantsRing ? .ringing : .armed
            return []

        case .activationFailed:
            isArmed = false
            hold = .suspended
            activationFailures += 1
            guard let delay = FindPhoneAudioRetry.delayAfterFailure(activationFailures) else {
                // Ladder spent: leave the state honest so the feature reports a silent ring.
                return []
            }
            return [.retryActivation(attempt: activationFailures, afterMillis: delay)]

        case .interruptionBegan:
            isArmed = false
            hold = .suspended
            return wantsRing ? [.stopTone] : []

        case .interruptionEnded:
            // The other audio stopped: exactly the moment the manual re-arm used to fix by hand.
            isArmed = false
            return wantsRing ? [.activateSession, .startTone] : [.activateSession]

        case .routeLost:
            isArmed = false
            hold = .suspended
            return wantsRing ? [.stopTone, .activateSession, .startTone] : [.activateSession]

        case .deviceAvailable:
            guard !isArmed else { return [] }
            return [.activateSession]

        case .sessionDeactivatedElsewhere:
            isArmed = false
            return wantsRing ? [.activateSession, .startTone] : [.activateSession]
        }
    }
}

/// Whether the find-phone ring is keeping the shared AVAudioSession active, plus the way other Hua
/// features ask it to take the session back after they had to change or deactivate it.
///
/// Two of our own paths used to kill the ring's session: `WatchSpeaker.finish()` deactivated it
/// after a call, and the media-volume probe activated/deactivated it on every volume step. They now
/// skip the deactivation while the ring holds the session and ask for a re-arm instead.
@MainActor
enum FindPhoneAudioHold {
    /// True from the first successful activation until the app ends.
    private(set) static var isHolding = false
    private static var reArmObservers: [UUID: (String) -> Void] = [:]

    static func setHolding(_ holding: Bool) { isHolding = holding }

    /// Registers the ring's re-arm handler; the reason is the feature that gave the session back.
    static func addReArmObserver(_ body: @escaping (String) -> Void) -> UUID {
        let id = UUID()
        reArmObservers[id] = body
        return id
    }

    static func removeObserver(_ id: UUID) {
        reArmObservers[id] = nil
    }

    /// Asks the ring to activate the session again. Returns whether anything was listening.
    @discardableResult
    static func requestReArm(_ reason: String) -> Bool {
        guard !reArmObservers.isEmpty else { return false }
        for body in reArmObservers.values { body(reason) }
        return true
    }

    /// Test hook: forgets the hold and every observer.
    static func reset() {
        isHolding = false
        reArmObservers.removeAll()
    }
}