import Foundation

// Persistent per-app service grants, keyed by verified package + certificate fingerprint.
// Default deny for every perApp service. Grants are removed when an app is removed or its
// signing identity changes; this store only needs to forget the old key.
final class PermissionStore {
    private let defaults: UserDefaults
    private let keyPrefix: String
    private var grants: Set<String>

    init(defaults: UserDefaults = .standard, keyPrefix: String = "platform.permission.") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
        let stored = defaults.stringArray(forKey: keyPrefix + "all") ?? []
        grants = Set(stored)
    }

    func isGranted(_ identity: VerifiedAppIdentity, _ access: ServiceAccess, serviceID: String) -> Bool {
        switch access {
        case .open:
            return true
        case .perApp:
            return grants.contains(Self.grantKey(identity: identity, serviceID: serviceID))
        }
    }

    func setGrant(_ granted: Bool, identity: VerifiedAppIdentity, serviceID: String) {
        let key = Self.grantKey(identity: identity, serviceID: serviceID)
        if granted {
            grants.insert(key)
        } else {
            grants.remove(key)
        }
        persist()
    }

    func revokeAll(identity: VerifiedAppIdentity) {
        let prefix = Self.identityPrefix(identity)
        grants = grants.filter { !$0.hasPrefix(prefix) }
        persist()
    }

    // Reconcile persisted grants with the currently installed verified identities and
    // registered services. Removing an app, changing its certificate (a new identity) or
    // removing a service drops stale grants; same package + same certificate keeps them.
    func retain(identities: [VerifiedAppIdentity], serviceIDs: Set<String>) {
        var valid = Set<String>()
        for identity in identities {
            for serviceID in serviceIDs {
                valid.insert(Self.grantKey(identity: identity, serviceID: serviceID))
            }
        }
        let kept = grants.filter { valid.contains($0) }
        guard kept != grants else { return }
        grants = kept
        persist()
    }

    // Used by the settings UI and by tests; not a grant itself.
    func grantedServiceIDs(identity: VerifiedAppIdentity) -> [String] {
        let prefix = Self.identityPrefix(identity)
        return grants.compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            return String(key.dropFirst(prefix.count))
        }.sorted()
    }

    private func persist() {
        defaults.set(Array(grants).sorted(), forKey: keyPrefix + "all")
    }

    private static func identityPrefix(_ identity: VerifiedAppIdentity) -> String {
        "\(identity.package)|\(identity.certificateFingerprint)|"
    }

    private static func grantKey(identity: VerifiedAppIdentity, serviceID: String) -> String {
        identityPrefix(identity) + serviceID
    }
}
