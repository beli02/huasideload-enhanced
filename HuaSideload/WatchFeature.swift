import SwiftUI

// A feature plugged into HuaSideload. The core does the Bluetooth connection, pairing, installing/removing watch apps,
// uploading music to the watch and messaging with watch apps. Everything on top of that is a WatchFeature.
//
// To keep your own features out of this repo, build them in a separate project that compiles this core plus your files,
// and define an NSObject class named @objc(HuaSideloadPrivateFeatures) implementing WatchFeatureProvider.
// WatchFeatures.load() finds it at runtime (README > "Keeping your own features in a separate project").
@MainActor
protocol WatchFeature: AnyObject {
    // Packages of the watch apps it talks to (incoming messages are routed by these)
    var watchPackages: [String] { get }
    // Whether this feature drives the watch's built-in music screen (service 0x25); at most one feature
    var ownsMusicScreen: Bool { get }

    func attach(to host: WatchFeatureHost)
    func watchPaired()
    func connectionLost()
    // The watch user tapped Find-device (0x0B): start (or stop) ringing the phone
    func findPhoneRequested(_ start: Bool)
    // The watch asked the phone to push weather (0x0F weather check); push the current conditions
    func weatherRequested()
    // The watch asked for the current alarm list (0x08/0x03); reply with the phone's alarms
    func watchRequestedAlarms()
    // A JSON message from a watch app; return true if handled
    func handle(_ message: [String: Any], from package: String) async -> Bool
    // Raw P2P data addressed to a feature's module (calendar); return true if the packet belonged to it
    func handleP2PData(_ data: [UInt8], from source: String) async -> Bool
    // A file the watch pushed to the phone for this feature (screenshots); return true if handled
    func handleP2PFile(name: String, data: [UInt8], from source: String) async -> Bool
    // Same, with the transport-provided source fingerprint TLV (optional) for app identity verification
    func handle(_ message: [String: Any], from package: String, sourceFingerprint: String?) async -> Bool
    // Bundled/imported watch app catalog changed (import, scan, forget)
    func watchAppsChanged()
    func musicScreenOpened()
    func musicButton(_ button: MusicControl.Button?, volume: Int?)
    // Sections shown on the main screen below Status
    func sections() -> AnyView
    // Filming mode (a clean main screen for screen recordings): the toolbar button only shows if a feature offers it
    var offersFilmMode: Bool { get }
    // Bundled watch apps (by name, i.e. the .bin file name) hidden from the main screen in filming mode
    var filmModeHiddenApps: [String] { get }
}

extension WatchFeature {
    var ownsMusicScreen: Bool { false }
    // Features that don't talk to a watch app just ignore app messages.
    func handle(_ message: [String: Any], from package: String) async -> Bool { false }
    func handle(_ message: [String: Any], from package: String, sourceFingerprint: String?) async -> Bool {
        await handle(message, from: package)
    }
    func handleP2PData(_ data: [UInt8], from source: String) async -> Bool { false }
    func handleP2PFile(name: String, data: [UInt8], from source: String) async -> Bool { false }
    func watchAppsChanged() {}
    func watchPaired() {}
    func connectionLost() {}
    func findPhoneRequested(_ start: Bool) {}
    func weatherRequested() {}
    func watchRequestedAlarms() {}
    func musicScreenOpened() {}
    func musicButton(_ button: MusicControl.Button?, volume: Int?) {}
    func sections() -> AnyView { AnyView(EmptyView()) }
    var offersFilmMode: Bool { false }
    var filmModeHiddenApps: [String] { [] }
}

// What features can use from the core
@MainActor
protocol WatchFeatureHost: AnyObject {
    var isPaired: Bool { get }
    // Bridge for messaging a watch app (the package must belong to a .bin bundled in the app)
    func bridge(for package: String) -> WatchAppBridge?
    // The two lines, play/pause icon and volume (percent) on the watch's built-in music screen
    func showOnMusicScreen(top: String, main: String, playing: Bool, volumePercent: Int)
    // A vibrating notification on the watch
    func notify(title: String, text: String)
    // Phone audio through the watch speaker (rings the watch; see WatchSpeaker)
    var speaker: WatchSpeaker { get }
    // Events from the watch wake the app in the background; this asks iOS for time until the work is done
    func inBackground(_ name: String, _ work: @escaping () async -> Void)
    func log(_ kind: LogKind, _ text: @autoclosure () -> String)

    // Raw Huawei protocol access for phone-driven services (find-phone 0x0B, weather 0x0F, alarms 0x08,
    // contacts 0x03, GPS 0x18, calendar P2P/0x28). These speak to the watch directly, outside the watch-app
    // message channel (bridge). A feature driving a built-in watch screen or service uses these.
    func sendCommand(_ service: UInt8, _ command: UInt8, _ tlv: HuaweiTLV)
    func requestCommand(_ service: UInt8, _ command: UInt8, _ tlv: HuaweiTLV, label: String, timeout: Double) async throws -> HuaweiPacket
    // DataSync (0x37/0x01) config command to the watch (find-watch/Find device). `match` picks the
    // actual answer to our request among the watch's unsolicited 0x37/0x01 frames.
    func requestDataSyncConfig(_ tlv: HuaweiTLV, label: String, timeout: Double,
                               match: @escaping (HuaweiPacket) -> Bool) async throws -> HuaweiPacket
    // Send a P2P data frame to a watch system app (calendar). Pings the target first; returns whether a reply came.
    func sendP2PCommand(_ data: [UInt8], to destination: String) async -> Bool
    // Same with an explicit source module and fingerprints (the screenshot service).
    func sendP2PData(_ data: [UInt8], from module: String, to destination: String,
                     sourceFingerprint: String, destinationFingerprint: String) async -> Bool
    func uploadFile(_ data: [UInt8], name: String, type: UInt8, to addressee: FileUpload.Addressee?,
                    progress: @escaping (Double) -> Void) async throws
    // Waits until the session's upload slot is free (pairing-time uploads like notification icons
    // run first), so a scheduled upload never fails with "another upload is running".
    func waitForUploadIdle(timeout: Double) async
}

@MainActor
protocol WatchFeatureProvider {
    func makeFeatures() -> [WatchFeature]
}

@MainActor
enum WatchFeatures {
    static func load() -> [WatchFeature] {
        var features: [WatchFeature] = [
            HelloFeature(),
            // iPhone → Watch services: Find My Phone, Weather, Alarms, Contacts, Calendar. Each is a
            // phone-driven Huawei protocol service (see HuaweiPhoneServices.swift). Registered as
            // separate features so the Features tab's List gives each one its own section.
            FindMyPhoneFeature(),
            FindWatchFeature(),
            WeatherFeature(),
            AlarmsFeature(),
            ContactsFeature(),
            CalendarFeature(),
            ScreenshotFeature(),
        ]
        if let type = NSClassFromString("HuaSideloadPrivateFeatures") as? NSObject.Type,
           let provider = type.init() as? WatchFeatureProvider {
            features += provider.makeFeatures()
        }
        return features
    }
}
