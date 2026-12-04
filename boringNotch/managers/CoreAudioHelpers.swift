//
//  CoreAudioHelpers.swift
//  boringNotch
//
//  Shared CoreAudio property boilerplate. VolumeManager, AudioOutputDeviceManager,
//  AppVolumeMixerManager and the Process Tap engine all need the same
//  AudioObjectPropertyAddress + pointer dance; keep it in one place.
//

import CoreAudio
import Foundation

enum CoreAudioProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var address = address(selector, scope: scope, element: element)
        return AudioObjectHasProperty(objectID, &address)
    }

    static func get<T>(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        into value: inout T
    ) -> OSStatus {
        var address = address(selector, scope: scope, element: element)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, pointer)
        }
    }

    static func set<T>(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        to value: inout T
    ) -> OSStatus {
        var address = address(selector, scope: scope, element: element)
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafePointer(to: &value) { pointer in
            AudioObjectSetPropertyData(objectID, &address, 0, nil, size, pointer)
        }
    }

    /// Reads an AudioObjectID array property (device list, process object list, …).
    /// The list can change between the size query and the read; retry on a size
    /// mismatch and trim trailing entries instead of returning stale zero IDs.
    static func audioObjectArray(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        var address = address(selector, scope: scope)
        let elementSize = MemoryLayout<AudioObjectID>.size

        for _ in 0..<3 {
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size) == noErr else {
                return nil
            }
            guard size > 0 else { return [] }

            var values = [AudioObjectID](repeating: 0, count: Int(size) / elementSize)
            let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &values)
            if status == noErr {
                let count = min(values.count, Int(size) / elementSize)
                return Array(values.prefix(count))
            }
            guard status == kAudioHardwareBadPropertySizeError else { return nil }
        }
        return nil
    }

    /// Reads a CFString-typed property (device UID, device name, tap UID, …).
    static func string(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> String? {
        var address = address(selector, scope: scope)
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfString) == noErr else {
            return nil
        }
        return cfString?.takeRetainedValue() as String?
    }
}
