import Foundation
import Combine

// Owns the registered companion services and their global on/off switches.
// Adding a service means adding one CompanionService implementation and registering it here;
// the router, permissions, settings UI and transport stay unchanged.
@MainActor
final class ServiceRegistry: ObservableObject {
    let services: [CompanionService]
    @Published private var enabled: [String: Bool]
    private let defaults: UserDefaults
    private let keyPrefix: String

    init(services: [CompanionService], defaults: UserDefaults = .standard, keyPrefix: String = "platform.service.") {
        self.services = services
        self.defaults = defaults
        self.keyPrefix = keyPrefix
        var initial: [String: Bool] = [:]
        for service in services {
            initial[service.id] = (defaults.object(forKey: keyPrefix + service.id) as? Bool) ?? service.defaultEnabled
        }
        self.enabled = initial
    }

    func service(id: String) -> CompanionService? {
        services.first { $0.id == id }
    }

    func isEnabled(serviceID: String) -> Bool {
        enabled[serviceID] ?? true
    }

    func setEnabled(_ enabled: Bool, serviceID: String) {
        guard services.contains(where: { $0.id == serviceID }) else { return }
        self.enabled[serviceID] = enabled
        defaults.set(enabled, forKey: keyPrefix + serviceID)
    }

    func allStatus() -> [(id: String, name: String, access: ServiceAccess, enabled: Bool, status: String)] {
        services.map { service in
            (service.id, service.displayName, service.access, isEnabled(serviceID: service.id), service.statusText)
        }
    }

    func connectionLost() {
        services.forEach { $0.connectionLost() }
    }

    // Lets a service/auth manager refresh the settings UI when its status text changes.
    func notifyChanged() {
        objectWillChange.send()
    }
}
