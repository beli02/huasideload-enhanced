import Foundation

// Phone-driven Huawei protocol services: Find Phone (0x0B), Weather (0x0F), Alarms (0x08),
// Contacts (0x03), GPS/time (0x18) and the Calendar P2P module + file upload.
// Pure Foundation on purpose: this file compiles under "swift test" (see Package.swift).
// Field layouts are ported 1:1 from Gadgetbridge (devices/huawei/packets + service/devices/huawei).

// MARK: - Find Phone (0x0B)

enum FindPhoneService {
    static let serviceId: UInt8 = 0x0B

    // Watch -> phone: the user tapped Find-device on the watch. TLV 0x01 = 1 start, anything
    // else (0 = stop, 2 = the stop code, missing = nothing ringing) means stop.
    static let watchResponseCommand: UInt8 = 0x01
    // Phone -> watch: stop request, told to the watch when the phone stops ringing so it leaves
    // its Find-device screen (Gadgetbridge StopFindPhoneRequest; TLV 0x01 = 2).
    static let stopCommand: UInt8 = 0x02

    static func isStart(_ tlv: HuaweiTLV) -> Bool { tlv.int(0x01) == 1 }

    static func stopRequest() -> HuaweiTLV {
        HuaweiTLV().with(0x01, [2])
    }
}

// MARK: - Weather (0x0F)

enum WeatherService {
    static let serviceId: UInt8 = 0x0F
    static let currentCommand: UInt8 = 0x01    // phone -> watch: current conditions
    static let supportCommand: UInt8 = 0x02    // phone asks, watch answers the supported bitmap
    static let deviceCommand: UInt8 = 0x04     // watch -> phone weather check; phone -> watch device reply
    static let unitCommand: UInt8 = 0x05       // phone -> watch: temperature unit
    static let extendedSupportCommand: UInt8 = 0x06
    static let errorCommand: UInt8 = 0x07
    static let forecastCommand: UInt8 = 0x08   // phone -> watch: time + day forecast
    static let startCommand: UInt8 = 0x09      // phone -> watch: start weather session
    static let sunMoonSupportCommand: UInt8 = 0x0A

    // A "weather check" (0x04) carrying this result code means the watch asks the phone to send weather.
    static let askSendCode = 0x000186AA
    static let resultSuccess = 0x0186A0

    struct Settings: Equatable {
        var weatherSupported = false
        var windSupported = false
        var pm25Supported = false
        var temperatureSupported = false
        var locationNameSupported = false
        var currentTemperatureSupported = false
        var unitSupported = false
        var airQualityIndexSupported = false
        var timeSupported = false
        var sourceSupported = false
        var weatherIconSupported = false
        var sunRiseSetSupported = false
        var moonPhaseSupported = false
        var uvIndexSupported = false
        // Set from the expand-capability bits (47 / 192), not from the weather support replies.
        var extendedHourlyForecast = false

        static func parseSupport(_ tlv: HuaweiTLV) -> Settings {
            var s = Settings()
            let b = UInt8(truncatingIfNeeded: tlv.int(0x01) ?? 0)
            s.weatherSupported = b & 0x01 != 0
            s.windSupported = b & 0x02 != 0
            s.pm25Supported = b & 0x04 != 0
            s.temperatureSupported = b & 0x08 != 0
            s.locationNameSupported = b & 0x10 != 0
            s.currentTemperatureSupported = b & 0x20 != 0
            s.unitSupported = b & 0x40 != 0
            s.airQualityIndexSupported = b & 0x80 != 0
            return s
        }

        mutating func mergeExtended(_ tlv: HuaweiTLV) {
            let b = tlv.int(0x01) ?? 0
            timeSupported = b & 0x01 != 0
            sourceSupported = b & 0x02 != 0
            weatherIconSupported = b & 0x04 != 0
        }

        mutating func mergeSunMoon(_ tlv: HuaweiTLV) {
            let b = tlv.int(0x01) ?? 0
            sunRiseSetSupported = b & 0x01 != 0
            moonPhaseSupported = b & 0x02 != 0
        }
    }

