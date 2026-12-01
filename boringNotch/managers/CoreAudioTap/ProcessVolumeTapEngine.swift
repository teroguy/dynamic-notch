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

// MARK: - Realtime mixer

/// Frame copying/scaling for the tap IOProc. All functions are allocation-free.
enum TapMixerRender {
    @inline(__always)
    static func silence(_ buffers: UnsafeMutableAudioBufferListPointer) {
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }

    /// Scales the tapped stereo (or mono) stream by `gain` and writes it into the
    /// aggregate device's output buffers. The tap buffer is located by channel count
    /// and searched from the end: devices with built-in mics expose mic input buffers
    /// before the tap buffers.
    @inline(__always)
    static func applyGain(
        input: UnsafePointer<AudioBufferList>?,
        output: UnsafeMutablePointer<AudioBufferList>?,
        gain: Float,
        tapChannels: UInt32
    ) {
        guard let output else { return }
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)
        // HAL buffers may contain stale frames from a previous cycle: always zero first.
        silence(outBuffers)

        guard let input, tapChannels > 0 else { return }
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let tapIndex = inBuffers.lastIndex(where: {
            $0.mNumberChannels == tapChannels && $0.mData != nil
        }) else { return }

        let tapBuffer = inBuffers[tapIndex]
        guard let source = tapBuffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = Int(tapChannels)
        let sourceFrames = Int(tapBuffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        guard sourceFrames > 0 else { return }

        var gain = max(0, min(1, gain))

        // Common case: one interleaved output buffer.
        if outBuffers.count == 1 {
            let out = outBuffers[0]
            guard let destination = out.mData?.assumingMemoryBound(to: Float.self) else { return }
            let outChannels = max(1, Int(out.mNumberChannels))
            let availableFrames = Int(out.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
            let frames = min(sourceFrames, availableFrames)

            if outChannels == channels {
                vDSP_vsmul(source, 1, &gain, destination, 1, vDSP_Length(frames * channels))
            } else if outChannels == 1 {
                if channels == 1 {
                    vDSP_vsmul(source, 1, &gain, destination, 1, vDSP_Length(frames))
                } else {
                    for frame in 0..<frames {
                        var sum: Float = 0
                        for channel in 0..<channels {
                            sum += source[frame * channels + channel]
                        }
                        destination[frame] = (sum / Float(channels)) * gain
                    }
                }
            } else {
                let copiedChannels = min(outChannels, channels)
                for frame in 0..<frames {
                    for channel in 0..<copiedChannels {
                        destination[frame * outChannels + channel] =
                            source[frame * channels + channel] * gain
                    }
                }
            }
            return
        }

        // Non-interleaved output: one buffer per channel.
        if outBuffers.count == channels, outBuffers.allSatisfy({ $0.mNumberChannels == 1 }) {
            for channel in 0..<channels {
                guard let destination = outBuffers[channel].mData?
                    .assumingMemoryBound(to: Float.self) else { continue }
                let availableFrames =
                    Int(outBuffers[channel].mDataByteSize) / MemoryLayout<Float>.size
                let frames = min(sourceFrames, availableFrames)
                vDSP_vsmul(
                    source + channel,
                    vDSP_Stride(channels),
                    &gain,
                    destination,
                    1,
                    vDSP_Length(frames)
                )
            }
            return
        }

        // Fallback: walk buffers sequentially and map channels best-effort.
        var outputChannelOffset = 0
        for buffer in outBuffers {
            let bufferChannels = max(1, Int(buffer.mNumberChannels))
            guard let destination = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                outputChannelOffset += bufferChannels
                continue
            }
            let availableFrames =
                Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * bufferChannels)
            let frames = min(sourceFrames, availableFrames)
            for frame in 0..<frames {
                for channel in 0..<bufferChannels {
                    let sourceChannel = outputChannelOffset + channel
                    if sourceChannel < channels {
                        destination[frame * bufferChannels + channel] =
                            source[frame * channels + sourceChannel] * gain
                    }
                }
            }
            outputChannelOffset += bufferChannels
        }
    }
}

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
        BNAtomicFloatStore(storage, value)
    }

    deinit {
        storage.deallocate()
    }

    var value: Float {
        get { BNAtomicFloatLoad(storage) }
        set { BNAtomicFloatStore(storage, max(0, min(1, newValue))) }
    }
}

// MARK: - Engine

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

    private let invalidationListenerQueue = DispatchQueue(
        label: "com.theboringteam.boringnotch.process-tap.invalidation",
        qos: .utility
    )
    private var tapFormatListener: AudioObjectPropertyListenerBlock?
    private var sampleRateListener: AudioObjectPropertyListenerBlock?

    private let teardownQueue = DispatchQueue(
        label: "com.theboringteam.boringnotch.process-tap.teardown",
        qos: .userInitiated
    )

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
        if CoreAudioProperty.get(tap, kAudioTapPropertyFormat, into: &streamFormat) == noErr,
           streamFormat.mChannelsPerFrame > 0 {
            tapChannels = streamFormat.mChannelsPerFrame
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

        let gain = self.gain
        let tapChannels = self.tapChannels
        var process: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&process, aggregate, nil) {
            _, inInputData, _, outOutputData, _ in
            TapMixerRender.applyGain(
                input: inInputData,
                output: outOutputData,
                gain: gain.value,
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
