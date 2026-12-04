//
//  ProcessVolumeTapEngine.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-or-later
//
//  Per-application volume via CoreAudio Process Taps (macOS 14.2+).
//  The tap/aggregate-device approach is adapted from Vorssaint's
//  vorssaint-utils (https://github.com/vorssaint/vorssaint-utils), trimmed to the
//  single responsibility Boring Notch needs: scale one app's output.
//
//  Design notes:
//  - Taps are created lazily. At unity gain (100%) no tap exists at all, so the app
//    plays untouched through macOS with zero CPU cost.
//  - The realtime IOProc performs no allocations and takes no locks. The gain is a
//    C11 atomic read from the bridging header.
//  - Teardown happens on a private queue so `mutedWhenTapped` releases quickly
//    without blocking the main thread during a slider drag.
//

import Accelerate
import CoreAudio
import Foundation

// MARK: - Atomic gain

/// Lock-free gain shared with the realtime IOProc.
final class AtomicGain: @unchecked Sendable {
    /// 8 bytes / 8-byte alignment leaves room for C11 `_Atomic float` requirements.
    private let storage: UnsafeMutableRawPointer

    init(_ value: Float) {
        storage = UnsafeMutableRawPointer.allocate(
            byteCount: MemoryLayout<UInt64>.size,
            alignment: MemoryLayout<UInt64>.alignment
        )
        BNAtomicFloatInit(storage, value)
    }

    deinit {
        storage.deallocate()
    }

    /// Raw pointer captured by the realtime IOProc. The IOProc must not touch the
    /// `AtomicGain` object itself (ARC retain/release on the audio thread).
    var rawStorage: UnsafeMutableRawPointer { storage }

    var value: Float {
        get { BNAtomicFloatLoad(storage) }
        set { BNAtomicFloatStore(storage, max(0, min(1, newValue))) }
    }
}

// MARK: - Engine

/// Serial queues shared by every tap engine. Declared outside the `@MainActor`
/// engine type so `deinit` (nonisolated) and teardown jobs can use them.
private enum TapQueues {
    static let invalidation = DispatchQueue(
        label: "com.theboringteam.boringnotch.process-tap.invalidation",
        qos: .utility
    )
    static let teardown = DispatchQueue(
        label: "com.theboringteam.boringnotch.process-tap.teardown",
        qos: .userInitiated
    )
}

/// One private tap + aggregate device for a single application bundle.
/// Owned and mutated from the main actor; the realtime IOProc only touches `AtomicGain`.
@MainActor
final class ProcessVolumeTapEngine {
    let bundleID: String
    private let gain: AtomicGain
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var tapChannels: UInt32 = 2
    private var running = false

    /// Called on the main thread when the tap format or aggregate sample rate changes.
    var onInvalidated: (() -> Void)?

    /// Shared across every engine instance: a per-engine queue allowed two teardowns
    /// for the same bundle to run concurrently and race tap creation.
    private var tapFormatListener: AudioObjectPropertyListenerBlock?
    private var sampleRateListener: AudioObjectPropertyListenerBlock?

    private let invalidationListenerQueue = TapQueues.invalidation
    private let teardownQueue = TapQueues.teardown

    init(bundleID: String, initialVolume: Float) {
        self.bundleID = bundleID
        self.gain = AtomicGain(max(0, min(1, initialVolume * initialVolume)))
    }

    var isRunning: Bool { running }

    func setGain(forVolume volume: Float) {
        gain.value = volume * volume // quadratic perceptual curve (0.5 ≈ −12 dB)
    }

    /// Creates the tap and starts routing the app's audio through the mixer.
    /// Returns `noErr` on success.
    func start(processObjectIDs: [AudioObjectID], defaultOutputUID: String) -> OSStatus {
        guard #available(macOS 14.2, *) else {
            return kAudioHardwareUnsupportedOperationError
        }
        guard !running else { return noErr }
        guard !processObjectIDs.isEmpty, !defaultOutputUID.isEmpty else {
            return kAudioHardwareBadObjectError
        }

        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        description.name = "Boring Notch — \(bundleID)"
        description.uuid = UUID()

