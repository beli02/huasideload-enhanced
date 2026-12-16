import XCTest
@testable import HuaSideloadParsing

// C6 verified app identity, per-app permission reconciliation, service isolation and
// multi-app routing tests. These use synthetic installed fingerprints and P2P TLVs;
// physical multi-app/fingerprint validation remains deferred until a second useful watch app.
@MainActor
final class IdentityTests: XCTestCase {

    private func identity(_ package: String, _ key: String) -> VerifiedAppIdentity {
        VerifiedAppIdentity(package: package, certificateFingerprint: key)
    }

    // MARK: - P2P fingerprint TLVs

    func testP2PDataCarriesAndParsesFingerprintTLVs() {
        let tlv = P2P.request(kind: P2P.Kind.data, sequence: 42, source: "com.vesstra.watchplayer",
                              destination: "com.example.huasideload",
                              sourceFingerprint: "com.vesstra.watchplayer_KEY_A",
                              destinationFingerprint: "CA612C488CBB19EE1601EAFFFE084ED6AC674AF264A861D9101CF1A3A191693E",
                              data: [1, 2, 3])
        let message = P2P.parse(tlv)
        XCTAssertNotNil(message)
        XCTAssertEqual(message?.kind, P2P.Kind.data)
        XCTAssertEqual(message?.sequence, 42)
        XCTAssertEqual(message?.source, "com.vesstra.watchplayer")
        XCTAssertEqual(message?.destination, "com.example.huasideload")
        XCTAssertEqual(message?.sourceFingerprint, "com.vesstra.watchplayer_KEY_A")
        XCTAssertEqual(message?.destinationFingerprint, "CA612C488CBB19EE1601EAFFFE084ED6AC674AF264A861D9101CF1A3A191693E")
        XCTAssertEqual(message?.data, [1, 2, 3])

        let withoutFingerprint = P2P.request(kind: P2P.Kind.data, sequence: 43, source: "com.a", destination: "com.phone", data: [9])
        let parsedWithout = P2P.parse(withoutFingerprint)
        XCTAssertEqual(parsedWithout?.source, "com.a")
        XCTAssertNil(parsedWithout?.sourceFingerprint)
        XCTAssertNil(parsedWithout?.destinationFingerprint)

        let ack = P2P.request(kind: P2P.Kind.ack, sequence: 42, source: "com.phone", destination: "com.a", code: P2P.Code.ok)
        XCTAssertNil(P2P.parse(ack)?.sourceFingerprint)
    }

    // MARK: - Installed identity verifier

