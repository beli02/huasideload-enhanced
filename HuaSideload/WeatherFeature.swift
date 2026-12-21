import SwiftUI
import Foundation
import CoreLocation

// Weather (service 0x0F). The phone is the weather provider: on connect and whenever the watch asks
// (0x0F weather check), it fetches current + forecast conditions and pushes them to the watch in the
// Gadgetbridge order: start, unit, support (parsed), extended support, sun/moon support, current
// conditions, GPS/time, forecast.
//
// The location follows the iPhone automatically, like Contacts and Calendar read the phone's data:
// once the user allows location ("When In Use"), the feature fetches weather for the device's real
// coordinates and reverse-geocodes the place name. A small preset-city picker remains as a manual
// override for when location is off. (Apple exposes no API for the cities saved in its Weather app.)

@MainActor
final class WeatherFeature: WatchFeature, ObservableObject {
    struct City: Equatable {
        let name: String
        let latitude: Double
        let longitude: Double
        let timeZone: String
    }
    private static let cities: [City] = [
        City(name: "Istanbul", latitude: 41.0082, longitude: 28.9784, timeZone: "Europe/Istanbul"),
        City(name: "Ankara", latitude: 39.9334, longitude: 32.8597, timeZone: "Europe/Istanbul"),
        City(name: "London", latitude: 51.5074, longitude: -0.1278, timeZone: "Europe/London"),
        City(name: "Paris", latitude: 48.8566, longitude: 2.3522, timeZone: "Europe/Paris"),
        City(name: "Berlin", latitude: 52.5200, longitude: 13.4050, timeZone: "Europe/Berlin"),
        City(name: "New York", latitude: 40.7128, longitude: -74.0060, timeZone: "America/New_York"),
        City(name: "Los Angeles", latitude: 34.0522, longitude: -118.2437, timeZone: "America/Los_Angeles"),
        City(name: "Tokyo", latitude: 35.6762, longitude: 139.6503, timeZone: "Asia/Tokyo"),
        City(name: "Sydney", latitude: -33.8688, longitude: 151.2093, timeZone: "Australia/Sydney"),
    ]

    @Published private(set) var city: City
    @Published var useMyLocation: Bool
    @Published private(set) var detectedPlace: String?
    @Published private(set) var hasLocation = false
    @Published private(set) var locationDenied = false
    @Published private(set) var isWorking = false
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var lastError: String?
    @Published private var snapshot: OpenMeteo.Snapshot?

    var cityName: String { city.name }
    static var cityNames: [String] { cities.map(\.name) }
    var autodetectName: String { detectedPlace ?? (useMyLocation ? L("My location", "Konumum") : city.name) }
    var unitCelsius: Bool {
        get { store.object(forKey: unitKey) as? Bool ?? true }
        set { store.set(newValue, forKey: unitKey) }
    }

    private weak var host: WatchFeatureHost?
    private let store = UserDefaults.standard
    private let cityKey = "HuaSideload.phone.weather.city"
    private let unitKey = "HuaSideload.phone.weather.celsius"
    private let locationKey = "HuaSideload.phone.weather.useMyLocation"
    private var syncTask: Task<Void, Never>?
    private var lastCoord: CLLocationCoordinate2D?
    private let location = WeatherLocation()

    // The temperature the watch should display follows the configured unit.
    private func ambientTemp(_ celsius: Double) -> Int {
        unitCelsius ? Int(celsius.rounded()) : Int((celsius * 9 / 5 + 32).rounded())
    }

    var watchPackages: [String] { [] }

