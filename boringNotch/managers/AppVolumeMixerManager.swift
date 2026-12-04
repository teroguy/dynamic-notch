//
//  AppVolumeMixerManager.swift
//  boringNotch
//
//  Created in NotchNook Pro style.
//  Manages per-application volume sliders (VolumePills) for applications that output audio.
//
//  macOS 14.2+ routes each app through a private CoreAudio Process Tap
//  (see CoreAudioTap/ProcessVolumeTapEngine.swift), so every audio-producing app can
//  be attenuated without touching the system volume. Below 14.2 only Apple Music and
//  Spotify remain controllable through AppleScript.
//

import AppKit
import Combine
import CoreAudio
import Darwin
import Foundation
import SwiftUI

public class AppVolumeItem: Identifiable, ObservableObject, Equatable {
    public static func == (lhs: AppVolumeItem, rhs: AppVolumeItem) -> Bool {
        lhs.id == rhs.id && lhs.volume == rhs.volume
    }

    public let id: String
    public let name: String
    public let icon: NSImage
    @Published public var volume: Double

    /// True when a per-app slider can actually change this app's output on this OS.
    public var supportsPerAppVolume: Bool {
        AppVolumeMixerManager.isPerAppVolumeSupported(bundleID: id)
    }

    public init(id: String, name: String, icon: NSImage, volume: Double = 1.0) {
        self.id = id
        self.name = name
        self.icon = icon
        self.volume = volume
    }
}

@MainActor
public final class AppVolumeMixerManager: ObservableObject {
    public static let shared = AppVolumeMixerManager()

    @Published public private(set) var apps: [AppVolumeItem] = []
    /// Set when the system refused to create a tap because "System Audio Recording"
    /// permission has not been granted. The mixer shows a shortcut to Privacy settings.
    @Published public private(set) var needsAudioCapturePermission = false

    private var volumeStore: [String: Double] = [:]
    private var processObjects: [String: [AudioObjectID]] = [:]
    private var engines: [String: ProcessVolumeTapEngine] = [:]
    /// Set once `stopAll()` runs during termination so late listeners/tasks can never
    /// create a fresh tap that would outlive (and mute) the app.
    private var isStopped = false
    private var rebuildTasks: [String: Task<Void, Never>] = [:]
    private var isScanning = false
    private var pendingScan = false
    private var pendingScanRetryPermission = false
    private var scanGeneration = 0
    /// Process object IDs each live tap was built from. Chrome/Electron can spawn a
    /// new audio helper while a tap exists, so the set must be compared and the tap
    /// rebuilt when it changes.
    private var engineProcessObjects: [String: Set<AudioObjectID>] = [:]

    private let listenerQueue = DispatchQueue(
        label: "com.theboringteam.boringnotch.volume-mixer.listener",
        qos: .utility
    )
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var processListRefreshWork: DispatchWorkItem?

    /// Whether CoreAudio Process Taps are available on this Mac.
    public nonisolated static var supportsProcessTap: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// Per-app volume is native and universal on 14.2+. On older systems only the
    /// scriptable players expose a private volume control.
    public nonisolated static func isPerAppVolumeSupported(bundleID: String) -> Bool {
        if #available(macOS 14.2, *) { return true }
        return bundleID == "com.apple.Music" || bundleID == "com.spotify.client"
    }

    public static func openAudioCaptureSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private init() {
        setupListeners()
        refreshApps()
    }

    // MARK: - Discovery

    /// Refreshes the app list and tap reconciliation. Pass `retryPermission: true`
    /// when the user explicitly opens the Apps drawer after granting System Audio
    /// Recording, so a previously denied state is re-tested instead of staying locked.
    public func refreshApps(retryPermission: Bool = false) {
        guard !isStopped else { return }
        if retryPermission {
            needsAudioCapturePermission = false
        }
        if isScanning {
            pendingScan = true
            pendingScanRetryPermission = pendingScanRetryPermission || retryPermission
            return
        }
        isScanning = true
        scanGeneration &+= 1
        let generation = scanGeneration
        AppScanQueues.scan.async { [weak self] in            let scan = AudioProcessScanner.scan()
            Task { @MainActor in
                guard let self, generation == self.scanGeneration, !self.isStopped else { return }
                self.isScanning = false
                self.applyScan(scan)
                if self.pendingScan {
                    let retry = self.pendingScanRetryPermission
                    self.pendingScan = false
                    self.pendingScanRetryPermission = false
                    self.refreshApps(retryPermission: retry)
                }
            }
        }
    }

