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
        .frame(maxWidth: .infinity)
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
        HStack(alignment: .top, spacing: 10) {
            // Left Hero Card
            heroCard(weather: weather)
                .frame(width: 185)

            // Right Column: 2x2 Metrics + Hourly Forecast
            VStack(spacing: 5) {
                metricsGrid(weather: weather)
                hourlyForecastCard(hourly: weather.hourly)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: 108)
    }

    // MARK: - Left Hero Card
    private func heroCard(weather: WeatherData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // City Header with Pin & Refresh
            HStack(spacing: 4) {
                Image(systemName: "location.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(red: 0.35, green: 0.65, blue: 0.95))

                Text(weatherService.detectedCity.isEmpty ? weather.cityName : weatherService.detectedCity)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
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

            Spacer(minLength: 0)

            // Temp + Icon
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(formatTemp(weather.current.temperature))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Image(systemName: weather.current.symbolName)
                    .font(.system(size: 22, weight: .semibold))
                    .symbolRenderingMode(.multicolor)
                    .foregroundColor(weather.current.conditionColor)
                    .shadow(color: weather.current.conditionColor.opacity(0.3), radius: 5, y: 1)
            }

            // Condition Text
            Text(weather.current.conditionText)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)

            Spacer(minLength: 0)

            // High / Low & Feels like
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    Text("↑\(formatTemp(weather.current.highTemperature))")
                        .foregroundColor(.white.opacity(0.85))
                    Text("↓\(formatTemp(weather.current.lowTemperature))")
                        .foregroundColor(.gray.opacity(0.85))
                }

                Text("•")
                    .foregroundColor(.gray.opacity(0.4))

                Text("Ощущ. \(formatTemp(weather.current.apparentTemperature))")
                    .foregroundColor(.gray.opacity(0.85))
            }
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }

    // MARK: - Metrics Grid (2x2)
    private func metricsGrid(weather: WeatherData) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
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

            HStack(spacing: 4) {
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
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(iconColor)
                .frame(width: 13)

            VStack(alignment: .leading, spacing: 0.5) {
                Text(title)
                    .font(.system(size: 8.5, weight: .medium, design: .rounded))
                    .foregroundColor(.gray)
                    .lineLimit(1)

                Text(value)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    // MARK: - Hourly Forecast Card
    private func hourlyForecastCard(hourly: [HourlyForecastItem]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Почасовой прогноз")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundColor(.gray)

                Spacer()

                if let source = weatherService.weather?.dataSource {
                    Text(source)
                        .font(.system(size: 8.5, weight: .regular, design: .rounded))
                        .foregroundColor(.gray.opacity(0.55))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(hourly.prefix(12).enumerated()), id: \.element.id) { index, item in
                        VStack(spacing: 1.5) {
                            Text(index == 0 ? "Сейчас" : item.hourText)
                                .font(.system(size: 8.5, weight: index == 0 ? .bold : .medium, design: .rounded))
                                .foregroundColor(index == 0 ? .white : .gray)

                            Image(systemName: item.symbolName)
                                .font(.system(size: 12, weight: .semibold))
                                .symbolRenderingMode(.multicolor)
                                .foregroundColor(item.conditionColor)
                                .frame(height: 13)

                            Text(formatTemp(item.temperature))
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)

                            if item.precipitationChance > 15 {
                                Text("\(Int(round(item.precipitationChance)))%")
                                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.4, green: 0.7, blue: 1.0))
                            } else {
                                Text(" ")
                                    .font(.system(size: 7.5))
                            }
                        }
                        .frame(width: 42)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(index == 0 ? Color.white.opacity(0.10) : Color.white.opacity(0.03))
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
        .frame(height: 108)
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
        .frame(height: 108)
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