    // Weather icon codes the watch understands (WeatherIcon in Gadgetbridge).
    enum Icon: UInt8 {
        case sunny = 0x00, cloudy = 0x01, overcast = 0x02, showers = 0x03, thunderstorms = 0x04,
             thunderAndHail = 0x05, sleet = 0x06, lightRain = 0x07, rain = 0x08, heavyRain = 0x09,
             rainStorm = 0x0A, heavyRainStorms = 0x0B, severeRainStorms = 0x0C, snowFlurries = 0x0D,
             lightSnow = 0x0E, snow = 0x0F, heavySnow = 0x10, snowstorms = 0x11, fog = 0x12,
             freezingRain = 0x13, dustStorm = 0x14, lightToModerateRain = 0x15, moderateToHeavyRain = 0x16,
             heavyToSevereRain = 0x17, heavyToTorrentialRain = 0x18, severeToTorrentialRain = 0x19,
             lightToModerateSnow = 0x1A, moderateToHeavySnow = 0x1B, heavySnowToBlizzard = 0x1C,
             dust = 0x1D, sand = 0x1E, sandstorms = 0x1F, freezing = 0x20, hot = 0x21, cold = 0x22,
             windy = 0x23, hazy = 0x35, unknown = 0x63

        // Maps an OpenWeatherMap-style condition code to the watch icon (Gadgetbridge's map).
        init(conditionCode: Int) {
            switch conditionCode {
            case 500: self = .lightRain
            case 501: self = .rain
            case 502: self = .heavyRain
            case 503: self = .rainStorm
            case 504: self = .severeRainStorms
            case 511: self = .freezingRain
            case 600: self = .lightSnow
            case 601: self = .snow
            case 602: self = .heavySnow
            case 611: self = .sleet
            case 701, 741: self = .fog
            case 721: self = .hazy
            case 751: self = .sand
            case 761: self = .dust
            case 800: self = .sunny
            case 801, 802: self = .cloudy
            case 803, 804: self = .overcast
            default:
                if (200..<300).contains(conditionCode) { self = .thunderstorms }
                else if (300..<400).contains(conditionCode) { self = .lightRain }
                else if (500..<600).contains(conditionCode) { self = .rain }
                else if (600..<700).contains(conditionCode) { self = .snow }
                else { self = .unknown }
            }
        }
    }

    // Bidirectional helpers
    static func startRequest() -> HuaweiTLV { HuaweiTLV().with(0x01, [0x03]) }
    static func unitRequest(celsius: Bool) -> HuaweiTLV { HuaweiTLV().with(0x01, [celsius ? 0 : 1]) }
    static func supportRequest() -> HuaweiTLV { HuaweiTLV().with(0x01) }
    static func extendedSupportRequest() -> HuaweiTLV { HuaweiTLV().with(0x01) }
    static func sunMoonSupportRequest() -> HuaweiTLV { HuaweiTLV().with(0x01) }
    static func deviceReply() -> HuaweiTLV { HuaweiTLV().with(0x01, .bigEndian(UInt32(resultSuccess))) }

    // Expand-capability bits (Gadgetbridge HuaweiState): 0x2F (47) = UV index in the current frame,
    // 0xC0 (192) = extended hourly forecast, which unlocks humidity / wind value / feels-like in the
    // current frame. Both are set on the Watch Fit 4 (field capability dump).
    static let uvIndexCapabilityBit = 47
    static let extendedForecastCapabilityBit = 192

    static func capability(_ bits: [UInt8]?, bit which: Int) -> Bool {
        guard let bits, which >= 0, which / 8 < bits.count else { return false }
        return bits[which / 8] & (1 << (which % 8)) != 0
    }

    // Temperatures and feels-like ride as SIGNED bytes: sub-zero values must wrap (two's complement),
    // never clamp to 0.
    static func signedByte(_ value: Int) -> [UInt8] { [UInt8(bitPattern: Int8(clamping: value))] }

    // Gadgetbridge: the wind octant is (degrees/45 + 0.5) % 8 with 0 mapped to 8 (N), and the low
    // byte of the same word is the Beaufort scale value, not km/h.
    static func windOctant(degrees: Int) -> UInt8 {
        guard degrees >= 0, degrees <= 360 else { return 0 }
        // Truncating cast like Gadgetbridge's (int)(degrees/45.0 + 0.5), not rounding.
        let value = Int(Double(degrees) / 45.0 + 0.5) % 8
        return UInt8(value == 0 ? 8 : value)
    }