    private func applyScan(_ scan: AppScanResult) {
        processObjects = scan.objects

        var appSet = scan.apps
        let myBundleID = Bundle.main.bundleIdentifier ?? ""

        // Keep the currently playing player visible even when it has no active tap.
        if let currentMediaBundle = MusicManager.shared.bundleIdentifier,
           !currentMediaBundle.isEmpty,
           currentMediaBundle != myBundleID,
           let mediaApp = NSWorkspace.shared.runningApplications.first(where: {
               $0.bundleIdentifier == currentMediaBundle
           }) {
            appSet[currentMediaBundle] = mediaApp
        }

        var result: [AppVolumeItem] = []
        for (bundleID, running) in appSet {
            let name = running.localizedName ?? appDisplayName(for: bundleID)
            let icon = running.icon
                ?? NSWorkspace.shared.icon(forFile: running.bundleURL?.path ?? "")
            let volume = volumeStore[bundleID] ?? 1.0
            result.append(AppVolumeItem(id: bundleID, name: name, icon: icon, volume: volume))
        }

        let currentMediaBid = MusicManager.shared.bundleIdentifier ?? ""
        result.sort { a, b in
            if a.id == currentMediaBid { return true }
            if b.id == currentMediaBid { return false }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        apps = result
        reconcileTaps()
    }

    // MARK: - Volume control

    public func setVolume(for item: AppVolumeItem, to val: Double) {
        guard !isStopped else { return }
        let clamped = max(0.0, min(1.0, val))
        item.volume = clamped
        volumeStore[item.id] = clamped

        if #available(macOS 14.2, *) {
            if clamped >= 0.995 {
                // Unity gain: destroy the tap so the app plays through macOS untouched.
                destroyEngine(for: item.id)
            } else if let engine = engine(for: item.id) {
                engine.setGain(forVolume: Float(clamped))
            }
            return
        }

        setLegacyScriptVolume(bundleID: item.id, volume: clamped)
    }

    public func resetAll() {
        for engine in engines.values {
            engine.destroy()
        }
        engines.removeAll()
        engineProcessObjects.removeAll()
        // Stale attenuated entries for idle/closed apps would otherwise be re-tapped
        // automatically by reconcileTaps().
        volumeStore.removeAll()

        for app in apps {
            app.volume = 1.0
            volumeStore[app.id] = 1.0
            if !Self.supportsProcessTap {
                setLegacyScriptVolume(bundleID: app.id, volume: 1.0)
            }
        }
    }

    /// Called from `applicationWillTerminate` so no private muted tap outlives the app.
    public func stopAll() {
        isStopped = true
        for task in rebuildTasks.values { task.cancel() }
        rebuildTasks.removeAll()
        for engine in engines.values {
            engine.destroy(synchronously: true)
        }
        engines.removeAll()
        engineProcessObjects.removeAll()
        volumeStore.removeAll()
        removeListeners()
    }

    // MARK: - Tap lifecycle

    private func engine(for bundleID: String) -> ProcessVolumeTapEngine? {
        guard #available(macOS 14.2, *), !isStopped else { return nil }
        if let existing = engines[bundleID] { return existing }

        let objectIDs = processObjectIDs(for: bundleID)
        guard !objectIDs.isEmpty else { return nil }
        guard let outputUID = defaultOutputDeviceUID() else { return nil }

        let engine = ProcessVolumeTapEngine(
            bundleID: bundleID,
            initialVolume: Float(volumeStore[bundleID] ?? 1.0)
        )
        engine.onInvalidated = { [weak self, weak engine] in
            Task { @MainActor in
                guard let self, let engine, !self.isStopped,
                      self.engines[bundleID] === engine else { return }
                self.scheduleRebuild(for: bundleID)
            }
        }
        let status = engine.start(processObjectIDs: objectIDs, defaultOutputUID: outputUID)
        guard status == noErr else {
            // A bad object can be transient (the process just exited); only a real
            // permission failure should lock every slider behind the TCC banner.
            if Self.isAudioCapturePermissionError(status) {
                needsAudioCapturePermission = true
            } else {
                print("[AppVolumeMixer] tap start failed for \(bundleID): \(status)")
            }
            return nil
        }

        needsAudioCapturePermission = false
        engines[bundleID] = engine
        engineProcessObjects[bundleID] = Set(objectIDs)
        return engine
    }

