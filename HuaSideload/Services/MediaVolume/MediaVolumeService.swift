import Foundation
import Combine

// Default-off, opt-in iPhone media volume probe. Registered as a normal `.perApp` companion
// service (`mv`) so the existing router applies verified identity, per-app grant, global
// enable, one-in-flight mutation, `cid` deduplication and the shared deadline. Nothing here is
// reachable from Spotify: the watch sends `mv/step` only from its own debug action.
@MainActor
final class MediaVolumeService: CompanionService, ObservableObject {
    let id = "mv"
    let displayName = "iPhone volume"
    let access: ServiceAccess = .perApp
    let mutatingOps: Set<String> = ["step", "set"]
    let defaultEnabled = false

    private weak var host: CompanionServiceHost?
    private let system: MediaVolumeSystem?
    private let readbackDelayMillis: Int64

    @Published private(set) var lastResult = ""
    private(set) var stepCount = 0

    init(system: MediaVolumeSystem?, readbackDelayMillis: Int64 = 300) {
        self.system = system
        self.readbackDelayMillis = max(0, readbackDelayMillis)
    }

    var isAvailable: Bool {
        system != nil
    }

    var statusText: String {
        if !isAvailable { return "Not available on this device" }
        if let reading = system?.reading(), reading.available {
            return "Route \(MediaVolumeMath.halved(reading.route))"
        }
        return "No audio route"
    }

    func attach(host: CompanionServiceHost, registry: ServiceRegistry) {
        self.host = host
    }

    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        switch request.op {
        case "state":
            guard let reading = system?.reading(), reading.available else {
                return .failure(code: .novol)
            }
            return .ok(payload(reading: reading, applied: nil))
        case "step":
            return await step(request, context: context)
        case "set":
            return await setVolume(request, context: context)
        default:
            return .failure(code: .noop)
        }
    }

    private func payload(reading: MediaVolumeReading, applied: MediaVolumeStepResult?) -> [String: Any] {
        var data: [String: Any] = [
            "en": 1,
            "xp": reading.available ? 1 : 0,
            "vo": MediaVolumeMath.clampPercent(reading.percent),
            "rt": MediaVolumeMath.halved(reading.route)
        ]
        if let applied {
            data["ap"] = applied.applied ? 1 : 0
            data["bf"] = MediaVolumeMath.clampPercent(applied.before)
            data["rq"] = MediaVolumeMath.clampPercent(applied.requested)
            data["af"] = MediaVolumeMath.clampPercent(applied.after)
        }
        return data
    }

    private func step(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        guard let system, let initial = Optional(system.reading()), initial.available else {
            log("step failed: unavailable")
            return .failure(code: .novol)
        }
        guard let rawDirection = request.args["d"] as? NSNumber,
              CFGetTypeID(rawDirection) != CFBooleanGetTypeID() else {
            return .failure(code: .bad)
        }
        let direction = rawDirection.intValue
        guard direction == 1 || direction == -1 else { return .failure(code: .bad) }

        // One explicit tap gets one write. The active session supplies its starting level.
        let initialDiagnostics = system.volumeDiagnostics()
        let verificationMillis = min(readbackDelayMillis, max(0, context.remainingMillis() - 200))
        let writeReport = await system.step(direction, matching: initial,
                                            verifyForMillis: verificationMillis) {
            context.remainingMillis() > 0
        }
        return finish(writeReport, initial: initial, initialDiagnostics: initialDiagnostics, system: system)
    }

    private func setVolume(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        guard let system, let initial = Optional(system.reading()), initial.available else {
            log("set failed: unavailable")
            return .failure(code: .novol)
        }
        guard let rawTarget = request.args["v"] as? NSNumber,
              CFGetTypeID(rawTarget) != CFBooleanGetTypeID() else {
            return .failure(code: .bad)
        }
        let target = rawTarget.intValue
        guard target >= 0, target <= 100 else { return .failure(code: .bad) }

        let initialDiagnostics = system.volumeDiagnostics()
        let verificationMillis = min(readbackDelayMillis, max(0, context.remainingMillis() - 200))
        let writeReport = await system.set(target, matching: initial,
                                           verifyForMillis: verificationMillis) {
            context.remainingMillis() > 0
        }
        return finish(writeReport, initial: initial, initialDiagnostics: initialDiagnostics, system: system)
    }

    private func finish(_ writeReport: MediaVolumeWriteReport, initial: MediaVolumeReading,
                        initialDiagnostics: String, system: MediaVolumeSystem) -> ServicePayload {
        let write = writeReport.outcome
        let reading = writeReport.before
        let requested = writeReport.target
        let diagnostics = system.volumeDiagnostics()
        if !initialDiagnostics.isEmpty || !diagnostics.isEmpty {
            log("probe before[\(initialDiagnostics)] after[\(diagnostics)]")
        }
        if initial.percent != reading.percent {
            log("level refreshed on activation: inactive=\(initial.percent) active=\(reading.percent)")
        }
        if write == .atLimit {
            let restored = writeReport.after
            lastResult = "At limit: \(reading.percent)%"
            log("step at limit route=\(reading.route) before=\(reading.percent) target=\(requested) after=\(reading.percent)")
            logPostRestoreIfDifferent(active: reading, restored: restored)
            return .ok(payload(reading: reading, applied: MediaVolumeStepResult(before: reading.percent,
                requested: requested, after: reading.percent, route: reading.route, applied: false)))
        }
        guard write == .assigned, let whileActive = writeReport.whileActive else {
            return failWrite(write, before: reading, target: requested, after: writeReport.after)
        }
        // The session is active during this readback. A reading taken after restore can be
        // stale (for example 0 while locked), so it is diagnostic only.
        let outcome = MediaVolumeStepper.classify(before: reading,
                                                  requested: requested,
                                                  after: whileActive,
                                                  write: write)
        switch outcome {
        case .success(let result):
            stepCount += 1
            lastResult = "\(result.before)% -> \(result.after)% (\(result.route))"
            log("step ok route=\(result.route) before=\(result.before) target=\(result.requested) after=\(result.after)")
            logPostRestoreIfDifferent(active: whileActive, restored: writeReport.after)
            return .ok(payload(reading: whileActive, applied: result))
        case .failure(let error, let result):
            lastResult = "Failed: \(error)"
            log("step failed: \(error) route=\(reading.route)->\(whileActive.route) before=\(result.before) target=\(requested) after=\(result.after)")
            return .failure(code: .volfail)
        }
    }

    private func logPostRestoreIfDifferent(active: MediaVolumeReading, restored: MediaVolumeReading) {
        guard restored.percent != active.percent || !active.matchesOutput(restored) else { return }
        log("post-restore diagnostic active=\(active.percent)% activeRoute=\(active.route) restored=\(restored.percent)% restoredRoute=\(restored.route) (not used for verification)")
    }

    private func failWrite(_ write: MediaVolumeWriteOutcome, before: MediaVolumeReading,
                           target: Int, after: MediaVolumeReading) -> ServicePayload {
        let reason = write.stopReason ?? "write failed"
        lastResult = "Failed: \(reason)"
        log("step failed: \(reason) route=\(before.route)->\(after.route) before=\(before.percent) target=\(target) after=\(after.percent)")
        return .failure(code: .volfail)
    }

    private func log(_ text: String) {
        host?.log(.info, "iPhone volume \(text)")
    }
}

