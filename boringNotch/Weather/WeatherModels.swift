//
//  WeatherModels.swift
//  boringNotch
//
//  Models and helpers for Apple WeatherKit and Open-Meteo data.
//

import Foundation
import SwiftUI

// MARK: - Weather Condition Helper
public enum WeatherConditionHelper {
    public static func symbolName(for conditionCode: String, isDaylight: Bool = true) -> String {
        switch conditionCode.lowercased() {
        case "clear":
            return isDaylight ? "sun.max.fill" : "moon.stars.fill"
        case "mostlyclear":
            return isDaylight ? "sun.max.fill" : "moon.stars.fill"
        case "partlycloudy":
            return isDaylight ? "cloud.sun.fill" : "cloud.moon.fill"
        case "mostlycloudy":
            return isDaylight ? "cloud.sun.fill" : "cloud.moon.fill"
        case "cloudy", "overcast":
            return "cloud.fill"
        case "foggy", "fog":
            return "cloud.fog.fill"
        case "haze", "smoky":
            return "sun.haze.fill"
        case "breezy", "windy":
            return "wind"
        case "drizzle":
            return "cloud.drizzle.fill"
        case "rain", "heavyrain", "showers":
            return "cloud.rain.fill"
        case "sunshowers":
            return "cloud.sun.rain.fill"
        case "thunderstorms", "isolatedthunderstorms", "scatteredthunderstorms":
            return "cloud.bolt.rain.fill"
        case "snow", "heavysnow":
            return "cloud.snow.fill"
        case "flurries":
            return "snowflake"
        case "sleet", "freezingrain", "freezingdrizzle":
            return "cloud.sleet.fill"
        case "blizzard", "blowingdust":
            return "wind.snow"
        case "hail":
            return "cloud.hail.fill"
        default:
            return isDaylight ? "cloud.sun.fill" : "cloud.moon.fill"
        }
    }

    public static func conditionColor(for conditionCode: String, isDaylight: Bool = true) -> Color {
        switch conditionCode.lowercased() {
        case "clear", "mostlyclear":
            return isDaylight ? Color.orange : Color(red: 0.6, green: 0.6, blue: 0.9)
        case "partlycloudy", "mostlycloudy":
            return isDaylight ? Color(red: 0.95, green: 0.75, blue: 0.3) : Color.gray
        case "cloudy", "overcast", "foggy", "fog":
            return Color.gray.opacity(0.9)
        case "rain", "heavyrain", "drizzle", "sunshowers":
            return Color(red: 0.35, green: 0.65, blue: 0.95)
        case "thunderstorms", "isolatedthunderstorms", "scatteredthunderstorms":
            return Color(red: 0.85, green: 0.65, blue: 0.2)
        case "snow", "heavysnow", "flurries", "blizzard":
            return Color(red: 0.75, green: 0.88, blue: 1.0)
        default:
            return Color.white.opacity(0.85)
        }
    }

    public static func localizedDescription(for conditionCode: String) -> String {
        switch conditionCode.lowercased() {
        case "clear": return "Ясно"
        case "mostlyclear": return "В основном ясно"
        case "partlycloudy": return "Переменная облачность"
        case "mostlycloudy": return "Облачно с прояснениями"
        case "cloudy": return "Пасмурно"
        case "overcast": return "Сплошная облачность"
        case "foggy", "fog": return "Туман"
        case "haze": return "Мгла"
        case "breezy": return "Легкий ветер"
        case "windy": return "Ветрено"
        case "drizzle": return "Морось"
        case "rain": return "Дождь"
        case "heavyrain": return "Сильный дождь"
        case "sunshowers": return "Кратковременный дождь"
        case "thunderstorms", "scatteredthunderstorms": return "Гроза"
        case "snow": return "Снегопад"
        case "heavysnow": return "Сильный снегопад"
        case "flurries": return "Небольшой снег"
        case "sleet": return "Мокрый снег"
        case "freezingrain": return "Ледяной дождь"
        case "blizzard": return "Метель"
        default: return "Переменная облачность"
        }
    }

    public static func windDirectionText(degrees: Int) -> String {
        let directions = ["С", "СВ", "В", "ЮВ", "Ю", "ЮЗ", "З", "СЗ"]
        let index = Int(round(Double(degrees) / 45.0)) % 8
        return directions[max(0, min(index, 7))]
    }
}

// MARK: - Current Weather
public struct CurrentWeather: Codable, Equatable {
    public let temperature: Double
    public let apparentTemperature: Double
    public let conditionCode: String
    public let humidity: Double        // 0.0 ... 1.0
    public let pressureHPa: Double     // hPa
    public let uvIndex: Int
    public let windSpeedKmH: Double    // km/h
    public let windDirection: Int      // degrees
    public let highTemperature: Double
    public let lowTemperature: Double
    public let isDaylight: Bool

    public var pressureMmHg: Int {
        Int(round(pressureHPa * 0.750062))
    }

    public var windSpeedMS: Double {
        windSpeedKmH / 3.6
    }

    public var humidityPercent: Int {
        Int(round(humidity * 100))
    }

    public var conditionText: String {
        WeatherConditionHelper.localizedDescription(for: conditionCode)
    }

    public var symbolName: String {
        WeatherConditionHelper.symbolName(for: conditionCode, isDaylight: isDaylight)
    }

    public var conditionColor: Color {
        WeatherConditionHelper.conditionColor(for: conditionCode, isDaylight: isDaylight)
    }
}

// MARK: - Hourly Forecast
public struct HourlyForecastItem: Identifiable, Codable, Equatable {
    public var id: String { dateISO }
    public let dateISO: String
    public let timestamp: Date
    public let temperature: Double
    public let conditionCode: String
    public let precipitationChance: Double // 0...100
    public let isDaylight: Bool

    public var hourText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: timestamp)
    }

    public var symbolName: String {
        WeatherConditionHelper.symbolName(for: conditionCode, isDaylight: isDaylight)
    }

    public var conditionColor: Color {
        WeatherConditionHelper.conditionColor(for: conditionCode, isDaylight: isDaylight)
    }
}

// MARK: - Daily Forecast
public struct DailyForecastItem: Identifiable, Codable, Equatable {
    public var id: String { dateISO }
    public let dateISO: String
    public let timestamp: Date
    public let maxTemp: Double
    public let minTemp: Double
    public let conditionCode: String
    public let precipitationChance: Double

    public var dayName: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(timestamp) {
            return "Сегодня"
        }
        if calendar.isDateInTomorrow(timestamp) {
            return "Завтра"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "E"
        return formatter.string(from: timestamp).capitalized
    }

    public var symbolName: String {
        WeatherConditionHelper.symbolName(for: conditionCode, isDaylight: true)
    }

    public var conditionColor: Color {
        WeatherConditionHelper.conditionColor(for: conditionCode, isDaylight: true)
    }
}

// MARK: - Full Weather Data
public struct WeatherData: Codable, Equatable {
    public let cityName: String
    public let latitude: Double
    public let longitude: Double
    public let current: CurrentWeather
    public let hourly: [HourlyForecastItem]
    public let daily: [DailyForecastItem]
    public let updatedAt: Date
    public let dataSource: String // "Apple WeatherKit" or "Open-Meteo"
}
