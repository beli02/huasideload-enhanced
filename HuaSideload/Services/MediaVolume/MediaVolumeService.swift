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
    let mutatingOps: Set<String> = ["step"]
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
        guard let system, let reading = Optional(system.reading()), reading.available else {
            log("step failed: unavailable")
            return .failure(code: .novol)
        }
        guard let rawDirection = request.args["d"] as? NSNumber,
              CFGetTypeID(rawDirection) != CFBooleanGetTypeID() else {
            return .failure(code: .bad)
        }
        let direction = rawDirection.intValue
        guard direction == 1 || direction == -1 else { return .failure(code: .bad) }

        let requested = MediaVolumeMath.requested(before: reading.percent, direction: direction)
        guard requested != reading.percent else {
            return fail(.unchanged, before: reading, requested: requested, after: reading, applied: false)
        }
        let sent = system.setPercent(requested)
        if readbackDelayMillis > 0 {
            do {
                try await context.clock.sleep(min(readbackDelayMillis, max(0, context.remainingMillis() - 200)))
            } catch {
                return .failure(code: .canceled)
            }
        }
        let after = system.reading()
        let outcome = MediaVolumeStepper.classify(before: reading,
                                                  requested: requested,
                                                  after: after,
                                                  applied: sent)
        switch outcome {
        case .success(let result):
            stepCount += 1
            lastResult = "\(result.before)% -> \(result.after)% (\(result.route))"
            log("step ok route=\(result.route) before=\(result.before) requested=\(result.requested) readback=\(result.after)")
            return .ok(payload(reading: system.reading(), applied: result))
        case .failure(let error, let result):
            lastResult = "Failed: \(error)"
            log("step failed: \(error) route=\(result.route) before=\(result.before) requested=\(result.requested) readback=\(result.after)")
            return .failure(code: .volfail)
        }
    }

    private func fail(_ error: MediaVolumeError, before: MediaVolumeReading,
                      requested: Int, after: MediaVolumeReading, applied: Bool) -> ServicePayload {
        lastResult = "Failed: \(error)"
        log("step failed: \(error) route=\(before.route)->\(after.route) before=\(before.percent) requested=\(requested) readback=\(after.percent)")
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
                         applied: Bool) -> Outcome {
        let result = MediaVolumeStepResult(before: before.percent,
                                           requested: requested,
                                           after: after.percent,
                                           route: after.route,
                                           applied: applied && after.percent != before.percent)
        if !applied { return .failure(.writeFailed, result) }
        if after.route != before.route { return .failure(.routeChanged, result) }
        // No observed change is a failure even if the write reported success.
        if after.percent == before.percent { return .failure(.unchanged, result) }
        return .success(result)
    }
}
