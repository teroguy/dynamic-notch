//
//  MouseAccelerationService.swift
//  boringNotch
//
//  Disables pointer acceleration for connected mice (trackpads are excluded)
//  by switching each mouse HID service to macOS's linear mode. The original
//  per-device values are journaled to disk and restored when the feature is
//  turned off, when the app quits, or — if the app crashes — by a small guard
//  process and on the next launch.
//  Behaviour ported from Vorssaint (https://github.com/vorssaint/vorssaint-utils),
//  GPL-3.0-or-later, Copyright (C) 2026 Vorssaint.
//

import AppKit
import Combine
import Defaults
import Foundation
import IOKit.hid
import IOKit.hidsystem

@MainActor
final class MouseAccelerationService {
    static let shared = MouseAccelerationService()

    private var client: IOHIDEventSystemClient?
    private var hidManager: IOHIDManager?
    private var reapplyGeneration = UUID()
    private var recoveryGuard: MouseAccelerationGuard?
    private var cancellables = Set<AnyCancellable>()
    private var lifecycleObservers: [NSObjectProtocol] = []

    private init() {}

    private var featureWanted: Bool { Defaults[.mouseDisableAcceleration] }

    // MARK: - Lifecycle

    /// Call once at launch: recovers values left behind by a crash and starts
    /// observing the preference.
    func start() {
        guard cancellables.isEmpty else { return }
        if MouseAccelerationJournal.hasPendingEntries() {
            _ = MouseAccelerationJournal.restorePending(using: nil)
        }
        Defaults.publisher(.mouseDisableAcceleration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWithPreferences() }
            .store(in: &cancellables)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            lifecycleObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncWithPreferences() }
            })
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            lifecycleObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pauseAndRestore() }
            })
        }
    }

    func syncWithPreferences() {
        if featureWanted {
            enable()
        } else {
            pauseAndRestore()
        }
    }

    /// Restores every value owned by this feature (used on termination).
    func shutdown() {
        lifecycleObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        lifecycleObservers.removeAll()
        cancellables.removeAll()
        pauseAndRestore()
    }

    private func enable() {
        if client == nil {
            let created = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
            client = created
            startDeviceObservation()
        }
        applyLinearMode()
        scheduleReapplication()
    }

    private func pauseAndRestore() {
        stopDeviceObservation()
        reapplyGeneration = UUID()
        _ = MouseAccelerationJournal.restorePending(using: client)
        client = nil
        if !MouseAccelerationJournal.hasPendingEntries() {
            recoveryGuard?.stop()
            recoveryGuard = nil
        }
    }

    // MARK: - Applying

    private func applyLinearMode() {
        guard featureWanted, let client else { return }
        let services = MouseAccelerationJournal.mouseServices(using: client)
        var journal = MouseAccelerationJournal.load()

        for service in services {
            guard let id = MouseAccelerationJournal.registryID(of: service) else { continue }
            let entry: MouseAccelerationJournal.Entry
            if let existing = journal.entries.first(where: { $0.registryID == id }) {
                entry = existing
            } else {
                guard let captured = MouseAccelerationJournal.captureEntry(for: service, registryID: id) else { continue }
                journal.entries.append(captured)
                // Journal first: a crash right after the write still restores.
                guard MouseAccelerationJournal.save(journal) else {
                    journal.entries.removeAll { $0.registryID == id }
                    continue
                }
                entry = captured
            }
            ensureRecoveryGuard()
            if !MouseAccelerationJournal.applyTarget(for: entry, to: service) {
                if MouseAccelerationJournal.set(entry.original, key: entry.key, on: service) {
                    journal.entries.removeAll { $0.registryID == id }
                    _ = MouseAccelerationJournal.save(journal)
                }
            }
        }
        if journal.entries.isEmpty {
            recoveryGuard?.stop()
            recoveryGuard = nil
        }
    }

    private func ensureRecoveryGuard() {
        guard recoveryGuard == nil else { return }
        recoveryGuard = MouseAccelerationGuard()
    }

    /// macOS (or System Settings) may reset the value shortly after a device
    /// appears or the system wakes, so reapply a few times over a short window.
    private func scheduleReapplication() {
        let generation = UUID()
        reapplyGeneration = generation
        for delay in [0.25, 0.75, 1.5, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.reapplyGeneration == generation else { return }
                    self.applyLinearMode()
                }
            }
        }
    }

    // MARK: - Hotplug

    private func startDeviceObservation() {
        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let service = Unmanaged<MouseAccelerationService>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                service.applyLinearMode()
                service.scheduleReapplication()
            }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = manager
    }

    private func stopDeviceObservation() {
        guard let manager = hidManager else { return }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = nil
    }
}

// MARK: - Journal

/// On-disk record of the original values, so they survive a crash.
/// HID values reset at reboot, so a journal from a previous boot is discarded.
enum MouseAccelerationJournal {
    static let linearScalingKey = "HIDUseLinearScalingMouseAcceleration"
    static let pointerAccelerationTypeKey = "HIDPointerAccelerationType"
    static let pointerAccelerationKey = "HIDPointerAcceleration"
    static let mouseAccelerationKey = "HIDMouseAcceleration"
    static let trackpadAccelerationType = "HIDTrackpadAcceleration"

    struct StoredValue: Codable, Equatable {
        let rawValue: Int64
        let isBoolean: Bool
    }

    struct Entry: Codable, Equatable {
        let registryID: UInt64
        let key: String
        let original: StoredValue
    }

    struct Journal: Codable {
        var bootTime: Int64
        var entries: [Entry]
    }

