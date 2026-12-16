import XCTest
@testable import HuaSideloadParsing

// Automated failure-scenario tests for the reliability/concurrency hardening:
// backoff, slow-service isolation, bounded queues, cancellation/cleanup, stale sessions,
// dedupe bounds/TTL, multi-package routing and reconnect cycles.
@MainActor
final class ReliabilityTests: XCTestCase {

    private final class ClockBox: @unchecked Sendable {
        var now: Int64 = 0
    }

    private func mutableClock() -> (clock: PlatformClock, box: ClockBox) {
        let box = ClockBox()
        let clock = PlatformClock(
            now: { box.now },
            sleep: { millis in
                guard millis > 0 else { return }
                try await Task.sleep(nanoseconds: UInt64(millis) * 1_000_000)
            }
        )
        return (clock, box)
    }

    // MARK: - Backoff

    func testBackoffDelaysDoubleAndCap() {
        let policy = BackoffPolicy(initialDelayMillis: 500, multiplier: 2, maximumDelayMillis: 5_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 1), 500)
        XCTAssertEqual(policy.delayMillis(forAttempt: 2), 1_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 3), 2_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 4), 4_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 5), 5_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 99), 5_000)
        XCTAssertEqual(policy.delayMillis(forAttempt: 0), 500)
        XCTAssertTrue(policy.shouldRetry(afterAttempt: 100), "nil maxAttempts keeps retrying at the capped delay")
    }

    func testBackoffBoundsAttemptsAndClampsInputs() {
        let bounded = BackoffPolicy(initialDelayMillis: 0, multiplier: 0.1, maximumDelayMillis: 0, maxAttempts: 2)
        XCTAssertEqual(bounded.delayMillis(forAttempt: 1), 1)
        XCTAssertEqual(bounded.delayMillis(forAttempt: 2), 1)
        XCTAssertEqual(bounded.maximumDelayMillis, 1)
        XCTAssertTrue(bounded.shouldRetry(afterAttempt: 1))
        XCTAssertFalse(bounded.shouldRetry(afterAttempt: 2))

        let huge = BackoffPolicy(initialDelayMillis: 1_000, multiplier: 1_000, maximumDelayMillis: 30_000, maxAttempts: 3)
        XCTAssertEqual(huge.delayMillis(forAttempt: 3), 30_000)
        XCTAssertEqual(huge.delayMillis(forAttempt: 100), 30_000)
    }

    // MARK: - Service isolation and concurrency

    func testSlowServiceDoesNotBlockUnrelatedServiceForSamePackage() async {
        let slow = SpyService(id: "slow", access: .open)
        slow.holdAll = true
        let h = Harness(services: [EchoService(), slow])
        defer { h.cleanup() }

        let slowTask = Task {
            await h.router.handle(h.message(sid: "s1", id: 1, dl: 3000, svc: "slow", op: "read", args: [:]), from: "pkg")
        }
        await waitUntil { slow.calls.count == 1 }
        XCTAssertEqual(slow.calls.count, 1)

        _ = await h.router.handle(h.message(sid: "s1", id: 2, dl: 1000, svc: "echo", op: "ping", args: ["m": "fast"]), from: "pkg")
        XCTAssertEqual(h.outbound.sent.count, 1, "the fast service answers while the slow one is still pending")
        XCTAssertEqual(h.response()["svc"] as? String, "echo")
        XCTAssertEqual(h.response()["id"] as? Int, 2)
        XCTAssertEqual((h.response()["d"] as? [String: Any])?["m"] as? String, "fast")

        slow.releaseAll()
        _ = await slowTask.value
        XCTAssertEqual(h.outbound.sent.count, 2)
        XCTAssertEqual(h.response(at: 1)["svc"] as? String, "slow")
        XCTAssertEqual(h.response(at: 1)["id"] as? Int, 1)
    }

    func testPerServiceInboxCapLeavesCapacityForOtherServices() async {
        let gate = SpyService(id: "gate", access: .open)
        gate.holdAll = true
        let h = Harness(services: [gate, EchoService()])
        defer { h.cleanup() }

        var tasks: [Task<Bool, Never>] = []
        for index in 0..<4 {
            tasks.append(Task {
                await h.router.handle(h.message(sid: "s1", id: index + 1, dl: 3000, svc: "gate", op: "read", args: ["i": index]), from: "pkg")
            })
        }
        await waitUntil { gate.calls.count == 4 }
        XCTAssertEqual(gate.calls.count, 4)

        _ = await h.router.handle(h.message(sid: "s1", id: 10, dl: 500, svc: "gate", op: "read", args: ["i": 10]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "busy")
        XCTAssertEqual(gate.calls.count, 4)

        // Same package, different service: still admitted despite the saturated gate service.
        _ = await h.router.handle(h.message(sid: "s1", id: 11, dl: 1000, svc: "echo", op: "ping", args: ["m": "ok"]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 11)

        gate.releaseAll()
        for task in tasks { _ = await task.value }
        // 4 gate successes + 1 busy rejection + 1 fast echo response.
        XCTAssertEqual(h.outbound.sent.count, 6)
        let okCount = h.outbound.sent.filter { (try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any])?["ok"] as? Int == 1 }.count
        XCTAssertEqual(okCount, 5)
    }

    func testOverallInboxBoundStillAppliesAcrossServices() async {
        let first = SpyService(id: "first", access: .open)
        let second = SpyService(id: "second", access: .open)
        first.holdAll = true
        second.holdAll = true
        let h = Harness(services: [first, second, EchoService()])
        defer { h.cleanup() }

        var tasks: [Task<Bool, Never>] = []
        for index in 0..<4 {
            tasks.append(Task {
                await h.router.handle(h.message(sid: "s1", id: index + 1, dl: 3000, svc: "first", op: "read", args: ["i": index]), from: "pkg")
            })
            tasks.append(Task {
                await h.router.handle(h.message(sid: "s1", id: index + 10, dl: 3000, svc: "second", op: "read", args: ["i": index]), from: "pkg")
            })
        }
        await waitUntil { first.calls.count == 4 && second.calls.count == 4 }
        XCTAssertEqual(first.calls.count + second.calls.count, 8)

        _ = await h.router.handle(h.message(sid: "s1", id: 30, dl: 500, svc: "echo", op: "ping", args: ["m": "x"]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "busy", "the total per-app inbox stays bounded at 8")

        first.releaseAll()
        second.releaseAll()
        for task in tasks { _ = await task.value }
        XCTAssertEqual(h.outbound.sent.count, 9)
    }

    // MARK: - Deadlines, cancellation and resource cleanup

    func testNonCooperativeServiceIsCutOffAtDeadlineAndSlotIsFreed() async {
        let stuck = SpyService(id: "stuck", access: .open) { _, _ in .ok(["late": 1]) }
        stuck.holdAll = true
        let h = Harness(services: [stuck])
        defer { h.cleanup() }

        _ = await h.router.handle(h.message(sid: "s1", id: 1, dl: 60, svc: "stuck", op: "read", args: ["i": 1]), from: "pkg")
        XCTAssertTrue(h.outbound.sent.isEmpty, "no response after the phone deadline")
        XCTAssertEqual(stuck.calls.count, 1)

        let second = Task {
            await h.router.handle(h.message(sid: "s1", id: 2, dl: 1000, svc: "stuck", op: "read", args: ["i": 2]), from: "pkg")
        }
        await waitUntil { stuck.calls.count == 2 }
        XCTAssertEqual(stuck.calls.count, 2, "the timed-out request released its inbox slot")
        stuck.releaseAll()
        _ = await second.value
        XCTAssertEqual(h.outbound.sent.count, 1)
        XCTAssertEqual(h.response()["id"] as? Int, 2, "the first request's late service result is never sent")
        XCTAssertEqual(h.response()["ok"] as? Int, 1)
    }

    func testConnectionLostImmediatelyReleasesWaitersEvenIfServiceIgnoresCancellation() async {
        let stuck = SpyService(id: "stuck", access: .open)
        stuck.holdAll = true
        let h = Harness(services: [stuck, EchoService()])
        defer { h.cleanup() }

        let work = Task {
            await h.router.handle(h.message(sid: "s1", id: 1, dl: 4000, svc: "stuck", op: "read", args: [:]), from: "pkg")
        }
        await waitUntil { stuck.calls.count == 1 }
        let started = h.router.clock.now()
        h.router.connectionLost()
        _ = await work.value
        let elapsed = h.router.clock.now() - started
        XCTAssertLessThan(elapsed, 500, "disconnect must not wait for a non-cooperative service's deadline")
        XCTAssertTrue(h.outbound.sent.isEmpty)
        XCTAssertEqual(stuck.lostCount, 1)

        // Recovery: a request reusing the same page session succeeds after reconnect.
        _ = await h.router.handle(h.message(sid: "s1", id: 2, dl: 1000), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 2)

        stuck.releaseAll()
        await waitUntil { stuck.calls.count == 1 }
    }

    func testNewSessionImmediatelyReleasesSupersededNonCooperativeRead() async {
        let stuck = SpyService(id: "stuck", access: .open)
        stuck.holdAll = true
        let h = Harness(services: [stuck, EchoService()])
        defer { h.cleanup() }

        let old = Task {
            await h.router.handle(h.message(sid: "a1", id: 1, dl: 4000, svc: "stuck", op: "read", args: [:]), from: "pkg")
        }
        await waitUntil { stuck.calls.count == 1 }

        let started = h.router.clock.now()
        _ = await h.router.handle(h.message(sid: "b2", id: 1, dl: 1000), from: "pkg")
        _ = await old.value
        XCTAssertLessThan(h.router.clock.now() - started, 500)
        XCTAssertEqual(h.outbound.sent.count, 1, "the superseded read sends nothing")
        XCTAssertEqual(h.response()["sid"] as? String, "b2")

        stuck.releaseAll()
    }

    func testRepeatedConnectionLostAndRecoveryCycles() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        for cycle in 1...5 {
            h.router.connectionLost()
            _ = await h.router.handle(h.message(sid: "s1", id: cycle, dl: 1000), from: "pkg")
            XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1, "cycle \(cycle)")
            XCTAssertEqual(h.lastResponse()["id"] as? Int, cycle)
        }
        XCTAssertEqual(h.outbound.sent.count, 5)
    }

    func testStaleSessionStaysStaleAcrossManyNewSessions() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(sid: "s000", id: 1), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)

        for index in 1...12 {
            let sid = String(format: "s%03d", index)
            _ = await h.router.handle(h.message(sid: sid, id: 1), from: "pkg")
            XCTAssertEqual(h.lastResponse()["sid"] as? String, sid)
        }

        _ = await h.router.handle(h.message(sid: "s000", id: 2), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "stale", "an old page session cannot hijack the current one")
        _ = await h.router.handle(h.message(sid: "s012", id: 3), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.lastResponse()["sid"] as? String, "s012")
    }

    func testOutboundTimeoutStaysWithinRemainingDeadline() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(sid: "s1", id: 1, dl: 250), from: "pkg")
        XCTAssertEqual(h.outbound.sent.count, 1)
        XCTAssertGreaterThan(h.outbound.sent[0].timeoutMillis, 0)
        XCTAssertLessThanOrEqual(h.outbound.sent[0].timeoutMillis, 250)
    }

    // MARK: - Dedupe TTL and bounds

    func testCompletedCommandDedupeExpiresAfterTTL() async {
        let (clock, box) = mutableClock()
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let h = Harness(services: [writer], clock: clock)
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")

        let request = h.message(sid: "s1", id: 1, dl: 3000, svc: "note", op: "write", args: ["v": 1], cid: "abc123")
        _ = await h.router.handle(request, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1)

        box.now += 600_000
        var duplicate = request
        duplicate["id"] = 2
        _ = await h.router.handle(duplicate, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1, "within the 10-minute TTL the cached result is returned")

        box.now += 1
        duplicate["id"] = 3
        _ = await h.router.handle(duplicate, from: "pkg")
        XCTAssertEqual(writer.calls.count, 2, "after the TTL the command may execute again")
    }

    func testDedupeTableIsBoundedAndEvictsOldestCompleted() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        let total = 130
        for index in 0..<total {
            let cid = String(format: "c%05d", index)
            _ = await h.router.handle(h.message(sid: "s1", id: index + 1, svc: "note", op: "write", args: [:], cid: cid), from: "pkg")
        }
        XCTAssertEqual(writer.calls.count, total)

        // The oldest entry was evicted once the table exceeded its 128-entry bound.
        _ = await h.router.handle(h.message(sid: "s1", id: 500, svc: "note", op: "write", args: [:], cid: "c00000"), from: "pkg")
        XCTAssertEqual(writer.calls.count, total + 1)
        // The newest entry is still cached.
        _ = await h.router.handle(h.message(sid: "s1", id: 501, svc: "note", op: "write", args: [:], cid: "c00129"), from: "pkg")
        XCTAssertEqual(writer.calls.count, total + 1)
    }

    // MARK: - Multi-package routing and isolation

    func testMultiPackageIsolationRoutingSessionsAndPermissions() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let slow = SpyService(id: "slow", access: .open)
        let h = Harness(services: [EchoService(), writer, slow])
        defer { h.cleanup() }
        let identityA = h.verify("com.a", fingerprint: "FP-A")
        let identityB = h.verify("com.b", fingerprint: "FP-B")
        h.permissions.setGrant(true, identity: identityA, serviceID: "note")

        // Same sid strings and ids are independent per package.
        _ = await h.router.handle(h.message(sid: "same1", id: 1, svc: "echo", op: "ping", args: ["m": "A"]), from: "com.a")
        XCTAssertEqual(h.outbound.sent.last?.package, "com.a")
        _ = await h.router.handle(h.message(sid: "same1", id: 1, svc: "echo", op: "ping", args: ["m": "B"]), from: "com.b")
        XCTAssertEqual(h.outbound.sent.last?.package, "com.b")
        XCTAssertEqual((h.lastResponse()["d"] as? [String: Any])?["m"] as? String, "B")

        // Retiring a session for A does not invalidate B's identically named session.
        _ = await h.router.handle(h.message(sid: "new2", id: 2, svc: "echo", op: "ping", args: ["m": "A2"]), from: "com.a")
        _ = await h.router.handle(h.message(sid: "same1", id: 3, svc: "echo", op: "ping", args: ["m": "B3"]), from: "com.b")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        _ = await h.router.handle(h.message(sid: "same1", id: 4, svc: "echo", op: "ping", args: ["m": "Ax"]), from: "com.a")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "stale")

        // A slow package does not block another package.
        slow.holdAll = true
        let slowTask = Task {
            await h.router.handle(h.message(sid: "new2", id: 5, dl: 3000, svc: "slow", op: "read", args: [:]), from: "com.a")
        }
        await waitUntil { slow.calls.count == 1 }
        _ = await h.router.handle(h.message(sid: "same1", id: 6, dl: 1000, svc: "echo", op: "ping", args: ["m": "Bfast"]), from: "com.b")
        XCTAssertEqual(h.outbound.sent.last?.package, "com.b")
        XCTAssertEqual((h.lastResponse()["d"] as? [String: Any])?["m"] as? String, "Bfast")
        slow.releaseAll()
        _ = await slowTask.value

        // Permissions and dedupe are scoped to the verified package/identity.
        _ = await h.router.handle(h.message(sid: "new2", id: 7, svc: "note", op: "write", args: [:], cid: "abc123"), from: "com.a")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(writer.calls.count, 1)
        XCTAssertEqual(writer.calls[0].context.identity, identityA)

        _ = await h.router.handle(h.message(sid: "same1", id: 8, svc: "note", op: "write", args: [:], cid: "abc123"), from: "com.b")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "denied", "B has no grant for note")
        XCTAssertEqual(writer.calls.count, 1)

        h.permissions.setGrant(true, identity: identityB, serviceID: "note")
        _ = await h.router.handle(h.message(sid: "same1", id: 9, svc: "note", op: "write", args: [:], cid: "abc123"), from: "com.b")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(writer.calls.count, 2, "same cid in a different verified app is a different command")
        XCTAssertEqual(writer.calls[1].context.identity, identityB)
        XCTAssertEqual(h.outbound.sent.last?.package, "com.b")
    }
}
