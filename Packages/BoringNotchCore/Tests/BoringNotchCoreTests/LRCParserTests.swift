import XCTest

@testable import BoringNotchCore

final class LRCParserTests: XCTestCase {
    func testParsesTimedLinesSortedByTime() {
        let lrc = """
        [00:12.50] second line
        [00:03.10] first line
        [01:02] third line
        """
        let parsed = LRCParser.parse(lrc)
        XCTAssertEqual(parsed.map { $0.text }, ["first line", "second line", "third line"])
        XCTAssertEqual(parsed[0].time, 3.10, accuracy: 0.001)
        XCTAssertEqual(parsed[1].time, 12.50, accuracy: 0.001)
        XCTAssertEqual(parsed[2].time, 62.0, accuracy: 0.001)
    }

    func testSkipsInvalidAndEmptyLines() {
        let lrc = """
        no timestamp
        [bad:mm] nope
        [00:01.00]
        [00:02.00]   keep me
        """
        let parsed = LRCParser.parse(lrc)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].text, "keep me")
        XCTAssertEqual(parsed[0].time, 2.0, accuracy: 0.001)
    }

    func testHandlesCentisecondsWithOneDigit() {
        let parsed = LRCParser.parse("[00:01.5] half")
        XCTAssertEqual(parsed.first?.time ?? -1, 1.05, accuracy: 0.0001)
    }

    func testEmptyInput() {
        XCTAssertTrue(LRCParser.parse("").isEmpty)
    }
}