        var tap: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(description, &tap)
        guard tapStatus == noErr, tap != kAudioObjectUnknown else {
            print("[ProcessVolumeTap] create tap failed for \(bundleID): \(tapStatus)")
            return tapStatus
        }

        guard let tapUID = CoreAudioProperty.string(tap, kAudioTapPropertyUID) else {
            AudioHardwareDestroyProcessTap(tap)
            return kAudioHardwareUnsupportedOperationError
        }

        var streamFormat = AudioStreamBasicDescription()
        if CoreAudioProperty.get(tap, kAudioTapPropertyFormat, into: &streamFormat) == noErr {
            // The realtime mixer handles Float32 linear PCM only. Refuse anything else
            // instead of interpreting (for example) 16-bit or non-PCM frames as Floats.
            let isFloatPCM = streamFormat.mFormatID == kAudioFormatLinearPCM
                && (streamFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                && streamFormat.mBitsPerChannel == 32
            guard isFloatPCM, streamFormat.mChannelsPerFrame > 0 else {
                print("[ProcessVolumeTap] unsupported tap format for \(bundleID)")
                AudioHardwareDestroyProcessTap(tap)
                return kAudioHardwareUnsupportedOperationError
            }
            tapChannels = streamFormat.mChannelsPerFrame
        } else {
            AudioHardwareDestroyProcessTap(tap)
            return kAudioHardwareUnsupportedOperationError
        }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Boring Notch Tap — \(bundleID)",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey as String: defaultOutputUID,
            kAudioAggregateDeviceSubDeviceListKey as String: [
                [kAudioSubDeviceUIDKey as String: defaultOutputUID]
            ],
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUID,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var aggregate: AudioObjectID = kAudioObjectUnknown
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &aggregate
        )
        guard aggregateStatus == noErr, aggregate != kAudioObjectUnknown else {
            print("[ProcessVolumeTap] create aggregate failed for \(bundleID): \(aggregateStatus)")
            AudioHardwareDestroyProcessTap(tap)
            return aggregateStatus
        }

