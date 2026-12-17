import Foundation

// Native iPhone media-volume probe. The provider is deliberately separate from Spotify
// Connect volume: it changes the phone's current audio route volume only when the user
// explicitly enables this service and sends the debug step.
struct MediaVolumeReading: Equatable {
    var percent: Int
    var route: String
    var available: Bool
}

protocol MediaVolumeSystem: AnyObject {
    func reading() -> MediaVolumeReading
    func setPercent(_ percent: Int) -> Bool
}

enum MediaVolumeError: Error, Equatable {
    case unavailable
    case unchanged
    case routeChanged
    case writeFailed
}

struct MediaVolumeStepResult: Equatable {
    let before: Int
    let requested: Int
    let after: Int
    let route: String
    let applied: Bool
}

enum MediaVolumeMath {
    // One sixteenth matches the hardware volume increment used by the source plugin.
    static let stepPercent = 6

    static func clampPercent(_ value: Int) -> Int {
        min(100, max(0, value))
    }

    static func requested(before: Int, direction: Int) -> Int {
        clampPercent(before + (direction < 0 ? -stepPercent : stepPercent))
    }

    static func halved(_ text: String) -> String {
        guard text.utf8.count > 80 else { return text }
        return ProtocolCodec.truncateUTF8(text, maxBytes: 80)
    }
}

// Source attribution for the MPVolumeView set/readback technique:
// https://github.com/boogie/cordova-plugin-boogie-volumebuttons
// Revision 8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c (v1.1.0), MIT license,
// Copyright (c) 2026 András Bártházi. Full notice in docs/THIRD_PARTY_NOTICES.md.
enum MediaVolumeAttribution {
    static let repository = "https://github.com/boogie/cordova-plugin-boogie-volumebuttons"
    static let revision = "8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c"
    static let license = "MIT"
}