    static func beaufort(kmh: Int) -> UInt8 {
        switch kmh {
        case ..<1: return 0
        case 1...5: return 1
        case 6...11: return 2
        case 12...19: return 3
        case 20...28: return 4
        case 29...38: return 5
        case 39...49: return 6
        case 50...61: return 7
        case 62...74: return 8
        case 75...88: return 9
        case 89...102: return 10
        case 103...117: return 11
        default: return 12
        }
    }

    // Current conditions (CurrentWeatherRequest).
    struct CurrentConditions {
        var temperature: Int            // whole degrees, ambient units
        var lowTemperature: Int
        var highTemperature: Int
        var icon: Icon
        var windDirection: Int?         // degrees, 0..360 (optional)
        var windSpeed: Int?             // km/h (converted to Beaufort for the icon row)
        var locationName: String
        var airQualityIndex: Int?
        var pm25: Int?
        var uvIndex: Int?
        var observationTime: Int        // unix seconds
        var unitsCelsius: Bool
        var humidity: Int?              // percent (extended capability)
        var feelsLike: Int?             // whole degrees (extended capability)
    }

    static func currentRequest(settings: Settings, _ c: CurrentConditions) -> HuaweiTLV {
        var tlv = HuaweiTLV()
        var tlv81 = HuaweiTLV()
        if settings.weatherIconSupported { tlv81 = tlv81.with(0x02, [c.icon.rawValue]) }
        if settings.windSupported {
            let speed = beaufort(kmh: c.windSpeed ?? 0)
            let octant = c.windDirection.map(windOctant(degrees:)) ?? 0
            tlv81 = tlv81.with(0x03, .bigEndian(UInt16(octant) << 8 | UInt16(speed)))
        }
        if settings.weatherIconSupported || settings.windSupported { tlv = tlv.with(0x81, tlv81.serialize()) }
        if settings.temperatureSupported {
            tlv = tlv.with(0x85, HuaweiTLV()
                .with(0x06, Self.signedByte(c.lowTemperature))
                .with(0x07, Self.signedByte(c.highTemperature)).serialize())
        }
        if let pm = c.pm25, settings.pm25Supported { tlv = tlv.with(0x04, .bigEndian(UInt16(clamping: pm))) }
        if settings.locationNameSupported { tlv = tlv.with(0x08, Array(c.locationName.utf8)) }
        if settings.currentTemperatureSupported { tlv = tlv.with(0x09, Self.signedByte(c.temperature)) }
        if settings.unitSupported { tlv = tlv.with(0x0A, [c.unitsCelsius ? 0 : 1]) }
        if let aqi = c.airQualityIndex, settings.airQualityIndexSupported { tlv = tlv.with(0x0B, .bigEndian(UInt16(clamping: aqi))) }
        if settings.timeSupported { tlv = tlv.with(0x0C, .bigEndian(UInt32(truncatingIfNeeded: c.observationTime))) }
        if settings.sourceSupported { tlv = tlv.with(0x0E, Array("Open-Meteo".utf8)) }
        if let uv = c.uvIndex, settings.uvIndexSupported { tlv = tlv.with(0x0F, [UInt8(clamping: uv)]) }
        // Extended-hourly capability (Gadgetbridge CurrentWeatherRequest): humidity, wind speed
        // value (km/h, 4-byte) and feels-like temperature.
        if settings.extendedHourlyForecast {
            if let humidity = c.humidity { tlv = tlv.with(0x10, [UInt8(clamping: humidity)]) }
            if let speed = c.windSpeed { tlv = tlv.with(0x11, .bigEndian(UInt32(clamping: speed))) }
            if let feelsLike = c.feelsLike { tlv = tlv.with(0x12, Self.signedByte(feelsLike)) }
        }
        return tlv
    }

    // Hourly ("time") and daily ("day") forecast (WeatherForecastData).
    struct HourlyPoint {
        var timestamp: Int
        var icon: Icon
        var temperature: Int
    }
    struct DayPoint {
        var timestamp: Int
        var icon: Icon
        var highTemperature: Int
        var lowTemperature: Int
        var sunrise: Int?   // unix seconds
        var sunset: Int?
    }

