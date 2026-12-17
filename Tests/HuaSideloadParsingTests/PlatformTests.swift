import XCTest
@testable import HuaSideloadParsing

@MainActor
final class RecorderOutbound: PlatformOutbound {
    struct Sent {
        let data: Data
        let package: String
        let timeoutMillis: Int
    }
    private(set) var sent: [Sent] = []

    func sendPlatformMessage(_ data: Data, to package: String, timeoutMillis: Int) async -> Bool {
        sent.append(Sent(data: data, package: package, timeoutMillis: timeoutMillis))
        return true
    }
}

@MainActor
final class StubIdentityVerifier: AppIdentityVerifier {
    var statuses: [String: AppIdentityStatus] = [:]
    var lastClaimedFingerprint: String?

    func status(for package: String, claimedFingerprint: String?) -> AppIdentityStatus {
        lastClaimedFingerprint = claimedFingerprint
        return statuses[package] ?? .unknown(package: package)
    }

    func installedStatuses(for packages: [String]) -> [AppIdentityStatus] {
        packages.sorted().map { statuses[$0] ?? .unknown(package: $0) }
    }
}

@MainActor
final class SpyService: CompanionService {
    let id: String
    let displayName: String
    let access: ServiceAccess
    let mutatingOps: Set<String>
    var defaultEnabled = true
    var statusText = ""
    var calls: [(request: ServiceRequest, context: ServiceContext)] = []
    var handler: @MainActor (ServiceRequest, ServiceContext) async -> ServicePayload
    var holdAll = false
    var held: [CheckedContinuation<Void, Never>] = []
    var lostCount = 0

    init(id: String = "note",
         access: ServiceAccess = .perApp,
         mutatingOps: Set<String> = [],
         handler: @escaping @MainActor (ServiceRequest, ServiceContext) async -> ServicePayload = { _, _ in .ok(["ok": 1]) }) {
        self.id = id
        self.displayName = id.capitalized
        self.access = access
        self.mutatingOps = mutatingOps
        self.handler = handler
    }

    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload {
        calls.append((request, context))
        if holdAll {
            await withCheckedContinuation { continuation in
                held.append(continuation)
            }
        }
        return await handler(request, context)
    }

    func releaseOne() {
        guard !held.isEmpty else { return }
        held.removeFirst().resume()
    }

    func releaseAll() {
        let waiting = held
        held.removeAll()
        waiting.forEach { $0.resume() }
    }

    func connectionLost() {
        lostCount += 1
    }
}

@MainActor
final class Harness {
    let suite: String
    let defaults: UserDefaults
    let outbound = RecorderOutbound()
    let verifier: StubIdentityVerifier
    let permissions: PermissionStore
    let registry: ServiceRegistry
    let router: ServiceRouter

    init(services: [CompanionService], knownPackages: Set<String> = [], clock: PlatformClock = .live) {
        suite = "PlatformTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        verifier = StubIdentityVerifier()
        permissions = PermissionStore(defaults: defaults)
        registry = ServiceRegistry(services: services, defaults: defaults)
        router = ServiceRouter(registry: registry, permissions: permissions, identityVerifier: verifier, clock: clock, knownPackages: knownPackages)
        router.outbound = outbound
    }

    @discardableResult
    func verify(_ package: String, fingerprint: String = "FP1") -> VerifiedAppIdentity {
        let identity = VerifiedAppIdentity(package: package, certificateFingerprint: fingerprint)
        verifier.statuses[package] = .verified(identity)
        return identity
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
    }

    func message(sid: String = "s1", id: Int = 1, dl: Int = 3000, svc: String = "echo", op: String = "ping",
                 args: [String: Any] = ["m": "x"], cid: String? = nil,
                 extra: [String: Any] = [:], version: Int? = 1, type: String = "req") -> [String: Any] {
        var message: [String: Any] = ["svc": svc, "t": type, "sid": sid, "id": id, "dl": dl, "op": op, "a": args]
        if let version { message["v"] = version }
        if let cid { message["cid"] = cid }
        for (key, value) in extra { message[key] = value }
        return message
    }

    func response(at index: Int = 0) -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: outbound.sent[index].data) as? [String: Any] else {
            XCTFail("Response \(index) is not a JSON object")
            return [:]
        }
        return object
    }

    func lastResponse() -> [String: Any] {
        response(at: outbound.sent.count - 1)
    }
}

