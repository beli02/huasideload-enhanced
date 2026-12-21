// swift-tools-version:5.9
// Unit tests for parsing code that needs no watch: run "swift test". The iOS app itself is built with XcodeGen
// (generate.sh); this package only compiles the files listed in "sources".
import PackageDescription

let package = Package(
    name: "HuaSideloadParsing",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(
            name: "HuaSideloadParsing",
            path: "HuaSideload",
            exclude: ["Assets.xcassets"],
            sources: ["HiChainJSON.swift", "HuaweiProtocol.swift", "Localization.swift", "Translations.swift", "PairingSetup.swift",
                      "WatchFaceSupport.swift", "WatchFacePackage.swift", "CredentialStore.swift", "HWTAnalyzer.swift",
                      "HuaweiAuth.swift", "HiChainLite.swift", "HuaweiFeatures.swift", "HuaweiPhoneServices.swift",
                      "HuaweiDataSync.swift",
                      "Platform/PlatformTypes.swift", "Platform/PlatformIdentity.swift", "Platform/PermissionStore.swift",
                      "Platform/BackoffPolicy.swift",
                      "Platform/ServiceRegistry.swift", "Platform/ProtocolCodec.swift", "Platform/ServiceRouter.swift",
                      "Platform/AdaptivePollPolicy.swift", "Services/Echo/EchoService.swift",
                      "Services/Spotify/SpotifyConfig.swift", "Services/Spotify/SpotifyModels.swift",
                      "Services/Spotify/SpotifyTokenStore.swift", "Services/Spotify/SpotifyAPIClient.swift",
                      "Services/Spotify/SpotifyAuthManager.swift", "Services/Spotify/SpotifyService.swift",
                      "Services/Spotify/MusicBridge.swift",
                        "Services/MediaVolume/MediaVolumeModels.swift", "Services/MediaVolume/MediaVolumeService.swift",
                        "Services/FindPhone/FindPhoneAudioArbitration.swift",
                        "Services/HealthKit/HealthKitMapper.swift", "Services/HealthKit/HealthKitEntitlements.swift",
                        "HeartRateAlertLogic.swift"]
        ),
        .testTarget(
            name: "HuaSideloadParsingTests",
            dependencies: ["HuaSideloadParsing"],
            path: "Tests/HuaSideloadParsingTests"
        ),
    ]
)
