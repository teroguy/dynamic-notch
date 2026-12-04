//
//  WeatherNotchView.swift
//  boringNotch
//
//  Full-tab Weather View for Boring Notch matching NotchNook Pro aesthetics.
//

import AppKit
import SwiftUI

public struct WeatherNotchView: View {
    @ObservedObject var weatherService = WeatherService.shared
    @State private var isRefreshing: Bool = false
    @State private var forecastMode: ForecastMode = .hourly

    private enum ForecastMode {
        case hourly
        case daily
    }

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
        .padding(.top, 6)
        .padding(.bottom, 7)
        .onAppear {
            Task {
                await weatherService.fetchWeatherIfNeeded()
            }
        }
    }

    // MARK: - Main Content
    @ViewBuilder
    private func contentView(weather: WeatherData) -> some View {
        VStack(spacing: 6) {
            // Top Row: Hero Card (Left) + 2x2 Metrics (Right)
            HStack(spacing: 6) {
                heroCard(weather: weather)
                    .frame(width: 215)

                metricsGrid(weather: weather)
                    .frame(maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)

            // Bottom Row: Full-width Forecast Card
            forecastCard(weather: weather)
                .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Top Hero Card
    private func heroCard(weather: WeatherData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // City Header with Location Pin and Refresh Button
            HStack(spacing: 4) {
                Image(systemName: "location.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(red: 0.35, green: 0.65, blue: 0.95))

                Text(weatherService.detectedCity.isEmpty ? weather.cityName : weatherService.detectedCity)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.6)) {
                        isRefreshing = true
                    }
                    Task {
                        await weatherService.fetchWeather(force: true)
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

            // Temp + Icon + Condition
            HStack(alignment: .center, spacing: 6) {
                Text(formatTemp(weather.current.temperature))
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Image(systemName: weather.current.symbolName)
                    .font(.system(size: 20, weight: .semibold))
                    .symbolRenderingMode(.multicolor)
                    .foregroundColor(weather.current.conditionColor)
                    .shadow(color: weather.current.conditionColor.opacity(0.3), radius: 5, y: 1)

                Text(weather.current.conditionText)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 0)
            }

            // High / Low & Feels like
            HStack(spacing: 5) {
                Text("Ощущ. \(formatTemp(weather.current.apparentTemperature))")
                    .foregroundColor(.gray.opacity(0.85))

                Text("•")
                    .foregroundColor(.gray.opacity(0.4))

                HStack(spacing: 3) {
                    Text("↑\(formatTemp(weather.current.highTemperature))")
                        .foregroundColor(.white.opacity(0.85))
                    Text("↓\(formatTemp(weather.current.lowTemperature))")
                        .foregroundColor(.gray.opacity(0.85))
                }
            }
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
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

    // MARK: - Full-width Forecast Card
    private func forecastCard(weather: WeatherData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // Header with Mode Toggle & Data Source
            HStack {
                HStack(spacing: 3) {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) { forecastMode = .hourly }
                    }) {
                        Text("По часам")
                            .font(.system(size: 9.5, weight: forecastMode == .hourly ? .bold : .medium, design: .rounded))
                            .foregroundColor(forecastMode == .hourly ? .white : .gray)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(forecastMode == .hourly ? Color.white.opacity(0.12) : Color.clear)
                            )
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) { forecastMode = .daily }
                    }) {
                        Text("На 10 дней")
                            .font(.system(size: 9.5, weight: forecastMode == .daily ? .bold : .medium, design: .rounded))
                            .foregroundColor(forecastMode == .daily ? .white : .gray)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule().fill(forecastMode == .daily ? Color.white.opacity(0.12) : Color.clear)
                            )
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                Spacer()

                if let source = weatherService.weather?.dataSource {
                    Text(source)
                        .font(.system(size: 8.5, weight: .regular, design: .rounded))
                        .foregroundColor(.gray.opacity(0.6))
                }
            }

            // Forecast Strip
            if forecastMode == .hourly {
                hourlyForecastRow(hourly: weather.hourly)
            } else {
                dailyForecastRow(daily: weather.daily)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - Hourly Row
    private func hourlyForecastRow(hourly: [HourlyForecastItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(hourly.prefix(16).enumerated()), id: \.element.id) { index, item in
                    VStack(spacing: 2) {
                        Text(index == 0 ? "Сейчас" : item.hourText)
                            .font(.system(size: 8.5, weight: index == 0 ? .bold : .medium, design: .rounded))
                            .foregroundColor(index == 0 ? .white : .gray)

                        Image(systemName: item.symbolName)
                            .font(.system(size: 13, weight: .semibold))
                            .symbolRenderingMode(.multicolor)
                            .foregroundColor(item.conditionColor)
                            .frame(height: 15)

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
                    .frame(width: 44)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(index == 0 ? Color.white.opacity(0.10) : Color.white.opacity(0.03))
                    )
                }
            }
            .background(HorizontalScrollWheelView())
        }
    }

    // MARK: - Daily Row
    private func dailyForecastRow(daily: [DailyForecastItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Array(daily.prefix(10).enumerated()), id: \.element.id) { index, item in
                    VStack(spacing: 2) {
                        Text(index == 0 ? "Сегодня" : item.dayName)
                            .font(.system(size: 8.5, weight: index == 0 ? .bold : .medium, design: .rounded))
                            .foregroundColor(index == 0 ? .white : .gray)

                        Image(systemName: item.symbolName)
                            .font(.system(size: 13, weight: .semibold))
                            .symbolRenderingMode(.multicolor)
                            .foregroundColor(item.conditionColor)
                            .frame(height: 15)

                        HStack(spacing: 2) {
                            Text(formatTemp(item.maxTemp))
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                            Text(formatTemp(item.minTemp))
                                .font(.system(size: 9, weight: .regular, design: .rounded))
                                .foregroundColor(.gray)
                        }

                        if item.precipitationChance > 15 {
                            Text("\(Int(round(item.precipitationChance)))%")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundColor(Color(red: 0.4, green: 0.7, blue: 1.0))
                        } else {
                            Text(" ")
                                .font(.system(size: 7.5))
                        }
                    }
                    .frame(width: 50)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(index == 0 ? Color.white.opacity(0.10) : Color.white.opacity(0.03))
                    )
                }
            }
            .background(HorizontalScrollWheelView())
        }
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
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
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

            if let error = weatherService.lastError {
                Text(error)
                    .font(.system(size: 9.5, design: .rounded))
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                if weatherService.isLocationDenied {
                    Button("Open Location Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(BorderedProminentButtonStyle())
                }

                Button("Retry") {
                    Task {
                        await weatherService.fetchWeather(force: true)
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(BorderedButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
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

// MARK: - Horizontal Mouse Wheel Support for Forecast Strip
private struct HorizontalScrollWheelView: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollWheelHelperNSView {
        ScrollWheelHelperNSView()
    }

    func updateNSView(_ nsView: ScrollWheelHelperNSView, context: Context) {}

    final class ScrollWheelHelperNSView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                setupMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        private func setupMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self = self,
                      let window = self.window,
                      event.window === window,
                      let scrollView = self.enclosingScrollView,
                      let documentView = scrollView.documentView
                else {
                    return event
                }

                // Check if cursor is inside the forecast card area
                let mouseInWindow = window.mouseLocationOutsideOfEventStream
                let mouseInScroll = scrollView.convert(mouseInWindow, from: nil)
                let activeRect = scrollView.bounds.insetBy(dx: -10, dy: -28)
                guard activeRect.contains(mouseInScroll) else {
                    return event
                }

                // Convert vertical mouse wheel scroll into horizontal scroll
                if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
                    let clipView = scrollView.contentView
                    let delta = event.hasPreciseScrollingDeltas
                        ? event.scrollingDeltaY
                        : event.scrollingDeltaY * 14.0

                    let maxOffsetX = max(0, documentView.frame.width - clipView.bounds.width)
                    var newOrigin = clipView.bounds.origin
                    newOrigin.x = min(max(0, newOrigin.x - delta), maxOffsetX)

                    clipView.scroll(to: newOrigin)
                    scrollView.reflectScrolledClipView(clipView)
                    return nil
                }

                return event
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }
}
