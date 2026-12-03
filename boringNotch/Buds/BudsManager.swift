//
//  BudsManager.swift
//  boringNotch
//
//  Adapted from vedatkilic/budsy (https://github.com/vedatkilic/budsy), MIT License.
//  Copyright (c) 2025 Vedat Kılıç
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.
//

import AppKit
import Combine
import CoreBluetooth
import Defaults
import Foundation
@preconcurrency import IOBluetooth

/// Samsung Galaxy Buds control channel (RFCOMM/SPP) and state.
///
/// Bluetooth permission is deliberately lazy: creating a `CBCentralManager`
/// immediately shows the system TCC prompt to every user, including people who
/// own AirPods. `startIfAuthorizedOrSaved()` only primes the manager when the
/// user already granted Bluetooth or has a saved Galaxy Buds address.
@MainActor
final class BudsManager: NSObject, ObservableObject {
    static let shared = BudsManager()

    // MARK: Published state
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var isUserInitiatedConnecting = false
    @Published private(set) var isScanning = false
    @Published private(set) var discoveredDevices: [DiscoveredDevice] = []
    @Published private(set) var connectedModel: BudsModel?
    @Published private(set) var connectedName: String?
    @Published private(set) var connectedAddress: String?
    @Published private(set) var status = BudsStatus()
    @Published private(set) var connectionError: String?
    @Published private(set) var bluetoothAuthorized = false
    @Published private(set) var bluetoothReady = false
    @Published private(set) var isFindingBuds = false
    @Published private(set) var isFitTestActive = false
    @Published var handedOffToPhone = false

    // MARK: Discovered / paired devices
    struct DiscoveredDevice: Identifiable, Equatable {
        let id: String
        let name: String
        let address: String
        let device: IOBluetoothDevice

        init(device: IOBluetoothDevice) {
            self.id = device.addressString ?? UUID().uuidString
            self.name = device.name ?? "Unknown"
            self.address = device.addressString ?? ""
            self.device = device
        }

        static func == (lhs: DiscoveredDevice, rhs: DiscoveredDevice) -> Bool {
            lhs.address == rhs.address && lhs.name == rhs.name
        }
    }

    struct PairedBudsDevice: Identifiable {
        let id: String
        let name: String
        let address: String
        let isConnected: Bool
    }

    // MARK: Private connection state
    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var receiveBuffer = Data()
    private var connectRetryCount = 0
    private let maxConnectRetries = 2
    private let attemptTimeout: TimeInterval = 35
    private let connectBudget: TimeInterval = 45
    private var connectDeadline = Date.distantPast
    private var connectGeneration = 0
    private var attemptSawLiveLink = false
    private var liveLinkFailures = 0
    private var lastLinkReset: Date?
    private let linkResetInterval: TimeInterval = 300
    private var preferFreshSDP = false
    private var connectedDevice: IOBluetoothDevice?
    private var inquiry: IOBluetoothDeviceInquiry?
    private var centralManager: CBCentralManager?
    private var pendingScan = false
    private var attemptTimeoutTask: Task<Void, Never>?

    private var autoConnectArmed = false
    private var connectNotification: IOBluetoothUserNotification?
    private var autoConnectShouldNotify = false
    private var suppressAutoConnect = false
    private var lastAutoAttempt: Date?
    private let autoConnectCooldown: TimeInterval = 15
    private var autoConnectTimer: AnyCancellable?
    private var silentConnect = false
    private var pendingConnectBanner = false
    private var pendingAudioSelection: String?
    /// Device/model of the attempt in flight, needed for fast-fail delegate callbacks.
    private var activeDevice: DiscoveredDevice?
    private var activeModel: BudsModel?
    /// Debounced auto-connect after a Bluetooth device-connected notification; the
    /// Samsung SPP service needs ~1-2 s to show up after the baseband link.
    private var pendingConnectTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    private override init() {
        super.init()
    }

    // MARK: - Lifecycle

    /// Called at launch. Does not touch CoreBluetooth unless the user already
    /// granted permission or has a saved Galaxy Buds device.
    func startIfAuthorizedOrSaved() {
        loadCustomEqualizer()
        // The timer/notification plumbing is armed whenever the integration is on;
        // `pollAutoConnect` itself honors the `budsAutoConnect` toggle live.
        autoConnectArmed = true
        if CBManager.authorization == .allowedAlways || Defaults[.budsSavedAddress] != nil {
            primeBluetoothPermission()
        }
    }

    /// Lazily creates the central manager; this is what triggers the TCC prompt.
    /// Only call from a user action (settings open, scan, connect, audio output
    /// selection) or from `startIfAuthorizedOrSaved` when already authorized.
    func primeBluetoothPermission() {
        guard centralManager == nil else { return }
        centralManager = CBCentralManager(delegate: self, queue: .main)
    }

    func shutdown() {
        stopTransientModes()
        stopAutoConnectTimer()
        removeWorkspaceObservers()
        stopScanning()
        connectNotification?.unregister()
        connectNotification = nil
        // Close only the SPP control channel on app quit. Dropping the baseband
        // link here would disconnect the user's earbuds and stop their audio;
        // `disconnect()` (explicit user action) still closes the full link.
        resetConnectionState(closeBaseband: false, cancelPendingConnect: true)
        centralManager?.delegate = nil
        centralManager = nil
        autoConnectArmed = false
        bluetoothReady = false
        bluetoothAuthorized = false
    }