        let rawGain = self.gain.rawStorage
        let tapChannels = self.tapChannels
        var process: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&process, aggregate, nil) {
            _, inInputData, _, outOutputData, _ in
            // Only the raw atomic storage is captured: no Swift object is retained or
            // released on the realtime thread.
            TapMixerRender.applyGain(
                input: inInputData,
                output: outOutputData,
                gain: BNAtomicFloatLoad(rawGain),
                tapChannels: tapChannels
            )
        }
        guard ioStatus == noErr, let process else {
            print("[ProcessVolumeTap] create IOProc failed for \(bundleID): \(ioStatus)")
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            return ioStatus
        }

        let startStatus = AudioDeviceStart(aggregate, process)
        guard startStatus == noErr else {
            print("[ProcessVolumeTap] start failed for \(bundleID): \(startStatus)")
            AudioDeviceDestroyIOProcID(aggregate, process)
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            return startStatus
        }

        self.tapID = tap
        self.aggregateDeviceID = aggregate
        self.ioProcID = process
        self.running = true
        installInvalidationListeners()
        return noErr
    }

    /// Bluetooth HFP switches and device reconfiguration change the tap/aggregate
    /// formats. Rebuild rather than render silence or pitch-shifted audio.
    private func installInvalidationListeners() {
        guard tapID != kAudioObjectUnknown, aggregateDeviceID != kAudioObjectUnknown else {
            return
        }

        // Listener blocks run on CoreAudio's queue; hop to main so `running` and
        // `onInvalidated` are only touched from the thread that owns the engine.
        var formatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)
        let formatBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.notifyInvalidated()
            }
        }
        if AudioObjectAddPropertyListenerBlock(
            tapID, &formatAddress, invalidationListenerQueue, formatBlock
        ) == noErr {
            tapFormatListener = formatBlock
        }

        var sampleRateAddress = CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate)
        let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.notifyInvalidated()
            }
        }
        if AudioObjectAddPropertyListenerBlock(
            aggregateDeviceID, &sampleRateAddress, invalidationListenerQueue, rateBlock
        ) == noErr {
            sampleRateListener = rateBlock
        }
    }

    private func notifyInvalidated() {
        guard running else { return }
        onInvalidated?()
    }

    /// Destroys the tap. Asynchronous by default so a slider returning to 100% never
    /// blocks the main thread; `synchronously` is used while the app terminates.
    func destroy(synchronously: Bool = false) {
        guard running || tapID != kAudioObjectUnknown || aggregateDeviceID != kAudioObjectUnknown
        else { return }

        let job = TeardownJob(
            aggregateDeviceID: aggregateDeviceID,
            tapID: tapID,
            ioProcID: ioProcID,
            keepsGainAlive: gain,
            tapFormatListener: tapFormatListener,
            sampleRateListener: sampleRateListener,
            listenerQueue: invalidationListenerQueue
        )

        running = false
        onInvalidated = nil
        tapID = kAudioObjectUnknown
        aggregateDeviceID = kAudioObjectUnknown
        ioProcID = nil
        tapFormatListener = nil
        sampleRateListener = nil

        if synchronously {
            job.perform()
        } else {
            teardownQueue.async { job.perform() }
        }
    }

    deinit {
        // Safety net: an engine released without `destroy()` must still release its
        // tap, aggregate device and IOProc. The job holds everything it needs, so it
        // can run after `self` is deallocated.
        let aggregateDeviceID = aggregateDeviceID
        let tapID = tapID
        guard aggregateDeviceID != kAudioObjectUnknown || tapID != kAudioObjectUnknown else {
            return
        }
        let job = TeardownJob(
            aggregateDeviceID: aggregateDeviceID,
            tapID: tapID,
            ioProcID: ioProcID,
            keepsGainAlive: gain,
            tapFormatListener: tapFormatListener,
            sampleRateListener: sampleRateListener,
            listenerQueue: TapQueues.invalidation
        )
        TapQueues.teardown.async { job.perform() }
    }
}

/// Owns the primitive IDs needed to unwind a tap. Marked sendable because the job
/// contains only C handles and is executed on the dedicated teardown queue.
private final class TeardownJob: @unchecked Sendable {
    private let aggregateDeviceID: AudioObjectID
    private let tapID: AudioObjectID
    private let ioProcID: AudioDeviceIOProcID?
    /// Keeps the atomic storage alive until the IOProc block is destroyed.
    private let keepsGainAlive: AtomicGain?
    private let tapFormatListener: AudioObjectPropertyListenerBlock?
    private let sampleRateListener: AudioObjectPropertyListenerBlock?
    private let listenerQueue: DispatchQueue

    init(
        aggregateDeviceID: AudioObjectID,
        tapID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID?,
        keepsGainAlive: AtomicGain?,
        tapFormatListener: AudioObjectPropertyListenerBlock?,
        sampleRateListener: AudioObjectPropertyListenerBlock?,
        listenerQueue: DispatchQueue
    ) {
        self.aggregateDeviceID = aggregateDeviceID
        self.tapID = tapID
        self.ioProcID = ioProcID
        self.keepsGainAlive = keepsGainAlive
        self.tapFormatListener = tapFormatListener
        self.sampleRateListener = sampleRateListener
        self.listenerQueue = listenerQueue
    }

    func perform() {
        guard #available(macOS 14.2, *) else { return }

        // Remove listeners while their objects still exist, before destroying them.
        if tapID != kAudioObjectUnknown, let tapFormatListener {
            var formatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)
            AudioObjectRemovePropertyListenerBlock(
                tapID, &formatAddress, listenerQueue, tapFormatListener
            )
        }
        if aggregateDeviceID != kAudioObjectUnknown, let sampleRateListener {
            var rateAddress = CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(
                aggregateDeviceID, &rateAddress, listenerQueue, sampleRateListener
            )
        }

        if aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        _ = keepsGainAlive
    }
}
