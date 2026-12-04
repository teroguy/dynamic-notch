//
//  BudsSettingsView.swift
//  boringNotch
//
//  Galaxy Buds settings tab: connection, paired-device picker, diagnostics.
//

import AppKit
import Defaults
import SwiftUI

struct BudsSettingsView: View {
    @ObservedObject var manager = BudsManager.shared

    @Default(.enableGalaxyBudsIntegration) var enabled
    @Default(.budsAutoConnect) var autoConnect
    @Default(.budsShowConnectNotification) var showConnectNotification

    @State private var selectedModel: BudsModel = .buds4Pro
    @State private var showAllPaired = false
    @State private var pairedDevices: [BudsManager.PairedBudsDevice] = []
    @State private var statusMessage: String?
    @State private var equalizerBands: [Int] = Array(repeating: 0, count: 9)
    @State private var muteLeft = false
    @State private var muteRight = false
    @State private var confirmFindInEar = false

    private let bandLabels = ["63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    var body: some View {
        Form {
            Section(header: Text("Основные настройки")) {
                Toggle("Включить управление Galaxy Buds", isOn: $enabled)
                Toggle("Автоматически подключаться по Bluetooth", isOn: $autoConnect)
                    .disabled(!enabled)
                Toggle("Уведомление в закрытой чёлке при подключении", isOn: $showConnectNotification)
                    .disabled(!enabled)
            }

            Section(header: Text("Подключение")) {
                if !manager.bluetoothAuthorized {
                    BluetoothPermissionBanner()
                }

                if manager.isConnected, let model = manager.connectedModel {
                    connectedCard(model: model)
                } else {
                    if manager.handedOffToPhone {
                        HStack(spacing: 8) {
                            Image(systemName: "iphone")
                                .foregroundColor(.orange)
                            Text("Наушники переданы на телефон")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Button("Вернуть на Mac") {
                                manager.reclaimFromPhone()
                            }
                            .font(.system(size: 11))
                        }
                        .padding(.vertical, 2)
                    }
                    connectionPicker
                }

                if let error = manager.connectionError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }
            }

            if manager.isConnected, let model = manager.connectedModel {
                equalizerSection(model: model)
                soundAncSection(model: model)
                touchControlsSection(model: model)
                findAndFitSection(model: model)
            }

            Section(header: Text("Диагностика")) {
                Button("Скопировать лог Bluetooth") {
                    let summary = manager.connectedName.map {
                        "Device: \($0) [\(manager.connectedAddress ?? "?")]"
                    } ?? "Device: not connected"
                    let report = BudsDiagnosticsLog.shared.export(deviceSummary: summary)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    statusMessage = "Лог скопирован в буфер обмена."
                }
                Button("Сбросить сохранённое устройство", role: .destructive) {
                    manager.disconnect()
                    Defaults[.budsSavedAddress] = nil
                    Defaults[.budsSavedModelRaw] = nil
                    pairedDevices = []
                    statusMessage = "Сохранённое устройство сброшено."
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            manager.primeBluetoothPermission()
            if let raw = Defaults[.budsSavedModelRaw],
               let saved = BudsModel(rawValue: raw) {
                selectedModel = saved
            }
            refreshPairedDevices()
            syncEqualizerBands()
            if manager.isConnected {
                manager.requestStatusUpdate()
            }
        }
        .onDisappear {
            manager.stopTransientModes()
            manager.stopScanning()
            muteLeft = false
            muteRight = false
        }
        .onChange(of: manager.isFindingBuds) { _, finding in
            if !finding {
                muteLeft = false
                muteRight = false
            }
        }
        .onChange(of: manager.status.customEqualizerBands) { _, _ in
            syncEqualizerBands()
        }
        .onChange(of: manager.status.equalizerPreset) { _, _ in
            syncEqualizerBands()
        }
        .onChange(of: manager.bluetoothReady) { _, _ in
            refreshPairedDevices()
        }
        .onChange(of: manager.discoveredDevices) { _, _ in
            refreshPairedDevices()
        }
        .onChange(of: showAllPaired) { _, _ in
            refreshPairedDevices()
        }
        .onChange(of: manager.isConnected) { _, connected in
            if connected { refreshPairedDevices() }
        }
    }

    private func refreshPairedDevices() {
        pairedDevices = manager.pairedDevices(includeAll: showAllPaired)
    }

    // MARK: - Connected

    private func connectedCard(model: BudsModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: model.iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.effectiveAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.connectedName ?? model.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(model.rawValue) · FW \(manager.status.softwareVersion.isEmpty ? "—" : manager.status.softwareVersion)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Отключить", role: .destructive) {
                    manager.disconnect()
                }
            }

            BudsBatteryLine(
                status: manager.status,
                showsCase: model.supportsCaseBattery,
                compact: false
            )