    private nonisolated static func isAudioCapturePermissionError(_ status: OSStatus) -> Bool {
        // Only a TCC denial (-66748) means the user must grant "System Audio
        // Recording". Generic device/operation errors are transient and must not
        // lock every slider behind the permission banner.
        status == -66748
    }

    private func destroyEngine(for bundleID: String) {
        rebuildTasks[bundleID]?.cancel()
        rebuildTasks[bundleID] = nil
        engineProcessObjects.removeValue(forKey: bundleID)
        guard let engine = engines.removeValue(forKey: bundleID) else { return }
        engine.destroy()
    }

    /// Coalesces repeated format notifications; rebuilding immediately on every
    /// listener firing could thrash the tap while a Bluetooth route settles.
    private func scheduleRebuild(for bundleID: String) {
        guard !isStopped, engines[bundleID] != nil else { return }
        rebuildTasks[bundleID]?.cancel()
        rebuildTasks[bundleID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            self.rebuildTasks[bundleID] = nil
            self.rebuildEngine(for: bundleID)
        }
    }

    /// A format/sample-rate change invalidates the tap. Rebuild it for the same app so
    /// Bluetooth HFP switches (48 kHz stereo -> 16 kHz mono) keep attenuating audio.
    private func rebuildEngine(for bundleID: String) {
        guard #available(macOS 14.2, *), !isStopped else { return }
        destroyEngine(for: bundleID)
        guard !needsAudioCapturePermission else { return }
        guard let volume = volumeStore[bundleID], volume < 0.995 else { return }
        _ = engine(for: bundleID)
    }

    private func processObjectIDs(for bundleID: String) -> [AudioObjectID] {
        // Never run a CoreAudio/`proc_pidinfo` scan synchronously from a slider drag;
        // the background refresh populates this map.
        processObjects[bundleID] ?? []
    }

    private func defaultOutputDeviceUID() -> String? {
        var deviceID: AudioObjectID = kAudioObjectUnknown
        guard CoreAudioProperty.get(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice,
            into: &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return CoreAudioProperty.string(deviceID, kAudioDevicePropertyDeviceUID)
    }

    /// Rebuilds taps that no longer match the running audio processes. Apps dragged
    /// below unity are re-tapped automatically; quit apps release their endpoint.
    private func reconcileTaps() {
        guard #available(macOS 14.2, *), !isStopped else { return }

        // Destroy taps for apps that stopped producing audio, and rebuild taps whose
        // backing process object list changed (new Chrome/Electron audio helper).
        for bundleID in Array(engines.keys) {
            guard let ids = processObjects[bundleID], !ids.isEmpty else {
                engines[bundleID]?.destroy()
                engines.removeValue(forKey: bundleID)
                engineProcessObjects.removeValue(forKey: bundleID)
                continue
            }
            if engineProcessObjects[bundleID] != Set(ids) {
                engines[bundleID]?.destroy()
                engines.removeValue(forKey: bundleID)
                engineProcessObjects.removeValue(forKey: bundleID)
            }
        }

        guard !needsAudioCapturePermission else { return }
        for (bundleID, volume) in volumeStore
        where volume < 0.995 && engines[bundleID] == nil && processObjects[bundleID]?.isEmpty == false {
            _ = engine(for: bundleID)
        }
    }

    private func setLegacyScriptVolume(bundleID: String, volume: Double) {
        let percent = Int(max(0, min(1, volume)) * 100)
        switch bundleID {
        case "com.apple.Music":
            Task { try? await AppleScriptHelper.executeVoid(
                "tell application \"Music\" to set sound volume to \(percent)"
            ) }
        case "com.spotify.client":
            Task { try? await AppleScriptHelper.executeVoid(
                "tell application \"Spotify\" to set sound volume to \(percent)"
            ) }
        default:
            break
        }
    }

    // MARK: - System listeners

    private func setupListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var outputAddress = CoreAudioProperty.address(
            kAudioHardwarePropertyDefaultOutputDevice
        )
        let outputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleDefaultOutputChanged()
            }
        }
        if AudioObjectAddPropertyListenerBlock(
            systemObject, &outputAddress, listenerQueue, outputBlock
        ) == noErr {
            defaultOutputListener = outputBlock
        }

        var processAddress = CoreAudioProperty.address(
            kAudioHardwarePropertyProcessObjectList
        )
        let processBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.scheduleProcessListRefresh()
            }
        }
        if AudioObjectAddPropertyListenerBlock(
            systemObject, &processAddress, listenerQueue, processBlock
        ) == noErr {
            processListListener = processBlock
        }
    }

    private func removeListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let block = defaultOutputListener {
            var address = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, listenerQueue, block)
            defaultOutputListener = nil
        }
        if let block = processListListener {
            var address = CoreAudioProperty.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, listenerQueue, block)
            processListListener = nil
        }
        processListRefreshWork?.cancel()
        processListRefreshWork = nil
    }

    private func handleDefaultOutputChanged() {
        guard #available(macOS 14.2, *), !isStopped else { return }
        // Every aggregate is pinned to the old output device: rebuild from scratch.
        for engine in engines.values {
            engine.destroy()
        }
        engines.removeAll()
        engineProcessObjects.removeAll()
        refreshApps()
    }

    private func scheduleProcessListRefresh() {
        processListRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshApps()
        }
        processListRefreshWork = work
        // Process lists churn while audio starts/stops; coalesce the rebuild.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