    func disconnect() {
        stopTransientModes()
        resetConnectionState(closeBaseband: true, cancelPendingConnect: true)
        suppressAutoConnect = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.suppressAutoConnect = false
        }
    }

    /// Stops ringing / fit test when the notch closes, the tab changes, or the
    /// app quits. Buds left beeping in someone's ears are a safety issue.
    func stopTransientModes() {
        if isFindingBuds {
            isFindingBuds = false
            sendMessage(SppMessage(messageId: .findMyEarbudsStop))
        }
        if isFitTestActive {
            isFitTestActive = false
            sendMessage(SppMessage(messageId: .checkFitOfEarbuds, payload: Data([0])))
        }
    }

    func handOffToPhone() {
        handedOffToPhone = true
        resetConnectionState(closeBaseband: true, cancelPendingConnect: true)
    }

    func reclaimFromPhone() {
        handedOffToPhone = false
        suppressAutoConnect = false
        lastAutoAttempt = nil
        pollAutoConnect()
    }

    /// Tears down the RFCOMM session and derived metadata so Settings and retry timers
    /// never mistake a closed, sleeping, or handed-off channel for a live link.
    private func resetConnectionState(
        closeBaseband: Bool = false,
        bumpGeneration: Bool = true,
        cancelPendingConnect: Bool = false
    ) {
        if bumpGeneration {
            connectGeneration &+= 1
        }
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = nil
        if cancelPendingConnect {
            pendingConnectTask?.cancel()
            pendingConnectTask = nil
        }
        rfcommChannel?.close()
        rfcommChannel = nil
        if closeBaseband {
            connectedDevice?.closeConnection()
        }
        connectedDevice = nil
        activeDevice = nil
        activeModel = nil
        isConnected = false
        isConnecting = false
        isUserInitiatedConnecting = false
        silentConnect = false
        connectedModel = nil
        connectedName = nil
        connectedAddress = nil
        receiveBuffer = Data()
    }

    // MARK: - Auto connect

    private func armConnectNotifications() {
        registerWorkspaceObservers()
        if connectNotification == nil {
            connectNotification = IOBluetoothDevice.register(
                forConnectNotifications: self,
                selector: #selector(deviceDidConnect(_:device:))
            )
        }
        startAutoConnectTimer()
        attemptAutoConnect(notify: false)
    }

    private func registerWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.prepareForSleep() }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeAfterWake() }
        })
    }

    private func removeWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    /// A dead half-open RFCOMM channel after sleep/wake used to block the poll
    /// forever because `rfcommChannel != nil` read as "connected".
    private func prepareForSleep() {
        BudsDiagnosticsLog.shared.log("system will sleep: resetting the control channel")
        resetConnectionState(closeBaseband: false, cancelPendingConnect: true)
        preferFreshSDP = true
    }

    private func resumeAfterWake() {
        BudsDiagnosticsLog.shared.log("system did wake: reconnecting soon")
        if rfcommChannel != nil, rfcommChannel?.isOpen() != true {
            prepareForSleep()
        }
        preferFreshSDP = true
        lastAutoAttempt = Date().addingTimeInterval(4 - autoConnectCooldown)
    }

    private func startAutoConnectTimer() {
        guard autoConnectTimer == nil else { return }
        autoConnectTimer = Timer.publish(every: 2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.pollAutoConnect()
            }
    }

    private func stopAutoConnectTimer() {
        autoConnectTimer?.cancel()
        autoConnectTimer = nil
    }

    @objc nonisolated func deviceDidConnect(
        _ notification: IOBluetoothUserNotification!,
        device: IOBluetoothDevice!
    ) {
        guard let device else { return }
        let address = device.addressString
        let name = device.name ?? ""
        let saved = Defaults[.budsSavedAddress]
        Task { @MainActor [weak self] in
            guard let self, !self.isConnected else { return }
            guard Self.matchesSavedOrBuds(
                address: address, name: name, savedAddress: saved) else { return }

            // macOS reports the baseband link before Samsung exposes its SPP
            // service; connecting immediately loses the race. Debounce first and
            // let an explicit/in-flight attempt finish instead of dropping it.
            self.handedOffToPhone = false
            self.suppressAutoConnect = false
            self.pendingConnectTask?.cancel()
            self.pendingConnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled, !self.isConnected else { return }
                if self.isConnecting && self.silentConnect {
                    self.cancelInFlightConnect()
                }
                guard !self.isConnecting else { return }
                self.attemptAutoConnect(notify: true)
            }
        }
    }

    private nonisolated static func matchesSavedOrBuds(
        address: String?,
        name: String,
        savedAddress: String?
    ) -> Bool {
        if let savedAddress, !savedAddress.isEmpty, address == savedAddress {
            return true
        }
        return isGalaxyBudsName(name)
    }

    /// Aborts a silent in-flight attempt without surfacing an error, so an explicit
    /// reconnect or an audio-route change can dial immediately.
    private func cancelInFlightConnect() {
        resetConnectionState(closeBaseband: false, bumpGeneration: true, cancelPendingConnect: false)
    }

    /// CoreAudio noticed Galaxy Buds audio (route/default output) come back.
    /// This is the most reliable reconnect trigger after a case cycle or sleep.
    func handleAudioDeviceAppeared(deviceName: String, isDefaultOutput: Bool) {
        guard Defaults[.enableGalaxyBudsIntegration] else { return }
        BudsDiagnosticsLog.shared.log(
            "audio device appeared: \(deviceName), default=\(isDefaultOutput)")

        if isDefaultOutput {
            handedOffToPhone = false
            suppressAutoConnect = false
        }

        if !bluetoothReady {
            // A Galaxy Buds output selected in Control Center is an explicit user
            // action, so priming Bluetooth here is allowed by the lazy-permission rule.
            primeBluetoothPermission()
        }

        guard !isConnected else { return }

        if isConnecting && silentConnect {
            cancelInFlightConnect()
            pendingConnectTask?.cancel()
            pendingConnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled, !self.isConnected else { return }
                self.pollAutoConnect(force: true)
            }
        } else if !isConnecting {
            pendingConnectTask?.cancel()
            pendingConnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled, !self.isConnected else { return }
                self.pollAutoConnect(force: true)
            }
        }
    }

    func pollAutoConnect(force: Bool = false) {
        if !isConnecting, let ch = rfcommChannel, !ch.isOpen() {
            resetConnectionState(closeBaseband: false, bumpGeneration: false, cancelPendingConnect: false)
            preferFreshSDP = true
        }

        guard autoConnectArmed, bluetoothReady, Defaults[.budsAutoConnect],
              !isConnected, rfcommChannel == nil, !isConnecting,
              !suppressAutoConnect, !handedOffToPhone else { return }
        if !force, let last = lastAutoAttempt,
           Date().timeIntervalSince(last) < autoConnectCooldown { return }
        guard let device = preferredPairedBuds() else { return }

        lastAutoAttempt = Date()
        autoConnectShouldNotify = true
        connect(
            to: DiscoveredDevice(device: device),
            model: resolveModel(for: device),
            silent: true
        )
    }

    private func attemptAutoConnect(notify: Bool) {
        guard bluetoothReady, !isConnected, rfcommChannel == nil, !isConnecting,
              !suppressAutoConnect, !handedOffToPhone else { return }
        guard let device = preferredPairedBuds() else { return }
        lastAutoAttempt = Date()
        autoConnectShouldNotify = notify
        connect(
            to: DiscoveredDevice(device: device),
            model: resolveModel(for: device),
            silent: true
        )
    }

    private func preferredPairedBuds() -> IOBluetoothDevice? {
        guard bluetoothReady,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]
        else { return nil }

        // A saved address wins even when the user renamed the buds, so the name
        // filter must not run before this lookup.
        if let saved = Defaults[.budsSavedAddress],
           let match = paired.first(where: { $0.addressString == saved }) {
            return match
        }

        let buds = paired.filter { Self.isGalaxyBudsName($0.name ?? "") }
        return buds.first(where: { $0.isConnected() }) ?? buds.first
    }

    private func resolveModel(for device: IOBluetoothDevice) -> BudsModel {
        if let detected = BudsModel.detect(from: device.name ?? "") {
            return detected
        }
        if let raw = Defaults[.budsSavedModelRaw], let saved = BudsModel(rawValue: raw) {
            return saved
        }
        return .buds4Pro
    }

    // MARK: - Paired devices & audio-output integration

    func pairedDevices(includeAll: Bool = false) -> [PairedBudsDevice] {
        guard bluetoothReady,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]
        else { return [] }

        return paired.compactMap { device in
            let name = device.name ?? ""
            guard includeAll || Self.isGalaxyBudsName(name) else { return nil }
            return PairedBudsDevice(
                id: device.addressString ?? UUID().uuidString,
                name: name,
                address: device.addressString ?? "",
                isConnected: device.isConnected()
            )
        }
    }

    @discardableResult
    func connectToPairedBuds() -> Bool {
        guard let device = preferredPairedBuds() else { return false }
        connect(
            to: DiscoveredDevice(device: device),
            model: resolveModel(for: device)
        )
        return true
    }

    @discardableResult
    func connectToPairedDevice(address: String, model: BudsModel) -> Bool {
        guard bluetoothReady,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              let device = paired.first(where: { $0.addressString == address })
        else { return false }
        connect(to: DiscoveredDevice(device: device), model: model)
        return true
    }

    /// Called when the user selects a Galaxy Buds output device in the notch.
    func connectFromAudioSelection(_ deviceName: String) {
        guard Defaults[.enableGalaxyBudsIntegration] else { return }
        guard BudsModel.detect(from: deviceName) != nil else { return }

        handedOffToPhone = false
        suppressAutoConnect = false
        if isConnecting && silentConnect {
            cancelInFlightConnect()
        }

        primeBluetoothPermission()
        guard bluetoothReady else {
            pendingAudioSelection = deviceName
            return
        }

        let model = BudsModel.detect(from: deviceName)
        // Include custom-renamed devices: the saved address/model still lets us
        // match a pair whose Bluetooth name no longer contains "Buds".
        let paired = pairedDevices(includeAll: true)
        let savedAddress = Defaults[.budsSavedAddress]
        let match = paired.first(where: { $0.name == deviceName })
            ?? paired.first(where: { savedAddress != nil && $0.address == savedAddress })
            ?? paired.first(where: { model != nil && BudsModel.detect(from: $0.name) == model })
            ?? paired.first(where: { $0.isConnected })
        if let match {
            _ = connectToPairedDevice(
                address: match.address,
                model: model ?? BudsModel.detect(from: match.name) ?? .buds4Pro
            )
        }
    }

    // MARK: - Scanning

    func startScanning() {
        primeBluetoothPermission()
        isScanning = true
        discoveredDevices = []
        connectionError = nil
        if bluetoothReady {
            performScan()
        } else {
            pendingScan = true
        }
    }

    func stopScanning() {
        inquiry?.stop()
        inquiry = nil
        isScanning = false
        pendingScan = false
    }

    private func performScan() {
        let inq = IOBluetoothDeviceInquiry(delegate: self)
        inq?.updateNewDeviceNames = true
        inq?.searchType = kIOBluetoothDeviceSearchClassic.rawValue
        inquiry = inq
        inq?.start()

        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            for device in paired where Self.isGalaxyBudsName(device.name ?? "") {
                let discovered = DiscoveredDevice(device: device)
                if !discoveredDevices.contains(where: { $0.address == discovered.address }) {
                    discoveredDevices.append(discovered)
                }
            }
        }
    }

    // MARK: - Connect

    func connect(to device: DiscoveredDevice, model: BudsModel, silent: Bool = false) {
        if isConnecting {
            if silentConnect && !silent {
                cancelInFlightConnect()
            } else {
                if !silent {
                    silentConnect = false
                    isUserInitiatedConnecting = true
                }
                return
            }
        }

        isConnecting = true
        isUserInitiatedConnecting = !silent
        silentConnect = silent
        activeDevice = device
        activeModel = model
        if !silent { connectionError = nil }
        connectedModel = model
        connectedName = device.name
        connectedAddress = device.address
        connectedDevice = device.device
        if !silent {
            Defaults[.budsSavedAddress] = device.address
            Defaults[.budsSavedModelRaw] = model.rawValue
        }

        connectRetryCount = 0
        liveLinkFailures = 0
        connectDeadline = Date().addingTimeInterval(connectBudget)
        connectGeneration &+= 1
        BudsDiagnosticsLog.shared.log(
            "connect: \(device.name) [\(device.address)] as \(model.rawValue), silent=\(silent)")
        attemptConnection(device: device, model: model)
    }

    private func attemptConnection(device: DiscoveredDevice, model: BudsModel) {
        let target = device.device
        let uuidStrings = model.serviceUUIDCandidates
        let generation = connectGeneration
        let useCachedSDP = connectRetryCount == 0 && !preferFreshSDP
        BudsDiagnosticsLog.shared.log(
            "attempt \(connectRetryCount + 1)/\(maxConnectRetries + 1) cachedSDP=\(useCachedSDP)")
        startAttemptTimeout(device: device, model: model, generation: generation)

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let (channelId, linkUp) = self.resolveChannel(
                target: target, uuidStrings: uuidStrings, useCache: useCachedSDP)
            await MainActor.run {
                guard self.isConnecting, self.connectGeneration == generation else { return }
                self.attemptSawLiveLink = linkUp
                if let channelId {
                    self.connectViaRFCOMM(
                        device: device, model: model,
                        channelId: channelId, generation: generation)
                } else {
                    self.handleConnectFailure(device: device, model: model)
                }
            }
        }
    }

    private func startAttemptTimeout(
        device: DiscoveredDevice, model: BudsModel, generation: Int
    ) {
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.attemptTimeout))
            guard !Task.isCancelled, self.isConnecting, !self.isConnected,
                  self.connectGeneration == generation else { return }
            BudsDiagnosticsLog.shared.log("attempt timed out after \(Int(self.attemptTimeout))s")
            self.handleConnectFailure(device: device, model: model)
        }
    }

    private func handleConnectFailure(device: DiscoveredDevice, model: BudsModel) {
        guard isConnecting else { return }
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = nil
        connectGeneration &+= 1
        rfcommChannel?.close()
        rfcommChannel = nil
        connectRetryCount += 1
        if attemptSawLiveLink { liveLinkFailures += 1 }
        attemptSawLiveLink = false

        if connectRetryCount <= maxConnectRetries, Date() < connectDeadline {
            let generation = connectGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .seconds(self.connectRetryCount))
                guard self.isConnecting, self.connectGeneration == generation else { return }
                self.attemptConnection(device: device, model: model)
            }
            return
        }

        BudsDiagnosticsLog.shared.log("connect failed after \(connectRetryCount) attempt(s)")
        if !silentConnect,
           liveLinkFailures == connectRetryCount,
           lastLinkReset.map({ Date().timeIntervalSince($0) >= linkResetInterval }) ?? true {
            resetStuckLink(device: device, model: model)
            return
        }
        failConnect("Не удалось подключиться после нескольких попыток. Проверьте, что наушники не подключены к другому устройству.")
    }

    private func resetStuckLink(device: DiscoveredDevice, model: BudsModel) {
        BudsDiagnosticsLog.shared.log("dropping a stuck live link to rebuild it")
        lastLinkReset = Date()
        preferFreshSDP = true
        device.device.closeConnection()
        let generation = connectGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.isConnecting, self.connectGeneration == generation else { return }
            self.connectRetryCount = 0
            self.liveLinkFailures = 0
            self.connectDeadline = Date().addingTimeInterval(self.connectBudget)
            self.attemptConnection(device: device, model: model)
        }
    }

    private nonisolated func resolveChannel(
        target: IOBluetoothDevice,
        uuidStrings: [String],
        useCache: Bool
    ) -> (channel: BluetoothRFCOMMChannelID?, linkUp: Bool) {
        var linkUp = target.isConnected()
        if !linkUp {
            let started = Date()
            let result = target.openConnection()
            linkUp = result == kIOReturnSuccess && Date().timeIntervalSince(started) < 1
            BudsDiagnosticsLog.shared.log(String(
                format: "openConnection 0x%08x in %.1fs",
                UInt32(bitPattern: result),
                Date().timeIntervalSince(started)))
        }

        let uuids: [(string: String, uuid: IOBluetoothSDPUUID)] = uuidStrings.map { string in
            let bytes = Self.uuidStringToBytes(string)
            return (string, IOBluetoothSDPUUID(bytes: bytes, length: bytes.count))
        }

        if useCache, let match = firstChannel(on: target, uuids: uuids) {
            BudsDiagnosticsLog.shared.log("SPP cached: \(match.string) -> rfcomm \(match.channel)")
            return (match.channel, linkUp)
        }
        _ = target.performSDPQuery(nil)
        for _ in 0..<40 {
            Thread.sleep(forTimeInterval: 0.2)
            if let match = firstChannel(on: target, uuids: uuids) {
                BudsDiagnosticsLog.shared.log("SPP found: \(match.string) -> rfcomm \(match.channel)")
                return (match.channel, linkUp)
            }
        }
        BudsDiagnosticsLog.shared.log("no SPP record for known UUIDs")
        return (nil, linkUp)
    }

    private nonisolated func firstChannel(
        on target: IOBluetoothDevice,
        uuids: [(string: String, uuid: IOBluetoothSDPUUID)]
    ) -> (string: String, channel: BluetoothRFCOMMChannelID)? {
        for candidate in uuids {
            if let channel = Self.rfcommChannel(on: target, uuid: candidate.uuid) {
                return (candidate.string, channel)
            }
        }
        return nil
    }

    private nonisolated static func rfcommChannel(
        on target: IOBluetoothDevice,
        uuid: IOBluetoothSDPUUID
    ) -> BluetoothRFCOMMChannelID? {
        guard let record = target.getServiceRecord(for: uuid) else { return nil }
        var channelId: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelId) == kIOReturnSuccess else { return nil }
        return channelId
    }

    private func connectViaRFCOMM(
        device: DiscoveredDevice,
        model: BudsModel,
        channelId: BluetoothRFCOMMChannelID,
        generation: Int
    ) {
        var channel: IOBluetoothRFCOMMChannel?
        let openStatus = device.device.openRFCOMMChannelAsync(
            &channel,
            withChannelID: channelId,
            delegate: self
        )
        rfcommChannel = channel
        connectedDevice = device.device

        if openStatus != kIOReturnSuccess && channel == nil {
            BudsDiagnosticsLog.shared.log("rfcomm open async failed immediately (\(openStatus))")
            handleConnectFailure(device: device, model: model)
            return
        }

        Task { @MainActor [weak self] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.connectGeneration == generation else { return }
                if self.isConnected { return }
                if self.rfcommChannel?.isOpen() == true {
                    self.markConnected()
                    return
                }
            }
            guard let self, self.connectGeneration == generation, self.isConnecting else { return }
            BudsDiagnosticsLog.shared.log("rfcomm channel never opened")
            self.handleConnectFailure(device: device, model: model)
        }
    }

    private func markConnected() {
        guard !isConnected, rfcommChannel != nil else { return }
        attemptTimeoutTask?.cancel()
        attemptTimeoutTask = nil
        isConnecting = false
        isUserInitiatedConnecting = false
        silentConnect = false
        activeDevice = nil
        activeModel = nil
        preferFreshSDP = false
        isConnected = true
        connectionError = nil
        if let connectedAddress {
            Defaults[.budsSavedAddress] = connectedAddress
        }
        if let connectedModel {
            Defaults[.budsSavedModelRaw] = connectedModel.rawValue
        }
        BudsDiagnosticsLog.shared.log(
            "connected as \(connectedModel?.rawValue ?? "?") mtu \(channelMtu)")

        stopScanning()
        sendInitialHandshake()
        requestAboutInfo()
        if connectedModel?.supportsCustomEqualizer == true {
            requestPresetCurves()
        }
        if connectedModel?.supportsSeamlessConnection == true {
            setSeamlessConnection(true)
        }
        pendingConnectBanner = Defaults[.budsShowConnectNotification]
        if autoConnectShouldNotify {
            autoConnectShouldNotify = false
        }
    }

    private func failConnect(_ message: String) {
        let wasSilent = silentConnect
        resetConnectionState(closeBaseband: false, bumpGeneration: false, cancelPendingConnect: false)
        if !wasSilent { connectionError = message }
    }

    private var channelMtu: Int { Int(rfcommChannel?.getMTU() ?? 0) }

    // MARK: - Handshake

    private func sendInitialHandshake() {
        sendMessage(SppMessage(messageId: .resp, payload: Data([0])))
        sendMessage(SppMessage(messageId: .managerInfo, payload: Data([1, 1, 0, 1])))

        let calendar = Calendar.current
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date())
        let tz = TimeZone.current.secondsFromGMT() / 3600
        var payload = Data()
        let year = UInt16(components.year ?? 2024)
        payload.append(UInt8(year & 0xFF))
        payload.append(UInt8(year >> 8))
        payload.append(UInt8(components.month ?? 1))
        payload.append(UInt8(components.day ?? 1))
        payload.append(UInt8(components.hour ?? 0))
        payload.append(UInt8(components.minute ?? 0))
        payload.append(UInt8(components.second ?? 0))
        payload.append(UInt8(bitPattern: Int8(clamping: tz)))
        sendMessage(SppMessage(messageId: .updateTime, payload: payload))

        sendMessage(SppMessage(messageId: .debugGetAllData))
        sendMessage(SppMessage(messageId: .debugSerialNumber))
        if connectedModel?.supportsCustomEqualizer == true {
            sendMessage(SppMessage(messageId: .customEqualizeRecv))
        }
    }

    // MARK: - Send

    func sendMessage(_ message: SppMessage) {
        guard let channel = rfcommChannel else { return }
        let encoded = message.encode(legacy: connectedModel?.usesLegacyProtocol ?? false)
        let limit = max(1, channelMtu)
        var offset = 0
        while offset < encoded.count {
            let size = min(limit, encoded.count - offset)
            var chunk = [UInt8](encoded[offset..<(offset + size)])
            _ = channel.writeSync(&chunk, length: UInt16(size))
            offset += size
        }
    }

    private func updateStatus(_ mutate: (inout BudsStatus) -> Void) {
        var copy = status
        mutate(&copy)
        status = copy
        maybeShowConnectBanner()
    }

    private func maybeShowConnectBanner() {
        guard pendingConnectBanner else { return }
        guard status.batteryLeft > 0 || status.batteryRight > 0 else { return }
        pendingConnectBanner = false
        guard Defaults[.budsShowConnectNotification] else { return }
        BoringViewCoordinator.shared.toggleExpandingView(status: true, type: .buds)
    }

    // MARK: - Controls

    func setNoiseControl(_ mode: NoiseControlMode) {
        sendMessage(SppMessage(messageId: .noiseControls, payload: Data([UInt8(mode.rawValue)])))
        var copy = status
        copy.noiseControlMode = mode
        status = copy
    }

    func setAmbientSound(enabled: Bool) {
        sendMessage(SppMessage(messageId: .setAmbientMode, payload: Data([enabled ? 1 : 0])))
    }

    func setAmbientVolume(_ volume: Int) {
        sendMessage(SppMessage(messageId: .ambientVolume, payload: Data([UInt8(volume)])))
        var copy = status
        copy.ambientSoundVolume = volume
        status = copy
    }

    func setAncLevel(_ level: Int) {
        let count = connectedModel?.ancLevelCount ?? 2
        let clamped = max(0, min(count - 1, level))
        sendMessage(SppMessage(messageId: .noiseReductionLevel, payload: Data([UInt8(clamped)])))
        var copy = status
        copy.ancLevel = clamped
        status = copy
    }

    func setNoiseControlWithOneEarbud(_ enabled: Bool) {
        sendMessage(SppMessage(messageId: .setAncWithOneEarbud, payload: Data([enabled ? 1 : 0])))
        var copy = status
        copy.ncWithOneEarbud = enabled
        status = copy
    }

    func setCustomAmbient(enabled: Bool, left: Int, right: Int, tone: Int) {
        let payload = Data([enabled ? 1 : 0, UInt8(left), UInt8(right), UInt8(tone)])
        sendMessage(SppMessage(messageId: .customizeAmbientSound, payload: payload))
        var copy = status
        copy.ambientCustomEnabled = enabled
        copy.ambientCustomLeft = left
        copy.ambientCustomRight = right
        copy.ambientTone = tone
        status = copy
    }

    func setDetectConversations(_ enabled: Bool) {
        sendMessage(SppMessage(messageId: .setDetectConversations, payload: Data([enabled ? 1 : 0])))
        var copy = status
        copy.detectConversations = enabled
        status = copy
    }

    func setDetectConversationsDuration(_ duration: Int) {
        sendMessage(SppMessage(
            messageId: .setDetectConversationsDuration, payload: Data([UInt8(duration)])))
        var copy = status
        copy.detectConversationsDuration = duration
        status = copy
    }

    func setSidetone(_ enabled: Bool) {
        sendMessage(SppMessage(messageId: .setSidetone, payload: Data([enabled ? 1 : 0])))
        var copy = status
        copy.sidetone = enabled
        status = copy
    }

    func setAmbientDuringCalls(_ enabled: Bool) {
        sendMessage(SppMessage(messageId: .setCallPathControl, payload: Data([enabled ? 0 : 1])))
        var copy = status
        copy.ambientDuringCalls = enabled
        status = copy
    }

    func setSeamlessConnection(_ enabled: Bool) {
        sendMessage(SppMessage(
            messageId: .setSeamlessConnection, payload: Data([enabled ? 0 : 1])))
        var copy = status
        copy.seamlessConnectionEnabled = enabled
        status = copy
    }

    func setTouchpadLock(_ locked: Bool) {
        let value: UInt8 = locked ? 0 : 1
        sendMessage(SppMessage(
            messageId: .lockTouchpad,
            payload: Data([UInt8](repeating: value, count: 7))))
        var copy = status
        copy.touchpadLocked = locked
        status = copy
    }

    func setTouchHoldActions(left: TouchHoldAction, right: TouchHoldAction) {
        sendMessage(SppMessage(
            messageId: .setTouchpadOption,
            payload: Data([UInt8(left.rawValue), UInt8(right.rawValue)])))
        var copy = status
        copy.touchHoldLeft = left
        copy.touchHoldRight = right
        status = copy
    }

    func setNoiseControlCycle(left: NoiseControlCycle, right: NoiseControlCycle) {
        sendMessage(SppMessage(
            messageId: .setTouchAndHoldNoiseControls,
            payload: Data([UInt8(left.rawValue), UInt8(right.rawValue)])))
        var copy = status
        copy.noiseCycleLeft = left
        copy.noiseCycleRight = right
        status = copy
    }

    func setEqualizer(_ preset: EqualizerPreset) {
        if preset == .custom {
            setCustomEqualizer(bands: status.customEqualizerBands)
            return
        }
        sendMessage(SppMessage(
            messageId: .equalizer, payload: Data([UInt8(preset.rawValue)])))
        var copy = status
        copy.equalizerPreset = preset
        copy.customEqualizerEnabled = false
        status = copy
    }

    func setCustomEqualizer(bands: [Int]) {
        let clamped = (0..<9).map { index in
            Int8(max(-10, min(10, bands.indices.contains(index) ? bands[index] : 0)))
        }
        var payload = Data([9])
        for band in clamped {
            payload.append(UInt8(bitPattern: band))
        }
        sendMessage(SppMessage(messageId: .customEqualize, payload: payload))
        sendMessage(SppMessage(messageId: .equalizer, payload: Data([7])))

        let intBands = clamped.map { Int($0) }
        var copy = status
        copy.customEqualizerBands = intBands
        copy.customEqualizerEnabled = true
        copy.equalizerPreset = .custom
        status = copy
        Defaults[.budsCustomEqBands] = intBands
    }

    func setCustomEqualizerBand(_ index: Int, value: Int) {
        var bands = status.customEqualizerBands
        guard bands.indices.contains(index) else { return }
        bands[index] = max(-10, min(10, value))
        setCustomEqualizer(bands: bands)
    }

    func requestPresetCurves() {
        sendMessage(SppMessage(messageId: .customEqualizeRecv))
    }

    func requestStatusUpdate() {
        sendMessage(SppMessage(messageId: .extendedStatusUpdated))
    }

    func requestAboutInfo() {
        sendMessage(SppMessage(messageId: .debugGetAllData))
        sendMessage(SppMessage(messageId: .debugSerialNumber))
    }

    func findMyBuds(start: Bool) {
        if start {
            let worn = status.isLeftWearing || status.isRightWearing
            sendMessage(SppMessage(
                messageId: worn ? .findMyEarbudsOnWearingStart : .findMyEarbudsStart))
            isFindingBuds = true
        } else {
            sendMessage(SppMessage(messageId: .findMyEarbudsStop))
            isFindingBuds = false
        }
    }

    func setMuteEarbud(left: Bool, right: Bool) {
        sendMessage(SppMessage(
            messageId: .muteEarbud, payload: Data([left ? 1 : 0, right ? 1 : 0])))
    }

    func setFitTest(active: Bool) {
        if active {
            var copy = status
            copy.fitLeft = .unknown
            copy.fitRight = .unknown
            status = copy
        }
        sendMessage(SppMessage(
            messageId: .checkFitOfEarbuds, payload: Data([active ? 1 : 0])))
        isFitTestActive = active
    }

    // MARK: - Receive

    private func handleReceivedData(_ data: Data) {
        receiveBuffer.append(data)
        while let message = extractMessage() {
            handleMessage(message)
        }
    }

    private func extractMessage() -> SppMessage? {
        while receiveBuffer.count >= 5 {
            let base = receiveBuffer.startIndex
            let preamble = receiveBuffer[base]

            let size: Int
            switch preamble {
            case 0xFE:
                size = Int(receiveBuffer[base + 2])
            case 0xFD, 0xFC:
                let header = Int(receiveBuffer[base + 1]) | (Int(receiveBuffer[base + 2]) << 8)
                size = header & 0x3FF
            default:
                receiveBuffer.removeFirst()
                continue
            }

            let frameLength = size + 4
            guard frameLength >= 5 else {
                // Consume corrupted zero-size preamble instead of wedging the stream.
                receiveBuffer.removeFirst()
                continue
            }
            guard receiveBuffer.count >= frameLength else { return nil }

            let frame = Data(receiveBuffer[base..<(base + frameLength)])
            let message = SppMessage.decode(frame)
            receiveBuffer = Data(receiveBuffer[(base + frameLength)...])
            if let message {
                return message
            }
        }
        return nil
    }

    private func handleMessage(_ message: SppMessage) {
        switch message.messageId {
        case .extendedStatusUpdated:
            parseExtendedStatusUpdate(message.payload)
            sendMessage(SppMessage(
                messageId: .resp,
                payload: Data([message.messageId.rawValue, 0])))
        case .statusUpdated:
            parseStatusUpdate(message.payload)
        case .noiseControlsUpdate:
            if !message.payload.isEmpty,
               let mode = NoiseControlMode(rawValue: Int(message.payload[0])) {
                var copy = status
                copy.noiseControlMode = mode
                status = copy
            }
        case .debugGetAllData:
            parseGetAllData(message.payload)
        case .debugSerialNumber:
            parseSerialNumber(message.payload)
        case .checkFitResult:
            parseFitResult(message.payload)
        case .customEqualizeRecv:
            parseCustomEqualizerData(message.payload)
        default:
            break
        }
    }

    private func parseStatusUpdate(_ payload: Data) {
        var copy = status
        if connectedModel?.usesLegacyProtocol == true {
            guard payload.count >= 3 else { return }
            copy.batteryLeft = Int(payload[1])
            copy.batteryRight = Int(payload[2])
        } else {
            guard payload.count >= 3 else { return }
            copy.batteryLeft = Int(payload[1])
            copy.batteryRight = Int(payload[2])
            if payload.count > 5 { applyPlacement(payload[5], to: &copy) }
            if payload.count > 6 { copy.batteryCase = Int(payload[6]) }
        }
        status = copy
        maybeShowConnectBanner()
    }

    private func applyPlacement(_ byte: UInt8, to status: inout BudsStatus) {
        status.placementLeft = BudsStatus.Placement(rawValue: Int(byte >> 4)) ?? .unknown
        status.placementRight = BudsStatus.Placement(rawValue: Int(byte & 0x0F)) ?? .unknown
        status.isLeftWearing = status.placementLeft == .wearing
        status.isRightWearing = status.placementRight == .wearing
        status.isLeftCharging = status.placementLeft.isInCase
        status.isRightCharging = status.placementRight.isInCase
    }

    private func parseExtendedStatusUpdate(_ payload: Data) {
        var copy = status
        if connectedModel?.usesLegacyProtocol == true {
            parseLegacyExtendedStatus(payload, into: &copy)
        } else {
            parseModernExtendedStatus(payload, into: &copy)
        }
        status = copy
        maybeShowConnectBanner()
    }

    private func parseLegacyExtendedStatus(_ payload: Data, into status: inout BudsStatus) {
        guard payload.count >= 13 else { return }
        status.batteryLeft = Int(payload[2])
        status.batteryRight = Int(payload[3])
        status.isCoupled = payload[4] != 0
        status.mainConnection = BudsStatus.MainConnection(rawValue: Int(payload[5])) ?? .right

        let wearing = payload[6]
        status.isLeftWearing = (wearing & 0x01) != 0
        status.isRightWearing = (wearing & 0x10) != 0
        status.ambientSoundEnabled = payload[7] != 0
        status.ambientVoiceFocus = payload[8] != 0
        status.ambientSoundVolume = Int(payload[9])

        if payload[10] != 0 {
            status.equalizerPreset = EqualizerPreset(rawValue: Int(payload[11])) ?? .off
        } else {
            status.equalizerPreset = .off
        }
        status.touchpadLocked = (payload[12] & 0x0F) != 0
    }

    private func parseModernExtendedStatus(_ payload: Data, into status: inout BudsStatus) {
        guard payload.count >= 14 else { return }
        status.batteryLeft = Int(payload[2])
        status.batteryRight = Int(payload[3])
        status.isCoupled = payload[4] != 0
        status.mainConnection = BudsStatus.MainConnection(rawValue: Int(payload[5])) ?? .right
        applyPlacement(payload[6], to: &status)
        status.batteryCase = Int(payload[7])

        let eqMode = Int(payload[9])
        if eqMode == 7 {
            status.equalizerPreset = .custom
            status.customEqualizerEnabled = true
        } else {
            status.equalizerPreset = EqualizerPreset(rawValue: eqMode) ?? .off
            status.customEqualizerEnabled = false
        }
        status.noiseControlMode = NoiseControlMode(rawValue: Int(payload[12])) ?? .off

        if payload.count >= 16 {
            status.deviceColor = BudsStatus.DeviceColor(rawValue: Int(payload[14])) ?? .black
        }
        if payload.count > 19 {
            status.seamlessConnectionEnabled = (payload[19] == 0)
        }
        parseSoundAndAncDetails(payload, into: &status)
    }

    private func parseSoundAndAncDetails(_ payload: Data, into status: inout BudsStatus) {
        func byte(_ index: Int) -> Int? {
            payload.count > index ? Int(payload[index]) : nil
        }

        if let value = byte(10) { status.touchpadLocked = (value & 0x80) == 0 }
        if let value = byte(11) {
            if let left = TouchHoldAction(rawValue: (value >> 4) & 0x0F) {
                status.touchHoldLeft = left
            }
            if let right = TouchHoldAction(rawValue: value & 0x0F) {
                status.touchHoldRight = right
            }
        }
        if let value = byte(21) {
            status.noiseCycleRight = cycle(
                amb: value & 1 != 0, off: value & 4 != 0, anc: value & 8 != 0)
            status.noiseCycleLeft = cycle(
                amb: value & 16 != 0, off: value & 64 != 0, anc: value & 128 != 0)
        }
        if let value = byte(23) { status.ambientSoundVolume = value }
        if let value = byte(24) {
            BudsDiagnosticsLog.shared.log("ANC strength: device reports step \(value)")
            status.ancLevel = value
        }
        if let value = byte(26) { status.detectConversations = value == 1 }
        if let value = byte(27) { status.detectConversationsDuration = min(value, 2) }
        if let value = byte(32) { status.ncWithOneEarbud = value == 1 }
        if let value = byte(33) { status.ambientCustomEnabled = value == 1 }
        if let value = byte(34) {
            status.ambientCustomLeft = (value >> 4) & 0x0F
            status.ambientCustomRight = value & 0x0F
        }
        if let value = byte(35) { status.ambientTone = value }
        if let value = byte(36) { status.sidetone = value == 1 }
        if let value = byte(37) { status.ambientDuringCalls = value == 0 }
    }

    private func cycle(amb: Bool, off: Bool, anc: Bool) -> NoiseControlCycle {
        if anc && off { return .ancOff }
        if amb && off { return .ambientOff }
        return .ancAmbient
    }

    private func parseGetAllData(_ payload: Data) {
        if let version = Self.firmwareBuildName(in: payload) {
            var copy = status
            copy.softwareVersion = version
            status = copy
        }
    }

    nonisolated static func firmwareBuildName(in payload: Data) -> String? {
        let text = String(payload.map { byte -> Character in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : " "
        })
        guard let range = text.range(
            of: "[A-Z][0-9]{3}[A-Z0-9]{8}",
            options: .regularExpression
        ) else { return nil }
        return String(text[range])
    }

    private func parseSerialNumber(_ payload: Data) {
        guard payload.count >= 22 else { return }
        func ascii(_ range: Range<Int>) -> String {
            let slice = payload[
                (payload.startIndex + range.lowerBound)..<(payload.startIndex + range.upperBound)]
            return String(decoding: slice.filter { $0 != 0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
        }
        var copy = status
        copy.serialLeft = ascii(0..<11)
        copy.serialRight = ascii(11..<22)
        status = copy
    }

    private func parseFitResult(_ payload: Data) {
        guard payload.count >= 2 else { return }
        var copy = status
        copy.fitLeft = BudsStatus.FitResult(rawValue: Int(payload[0])) ?? .unknown
        copy.fitRight = BudsStatus.FitResult(rawValue: Int(payload[1])) ?? .unknown
        status = copy
    }

    private func parseCustomEqualizerData(_ payload: Data) {
        guard payload.count >= 2 else { return }
        let presetCount = Int(payload[0])
        let bandCount = Int(payload[1])
        guard bandCount > 0, presetCount >= 1 else { return }

        var curves: [[Int]] = [Array(repeating: 0, count: bandCount)]
        for preset in 1..<presetCount {
            let base = 2 + (preset - 1) * bandCount
            guard base + bandCount <= payload.count else { break }
            curves.append((0..<bandCount).map {
                Int(Int8(bitPattern: payload[base + $0]))
            })
        }

        var copy = status
        if !curves.isEmpty { copy.presetEqualizerCurves = curves }

        let customStart = 2 + (presetCount - 1) * bandCount
        guard customStart + bandCount <= payload.count else {
            status = copy
            return
        }
        let custom = (0..<bandCount).map {
            Int(Int8(bitPattern: payload[customStart + $0]))
        }
        if !custom.allSatisfy({ $0 == 0 }) && copy.customEqualizerBands.allSatisfy({ $0 == 0 }) {
            copy.customEqualizerBands = (0..<9).map {
                custom.indices.contains($0) ? custom[$0] : 0
            }
        }
        status = copy
    }

    // MARK: - Custom EQ persistence

    private func loadCustomEqualizer() {
        let saved = Defaults[.budsCustomEqBands]
        guard saved.count == 9 else { return }
        var copy = status
        copy.customEqualizerBands = saved.map { max(-10, min(10, $0)) }
        status = copy
    }

    // MARK: - Helpers

    nonisolated static func isGalaxyBudsName(_ name: String) -> Bool {
        name.lowercased().contains("buds")
            || name.lowercased().contains("galaxy buds")
    }

    private nonisolated static func uuidStringToBytes(_ uuidString: String) -> [UInt8] {
        let hex = uuidString.replacingOccurrences(of: "-", with: "")
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            if let byte = UInt8(hex[index..<next], radix: 16) {
                bytes.append(byte)
            }
            index = next
        }
        return bytes
    }
}