    static func forecastRequest(settings: Settings, hours: [HourlyPoint], days: [DayPoint]) -> HuaweiTLV {
        var tlv = HuaweiTLV()
        if !hours.isEmpty {
            var timeData = HuaweiTLV()
            for h in hours {
                var t = HuaweiTLV().with(0x03, .bigEndian(UInt32(h.timestamp)))
                if settings.weatherIconSupported { t = t.with(0x04, [h.icon.rawValue]) }
                if settings.temperatureSupported || settings.currentTemperatureSupported {
                    t = t.with(0x05, [UInt8(clamping: h.temperature)])
                }
                timeData = timeData.with(0x82, t.serialize())
            }
            tlv = tlv.with(0x81, timeData.serialize())
        }
        if !days.isEmpty {
            var dayData = HuaweiTLV()
            for d in days {
                var t = HuaweiTLV().with(0x12, .bigEndian(UInt32(d.timestamp)))
                if settings.weatherIconSupported { t = t.with(0x13, [d.icon.rawValue]) }
                if settings.temperatureSupported {
                    t = t.with(0x14, [UInt8(clamping: d.highTemperature)])
                        .with(0x15, [UInt8(clamping: d.lowTemperature)])
                }
                if settings.sunRiseSetSupported {
                    if let r = d.sunrise, r != 0 { t = t.with(0x16, .bigEndian(UInt32(r))) }
                    if let s = d.sunset, s != 0 { t = t.with(0x17, .bigEndian(UInt32(s))) }
                }
                dayData = dayData.with(0x91, t.serialize())
            }
            tlv = tlv.with(0x90, dayData.serialize())
        }
        return tlv
    }

    static func parseSupportReply(_ tlv: HuaweiTLV) -> Settings? {
        guard tlv.value(0x01) != nil else { return nil }
        return Settings.parseSupport(tlv)
    }
}

// MARK: - Alarms (0x08)

enum AlarmService {
    static let serviceId: UInt8 = 0x08
    static let eventCommand: UInt8 = 0x01     // phone -> watch: set all event alarms
    static let smartCommand: UInt8 = 0x02     // phone -> watch: set the smart alarm
    static let eventListCommand: UInt8 = 0x03 // request/response: the event alarm list
    static let smartListCommand: UInt8 = 0x04 // request/response: the smart alarm list
    static let maxEventAlarms = 5             // the watch holds at most 5 event alarms

    struct EventAlarm: Codable, Equatable, Identifiable {
        var index: Int = 1       // 1...5; 1 is the first slot on the watch
        var enabled = false
        var hour = 7
        var minute = 0
        // Repeat weekdays as a bit mask (0x01 Monday ... 0x40 Sunday); 0 = once
        var repeatBitmask: UInt8 = 0
        var name = ""

        var id: Int { index }
        var timeText: String { String(format: "%02d:%02d", hour, minute) }

        static func empty(at index: Int) -> EventAlarm { EventAlarm(index: index) }
    }

    static func eventAlarmTLV(_ alarm: EventAlarm) -> HuaweiTLV {
        var t = HuaweiTLV()
            .with(0x03, [UInt8(clamping: alarm.index)])
            .with(0x04, [alarm.enabled ? 1 : 0])
            .with(0x05, .bigEndian(UInt16(truncatingIfNeeded: alarm.hour << 8 | (alarm.minute & 0xFF))))
            .with(0x06, [alarm.repeatBitmask])
        if !alarm.name.isEmpty { t = t.with(0x07, Array(alarm.name.utf8)) }
        return t
    }

    // Empty array disables all alarms on the watch.
    static func writeRequest(alarms: [EventAlarm]) -> HuaweiTLV {
        var inner = HuaweiTLV()
        if alarms.isEmpty {
            inner = inner.with(0x82, HuaweiTLV().with(0x03, [0x01]).serialize())
        } else {
            for alarm in alarms { inner = inner.with(0x82, eventAlarmTLV(alarm).serialize()) }
        }
        return HuaweiTLV().with(0x81, inner.serialize())
    }

    // Answer the watch when it asks for the list (0x08/0x03 response): 0x81 → one 0x82 per alarm.
    // Unlike writeRequest this carries no "disable all" phantom entry when the list is empty.
    static func listResponseTLV(alarms: [EventAlarm]) -> HuaweiTLV {
        var inner = HuaweiTLV()
        for alarm in alarms { inner = inner.with(0x82, eventAlarmTLV(alarm).serialize()) }
        return HuaweiTLV().with(0x81, inner.serialize())
    }

