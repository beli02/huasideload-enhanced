import XCTest
@testable import HuaSideloadParsing

final class HeartRateAlertLogicTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    func testHighAlertFiresOnceUntilRearmed() {
        var state = HeartRateAlertState()
        let t0 = base
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 135, high: 130, low: 45, state: &state, lastAlert: nil, now: t0), .high)
        // Still high (or higher) — no repeated alert while disarmed.
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 140, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(120)))
        // Drop into the re-arm band (<= high - 5) → armed again.
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 124, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(130)))
        XCTAssertTrue(state.highArmed)
        // Back up after the cooldown → fires again.
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 131, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(140)), .high)
    }

    func testLowAlertAndRearm() {
        var state = HeartRateAlertState()
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 40, high: 130, low: 45, state: &state, lastAlert: nil, now: base), .low)
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 44, high: 130, low: 45, state: &state, lastAlert: (.low, base), now: base.addingTimeInterval(200)))
        // Re-arm at >= low + 5; after cooldown, a new low fires.
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 50, high: 130, low: 45, state: &state, lastAlert: (.low, base), now: base.addingTimeInterval(201)))
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 45, high: 130, low: 45, state: &state, lastAlert: (.low, base), now: base.addingTimeInterval(202)), .low)
    }

    func testCooldownSuppresses() {
        var state = HeartRateAlertState()
        let t0 = base
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 140, high: 130, low: 45, state: &state, lastAlert: nil, now: t0), .high)
        // Re-arm quickly (dip) and spike again inside the cooldown → suppressed.
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 120, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(10)))
        XCTAssertTrue(state.highArmed)
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 150, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(20)))
        // After the cooldown the re-armed alert fires.
        XCTAssertEqual(HeartRateAlertLogic.evaluate(bpm: 150, high: 130, low: 45, state: &state, lastAlert: (.high, t0), now: t0.addingTimeInterval(HeartRateAlertLogic.cooldown)), .high)
    }

    func testNoiseAndBadThresholdsIgnored() {
        var state = HeartRateAlertState()
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 10, high: 130, low: 45, state: &state, lastAlert: nil, now: base))
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 300, high: 130, low: 45, state: &state, lastAlert: nil, now: base))
        XCTAssertNil(HeartRateAlertLogic.evaluate(bpm: 140, high: 100, low: 100, state: &state, lastAlert: nil, now: base), "low must be below high")
        XCTAssertEqual(HeartRateAlertLogic.validRange, 25...250)
    }
}

final class FileDownloadCodecTests: XCTestCase {
    private func incomingTLV() -> HuaweiTLV {
        HuaweiTLV()
            .with(0x01, Array("shot_1.png".utf8))
            .with(0x02, [0x07])
            .with(0x03, [0x2A])
            .with(0x04, .bigEndian(UInt32(12345)))
            .with(0x08, Array("com.huawei.watch.screenshot".utf8))
            .with(0x09, Array("com.huawei.health".utf8))
            .with(0x0A, Array("SystemApp".utf8))
            .with(0x0B, Array("fp2".utf8))
            .with(0x0D, [0x00])
    }

    func testIncomingParseAndAck() throws {
        let parsed = try XCTUnwrap(FileDownloadCodec.parseIncoming(incomingTLV()))
        XCTAssertEqual(parsed.filename, "shot_1.png")
        XCTAssertEqual(parsed.fileType, 0x07)
        XCTAssertEqual(parsed.fileId, 0x2A)
        XCTAssertEqual(parsed.fileSize, 12345)
        XCTAssertEqual(parsed.sourcePackage, "com.huawei.watch.screenshot")
        XCTAssertEqual(parsed.destinationPackage, "com.huawei.health")
        XCTAssertEqual(parsed.sourceFingerprint, "SystemApp")
        XCTAssertEqual(parsed.destinationFingerprint, "fp2")

        let ack = try HuaweiTLV.parse(FileDownloadCodec.incomingAck(parsed).serialize())
        XCTAssertEqual(ack.value(0x01).map { String(decoding: $0, as: UTF8.self) }, "shot_1.png")
        XCTAssertEqual(ack.value(0x03), [0x2A])
        XCTAssertEqual(ack.int(0x0D), 0)
    }

    func testBlockParse() throws {
        // [fileId][offset BE32][unknown][data…]
        let body: [UInt8] = [0x2A, 0x00, 0x00, 0x10, 0x00, 0x00, 0xDE, 0xAD, 0xBE, 0xEF]
        let block = try XCTUnwrap(FileDownloadCodec.parseBlock(body))
        XCTAssertEqual(block.fileId, 0x2A)
        XCTAssertEqual(block.offset, 0x1000)
        XCTAssertEqual(block.data, [0xDE, 0xAD, 0xBE, 0xEF])
        XCTAssertNil(FileDownloadCodec.parseBlock([0x01, 0x02]))
    }

    func testRequestsAndInfo() throws {
        let hash = try HuaweiTLV.parse(FileDownloadCodec.hashRequest(fileId: 7).serialize())
        XCTAssertEqual(hash.value(0x01), [7])
        XCTAssertEqual(hash.value(0x02), [0x01])
        let blockReq = try HuaweiTLV.parse(FileDownloadCodec.blockRequest(fileId: 7, offset: 4096, size: 2048).serialize())
        XCTAssertEqual(blockReq.value(0x02), [0x00, 0x00, 0x10, 0x00])
        XCTAssertEqual(blockReq.value(0x03), [0x00, 0x00, 0x08, 0x00])
        let info = FileDownloadCodec.parseInfo(HuaweiTLV().with(0x01, [7]).with(0x02, [12]).with(0x04, .bigEndian(UInt32(8192))).with(0x05, [1]))
        XCTAssertEqual(info.timeout, 12)
        XCTAssertEqual(info.maxBlockSize, 8192)
        XCTAssertTrue(info.noEncrypt)
    }
}