@MainActor
func waitUntil(_ condition: () -> Bool, timeoutMillis: Int = 1500) async {
    var waited = 0
    while !condition() && waited < timeoutMillis {
        try? await Task.sleep(nanoseconds: 5_000_000)
        waited += 5
    }
}

@MainActor
final class PlatformTests: XCTestCase {

    // MARK: - Envelope and routing

    func testLegacyHelloIsNotHandledByPlatform() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        let handled = await h.router.handle(["t": "hello"], from: "pkg")
        XCTAssertFalse(handled)
        XCTAssertTrue(h.outbound.sent.isEmpty)
    }

    func testEchoPingRoundTripWithMatchingIDs() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        let handled = await h.router.handle(h.message(sid: "s1", id: 7, args: ["m": "Merhaba 👋"]), from: "pkg")
        XCTAssertTrue(handled)
        XCTAssertEqual(h.outbound.sent.count, 1)
        let response = h.response()
        XCTAssertEqual(response["v"] as? Int, 1)
        XCTAssertEqual(response["svc"] as? String, "echo")
        XCTAssertEqual(response["t"] as? String, "res")
        XCTAssertEqual(response["sid"] as? String, "s1")
        XCTAssertEqual(response["id"] as? Int, 7)
        XCTAssertEqual(response["ok"] as? Int, 1)
        let data = response["d"] as? [String: Any]
        XCTAssertEqual(data?["m"] as? String, "Merhaba 👋")
        XCTAssertNotNil(data?["n"] as? Int)
        XCTAssertLessThanOrEqual(h.outbound.sent[0].data.count, 1000)
        XCTAssertEqual(h.outbound.sent[0].package, "pkg")
    }

    func testUnknownServiceUnknownOpAndDisabledService() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(svc: "missing"), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "nosvc")

        _ = await h.router.handle(h.message(op: "wat"), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "noop")

        h.registry.setEnabled(false, serviceID: "echo")
        _ = await h.router.handle(h.message(), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "disabled")
    }

    func testVersionAndMalformedEnvelope() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }

        _ = await h.router.handle(h.message(version: 2), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "ver")

        _ = await h.router.handle(h.message(version: nil), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "ver")

        _ = await h.router.handle(h.message(type: "res"), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")

        let before = h.outbound.sent.count
        var missingSID = h.message()
        missingSID.removeValue(forKey: "sid")
        let handled = await h.router.handle(missingSID, from: "pkg")
        XCTAssertTrue(handled)
        XCTAssertEqual(h.outbound.sent.count, before, "A message without usable sid/id is dropped, not answered")

        var badArgs = h.message()
        badArgs["a"] = "not an object"
        _ = await h.router.handle(badArgs, from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
    }

    func testDeadlineFieldValidation() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }

        var missing = h.message()
        missing.removeValue(forKey: "dl")
        _ = await h.router.handle(missing, from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")

        _ = await h.router.handle(h.message(dl: 0), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "timeout")

        _ = await h.router.handle(h.message(dl: -10), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "timeout")
    }

    // MARK: - Echo errors and arguments

    func testEchoFailurePropagatesEveryErrorCode() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        let codes = ["bad", "ver", "nosvc", "noop", "auth", "reauth", "premium", "nodevice", "novol",
                     "rate", "quota", "net", "api", "too_big", "busy", "disabled", "unverified", "denied",
                     "stale", "timeout", "canceled"]
        for (index, code) in codes.enumerated() {
            _ = await h.router.handle(h.message(id: index + 1, op: "fail", args: ["e": code]), from: "pkg")
            XCTAssertEqual(h.lastResponse()["e"] as? String, code, "code \(code)")
            XCTAssertEqual(h.lastResponse()["ok"] as? Int, 0)
        }
        _ = await h.router.handle(h.message(op: "fail", args: ["e": "madeup"]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
    }

    func testEchoRejectsBadArguments() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(op: "ping", args: ["m": 4]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
        _ = await h.router.handle(h.message(op: "slow", args: ["ms": 3001]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
        _ = await h.router.handle(h.message(op: "batch", args: ["n": 21]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
        _ = await h.router.handle(h.message(op: "ping", args: ["m": String(repeating: "a", count: 321)]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
    }

    func testEchoPingTruncatesByUTF8Bytes() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        let text = String(repeating: "€", count: 80) // 240 bytes
        _ = await h.router.handle(h.message(args: ["m": text]), from: "pkg")
        let got = (h.lastResponse()["d"] as? [String: Any])?["m"] as? String
        XCTAssertEqual(got?.utf8.count, 159, "80 × 3-byte chars truncated to 53 chars = 159 bytes")
        XCTAssertEqual(got, String(repeating: "€", count: 53))
    }

    // MARK: - Permissions and identity

    func testPerAppUnverifiedOrUnknownIsRefusedFailsClosed() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        h.verifier.statuses["pkg"] = .unverified(package: "pkg")

        _ = await h.router.handle(h.message(svc: "note", op: "read", args: [:]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(notes.calls.count, 0)

        _ = await h.router.handle(h.message(svc: "note", op: "read", args: [:]), from: "other")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(notes.calls.count, 0)
    }

    func testPerAppVerifiedWithoutGrantIsDenied() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        h.verify("pkg")

        _ = await h.router.handle(h.message(svc: "note", op: "read", args: [:]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "denied")
        XCTAssertEqual(notes.calls.count, 0)
    }

    func testPerAppVerifiedWithGrantDispatchesWithIdentity() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")

        _ = await h.router.handle(h.message(sid: "s1", id: 3, svc: "note", op: "read", args: ["q": "abc"]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 3)
        XCTAssertEqual(notes.calls.count, 1)
        XCTAssertEqual(notes.calls[0].context.identity, identity)
        XCTAssertEqual(notes.calls[0].request.args["q"] as? String, "abc")
        XCTAssertEqual(notes.calls[0].context.sessionID, "s1")
    }

    func testDisabledServiceOverridesExistingGrant() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        h.registry.setEnabled(false, serviceID: "note")

        _ = await h.router.handle(h.message(svc: "note", op: "read", args: [:]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "disabled")
        XCTAssertEqual(notes.calls.count, 0)
    }

    func testPermissionStoreDefaultsRevokesAndPersists() {
        let suite = "PermissionStoreTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PermissionStore(defaults: defaults)
        let a = VerifiedAppIdentity(package: "com.a", certificateFingerprint: "FP-A")
        let aChanged = VerifiedAppIdentity(package: "com.a", certificateFingerprint: "FP-B")
        let b = VerifiedAppIdentity(package: "com.b", certificateFingerprint: "FP-B")

        XCTAssertTrue(store.isGranted(a, .open, serviceID: "echo"))
        XCTAssertFalse(store.isGranted(a, .perApp, serviceID: "note"))
        store.setGrant(true, identity: a, serviceID: "note")
        store.setGrant(true, identity: a, serviceID: "sp")
        store.setGrant(true, identity: b, serviceID: "note")
        XCTAssertTrue(store.isGranted(a, .perApp, serviceID: "note"))
        XCTAssertFalse(store.isGranted(aChanged, .perApp, serviceID: "note"), "changed certificate is a different identity")
        XCTAssertEqual(store.grantedServiceIDs(identity: a), ["note", "sp"])

        let reloaded = PermissionStore(defaults: defaults)
        XCTAssertTrue(reloaded.isGranted(a, .perApp, serviceID: "sp"))
        XCTAssertTrue(reloaded.isGranted(b, .perApp, serviceID: "note"))

        reloaded.revokeAll(identity: a)
        XCTAssertFalse(reloaded.isGranted(a, .perApp, serviceID: "note"))
        XCTAssertFalse(reloaded.isGranted(a, .perApp, serviceID: "sp"))
        XCTAssertTrue(reloaded.isGranted(b, .perApp, serviceID: "note"))

        reloaded.setGrant(false, identity: b, serviceID: "note")
        XCTAssertFalse(reloaded.isGranted(b, .perApp, serviceID: "note"))
    }

    // MARK: - UTF-8 serialization and size

    func testUTF8TruncationNeverSplitsCharacters() {
        XCTAssertEqual(ProtocolCodec.truncateUTF8("a€😀", maxBytes: 4), "a€")
        XCTAssertEqual(ProtocolCodec.truncateUTF8("a€😀", maxBytes: 7), "a€")
        XCTAssertEqual(ProtocolCodec.truncateUTF8("a€😀", maxBytes: 8), "a€😀")
        XCTAssertEqual(ProtocolCodec.truncateUTF8("😀😀", maxBytes: 6), "😀")
        XCTAssertEqual(ProtocolCodec.truncateUTF8("é", maxBytes: 1), "")
        let truncated = ProtocolCodec.truncateUTF8(String(repeating: "€", count: 500), maxBytes: 1000)
        XCTAssertEqual(truncated, String(repeating: "€", count: 333))
        XCTAssertEqual(truncated.utf8.count, 999)
    }

    func testResponseSizeUsesUTF8BytesNotCharacterCount() {
        // 333 × "€" = 999 bytes; the response envelope pushes it over 1000 and must become too_big.
        let payload = ServicePayload.ok(["m": String(repeating: "€", count: 333)])
        let data = ProtocolCodec.responseData(svc: "echo", sid: "s1", id: 1, payload: payload)
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(object?["e"] as? String, "too_big")
        XCTAssertLessThanOrEqual(data?.count ?? Int.max, 1000)

        let small = ServicePayload.ok(["m": "ok"])
        let smallData = ProtocolCodec.responseData(svc: "echo", sid: "s1", id: 1, payload: small)!
        let smallObject = try? JSONSerialization.jsonObject(with: smallData) as? [String: Any]
        XCTAssertEqual(smallObject?["v"] as? Int, 1)
        XCTAssertEqual(smallObject?["svc"] as? String, "echo")
        XCTAssertEqual(smallObject?["t"] as? String, "res")
        XCTAssertEqual(smallObject?["sid"] as? String, "s1")
        XCTAssertEqual(smallObject?["id"] as? Int, 1)
        XCTAssertEqual(smallObject?["ok"] as? Int, 1)
        XCTAssertEqual((smallObject?["d"] as? [String: Any])?["m"] as? String, "ok")
    }

    func makeMessageOfEncodedSize(_ target: Int, h: Harness) -> [String: Any] {
        var pad = ""
        var message = h.message(args: ["m": "x"], extra: ["pad": pad])
        while let data = ProtocolCodec.encode(message), data.count < target {
            pad += "a"
            message = h.message(args: ["m": "x"], extra: ["pad": pad])
        }
        XCTAssertEqual(ProtocolCodec.encode(message)?.count, target)
        return message
    }

    func testInboundExact1000BytesAcceptedAnd1001Rejected() async {
        let echo = EchoService()
        let h = Harness(services: [echo])
        defer { h.cleanup() }
        let exact = makeMessageOfEncodedSize(1000, h: h)
        XCTAssertEqual(ProtocolCodec.encode(exact)?.count, 1000)
        _ = await h.router.handle(exact, from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1, "exactly 1000 UTF-8 bytes is accepted")

        let over = makeMessageOfEncodedSize(1001, h: h)
        _ = await h.router.handle(over, from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "too_big")
        XCTAssertEqual(h.outbound.sent.count, 2)
    }

    func testMultibyteRequestOver1000BytesRejectedDespiteShortCharacterCount() async {
        let echo = EchoService()
        let h = Harness(services: [echo])
        defer { h.cleanup() }
        let text = String(repeating: "€", count: 330) // 330 chars, 990 UTF-8 bytes in the value alone
        let message = h.message(args: ["m": text])
        let encoded = ProtocolCodec.encode(message)!
        XCTAssertGreaterThan(encoded.count, 1000)
        XCTAssertLessThan(encoded.count, 1100)
        _ = await h.router.handle(message, from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "too_big")
    }

    func testOversizedServiceResponseBecomesTooBigAndFits() async {
        let big = SpyService(id: "big", access: .open) { _, _ in
            .ok(["text": String(repeating: "a", count: 1200)])
        }
        let h = Harness(services: [big])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(svc: "big", op: "read", args: [:]), from: "pkg")
        XCTAssertEqual(big.calls.count, 1)
        XCTAssertEqual(h.lastResponse()["e"] as? String, "too_big")
        XCTAssertLessThanOrEqual(h.outbound.sent[0].data.count, 1000)
    }

    // MARK: - Deadlines and cancellation

    func testDeadlineIsClampedToHardMaximum() async {
        var seenRemaining: Int64 = 0
        let probe = SpyService(id: "probe", access: .open) { _, context in
            seenRemaining = context.remainingMillis()
            return .ok(["ok": 1])
        }
        let h = Harness(services: [probe])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(dl: 999_999, svc: "probe", op: "read", args: [:]), from: "pkg")
        XCTAssertGreaterThan(seenRemaining, 6000)
        XCTAssertLessThanOrEqual(seenRemaining, 7000)
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
    }

    func testDeadlineCancelsServiceAndSuppressesLateResponse() async {
        var cancelled = false
        let slow = SpyService(id: "slow", access: .open) { _, context in
            do {
                try await context.clock.sleep(400)
            } catch {
                cancelled = true
                return .failure(code: .canceled)
            }
            return .ok(["done": 1])
        }
        let h = Harness(services: [slow])
        defer { h.cleanup() }
        let started = h.router.clock.now()
        _ = await h.router.handle(h.message(dl: 60, svc: "slow", op: "read", args: [:]), from: "pkg")
        let elapsed = h.router.clock.now() - started
        XCTAssertLessThan(elapsed, 300, "the router must stop waiting at its deadline")
        await waitUntil { cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertTrue(h.outbound.sent.isEmpty, "no response may be sent after the phone deadline")
    }

    func testFastSlowEchoCompletesWithinDeadline() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(dl: 500, op: "slow", args: ["ms": 25]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual((h.lastResponse()["d"] as? [String: Any])?["done"] as? Int, 1)
    }

    func testConnectionLostCancelsWorkAndNextSessionWorks() async {
        var cancelled = false
        let slow = SpyService(id: "slow", access: .open) { _, context in
            do {
                try await context.clock.sleep(400)
            } catch {
                cancelled = true
                return .failure(code: .canceled)
            }
            return .ok(["done": 1])
        }
        let h = Harness(services: [EchoService(), slow])
        defer { h.cleanup() }
        let work = Task { await h.router.handle(h.message(sid: "s1", id: 1, dl: 2000, svc: "slow", op: "read", args: [:]), from: "pkg") }
        await waitUntil { slow.calls.count == 1 }
        h.router.connectionLost()
        _ = await work.value
        await waitUntil { cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertTrue(h.outbound.sent.isEmpty, "an old-epoch result must not be sent")

        _ = await h.router.handle(h.message(sid: "s1", id: 2), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 2)
    }

    func testNewSessionCancelsPriorWorkAndOldSessionIsStale() async {
        var cancelled = false
        let slow = SpyService(id: "slow", access: .open) { _, context in
            do {
                try await context.clock.sleep(400)
            } catch {
                cancelled = true
                return .failure(code: .canceled)
            }
            return .ok(["done": 1])
        }
        let h = Harness(services: [EchoService(), slow])
        defer { h.cleanup() }
        let old = Task { await h.router.handle(h.message(sid: "a1", id: 1, dl: 2000, svc: "slow", op: "read", args: [:]), from: "pkg") }
        await waitUntil { slow.calls.count == 1 }

        _ = await h.router.handle(h.message(sid: "b2", id: 1), from: "pkg")
        _ = await old.value
        await waitUntil { cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(h.outbound.sent.count, 1, "only the new page session responds")
        XCTAssertEqual(h.response()["sid"] as? String, "b2")

        // A late request from the retired session must never be dispatched.
        _ = await h.router.handle(h.message(sid: "a1", id: 2), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "stale")
        XCTAssertEqual(h.outbound.sent.count, 2)
    }

    func testCommandSupersedesInFlightIdempotentRead() async {
        var readCancelled = false
        let mix = SpyService(id: "mix", access: .open, mutatingOps: ["cmd"]) { request, context in
            if request.op == "read" {
                do {
                    try await context.clock.sleep(400)
                } catch {
                    readCancelled = true
                    return .failure(code: .canceled)
                }
                return .ok(["read": 1])
            }
            return .ok(["cmd": 1])
        }
        let h = Harness(services: [mix])
        defer { h.cleanup() }
        let read = Task { await h.router.handle(h.message(sid: "s1", id: 1, dl: 2000, svc: "mix", op: "read", args: [:]), from: "pkg") }
        await waitUntil { mix.calls.count == 1 }

        _ = await h.router.handle(h.message(sid: "s1", id: 2, dl: 2000, svc: "mix", op: "cmd", args: [:], cid: "abc123"), from: "pkg")
        _ = await read.value
        await waitUntil { readCancelled }
        XCTAssertTrue(readCancelled)
        XCTAssertEqual(mix.calls.count, 2)
        XCTAssertEqual(h.outbound.sent.count, 1, "the superseded read sends nothing")
        XCTAssertEqual(h.response()["id"] as? Int, 2)
        XCTAssertEqual((h.response()["d"] as? [String: Any])?["cmd"] as? Int, 1)
    }

    // MARK: - Bounded inbox, single-flight and duplicate commands

    func testBoundedInboxRejectsOverflowPerService() async {
        let gate = SpyService(id: "gate", access: .open)
        gate.holdAll = true
        let h = Harness(services: [gate])
        defer { h.cleanup() }
        var tasks: [Task<Bool, Never>] = []
        for index in 0..<4 {
            tasks.append(Task {
                await h.router.handle(h.message(sid: "s1", id: index + 1, dl: 1900, svc: "gate", op: "read", args: ["i": index]), from: "pkg")
            })
        }
        await waitUntil { gate.calls.count == 4 }
        XCTAssertEqual(gate.calls.count, 4)

        _ = await h.router.handle(h.message(sid: "s1", id: 9, dl: 500, svc: "gate", op: "read", args: ["i": 9]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "busy")
        XCTAssertEqual(gate.calls.count, 4, "a single service cannot occupy more than its bounded share")

        gate.releaseAll()
        for task in tasks { _ = await task.value }
        XCTAssertEqual(h.outbound.sent.count, 5)
        let okCount = h.outbound.sent.filter { (try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any])?["ok"] as? Int == 1 }.count
        XCTAssertEqual(okCount, 4)

        gate.holdAll = false
        _ = await h.router.handle(h.message(sid: "s1", id: 10, svc: "gate", op: "read", args: ["i": 10]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
    }

    func testConcurrentIdenticalReadsAreSingleFlight() async {
        let gate = SpyService(id: "gate", access: .open)
        gate.holdAll = true
        let h = Harness(services: [gate])
        defer { h.cleanup() }
        let first = Task { await h.router.handle(h.message(sid: "s1", id: 1, dl: 1500, svc: "gate", op: "read", args: ["k": "v"]), from: "pkg") }
        await waitUntil { gate.calls.count == 1 }
        let second = Task { await h.router.handle(h.message(sid: "s1", id: 2, dl: 1500, svc: "gate", op: "read", args: ["k": "v"]), from: "pkg") }
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(gate.calls.count, 1, "the second identical read joins the first")

        gate.releaseAll()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(gate.calls.count, 1)
        XCTAssertEqual(h.outbound.sent.count, 2)
        XCTAssertEqual(Set(h.outbound.sent.compactMap { (try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any])?["id"] as? Int }), [1, 2])
    }

    func testCompletedCommandIsDeduplicatedEvenAcrossSessions() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        let request = h.message(sid: "s1", id: 1, svc: "note", op: "write", args: ["v": 1], cid: "abc123")

        _ = await h.router.handle(request, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1)
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)

        var duplicate = request
        duplicate["id"] = 2
        _ = await h.router.handle(duplicate, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1, "same identity+cid is not executed twice")
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 2)
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)

        var newPage = request
        newPage["sid"] = "s2"
        newPage["id"] = 3
        _ = await h.router.handle(newPage, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1, "reconnect/page change cannot replay a completed mutation")
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 3)
        XCTAssertEqual(h.lastResponse()["sid"] as? String, "s2")
    }

    func testDuplicateInFlightSameSessionJoinsAndConflictingCommandIsBusy() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        writer.holdAll = true
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        let first = Task { await h.router.handle(h.message(sid: "s1", id: 1, dl: 2500, svc: "note", op: "write", args: [:], cid: "abc123"), from: "pkg") }
        await waitUntil { writer.calls.count == 1 }

        let duplicate = Task { await h.router.handle(h.message(sid: "s1", id: 2, dl: 2500, svc: "note", op: "write", args: [:], cid: "abc123"), from: "pkg") }
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(writer.calls.count, 1, "in-flight duplicate joins instead of re-executing")

        _ = await h.router.handle(h.message(sid: "s1", id: 3, dl: 500, svc: "note", op: "write", args: [:], cid: "zzz999"), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "busy")
        XCTAssertEqual(h.lastResponse()["id"] as? Int, 3)
        XCTAssertEqual(writer.calls.count, 1, "a conflicting command is not dispatched while one is in flight")

        writer.releaseOne()
        _ = await first.value
        _ = await duplicate.value
        XCTAssertEqual(writer.calls.count, 1)
        let ids = h.outbound.sent.compactMap { (try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any])?["id"] as? Int }
        XCTAssertEqual(Set(ids), [1, 2, 3])
    }

    func testTimedOutMutationBecomesUnknownAndIsNeverReexecuted() async {
        var cancelled = false
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"]) { _, context in
            do {
                try await context.clock.sleep(400)
            } catch {
                cancelled = true
                return .failure(code: .canceled)
            }
            return .ok(["written": 1])
        }
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        let request = h.message(sid: "s1", id: 1, dl: 50, svc: "note", op: "write", args: [:], cid: "abc123")

        _ = await h.router.handle(request, from: "pkg")
        await waitUntil { cancelled }
        XCTAssertTrue(cancelled)
        XCTAssertTrue(h.outbound.sent.isEmpty)

        var retry = request
        retry["id"] = 2
        retry["dl"] = 3000
        _ = await h.router.handle(retry, from: "pkg")
        XCTAssertEqual(writer.calls.count, 1, "an uncertain mutation must never be re-executed automatically or by replay")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "busy")
    }

    func testMutationRequiresCommandID() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let identity = h.verify("pkg")
        h.permissions.setGrant(true, identity: identity, serviceID: "note")
        _ = await h.router.handle(h.message(svc: "note", op: "write", args: [:]), from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
        XCTAssertEqual(writer.calls.count, 0)

        var badCID = h.message(svc: "note", op: "write", args: [:], cid: "abc")
        badCID["cid"] = "abc"
        _ = await h.router.handle(badCID, from: "pkg")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "bad")
        XCTAssertEqual(writer.calls.count, 0)
    }

    func testRequestIDsOutsideProtocolRangeAreDropped() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        for id in [0, -1, 32768] {
            var message = h.message()
            message["id"] = id
            _ = await h.router.handle(message, from: "pkg")
        }
        XCTAssertTrue(h.outbound.sent.isEmpty)
    }

    func testCommandDedupeIsScopedToVerifiedIdentity() async {
        let writer = SpyService(id: "note", access: .perApp, mutatingOps: ["write"])
        let h = Harness(services: [writer])
        defer { h.cleanup() }
        let first = h.verify("pkg", fingerprint: "FP-A")
        let second = VerifiedAppIdentity(package: "pkg", certificateFingerprint: "FP-B")
        h.permissions.setGrant(true, identity: first, serviceID: "note")
        h.permissions.setGrant(true, identity: second, serviceID: "note")

        _ = await h.router.handle(h.message(svc: "note", op: "write", args: [:], cid: "abc123"), from: "pkg")
        XCTAssertEqual(writer.calls.count, 1)
        XCTAssertEqual(writer.calls[0].context.identity, first)

        h.verifier.statuses["pkg"] = .verified(second)
        _ = await h.router.handle(h.message(id: 2, svc: "note", op: "write", args: [:], cid: "abc123"), from: "pkg")
        XCTAssertEqual(writer.calls.count, 2, "a different verified certificate is a different identity and is not deduplicated against FP-A")
        XCTAssertEqual(writer.calls[1].context.identity, second)
    }

    // MARK: - Registry and identity listing

    func testRegistryPersistsEnabledStateAndForwardsConnectionLost() {
        let suite = "RegistryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let echo = EchoService()
        let ledger = SpyService(id: "note")

        let registry = ServiceRegistry(services: [echo, ledger], defaults: defaults)
        XCTAssertTrue(registry.isEnabled(serviceID: "echo"))
        registry.setEnabled(false, serviceID: "echo")
        registry.connectionLost()
        XCTAssertEqual(ledger.lostCount, 1)

        let reloaded = ServiceRegistry(services: [EchoService(), SpyService(id: "note")], defaults: defaults)
        XCTAssertFalse(reloaded.isEnabled(serviceID: "echo"))
        XCTAssertTrue(reloaded.isEnabled(serviceID: "note"))
        XCTAssertEqual(reloaded.allStatus().map(\.id), ["echo", "note"])
    }

    func testRouterKnownStatusesUsesVerifier() {
        let h = Harness(services: [EchoService()], knownPackages: ["com.a", "com.b"])
        defer { h.cleanup() }
        let identity = h.verify("com.a")
        let statuses = h.router.knownStatuses()
        XCTAssertEqual(statuses.count, 2)
        XCTAssertTrue(statuses.contains { $0.verifiedIdentity == identity })
        XCTAssertTrue(statuses.contains {
            if case .unknown(let package) = $0 { return package == "com.b" }
            return false
        })
    }
}
