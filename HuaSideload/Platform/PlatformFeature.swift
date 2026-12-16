import Foundation
import SwiftUI

// Minimal bridge from a CompanionService to the existing WatchFeatureHost (log only for now).
@MainActor
private final class PlatformServiceHost: CompanionServiceHost {
    weak var host: WatchFeatureHost?

    init(host: WatchFeatureHost) {
        self.host = host
    }

    func log(_ kind: LogKind, _ text: @autoclosure () -> String) {
        host?.log(kind, text())
    }
}

// One WatchFeature plugged in through the existing WatchFeatureProvider hook.
// It owns the registry, router, permissions and settings UI; core BLE/pairing code is untouched.
@MainActor
final class PlatformFeature: WatchFeature {
    private weak var host: WatchFeatureHost?
    private var serviceHost: PlatformServiceHost?
    let registry: ServiceRegistry
    let router: ServiceRouter

    // Generic: handles only messages that carry a "svc" field; legacy hello is left to HelloFeature.
    var watchPackages: [String] { [] }

    init() {
        let packages = Set(WatchAppCatalog.all.map(\.package) + ImportedWatchApps.load().map(\.package))
        let registry = ServiceRegistry(services: [EchoService()])
        let router = ServiceRouter(
            registry: registry,
            permissions: PermissionStore(),
            identityVerifier: InstalledAppIdentityVerifier(knownPackages: packages),
            knownPackages: packages
        )
        self.registry = registry
        self.router = router
    }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        let adapter = PlatformServiceHost(host: host)
        serviceHost = adapter
        router.outbound = self
        router.log = { [weak adapter] kind, text in adapter?.log(kind, text) }
        for service in registry.services {
            service.attach(host: adapter, registry: registry)
        }
    }

    func watchPaired() {
        // Requests fetch on demand; there is no phone-side polling timer to start here.
    }

    func connectionLost() {
        router.connectionLost()
    }

    func handle(_ message: [String: Any], from package: String) async -> Bool {
        await router.handle(message, from: package)
    }

    func sections() -> AnyView {
        AnyView(PlatformSettingsView(registry: registry, router: router))
    }
}

extension PlatformFeature: PlatformOutbound {
    func sendPlatformMessage(_ data: Data, to package: String, timeoutMillis: Int) async -> Bool {
        guard let bridge = host?.bridge(for: package) else { return false }
        return await bridge.sendPlatformData(data, timeout: TimeInterval(timeoutMillis) / 1000)
    }
}

// The existing WatchFeatures.load() runtime hook for out-of-core features.
@objc(HuaSideloadPrivateFeatures)
final class PlatformPrivateFeatures: NSObject, WatchFeatureProvider {
    @MainActor func makeFeatures() -> [WatchFeature] { [PlatformFeature()] }
}
