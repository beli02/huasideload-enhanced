import Foundation

// Runtime probe for the HealthKit entitlement. Touching HKHealthStore (authorization, saves,
// queries) without the `com.apple.developer.healthkit` entitlement makes iOS abort the app with
// an uncatchable Objective-C exception — and `HKHealthStore.isHealthDataAvailable()` returns
// true on any iPhone regardless of the entitlement, so it cannot be used as the gate.
//
// THE GROUND TRUTH is the entitlements blob inside the executable's code signature: that is what
// the kernel grants at runtime. A provisioning profile (`embedded.mobileprovision`) only lists
// what CAN be granted — signing services (e.g. Signulous) ship profiles that advertise HealthKit
// while signing the binary WITHOUT embedding the entitlement, which crashed the app once the
// profile-based probe believed it. The code-signature parse below cannot lie: no embedded grant
// = not entitled. Pure Foundation, unit-tested with synthetic signed Mach-O images.

enum HealthKitEntitlements {
    // MARK: - Code signature (authoritative)

    static func be32(_ b: [UInt8], _ o: Int) -> UInt32? {
        guard o >= 0, o + 4 <= b.count else { return nil }
        return UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }

    static func le32(_ b: [UInt8], _ o: Int) -> UInt32? {
        guard o >= 0, o + 4 <= b.count else { return nil }
        return UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }

    /// The entitlements dictionary embedded in the executable's code signature. Thin 64-bit Mach-O
    /// (what device builds produce) and FAT images with an arm64 slice are supported. Returns nil
    /// when the image is unsigned or unparseable — treated as NOT entitled, because touching
    /// HealthKit in that state would crash.
    static func entitlementsFromCodeSignature(executable: [UInt8]) -> [String: Any]? {
        // The thin Mach-O magic is stored little-endian on arm (bytes CF FA ED FE); the FAT
        // container magic is big-endian.
        guard let magic = le32(executable, 0) else { return nil }
        var base = 0
        if magic == 0xFEEDFACF {
            base = 0
        } else if magic == 0xBEBAFECA || be32(executable, 0) == 0xCAFEBABE {
            // FAT: find the arm64 slice (CPU_TYPE_ARM64 = 0x0100000C)
            let slices = Int(be32(executable, 4) ?? 0)
            for i in 0..<min(slices, 16) {
                let entry = 8 + i * 20
                if be32(executable, entry) == 0x0100_000C {
                    base = Int(be32(executable, entry + 8) ?? 0)
                    break
                }
            }
            guard le32(executable, base) == 0xFEEDFACF else { return nil }
        } else {
            return nil
        }
        // Load commands: find LC_CODE_SIGNATURE (0x1D) → linkedit_data_command {cmd, cmdsize, dataoff, datasize}
        let ncmds = Int(be32(executable, base + 16) ?? 0)
        var offset = base + 32
        var signatureOffset: Int?
        for _ in 0..<min(ncmds, 256) {
            guard let cmd = le32(executable, offset), let size = le32(executable, offset + 4), Int(size) >= 8 else { break }
            if cmd == 0x1D {
                // dataoff is relative to the slice start (base), which is 0 for a thin image.
                signatureOffset = base + Int(le32(executable, offset + 8) ?? 0)
                break
            }
            offset += Int(size)
        }
        // Embedded signature SuperBlob (CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0):
        // {magic, length, count, index entries {type, offset}}; entitlements = slot 5.
        guard let sig = signatureOffset, sig > 0, sig + 12 <= executable.count,
              be32(executable, sig) == 0xFADE0CC0 else { return nil }
        let count = Int(be32(executable, sig + 8) ?? 0)
        for i in 0..<min(count, 32) {
            let entry = sig + 12 + i * 8
            guard Int(be32(executable, entry) ?? 0) == 5 else { continue } // CSSLOT_ENTITLEMENTS
            let blob = sig + Int(be32(executable, entry + 4) ?? 0)
            guard be32(executable, blob) == 0xFADE7171 else { continue } // CSMAGIC_EMBEDDED_ENTITLEMENTS
            let length = Int(be32(executable, blob + 4) ?? 0)
            guard length > 8, blob + length <= executable.count else { continue }
            let payload = Data(executable[(blob + 8)..<min(blob + length, executable.count)])
            return (try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil)) as? [String: Any]
        }
        return nil
    }

    // MARK: - Provisioning profile (diagnostics; kept + tested, no longer the gate)

    /// The Entitlements dictionary inside a provisioning profile (a CMS blob wrapping an XML
    /// plist). Returns nil when there is no plist to parse. Only ASCII keys/values matter here,
    /// so decoding the blob as ISO-Latin-1 and slicing out the plist is safe.
    static func entitlements(in data: Data) -> [String: Any]? {
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>") else { return nil }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }
        return dict["Entitlements"] as? [String: Any]
    }

    static func healthKitAllowed(in data: Data) -> Bool {
        entitlements(in: data)?["com.apple.developer.healthkit"] as? Bool == true
    }

    // MARK: - Running app

    private static var cachedRunning: Bool?

    /// Whether the running app is signed with the HealthKit entitlement, judged by its code
    /// signature. Cached: entitlements cannot change within a process lifetime. Always consulted
    /// before an HKHealthStore is constructed.
    static var running: Bool {
        if let cached = cachedRunning { return cached }
        let result: Bool
        if let url = Bundle.main.executableURL, let data = try? Data(contentsOf: url),
           let entitlements = entitlementsFromCodeSignature(executable: [UInt8](data)) {
            result = entitlements["com.apple.developer.healthkit"] as? Bool == true
        } else {
            result = false
        }
        cachedRunning = result
        return result
    }
}