    static func parseEventList(_ tlv: HuaweiTLV) -> [EventAlarm] {        guard let raw = tlv.value(0x81), let inner = try? HuaweiTLV.parse(raw) else { return [] }
        var alarms: [EventAlarm] = []
        for case let item in inner.items where item.tag == 0x82 {
            guard let sub = try? HuaweiTLV.parse(item.value),
                  let index = sub.value(0x03)?.last.map(Int.init) else { continue }
            var alarm = EventAlarm(index: index)
            if let e = sub.value(0x04)?.last { alarm.enabled = e != 0 }
            if let t = sub.value(0x05), t.count >= 2 {
                alarm.hour = Int(t[0])
                alarm.minute = Int(t[1] & 0xFF)
            }
            if let r = sub.value(0x06)?.last { alarm.repeatBitmask = r }
            if let n = sub.value(0x07) { alarm.name = String(decoding: n, as: UTF8.self) }
            alarms.append(alarm)
        }
        return alarms.sorted { $0.index < $1.index }
    }
}

// MARK: - Contacts (0x03)

enum ContactsService {
    static let serviceId: UInt8 = 0x03
    static let setCommand: UInt8 = 0x01   // phone -> watch: write up to maxCount contacts
    static let countCommand: UInt8 = 0x02 // phone -> watch: how many contacts the watch holds

    static func countRequest() -> HuaweiTLV { HuaweiTLV().with(0x01).with(0x02) }

    static func parseMaxCount(_ tlv: HuaweiTLV) -> Int? {
        tlv.value(0x01)?.last.map(Int.init)
    }

    struct Contact {
        var name: String
        var number: String
    }

    static func setRequest(contacts: [Contact], maxCount: Int) -> HuaweiTLV {
        var inner = HuaweiTLV()
        for i in 0..<maxCount {
            var contact = HuaweiTLV().with(0x03, [UInt8(clamping: i + 1)])
            if i < contacts.count {
                contact = contact
                    .with(0x04, Array(contacts[i].name.utf8))
                    .with(0x85, HuaweiTLV()
                        .with(0x86, HuaweiTLV()
                            .with(0x07, Array("Mobile".utf8))
                            .with(0x08, Array(contacts[i].number.utf8))
                        .serialize())
                    .serialize())
            }
            inner = inner.with(0x82, contact.serialize())
        }
        return HuaweiTLV().with(0x81, inner.serialize())
    }
}

// MARK: - GPS and time (0x18)

enum GpsAndTimeService {
    static let serviceId: UInt8 = 0x18
    static let currentGpsCommand: UInt8 = 0x07 // phone -> watch: current GPS position + time

    // Big-endian IEEE-754 double, matching Gadgetbridge's TLV double encoding.
    static func doubleTLV(_ value: Double) -> [UInt8] {
        var bits = value.bitPattern.bigEndian
        return withUnsafeBytes(of: &bits) { Array($0) }
    }

    static func currentGpsRequest(timestamp: Int, latitude: Double, longitude: Double) -> HuaweiTLV {
        // Backdate a little like Gadgetbridge: seems to work better with the watch.
        let ts = max(0, timestamp - 60)
        return HuaweiTLV()
            .with(0x01, .bigEndian(UInt32(truncatingIfNeeded: ts)))
            .with(0x02, GpsAndTimeService.doubleTLV(longitude))
            .with(0x03, GpsAndTimeService.doubleTLV(latitude))
    }
}

// MARK: - Calendar P2P module + file upload

enum CalendarP2P {
    // The phone-side module, watch package and fingerprints the calendar app expects
    // (Gadgetbridge HuaweiP2PCalendarService).
    static let module = "hw.unitedevice.calendarapp"
    static let package = "in.huawei.calendar"
    static let watchFingerprint = "SystemApp"
    static let fileType: UInt8 = 7

    static let operationAdd = 1
    static let operationDelete = 2
    static let operationUpdate = 3

    // Command frames the phone sends to the calendar app after a ping (sendCalendarCmd).
    static func commandFrame(_ command: UInt8, _ subcommand: UInt8) -> [UInt8] {
        [command, 0x01, 0x01, subcommand]
    }

    static func fileName() -> String {
        "calendar_data_\(Int(Date().timeIntervalSince1970 * 1000)).json"
    }

    // A calendar event the feature turns into JSON; mirrors the fields the watch's calendar app reads.
    // begin/end are epoch MILLISECONDS like Gadgetbridge (Instances.BEGIN/END): seconds put every
    // event in January 1970 and the watch shows an empty schedule.
    struct Event {
        var eventID: String
        var begin: Int          // unix MILLISECONDS
        var end: Int
        var title: String
        var location: String
        var notes: String
        var allDay = false
        var rrule = ""
        var calendarID = ""
        var calendarName = ""
        var calendarColor: Int = 0
        var accountName = ""
        var accountType = ""
        var reminderMinutes: [Int] = []  // minutes before begin; [] = no alarm