            HStack(spacing: 8) {
                Button("Передать на телефон") {
                    manager.handOffToPhone()
                }
                if manager.handedOffToPhone {
                    Button("Вернуть на Mac") {
                        manager.reclaimFromPhone()
                    }
                }
            }
            .font(.system(size: 11))
        }
        .padding(.vertical, 4)
    }

    // MARK: - Picker

    private var connectionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !manager.bluetoothReady {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6)
                    Text("Ожидание Bluetooth… Разрешите доступ в System Settings → Privacy & Security → Bluetooth.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }

            Picker("Модель", selection: $selectedModel) {
                ForEach(BudsModel.allCases) { model in
                    Text(model.rawValue).tag(model)
                }
            }

            Toggle("Показать все сопряжённые устройства", isOn: $showAllPaired)

            if pairedDevices.isEmpty && manager.discoveredDevices.isEmpty {
                Text(manager.isScanning ? "Поиск наушников…" : "Сопряжённые Galaxy Buds не найдены.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else {
                ForEach(pairedDevices) { device in
                    HStack(spacing: 8) {
                        Image(systemName: "airpodspro")
                            .foregroundColor(device.isConnected ? .green : .gray)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name)
                                .font(.system(size: 12, weight: .medium))
                            Text(device.address)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if device.isConnected, manager.isConnected {
                            Text("Connected")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.green)
                        } else {
                            // Audio may be connected while the SPP control channel is
                            // not; keep the connect action available in that case.
                            Button("Connect") {
                                let model = BudsModel.detect(from: device.name) ?? selectedModel
                                Defaults[.budsSavedModelRaw] = model.rawValue
                                if !manager.connectToPairedDevice(address: device.address, model: model) {
                                    statusMessage = "Не удалось начать подключение. Разрешите Bluetooth и повторите."
                                }
                            }
                            .font(.system(size: 11))
                        }
                    }
                }

                ForEach(manager.discoveredDevices) { device in
                    if !pairedDevices.contains(where: { $0.address == device.address }) {
                        HStack(spacing: 8) {
                            Image(systemName: "airpodspro")
                                .foregroundColor(.gray)
                            Text(device.name)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Button("Connect") {
                                let model = BudsModel.detect(from: device.name) ?? selectedModel
                                Defaults[.budsSavedModelRaw] = model.rawValue
                                manager.connect(to: device, model: model)
                            }
                            .font(.system(size: 11))
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Button(manager.isScanning ? "Остановить поиск" : "Сканировать") {
                    if manager.isScanning {
                        manager.stopScanning()
                    } else {
                        manager.startScanning()
                    }
                }
                .disabled(!manager.bluetoothReady)

                if !pairedDevices.isEmpty {
                    Button("Подключить выбранные") {
                        _ = manager.connectToPairedBuds()
                    }
                }
            }
            .font(.system(size: 11))
        }
        .padding(.vertical, 4)
    }

    // MARK: - Equalizer

    private func equalizerSection(model: BudsModel) -> some View {
        let status = manager.status
        return Section(header: Text("Эквалайзер")) {
            Picker("Пресет", selection: Binding(
                get: { status.equalizerPreset },
                set: {
                    manager.setEqualizer($0)
                    syncEqualizerBands()
                }
            )) {
                ForEach(EqualizerPreset.allCases.filter {
                    $0 != .custom || model.supportsCustomEqualizer
                }) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            if model.supportsCustomEqualizer {
                VStack(alignment: .leading, spacing: 6) {
                    if status.equalizerPreset == .custom {
                        Text("Тяните столбцы · отправка по отпусканию")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    equalizerGraph(model: model)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func equalizerGraph(model: BudsModel) -> some View {
        GeometryReader { geo in
            let spacing: CGFloat = 10
            let barWidth: CGFloat = 18
            let trackHeight = max(32, geo.size.height - 16)
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(0..<9, id: \.self) { index in
                    VStack(spacing: 3) {
                        ZStack(alignment: .center) {
                            Capsule()
                                .fill(Color.primary.opacity(0.1))
                                .frame(width: barWidth, height: trackHeight)
                            Capsule()
                                .fill(
                                    manager.status.equalizerPreset == .custom
                                        ? Color.effectiveAccent.opacity(0.9)
                                        : Color.secondary.opacity(0.35)
                                )
                                .frame(
                                    width: barWidth,
                                    height: max(2, fillHeight(index, total: trackHeight))
                                )
                                .frame(maxHeight: trackHeight, alignment: .center)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .gesture(equalizerDrag(index: index, totalHeight: trackHeight, model: model))

                        Text(bandLabels[index])
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: 100)
    }

    private func fillHeight(_ index: Int, total: CGFloat) -> CGFloat {
        let value = CGFloat(displayedBands.indices.contains(index) ? displayedBands[index] : 0)
        let fraction = (value + 10) / 20
        return total * max(0.04, fraction)
    }

    private var displayedBands: [Int] {
        let status = manager.status
        if status.equalizerPreset == .custom {
            return equalizerBands
        }
        let curves = status.presetEqualizerCurves
        let index = status.equalizerPreset.rawValue
        if curves.indices.contains(index), curves[index].count >= 9 {
            return curves[index]
        }
        return Array(repeating: 0, count: 9)
    }

    private func equalizerDrag(index: Int, totalHeight: CGFloat, model: BudsModel) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard manager.status.equalizerPreset == .custom,
                      model.supportsCustomEqualizer else { return }
                let fraction = 1 - max(0, min(1, value.location.y / max(totalHeight, 1)))
                let gain = Int(round(fraction * 20)) - 10
                if equalizerBands.indices.contains(index) {
                    equalizerBands[index] = max(-10, min(10, gain))
                }
            }
            .onEnded { _ in
                guard manager.status.equalizerPreset == .custom,
                      model.supportsCustomEqualizer else { return }
                manager.setCustomEqualizer(bands: equalizerBands)
            }
    }

    private func syncEqualizerBands() {
        equalizerBands = manager.status.customEqualizerBands
    }

    // MARK: - Sound & ANC

    private func soundAncSection(model: BudsModel) -> some View {
        let status = manager.status
        return Section(header: Text("Звук и ANC")) {
            if model.supportsANC {
                HStack {
                    Text("Режим шумоподавления")
                    Spacer()
                    BudsListenModePicker(compact: false)
                        .frame(maxWidth: 320)
                }
            }

            if status.noiseControlMode == .anc, model.supportsAncStrength {
                HStack {
                    Text("Сила ANC")
                    Spacer()
                    BudsAncStrengthStepper(
                        count: model.ancLevelCount,
                        compact: false
                    )
                    .frame(width: 140)
                }
            }

            if model.supportsANC {
                Toggle("NC с одним наушником", isOn: Binding(
                    get: { status.ncWithOneEarbud },
                    set: { manager.setNoiseControlWithOneEarbud($0) }
                ))
            }

            if model.supportsDetectConversations {
                Toggle("Определение диалогов", isOn: Binding(
                    get: { status.detectConversations },
                    set: { manager.setDetectConversations($0) }
                ))
                if status.detectConversations {
                    Picker("Длительность", selection: Binding(
                        get: { status.detectConversationsDuration },
                        set: { manager.setDetectConversationsDuration($0) }
                    )) {
                        Text("5с").tag(0)
                        Text("10с").tag(1)
                        Text("15с").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }

            Toggle("Свой голос при звонке (Sidetone)", isOn: Binding(
                get: { status.sidetone },
                set: { manager.setSidetone($0) }
            ))
            Toggle("Фоновый звук при звонке", isOn: Binding(
                get: { status.ambientDuringCalls },
                set: { manager.setAmbientDuringCalls($0) }
            ))

            if status.ambientSoundEnabled || status.noiseControlMode == .ambient {
                HStack {
                    Text("Громкость прозрачности")
                    Spacer()
                    BudsAmbientVolumeBar(compact: false)
                        .frame(width: 200)
                }
                Toggle("Свой баланс Ambient", isOn: Binding(
                    get: { status.ambientCustomEnabled },
                    set: {
                        manager.setCustomAmbient(
                            enabled: $0,
                            left: status.ambientCustomLeft,
                            right: status.ambientCustomRight,
                            tone: status.ambientTone
                        )
                    }
                ))
                if status.ambientCustomEnabled {
                    Picker("Баланс L/R", selection: Binding(
                        get: { status.ambientCustomLeft },
                        set: {
                            manager.setCustomAmbient(
                                enabled: true,
                                left: $0,
                                right: status.ambientCustomRight,
                                tone: status.ambientTone
                            )
                        }
                    )) {
                        Text("L").tag(0)
                        Text("=").tag(1)
                        Text("R").tag(2)
                    }
                    .pickerStyle(.segmented)

                    Picker("Тон", selection: Binding(
                        get: { status.ambientTone },
                        set: {
                            manager.setCustomAmbient(
                                enabled: true,
                                left: status.ambientCustomLeft,
                                right: status.ambientCustomRight,
                                tone: $0
                            )
                        }
                    )) {
                        Text("Низ").tag(0)
                        Text("Сред").tag(1)
                        Text("Верх").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    // MARK: - Touch Controls

    private func touchControlsSection(model: BudsModel) -> some View {
        let status = manager.status
        return Section(header: Text("Управление касаниями")) {
            Picker("Удержание L", selection: Binding(
                get: { status.touchHoldLeft },
                set: { manager.setTouchHoldActions(left: $0, right: status.touchHoldRight) }
            )) {
                ForEach(TouchHoldAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }
            Picker("Удержание R", selection: Binding(
                get: { status.touchHoldRight },
                set: { manager.setTouchHoldActions(left: status.touchHoldLeft, right: $0) }
            )) {
                ForEach(TouchHoldAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }

            if status.touchHoldLeft == .noiseControl || status.touchHoldRight == .noiseControl {
                Picker("Цикл L", selection: Binding(
                    get: { status.noiseCycleLeft },
                    set: { manager.setNoiseControlCycle(left: $0, right: status.noiseCycleRight) }
                )) {
                    ForEach(NoiseControlCycle.allCases) { cycle in
                        Text(cycle.displayName).tag(cycle)
                    }
                }
                Picker("Цикл R", selection: Binding(
                    get: { status.noiseCycleRight },
                    set: { manager.setNoiseControlCycle(left: status.noiseCycleLeft, right: $0) }
                )) {
                    ForEach(NoiseControlCycle.allCases) { cycle in
                        Text(cycle.displayName).tag(cycle)
                    }
                }
            }

            Toggle("Блокировка сенсорной панели", isOn: Binding(
                get: { status.touchpadLocked },
                set: { manager.setTouchpadLock($0) }
            ))

            if model.supportsSeamlessConnection {
                Toggle("Seamless Connection (Multipoint)", isOn: Binding(
                    get: { status.seamlessConnectionEnabled },
                    set: { manager.setSeamlessConnection($0) }
                ))
            }
        }
    }

    // MARK: - Find & Fit

    private func findAndFitSection(model: BudsModel) -> some View {
        let status = manager.status
        return Section(header: Text("Поиск и тест прилегания")) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Поиск наушников")
                    if status.isLeftWearing || status.isRightWearing {
                        Text("Наушники сейчас в ушах")
                            .font(.system(size: 11))
                            .foregroundColor(.orange)
                    }
                }
                Spacer()
                Button(manager.isFindingBuds ? String(localized: "Stop") : (confirmFindInEar ? String(localized: "In ears? Click again") : String(localized: "Play sound"))) {
                    if manager.isFindingBuds {
                        confirmFindInEar = false
                        manager.findMyBuds(start: false)
                    } else if (status.isLeftWearing || status.isRightWearing), !confirmFindInEar {
                        // The earbuds are in someone's ears: require a second click,
                        // matching the compact player card.
                        confirmFindInEar = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            confirmFindInEar = false
                        }
                    } else {
                        confirmFindInEar = false
                        manager.findMyBuds(start: true)
                    }
                }
                .tint(manager.isFindingBuds ? .red : (confirmFindInEar ? .orange : .accentColor))
            }

            if manager.isFindingBuds {
                Toggle("Заглушить левый (L)", isOn: $muteLeft)
                    .onChange(of: muteLeft) { _, _ in
                        manager.setMuteEarbud(left: muteLeft, right: muteRight)
                    }
                Toggle("Заглушить правый (R)", isOn: $muteRight)
                    .onChange(of: muteRight) { _, _ in
                        manager.setMuteEarbud(left: muteLeft, right: muteRight)
                    }
            }

            if model.supportsAdaptiveANC {
                HStack {
                    Text("Тест прилегания")
                    Spacer()
                    if manager.isFitTestActive {
                        fitChip("L", status.fitLeft)
                        fitChip("R", status.fitRight)
                    }
                    Button(manager.isFitTestActive ? "Остановить" : "Начать") {
                        manager.setFitTest(active: !manager.isFitTestActive)
                    }
                }
            }

            HStack {
                Text("Прошивка и серийные номера")
                Spacer()
                Text("FW \(status.softwareVersion.isEmpty ? "—" : status.softwareVersion) · L \(status.serialLeft.isEmpty ? "—" : status.serialLeft) / R \(status.serialRight.isEmpty ? "—" : status.serialRight)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func fitChip(_ side: String, _ result: BudsStatus.FitResult) -> some View {
        Text("\(side): \(result.displayName)")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(fitColor(result))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(fitColor(result).opacity(0.15)))
    }

    private func fitColor(_ result: BudsStatus.FitResult) -> Color {
        switch result {
        case .good: .green
        case .bad: .orange
        case .failed: .red
        case .unknown: .gray
        }
    }
}

// MARK: - Permission banner

private struct BluetoothPermissionBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "bluetooth")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Нет доступа к Bluetooth")
                    .font(.system(size: 12, weight: .semibold))
                Text("Разрешите Boring Notch использовать Bluetooth в настройках приватности.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Открыть настройки") {
                if let url = URL(
                    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
                ) {
                    NSWorkspace.shared.open(url)
                }
            }
            .font(.system(size: 11))
        }
        .padding(.vertical, 2)
    }
}