// Pure classification so the readback rules are testable off-device.
enum MediaVolumeStepper {
    enum Outcome: Equatable {
        case success(MediaVolumeStepResult)
        case failure(MediaVolumeError, MediaVolumeStepResult)
    }

    static func classify(before: MediaVolumeReading,
                         requested: Int,
                         after: MediaVolumeReading,
                         write: MediaVolumeWriteOutcome) -> Outcome {
        let applied = write == .assigned
        let result = MediaVolumeStepResult(before: before.percent,
                                           requested: requested,
                                           after: after.percent,
                                           route: after.route,
                                           applied: applied && after.percent != before.percent)
        if !applied { return .failure(.writeFailed, result) }
        if !before.matchesOutput(after) {
            return .failure(.routeChanged, result)
        }
        // No observed change is a failure even if the write reported success.
        if after.percent == before.percent { return .failure(.unchanged, result) }
        // Readback must move in the requested direction.
        if requested > before.percent {
            guard after.percent > before.percent else { return .failure(.wrongDirection, result) }
        } else if requested < before.percent {
            guard after.percent < before.percent else { return .failure(.wrongDirection, result) }
        } else {
            return .failure(.unchanged, result)
        }
        // Readback must land near the target, within one hardware-volume step.
        guard abs(after.percent - requested) <= MediaVolumeMath.hardwareStepTolerancePercent else {
            return .failure(.overshoot, result)
        }
        return .success(result)
    }
}
