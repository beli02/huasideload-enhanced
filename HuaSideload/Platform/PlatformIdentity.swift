import Foundation

// Verified identity of the watch app that sent a message.
// `package` alone is routing metadata and is never sufficient for per-app services.
struct VerifiedAppIdentity: Hashable {
    let package: String
    let certificateFingerprint: String
}

enum AppIdentityStatus {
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
    func status(for package: String) -> AppIdentityStatus
}

// Phase 1 / Phase 3 fallback: knowledge of an installed package is not proof of the sender.
// Every package is reported as unverified (or unknown if it is not installed), so per-app
// services stay fail-closed until a device-verified identity source replaces this verifier.
@MainActor
final class InstalledAppIdentityVerifier: AppIdentityVerifier {
    private let knownPackages: Set<String>

    init(knownPackages: Set<String>) {
        self.knownPackages = knownPackages
    }

    func status(for package: String) -> AppIdentityStatus {
        knownPackages.contains(package) ? .unverified(package: package) : .unknown(package: package)
    }
}
