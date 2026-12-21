import Foundation
import SwiftUI
import Combine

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
    let spotifyService: SpotifyService
    let mediaVolumeService: MediaVolumeService
    let musicBridge: MusicBridge
    private let spotifyAuth: SpotifyAuthManager
    private let identityVerifier: InstalledAppIdentityVerifier
    private var cancellables = Set<AnyCancellable>()

    // Generic: handles only messages that carry a "svc" field; legacy hello is left to HelloFeature.
    var watchPackages: [String] { [] }
    // The watch's built-in Music card is driven from the shared Spotify + iPhone volume services.
    var ownsMusicScreen: Bool { true }

    init() {
        let installed = Self.currentInstalledFingerprints()
        let packages = Set(installed.keys)
        let verifier = InstalledAppIdentityVerifier(installed: installed)
        let spotifyConfig = SpotifyConfig.fromBundle()
        let tokenStore = SpotifyTokenStore()
        let authManager = SpotifyAuthManager(config: spotifyConfig,
                                             store: tokenStore,
                                             webAuth: SpotifyWebSessionAuthenticator())
        let spotify = SpotifyService(config: spotifyConfig, auth: authManager)
        let volumeSystem = SystemMediaVolume()
        let mediaVolume = MediaVolumeService(system: volumeSystem)
        let registry = ServiceRegistry(services: [EchoService(), spotify, mediaVolume])
        let router = ServiceRouter(
            registry: registry,
            permissions: PermissionStore(),
            identityVerifier: verifier,
            knownPackages: packages
        )
        self.registry = registry
        self.router = router
        self.spotifyService = spotify
        self.mediaVolumeService = mediaVolume
        self.musicBridge = MusicBridge(
            spotify: spotify,
            volume: mediaVolume,
            isServiceEnabled: { [registry] serviceID in
                registry.isEnabled(serviceID: serviceID)
            }
        )
        self.spotifyAuth = authManager
        self.identityVerifier = verifier
    }

    // package -> expected P2P fingerprints derived from bundled + imported .bin files.
    // Read at startup and when the imported-app catalog changes; never on the request path.
    private static func currentInstalledFingerprints() -> [String: Set<String>] {
        var installed: [String: Set<String>] = [:]
        for app in WatchAppCatalog.all + ImportedWatchApps.load() {
            var fingerprints = installed[app.package] ?? []
            if let fingerprint = app.fingerprint, !fingerprint.isEmpty {
                fingerprints.insert(fingerprint)
            }
            installed[app.package] = fingerprints
        }
        return installed
    }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        musicBridge.attach(presenter: self)
        let adapter = PlatformServiceHost(host: host)
        serviceHost = adapter
        router.outbound = self
        router.log = { [weak adapter] kind, text in adapter?.log(kind, text) }
        refreshInstalledApps()
        for service in registry.services {
            service.attach(host: adapter, registry: registry)
        }
        // Auth state changes update the status text in the existing Companion services section.
        spotifyAuth.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.registry.notifyChanged() }
            }
            .store(in: &cancellables)
    }

    func watchAppsChanged() {
        refreshInstalledApps()
    }

    private func refreshInstalledApps() {
        identityVerifier.refresh(installed: Self.currentInstalledFingerprints())
        router.reconcilePermissions()
    }

    func watchPaired() {
        // Requests fetch on demand; there is no phone-side polling timer to start here.
        musicBridge.watchPaired()
    }

    func connectionLost() {
        musicBridge.connectionLost()
        router.connectionLost()
    }

    func musicScreenOpened() {
        musicBridge.musicScreenOpened()
    }

    func musicButton(_ button: MusicControl.Button?, volume: Int?) {
        musicBridge.musicButton(button, volume: volume)
    }

    func handle(_ message: [String: Any], from package: String) async -> Bool {
        await router.handle(message, from: package)
    }

    func handle(_ message: [String: Any], from package: String, sourceFingerprint: String?) async -> Bool {
        await router.handle(message, from: package, claimedFingerprint: sourceFingerprint)
    }

    func sections() -> AnyView {
        AnyView(PlatformSettingsView(registry: registry, router: router))
    }
}

extension PlatformFeature: MusicCardPresenting {
    func showMusicCard(top: String, main: String, playing: Bool, volumePercent: Int) {
        host?.showOnMusicScreen(top: top, main: main, playing: playing, volumePercent: volumePercent)
    }

    func logMusicCard(_ kind: LogKind, _ text: @autoclosure () -> String) {
        host?.log(kind, text())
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