        var uuid: String { CalendarP2P.eventUUID(eventID: eventID, begin: begin) }
        var hasAlarm: Int { reminderMinutes.isEmpty ? 0 : 1 }
        var minutesText: String { reminderMinutes.map(String.init).joined(separator: ",") }
    }

    // Gadgetbridge truncates string fields so a wrong field never breaks the watch UI.
    static func truncate(_ s: String, toBytes limit: Int) -> String {
        let bytes = Array(s.utf8)
        guard bytes.count > limit else { return s }
        let keep = max(0, limit - 3)
        var prefix = String(decoding: bytes.prefix(keep), as: UTF8.self)
        while !prefix.isEmpty, Array(prefix.utf8).count > keep { prefix = String(prefix.dropLast()) }
        return prefix + "..."
    }

    /// The watch's calendar app parses `event_id`, `event_uuid` and `calendar_id` as NUMBERS
    /// (Gadgetbridge sends CalendarContract row ids). A non-numeric id makes its JSON parse fail
    /// and the entire scheduleList renders empty — the "says nothing on schedule" field report.
    /// Any identifier becomes a stable positive 31-bit FNV-1a hash, so the same event keeps the
    /// same id across syncs and can be updated/deleted later. Already-numeric ids pass through.
    static func numericID(_ raw: String) -> String {
        guard !raw.isEmpty else { return "0" }
        if raw.allSatisfy(\.isNumber) { return raw }
        var hash: UInt32 = 2_166_136_261
        for byte in raw.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(hash & 0x7FFF_FFFF)
    }

    static func eventUUID(eventID: String, begin: Int) -> String {
        "\(numericID(eventID))_\(begin)"
    }

    static func eventJSON(_ event: Event, operation: Int) -> [String: Any] {
        [
            "account_name": truncate(event.accountName, toBytes: 64),
            "account_type": truncate(event.accountType, toBytes: 64),
            "all_day": event.allDay ? 1 : 0,
            "calendar_color": event.calendarColor,
            "calendar_displayName": truncate(event.calendarName, toBytes: 64),
            "calendar_id": numericID(event.calendarID),
            "description": truncate(event.notes, toBytes: 512),
            "dtend": event.end,
            "dtstart": event.begin,
            "event_id": numericID(event.eventID),
            "event_location": truncate(event.location, toBytes: 256),
            "event_uuid": eventUUID(eventID: event.eventID, begin: event.begin),
            "has_alarm": event.hasAlarm,
            "minutes": event.minutesText,
            "operation": operation,
            "rrule": event.rrule,
            "state": -1,
            "title": truncate(event.title, toBytes: 500),
        ]
    }

    static func deletedEventJSON(eventID: String, begin: Int) -> [String: Any] {
        [
            "account_name": "", "account_type": "", "all_day": 0, "calendar_color": 0,
            "calendar_displayName": "", "calendar_id": "0", "description": "", "dtend": 0,
            "dtstart": 0, "event_id": numericID(eventID), "event_location": "",
            "event_uuid": eventUUID(eventID: eventID, begin: begin), "has_alarm": 0, "minutes": "",
            "operation": operationDelete, "rrule": "", "state": 0, "title": "",
        ]
    }

    static func bigEndianInt32(_ value: Int) -> [UInt8] { .bigEndian(UInt32(truncatingIfNeeded: value)) }

    // The uploaded file bytes, exactly Gadgetbridge's getCalendarFileContent:
    //   [int32 sync flag] (0 = full sync, 1 = incremental)
    //   then chunks of at most 10 events, each [int32 length][JSON {"major","minor","scheduleList"}]
    // The first int32 is the sync flag, NOT the minor version. Sending a nonzero flag (an
    // incremental sync) against a schedule the watch does not hold makes it silently drop every
    // event — this exact bug is why the calendar never showed anything despite the upload
    // succeeding. The per-chunk minor is cumulative: chunk i adds chunk.count * (i + 1).
    static func calendarFileData(major: String, events: [[String: Any]], fullSync: Bool) -> [UInt8] {
        var out: [UInt8] = bigEndianInt32(fullSync ? 0 : 1)
        var cumulativeMinor = 0
        var index = 0
        while index < events.count {
            let end = min(index + chunkSize, events.count)
            let chunk = Array(events[index..<end])
            cumulativeMinor += chunk.count * (index / chunkSize + 1)
            out += chunkBytes(major: major, minor: cumulativeMinor, events: chunk)
            index = end
        }
        return out
    }

