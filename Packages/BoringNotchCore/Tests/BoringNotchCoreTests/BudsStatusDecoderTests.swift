import XCTest
@testable import BoringNotchCore

final class BudsStatusDecoderTests: XCTestCase {

    private func data(_ bytes: [UInt8]) -> Data { Data(bytes) }

    // MARK: - Fixed-size status update

    func testModernStatusUpdateParsesBatteryPlacementAndCase() {
        var status = BudsStatus()
        status.batteryLeft = 1
        status.batteryRight = 2

        let payload = data([0, 45, 50, 0, 0, 0x13, 100])
        let updated = BudsStatusDecoder.applyingStatusUpdate(payload, to: status, legacy: false)

        XCTAssertEqual(updated.batteryLeft, 45)
        XCTAssertEqual(updated.batteryRight, 50)
        XCTAssertEqual(updated.placementLeft, .wearing)
        XCTAssertEqual(updated.placementRight, .inCase)
        XCTAssertFalse(updated.isLeftCharging)
        XCTAssertTrue(updated.isRightCharging)
        XCTAssertEqual(updated.batteryCase, 100)
    }

    func testLegacyStatusUpdateIgnoresPlacementAndCase() {
        let payload = data([0, 45, 50, 0, 0, 0x13, 100])
        let updated = BudsStatusDecoder.applyingStatusUpdate(
            payload, to: BudsStatus(), legacy: true)

        XCTAssertEqual(updated.batteryLeft, 45)
        XCTAssertEqual(updated.batteryRight, 50)
        XCTAssertEqual(updated.placementLeft, .unknown)
        XCTAssertEqual(updated.placementRight, .unknown)
        XCTAssertEqual(updated.batteryCase, 0)
    }

    func testShortStatusUpdateIsIgnored() {
        let initial = BudsStatus()
        let updated = BudsStatusDecoder.applyingStatusUpdate(
            data([0, 45]), to: initial, legacy: false)
        XCTAssertEqual(updated, initial)
    }

    // MARK: - Noise control

    func testNoiseControlUpdate() {
        let updated = BudsStatusDecoder.applyingNoiseControlUpdate(
            data([2]), to: BudsStatus())
        XCTAssertEqual(updated.noiseControlMode, .ambient)
    }

    func testInvalidNoiseControlUpdateKeepsPreviousMode() {
        var initial = BudsStatus()
        initial.noiseControlMode = .anc
        let updated = BudsStatusDecoder.applyingNoiseControlUpdate(data([99]), to: initial)
        XCTAssertEqual(updated.noiseControlMode, .anc)
    }

    // MARK: - Extended status

    func testLegacyExtendedStatus() {
        var payload = [UInt8](repeating: 0, count: 13)
        payload[2] = 70
        payload[3] = 71
        payload[4] = 1
        payload[5] = 1
        payload[6] = 0x11
        payload[7] = 1
        payload[8] = 1
        payload[9] = 4
        payload[10] = 1
        payload[11] = 3
        payload[12] = 0x0F

        let updated = BudsStatusDecoder.applyingExtendedStatus(
            data(payload), to: BudsStatus(), legacy: true)

        XCTAssertEqual(updated.batteryLeft, 70)
        XCTAssertEqual(updated.batteryRight, 71)
        XCTAssertTrue(updated.isCoupled)
        XCTAssertEqual(updated.mainConnection, .left)
        XCTAssertTrue(updated.isLeftWearing)
        XCTAssertTrue(updated.isRightWearing)
        XCTAssertTrue(updated.ambientSoundEnabled)
        XCTAssertTrue(updated.ambientVoiceFocus)
        XCTAssertEqual(updated.ambientSoundVolume, 4)
        XCTAssertEqual(updated.equalizerPreset, .dynamic)
        XCTAssertTrue(updated.touchpadLocked)
    }

