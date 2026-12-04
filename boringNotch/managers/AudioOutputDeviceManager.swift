//
//  AudioOutputDeviceManager.swift
//  boringNotch
//
//  Created in NotchNook Pro style.
//  Manages CoreAudio output devices (speakers, AirPods, Bluetooth, AirPlay) and switching.
//

import AppKit
import CoreAudio
import Defaults
import Foundation
import SwiftUI

public struct AudioOutputDevice: Identifiable, Equatable {
    public let id: AudioDeviceID
    public let name: String
    public let isDefault: Bool
    public let transportType: UInt32

    public var iconName: String {
        let lower = name.lowercased()
        if BudsModel.detect(from: name) != nil {
            return "airpodspro"
        }
        if lower.contains("airpod") {
            return "headphones"
        }
        if lower.contains("headphone") || lower.contains("наушник") {
            return "headphones"
        }
        if lower.contains("macbook") || lower.contains("mac") || lower.contains("встроен") {
            return "laptopcomputer"
        }
        if lower.contains("living") || lower.contains("room") || lower.contains("speaker") || lower.contains("колонк") || lower.contains("динамик") {
            return "hifispeaker.fill"
        }
        if lower.contains("display") || lower.contains("monitor") || lower.contains("tv") {
            return "display"
        }
        return "laptopcomputer"
    }

    public var iconColor: Color {
        .white
    }

    public var iconBgColor: Color {
        isDefault ? Color.blue : Color.white.opacity(0.12)
    }
}

@MainActor
public final class AudioOutputDeviceManager: ObservableObject {
    public static let shared = AudioOutputDeviceManager()

    @Published public private(set) var devices: [AudioOutputDevice] = []
    @Published public private(set) var defaultDeviceID: AudioDeviceID = 0

    private var hasCompletedInitialScan = false
    private var lastNotifiedDefaultID: AudioDeviceID = 0
    private var previousBudsDeviceNames: Set<String> = []
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var devicesListener: AudioObjectPropertyListenerBlock?
    private let listenerQueue = DispatchQueue.main

    /// Prefix used by `ProcessVolumeTapEngine` for its private aggregate devices.
    static let tapAggregatePrefix = "Boring Notch Tap — "

    private init() {
        refreshDevices()
        lastNotifiedDefaultID = defaultDeviceID
        previousBudsDeviceNames = Set(devices.filter { BudsModel.detect(from: $0.name) != nil }.map(\.name))
        hasCompletedInitialScan = true
        setupListeners()
    }

    public func refreshDevices() {
        guard let allDevices = CoreAudioProperty.audioObjectArray(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDevices
        ) else { return }

        // Get default output device
        var defDevice: AudioDeviceID = 0
        _ = CoreAudioProperty.get(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultOutputDevice,
            into: &defDevice
        )
        self.defaultDeviceID = defDevice

        var result: [AudioOutputDevice] = []

        for dev in allDevices {
            // Check output streams
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, nil, &streamSize) == noErr,
                  streamSize >= UInt32(MemoryLayout<UInt32>.size) else { continue }

            // Input-only devices still report a stream size but expose zero output channels.
            // Inspect the buffer list instead of guessing from the device name.
            // `streamSize` covers a variable-length AudioBufferList (one AudioBuffer per
            // stream), so allocate the full byte count, and never less than the header.
            let allocationSize = max(Int(streamSize), MemoryLayout<AudioBufferList>.size)
            let rawPointer = UnsafeMutableRawPointer.allocate(
                byteCount: allocationSize,
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { rawPointer.deallocate() }
            let bufferListPtr = rawPointer.assumingMemoryBound(to: AudioBufferList.self)
            guard AudioObjectGetPropertyData(dev, &streamAddr, 0, nil, &streamSize, bufferListPtr) == noErr
            else { continue }
            let channelCount = UnsafeMutableAudioBufferListPointer(bufferListPtr)
                .reduce(0) { $0 + Int($1.mNumberChannels) }
            guard channelCount > 0 else { continue }

            // Device Name
            let name = CoreAudioProperty.string(dev, kAudioObjectPropertyName) ?? "Audio Device"

            // Boring Notch's own private tap aggregates are visible to this process.
            // They must never appear as selectable outputs.
            if name.hasPrefix(Self.tapAggregatePrefix) { continue }

            var isHidden: UInt32 = 0
            if CoreAudioProperty.get(dev, kAudioDevicePropertyIsHidden, into: &isHidden) == noErr,
               isHidden != 0 {
                continue
            }
            var isAlive: UInt32 = 1
            if CoreAudioProperty.get(dev, kAudioDevicePropertyDeviceIsAlive, into: &isAlive) == noErr,
               isAlive == 0 {
                continue
            }

            // Transport Type
            var transport: UInt32 = 0
            _ = CoreAudioProperty.get(
                dev,
                kAudioDevicePropertyTransportType,
                into: &transport
            )

            result.append(AudioOutputDevice(
                id: dev,
                name: name,
                isDefault: (dev == defDevice),
                transportType: transport
            ))
        }

        self.devices = result

        let currentBuds = result.filter { BudsModel.detect(from: $0.name) != nil }
        let currentBudsNames = Set(currentBuds.map(\.name))

        if hasCompletedInitialScan {
            if Defaults[.enableGalaxyBudsIntegration] {
                if defDevice != lastNotifiedDefaultID,
                   let defaultBuds = currentBuds.first(where: { $0.id == defDevice }) {
                    BudsManager.shared.handleAudioDeviceAppeared(
                        deviceName: defaultBuds.name,
                        isDefaultOutput: true
                    )
                } else {
                    let newlyAppeared = currentBuds.filter { !previousBudsDeviceNames.contains($0.name) }
                    if let appeared = newlyAppeared.first {
                        BudsManager.shared.handleAudioDeviceAppeared(
                            deviceName: appeared.name,
                            isDefaultOutput: appeared.id == defDevice
                        )
                    }
                }
            }
            lastNotifiedDefaultID = defDevice
            previousBudsDeviceNames = currentBudsNames
        }
    }

    public func setOutputDevice(_ device: AudioOutputDevice) {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID = device.id
        let dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propertyAddress, 0, nil, dataSize, &devID)
        if status == noErr {
            self.defaultDeviceID = devID
            refreshDevices()
            // Selecting Galaxy Buds as the output is an explicit connect intent.
            if Defaults[.enableGalaxyBudsIntegration],
               BudsModel.detect(from: device.name) != nil {
                BudsManager.shared.connectFromAudioSelection(device.name)
            }
        }
    }

    private func setupListeners() {
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let outputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDevices()
        }
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddr, listenerQueue, outputBlock
        ) == noErr {
            defaultOutputListener = outputBlock
        }

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDevices()
        }
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &devAddr, listenerQueue, devicesBlock
        ) == noErr {
            devicesListener = devicesBlock
        }
    }

    /// Removes CoreAudio property listeners. Called on termination (and from `deinit`
    /// as a safety net) so the system object never holds a dangling block.
    func removeListeners() {
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let block = defaultOutputListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &defaultAddr, listenerQueue, block
            )
            defaultOutputListener = nil
        }

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if let block = devicesListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &devAddr, listenerQueue, block
            )
            devicesListener = nil
        }
    }
}
