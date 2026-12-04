import Foundation

/// Pure decoders for the incoming Galaxy Buds TLV status packets.
///
/// Extracted from `BudsManager` so the packet layout can be unit-tested without
/// Bluetooth hardware or actor isolation. Every function takes the current
/// snapshot and returns the updated one; nothing here touches manager state.
enum BudsStatusDecoder {

    // MARK: - Fixed-size status updates

    static func applyingStatusUpdate(
        _ payload: Data,
        to status: BudsStatus,
        legacy: Bool
    ) -> BudsStatus {
        guard payload.count >= 3 else { return status }
        var copy = status
        copy.batteryLeft = Int(payload[1])
        copy.batteryRight = Int(payload[2])
        if !legacy {
            if payload.count > 5 { applyPlacement(payload[5], to: &copy) }
            if payload.count > 6 { copy.batteryCase = Int(payload[6]) }
        }
        return copy
    }

    static func applyingNoiseControlUpdate(_ payload: Data, to status: BudsStatus) -> BudsStatus {
        guard !payload.isEmpty,
              let mode = NoiseControlMode(rawValue: Int(payload[0])) else {
            return status
        }
        var copy = status
        copy.noiseControlMode = mode
        return copy
    }

    // MARK: - Extended status

    static func applyingExtendedStatus(
        _ payload: Data,
        to status: BudsStatus,
        legacy: Bool
    ) -> BudsStatus {
        var copy = status
        if legacy {
            applyLegacyExtendedStatus(payload, into: &copy)
        } else {
            applyModernExtendedStatus(payload, into: &copy)
        }
        return copy
    }

    private static func applyLegacyExtendedStatus(_ payload: Data, into status: inout BudsStatus) {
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

    private static func applyModernExtendedStatus(_ payload: Data, into status: inout BudsStatus) {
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
        applySoundAndAncDetails(payload, into: &status)
    }

    private static func applySoundAndAncDetails(_ payload: Data, into status: inout BudsStatus) {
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
        if let value = byte(24) { status.ancLevel = value }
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

    private static func cycle(amb: Bool, off: Bool, anc: Bool) -> NoiseControlCycle {
        if anc && off { return .ancOff }
        if amb && off { return .ambientOff }
        return .ancAmbient
    }

    private static func applyPlacement(_ byte: UInt8, to status: inout BudsStatus) {
        status.placementLeft = BudsStatus.Placement(rawValue: Int(byte >> 4)) ?? .unknown
        status.placementRight = BudsStatus.Placement(rawValue: Int(byte & 0x0F)) ?? .unknown
        status.isLeftWearing = status.placementLeft == .wearing
        status.isRightWearing = status.placementRight == .wearing
        status.isLeftCharging = status.placementLeft.isInCase
        status.isRightCharging = status.placementRight.isInCase
    }

    // MARK: - Debug / serial / fit

    static func applyingGetAllData(_ payload: Data, to status: BudsStatus) -> BudsStatus {
        guard let version = firmwareBuildName(in: payload) else { return status }
        var copy = status
        copy.softwareVersion = version
        return copy
    }

    static func applyingSerialNumber(_ payload: Data, to status: BudsStatus) -> BudsStatus {
        guard payload.count >= 22 else { return status }
        func ascii(_ range: Range<Int>) -> String {
            let slice = payload[
                (payload.startIndex + range.lowerBound)..<(payload.startIndex + range.upperBound)]
            return String(decoding: slice.filter { $0 != 0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
        }
        var copy = status
        copy.serialLeft = ascii(0..<11)
        copy.serialRight = ascii(11..<22)
        return copy
    }

    static func applyingFitResult(_ payload: Data, to status: BudsStatus) -> BudsStatus {
        guard payload.count >= 2 else { return status }
        var copy = status
        copy.fitLeft = BudsStatus.FitResult(rawValue: Int(payload[0])) ?? .unknown
        copy.fitRight = BudsStatus.FitResult(rawValue: Int(payload[1])) ?? .unknown
        return copy
    }

    // MARK: - Custom equalizer

    static func applyingCustomEqualizerData(_ payload: Data, to status: BudsStatus) -> BudsStatus {
        guard payload.count >= 2 else { return status }
        let presetCount = Int(payload[0])
        let bandCount = Int(payload[1])
        guard bandCount > 0, presetCount >= 1 else { return status }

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
            return copy
        }
        let custom = (0..<bandCount).map {
            Int(Int8(bitPattern: payload[customStart + $0]))
        }
        if !custom.allSatisfy({ $0 == 0 }) && copy.customEqualizerBands.allSatisfy({ $0 == 0 }) {
            copy.customEqualizerBands = (0..<9).map {
                custom.indices.contains($0) ? custom[$0] : 0
            }
        }
        return copy
    }

    // MARK: - Firmware

    static func firmwareBuildName(in payload: Data) -> String? {
        let text = String(payload.map { byte -> Character in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : " "
        })
        guard let range = text.range(
            of: "[A-Z][0-9]{3}[A-Z0-9]{8}",
            options: .regularExpression
        ) else { return nil }
        return String(text[range])
    }
}
