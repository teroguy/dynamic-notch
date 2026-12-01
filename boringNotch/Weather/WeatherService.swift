//
//  WeatherService.swift
//  boringNotch
//
//  Service to fetch and manage Apple WeatherKit and Open-Meteo forecasts.
//

import Combine
import CoreLocation
import Foundation
import SQLite3
import SwiftUI

public final class WeatherService: NSObject, ObservableObject, CLLocationManagerDelegate {
    public static let shared = WeatherService()

    @Published public private(set) var weather: WeatherData?
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var detectedCity: String = ""

    private let locationManager = CLLocationManager()
    private var currentLocation: CLLocationCoordinate2D?
    private var lastFetchDate: Date = .distantPast
    private let cacheKey = "com.theboringteam.boringnotch.weatherCache"

    private override init() {
        super.init()
        loadCachedWeather()
        setupLocationManager()
    }

    // MARK: - Location Setup
    private func setupLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer

        // Try to get cached location immediately so UI doesn't wait
        if let cachedCoords = readCachedCoordinatesFromAppleWeather() {
            currentLocation = CLLocationCoordinate2D(latitude: cachedCoords.0, longitude: cachedCoords.1)
            reverseGeocode(latitude: cachedCoords.0, longitude: cachedCoords.1)
        }

        // Start location updates
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if isLocationAuthorized {
            locationManager.startUpdatingLocation()
        }