    func testModernExtendedStatusParsesSoundAndANCFields() {
        var payload = [UInt8](repeating: 0, count: 40)
        payload[2] = 88
        payload[3] = 77
        payload[4] = 1
        payload[5] = 0
        payload[6] = 0x13
        payload[7] = 90
        payload[9] = 7
        payload[12] = 1
        payload[14] = 3
        payload[19] = 0
        payload[10] = 0x80
        payload[11] = 0x12
        payload[21] = 0b0000_1001
        payload[23] = 5
        payload[24] = 2
        payload[26] = 1
        payload[27] = 5
        payload[32] = 1
        payload[33] = 1
        payload[34] = 0x23
        payload[35] = 2
        payload[36] = 1
        payload[37] = 1

        let updated = BudsStatusDecoder.applyingExtendedStatus(
            data(payload), to: BudsStatus(), legacy: false)

        XCTAssertEqual(updated.batteryLeft, 88)
        XCTAssertEqual(updated.batteryRight, 77)
        XCTAssertEqual(updated.batteryCase, 90)
        XCTAssertEqual(updated.placementLeft, .wearing)
        XCTAssertEqual(updated.placementRight, .inCase)
        XCTAssertEqual(updated.equalizerPreset, .custom)
        XCTAssertTrue(updated.customEqualizerEnabled)
        XCTAssertEqual(updated.noiseControlMode, .anc)
        XCTAssertEqual(updated.deviceColor, .blue)
        XCTAssertTrue(updated.seamlessConnectionEnabled)
        XCTAssertFalse(updated.touchpadLocked)
        XCTAssertEqual(updated.ambientSoundVolume, 5)
        XCTAssertEqual(updated.ancLevel, 2)
        XCTAssertTrue(updated.detectConversations)
        XCTAssertEqual(updated.detectConversationsDuration, 2)
        XCTAssertTrue(updated.ncWithOneEarbud)
        XCTAssertTrue(updated.ambientCustomEnabled)
        XCTAssertEqual(updated.ambientCustomLeft, 2)
        XCTAssertEqual(updated.ambientCustomRight, 3)
        XCTAssertEqual(updated.ambientTone, 2)
        XCTAssertTrue(updated.sidetone)
        XCTAssertFalse(updated.ambientDuringCalls)
    }

    func testModernExtendedStatusShortPayloadLeavesStatusUnchanged() {
        let initial = BudsStatus()
        let updated = BudsStatusDecoder.applyingExtendedStatus(
            data([0, 1, 2, 3, 4]), to: initial, legacy: false)
        XCTAssertEqual(updated, initial)
    }

    // MARK: - Fit / serial / firmware

    func testFitResult() {
        let updated = BudsStatusDecoder.applyingFitResult(data([1, 0]), to: BudsStatus())
        XCTAssertEqual(updated.fitLeft, .good)
        XCTAssertEqual(updated.fitRight, .bad)
    }

    func testShortFitResultIsIgnored() {
        let initial = BudsStatus()
        let updated = BudsStatusDecoder.applyingFitResult(data([1]), to: initial)
        XCTAssertEqual(updated, initial)
    }

    func testSerialNumber() {
        var payload = [UInt8](repeating: 0, count: 22)
        let left = Array("SERIALLEFT1".utf8)
        let right = Array("SERIALRGHT2".utf8)
        payload.replaceSubrange(0..<11, with: left)
        payload.replaceSubrange(11..<22, with: right)

        let updated = BudsStatusDecoder.applyingSerialNumber(data(payload), to: BudsStatus())
        XCTAssertEqual(updated.serialLeft, "SERIALLEFT1")
        XCTAssertEqual(updated.serialRight, "SERIALRGHT2")
    }

    func testFirmwareBuildNameExtraction() {
        let payload = data(Array("prefix X123ABCDEFGH suffix".utf8))
        XCTAssertEqual(BudsStatusDecoder.firmwareBuildName(in: payload), "X123ABCDEFGH")
    }

    func testFirmwareBuildNameMissing() {
        XCTAssertNil(BudsStatusDecoder.firmwareBuildName(in: data(Array("nothing here".utf8))))
    }

    func testGetAllDataUsesFirmwareName() {
        let payload = data(Array("R512ABCDEFGH".utf8))
        let updated = BudsStatusDecoder.applyingGetAllData(payload, to: BudsStatus())
        XCTAssertEqual(updated.softwareVersion, "R512ABCDEFGH")
    }

    // MARK: - Custom equalizer

    func testCustomEqualizerPayload() {
        var payload: [UInt8] = [2, 9]
        payload += (1...9).map { UInt8($0) }      // preset curve
        payload += (11...19).map { UInt8($0) }    // custom curve

        let updated = BudsStatusDecoder.applyingCustomEqualizerData(
            data(payload), to: BudsStatus())

        XCTAssertEqual(updated.presetEqualizerCurves.count, 2)
        XCTAssertEqual(updated.customEqualizerBands, Array(11...19))
    }

    func testCustomEqualizerDoesNotOverwriteExistingCustomBands() {
        var initial = BudsStatus()
        initial.customEqualizerBands = Array(repeating: 5, count: 9)

        var payload: [UInt8] = [1, 9]
        payload += (11...19).map { UInt8($0) }

        let updated = BudsStatusDecoder.applyingCustomEqualizerData(data(payload), to: initial)
        XCTAssertEqual(updated.customEqualizerBands, Array(repeating: 5, count: 9))
    }
}
