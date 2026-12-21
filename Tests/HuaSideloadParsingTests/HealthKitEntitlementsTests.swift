import XCTest
@testable import HuaSideloadParsing

final class HealthKitEntitlementsTests: XCTestCase {
    // MARK: - Synthetic signed Mach-O

    /// A minimal 64-bit Mach-O: header + one LC_CODE_SIGNATURE load command + an embedded-signature
    /// SuperBlob whose entitlements slot holds the given XML plist.
    private static func signedMachO(entitlementsXML: String?, slotType: UInt32 = 5) -> [UInt8] {
        let payload = Array((entitlementsXML ?? "").utf8)
        let blobLength = 8 + payload.count
        let superLength = 12 + 8 + blobLength
        var out: [UInt8] = []
        func le(_ v: UInt32) { out += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        func be(_ v: UInt32) { out += [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        // Mach-O 64 header: magic, cputype (arm64), cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved
        le(0xFEEDFACF); le(0x0100_000C); le(0); le(2); le(1); le(16); le(0); le(0)
        // LC_CODE_SIGNATURE (0x1D): cmd, cmdsize=16, dataoff=48 (32-byte header + 16-byte command), datasize
        le(0x1D); le(16); le(48); le(UInt32(superLength))
        // SuperBlob: magic 0xFADE0CC0, length, count=1, then the index entry {type, offset}.
        // The entry's offset is relative to the SuperBlob start: 12 (header) + 8 (the entry) = 20.
        be(0xFADE0CC0); be(UInt32(superLength)); be(1)
        be(slotType); be(20)
        // Entitlements blob: magic 0xFADE7171, length, payload
        be(0xFADE7171); be(UInt32(blobLength))
        out += payload
        return out
    }

    /// The same image wrapped in a FAT container with a single arm64 slice.
    private static func fatMachO(entitlementsXML: String?) -> [UInt8] {
        let thin = signedMachO(entitlementsXML: entitlementsXML)
        var out: [UInt8] = []
        func be(_ v: UInt32) { out += [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        be(0xCAFEBABE); be(1)
        be(0x0100_000C); be(0); be(UInt32(8 + 20)); be(UInt32(thin.count)); be(12)
        out += thin
        return out
    }

    private static let healthKitXML =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>com.apple.developer.healthkit</key><true/></dict></plist>"

    // MARK: - Code-signature parse

    func testCodeSignatureHealthKitGranted() {
        let image = Self.signedMachO(entitlementsXML: Self.healthKitXML)
        let entitlements = HealthKitEntitlements.entitlementsFromCodeSignature(executable: image)
        XCTAssertEqual(entitlements?["com.apple.developer.healthkit"] as? Bool, true)
    }

    func testCodeSignatureWithoutHealthKitKey() {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>com.apple.developer.team-identifier</key><string>ABC</string></dict></plist>"
        let entitlements = HealthKitEntitlements.entitlementsFromCodeSignature(executable: Self.signedMachO(entitlementsXML: xml))
        XCTAssertNotNil(entitlements, "signature parses, but HealthKit is not granted")
        XCTAssertEqual(entitlements?["com.apple.developer.healthkit"] as? Bool, nil)
    }

    func testCodeSignatureWrongSlot() {
        XCTAssertNil(HealthKitEntitlements.entitlementsFromCodeSignature(
            executable: Self.signedMachO(entitlementsXML: Self.healthKitXML, slotType: 0x10000)),
            "only slot 5 (entitlements) is read")
    }

    func testCodeSignatureFATImage() {
        let entitlements = HealthKitEntitlements.entitlementsFromCodeSignature(
            executable: Self.fatMachO(entitlementsXML: Self.healthKitXML))
        XCTAssertEqual(entitlements?["com.apple.developer.healthkit"] as? Bool, true)
    }

    func testCodeSignatureGarbageAndUnsigned() {
        XCTAssertNil(HealthKitEntitlements.entitlementsFromCodeSignature(executable: [0x01, 0x02, 0x03]))
        XCTAssertNil(HealthKitEntitlements.entitlementsFromCodeSignature(executable: []))
        // A Mach-O with no LC_CODE_SIGNATURE (unsigned device build)
        var unsigned: [UInt8] = []
        func le(_ v: UInt32) { unsigned += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        le(0xFEEDFACF); le(0x0100_000C); le(0); le(2); le(0); le(0); le(0); le(0)
        XCTAssertNil(HealthKitEntitlements.entitlementsFromCodeSignature(executable: unsigned))
    }

    // MARK: - Provisioning profile (diagnostics parser, unchanged behavior)

    private static func profile(_ entitlementsXML: String) -> Data {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
        \(entitlementsXML)
            </dict>
        </dict>
        </plist>
        """
        return Data([0x00, 0x01, 0x82]) + Data(plist.utf8) + Data([0xFF, 0xFE, 0x00])
    }

    func testProfileHealthKitEntitled() {
        XCTAssertTrue(HealthKitEntitlements.healthKitAllowed(in: Self.profile("<key>com.apple.developer.healthkit</key><true/>")))
    }

    func testProfileHealthKitNotEntitled() {
        XCTAssertFalse(HealthKitEntitlements.healthKitAllowed(in: Self.profile("<key>com.apple.developer.healthkit</key><false/>")))
        XCTAssertFalse(HealthKitEntitlements.healthKitAllowed(in: Self.profile("<key>com.apple.developer.team-identifier</key><string>ABC</string>")))
    }

    func testProfileGarbageAndEmptyData() {
        XCTAssertNil(HealthKitEntitlements.entitlements(in: Data([0x01, 0x02, 0x03])))
        XCTAssertNil(HealthKitEntitlements.entitlements(in: Data()))
        XCTAssertFalse(HealthKitEntitlements.healthKitAllowed(in: Data([0x01, 0x02, 0x03])))
    }

    func testProfilePlistWithBinaryJunkAroundSurvives() {
        var junk = Data(repeating: 0xD0, count: 64)
        junk += Self.profile("<key>com.apple.developer.healthkit</key><true/>")
        junk += Data(repeating: 0xFF, count: 32)
        XCTAssertTrue(HealthKitEntitlements.healthKitAllowed(in: junk))
    }
}