        // Trigger initial fetch
        Task { [weak self] in
            await self?.fetchWeatherIfNeeded()
        }
    }

    private var isLocationAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedAlways || status == .authorized
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isLocationAuthorized {
            locationManager.startUpdatingLocation()
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        currentLocation = location.coordinate
        reverseGeocode(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)

        // Only refresh weather if older than 15 minutes
        if Date().timeIntervalSince(lastFetchDate) > 900 {
            Task { [weak self] in
                await self?.fetchWeather()
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[WeatherService] Location error: \(error.localizedDescription)")
    }

    private func reverseGeocode(latitude: Double, longitude: Double) {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let geocoder = CLGeocoder()
        geocoder.reverseGeocodeLocation(location, preferredLocale: Locale.current) { [weak self] placemarks, _ in
            if let placemark = placemarks?.first {
                let city = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea ?? placemark.name
                if let c = city, !c.isEmpty {
                    DispatchQueue.main.async {
                        self?.detectedCity = c
                    }
                }
            }
        }
    }

    // MARK: - Weather Fetching
    public func fetchWeatherIfNeeded() async {
        if weather == nil || Date().timeIntervalSince(lastFetchDate) > 900 {
            await fetchWeather()
        }
    }

    private func getCoordinates() -> (Double, Double)? {
        if let loc = currentLocation {
            return (loc.latitude, loc.longitude)
        }
        if let cached = readCachedCoordinatesFromAppleWeather() {
            return cached
        }
        // Never invent a location (the old hardcoded fallback showed another city's
        // weather to every user who denied Location access).
        return nil
    }

    @MainActor
    public func fetchWeather() async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil

        guard let coords = getCoordinates() else {
            isLoading = false
            lastError = String(localized: "Location unavailable — grant Location access to show local weather.")
            return
        }

        // 1. Try Apple WeatherKit with wdsAuthToken
        if let token = readAppleWeatherToken() {
            if let appleData = await fetchAppleWeather(latitude: coords.0, longitude: coords.1, token: token) {
                self.weather = appleData
                self.lastFetchDate = Date()
                self.isLoading = false
                saveCachedWeather(appleData)
                return
            }
        }

        // 2. Fallback to Open-Meteo
        if let openMeteoData = await fetchOpenMeteoWeather(latitude: coords.0, longitude: coords.1) {
            self.weather = openMeteoData
            self.lastFetchDate = Date()
            self.isLoading = false
            saveCachedWeather(openMeteoData)
            return
        }

        self.isLoading = false
        if self.weather == nil {
            self.lastError = "Не удалось загрузить данные о погоде"
        }
    }

    // MARK: - Apple WeatherKit API
    private func fetchAppleWeather(latitude: Double, longitude: Double, token: String) async -> WeatherData? {
        let latStr = String(format: "%.3f", latitude)
        let lonStr = String(format: "%.3f", longitude)
        // WeatherKit expects a bare language code (e.g. "en", "ru"), not a full locale identifier.
        let weatherLanguage = Locale.current.language.languageCode?.identifier ?? Locale.current.identifier
        let urlString = "https://weatherkit.apple.com/api/v1/weather/\(weatherLanguage)/\(latStr)/\(lonStr)?dataSets=currentWeather,forecastHourly,forecastDaily"
        guard let url = URL(string: urlString) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return nil
            }

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let currentJSON = json["currentWeather"] as? [String: Any] else {
                return nil
            }

            // Current weather
            let temp = (currentJSON["temperature"] as? Double) ?? 0.0
            let apparentTemp = (currentJSON["temperatureApparent"] as? Double) ?? temp
            let conditionCode = (currentJSON["conditionCode"] as? String) ?? "Cloudy"
            let humidity = (currentJSON["humidity"] as? Double) ?? 0.5
            let pressure = (currentJSON["pressure"] as? Double) ?? 1013.25
            let uvIndex = (currentJSON["uvIndex"] as? Int) ?? 0
            let windSpeed = (currentJSON["windSpeed"] as? Double) ?? 0.0
            let windDir = (currentJSON["windDirection"] as? Int) ?? 0
            let isDaylight = (currentJSON["daylight"] as? Bool) ?? true

            // Daily forecast for high/low
            var dailyItems: [DailyForecastItem] = []
            var todayHigh = temp
            var todayLow = temp

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fallbackISOFormatter = ISO8601DateFormatter()

            if let dailyJSON = json["forecastDaily"] as? [String: Any],
               let days = dailyJSON["days"] as? [[String: Any]] {
                for (idx, day) in days.prefix(10).enumerated() {
                    let dateStr = (day["forecastStart"] as? String) ?? ""
                    let date = isoFormatter.date(from: dateStr) ?? fallbackISOFormatter.date(from: dateStr) ?? Date()
                    let maxT = (day["temperatureMax"] as? Double) ?? temp
                    let minT = (day["temperatureMin"] as? Double) ?? temp
                    let cCode = (day["conditionCode"] as? String) ?? conditionCode
                    let precip = ((day["precipitationChance"] as? Double) ?? 0.0) * 100

                    if idx == 0 {
                        todayHigh = maxT
                        todayLow = minT
                    }

                    dailyItems.append(DailyForecastItem(
                        dateISO: dateStr,
                        timestamp: date,
                        maxTemp: maxT,
                        minTemp: minT,
                        conditionCode: cCode,
                        precipitationChance: precip
                    ))
                }
            }

            // Hourly forecast
            var hourlyItems: [HourlyForecastItem] = []
            if let hourlyJSON = json["forecastHourly"] as? [String: Any],
               let hours = hourlyJSON["hours"] as? [[String: Any]] {
                let now = Date().addingTimeInterval(-1800)
                for hour in hours {
                    let dateStr = (hour["forecastStart"] as? String) ?? ""
                    let date = isoFormatter.date(from: dateStr) ?? fallbackISOFormatter.date(from: dateStr) ?? Date()
                    if date < now { continue }

                    let hTemp = (hour["temperature"] as? Double) ?? temp
                    let hCode = (hour["conditionCode"] as? String) ?? conditionCode
                    let hPrecip = ((hour["precipitationChance"] as? Double) ?? 0.0) * 100
                    let hDaylight = (hour["daylight"] as? Bool) ?? true

                    hourlyItems.append(HourlyForecastItem(
                        dateISO: dateStr,
                        timestamp: date,
                        temperature: hTemp,
                        conditionCode: hCode,
                        precipitationChance: hPrecip,
                        isDaylight: hDaylight
                    ))

                    if hourlyItems.count >= 24 { break }
                }
            }

            let current = CurrentWeather(
                temperature: temp,
                apparentTemperature: apparentTemp,
                conditionCode: conditionCode,
                humidity: humidity,
                pressureHPa: pressure,
                uvIndex: uvIndex,
                windSpeedKmH: windSpeed,
                windDirection: windDir,
                highTemperature: todayHigh,
                lowTemperature: todayLow,
                isDaylight: isDaylight
            )

            return WeatherData(
                cityName: self.detectedCity,
                latitude: latitude,
                longitude: longitude,
                current: current,
                hourly: hourlyItems,
                daily: dailyItems,
                updatedAt: Date(),
                dataSource: "Apple WeatherKit"
            )
        } catch {
            print("[WeatherService] Apple WeatherKit error: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Open-Meteo Fallback API
    private func fetchOpenMeteoWeather(latitude: Double, longitude: Double) async -> WeatherData? {
        let urlString = "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,wind_direction_10m,surface_pressure,is_day&hourly=temperature_2m,weather_code,precipitation_probability,is_day&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto"
        guard let url = URL(string: urlString) else { return nil }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let currentJSON = json["current"] as? [String: Any] else {
                return nil
            }

            let temp = (currentJSON["temperature_2m"] as? Double) ?? 0.0
            let apparentTemp = (currentJSON["apparent_temperature"] as? Double) ?? temp
            let wCode = (currentJSON["weather_code"] as? Int) ?? 0
            let conditionCode = wmoToConditionCode(wCode)
            let humidity = ((currentJSON["relative_humidity_2m"] as? Double) ?? 50.0) / 100.0
            let pressure = (currentJSON["surface_pressure"] as? Double) ?? 1013.25
            let windSpeed = (currentJSON["wind_speed_10m"] as? Double) ?? 0.0
            let windDir = (currentJSON["wind_direction_10m"] as? Int) ?? 0
            let isDaylight = ((currentJSON["is_day"] as? Int) ?? 1) == 1

            // Daily forecast
            var dailyItems: [DailyForecastItem] = []
            var todayHigh = temp
            var todayLow = temp

            if let dailyJSON = json["daily"] as? [String: Any],
               let times = dailyJSON["time"] as? [String],
               let maxTemps = dailyJSON["temperature_2m_max"] as? [Double],
               let minTemps = dailyJSON["temperature_2m_min"] as? [Double],
               let codes = dailyJSON["weather_code"] as? [Int] {
                let precips = dailyJSON["precipitation_probability_max"] as? [Double]

                let df = DateFormatter()
                df.dateFormat = "yyyy-MM-dd"

                // Guard every parallel array: Open-Meteo may return mismatched lengths.
                let dailyCount = min(times.count, maxTemps.count, minTemps.count, codes.count, 10)

                for i in 0..<dailyCount {
                    let dStr = times[i]
                    let date = df.date(from: dStr) ?? Date()
                    let maxT = maxTemps[i]
                    let minT = minTemps[i]
                    let c = wmoToConditionCode(codes[i])
                    let p = precips.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? 0.0

                    if i == 0 {
                        todayHigh = maxT
                        todayLow = minT
                    }

                    dailyItems.append(DailyForecastItem(
                        dateISO: dStr,
                        timestamp: date,
                        maxTemp: maxT,
                        minTemp: minT,
                        conditionCode: c,
                        precipitationChance: p
                    ))
                }
            }

            // Hourly forecast
            var hourlyItems: [HourlyForecastItem] = []
            if let hourlyJSON = json["hourly"] as? [String: Any],
               let times = hourlyJSON["time"] as? [String],
               let temps = hourlyJSON["temperature_2m_max"] as? [Double] ?? hourlyJSON["temperature_2m"] as? [Double],
               let codes = hourlyJSON["weather_code"] as? [Int] {
                let precips = hourlyJSON["precipitation_probability"] as? [Double]
                let isDays = hourlyJSON["is_day"] as? [Int]

                let hf = DateFormatter()
                hf.dateFormat = "yyyy-MM-dd'T'HH:mm"
                let now = Date().addingTimeInterval(-1800)

                // Guard every parallel array: Open-Meteo may return mismatched lengths.
                let hourlyCount = min(times.count, temps.count, codes.count)

                for i in 0..<hourlyCount {
                    let dStr = times[i]
                    guard let date = hf.date(from: dStr), date >= now else { continue }
                    let t = temps[i]
                    let c = wmoToConditionCode(codes[i])
                    let p = precips.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? 0.0
                    let day = (isDays.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? 1) == 1

                    hourlyItems.append(HourlyForecastItem(
                        dateISO: dStr,
                        timestamp: date,
                        temperature: t,
                        conditionCode: c,
                        precipitationChance: p,
                        isDaylight: day
                    ))

                    if hourlyItems.count >= 24 { break }
                }
            }

            let current = CurrentWeather(
                temperature: temp,
                apparentTemperature: apparentTemp,
                conditionCode: conditionCode,
                humidity: humidity,
                pressureHPa: pressure,
                uvIndex: 0,
                windSpeedKmH: windSpeed,
                windDirection: windDir,
                highTemperature: todayHigh,
                lowTemperature: todayLow,
                isDaylight: isDaylight
            )

            return WeatherData(
                cityName: self.detectedCity,
                latitude: latitude,
                longitude: longitude,
                current: current,
                hourly: hourlyItems,
                daily: dailyItems,
                updatedAt: Date(),
                dataSource: "Open-Meteo"
            )
        } catch {
            print("[WeatherService] Open-Meteo fallback error: \(error.localizedDescription)")
            return nil
        }
    }

    private func wmoToConditionCode(_ code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "MostlyClear"
        case 2: return "PartlyCloudy"
        case 3: return "Overcast"
        case 45, 48: return "Foggy"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "FreezingRain"
        case 61, 63, 65: return "Rain"
        case 66, 67: return "FreezingRain"
        case 71, 73, 75: return "Snow"
        case 77: return "Flurries"
        case 80, 81, 82: return "SunShowers"
        case 85, 86: return "Snow"
        case 95, 96, 99: return "Thunderstorms"
        default: return "PartlyCloudy"
        }
    }

    // MARK: - Helpers
    private func readAppleWeatherToken() -> String? {
        let plistPath = ("~/Library/Containers/com.apple.weather/Data/Library/Preferences/com.apple.weather.plist" as NSString).expandingTildeInPath
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let token = plist["wdsAuthToken"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    private func readCachedCoordinatesFromAppleWeather() -> (Double, Double)? {
        let dbPath = ("~/Library/Containers/com.apple.weather/Data/Library/Caches/com.apple.weather/Cache.db" as NSString).expandingTildeInPath
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }

        let query = "SELECT request_key FROM cfurl_cache_response WHERE request_key LIKE '%weatherkit.apple.com/api/%' ORDER BY entry_ID DESC LIMIT 1;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW, let cString = sqlite3_column_text(stmt, 0) {
                let urlStr = String(cString: cString)
                let pattern = #"/(-?\d+\.\d+)/(-?\d+\.\d+)"#
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: urlStr, range: NSRange(urlStr.startIndex..., in: urlStr)) {
                    if let latRange = Range(match.range(at: 1), in: urlStr),
                       let lonRange = Range(match.range(at: 2), in: urlStr),
                       let lat = Double(urlStr[latRange]),
                       let lon = Double(urlStr[lonRange]) {
                        return (lat, lon)
                    }
                }
            }
        }
        return nil
    }

    private func saveCachedWeather(_ data: WeatherData) {
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(encoded, forKey: cacheKey)
        }
    }

    private func loadCachedWeather() {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(WeatherData.self, from: data) {
            self.weather = decoded
            self.detectedCity = decoded.cityName
        }
    }
}
