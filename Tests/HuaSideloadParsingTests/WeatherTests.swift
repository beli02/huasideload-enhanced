import XCTest
@testable import HuaSideloadParsing

final class WeatherTests: XCTestCase {
    func testSignedTemperatureBytes() {
        // Sub-zero temperatures must wrap (two's complement), never clamp to 0.
        XCTAssertEqual(WeatherService.signedByte(-3), [0xFD])
        XCTAssertEqual(WeatherService.signedByte(0), [0x00])
        XCTAssertEqual(WeatherService.signedByte(25), [0x19])
        XCTAssertEqual(WeatherService.signedByte(-40), [0xD8])
        XCTAssertEqual(WeatherService.signedByte(300), [0x7F], "clamped to Int8 range")
    }

    func testBeaufort() {
        XCTAssertEqual(WeatherService.beaufort(kmh: 0), 0)
        XCTAssertEqual(WeatherService.beaufort(kmh: 3), 1)
        XCTAssertEqual(WeatherService.beaufort(kmh: 10), 2)
        XCTAssertEqual(WeatherService.beaufort(kmh: 20), 4)
        XCTAssertEqual(WeatherService.beaufort(kmh: 70), 8)
        XCTAssertEqual(WeatherService.beaufort(kmh: 118), 12)
        XCTAssertEqual(WeatherService.beaufort(kmh: 200), 12)
    }

    func testWindOctant() {
        // Gadgetbridge: (degrees/45 + 0.5) % 8, with 0 mapped to 8 (N); invalid → 0.
        XCTAssertEqual(WeatherService.windOctant(degrees: 0), 8)
        XCTAssertEqual(WeatherService.windOctant(degrees: 360), 8)
        XCTAssertEqual(WeatherService.windOctant(degrees: 45), 1)
        XCTAssertEqual(WeatherService.windOctant(degrees: 90), 2)
        XCTAssertEqual(WeatherService.windOctant(degrees: 180), 4)
        XCTAssertEqual(WeatherService.windOctant(degrees: 270), 6)
        XCTAssertEqual(WeatherService.windOctant(degrees: -1), 0)
        XCTAssertEqual(WeatherService.windOctant(degrees: 361), 0)
    }

    func testCapabilityBits() {
        // Expand bits: 47 (UV) = byte 5 bit 7; 192 (extended) = byte 24 bit 0.
        var bits = [UInt8](repeating: 0, count: 25)
        XCTAssertFalse(WeatherService.capability(bits, bit: WeatherService.uvIndexCapabilityBit))
        XCTAssertFalse(WeatherService.capability(bits, bit: WeatherService.extendedForecastCapabilityBit))
        bits[5] |= 0x80
        bits[24] |= 0x01
        XCTAssertTrue(WeatherService.capability(bits, bit: WeatherService.uvIndexCapabilityBit))
        XCTAssertTrue(WeatherService.capability(bits, bit: WeatherService.extendedForecastCapabilityBit))
        XCTAssertFalse(WeatherService.capability(nil, bit: 47))
        XCTAssertFalse(WeatherService.capability([0xFF], bit: 47), "bit beyond the bitmap")
    }

    private var allSettings: WeatherService.Settings {
        var s = WeatherService.Settings()
        s.weatherSupported = true
        s.windSupported = true
        s.temperatureSupported = true
        s.locationNameSupported = true
        s.currentTemperatureSupported = true
        s.unitSupported = true
        s.timeSupported = true
        s.sourceSupported = true
        s.weatherIconSupported = true
        s.uvIndexSupported = true
        s.extendedHourlyForecast = true
        s.pm25Supported = true
        s.airQualityIndexSupported = true
        return s
    }

    private func conditions() -> WeatherService.CurrentConditions {
        WeatherService.CurrentConditions(
            temperature: -3, lowTemperature: -8, highTemperature: 4,
            icon: OpenMeteo.icon(forWMO: 0),
            windDirection: 90, windSpeed: 20,
            locationName: "Test", airQualityIndex: 42, pm25: 17, uvIndex: 3,
            observationTime: 1_700_000_000, unitsCelsius: true,
            humidity: 83, feelsLike: -6)
    }

    func testCurrentRequestCarriesEverySupportedField() {
        let tlv = WeatherService.currentRequest(settings: allSettings, conditions())
        XCTAssertEqual(tlv.value(0x09), [0xFD], "temperature -3°C as a signed byte")
        let lowHigh = try! HuaweiTLV.parse(tlv.value(0x85)!)
        XCTAssertEqual(lowHigh.value(0x06), [0xF8], "low -8°C")
        XCTAssertEqual(lowHigh.value(0x07), [0x04], "high 4°C")
        let iconWind = try! HuaweiTLV.parse(tlv.value(0x81)!)
        XCTAssertEqual(iconWind.value(0x02), [0x00], "sunny")
        XCTAssertEqual(iconWind.value(0x03), [0x02, 0x04], "octant 2 (E) | Beaufort 4 (20 km/h)")
        XCTAssertEqual(tlv.value(0x10), [83], "humidity")
        XCTAssertEqual(tlv.value(0x11), [0, 0, 0, 20], "wind speed value in km/h")
        XCTAssertEqual(tlv.value(0x12), [0xFA], "feels like -6°C")
        XCTAssertEqual(tlv.value(0x0F), [3], "UV index")
        XCTAssertEqual(tlv.value(0x0B), [0, 42], "AQI")
        XCTAssertEqual(tlv.value(0x04), [0, 17], "PM2.5")
        XCTAssertEqual(tlv.value(0x08).map { String(decoding: $0, as: UTF8.self) }, "Test")
        XCTAssertEqual(tlv.value(0x0A), [0], "celsius")
        XCTAssertNil(tlv.value(0x03), "no stray top-level wind tag (Gadgetbridge has none)")
    }

    func testCurrentRequestRespectsCapabilityGating() {
        var settings = WeatherService.Settings()
        settings.weatherSupported = true
        settings.currentTemperatureSupported = true
        settings.temperatureSupported = true
        // No UV / extended / wind / icon support.
        let tlv = WeatherService.currentRequest(settings: settings, conditions())
        XCTAssertEqual(tlv.value(0x09), [0xFD])
        XCTAssertNil(tlv.value(0x0F), "UV gated on expand bit 47")
        XCTAssertNil(tlv.value(0x10), "humidity gated on expand bit 192")
        XCTAssertNil(tlv.value(0x11))
        XCTAssertNil(tlv.value(0x12))
        XCTAssertNil(tlv.value(0x81), "icon/wind off")
    }
}