    func testInstalledVerifierRequiresExactPerPackageFingerprintAndFailsClosed() {
        let verifier = InstalledAppIdentityVerifier(installed: [
            "com.a": ["com.a_KEY_A"],
            "com.b": ["com.b_KEY_B"],
            "com.nofp": []
        ])

        // Matching source fingerprint verifies; the stored certificate key is the identity.
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.a_KEY_A"),
                       .verified(identity("com.a", "KEY_A")))
        // Surrounding whitespace/NUL padding from a TLV is normalized, base64 case is not.
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "  com.a_KEY_A \n"),
                       .verified(identity("com.a", "KEY_A")))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.a_KEY_A\u{0}"),
                       .verified(identity("com.a", "KEY_A")))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.a_key_a"),
                       .unverified(package: "com.a"))

        // Absent, empty, mismatched, another app's or malformed fingerprints never verify.
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: nil), .unverified(package: "com.a"))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: ""), .unverified(package: "com.a"))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.a_KEY_B"), .unverified(package: "com.a"))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.b_KEY_B"), .unverified(package: "com.a"))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "KEY_A"), .unverified(package: "com.a"))
        XCTAssertEqual(verifier.status(for: "com.a", claimedFingerprint: "com.a_"), .unverified(package: "com.a"))

        // Known package without a derivable certificate fingerprint is unverified, not verified/unknown.
        XCTAssertEqual(verifier.status(for: "com.nofp", claimedFingerprint: "com.nofp_KEY"), .unverified(package: "com.nofp"))
        // Not installed is unknown.
        XCTAssertEqual(verifier.status(for: "com.unknown", claimedFingerprint: "com.unknown_KEY"), .unknown(package: "com.unknown"))

        XCTAssertEqual(verifier.knownIdentities, [identity("com.a", "KEY_A"), identity("com.b", "KEY_B")])
        XCTAssertEqual(verifier.installedPackages, ["com.a", "com.b", "com.nofp"])
        XCTAssertEqual(verifier.installedStatuses(for: ["com.nofp", "com.unknown", "com.a"]), [
            .verified(identity("com.a", "KEY_A")),
            .unverified(package: "com.nofp"),
            .unknown(package: "com.unknown")
        ])
    }

    func testPhoneDestinationFingerprintCheck() {
        let phone = "CA612C488CBB19EE1601EAFFFE084ED6AC674AF264A861D9101CF1A3A191693E"
        XCTAssertTrue(InstalledAppIdentityVerifier.addressesPhone(nil, phoneFingerprint: phone))
        XCTAssertTrue(InstalledAppIdentityVerifier.addressesPhone("", phoneFingerprint: phone))
        XCTAssertTrue(InstalledAppIdentityVerifier.addressesPhone(phone, phoneFingerprint: phone))
        XCTAssertTrue(InstalledAppIdentityVerifier.addressesPhone(" \(phone)\n", phoneFingerprint: phone))
        XCTAssertFalse(InstalledAppIdentityVerifier.addressesPhone("OTHER", phoneFingerprint: phone))
    }

    // MARK: - Router identity + permission gate

    func testRouterUsesClaimedFingerprintForPerAppVerification() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        let verifier = InstalledAppIdentityVerifier(installed: ["com.a": ["com.a_KEY_A"]])
        h.router.identityVerifier = verifier
        let expected = identity("com.a", "KEY_A")

        // Matching fingerprint but no grant -> denied; identity check passed, permission failed.
        var message = h.message(svc: "note", op: "read", args: [:])
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "denied")
        XCTAssertEqual(notes.calls.count, 0)

        h.permissions.setGrant(true, identity: expected, serviceID: "note")
        message["id"] = 2
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(notes.calls.count, 1)
        XCTAssertEqual(notes.calls[0].context.identity, expected)

        // Missing or tampered fingerprint is refused even with a grant on the package+cert.
        message["id"] = 3
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: nil)
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        message["id"] = 4
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_B")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        message["id"] = 5
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.b_KEY_B")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(notes.calls.count, 1, "unverified requests are never dispatched")
    }

    func testRouterPassesClaimedFingerprintToVerifier() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        _ = await h.router.handle(h.message(sid: "s1", id: 1), from: "pkg", claimedFingerprint: "pkg_KEY")
        XCTAssertEqual(h.verifier.lastClaimedFingerprint, "pkg_KEY")
        _ = await h.router.handle(h.message(sid: "s1", id: 2), from: "pkg")
        XCTAssertNil(h.verifier.lastClaimedFingerprint)
    }

    func testOpenEchoStillWorksWithoutVerifiedIdentity() async {
        let h = Harness(services: [EchoService()])
        defer { h.cleanup() }
        // Echo is diagnostic/open; a missing fingerprint does not block it.
        _ = await h.router.handle(h.message(sid: "s1", id: 1), from: "com.unknown", claimedFingerprint: nil)
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual((h.lastResponse()["d"] as? [String: Any])?["m"] as? String, "x")
    }

    // MARK: - Permission reconciliation

    func testPermissionStoreRetainPrunesRemovedAppsChangedCertificatesAndServices() {
        let suite = "PermissionRetainTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PermissionStore(defaults: defaults)
        let a = identity("com.a", "KEY_A")
        let aNew = identity("com.a", "KEY_NEW")
        let b = identity("com.b", "KEY_B")
        store.setGrant(true, identity: a, serviceID: "note")
        store.setGrant(true, identity: a, serviceID: "sp")
        store.setGrant(true, identity: b, serviceID: "note")

        store.retain(identities: [a, b], serviceIDs: ["note", "sp"])
        XCTAssertEqual(store.grantedServiceIDs(identity: a), ["note", "sp"])
        XCTAssertEqual(store.grantedServiceIDs(identity: b), ["note"])

        // Removing an unregistered service drops only that grant.
        store.retain(identities: [a, b], serviceIDs: ["note"])
        XCTAssertEqual(store.grantedServiceIDs(identity: a), ["note"])

        // Removing app B drops B's grants and keeps A.
        store.retain(identities: [a], serviceIDs: ["note"])
        XCTAssertEqual(store.grantedServiceIDs(identity: b), [])
        XCTAssertEqual(store.grantedServiceIDs(identity: a), ["note"])

        // Changing A's certificate replaces its identity; the old grant is dropped.
        store.retain(identities: [aNew], serviceIDs: ["note"])
        XCTAssertEqual(store.grantedServiceIDs(identity: a), [])
        XCTAssertEqual(store.grantedServiceIDs(identity: aNew), [])

        let reloaded = PermissionStore(defaults: defaults)
        XCTAssertEqual(reloaded.grantedServiceIDs(identity: a), [])
    }

    func testRouterReconcilesGrantsWhenIdentityChangesOrAppIsRemoved() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes])
        defer { h.cleanup() }
        let verifier = InstalledAppIdentityVerifier(installed: ["com.a": ["com.a_KEY_A"]])
        h.router.identityVerifier = verifier
        let oldIdentity = identity("com.a", "KEY_A")
        let newIdentity = identity("com.a", "KEY_NEW")
        h.permissions.setGrant(true, identity: oldIdentity, serviceID: "note")

        var message = h.message(sid: "s1", id: 1, svc: "note", op: "read", args: [:])
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(notes.calls.count, 1)

        // App updated with a new certificate: old identity is gone, stale grant pruned, new cert needs approval.
        verifier.refresh(installed: ["com.a": ["com.a_KEY_NEW"]])
        message["id"] = 2
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(h.permissions.grantedServiceIDs(identity: oldIdentity), [])
        message["id"] = 3
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_NEW")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "denied")
        XCTAssertEqual(notes.calls.count, 1)

        h.permissions.setGrant(true, identity: newIdentity, serviceID: "note")
        message["id"] = 4
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_NEW")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(notes.calls.count, 2)

        // Removing the app drops its grant and fails closed as unverified/unknown.
        verifier.refresh(installed: [:])
        message["id"] = 5
        _ = await h.router.handle(message, from: "com.a", claimedFingerprint: "com.a_KEY_NEW")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(h.permissions.grantedServiceIDs(identity: newIdentity), [])
        XCTAssertEqual(notes.calls.count, 2)
    }


    func testPerAppServicesAreIsolatedWithIndependentGrants() async {
        let slow = SpyService(id: "slow")
        slow.holdAll = true
        let quick = SpyService(id: "note")
        let h = Harness(services: [slow, quick])
        defer { h.cleanup() }
        let verifier = InstalledAppIdentityVerifier(installed: ["com.a": ["com.a_KEY_A"]])
        h.router.identityVerifier = verifier
        let expected = identity("com.a", "KEY_A")
        h.permissions.setGrant(true, identity: expected, serviceID: "slow")
        h.permissions.setGrant(true, identity: expected, serviceID: "note")

        let slowTask = Task {
            await h.router.handle(h.message(sid: "s1", id: 1, dl: 3000, svc: "slow", op: "read", args: [:]), from: "com.a", claimedFingerprint: "com.a_KEY_A")
        }
        await waitUntil { slow.calls.count == 1 }

        // The slow per-app service does not block the other per-app service for the same app.
        _ = await h.router.handle(h.message(sid: "s1", id: 2, dl: 1000, svc: "note", op: "read", args: [:]), from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(quick.calls.count, 1)
        XCTAssertEqual(quick.calls[0].context.identity, expected)

        slow.releaseAll()
        _ = await slowTask.value
        XCTAssertEqual(h.outbound.sent.count, 2)

        // Disabling one service leaves the other working.
        h.registry.setEnabled(false, serviceID: "slow")
        _ = await h.router.handle(h.message(sid: "s1", id: 3, dl: 1000, svc: "slow", op: "read", args: [:]), from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "disabled")
        _ = await h.router.handle(h.message(sid: "s1", id: 4, dl: 1000, svc: "note", op: "read", args: [:]), from: "com.a", claimedFingerprint: "com.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(quick.calls.count, 2)
    }

    // MARK: - Multi-app routing with real verifier + status listing

    func testRealVerifierMultiAppRoutingAndIndependentGrants() async {
        let notes = SpyService(id: "note")
        let h = Harness(services: [EchoService(), notes])
        defer { h.cleanup() }
        let verifier = InstalledAppIdentityVerifier(installed: [
            "com.app.a": ["com.app.a_KEY_A"],
            "com.app.b": ["com.app.b_KEY_B"]
        ])
        h.router.identityVerifier = verifier
        h.permissions.setGrant(true, identity: identity("com.app.a", "KEY_A"), serviceID: "note")

        _ = await h.router.handle(h.message(sid: "same", id: 1, svc: "note", op: "read", args: [:]), from: "com.app.a", claimedFingerprint: "com.app.a_KEY_A")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(h.outbound.sent.last?.package, "com.app.a")
        XCTAssertEqual(notes.calls.count, 1)

        _ = await h.router.handle(h.message(sid: "same", id: 2, svc: "note", op: "read", args: [:]), from: "com.app.b", claimedFingerprint: "com.app.b_KEY_B")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "denied")
        XCTAssertEqual(h.outbound.sent.last?.package, "com.app.b")
        XCTAssertEqual(notes.calls.count, 1)

        // B spoofing A's package with B's fingerprint is not verified.
        _ = await h.router.handle(h.message(sid: "same", id: 3, svc: "note", op: "read", args: [:]), from: "com.app.a", claimedFingerprint: "com.app.b_KEY_B")
        XCTAssertEqual(h.lastResponse()["e"] as? String, "unverified")
        XCTAssertEqual(notes.calls.count, 1)

        h.permissions.setGrant(true, identity: identity("com.app.b", "KEY_B"), serviceID: "note")
        _ = await h.router.handle(h.message(sid: "same", id: 4, svc: "note", op: "read", args: [:]), from: "com.app.b", claimedFingerprint: "com.app.b_KEY_B")
        XCTAssertEqual(h.lastResponse()["ok"] as? Int, 1)
        XCTAssertEqual(notes.calls.count, 2)
        XCTAssertEqual(h.outbound.sent.last?.package, "com.app.b")
    }

    func testKnownStatusesListsVerifiedUnverifiedAndUnknownAppsForSettings() {
        let notes = SpyService(id: "note")
        let h = Harness(services: [notes], knownPackages: ["com.extra"])
        defer { h.cleanup() }
        let verifier = InstalledAppIdentityVerifier(installed: [
            "com.a": ["com.a_KEY_A"],
            "com.nofp": []
        ])
        h.router.identityVerifier = verifier
        let statuses = h.router.knownStatuses().sorted { $0.package < $1.package }
        XCTAssertEqual(statuses, [
            .verified(identity("com.a", "KEY_A")),
            .unknown(package: "com.extra"),
            .unverified(package: "com.nofp")
        ])
    }
}
