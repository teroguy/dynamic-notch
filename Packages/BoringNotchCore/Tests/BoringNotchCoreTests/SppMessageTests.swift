import Foundation
import XCTest

@testable import BoringNotchCore

final class SppMessageTests: XCTestCase {
    func testLegacyRoundTrip() {
        let original = SppMessage(
            messageId: .equalizer,
            payload: Data([0x01, 0x02, 0x03]),
            isResponse: true
        )
        let encoded = original.encode(legacy: true)
        XCTAssertEqual(encoded.first, 0xFE)
        XCTAssertEqual(encoded.last, 0xEE)

        let decoded = SppMessage.decode(encoded)
        XCTAssertEqual(decoded?.messageId, .equalizer)
        XCTAssertEqual(decoded?.payload, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(decoded?.isResponse, true)
    }

    func testStandardRoundTrip() {
        let original = SppMessage(messageId: .noiseControls, payload: Data([0x05]))
        let encoded = original.encode(legacy: false)
        XCTAssertEqual(encoded.first, 0xFD)
        XCTAssertEqual(encoded.last, 0xDD)

        let decoded = SppMessage.decode(encoded)
        XCTAssertEqual(decoded?.messageId, .noiseControls)
        XCTAssertEqual(decoded?.payload, Data([0x05]))
        XCTAssertEqual(decoded?.isResponse, false)
    }

    func testDecodeRejectsShortAndForeignFrames() {
        XCTAssertNil(SppMessage.decode(Data()))
        XCTAssertNil(SppMessage.decode(Data([0xFE, 0x00, 0x01, 0x10]))) // < 5 bytes
        XCTAssertNil(SppMessage.decode(Data([0x00, 0x01, 0x02, 0x03, 0x04])))
        XCTAssertNil(SppMessage.decode(Data([0xFE, 0x00, 0x03, 81, 0x00, 0x00]))) // missing trailer
        XCTAssertNil(SppMessage.decode(Data([0xFD, 0x00, 0x03, 81, 0x00, 0x00])))
    }

    func testDecodeRejectsUnknownMessageId() {
        let original = SppMessage(messageId: .equalizer, payload: Data())
        var encoded = original.encode(legacy: true)
        encoded[3] = 0xFF // not a BudsMessageId
        XCTAssertNil(SppMessage.decode(encoded))
    }

    func testStandardFrameWithOversizedPayloadLengthDoesNotReadPastBuffer() {
        // Header advertises a 100-byte payload but the frame only carries a few bytes.
        var data = Data([0xFD, 0x00, 0x00, 81])
        data[1] = 0x67 // 0x67 | (0x00 << 8) => 103 → payload 100 bytes
        data.append(contentsOf: [0x01, 0x02, 0xDD])
        let decoded = SppMessage.decode(data)
        XCTAssertEqual(decoded?.messageId, BudsMessageId(rawValue: 81))
        XCTAssertEqual(decoded?.payload, Data())
    }

    func testCrcIsComputedOverMessageIdAndPayload() {
        let payload = Data([0x10, 0x20])
        let expected = CRC16.ccitt(Data([BudsMessageId.equalizer.rawValue]) + payload)
        let encoded = SppMessage(messageId: .equalizer, payload: payload).encode(legacy: true)
        let crcLow = UInt16(encoded[encoded.count - 3])
        let crcHigh = UInt16(encoded[encoded.count - 2]) << 8
        XCTAssertEqual(crcLow | crcHigh, expected)
    }
}

final class SppFrameAssemblerTests: XCTestCase {
    private func legacyFrame(_ id: BudsMessageId, payload: Data = Data()) -> Data {
        SppMessage(messageId: id, payload: payload).encode(legacy: true)
    }

    func testExtractsMultipleFramesFromOneChunk() {
        var assembler = SppFrameAssembler()
        let first = legacyFrame(.equalizer, payload: Data([1]))
        let second = legacyFrame(.noiseControls, payload: Data([2]))
        assembler.append(first + second)

        XCTAssertEqual(assembler.nextMessage()?.messageId, .equalizer)
        XCTAssertEqual(assembler.nextMessage()?.messageId, .noiseControls)
        XCTAssertNil(assembler.nextMessage())
    }

    func testFragmentedStreamIsReassembled() {
        var assembler = SppFrameAssembler()
        let frame = legacyFrame(.managerInfo, payload: Data([9, 9, 9]))
        let split = frame.index(frame.startIndex, offsetBy: 3)

        assembler.append(Data(frame[..<split]))
        XCTAssertNil(assembler.nextMessage())
        assembler.append(Data(frame[split...]))

        let message = assembler.nextMessage()
        XCTAssertEqual(message?.messageId, .managerInfo)
        XCTAssertEqual(message?.payload, Data([9, 9, 9]))
    }

    func testGarbageIsSkippedAndNegativeZeroSizeFrameDoesNotWedge() {
        var assembler = SppFrameAssembler()
        // Garbage preamble, then a 0xFD frame whose header size is 0 (frameLength 4),
        // then a valid frame. The assembler must consume the bad bytes and recover.
        var bad = Data([0x00, 0x01, 0x02, 0xFD, 0x00, 0x00, 0x51, 0xDD])
        let valid = legacyFrame(.equalizer, payload: Data([7]))
        bad.append(valid)
        assembler.append(bad)

        let recovered = assembler.nextMessage()
        XCTAssertEqual(recovered?.messageId, .equalizer)
        XCTAssertEqual(recovered?.payload, Data([7]))
        XCTAssertNil(assembler.nextMessage())
    }

    func testOverflowResetsBacklogAndReportsIt() {
        var assembler = SppFrameAssembler(maxBufferSize: 32)
        assembler.append(Data(repeating: 0x33, count: 64))
        XCTAssertTrue(assembler.didResetOnOverflow)
        XCTAssertNil(assembler.nextMessage())

        // The assembler must still be usable after the reset.
        assembler.append(legacyFrame(.equalizer, payload: Data([1])))
        XCTAssertEqual(assembler.nextMessage()?.messageId, .equalizer)
        XCTAssertFalse(assembler.didResetOnOverflow)
    }

    func testResetClearsPartialFrame() {
        var assembler = SppFrameAssembler()
        let frame = legacyFrame(.equalizer, payload: Data([1, 2, 3]))
        assembler.append(Data(frame[..<(frame.startIndex + 2)]))
        XCTAssertNil(assembler.nextMessage())
        assembler.reset()
        XCTAssertNil(assembler.nextMessage())
        XCTAssertFalse(assembler.didResetOnOverflow)
    }
}
