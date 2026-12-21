import Foundation

// Native iPhone media-volume probe. The provider is deliberately separate from Spotify
// Connect volume: it changes the phone's current audio route volume only when the user
// explicitly enables this service and sends the debug step.
struct MediaVolumeReading: Equatable {
    var percent: Int
    var route: String
    var available: Bool
    var outputUIDs: [String] = []

    func matchesOutput(_ other: MediaVolumeReading) -> Bool {
        available && other.available && route == other.route && outputUIDs == other.outputUIDs
    }
}

// Typed result of the provider write attempt. Only `.assigned` means the slider was
// actually assigned; every other case is an exact, loggable stop reason.
enum MediaVolumeWriteOutcome: Error, Equatable {
    case assigned
    case atLimit
    case missingSlider
    case outputChanged
    case startingLevelChanged
    case expired
    case canceled
    case sessionBusy
    case activationFailed
    case cleanupFailed

    var stopReason: String? {
        switch self {
        case .assigned, .atLimit: return nil
        case .missingSlider: return "missing slider"
        case .outputChanged: return "output changed"
        case .startingLevelChanged: return "starting level changed"
        case .expired: return "expired"
        case .canceled: return "canceled"
        case .sessionBusy: return "audio session in use by another Hua feature"
        case .activationFailed: return "audio session activation failed"
        case .cleanupFailed: return "audio session cleanup failed"
        }
    }
}

struct MediaVolumeWriteReport: Equatable {
    let outcome: MediaVolumeWriteOutcome
    let before: MediaVolumeReading
    let target: Int
    let whileActive: MediaVolumeReading?
    let after: MediaVolumeReading
}

// Plain configuration snapshot so session arbitration stays testable off-device.
struct MediaVolumeAudioConfiguration: Equatable {
    let category: String
    let mode: String
    let options: UInt
}

@MainActor
protocol MediaVolumeAudioSession: AnyObject {
    func configuration() -> MediaVolumeAudioConfiguration
    func configureProbe() throws   // .playback + .mixWithOthers, before activation
    func activate() throws
    func deactivate() throws
    func restore(_ configuration: MediaVolumeAudioConfiguration) throws
}

// All Hua features that change AVAudioSession reserve it before making any changes.
@MainActor
final class AudioSessionOwnership {
    static let shared = AudioSessionOwnership()
    private var owner: UUID?

    func acquire() -> UUID? {
        guard owner == nil else { return nil }
        let token = UUID()
        owner = token
        return token
    }

    func release(_ token: UUID) {
        if owner == token { owner = nil }
    }
}

@MainActor
final class MediaVolumeAudioSessionLease {
    private let session: MediaVolumeAudioSession
    private let prior: MediaVolumeAudioConfiguration
    private let ownership: AudioSessionOwnership
    private let token: UUID
    private var released = false

    private init(session: MediaVolumeAudioSession, prior: MediaVolumeAudioConfiguration,
                 ownership: AudioSessionOwnership, token: UUID) {
        self.session = session
        self.prior = prior
        self.ownership = ownership
        self.token = token
    }

    static func acquire(session: MediaVolumeAudioSession,
                        ownership: AudioSessionOwnership) -> Result<MediaVolumeAudioSessionLease, MediaVolumeWriteOutcome> {
        guard let token = ownership.acquire() else { return .failure(.sessionBusy) }
        let prior = session.configuration()
        do {
            try session.configureProbe()
            try session.activate()
        } catch {
            defer { ownership.release(token) }
            do { try session.restore(prior) } catch { return .failure(.cleanupFailed) }
            return .failure(.activationFailed)
        }
        return .success(MediaVolumeAudioSessionLease(session: session, prior: prior,
                                                     ownership: ownership, token: token))
    }

    // Returns nil when cleanup succeeded; cleanupFailed when either release step failed.
    func release() -> MediaVolumeWriteOutcome? {
        guard !released else { return nil }
        released = true
        defer { ownership.release(token) }
        // While the find-phone ring holds the shared session (D-068), never setActive(false) on it:
        // that is what killed the next background ring. Restore the ring's category and ask it to
        // take the session back instead.
        if FindPhoneAudioHold.isHolding {
            var failed = false
            do { try session.restore(prior) } catch { failed = true }
            FindPhoneAudioHold.requestReArm("media volume probe")
            return failed ? .cleanupFailed : nil
        }
        var failed = false
        do { try session.deactivate() } catch { failed = true }
        do { try session.restore(prior) } catch { failed = true }
        return failed ? .cleanupFailed : nil
    }

    var isReleased: Bool { released }
}

@MainActor
protocol MediaVolumeSystem: AnyObject {
    func reading() -> MediaVolumeReading
    func volumeDiagnostics() -> String
    func step(_ direction: Int, matching expected: MediaVolumeReading,
                    verifyForMillis: Int64,
                    requestIsValid: () -> Bool) async -> MediaVolumeWriteReport
    func set(_ target: Int, matching expected: MediaVolumeReading,
             verifyForMillis: Int64,
             requestIsValid: () -> Bool) async -> MediaVolumeWriteReport
}