    init() {
        if let saved = store.string(forKey: cityKey), let match = Self.cities.first(where: { $0.name == saved }) {
            city = match
        } else {
            city = Self.cities[0]
        }
        useMyLocation = store.object(forKey: locationKey) as? Bool ?? true
        location.onPlaceUpdate = { [weak self] coord, place in
            guard let self else { return }
            self.hasLocation = true
            self.lastCoord = coord
            self.detectedPlace = place
            self.locationDenied = false
            // First fix: push weather for the real position (overrides the preset-city fallback).
            self.pushWeather(auto: true)
        }
        location.onFailure = { [weak self] denied in
            guard let self else { return }
            if denied { self.locationDenied = true } // falls back to the preset city
        }
    }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        // Ask for location as soon as the feature loads so automatic location weather works without
        // waiting for a pairing cycle. The user can turn it off in the Weather section.
        if useMyLocation { location.start() }
    }

    func connectionLost() {
        syncTask?.cancel()
        syncTask = nil
    }

    func watchPaired() {
        if useMyLocation { location.start() }
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, self?.host?.isPaired == true else { return }
            await self?.pushWeather(auto: true)
        }
    }

    func weatherRequested() {
        host?.log(.info, L("Pushing weather to the watch", "Saate hava durumu gönderiliyor"))
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.3))
            await self?.pushWeather(auto: true)
        }
    }

    func setCity(_ name: String) {
        guard let match = Self.cities.first(where: { $0.name == name }) else { return }
        city = match
        store.set(name, forKey: cityKey)
        snapshot = nil
        pushWeather(auto: false)
    }

    func setUseMyLocation(_ on: Bool) {
        store.set(on, forKey: locationKey)
        useMyLocation = on
        if on {
            locationDenied = false
            location.start()
        }
        pushWeather(auto: false)
    }

    func setUnit(_ celsius: Bool) {
        unitCelsius = celsius
        pushWeather(auto: false)
    }

    func refresh() { pushWeather(auto: false) }

    func pushWeather(auto: Bool) {
        guard let host, !isWorking else { return }
        // Push with the best source we have right now: the real location once a fix has landed,
        // otherwise the preset city (the located push replaces it when the fix arrives).
        // The watch may have asked while the app is in the background; keep the session alive.
        host.inBackground("Weather push") {
            await self.performPush()
        }
    }

    private func sourceCity() -> (name: String, lat: Double, lon: Double, tz: String) {
        if useMyLocation, let coord = lastCoord {
            return (autodetectName, coord.latitude, coord.longitude, TimeZone.current.identifier)
        }
        return (city.name, city.latitude, city.longitude, city.timeZone)
    }

    private func performPush() async {
        guard let host else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let fresh = try await fetchSnapshot()
            snapshot = fresh
            lastUpdate = Date()
            lastError = nil
            try await sendToWatch(snapshot: fresh)
        } catch {
            lastError = "\(error)"
            host.log(.error, L("Weather failed: \(error)", "Hava durumu başarısız: \(error)"))
            // Still try to send the last known snapshot if we have one.
            if let old = snapshot {
                _ = try? await sendToWatch(snapshot: old)
            }
        }
    }

    private func fetchSnapshot() async throws -> OpenMeteo.Snapshot {
        let source = sourceCity()
        let lat = source.lat, lon = source.lon, tzName = source.tz
        let url = URL(string: "https://api.open-meteo.com/v1/forecast"
            + "?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,weather_code,wind_speed_10m,wind_direction_10m,relative_humidity_2m,apparent_temperature"
            + "&hourly=temperature_2m,weather_code"
            + "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max"
            + "&forecast_days=6&timezone=\(tzName)")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let current = json?["current"] as? [String: Any] else { throw WeatherError.noData }

        // Air quality rides on Open-Meteo's separate keyless endpoint; best effort, never fatal.
        let air = try? await fetchAirQuality(lat: lat, lon: lon)

        let tz = TimeZone(identifier: tzName) ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        func unix(_ iso: Any?) -> Int? {
            guard let s = iso as? String, let d = formatter.date(from: s) else { return nil }
            return Int(d.timeIntervalSince1970)
        }

        let now = Date()
        var hourly: [WeatherService.HourlyPoint] = []
        if let hours = (json?["hourly"] as? [String: Any])?["time"] as? [String],
           let temps = (json?["hourly"] as? [String: Any])?["temperature_2m"] as? [Double],
           let codes = (json?["hourly"] as? [String: Any])?["weather_code"] as? [Double] {
            for (i, isoString) in hours.enumerated() {
                guard i < temps.count, i < codes.count,
                      let t = formatter.date(from: isoString), t >= now.addingTimeInterval(-3600) else { continue }
                hourly.append(WeatherService.HourlyPoint(
                    timestamp: Int(t.timeIntervalSince1970),
                    icon: OpenMeteo.icon(forWMO: Int(codes[i])),
                    temperature: ambientTemp(temps[i])))
                if hourly.count >= 4 { break }
            }
        }

        var daily: [WeatherService.DayPoint] = []
        if let days = (json?["daily"] as? [String: Any])?["time"] as? [String],
           let highs = (json?["daily"] as? [String: Any])?["temperature_2m_max"] as? [Double],
           let lows = (json?["daily"] as? [String: Any])?["temperature_2m_min"] as? [Double],
           let codes = (json?["daily"] as? [String: Any])?["weather_code"] as? [Double],
           let sunrises = (json?["daily"] as? [String: Any])?["sunrise"] as? [String],
           let sunsets = (json?["daily"] as? [String: Any])?["sunset"] as? [String] {
            for (i, isoString) in days.enumerated() {
                guard i < highs.count, i < lows.count, i < codes.count, i < sunrises.count, i < sunsets.count,
                      let t = formatter.date(from: isoString) else { continue }
                daily.append(WeatherService.DayPoint(
                    timestamp: Int(t.timeIntervalSince1970),
                    icon: OpenMeteo.icon(forWMO: Int(codes[i])),
                    highTemperature: ambientTemp(highs[i]),
                    lowTemperature: ambientTemp(lows[i]),
                    sunrise: unix(sunrises[i]),
                    sunset: unix(sunsets[i])))
                if daily.count >= 5 { break }
            }
        }

        let uv = ((json?["daily"] as? [String: Any])?["uv_index_max"] as? [Double])?.first.map { Int($0.rounded()) }
        return OpenMeteo.Snapshot(
            locationName: source.name,
            unitCelsius: unitCelsius,
            temperature: ambientTemp(current["temperature_2m"] as? Double ?? 0),
            low: daily.first?.lowTemperature ?? ambientTemp(current["temperature_2m"] as? Double ?? 0),
            high: daily.first?.highTemperature ?? ambientTemp(current["temperature_2m"] as? Double ?? 0),
            conditionCode: Int(current["weather_code"] as? Double ?? 0),
            windSpeed: (current["wind_speed_10m"] as? Double).map { Int($0.rounded()) },
            windDirection: (current["wind_direction_10m"] as? Double).map { Int($0.rounded()) },
            pm25: air?.pm25,
            airQualityIndex: air?.aqi,
            uvIndex: uv,
            humidity: (current["relative_humidity_2m"] as? Double).map { Int($0.rounded()) },
            feelsLike: (current["apparent_temperature"] as? Double).map { ambientTemp($0) },
            observationTime: unix(current["time"]) ?? 0,
            hourly: hourly,
            daily: daily)
    }

    // Open-Meteo's keyless air-quality endpoint: current PM2.5 and the European AQI.
    private func fetchAirQuality(lat: Double, lon: Double) async throws -> (pm25: Int?, aqi: Int?) {
        let url = URL(string: "https://air-quality-api.open-meteo.com/v1/air-quality"
            + "?latitude=\(lat)&longitude=\(lon)&current=pm2_5,european_aqi")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let current = json?["current"] as? [String: Any]
        return ((current?["pm2_5"] as? Double).map { Int($0.rounded()) },
                (current?["european_aqi"] as? Double).map { Int($0.rounded()) })
    }

    private func sendToWatch(snapshot: OpenMeteo.Snapshot) async throws {
        guard let host else { return }
        let source = sourceCity()
        var settings = WeatherService.Settings()

        // 1..5: session handshake + capability discovery
        _ = try? await host.requestCommand(WeatherService.serviceId, WeatherService.startCommand, WeatherService.startRequest(),
                                           label: L("Weather start", "Hava durumu başlangıcı"), timeout: 6)
        _ = try? await host.requestCommand(WeatherService.serviceId, WeatherService.unitCommand, WeatherService.unitRequest(celsius: snapshot.unitCelsius),
                                           label: L("Weather unit", "Hava durumu birimi"), timeout: 6)

        if let reply = try? await host.requestCommand(WeatherService.serviceId, WeatherService.supportCommand, WeatherService.supportRequest(),
                                                      label: L("Weather support", "Hava durumu desteği"), timeout: 6),
           let parsed = WeatherService.parseSupportReply(reply.tlv ?? HuaweiTLV()) {
            settings = parsed
        } else {
            host.log(.info, L("No weather support reply; using defaults", "Hava durumu destek yanıtı yok; varsayılanlar kullanılıyor"))
        }
        if let reply = try? await host.requestCommand(WeatherService.serviceId, WeatherService.extendedSupportCommand, WeatherService.extendedSupportRequest(),
                                                      label: L("Weather extended support", "Hava durumu genişletilmiş destek"), timeout: 6) {
            settings.mergeExtended(reply.tlv ?? HuaweiTLV())
        }
        if let reply = try? await host.requestCommand(WeatherService.serviceId, WeatherService.sunMoonSupportCommand, WeatherService.sunMoonSupportRequest(),
                                                      label: L("Weather sun/moon support", "Hava durumu güneş/ay desteği"), timeout: 6) {
            settings.mergeSunMoon(reply.tlv ?? HuaweiTLV())
        }

        if !settings.weatherSupported {
            host.log(.info, L("The watch reports weather unsupported", "Saat hava durumunu desteklemiyor"))
            return
        }

        // Expand-capability bits decide the fields the weather support replies don't cover
        // (Gadgetbridge HuaweiState): 47 = UV index, 192 = humidity / wind value / feels-like.
        if let caps = try? await host.requestCommand(PairingSetup.deviceConfig, PairingSetup.expandCapabilityCommand,
                                                     HuaweiTLV().with(0x01),
                                                     label: L("Weather capabilities", "Hava durumu yetenekleri"), timeout: 6),
           let bits = caps.tlv?.value(0x01) {
            settings.uvIndexSupported = WeatherService.capability(bits, bit: WeatherService.uvIndexCapabilityBit)
            settings.extendedHourlyForecast = WeatherService.capability(bits, bit: WeatherService.extendedForecastCapabilityBit)
        }
        host.log(.info, L("Weather fields: wind \(settings.windSupported ? "✓" : "–"), icon \(settings.weatherIconSupported ? "✓" : "–"), UV \(settings.uvIndexSupported ? "✓" : "–"), humidity/feels-like \(settings.extendedHourlyForecast ? "✓" : "–"), AQI \(settings.airQualityIndexSupported ? "✓" : "–")",
                          "Hava alanları: rüzgar \(settings.windSupported ? "✓" : "–"), ikon \(settings.weatherIconSupported ? "✓" : "–"), UV \(settings.uvIndexSupported ? "✓" : "–"), nem/hissedilen \(settings.extendedHourlyForecast ? "✓" : "–"), AQI \(settings.airQualityIndexSupported ? "✓" : "–")"))

        // 6: current conditions — every field the watch accepts (icon, wind, high/low, location,
        // temperature, unit, AQI, observation time, source, UV, humidity, wind speed, feels-like).
        let current = WeatherService.CurrentConditions(
            temperature: snapshot.temperature,
            lowTemperature: snapshot.low,
            highTemperature: snapshot.high,
            icon: OpenMeteo.icon(forWMO: snapshot.conditionCode),
            windDirection: snapshot.windDirection,
            windSpeed: snapshot.windSpeed,
            locationName: snapshot.locationName,
            airQualityIndex: snapshot.airQualityIndex, pm25: snapshot.pm25, uvIndex: snapshot.uvIndex,
            observationTime: snapshot.observationTime,
            unitsCelsius: snapshot.unitCelsius,
            humidity: snapshot.humidity, feelsLike: snapshot.feelsLike)
        _ = try? await host.requestCommand(WeatherService.serviceId, WeatherService.currentCommand,
                                           WeatherService.currentRequest(settings: settings, current),
                                           label: L("Weather current", "Hava durumu şimdi"), timeout: 6)

        // 7: GPS + time (coarse coordinates; helps the watch show sun/moon correctly)
        _ = try? await host.requestCommand(GpsAndTimeService.serviceId, GpsAndTimeService.currentGpsCommand,
                                           GpsAndTimeService.currentGpsRequest(timestamp: Int(Date().timeIntervalSince1970),
                                                                              latitude: source.lat, longitude: source.lon),
                                           label: L("GPS/time", "GPS/saat"), timeout: 6)
        // 8: forecast — not sent on this watch: the Fit 4 reports weather command 0x01 only, and the
        // 0x0F/0x08 forecast frame is rejected with error 115001. Current conditions already drive the
        // watch's weather screen; the builders stay for devices that accept the forecast.
        host.log(.info, L("Weather current pushed (forecast is not supported by this watch)", "Hava durumu şu an gönderildi (bu saat tahmini desteklemiyor)"))
        host.log(.success, L("☀️ Weather pushed: \(snapshot.temperature)° in \(snapshot.locationName)", "☀️ Hava gönderildi: \(snapshot.temperature)° \(snapshot.locationName)"))
    }

    var snapshotSummary: [(String, String)] {
        guard let s = snapshot else { return [] }
        var rows: [(String, String)] = []
        rows.append((L("Temperature", "Sıcaklık"), "\(s.temperature)°"))
        if let feels = s.feelsLike { rows.append((L("Feels like", "Hissedilen"), "\(feels)°")) }
        rows.append((L("High / low", "En yüksek / düşük"), "\(s.high)° / \(s.low)°"))
        if let humidity = s.humidity { rows.append((L("Humidity", "Nem"), "\(humidity)%")) }
        if let wind = s.windSpeed {
            let direction = s.windDirection.map { " · \(WeatherFeature.compass($0))" } ?? ""
            rows.append((L("Wind", "Rüzgar"), "\(wind) km/h\(direction)"))
        }
        if let uv = s.uvIndex { rows.append((L("UV index", "UV indeksi"), "\(uv)")) }
        if let aqi = s.airQualityIndex { rows.append((L("Air quality (EU AQI)", "Hava kalitesi (EU AQI)"), "\(aqi)")) }
        if let pm = s.pm25 { rows.append((L("PM2.5", "PM2.5"), "\(pm) µg/m³")) }
        return rows
    }

    static func compass(_ degrees: Int) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int(Double(degrees) / 45.0 + 0.5) % 8
        return names[((index % 8) + 8) % 8]
    }

    func sections() -> AnyView {
        AnyView(WeatherSection(feature: self))
    }
}