// MARK: - Background process scanning

/// Immutable scan output; `NSRunningApplication` is documented thread-safe and the
/// dictionaries are never mutated after the scan finishes.
private struct AppScanResult: @unchecked Sendable {
    let apps: [String: NSRunningApplication]
    let objects: [String: [AudioObjectID]]
}

private enum AppScanQueues {
    static let scan = DispatchQueue(
        label: "com.theboringteam.boringnotch.volume-mixer.scan",
        qos: .utility
    )
}

/// Runs `proc_pidinfo` / `NSRunningApplication` work off the main actor. A slider drag
/// used to trigger these syscalls synchronously 60–120 times per second.
private enum AudioProcessScanner {
    static func scan() -> AppScanResult {
        var appSet: [String: NSRunningApplication] = [:]
        var objects: [String: [AudioObjectID]] = [:]
        let myBundleID = Bundle.main.bundleIdentifier ?? ""
        let myPID = ProcessInfo.processInfo.processIdentifier

        guard let objectIDs = CoreAudioProperty.audioObjectArray(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyProcessObjectList
        ) else {
            return AppScanResult(apps: appSet, objects: objects)
        }

        for objectID in objectIDs {
            var pid: pid_t = 0
            guard CoreAudioProperty.get(objectID, kAudioProcessPropertyPID, into: &pid) == noErr,
                  pid > 0,
                  pid != myPID else { continue }

            guard let app = responsibleApplication(for: pid),
                  app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  bundleID != myBundleID else { continue }

            if isInternalHelper(bundleID: bundleID, name: app.localizedName) {
                continue
            }

            appSet[bundleID] = app
            if !(objects[bundleID]?.contains(objectID) ?? false) {
                objects[bundleID, default: []].append(objectID)
            }
        }

        return AppScanResult(apps: appSet, objects: objects)
    }

    private static func responsibleApplication(for pid: pid_t) -> NSRunningApplication? {
        if let app = NSRunningApplication(processIdentifier: pid),
           app.activationPolicy == .regular {
            return app
        }

        if let responsible = responsiblePID(for: pid),
           responsible > 0,
           responsible != pid,
           let app = NSRunningApplication(processIdentifier: responsible),
           app.activationPolicy == .regular {
            return app
        }

        var current = pid
        for _ in 0..<4 {
            guard let parent = parentPID(of: current), parent > 1 else { break }
            current = parent
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular {
                return app
            }
        }
        return nil
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static let responsiblePIDSymbol: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsiblePID(for pid: pid_t) -> pid_t? {
        responsiblePIDSymbol?(pid)
    }

    private static func isInternalHelper(bundleID: String, name: String?) -> Bool {
        let lowerBid = bundleID.lowercased()
        let lowerName = (name ?? "").lowercased()
        return lowerBid.contains("helper")
            || lowerBid.contains("xpc")
            || lowerName.contains("helper")
    }
}
