//
//  WeatherNotchView.swift
//  boringNotch
//
//  Full-tab Weather View for Boring Notch matching NotchNook Pro aesthetics.
//

import SwiftUI

public struct WeatherNotchView: View {
    @ObservedObject var weatherService = WeatherService.shared
    @State private var isRefreshing: Bool = false

    public init() {}

    public var body: some View {
        Group {
            if let weather = weatherService.weather {
                contentView(weather: weather)
            } else if weatherService.isLoading {
                loadingView
            } else {
                errorView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .onAppear {
            Task {
                await weatherService.fetchWeatherIfNeeded()
            }
        }
    }

    // MARK: - Main Content
    @ViewBuilder
    private func contentView(weather: WeatherData) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // Left Hero Card: City, Temp, Condition, Range
            heroCard(weather: weather)
                .frame(width: 195)

            // Right Card: 2x2 Metrics & Hourly Forecast
            VStack(spacing: 8) {
                metricsGrid(weather: weather)
                hourlyForecastRow(hourly: weather.hourly)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Left Hero Card
    private func heroCard(weather: WeatherData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // City Header with Location Pin and Refresh Button
            HStack(spacing: 4) {
                Image(systemName: "location.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(red: 0.35, green: 0.65, blue: 0.95))

                Text(weatherService.detectedCity.isEmpty ? weather.cityName : weatherService.detectedCity)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.6)) {
                        isRefreshing = true
                    }
                    Task {
                        await weatherService.fetchWeather()
                        withAnimation { isRefreshing = false }
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.gray)
                        .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                }
                .buttonStyle(PlainButtonStyle())
                .help("Обновить погоду")
            }

            Spacer(minLength: 2)

            // Large Temperature Display
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatTemp(weather.current.temperature))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                // Condition Icon
                Image(systemName: weather.current.symbolName)
                    .font(.system(size: 26, weight: .semibold))
                    .symbolRenderingMode(.multicolor)
                    .foregroundColor(weather.current.conditionColor)
                    .shadow(color: weather.current.conditionColor.opacity(0.35), radius: 6, y: 2)
            }

            // Condition Text
            Text(weather.current.conditionText)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)

            Spacer(minLength: 2)

            // High / Low & Feels Like Badges
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Макс: \(formatTemp(weather.current.highTemperature))")
                    Text("•")
                        .foregroundColor(.gray.opacity(0.6))
                    Text("Мин: \(formatTemp(weather.current.lowTemperature))")
                }
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundColor(.gray.opacity(0.85))

                Text("Ощущается как \(formatTemp(weather.current.apparentTemperature))")
                    .font(.system(size: 10, weight: .regular, design: .rounded))
                    .foregroundColor(.gray.opacity(0.75))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }

    // MARK: - Right Metrics Grid
    private func metricsGrid(weather: WeatherData) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                metricPill(
                    icon: "humidity.fill",
                    iconColor: Color(red: 0.35, green: 0.65, blue: 0.95),
                    title: "Влажность",
                    value: "\(weather.current.humidityPercent)%"
                )

                metricPill(
                    icon: "wind",
                    iconColor: Color(red: 0.45, green: 0.85, blue: 0.75),
                    title: "Ветер",
                    value: String(format: "%.1f м/с, %@", weather.current.windSpeedMS, WeatherConditionHelper.windDirectionText(degrees: weather.current.windDirection))
                )
            }

            HStack(spacing: 6) {
                metricPill(
                    icon: "gauge.with.needle.fill",
                    iconColor: Color(red: 0.95, green: 0.65, blue: 0.3),
                    title: "Давление",
                    value: "\(weather.current.pressureMmHg) мм"
                )

                metricPill(
                    icon: "sun.max.fill",
                    iconColor: Color.yellow,
                    title: "УФ-индекс",
                    value: "\(weather.current.uvIndex)"
                )
            }
        }
    }

    private func metricPill(icon: String, iconColor: Color, title: String, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(iconColor)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundColor(.gray)
                    .lineLimit(1)

                Text(value)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    // MARK: - Right Hourly Forecast Row
    private func hourlyForecastRow(hourly: [HourlyForecastItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Почасовой прогноз")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundColor(.gray)

                Spacer()

                if let source = weatherService.weather?.dataSource {
                    Text(source)
                        .font(.system(size: 9, weight: .regular, design: .rounded))
                        .foregroundColor(.gray.opacity(0.6))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(hourly.prefix(16).enumerated()), id: \.element.id) { index, item in
                        VStack(spacing: 3) {
                            Text(index == 0 ? "Сейчас" : item.hourText)
                                .font(.system(size: 9, weight: index == 0 ? .bold : .medium, design: .rounded))
                                .foregroundColor(index == 0 ? .white : .gray)

                            Image(systemName: item.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .symbolRenderingMode(.multicolor)
                                .foregroundColor(item.conditionColor)
                                .frame(height: 16)

                            Text(formatTemp(item.temperature))
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)

                            if item.precipitationChance > 15 {
                                Text("\(Int(round(item.precipitationChance)))%")
                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.4, green: 0.7, blue: 1.0))
                            } else {
                                Text(" ")
                                    .font(.system(size: 8))
                            }
                        }
                        .frame(width: 42)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(index == 0 ? Color.white.opacity(0.10) : Color.white.opacity(0.04))
                        )
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - Loading View
    private var loadingView: some View {
        HStack(spacing: 12) {
            VStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.9)
                Text("Загрузка погоды...")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.gray)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Error View
    private var errorView: some View {
        VStack(spacing: 6) {
            Image(systemName: "cloud.bolt.rain")
                .font(.system(size: 24))
                .foregroundColor(.orange)

            Text("Не удалось загрузить прогноз")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)

            Button("Повторить") {
                Task {
                    await weatherService.fetchWeather()
                }
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(BorderedButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formatTemp(_ temp: Double) -> String {
        let rounded = Int(round(temp))
        if rounded > 0 {
            return "+\(rounded)°"
        } else {
            return "\(rounded)°"
        }
    }
}
