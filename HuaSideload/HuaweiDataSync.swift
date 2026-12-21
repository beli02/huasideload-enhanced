import Foundation

// DataSync (service 0x37): the phone ↔ watch config/event/data channel behind many Huawei native
// apps. Find Watch is built on it: the phone sends a 0x37/0x01 config command to the watch's
// "findDevice" module and the watch rings/vibrates the user can find it.
//
// Pure Foundation by design: this file compiles under "swift test" (see Package.swift), and the
// wire format is ported 1:1 from Gadgetbridge (devices/huawei/packets/DataSync.java,
// service/devices/huawei/datasync/HuaweiDataSyncFindDevice.java and HuaweiDataSyncCommon.java).

enum HuaweiDataSync {
    static let serviceId: UInt8 = 0x37
    static let configCommand: UInt8 = 0x01
    static let eventCommand: UInt8 = 0x02
    static let dataCommand: UInt8 = 0x03
    static let dictDataCommand: UInt8 = 0x04
    /// The watch answers every command with 0x7F = 100000 when the request was accepted.
    static let replyOK = 100_000
}

// Find device ("Find watch", phone → watch): config id 900100002 (FIND_DEVICE, 0x35A66FA2),
// module hw.unitedevice.finddevice with package name findDevice. action 2 = start ringing,
// action 1 = stop. Gated on expand-capability bits 79 (can be found at all) and 83 (accepts
// config commands). The packet structure follows HuaweiHealth/Gadgetbridge exactly:
//   0x01 = source package (hw.unitedevice.finddevice)
//   0x02 = destination package (findDevice)
//   0x83 = container of one or more items, each 0x84:
//      0x05 = configId (4-byte big-endian)
//      0x06 = action (byte)
//      0x07 = optional data bytes
//      0x08 = optional unknown (long)
// The reply carries the same tags with 01/02 swapped (the watch becomes the source) and 0x7F code.
enum FindWatchConfig {
    static let configId: UInt32 = 900_100_002
    static let sourcePackage = "hw.unitedevice.finddevice"
    static let destinationPackage = "findDevice"
    static let actionStart: UInt8 = 2
    static let actionStop: UInt8 = 1

    /// The full 0x37/0x01 config-command TLV for one action.
    static func request(action: UInt8) -> HuaweiTLV {
        let item = HuaweiTLV()
            .with(0x05, .bigEndian(configId))
            .with(0x06, [action])
        let list = HuaweiTLV().with(0x84, item.serialize())
        return HuaweiTLV()
            .with(0x01, Array(sourcePackage.utf8))
            .with(0x02, Array(destinationPackage.utf8))
            .with(0x83, list.serialize())
    }

    static var ringRequest: HuaweiTLV { request(action: actionStart) }
    static var stopRequest: HuaweiTLV { request(action: actionStop) }

    /// A DataSync reply whose source package is the findDevice module. This is how our request's
    /// answer is told apart from the watch's unrelated, unsolicited 0x37/0x01 frames (which the
    /// log floods with): in the response the packages come back swapped (the watch is the source).
    static func isFindDeviceReply(_ tlv: HuaweiTLV?) -> Bool {
        guard let tlv else { return false }
        return tlv.value(0x01).map { String(decoding: $0, as: UTF8.self) } == destinationPackage
    }

    /// Parsed 0x37/0x01 acknowledgement. code is the 0x7F result (100000 = OK); ok is whether it
    /// was accepted; the echoed action/id (when present) are kept for diagnosis.
    struct Ack: Equatable {
        let sourcePackage: String
        let destinationPackage: String
        let code: Int
        let ok: Bool
        let action: UInt8?
        let configIdRaw: [UInt8]

        init(tlv: HuaweiTLV) {
            sourcePackage = tlv.value(0x01).map { String(decoding: $0, as: UTF8.self) } ?? ""
            destinationPackage = tlv.value(0x02).map { String(decoding: $0, as: UTF8.self) } ?? ""
            code = tlv.int(0x7F) ?? HuaweiDataSync.replyOK
            ok = code == HuaweiDataSync.replyOK
            // The echoed item (0x83 container → first 0x84) carries action 06 and id 05.
            let item = tlv.value(0x83).flatMap { try? HuaweiTLV.parse($0) }?
                .value(0x84).flatMap { try? HuaweiTLV.parse($0) }
            action = item?.value(0x06)?.first
            configIdRaw = item?.value(0x05) ?? []
        }
    }
}

// Expand-capability gate for Find Watch. The bits come from the 0x01/0x37 reply's tag 0x01 bytes;
// the layout is bit (which % 8) of byte (which / 8), lsb-first, exactly as PairingSetup does for
// its own bits. Three outcomes so a failed bitmap fetch never blocks an honest attempt.
enum FindWatchCapability {
    static let findDeviceBit = 79
    static let deviceCommandConfigBit = 83

    enum Verdict: Equatable {
        case allowed
        case blocked(missing: [Int])
        case unknown
    }

    static func bit(_ bits: [UInt8], _ which: Int) -> Bool {
        guard which >= 0, which / 8 < bits.count else { return false }
        return bits[which / 8] & (1 << (which % 8)) != 0
    }

    static func verdict(bits: [UInt8]?) -> Verdict {
        guard let bits, !bits.isEmpty else { return .unknown }
        let missing = [findDeviceBit, deviceCommandConfigBit].filter { !bit(bits, $0) }
        return missing.isEmpty ? .allowed : .blocked(missing: missing)
    }
}
