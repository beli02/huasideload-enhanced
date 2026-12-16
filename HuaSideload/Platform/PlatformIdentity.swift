import Foundation

// Verified identity of the watch app that sent a message.
// `package` alone is routing metadata and is never sufficient for per-app services.
struct VerifiedAppIdentity: Hashable {
    let package: String
    let certificateFingerprint: String
}

enum AppIdentityStatus: Equatable {
    case verified(VerifiedAppIdentity)
    case unverified(package: String)   // package is installed/known, source identity not proven
    case unknown(package: String)

    var package: String {
        switch self {
        case .verified(let identity): return identity.package
        case .unverified(let package), .unknown(let package): return package
        }
    }

    var verifiedIdentity: VerifiedAppIdentity? {
        if case .verified(let identity) = self { return identity }
        return nil
    }
}

@MainActor
protocol AppIdentityVerifier: AnyObject {
    // Evaluates an incoming message. `claimedFingerprint` is the transport-provided source
    // fingerprint TLV (0x05); nil means the message did not carry one and must fail closed
    // for per-app services.
    func status(for package: String, claimedFingerprint: String?) -> AppIdentityStatus
    // Installed apps shown in settings (verification is derived from the installed .bin, not
    // from a message). Unknown packages are included when supplied by the caller.
    func installedStatuses(for packages: [String]) -> [AppIdentityStatus]
    // Current verifiable identities used to reconcile persisted grants. nil = verifier does not
    // expose a catalog (tests), so grants are left untouched.
    var knownIdentities: [VerifiedAppIdentity]? { get }
    // Packages currently installed/provided by the verifier; merged with the router's known list.
    var installedPackages: [String]? { get }
}

@MainActor
extension AppIdentityVerifier {
    var knownIdentities: [VerifiedAppIdentity]? { nil }
    var installedPackages: [String]? { nil }
    func installedStatuses(for packages: [String]) -> [AppIdentityStatus] {
        packages.map { status(for: $0, claimedFingerprint: nil) }
    }
}

// Device-verified identity source for C6. The expected P2P fingerprint for an installed watch
// app is `package + "_" + base64(EC public key of the developer certificate)` (the same value
// WatchAppBridge sends as destination fingerprint and WatchAppCatalog derives from the .bin).
// Incoming messages must carry that exact fingerprint in the P2P source fingerprint TLV (0x05);
// a package name or a fingerprint belonging to another package never verifies.
@MainActor
final class InstalledAppIdentityVerifier: AppIdentityVerifier {
    // package -> expected P2P fingerprints derived from bundled/imported .bin files.
    // A package key with an empty set means "known installed, fingerprint unavailable" (unverified).
    private var installed: [String: Set<String>]

    init(installed: [String: Set<String>] = [:]) {
        self.installed = installed
    }

    // Refresh after importing or removing a watch app without restarting the app.
    func refresh(installed: [String: Set<String>]) {
        self.installed = installed
    }

    var installedPackages: [String]? {
        installed.keys.sorted()
    }

    var knownIdentities: [VerifiedAppIdentity]? {
        var identities: [VerifiedAppIdentity] = []
        var seen = Set<VerifiedAppIdentity>()
        for (package, fingerprints) in installed {
            for fingerprint in fingerprints.sorted() {
                guard let key = Self.certificateKey(from: fingerprint, package: package) else { continue }
                let identity = VerifiedAppIdentity(package: package, certificateFingerprint: key)
                if seen.insert(identity).inserted { identities.append(identity) }
            }
        }
        return identities.sorted { ($0.package, $0.certificateFingerprint) < ($1.package, $1.certificateFingerprint) }
    }

    func status(for package: String, claimedFingerprint: String?) -> AppIdentityStatus {
        guard let expected = installed[package] else {
            return .unknown(package: package)
        }
        guard !expected.isEmpty,
              let claimed = Self.normalize(claimedFingerprint),
              expected.contains(claimed),
              let key = Self.certificateKey(from: claimed, package: package) else {
            return .unverified(package: package)
        }
        return .verified(VerifiedAppIdentity(package: package, certificateFingerprint: key))
    }

    func installedStatuses(for packages: [String]) -> [AppIdentityStatus] {
        packages.sorted().map { package in
            guard let expected = installed[package] else {
                return .unknown(package: package)
            }
            if let fingerprint = expected.sorted().first, let key = Self.certificateKey(from: fingerprint, package: package) {
                return .verified(VerifiedAppIdentity(package: package, certificateFingerprint: key))
            }
            return .unverified(package: package)
        }
    }

    // P2P fingerprint TLVs are UTF-8 strings; tolerate surrounding whitespace/NUL padding,
    // otherwise require an exact match (base64 is case-sensitive).
    static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{0}"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // Destination fingerprint TLV on a platform frame must match this phone, when present.
    static func addressesPhone(_ destinationFingerprint: String?, phoneFingerprint: String) -> Bool {
        guard let normalized = normalize(destinationFingerprint) else { return true }
        return normalized == phoneFingerprint
    }

    // Only a fingerprint in the expected `package_certificateKey` form can prove identity.
    static func certificateKey(from fingerprint: String, package: String) -> String? {
        let prefix = package + "_"
        guard fingerprint.hasPrefix(prefix) else { return nil }
        let key = String(fingerprint.dropFirst(prefix.count))
        return key.isEmpty ? nil : key
    }
}
