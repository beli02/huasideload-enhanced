import XCTest
@testable import HuaSideloadParsing

final class FakeMediaVolumeSystem: MediaVolumeSystem {
    var current: MediaVolumeReading
    var applyWrites = true
    var routeAfterWrite: String?
    private(set) var writes: [Int] = []

    init(percent: Int = 40, route: String = "Speaker:iPhone") {
        current = MediaVolumeReading(percent: percent, route: route, available: true)
    }

    func reading() -> MediaVolumeReading {
        current
    }

    func setPercent(_ percent: Int) -> Bool {
        writes.append(percent)
        guard applyWrites else { return true }
        current.percent = percent
        if let routeAfterWrite { current.route = routeAfterWrite }
        return true
    }
}

@MainActor
final class MediaVolumeTests: XCTestCase {
    private func makeService(_ system: FakeMediaVolumeSystem,
                             delay: Int64 = 0) -> MediaVolumeService {
        MediaVolumeService(system: system, readbackDelayMillis: delay)
    }

    func testStepChangesVolumeAndReportsReadback() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let clock = MutableClock()
        let result = await service.handle(request("step", args: ["d": 1], cid: "mvstep01"),
                                          context: makeContext(clock: clock.clock, deadlineMillis: 3000))
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(system.writes, [46])
        XCTAssertEqual(result.data?["bf"] as? Int, 40)
        XCTAssertEqual(result.data?["rq"] as? Int, 46)
        XCTAssertEqual(result.data?["af"] as? Int, 46)
        XCTAssertEqual(result.data?["rt"] as? String, "Speaker:iPhone")
    }

    func testUnchangedReadbackIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        system.applyWrites = false
        let service = makeService(system)
        let result = await service.handle(request("step", args: ["d": 1], cid: "mvstep02"),
                                          context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
        XCTAssertEqual(system.writes, [46], "a failing readback must still be one explicit write")
    }

    func testRouteChangeIsFailure() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        system.routeAfterWrite = "BluetoothA2DP:Headphones"
        let service = makeService(system)
        let result = await service.handle(request("step", args: ["d": 1], cid: "mvstep03"),
                                          context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(result.errorCode, ServiceErrorCode.volfail)
    }

    func testDefaultOffDeniedAndEnabledRouterGates() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let h = Harness(services: [service], knownPackages: ["com.vesstra.watchplayer"])
        defer { h.cleanup() }
        let identity = h.verify("com.vesstra.watchplayer")
        XCTAssertFalse(h.registry.isEnabled(serviceID: "mv"), "provider must be off by default")
        h.permissions.setGrant(true, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": 1], cid: "mvstep04"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response()["e"] as? String, "disabled")
        XCTAssertTrue(system.writes.isEmpty)

        h.registry.setEnabled(true, serviceID: "mv")
        h.permissions.setGrant(false, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": 1], cid: "mvstep06"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response(at: h.outbound.sent.count - 1)["e"] as? String, "denied")
        XCTAssertTrue(system.writes.isEmpty)

        h.permissions.setGrant(true, identity: identity, serviceID: "mv")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": 1], cid: "mvstep07"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(h.response(at: h.outbound.sent.count - 1)["ok"] as? Int, 1)
        XCTAssertEqual(system.writes, [46])
    }

    func testDuplicateCidExecutesOneStep() async {
        let system = FakeMediaVolumeSystem(percent: 40)
        let service = makeService(system)
        let h = Harness(services: [service], knownPackages: ["com.vesstra.watchplayer"])
        defer { h.cleanup() }
        let identity = h.verify("com.vesstra.watchplayer")
        h.registry.setEnabled(true, serviceID: "mv")
        h.permissions.setGrant(true, identity: identity, serviceID: "mv")

        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": 1], cid: "mvstep08"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        _ = await h.router.handle(h.message(svc: "mv", op: "step", args: ["d": 1], cid: "mvstep08"),
                                  from: "com.vesstra.watchplayer", claimedFingerprint: "FP1")
        XCTAssertEqual(system.writes, [46], "duplicate cid must not move volume twice")
    }

    func testUnavailableProviderAndBadDirection() async {
        let service = MediaVolumeService(system: nil, readbackDelayMillis: 0)
        let unavailable = await service.handle(request("step", args: ["d": 1], cid: "mvstep09"),
                                               context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(unavailable.errorCode, ServiceErrorCode.novol)

        let system = FakeMediaVolumeSystem()
        let ready = makeService(system)
        let bad = await ready.handle(request("step", args: ["d": 0], cid: "mvstep10"),
                                     context: makeContext(clock: MutableClock().clock, deadlineMillis: 3000))
        XCTAssertEqual(bad.errorCode, ServiceErrorCode.bad)
        XCTAssertTrue(system.writes.isEmpty)
    }

}