    // The empty-calendar variant (getEmptyCalendarFileContent): one chunk holding an empty list.
    static func emptyCalendarFileData(major: String) -> [UInt8] {
        bigEndianInt32(0) + chunkBytes(major: major, minor: 0, events: [])
    }

    static func chunkBytes(major: String, minor: Int, events: [[String: Any]]) -> [UInt8] {
        let body: [String: Any] = ["major": major, "minor": minor, "scheduleList": events]
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return bigEndianInt32(json.count) + [UInt8](json)
    }

    static let chunkSize = 10

    // Parses an incoming calendar command. data begins with the command id; the rest is TLV (tags 1..5).
    struct SyncRequest {
        var operateMode: Int = -1
        var majorVersion: String?
        var minorVersion: Int = -1   // two-byte big-endian
        var scheduleCount: Int = -1  // two-byte big-endian; the maximum number of events the watch accepts
        var days: Int = -1           // the watch's own days horizon (tag 0x05, four-byte big-endian; Gadgetbridge defaults to 7)
    }

    static func parseCommand(_ data: [UInt8]) -> (command: Int, sync: SyncRequest?) {
        guard let first = data.first else { return (0, nil) }
        guard first == 1 else { return (Int(first), nil) }
        guard let tlv = try? HuaweiTLV.parse(Array(data.dropFirst())) else { return (Int(first), nil) }
        var sync = SyncRequest()
        if let v = tlv.value(0x01)?.last { sync.operateMode = Int(v) }
        if let v = tlv.value(0x02) { sync.majorVersion = String(decoding: v, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
        if let v = tlv.value(0x03), v.count >= 2 { sync.minorVersion = Int(Int16(bitPattern: UInt16(v[0]) << 8 | UInt16(v[1]))) }
        if let v = tlv.value(0x04), v.count >= 2 { sync.scheduleCount = Int(Int16(bitPattern: UInt16(v[0]) << 8 | UInt16(v[1]))) }
        if let v = tlv.value(0x05), v.count >= 4 {
            sync.days = Int(UInt32(v[0]) << 24 | UInt32(v[1]) << 16 | UInt32(v[2]) << 8 | UInt32(v[3]))
        }
        return (Int(first), sync)
    }
}

// MARK: - Watch → phone file download (service 0x2C)

// The reverse of FileUpload: the watch announces a file it wants the phone to take (a screenshot,
// health data…), the phone acks, downloads it block by block and hands it to the P2P service that
// owns the source package. Pure TLV/byte codec here; the session drives the flow
// (see HuaweiFileDownload). Ported from Gadgetbridge FileDownloadService2C /
// HuaweiFileDownloadManager.
enum FileDownloadCodec {
    static let serviceId: UInt8 = 0x2C
    static let incomingCommand: UInt8 = 0x07   // watch -> phone: incoming file announcement
    static let hashCommand: UInt8 = 0x02
    static let infoCommand: UInt8 = 0x03
    static let blockRequestCommand: UInt8 = 0x04
    static let blockCommand: UInt8 = 0x05
    static let completeCommand: UInt8 = 0x06

    struct Incoming {
        var filename: String
        var fileType: UInt8
        var fileId: UInt8
        var fileSize: Int
        var sourcePackage: String
        var destinationPackage: String
        var sourceFingerprint: String?
        var destinationFingerprint: String?
    }

    static func parseIncoming(_ tlv: HuaweiTLV) -> Incoming? {
        guard let name = tlv.value(0x01).map({ String(decoding: $0, as: UTF8.self) }), !name.isEmpty,
              let fileType = tlv.value(0x02)?.first,
              let fileId = tlv.value(0x03)?.first,
              let size = tlv.int(0x04) else { return nil }
        func text(_ tag: UInt8) -> String? {
            guard let value = tlv.value(tag) else { return nil }
            let s = String(decoding: value, as: UTF8.self)
            return s.isEmpty ? nil : s
        }
        return Incoming(filename: name, fileType: fileType, fileId: fileId, fileSize: size,
                        sourcePackage: text(0x08) ?? "", destinationPackage: text(0x09) ?? "",
                        sourceFingerprint: text(0x0A), destinationFingerprint: text(0x0B))
    }

    // The acknowledgement mirrors the announcement with status 0 (accepted).
    static func incomingAck(_ incoming: Incoming, status: UInt8 = 0) -> HuaweiTLV {
        var tlv = HuaweiTLV()
            .with(0x01, Array(incoming.filename.utf8))
            .with(0x02, [incoming.fileType])
            .with(0x03, [incoming.fileId])
            .with(0x04, .bigEndian(UInt32(clamping: incoming.fileSize)))
        if !incoming.sourcePackage.isEmpty, !incoming.destinationPackage.isEmpty {
            tlv = tlv.with(0x08, Array(incoming.sourcePackage.utf8))
                .with(0x09, Array(incoming.destinationPackage.utf8))
            if let fingerprint = incoming.sourceFingerprint { tlv = tlv.with(0x0A, Array(fingerprint.utf8)) }
            if let fingerprint = incoming.destinationFingerprint { tlv = tlv.with(0x0B, Array(fingerprint.utf8)) }
        }
        return tlv.with(0x0D, [status])
    }

    static func hashRequest(fileId: UInt8) -> HuaweiTLV {
        HuaweiTLV().with(0x01, [fileId]).with(0x02, [0x01])
    }

    static func infoRequest(fileId: UInt8) -> HuaweiTLV {
        HuaweiTLV().with(0x01, [fileId]).with(0x02).with(0x03).with(0x04).with(0x05)
    }

    struct Info {
        var timeout: Double = 10
        var maxBlockSize = 4096
        var noEncrypt = false
    }

    static func parseInfo(_ tlv: HuaweiTLV) -> Info {
        var info = Info()
        if let timeout = tlv.int(0x02), timeout > 0 { info.timeout = min(Double(timeout), 60) }
        if let maxBlock = tlv.int(0x04), maxBlock > 0 { info.maxBlockSize = maxBlock }
        info.noEncrypt = tlv.value(0x05)?.first == 1
        return info
    }

    static func blockRequest(fileId: UInt8, offset: Int, size: Int) -> HuaweiTLV {
        HuaweiTLV().with(0x01, [fileId])
            .with(0x02, .bigEndian(UInt32(clamping: offset)))
            .with(0x03, .bigEndian(UInt32(clamping: size)))
    }

    // 0x2C/0x05 body: [fileId][offset BE32][unknown][data…]. The session decrypts an encrypted TLV
    // body first, so this always sees raw bytes.
    static func parseBlock(_ body: [UInt8]) -> (fileId: UInt8, offset: Int, data: [UInt8])? {
        guard body.count >= 6 else { return nil }
        let offset = Int(UInt32(body[1]) << 24 | UInt32(body[2]) << 16 | UInt32(body[3]) << 8 | UInt32(body[4]))
        return (body[0], offset, Array(body[6...]))
    }

    static func complete(fileId: UInt8, status: UInt8) -> HuaweiTLV {
        HuaweiTLV().with(0x01, [fileId]).with(0x02, [status])
    }
}

// MARK: - Open-Meteo model (pure; fetching lives in WeatherFeature)

enum OpenMeteo {
    struct Snapshot {
        var locationName: String
        var unitCelsius: Bool
        var temperature: Int
        var low: Int
        var high: Int
        var conditionCode: Int
        var windSpeed: Int?     // km/h
        var windDirection: Int?
        var pm25: Int?
        var airQualityIndex: Int?
        var uvIndex: Int?
        var humidity: Int?      // percent
        var feelsLike: Int?     // whole degrees, ambient units
        var observationTime: Int
        var hourly: [WeatherService.HourlyPoint]
        var daily: [WeatherService.DayPoint]
    }

    // Open-Meteo condition codes are WMO codes; map them to the watch's weather icons.
    static func icon(forWMO code: Int) -> WeatherService.Icon {
        switch code {
        case 0: return .sunny
        case 1, 2: return .cloudy
        case 3: return .overcast
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57, 61, 66, 67, 80, 81, 82: return .showers
        case 63, 65, 95, 96, 99: return .thunderstorms
        case 71, 73, 75, 77, 85, 86: return .snow
        default: return .unknown
        }
    }
}