    private static var journalURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "boringNotch", isDirectory: true)
        return folder.appendingPathComponent("MouseAccelerationRecovery.json", isDirectory: false)
    }

    static func load() -> Journal {
        let boot = currentBootTime()
        guard let url = journalURL,
              let data = try? Data(contentsOf: url),
              let journal = try? JSONDecoder().decode(Journal.self, from: data),
              journal.bootTime == boot else {
            return Journal(bootTime: boot, entries: [])
        }
        return journal
    }

    @discardableResult
    static func save(_ journal: Journal) -> Bool {
        guard let url = journalURL else { return false }
        if journal.entries.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return true
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(journal)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func hasPendingEntries() -> Bool {
        !load().entries.isEmpty
    }

    /// Restores every journaled value. Entries whose device is gone are dropped:
    /// a reconnected device comes back with its default settings anyway.
    @discardableResult
    static func restorePending(using existingClient: IOHIDEventSystemClient?) -> Bool {
        var journal = load()
        guard !journal.entries.isEmpty else {
            save(journal)
            return true
        }
        let client = existingClient ?? IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let services = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        var byID: [UInt64: IOHIDServiceClient] = [:]
        for service in services {
            if let id = registryID(of: service) { byID[id] = service }
        }
        journal.entries.removeAll { entry in
            guard let service = byID[entry.registryID] else { return true }
            return set(entry.original, key: entry.key, on: service)
        }
        save(journal)
        return journal.entries.isEmpty
    }

    static func mouseServices(using client: IOHIDEventSystemClient) -> [IOHIDServiceClient] {
        let services = (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
        return services.filter(isMouse)
    }

    static func isMouse(_ service: IOHIDServiceClient) -> Bool {
        guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0 else {
            return false
        }
        return stringProperty(pointerAccelerationTypeKey, of: service) != trackpadAccelerationType
    }

    static func registryID(of service: IOHIDServiceClient) -> UInt64? {
        guard let value = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value, value != 0 else {
            return nil
        }
        return value
    }

    /// Newer macOS versions expose a per-device linear switch; older ones take
    /// an acceleration value where -1 means "no acceleration".
    static func captureEntry(for service: IOHIDServiceClient, registryID: UInt64) -> Entry? {
        if let value = storedValue(for: linearScalingKey, on: service) {
            return Entry(registryID: registryID, key: linearScalingKey, original: value)
        }
        let key = accelerationKey(for: service)
        guard let value = storedValue(for: key, on: service) else { return nil }
        // Already linear (e.g. another utility did it) — nothing to own.
        if value.rawValue == -1 { return nil }
        return Entry(registryID: registryID, key: key, original: value)
    }

    static func applyTarget(for entry: Entry, to service: IOHIDServiceClient) -> Bool {
        let target = entry.key == linearScalingKey
            ? StoredValue(rawValue: 1, isBoolean: entry.original.isBoolean)
            : StoredValue(rawValue: -1, isBoolean: false)
        return set(target, key: entry.key, on: service)
    }

    static func set(_ value: StoredValue, key: String, on service: IOHIDServiceClient) -> Bool {
        if storedValue(for: key, on: service) == value { return true }
        let cfValue: CFTypeRef = value.isBoolean
            ? (value.rawValue == 0 ? kCFBooleanFalse : kCFBooleanTrue)
            : NSNumber(value: value.rawValue)
        guard IOHIDServiceClientSetProperty(service, key as CFString, cfValue) else { return false }
        return storedValue(for: key, on: service) == value
    }

    private static func accelerationKey(for service: IOHIDServiceClient) -> String {
        if let key = stringProperty(pointerAccelerationTypeKey, of: service),
           key == pointerAccelerationKey || key == mouseAccelerationKey {
            return key
        }
        if storedValue(for: pointerAccelerationKey, on: service) != nil {
            return pointerAccelerationKey
        }
        return mouseAccelerationKey
    }

    private static func storedValue(for key: String, on service: IOHIDServiceClient) -> StoredValue? {
        guard let value = IOHIDServiceClientCopyProperty(service, key as CFString),
              let number = value as? NSNumber else { return nil }
        return StoredValue(rawValue: number.int64Value, isBoolean: CFGetTypeID(value) == CFBooleanGetTypeID())
    }

    private static func stringProperty(_ key: String, of service: IOHIDServiceClient) -> String? {
        guard let value = IOHIDServiceClientCopyProperty(service, key as CFString) as? String,
              !value.isEmpty else { return nil }
        return value
    }

    private static func currentBootTime() -> Int64 {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return 0 }
        return Int64(bootTime.tv_sec)
    }
}

// MARK: - Crash guard

/// Restores the HID values if the app disappears without a clean shutdown.
/// The child waits for EOF on a pipe owned by the app — the kernel closes it on
/// ordinary exit and on SIGKILL alike — then re-runs this binary in cleanup mode.
final class MouseAccelerationGuard {
    static let cleanupArgument = "--mouse-acceleration-cleanup"

    private let process: Process
    private let input: FileHandle

    init?() {
        guard let executable = Bundle.main.executableURL?.path else { return nil }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "IFS= read -r _; exec \"$1\" \"$2\"", "sh", executable, Self.cleanupArgument]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForWriting.close()
            return nil
        }
        self.process = process
        self.input = pipe.fileHandleForWriting
    }

    /// Called after values were restored normally: the child then finds an
    /// empty journal and exits at once.
    func stop() {
        try? input.close()
    }

    /// Must run before anything else in the app starts.
    static func runIfRequestedAndExit() {
        guard CommandLine.arguments.contains(cleanupArgument) else { return }
        exit(MouseAccelerationJournal.restorePending(using: nil) ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}
