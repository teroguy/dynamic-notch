import XCTest

@testable import BoringNotchCore

final class ScrollWheelMathTests: XCTestCase {
    func testSanitizedSettingsFallBackAndClamp() {
        XCTAssertEqual(ScrollWheelMath.sanitizedStep(0), ScrollWheelMath.defaultStep)
        XCTAssertEqual(ScrollWheelMath.sanitizedStep(-10), ScrollWheelMath.stepRange.lowerBound)
        XCTAssertEqual(ScrollWheelMath.sanitizedStep(9_999), ScrollWheelMath.stepRange.upperBound)
        XCTAssertEqual(ScrollWheelMath.sanitizedLinesPerNotch(0), ScrollWheelMath.defaultLinesPerNotch)
        XCTAssertEqual(ScrollWheelMath.sanitizedLinesPerNotch(50), ScrollWheelMath.linesPerNotchRange.upperBound)
    }

    func testTickConversions() {
        XCTAssertEqual(ScrollWheelMath.ticks(line: 3, fixedPoint: 0), 3)
        XCTAssertEqual(ScrollWheelMath.ticks(line: 3, fixedPoint: 0.25), 0.25)
        XCTAssertEqual(ScrollWheelMath.discreteTicks(line: -2, fixedPoint: 0, point: 0), -1)
        XCTAssertEqual(ScrollWheelMath.discreteTicks(line: 0, fixedPoint: 0, point: 33),
                       3.3, accuracy: 0.0001)
    }

    func testContinuousDistanceScalesWithStep() {
        let base = ScrollWheelMath.continuousDistance(fixedPointDelta: 2, pointDelta: 0, step: 40)
        XCTAssertEqual(base, 20, accuracy: 0.0001) // fixedPoint * pointsPerLine
        let doubled = ScrollWheelMath.continuousDistance(fixedPointDelta: 2, pointDelta: 0, step: 80)
        XCTAssertEqual(doubled, 40, accuracy: 0.0001)
    }

    func testLinearLinesCapsAtOneNotchAndKeepsSign() {
        XCTAssertEqual(ScrollWheelMath.linearLines(ticks: 3, linesPerNotch: 3), 3)
        XCTAssertEqual(ScrollWheelMath.linearLines(ticks: -3, linesPerNotch: 3), -3)
        XCTAssertEqual(ScrollWheelMath.linearLines(ticks: 0.5, linesPerNotch: 4), 2)
        XCTAssertEqual(ScrollWheelMath.linearLines(ticks: 0, linesPerNotch: 4), 0)
    }

    func testWholePixelsCarriesFractionForward() {
        let first = ScrollWheelMath.wholePixels(1.6, carry: 0)
        XCTAssertEqual(first.pixels, 1)
        XCTAssertEqual(first.carry, 0.6, accuracy: 0.0001)

        let second = ScrollWheelMath.wholePixels(1.6, carry: first.carry)
        XCTAssertEqual(second.pixels, 2)
        XCTAssertEqual(second.carry, 0.2, accuracy: 0.0001)
    }

    func testDirectionHelpers() {
        XCTAssertTrue(ScrollWheelMath.directionsOppose(1, -1))
        XCTAssertFalse(ScrollWheelMath.directionsOppose(1, 0))
        XCTAssertEqual(ScrollWheelMath.carry(-2, continuing: 3), 0)
        XCTAssertEqual(ScrollWheelMath.carry(-2, continuing: -3), -2)
    }

    func testShiftMapsVerticalToHorizontal() {
        let mapped = ScrollWheelMath.axes(vertical: 4, horizontal: 0, shiftPressed: true)
        XCTAssertEqual(mapped.vertical, 0)
        XCTAssertEqual(mapped.horizontal, 4)

        let untouched = ScrollWheelMath.axes(vertical: 4, horizontal: 1, shiftPressed: true)
        XCTAssertEqual(untouched.vertical, 4)
        XCTAssertEqual(untouched.horizontal, 1)
    }

    func testFrameDeltaShrinksRemainingAndIsZeroForInvalidInput() {
        let delta = ScrollWheelMath.frameDelta(remaining: 100, elapsed: 1.0 / 60.0, response: 100)
        XCTAssertGreaterThan(delta, 0)
        XCTAssertLessThan(delta, 100)
        XCTAssertEqual(ScrollWheelMath.frameDelta(remaining: 0, elapsed: 1.0 / 60.0, response: 50), 0)
        XCTAssertEqual(ScrollWheelMath.frameDelta(remaining: 10, elapsed: 0, response: 50), 0)
    }

    func testIsMouseWheelClassification() {
        XCTAssertTrue(ScrollWheelMath.isMouseWheel(
            isContinuous: false, momentumPhase: 0, scrollPhase: 0, scrollCount: 0,
            secondsSinceLastGesturePhase: nil))
        XCTAssertFalse(ScrollWheelMath.isMouseWheel(
            isContinuous: true, momentumPhase: 1, scrollPhase: 0, scrollCount: 0,
            secondsSinceLastGesturePhase: nil))
        XCTAssertFalse(ScrollWheelMath.isMouseWheel(
            isContinuous: true, momentumPhase: 0, scrollPhase: 0, scrollCount: 2,
            secondsSinceLastGesturePhase: 0.2))
        XCTAssertTrue(ScrollWheelMath.isMouseWheel(
            isContinuous: true, momentumPhase: 0, scrollPhase: 0, scrollCount: 2,
            secondsSinceLastGesturePhase: 5))
    }
}