extension MediaVolumeSystem {
    func volumeDiagnostics() -> String { "" }
}

// State guard rechecked on the main actor immediately before the one slider assignment.
@MainActor
enum MediaVolumeAssignment {
    static func perform(session: MediaVolumeAudioSession,
                        ownership: AudioSessionOwnership,
                        expected: MediaVolumeReading,
                        targetPercent: (Int) -> Int,
                        verifyForMillis: Int64,
                        reading: () -> MediaVolumeReading,
                        requestIsValid: () -> Bool,
                        prepareSlider: @MainActor () async -> ((Int) -> Void)?) async -> MediaVolumeWriteReport {
        var before = expected
        var target = expected.percent

        func report(_ outcome: MediaVolumeWriteOutcome,
                    whileActive: MediaVolumeReading? = nil) -> MediaVolumeWriteReport {
            MediaVolumeWriteReport(outcome: outcome, before: before, target: target,
                                   whileActive: whileActive, after: reading())
        }

        if Task.isCancelled { return report(.canceled) }
        guard requestIsValid() else { return report(.expired) }
        guard expected.matchesOutput(reading()) else { return report(.outputChanged) }

        let lease: MediaVolumeAudioSessionLease
        switch MediaVolumeAudioSessionLease.acquire(session: session, ownership: ownership) {
        case .failure(let outcome):
            return report(outcome)
        case .success(let acquired):
            lease = acquired
        }

        func finish(_ outcome: MediaVolumeWriteOutcome,
                    whileActive: MediaVolumeReading? = nil) -> MediaVolumeWriteReport {
            let cleanup = lease.release()
            return report(cleanup ?? outcome, whileActive: whileActive)
        }

        // Let activation update the exposed output level before calculating the target.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        before = reading()
        guard expected.matchesOutput(before) else { return finish(.outputChanged) }
        target = MediaVolumeMath.clampPercent(targetPercent(before.percent))

        let assign = target == before.percent ? nil : await prepareSlider()
        let current = reading()
        guard before.matchesOutput(current) else { return finish(.outputChanged) }
        guard current.percent == before.percent else { return finish(.startingLevelChanged) }
        if Task.isCancelled { return finish(.canceled) }
        guard requestIsValid() else { return finish(.expired) }
        if target == before.percent { return finish(.atLimit) }
        guard let assign else { return finish(.missingSlider) }
        assign(target)

        if verifyForMillis > 0 {
            do {
                try await Task.sleep(for: .milliseconds(verifyForMillis))
            } catch {
                return finish(.canceled)
            }
        }
        if Task.isCancelled { return finish(.canceled) }
        guard requestIsValid() else { return finish(.expired) }
        return finish(.assigned, whileActive: reading())
    }
}

enum MediaVolumeError: Error, Equatable {
    case unavailable
    case blocked
    case unchanged
    case wrongDirection
    case overshoot
    case routeChanged
    case writeFailed
}

struct MediaVolumeStepResult: Equatable {
    let before: Int
    let requested: Int
    let after: Int
    let route: String
    let applied: Bool
}

enum MediaVolumeSourceResolver {
    // Background/locked iOS 18+ can leave AVAudioSession.outputVolume stale at 0.
    // Recover from the retained MPVolumeView slider, then the system notification.
    static func percent(slider: Int?, session: Int, notified: Int?) -> Int {
        var chosen = slider ?? session
        if chosen == 0 {
            if let notified {
                chosen = notified
            } else if session > 0 {
                chosen = session
            }
        }
        return MediaVolumeMath.clampPercent(chosen)
    }
}

enum MediaVolumeMath {
    // One sixteenth matches the hardware volume increment used by the source plugin.
    static let stepPercent = 6
    // Accept readback within one hardware step of the target, never a jump to another level.
    static let hardwareStepTolerancePercent = stepPercent

    static func clampPercent(_ value: Int) -> Int {
        min(100, max(0, value))
    }

    static func requested(before: Int, direction: Int) -> Int {
        clampPercent(before + (direction < 0 ? -stepPercent : stepPercent))
    }

    static func halved(_ text: String) -> String {
        guard text.utf8.count > 80 else { return text }
        return ProtocolCodec.truncateUTF8(text, maxBytes: 80)
    }
}

// Source attribution for the MPVolumeView set/readback technique:
// https://github.com/boogie/cordova-plugin-boogie-volumebuttons
// Revision 8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c (v1.1.0), MIT license,
// Copyright (c) 2026 András Bártházi. Full notice in docs/THIRD_PARTY_NOTICES.md.
// Direct main-queue slider.value assignment reviewed from:
// https://github.com/yosemiteyss/flutter_volume_controller (MIT, Copyright (c) 2022 yosemiteyss).
enum MediaVolumeAttribution {
    static let repository = "https://github.com/boogie/cordova-plugin-boogie-volumebuttons"
    static let revision = "8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c"
    static let license = "MIT"
}
