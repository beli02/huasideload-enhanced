import XCTest
@testable import HuaSideloadParsing

// Phase 0 — long notification payloads are sliced like other large requests (0x02/0x01).
// The bridge change is `sendNotification(..., sliced: true)`; here we verify the slicing
// primitive itself: a long body comes back exactly, every slice fits the BLE limit, and
// the parser's reassembly matches the unsliced body.
final class HuaweiProtocolSliceTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    func testLongNotificationBodySlicesAndReassembles() throws {
        // A realistic long notification: title + 300-char sender + ~2500 chars of body.
        let longText = String(repeating: "Bu çok uzun bir bildirim metni — the quick brown fox jumps over the lazy dog. ", count: 30)
        let sender = String(repeating: "A Really Long Application Display Name ", count: 6)
        let tlv = WatchNotification.request(id: 7, title: "Long notification", sender: sender, text: longText, appId: "com.example.app")
        var body = tlv.serialize()
        XCTAssertGreaterThan(body.count, 500, "the test notification should exceed one small frame")

        // Slice with a small limit (e.g. a 200-byte BLE write window) as the session does.
        let slices = HuaweiPacket.serializeSliced(serviceId: 0x02, commandId: 0x01, body: body, sliceSize: 200)
        XCTAssertGreaterThan(slices.count, 1, "a long body should produce multiple slices")
        for frame in slices {
            XCTAssertLessThanOrEqual(frame.count, 200, "each slice must fit the write limit")
        }

        // Feed the slices through the real reassembler and check the recovered body.
        let parser = HuaweiPacketParser()
        var recovered: [HuaweiPacket] = []
        for frame in slices {
            for result in parser.feed(frame) {
                switch result {
                case .success(let packet): recovered.append(packet)
                case .failure(let error): XCTFail("slice parse failed: \(error)")
                }
            }
        }
        XCTAssertEqual(recovered.count, 1, "all slices should reassemble into exactly one packet")
        let packet = try XCTUnwrap(recovered.first)
        XCTAssertEqual(packet.serviceId, 0x02)
        XCTAssertEqual(packet.commandId, 0x01)
        XCTAssertEqual(packet.body, body, "reassembled body must match the unsliced body")
        XCTAssertNotNil(packet.tlv, "the reassembled notification body should parse back as a TLV")
    }

    func testShortBodyProducesSingleUnslicedFrame() throws {
        let tlv = WatchNotification.request(id: 1, title: "Hi", sender: "App", text: "Short", appId: nil)
        let body = tlv.serialize()
        let slices = HuaweiPacket.serializeSliced(serviceId: 0x02, commandId: 0x01, body: body, sliceSize: 0xF4)
        XCTAssertEqual(slices.count, 1, "a short body stays one unsliced frame")
        XCTAssertEqual(slices[0], HuaweiPacket.serialize(serviceId: 0x02, commandId: 0x01, body: body))
    }
}
