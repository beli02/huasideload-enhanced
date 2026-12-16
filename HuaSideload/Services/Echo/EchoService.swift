import Foundation

// Phase 1 diagnostic service. Open access so protocol, deadline, cancellation and size
// behaviour can be tested before any sensitive service (or watch app) exists.
// It never touches the network, tokens, files or watch state.
@MainActor
final class EchoService: CompanionService {
    let id = "echo"
    let displayName = "Echo (diagnostics)"
    let access: ServiceAccess = .open
    let mutatingOps: Set<String> = []

    private(set) var statusText: String = "Ready"
    private var handledCount = 0

    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        handledCount += 1
        switch request.op {
        case "ping":
            let text: String
            if let raw = request.args["m"] {
                guard let value = raw as? String else { return .failure(code: .bad) }
                text = value
            } else {
                text = ""
            }
            guard text.utf8.count <= 320 else { return .failure(code: .bad) }
            let bounded = ProtocolCodec.truncateUTF8(text, maxBytes: 160)
            let now = Int(Date().timeIntervalSince1970 * 1000)
            statusText = "Last ping ok"
            return .ok(["m": bounded, "n": now])

        case "fail":
            guard let raw = request.args["e"] as? String, let code = ServiceErrorCode(rawValue: raw) else {
                return .failure(code: .bad)
            }
            statusText = "Last failure: \(raw)"
            return .failure(code: code)

        case "slow":
            guard let ms = request.args["ms"] as? Int, (0...3000).contains(ms) else {
                return .failure(code: .bad)
            }
            if ms > 0 {
                do {
                    try await context.clock.sleep(Int64(ms))
                } catch {
                    return .failure(code: .canceled)
                }
            }
            if Task.isCancelled { return .failure(code: .canceled) }
            statusText = "Slow test done"
            return .ok(["done": 1])

        case "batch":
            guard let count = request.args["n"] as? Int, (0...20).contains(count) else {
                return .failure(code: .bad)
            }
            statusText = "Batch ok"
            return .ok(["n": count, "ok": 1])

        default:
            return .failure(code: .noop)
        }
    }

    func connectionLost() {
        statusText = "Ready"
    }
}
