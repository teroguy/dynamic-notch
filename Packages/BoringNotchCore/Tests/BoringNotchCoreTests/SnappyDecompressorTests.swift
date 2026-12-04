import Foundation
import XCTest

@testable import BoringNotchCore

final class SnappyDecompressorTests: XCTestCase {
    private func varint(_ value: Int) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7f)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    /// Literal block of 1...60 bytes.
    private func literal(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count >= 1 && bytes.count <= 60)
        return [UInt8((bytes.count - 1) << 2)] + bytes
    }

    /// Literal block with a 1-byte extended length (61...256 bytes).
    private func longLiteral(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count >= 61 && bytes.count <= 256)
        return [60 << 2, UInt8(bytes.count - 1)] + bytes
    }

    private func stream(_ uncompressedLength: Int, _ body: [UInt8]) -> Data {
        Data(varint(uncompressedLength) + body)
    }

    func testLiteralBlock() {
        let data = stream(5, literal(Array("hello".utf8)))
        XCTAssertEqual(SnappyDecompressor.decompress(data), Data("hello".utf8))
    }

    func testExtendedLiteralBlock() {
        let payload = (0..<200).map { UInt8($0 % 251) }
        let data = stream(payload.count, longLiteral(payload))
        XCTAssertEqual(SnappyDecompressor.decompress(data), Data(payload))
    }

    func testCopyTagRepeatsEarlierBytes() {
        // "ab" then copy length 6 from offset 2 → "abababab"
        var body = literal([0x61, 0x62])
        let copyTag = UInt8(((6 - 1) << 2) | 0x02)
        body += [copyTag, 0x02, 0x00]
        let data = stream(8, body)
        XCTAssertEqual(SnappyDecompressor.decompress(data), Data("abababab".utf8))
    }

    func testEmptyAndTruncatedInputReturnNil() {
        XCTAssertNil(SnappyDecompressor.decompress(Data()))
        // Claims 5 bytes of literal but only carries 2.
        XCTAssertNil(SnappyDecompressor.decompress(stream(5, [0x10, 0x61, 0x62])))
        // Missing the varint terminator.
        XCTAssertNil(SnappyDecompressor.decompress(Data([0x80])))
    }

    func testCopyOffsetBeyondOutputReturnsNil() {
        var body = literal([0x61])
        body += [UInt8(((4 - 1) << 2) | 0x02), 0x05, 0x00] // offset 5, only 1 byte emitted
        XCTAssertNil(SnappyDecompressor.decompress(stream(5, body)))
    }

    func testDeclaredOutputTooLargeReturnsNil() {
        let tooLarge = Data(varint(SnappyDecompressor.maxOutputSize + 1) + literal([0x61]))
        XCTAssertNil(SnappyDecompressor.decompress(tooLarge))
    }

    func testOutputShorterThanDeclaredReturnsPartialPrefix() {
        // Declares 10 bytes but the literal only produces 2: the scanner window may cut
        // a block mid-way, so the decodable prefix is returned rather than dropped.
        XCTAssertEqual(
            SnappyDecompressor.decompress(stream(10, literal([0x61, 0x62]))),
            Data([0x61, 0x62])
        )
    }
}