enum WeatherError: LocalizedError {
    case noData
    var errorDescription: String? { L("No weather data", "Hava durumu verisi yok") }
}

// CoreLocation helper: resolves one "When In Use" position and reverse-geocodes the place name.
// Callbacks hop onto the main actor through the feature.
private final class WeatherLocation: NSObject, CLLocationManagerDelegate {
    var onPlaceUpdate: ((CLLocationCoordinate2D, String?) -> Void)?
    var onFailure: ((Bool) -> Void)?
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            onFailure?(true)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            onFailure?(true)
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let coordinate = location.coordinate
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            guard let self else { return }
            let name = placemarks?.first.map { mark in
                [mark.locality, mark.administrativeArea].compactMap { $0 }.joined(separator: ", ")
            }
            let coord = coordinate
            Task { @MainActor in self.onPlaceUpdate?(coord, name) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onFailure?(false)
    }
}

private struct WeatherSection: View {
    @ObservedObject var feature: WeatherFeature

    var body: some View {
        Section {
            Toggle(L("Use my iPhone location", "iPhone konumumu kullan"), isOn: Binding(get: { feature.useMyLocation }, set: feature.setUseMyLocation))
            if feature.useMyLocation {
                if feature.locationDenied {
                    Text(L("Location denied in Settings — showing the city below.", "Ayarlarda konum reddedildi — aşağıdaki şehir gösteriliyor."))
                        .font(.caption).foregroundStyle(.secondary)
                } else if !feature.hasLocation {
                    HStack { Spacer(); ProgressView().controlSize(.small); Text(L("Locating…", "Konum alınıyor…")).font(.caption); Spacer() }
                } else {
                    Label(feature.autodetectName, systemImage: "location.fill")
                        .font(.subheadline)
                }
            }
            if !feature.useMyLocation || feature.locationDenied {
                Picker(L("City", "Şehir"), selection: Binding(get: { feature.cityName }, set: feature.setCity)) {
                    ForEach(WeatherFeature.cityNames, id: \.self) { Text($0) }
                }
                .pickerStyle(.menu)
            }
            Picker(L("Unit", "Birim"), selection: Binding(get: { feature.unitCelsius }, set: feature.setUnit)) {
                Text("°C").tag(true)
                Text("°F").tag(false)
            }
            ForEach(feature.snapshotSummary, id: \.0) { row in
                HStack {
                    Text(row.0).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.1).font(.caption.weight(.medium)).monospacedDigit()
                }
            }
            if feature.isWorking {
                HStack { Spacer(); ProgressView().controlSize(.small); Text(L("Fetching…", "Getiriliyor…")).font(.caption); Spacer() }
            } else if let last = feature.lastUpdate {
                Label(L("Updated \(last.formatted(date: .omitted, time: .shortened))", "\(last.formatted(date: .omitted, time: .shortened)) güncellendi"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            }
            if let error = feature.lastError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            Button(L("Refresh and push now", "Yenile ve şimdi gönder")) { feature.refresh() }
        } header: {
            Text(L("Weather", "Hava Durumu"))
        }
        .onAppear { if feature.useMyLocation && !feature.hasLocation { feature.refresh() } }
    }
}
