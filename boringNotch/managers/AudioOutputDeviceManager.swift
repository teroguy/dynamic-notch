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
            AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, nil, &streamSize)
            guard streamSize > 0 else { continue }

            // Input-only devices still report a stream size but expose zero output channels.
            // Inspect the buffer list instead of guessing from the device name.
            // `streamSize` covers a variable-length AudioBufferList (one AudioBuffer per
            // stream), so allocate the full byte count — capacity: 1 overflows whenever a
            // device exposes two or more output streams (aggregate/HDMI/audio interfaces).
            let rawPointer = UnsafeMutableRawPointer.allocate(
                byteCount: Int(streamSize),
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { rawPointer.deallocate() }
            let bufferListPtr = rawPointer.bindMemory(
                to: AudioBufferList.self,
                capacity: 1
            )
            guard AudioObjectGetPropertyData(dev, &streamAddr, 0, nil, &streamSize, bufferListPtr) == noErr
            else { continue }
            let channelCount = UnsafeMutableAudioBufferListPointer(bufferListPtr)
                .reduce(0) { $0 + Int($1.mNumberChannels) }
            guard channelCount > 0 else { continue }

            // Device Name
            let name = CoreAudioProperty.string(dev, kAudioObjectPropertyName) ?? "Audio Device"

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
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, DispatchQueue.main) { [weak self] _, _ in
            self?.refreshDevices()
        }

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, DispatchQueue.main) { [weak self] _, _ in
            self?.refreshDevices()
        }
    }
}
