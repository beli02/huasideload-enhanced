import XCTest
@testable import HuaSideloadParsing

// Phase 2 — iPhone → Watch service packet layouts (Find Phone 0x0B, Weather 0x0F, Alarms 0x08,
// Contacts 0x03, GPS 0x18, Calendar P2P). All layouts come from Gadgetbridge's Huawei packets.
final class HuaweiPhoneServicesTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

    // MARK: - Find Phone (0x0B)

    func testFindPhoneParseStartStop() {
        XCTAssertTrue(FindPhoneService.isStart(HuaweiTLV().with(0x01, [1])))
        // Everything else is a stop: the boolean 0, the stop code 2, or a missing field.
        XCTAssertFalse(FindPhoneService.isStart(HuaweiTLV().with(0x01, [0])))
        XCTAssertFalse(FindPhoneService.isStart(HuaweiTLV().with(0x01, [2])))
        XCTAssertFalse(FindPhoneService.isStart(HuaweiTLV()))
    }

    func testFindPhoneStopRequest() {
        let tlv = FindPhoneService.stopRequest()
        XCTAssertEqual(tlv.value(0x01), [2], "stop request carries TLV 0x01 = 2")
    }

    // MARK: - Weather (0x0F)

    func testWeatherSupportBitmap() {
        var tlv = HuaweiTLV().with(0x01, [0x3F]) // weather, wind, pm25, temperature, locationName, currentTemp
        let s = WeatherService.parseSupportReply(tlv)
        XCTAssertNotNil(s)
        XCTAssertTrue(s!.weatherSupported)
        XCTAssertTrue(s!.windSupported)
        XCTAssertTrue(s!.pm25Supported)
        XCTAssertTrue(s!.temperatureSupported)
        XCTAssertTrue(s!.locationNameSupported)
        XCTAssertTrue(s!.currentTemperatureSupported)
        XCTAssertFalse(s!.unitSupported)
        XCTAssertFalse(s!.airQualityIndexSupported)
        XCTAssertNil(WeatherService.parseSupportReply(HuaweiTLV()))
    }

    func testWeatherIconMap() {
        XCTAssertEqual(WeatherService.Icon(conditionCode: 800), .sunny)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 501), .rain)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 600), .lightSnow)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 511), .freezingRain)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 300), .lightRain)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 802), .cloudy)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 232), .thunderstorms)
        XCTAssertEqual(WeatherService.Icon(conditionCode: 999), .unknown)
        // byte values are stable across the protocol
        XCTAssertEqual(WeatherService.Icon.sunny.rawValue, 0x00)
        XCTAssertEqual(WeatherService.Icon.hazy.rawValue, 0x35)
        XCTAssertEqual(WeatherService.Icon.unknown.rawValue, 0x63)
    }

    func testWeatherStartUnitDevice() {
        XCTAssertEqual(hex(WeatherService.startRequest().value(0x01) ?? []), "03")
        XCTAssertEqual(hex(WeatherService.unitRequest(celsius: true).value(0x01) ?? []), "00")
        XCTAssertEqual(hex(WeatherService.unitRequest(celsius: false).value(0x01) ?? []), "01")
        let device = WeatherService.deviceReply().value(0x01) ?? []
        XCTAssertEqual(device, [0x00, 0x01, 0x86, 0xA0], "device reply carries RESULT_SUCCESS as a 32-bit int")
    }

    func testWeatherCurrentRequest() {
        var settings = WeatherService.Settings()
        settings.temperatureSupported = true
        settings.currentTemperatureSupported = true
        settings.weatherIconSupported = true
        settings.locationNameSupported = true
        settings.unitSupported = true
        settings.timeSupported = true
        settings.pm25Supported = true
        settings.airQualityIndexSupported = true
        settings.uvIndexSupported = true

        let tlv = WeatherService.currentRequest(settings: settings, WeatherService.CurrentConditions(
            temperature: 23, lowTemperature: 14, highTemperature: 28, icon: .rain,
            windDirection: 90, windSpeed: 12, locationName: "Istanbul", airQualityIndex: 42,
            pm25: 15, uvIndex: 3, observationTime: 1_700_000_000, unitsCelsius: true))

        XCTAssertEqual(hex(tlv.value(0x09) ?? []), "17", "current temp 23 °C")
        XCTAssertEqual(hex(tlv.value(0x0A) ?? []), "00", "celsius unit byte")
        XCTAssertEqual(hex(tlv.value(0x0B) ?? []), "002A", "AQI 42 as 16-bit")
        XCTAssertEqual(hex(tlv.value(0x04) ?? []), "000F", "pm25 15 as 16-bit")
        XCTAssertEqual(hex(tlv.value(0x0F) ?? []), "03", "UV index 3")
        XCTAssertEqual(tlv.value(0x08).map { String(decoding: $0, as: UTF8.self) }, "Istanbul")
        XCTAssertEqual(tlv.value(0x0C).map { hex($0) }, "6553F100", "observation time big-endian 32-bit")
        // high/low wrapped under 0x85 → 0x06/0x07
        if let inner = tlv.value(0x85).flatMap({ try? HuaweiTLV.parse($0) }) {
            XCTAssertEqual(hex(inner.value(0x06) ?? []), "0E")
            XCTAssertEqual(hex(inner.value(0x07) ?? []), "1C")
        } else {
            XCTFail("missing 0x85 temperature range")
        }
        // icon under 0x81 → 0x02
        if let outer = tlv.value(0x81).flatMap({ try? HuaweiTLV.parse($0) }) {
            XCTAssertEqual(outer.value(0x02), [0x08], "rain icon")
        } else {
            XCTFail("missing 0x81 icon wrapper")
        }
    }

    func testWeatherForecastRequest() {
        var settings = WeatherService.Settings()
        settings.temperatureSupported = true
        settings.weatherIconSupported = true
        settings.sunRiseSetSupported = true

        let tlv = WeatherService.forecastRequest(settings: settings,
            hours: [WeatherService.HourlyPoint(timestamp: 1700000000, icon: .sunny, temperature: 20)],
            days: [WeatherService.DayPoint(timestamp: 1700086400, icon: .cloudy, highTemperature: 25, lowTemperature: 16, sunrise: 1700060000, sunset: 1700100000)])

        if let timeOuter = tlv.value(0x81).flatMap({ try? HuaweiTLV.parse($0) }), let hour = timeOuter.value(0x82).flatMap({ try? HuaweiTLV.parse($0) }) {
            XCTAssertEqual(hour.value(0x03).map { hex($0) }, "6553F100")
            XCTAssertEqual(hour.value(0x04), [0x00], "sunny icon")
            XCTAssertEqual(hex(hour.value(0x05) ?? []), "14")
        } else {
            XCTFail("missing hourly 0x81/0x82")
        }
        if let dayOuter = tlv.value(0x90).flatMap({ try? HuaweiTLV.parse($0) }), let day = dayOuter.value(0x91).flatMap({ try? HuaweiTLV.parse($0) }) {
            XCTAssertEqual(day.value(0x12).map { hex($0) }, "65554280")
            XCTAssertEqual(day.value(0x13), [0x01], "cloudy icon")
            XCTAssertEqual(hex(day.value(0x14) ?? []), "19", "high 25")
            XCTAssertEqual(hex(day.value(0x15) ?? []), "10", "low 16")
            XCTAssertEqual(day.value(0x16).map { hex($0) }, "6554DB60", "sunrise")
            XCTAssertEqual(day.value(0x17).map { hex($0) }, "655577A0", "sunset")
        } else {
            XCTFail("missing daily 0x90/0x91")
        }
    }

    // MARK: - Alarms (0x08)

    func testAlarmWriteRequest() {
        var alarm = AlarmService.EventAlarm(index: 1, enabled: true, hour: 7, minute: 30, repeatBitmask: 0x7F, name: "Wake")
        let tlv = AlarmService.writeRequest(alarms: [alarm])
        let inner = try! HuaweiTLV.parse(tlv.value(0x81)!)
        let entry = try! HuaweiTLV.parse(inner.value(0x82)!)
        XCTAssertEqual(hex(entry.value(0x03) ?? []), "01", "index 1")
        XCTAssertEqual(hex(entry.value(0x04) ?? []), "01", "enabled")
        XCTAssertEqual(hex(entry.value(0x05) ?? []), "071E", "07:30 packed as hour<<8|minute")
        XCTAssertEqual(hex(entry.value(0x06) ?? []), "7F", "repeat every day")
        XCTAssertEqual(entry.value(0x07).map { String(decoding: $0, as: UTF8.self) }, "Wake")
        _ = alarm
    }

    func testAlarmWriteDisablesAllWhenEmpty() {
        let tlv = AlarmService.writeRequest(alarms: [])
        let inner = try! HuaweiTLV.parse(tlv.value(0x81)!)
        let entry = try! HuaweiTLV.parse(inner.value(0x82)!)
        XCTAssertEqual(hex(entry.value(0x03) ?? []), "01", "empty write sends a single index-1 entry so it disables all")
    }

    func testAlarmParseRoundTrip() {
        let alarms: [AlarmService.EventAlarm] = [
            AlarmService.EventAlarm(index: 1, enabled: true, hour: 6, minute: 15, repeatBitmask: 0x02, name: "Work"),
            AlarmService.EventAlarm(index: 3, enabled: false, hour: 22, minute: 0, repeatBitmask: 0, name: ""),
        ]
        let wire = HuaweiTLV().with(0x81, try! HuaweiTLV().with(0x82, AlarmService.eventAlarmTLV(alarms[0]).serialize()).with(0x82, AlarmService.eventAlarmTLV(alarms[1]).serialize()).serialize())
        let parsed = AlarmService.parseEventList(wire)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].index, 1)
        XCTAssertTrue(parsed[0].enabled)
        XCTAssertEqual(parsed[0].hour, 6)
        XCTAssertEqual(parsed[0].minute, 15)
        XCTAssertEqual(parsed[0].repeatBitmask, 0x02)
        XCTAssertEqual(parsed[0].name, "Work")
        XCTAssertEqual(parsed[1].index, 3)
        XCTAssertFalse(parsed[1].enabled)
        XCTAssertEqual(parsed[1].hour, 22)
        XCTAssertEqual(parsed[1].minute, 0)
        XCTAssertTrue(parsed[1].name.isEmpty)
    }

    // MARK: - Contacts (0x03)

    func testContactsSetRequest() {
        let tlv = ContactsService.setRequest(
            contacts: [ContactsService.Contact(name: "Alice", number: "+90 555 000 11 22"), ContactsService.Contact(name: "Bob", number: "12345")],
            maxCount: 3)
        let inner = try! HuaweiTLV.parse(tlv.value(0x81)!)
        var entries = inner.items.filter { $0.tag == 0x82 }.map { try! HuaweiTLV.parse($0.value) }
        XCTAssertEqual(entries.count, 3, "one TLV per slot, including empty ones")
        XCTAssertEqual(hex(entries[0].value(0x03) ?? []), "01", "slot index 1-based")
        XCTAssertEqual(entries[0].value(0x04).map { String(decoding: $0, as: UTF8.self) }, "Alice")
        let number = entries[0].value(0x85).flatMap { try? HuaweiTLV.parse($0) }?.value(0x86).flatMap { try? HuaweiTLV.parse($0) }
        XCTAssertEqual(number?.value(0x07).map { String(decoding: $0, as: UTF8.self) }, "Mobile")
        XCTAssertEqual(number?.value(0x08).map { String(decoding: $0, as: UTF8.self) }, "+90 555 000 11 22")
        // empty third slot: only the index
        XCTAssertEqual(entries[2].items.map(\.tag), [0x03])
        entries = []
    }

    func testContactsCount() {
        let tlv = ContactsService.countRequest()
        XCTAssertEqual(tlv.items.map(\.tag), [0x01, 0x02], "count request asks with the two empty tags Gadgetbridge uses")
        XCTAssertEqual(ContactsService.parseMaxCount(HuaweiTLV().with(0x01, [100])), 100)
        XCTAssertNil(ContactsService.parseMaxCount(HuaweiTLV()))
    }

    // MARK: - GPS (0x18)

    func testCurrentGpsRequest() {
        let tlv = GpsAndTimeService.currentGpsRequest(timestamp: 1_700_000_000, latitude: 41.0082, longitude: 28.9784)
        // Backdate of 60 s is applied, then big-endian 32-bit.
        XCTAssertEqual(tlv.value(0x01).map { hex($0) }, "6553F0C4")
        let lon = tlv.value(0x02)!.withUnsafeBytes { $0.load(as: UInt64.self) }.bigEndian
        XCTAssertEqual(Double(bitPattern: lon), 28.9784, accuracy: 0.0001)
        let lat = tlv.value(0x03)!.withUnsafeBytes { $0.load(as: UInt64.self) }.bigEndian
        XCTAssertEqual(Double(bitPattern: lat), 41.0082, accuracy: 0.0001)
    }

    // MARK: - Calendar P2P

    func testCalendarCommandFrame() {
        XCTAssertEqual(CalendarP2P.commandFrame(1, 1), [1, 0x01, 0x01, 1], "sync upload request frame")
        XCTAssertEqual(CalendarP2P.commandFrame(1, 4), [1, 0x01, 0x01, 0x04], "no-sync-required frame")
    }

    func testCalendarFileData() {
        // GB format: [int32 sync flag][per ≤10-event chunk: int32 length][JSON {major, minor, scheduleList}]
        let event = CalendarP2P.Event(eventID: "E1", begin: 1_700_000_000_000, end: 1_700_003_600_000, title: "Team sync", location: "Office", notes: "", allDay: false, rrule: "", calendarID: "c1", calendarName: "Work", calendarColor: 0xFF0000, accountName: "acc", accountType: "type", reminderMinutes: [15, 5])
        let data = CalendarP2P.calendarFileData(major: "abc", events: [CalendarP2P.eventJSON(event, operation: CalendarP2P.operationAdd)], fullSync: true)
        // First int32 is the sync flag: 0 = full sync. A nonzero value makes the watch treat the
        // file as an incremental sync against a base it does not hold — and drop every event.
        XCTAssertEqual(Array(data.prefix(4)), [0, 0, 0, 0], "sync flag 0 = full sync")
        let length = Int(Int32(bitPattern: UInt32(data[4]) << 24 | UInt32(data[5]) << 16 | UInt32(data[6]) << 8 | UInt32(data[7])))
        XCTAssertEqual(length, data.count - 8, "one chunk: length then JSON")
        let json = try! JSONSerialization.jsonObject(with: Data(data.dropFirst(8))) as! [String: Any]
        XCTAssertEqual(json["major"] as? String, "abc")
        XCTAssertEqual(json["minor"] as? Int, 1, "cumulative chunk minor")
        let list = json["scheduleList"] as! [[String: Any]]
        XCTAssertEqual(list.count, 1)
        let ev = list[0]
        XCTAssertEqual(ev["event_id"] as? String, CalendarP2P.numericID("E1"), "event_id is numeric for the watch's parser")
        XCTAssertEqual(ev["event_uuid"] as? String, "\(CalendarP2P.numericID("E1"))_1700000000000")
        XCTAssertEqual(ev["title"] as? String, "Team sync")
        // Timestamps are epoch MILLISECONDS (Gadgetbridge Instances.BEGIN/END): seconds land every
        // event in January 1970 and the watch shows an empty schedule.
        XCTAssertEqual(ev["dtstart"] as? Int, 1_700_000_000_000)
        XCTAssertEqual(ev["dtend"] as? Int, 1_700_003_600_000)
        XCTAssertEqual(ev["has_alarm"] as? Int, 1)
        XCTAssertEqual(ev["minutes"] as? String, "15,5")
        XCTAssertEqual(ev["operation"] as? Int, CalendarP2P.operationAdd)
        XCTAssertEqual(ev["all_day"] as? Int, 0)
        XCTAssertEqual(ev["calendar_id"] as? String, CalendarP2P.numericID("c1"), "calendar_id is numeric too")
    }

    func testCalendarNumericID() {
        // Stable, positive, 31-bit, and already-numeric ids pass through untouched.
        let a = CalendarP2P.numericID("5E5C1B4A-1234-4F00-9ABC-0123456789AB")
        XCTAssertEqual(a, CalendarP2P.numericID("5E5C1B4A-1234-4F00-9ABC-0123456789AB"), "stable across syncs")
        XCTAssertNotEqual(a, CalendarP2P.numericID("other-id"))
        XCTAssertTrue(a.allSatisfy(\.isNumber))
        XCTAssertLessThanOrEqual(Int(a) ?? .max, Int(Int32.max), "positive 31-bit")
        XCTAssertEqual(CalendarP2P.numericID(""), "0")
        XCTAssertEqual(CalendarP2P.numericID("42"), "42")
        // A UUID-shaped id and its hash must never surface as a non-numeric string.
        for id in ["x", "é-ü", "A_B-C.D", String(repeating: "z", count: 80)] {
            XCTAssertTrue(CalendarP2P.numericID(id).allSatisfy(\.isNumber))
        }
    }

    func testCalendarFileChunking() throws {
        // 11 events → chunks of 10 + 1; the cumulative minor is 10, then 12 (chunk i adds count * (i + 1)).
        let events = (0..<11).map { i -> [String: Any] in ["event_id": "E\(i)"] }
        let data = CalendarP2P.calendarFileData(major: "m", events: events, fullSync: true)
        XCTAssertEqual(Array(data.prefix(4)), [0, 0, 0, 0])
        var offset = 4
        var minors: [Int] = []
        var counts: [Int] = []
        while offset < data.count {
            let length = Int(Int32(bitPattern: UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])))
            let json = try JSONSerialization.jsonObject(with: Data(data[(offset + 4)..<(offset + 4 + length)])) as! [String: Any]
            minors.append(json["minor"] as? Int ?? -1)
            counts.append((json["scheduleList"] as! [[String: Any]]).count)
            offset += 4 + length
        }
        XCTAssertEqual(counts, [10, 1], "chunks of at most 10 events")
        XCTAssertEqual(minors, [10, 12], "cumulative per-chunk minor")
        XCTAssertEqual(offset, data.count, "no trailing bytes")
    }

    func testCalendarEmptyFileAndFlag() throws {
        // The empty-calendar variant: one chunk with an empty list and minor 0.
        let empty = CalendarP2P.emptyCalendarFileData(major: "m")
        let length = Int(Int32(bitPattern: UInt32(empty[4]) << 24 | UInt32(empty[5]) << 16 | UInt32(empty[6]) << 8 | UInt32(empty[7])))
        XCTAssertEqual(length, empty.count - 8)
        let json = try JSONSerialization.jsonObject(with: Data(empty.dropFirst(8))) as! [String: Any]
        XCTAssertEqual((json["scheduleList"] as! [[String: Any]]).count, 0)
        XCTAssertEqual(json["minor"] as? Int, 0)
        XCTAssertEqual(json["major"] as? String, "m")
        // The incremental flag encodes as 1.
        XCTAssertEqual(Array(CalendarP2P.calendarFileData(major: "m", events: [], fullSync: false).prefix(4)), [0, 0, 0, 1])
    }

    func testCalendarParseCommandDays() {
        // The watch may send its own days horizon in tag 0x05 (four-byte big-endian).
        let inner = HuaweiTLV()
            .with(0x01, [3])
            .with(0x02, Array("v2".utf8))
            .with(0x03, .bigEndian(UInt16(42)))
            .with(0x04, .bigEndian(UInt16(10)))
            .with(0x05, .bigEndian(UInt32(30)))
        let data = [UInt8(1)] + inner.serialize()
        let parsed = CalendarP2P.parseCommand(data)
        XCTAssertEqual(parsed.command, 1)
        XCTAssertEqual(parsed.sync?.scheduleCount, 10)
        XCTAssertEqual(parsed.sync?.days, 30)
    }

    func testCalendarCalendarIDDefaultsToZero() {
        let event = CalendarP2P.Event(eventID: "E2", begin: 1_700_000_000, end: 1_700_003_600, title: "t", location: "", notes: "", allDay: false, rrule: "", calendarID: "", calendarName: "", calendarColor: 0, accountName: "", accountType: "", reminderMinutes: [])
        let json = CalendarP2P.eventJSON(event, operation: CalendarP2P.operationAdd)
        XCTAssertEqual(json["calendar_id"] as? String, "0", "Gadgetbridge defaults an empty calendar_id to \"0\"")
    }

    func testCalendarTruncate() {
        XCTAssertEqual(CalendarP2P.truncate("short", toBytes: 500), "short")
        let long = String(repeating: "é", count: 600) // multi-byte UTF-8
        let out = CalendarP2P.truncate(long, toBytes: 64)
        XCTAssertLessThanOrEqual(Array(out.utf8).count, 64)
        XCTAssertTrue(out.hasSuffix("..."))
    }

    func testCalendarParseCommand() {
        // The watch sends: command 1, TLV 0x01=operateMode(3), 0x02=major, 0x03=minor (2 bytes), 0x04=count (2 bytes)
        var inner = HuaweiTLV()
            .with(0x01, [3])
            .with(0x02, Array("v2".utf8))
            .with(0x03, .bigEndian(UInt16(42)))
            .with(0x04, .bigEndian(UInt16(10)))
        let data = [UInt8(1)] + inner.serialize()
        let parsed = CalendarP2P.parseCommand(data)
        XCTAssertEqual(parsed.command, 1)
        XCTAssertEqual(parsed.sync?.operateMode, 3)
        XCTAssertEqual(parsed.sync?.majorVersion, "v2")
        XCTAssertEqual(parsed.sync?.minorVersion, 42)
        XCTAssertEqual(parsed.sync?.scheduleCount, 10)
        inner = HuaweiTLV()
    }

    func testCalendarDeletedEvent() {
        let ev = CalendarP2P.deletedEventJSON(eventID: "E9", begin: 1_700_000_000)
        XCTAssertEqual(ev["operation"] as? Int, CalendarP2P.operationDelete)
        XCTAssertEqual(ev["event_uuid"] as? String, "\(CalendarP2P.numericID("E9"))_1700000000")
        XCTAssertEqual(ev["event_id"] as? String, CalendarP2P.numericID("E9"))
        XCTAssertEqual(ev["title"] as? String, "")
    }
}
