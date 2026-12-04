//
//  MouseSettingsView.swift
//  boringNotch
//
//  Settings tab for mouse enhancements: smooth scroll, linear scroll and
//  disabling pointer acceleration.
//

import ApplicationServices
import Defaults
import SwiftUI
import UniformTypeIdentifiers

private struct ExcludedAppInfo {
    let name: String
    let icon: NSImage?
}

struct MouseSettingsView: View {
    @Default(.mouseInvertScrollVertical) private var invertVertical
    @Default(.mouseInvertScrollHorizontal) private var invertHorizontal
    @Default(.mouseSmoothScrollEnabled) private var smoothEnabled
    @Default(.mouseSmoothScrollStep) private var smoothStep
    @Default(.mouseSmoothScrollResponse) private var smoothResponse
    @Default(.mouseSmoothScrollCoast) private var smoothCoast
    @Default(.mouseLinearScrollEnabled) private var linearEnabled
    @Default(.mouseLinearScrollLines) private var linearLines
    @Default(.mouseDisableAcceleration) private var disableAcceleration
    @Default(.mouseAutoExcludeGames) private var autoExcludeGames
    @Default(.mouseExcludedApps) private var excludedApps

    @State private var accessibilityAuthorized = AXIsProcessTrusted()
    /// Resolved names/icons, filled on appear and when the list changes. Resolving them
    /// in `body` performed `NSWorkspace`/`Bundle`/`FileManager` work on every redraw.
    @State private var appInfoCache: [String: ExcludedAppInfo] = [:]

    var body: some View {
        Form {
            if (invertVertical || invertHorizontal || smoothEnabled || linearEnabled) && !accessibilityAuthorized {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Для перехвата прокрутки мыши нужен доступ к Универсальному доступу.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button("Запросить доступ") {
                                XPCHelperClient.shared.requestAccessibilityAuthorization()
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Открыть Системные настройки") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                featureRow(
                    title: "Инвертировать прокрутку мыши",
                    subtitle: "Инвертирует направление колёсика мыши. Трекпад и Magic Mouse не меняются.",
                    isOn: $invertVertical
                )
                if invertVertical || invertHorizontal {
                    Toggle("Инвертировать горизонтальную прокрутку", isOn: $invertHorizontal)
                        .toggleStyle(.switch)
                }
            }

            Section {
                featureRow(
                    title: "Плавная прокрутка",
                    subtitle: "Плавная анимированная прокрутка мышью. Трекпад и Magic Mouse не меняются.",
                    isOn: $smoothEnabled
                )
                if smoothEnabled {
                    sliderRow(title: "Шаг прокрутки",
                              value: $smoothStep,
                              range: ScrollWheelMath.stepRange,
                              display: "\(smoothStep) px")
                    sliderRow(title: "Отзывчивость",
                              value: $smoothResponse,
                              range: ScrollWheelMath.responseRange,
                              display: "\(smoothResponse)%")
                    sliderRow(title: "Инерция",
                              value: $smoothCoast,
                              range: ScrollWheelMath.coastRange,
                              display: "\(smoothCoast)%")
                    HStack {
                        Spacer()
                        Button("Сбросить") {
                            smoothStep = ScrollWheelMath.defaultStep
                            smoothResponse = ScrollWheelMath.defaultResponse
                            smoothCoast = ScrollWheelMath.defaultCoast
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section {
                featureRow(
                    title: "Линейная прокрутка",
                    subtitle: "Каждый щелчок колёсика мыши прокручивает одно и то же расстояние независимо от скорости вращения. Трекпад не меняется.",
                    isOn: $linearEnabled
                )
                if linearEnabled {
                    sliderRow(title: "Строк за щелчок",
                              value: $linearLines,
                              range: ScrollWheelMath.linesPerNotchRange,
                              display: "\(linearLines)")
                }
            }

            Section {
                featureRow(
                    title: "Отключить ускорение мыши",
                    subtitle: "Отключает ускорение указателя для подключённых мышей. Прежняя настройка вернётся после выключения функции или выхода из Boring Notch. Трекпад не меняется.",
                    isOn: $disableAcceleration
                )
            }

            Section {
                featureRow(
                    title: "Автоматически отключать в играх",
                    subtitle: "Не перехватывает и не инвертирует колёсико мыши в War Thunder, играх Steam и других играх, которые сами инвертируют прокрутку.",
                    isOn: $autoExcludeGames
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Исключения приложений")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button("Добавить приложение…") {
                            pickApplicationToExclude()
                        }
                        .controlSize(.small)
                    }

                    if excludedApps.isEmpty {
                        Text("Список исключений пуст")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(excludedApps, id: \.self) { identifier in
                            excludedAppRow(identifier: identifier)
                        }
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Исключения")
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Мышь")
        .onAppear {
            accessibilityAuthorized = AXIsProcessTrusted()
            refreshAppInfoCache()
            XPCHelperClient.shared.startMonitoringAccessibilityAuthorization()
        }
        .onChange(of: excludedApps) { _, _ in
            refreshAppInfoCache()
        }
        .onDisappear {
            XPCHelperClient.shared.stopMonitoringAccessibilityAuthorization()
        }
        .onReceive(NotificationCenter.default.publisher(for: .accessibilityAuthorizationChanged)) { notification in
            if let granted = notification.userInfo?["granted"] as? Bool {
                accessibilityAuthorized = granted
            }
        }
    }

    private func featureRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 40)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.large)
        }
    }

    private func sliderRow(title: String, value: Binding<Int>, range: ClosedRange<Int>, display: String) -> some View {
        HStack {
            Text(title)
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            )
            Text(display)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
    }

    private func excludedAppRow(identifier: String) -> some View {
        let info = appInfoCache[identifier] ?? ExcludedAppInfo(name: identifier, icon: nil)
        return HStack(spacing: 10) {
            if let icon = info.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "app.fill")
                    .frame(width: 22, height: 22)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name)
                    .font(.body)
                if info.name.lowercased() != identifier.lowercased() {
                    Text(identifier)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                excludedApps.removeAll { $0.caseInsensitiveCompare(identifier) == .orderedSame }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Удалить из исключений")
        }
        .padding(.vertical, 2)
    }

    private func refreshAppInfoCache() {
        var cache: [String: ExcludedAppInfo] = [:]
        for identifier in excludedApps {
            let resolved = resolveAppInfo(for: identifier)
            cache[identifier] = ExcludedAppInfo(name: resolved.name, icon: resolved.icon)
        }
        appInfoCache = cache
    }

    private func resolveAppInfo(for identifier: String) -> (name: String, icon: NSImage?) {
        if identifier.hasPrefix("/") {
            let url = URL(fileURLWithPath: identifier)
            let name = FileManager.default.displayName(atPath: url.path)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            return (name, icon)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            let bundle = Bundle(url: url)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? FileManager.default.displayName(atPath: url.path)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            return (name, icon)
        }
        if identifier.lowercased().contains("warthunderdl") {
            return ("War Thunder Launcher", nil)
        }
        if identifier.lowercased().contains("warthunder") {
            return ("War Thunder", nil)
        }
        return (identifier, nil)
    }

    private func pickApplicationToExclude() {
        let panel = NSOpenPanel()
        panel.title = "Выберите приложение для исключения"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }

        var current = excludedApps
        for url in panel.urls {
            let id = Bundle(url: url)?.bundleIdentifier ?? url.path
            if !current.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
                current.append(id)
            }
        }
        excludedApps = current
    }
}
