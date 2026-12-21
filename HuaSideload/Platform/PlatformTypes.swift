import Foundation
import Dispatch

// Shared types for the companion platform. Pure Foundation so the routing, permission and
// serialization rules can be unit-tested with `swift test` without a watch or an iPhone.

enum ServiceAccess: String, Equatable {
    case open       // Echo diagnostics only
    case perApp     // every real service; needs verified identity + explicit per-app grant
}

// Request origin inside the phone. Watch-app requests use the router's identity and
// per-app grants; internal features (the native Music card) are authorized separately by
// their owning feature and must not rotate or cancel a watch app's Spotify page session.
enum ServiceClient: Equatable {
    case watchApp
    case musicCard
}

enum ServiceErrorCode: String, Equatable {
    case bad, ver, nosvc, noop, auth, reauth, premium, nodevice, novol, volfail
    case rate, quota, net, api
    case tooBig = "too_big"
    case busy, disabled, unverified, denied, stale, timeout, canceled
}

enum ServicePayload {
    case ok([String: Any])
    case failure(code: ServiceErrorCode, message: String? = nil)

    var errorCode: ServiceErrorCode? {
        if case .failure(let code, _) = self { return code }
        return nil
    }

    var data: [String: Any]? {
        if case .ok(let data) = self { return data }
        return nil
    }

    var isSuccess: Bool {
        if case .ok = self { return true }
        return false
    }
}

struct ServiceRequest {
    let version: Int
    let id: Int
    let sid: String
    let cid: String?
    let op: String
    let args: [String: Any]
}

struct ServiceDeadline: Equatable {
    let atMillis: Int64

    func remainingMillis(clock: PlatformClock) -> Int64 {
        max(0, atMillis - clock.now())
    }
}

struct PlatformClock {
    let now: () -> Int64
    let sleep: (Int64) async throws -> Void

    static let live = PlatformClock(
        now: { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
        sleep: { millis in
            guard millis > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(millis) * 1_000_000)
        }
    )
}

struct ServiceContext {
    let identity: VerifiedAppIdentity?
    let sessionID: String
    let deadline: ServiceDeadline
    let clock: PlatformClock
    let package: String
    let client: ServiceClient

    init(identity: VerifiedAppIdentity?,
         sessionID: String,
         deadline: ServiceDeadline,
         clock: PlatformClock,
         package: String,
         client: ServiceClient = .watchApp) {
        self.identity = identity
        self.sessionID = sessionID
        self.deadline = deadline
        self.clock = clock
        self.package = package
        self.client = client
    }

    func remainingMillis() -> Int64 {
        deadline.remainingMillis(clock: clock)
    }
}

@MainActor
protocol CompanionServiceHost: AnyObject {
    func log(_ kind: LogKind, _ text: @autoclosure () -> String)
}

@MainActor
protocol CompanionService: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var access: ServiceAccess { get }
    var statusText: String { get }
    var mutatingOps: Set<String> { get }
    var defaultEnabled: Bool { get }
    func attach(host: CompanionServiceHost, registry: ServiceRegistry)
    func connectionLost()
    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload
}

@MainActor
extension CompanionService {
    var mutatingOps: Set<String> { [] }
    var defaultEnabled: Bool { true }
    var statusText: String { "" }
    func attach(host: CompanionServiceHost, registry: ServiceRegistry) {}
    func connectionLost() {}
}
