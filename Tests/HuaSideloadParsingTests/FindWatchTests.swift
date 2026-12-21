import XCTest
@testable import HuaSideloadParsing

final class FindWatchTests: XCTestCase {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testRingAndStopTLVStructure() throws {
        for action in [FindWatchConfig.actionStart, FindWatchConfig.actionStop] {
            let tlv = FindWatchConfig.request(action: action)
            XCTAssertEqual(tlv.value(0x01), bytes(FindWatchConfig.sourcePackage))
            XCTAssertEqual(tlv.value(0x02), bytes(FindWatchConfig.destinationPackage))
            let list = try XCTUnwrap(tlv.value(0x83), "container 0x83")
            let item = try XCTUnwrap(try HuaweiTLV.parse(list).value(0x84), "item 0x84 inside list")
            let itemTLV = try HuaweiTLV.parse(item)
            // 4-byte big-endian config id 900100002 = 0x35A66FA2
            XCTAssertEqual(itemTLV.value(0x05), [0x35, 0xA6, 0x6F, 0xA2])
            XCTAssertEqual(itemTLV.value(0x06), [action])
        }
    }

    func testRingVsStopDifferOnlyByAction() throws {
        let ring = FindWatchConfig.ringRequest
        let stop = FindWatchConfig.stopRequest
        XCTAssertNotEqual(ring.serialize(), stop.serialize())
        let list = try HuaweiTLV.parse(try XCTUnwrap(stop.value(0x83)))
        let item = try HuaweiTLV.parse(try XCTUnwrap(list.value(0x84)))
        XCTAssertEqual(item.value(0x06), [FindWatchConfig.actionStop])
    }

    func testParseAckSuccess() throws {
        // The reply swaps packages: the watch is now the source (0x01 = findDevice).
        let ackTLV = HuaweiTLV()
            .with(0x01, bytes("findDevice"))
            .with(0x02, bytes("hw.unitedevice.finddevice"))
            .with(0x7F, .bigEndian(UInt32(HuaweiDataSync.replyOK)))
        let ack = FindWatchConfig.Ack(tlv: ackTLV)
        XCTAssertTrue(ack.ok)
        XCTAssertEqual(ack.code, HuaweiDataSync.replyOK)
        XCTAssertEqual(ack.sourcePackage, "findDevice")
        XCTAssertEqual(ack.destinationPackage, "hw.unitedevice.finddevice")
    }

    func testParseAckError() throws {
        let ackTLV = HuaweiTLV()
            .with(0x01, bytes("findDevice"))
            .with(0x7F, .bigEndian(UInt32(0x186A1)))
        let ack = FindWatchConfig.Ack(tlv: ackTLV)
        XCTAssertFalse(ack.ok)
        XCTAssertEqual(ack.code, 0x186A1)
    }

    func testAckWithout7FFallsBackToOK() {
        let ack = FindWatchConfig.Ack(tlv: HuaweiTLV().with(0x01, bytes("findDevice")))
        XCTAssertTrue(ack.ok)
        XCTAssertEqual(ack.code, FindWatchConfig.Ack(tlv: HuaweiTLV()).code)
    }

    func testAckEchoedItem() throws {
        // A reply may echo the config item: 0x83 → 0x84 → 05/06. The parser must recover action+id.
        let item = FindWatchConfig.request(action: FindWatchConfig.actionStart)
        let ackTLV = HuaweiTLV()
            .with(0x01, bytes("findDevice"))
            .with(0x83, item.value(0x83)!)
        let list = try HuaweiTLV.parse(try XCTUnwrap(ackTLV.value(0x83)))
        let inner = try HuaweiTLV.parse(try XCTUnwrap(list.value(0x84)))
        XCTAssertEqual(inner.value(0x06), [FindWatchConfig.actionStart])
        XCTAssertEqual(inner.value(0x05), [0x35, 0xA6, 0x6F, 0xA2])
    }

    func testIsFindDeviceReply() {
        XCTAssertTrue(FindWatchConfig.isFindDeviceReply(HuaweiTLV().with(0x01, bytes("findDevice"))))
        XCTAssertFalse(FindWatchConfig.isFindDeviceReply(HuaweiTLV().with(0x01, bytes("com.huawei.other"))))
        XCTAssertFalse(FindWatchConfig.isFindDeviceReply(HuaweiTLV()))
        XCTAssertFalse(FindWatchConfig.isFindDeviceReply(nil))
    }

    func testCapabilityGate() {
        // Empty bitmap (or one the watch can't answer with 0x01) → unknown
        XCTAssertEqual(FindWatchCapability.verdict(bits: nil), .unknown)
        XCTAssertEqual(FindWatchCapability.verdict(bits: []), .unknown)
        // bit 79 = byte 9 bit 7 (LSB-first); bit 83 = byte 10 bit 3
        var bits = [UInt8](repeating: 0, count: 11)
        bits[9] |= 1 << 7   // 79
        bits[10] |= 1 << 3  // 83
        XCTAssertEqual(FindWatchCapability.verdict(bits: bits), .allowed)
        bits[9] = 0
        XCTAssertEqual(FindWatchCapability.verdict(bits: bits), .blocked(missing: [FindWatchCapability.findDeviceBit]))
        bits[9] |= 1 << 7
        bits[10] = 0
        XCTAssertEqual(FindWatchCapability.verdict(bits: bits), .blocked(missing: [FindWatchCapability.deviceCommandConfigBit]))
    }

    func testCapabilityBitLocations() {
        XCTAssertTrue(FindWatchCapability.bit([0xFF], 0))
        XCTAssertTrue(FindWatchCapability.bit([0x80], 7))
        XCTAssertFalse(FindWatchCapability.bit([0xFF], 8), "bit 8 is in byte 1")
        XCTAssertFalse(FindWatchCapability.bit([0xFF, 0x00], 15))
        XCTAssertTrue(FindWatchCapability.bit([0xFF, 0xFF], 8))
    }

    func testConfigIdHex() {
        XCTAssertEqual(String(900_100_002, radix: 16), "35a66fa2")
    }
}
