import Foundation

// Wire-format helpers shared by the phone router, EchoService and unit tests.
// The limit is the UTF-8 byte count of the exact JSON that goes over P2P, never a character count.
enum ProtocolCodec {
    static let version = 1
    static let maxMessageBytes = 1000
    static let hardMaxDeadlineMillis: Int64 = 7000
    static let transportReserveMillis: Int64 = 1000

    static func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func utf8ByteCount(_ data: Data) -> Int {
        data.count
    }

    static func isServiceID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 8 && value.allSatisfy { isLowerAlnum($0) }
    }

    static func isSessionID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 12 && value.allSatisfy { isLowerAlnum($0) }
    }

    static func isCommandID(_ value: String) -> Bool {
        (6...16).contains(value.count) && value.allSatisfy { isLowerAlnum($0) }
    }

    static func isOperation(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 12 && value.allSatisfy { isLowerAlnum($0) }
    }

    private static func isLowerAlnum(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        return (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
    }

    // Response bytes, with a final exact UTF-8 check. An oversized service result becomes a
    // small `too_big` error instead of ever being handed to the bridge.
    static func responseData(svc: String, sid: String, id: Int, payload: ServicePayload) -> Data? {
        let object: [String: Any]
        switch payload {
        case .ok(let data):
            object = ["v": version, "svc": svc, "t": "res", "sid": sid, "id": id, "ok": 1, "d": data]
        case .failure(let code, _):
            object = ["v": version, "svc": svc, "t": "res", "sid": sid, "id": id, "ok": 0, "e": code.rawValue]
        }
        if let data = encode(object) {
            if utf8ByteCount(data) <= maxMessageBytes { return data }
            return errorData(svc: svc, sid: sid, id: id, code: .tooBig)
        }
        return errorData(svc: svc, sid: sid, id: id, code: .bad)
    }

    static func errorData(svc: String, sid: String, id: Int, code: ServiceErrorCode) -> Data? {
        encode(["v": version, "svc": svc, "t": "res", "sid": sid, "id": id, "ok": 0, "e": code.rawValue])
    }

    // Truncate by Unicode scalar and UTF-8 byte budget; never splits a surrogate pair or
    // produces invalid UTF-8.
    static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        if text.utf8.count <= maxBytes { return text }
        var scalars = String.UnicodeScalarView()
        var used = 0
        for scalar in text.unicodeScalars {
            let piece = String(scalar)
            let width = piece.utf8.count
            if used + width > maxBytes { break }
            scalars.append(scalar)
            used += width
        }
        return String(scalars)
    }
}