// MARK: - CBCentralManagerDelegate

extension BudsManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            BudsDiagnosticsLog.shared.log("CoreBluetooth state: \(state.rawValue)")
            switch state {
            case .poweredOn:
                self.bluetoothReady = true
                self.bluetoothAuthorized = true
                self.connectionError = nil
                if self.pendingScan {
                    self.pendingScan = false
                    self.performScan()
                }
                if let pending = self.pendingAudioSelection {
                    self.pendingAudioSelection = nil
                    self.connectFromAudioSelection(pending)
                }
                if self.autoConnectArmed {
                    self.armConnectNotifications()
                }
            case .unauthorized:
                self.bluetoothReady = false
                self.bluetoothAuthorized = false
                self.isScanning = false
                self.pendingScan = false
                self.connectionError = "Нет разрешения Bluetooth. Включите его в System Settings → Privacy & Security → Bluetooth."
            case .poweredOff:
                self.bluetoothReady = false
                self.bluetoothAuthorized = false
                self.isScanning = false
                self.connectionError = "Bluetooth выключен. Включите его в System Settings."
            default:
                self.bluetoothReady = false
            }
        }
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension BudsManager: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelOpenComplete(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        status error: IOReturn
    ) {
        Task { @MainActor in
            if error == kIOReturnSuccess || rfcommChannel?.isOpen() == true {
                self.rfcommChannel = rfcommChannel
                self.markConnected()
            } else if self.isConnecting, let dev = self.activeDevice, let mod = self.activeModel {
                BudsDiagnosticsLog.shared.log("rfcomm open failed with status \(error)")
                self.handleConnectFailure(device: dev, model: mod)
            }
        }
    }

    nonisolated func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        let receivedData = Data(bytes: dataPointer, count: dataLength)
        Task { @MainActor in
            self.handleReceivedData(receivedData)
        }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        BudsDiagnosticsLog.shared.log("rfcomm channel closed")
        Task { @MainActor in
            self.resetConnectionState(closeBaseband: false, bumpGeneration: true, cancelPendingConnect: false)
            self.preferFreshSDP = true
            self.stopTransientModes()
            self.lastAutoAttempt = Date().addingTimeInterval(3 - self.autoConnectCooldown)
        }
    }
}

// MARK: - IOBluetoothDeviceInquiryDelegate

extension BudsManager: IOBluetoothDeviceInquiryDelegate {
    nonisolated func deviceInquiryDeviceFound(
        _ sender: IOBluetoothDeviceInquiry!,
        device: IOBluetoothDevice!
    ) {
        guard let device else { return }
        guard Self.isGalaxyBudsName(device.name ?? "") else { return }
        let discovered = DiscoveredDevice(device: device)
        Task { @MainActor in
            if !self.discoveredDevices.contains(where: { $0.address == discovered.address }) {
                self.discoveredDevices.append(discovered)
            }
        }
    }

    nonisolated func deviceInquiryComplete(
        _ sender: IOBluetoothDeviceInquiry!,
        error: IOReturn,
        aborted: Bool
    ) {
        Task { @MainActor in
            self.isScanning = false
        }
    }
}
