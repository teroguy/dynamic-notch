//
//  ScrollWheelMath.swift
//  boringNotch
//
//  Pure math for smooth and linear mouse-wheel scrolling.
//  Ported from Vorssaint (https://github.com/vorssaint/vorssaint-utils),
//  GPL-3.0-or-later, Copyright (C) 2026 Vorssaint.
//

import CoreGraphics
import Foundation

enum ScrollWheelMath {
    // MARK: - Shared constants

    /// Marks scroll events posted by Boring Notch itself, so the tap never
    /// handles its own glide frames a second time.
    static let syntheticTag: Int64 = 0x424E_5343 // "BNSC"

    /// Points in one scroll line. The window server measures the fixed-point
    /// delta in lines.
    static let pointsPerLine: Double = 10

    /// How long after a gesture-phased event a phaseless continuous event is
    /// still attributed to the same touch device.
    static let touchGestureGraceSeconds: TimeInterval = 1.0

    // MARK: - Smooth scroll settings

    static let stepRange = 20...100
    static let defaultStep = 40
    static let responseRange = 0...100
    static let defaultResponse = 65
    static let coastRange = 0...100
    static let defaultCoast = 0

    // MARK: - Linear scroll settings

    static let linesPerNotchRange = 1...10
    static let defaultLinesPerNotch = 3

    // MARK: - Glide timing

    /// The timer is only a wakeup cadence; elapsed time controls the motion.
    static let frameInterval: TimeInterval = 1.0 / 60.0
    /// A long main-thread stall must not dump an entire old tail in one jump.
    static let maximumFrameInterval: TimeInterval = 1.0 / 20.0
    /// Leftovers smaller than this are flushed in one final frame.
    static let finishThreshold: Double = 1.0
    private static let slowResponseTime: TimeInterval = 0.16
    private static let fastResponseTime: TimeInterval = 0.04
    private static let fullCoastStretch = 3.0
    private static let minimumGlideSpeed = 60.0

    // MARK: - Device classification

    /// Discrete events are wheels; continuous events are wheels only when they
    /// carry no gesture phase (how some mouse drivers report their wheels).
    /// Trackpads and Magic Mouse are never touched.
    static func isMouseWheel(isContinuous: Bool,
                             momentumPhase: Int64,
                             scrollPhase: Int64,
                             scrollCount: Int64,
                             secondsSinceLastGesturePhase: TimeInterval?) -> Bool {
        if !isContinuous { return true }
        guard momentumPhase == 0, scrollPhase == 0 else { return false }
        if scrollCount != 0,
           let elapsed = secondsSinceLastGesturePhase,
           elapsed <= touchGestureGraceSeconds {
            return false
        }
        return true
    }

    // MARK: - Sanitizing

    static func sanitizedStep(_ value: Int) -> Int {
        guard value != 0 else { return defaultStep }
        return min(max(value, stepRange.lowerBound), stepRange.upperBound)
    }

    static func sanitizedResponse(_ value: Int) -> Int {
        min(max(value, responseRange.lowerBound), responseRange.upperBound)
    }

    static func sanitizedCoast(_ value: Int) -> Int {
        min(max(value, coastRange.lowerBound), coastRange.upperBound)
    }

    static func sanitizedLinesPerNotch(_ value: Int) -> Int {
        guard value != 0 else { return defaultLinesPerNotch }
        return min(max(value, linesPerNotchRange.lowerBound), linesPerNotchRange.upperBound)
    }

    // MARK: - Tick / distance conversion

    /// Tick count of a discrete wheel event. High-resolution wheels report
    /// fractions in the fixed-point field while the integer field reads 0.
    static func ticks(line: Double, fixedPoint: Double) -> Double {
        fixedPoint != 0 ? fixedPoint : line
    }

    /// Pixel distance a continuous wheel event asks for, scaled by the step.
    static func continuousDistance(fixedPointDelta: Double, pointDelta: Double, step: Double) -> Double {
        guard fixedPointDelta.isFinite, pointDelta.isFinite, step.isFinite else { return 0 }
        let pixels = pointDelta != 0 ? pointDelta : fixedPointDelta * pointsPerLine
        return pixels * (step / Double(defaultStep))
    }

    /// The notch count of a discrete wheel event, ignoring macOS's speed-based
    /// scaling: any event whose line count moves is one whole notch.
    static func discreteTicks(line: Int64, fixedPoint: Double, point: Int64) -> Double {
        if line != 0 { return line > 0 ? 1 : -1 }
        if fixedPoint.isFinite, fixedPoint != 0 { return fixedPoint }
        return Double(point) / pointsPerLine
    }

    /// The notch count of a continuous wheel event, in lines.
    static func continuousTicks(fixedPointDelta: Double, pointDelta: Double) -> Double {
        guard fixedPointDelta.isFinite, pointDelta.isFinite else { return 0 }
        return pointDelta != 0 ? pointDelta / pointsPerLine : fixedPointDelta
    }

    /// Lines an event scrolls under linear scrolling: at most one notch,
    /// multiplied out. The sign is untouched.
    static func linearLines(ticks: Double, linesPerNotch: Int) -> Double {
        guard ticks.isFinite, ticks != 0 else { return 0 }
        let lines = min(abs(ticks), 1) * Double(sanitizedLinesPerNotch(linesPerNotch))
        return ticks < 0 ? -lines : lines
    }

    static func linearContinuousDistance(fixedPointDelta: Double, pointDelta: Double,
                                         step: Double, linesPerNotch: Int) -> Double {
        let lines = linearLines(
            ticks: continuousTicks(fixedPointDelta: fixedPointDelta, pointDelta: pointDelta),
            linesPerNotch: linesPerNotch)
        return continuousDistance(fixedPointDelta: lines, pointDelta: 0, step: step)
    }

    // MARK: - Pixel rounding

    static func wholePixels(_ distance: Double, carry: Double) -> (pixels: Double, carry: Double) {
        let total = distance + carry
        guard total.isFinite else { return (0, 0) }
        let whole = total.rounded(.towardZero)
        return (whole, total - whole)
    }

    static func finalPixels(_ distance: Double, carry: Double) -> Double {
        let total = distance + carry
        guard total.isFinite else { return 0 }
        return total.rounded(.toNearestOrAwayFromZero)
    }

    static func carry(_ current: Double, continuing distance: Double) -> Double {
        directionsOppose(current, distance) ? 0 : current
    }

    static func directionsOppose(_ lhs: Double, _ rhs: Double) -> Bool {
        lhs != 0 && rhs != 0 && (lhs < 0) != (rhs < 0)
    }

    /// A vertical tick with Shift held scrolls sideways. The receiver normally
    /// does that, so a continuous glide must perform it before replacing the tick.
    static func axes(vertical: Double, horizontal: Double, shiftPressed: Bool) -> (vertical: Double, horizontal: Double) {
        guard shiftPressed, vertical != 0, horizontal == 0 else { return (vertical, horizontal) }
        return (0, vertical)
    }

    // MARK: - Glide curve

    /// Exponential decay: two short intervals produce the same remaining
    /// distance as one interval with their combined duration, so the glide has
    /// the same shape at any refresh rate.
    static func frameDelta(remaining: Double, elapsed: TimeInterval,
                           response: Int, coast: Int = 0, glide: Double = 0) -> Double {
        guard remaining.isFinite, remaining != 0, elapsed.isFinite, elapsed > 0 else { return 0 }
        let magnitude = abs(remaining)
        let stretch = coastStretch(coast: coast, remaining: magnitude, glide: glide)
        if magnitude <= finishThreshold / stretch { return remaining }
        let clampedElapsed = min(elapsed, maximumFrameInterval)
        let normalizedResponse = Double(sanitizedResponse(response) - responseRange.lowerBound)
            / Double(responseRange.upperBound - responseRange.lowerBound)
        let responseTime = (slowResponseTime
            - normalizedResponse * (slowResponseTime - fastResponseTime)) * stretch
        let eased = magnitude * (1 - exp(-clampedElapsed / responseTime))
        let emitted = min(magnitude, max(eased, minimumGlideSpeed / stretch * clampedElapsed))
        return remaining < 0 ? -emitted : emitted
    }

    static func coastStretch(coast: Int, remaining: Double, glide: Double) -> Double {
        guard glide.isFinite, glide > remaining, remaining >= 0 else { return 1 }
        let normalizedCoast = Double(sanitizedCoast(coast) - coastRange.lowerBound)
            / Double(coastRange.upperBound - coastRange.lowerBound)
        let travelled = 1 - remaining / glide
        return 1 + normalizedCoast * (fullCoastStretch - 1) * travelled * travelled
    }

    // MARK: - Engine

    struct Frame {
        let vertical: Double
        let horizontal: Double
        let finished: Bool
    }

    /// Per-axis distance budget consumed by animation frames.
    struct Engine {
        private(set) var remainingVertical: Double = 0
        private(set) var remainingHorizontal: Double = 0
        private(set) var glideVertical: Double = 0
        private(set) var glideHorizontal: Double = 0

        var isActive: Bool { remainingVertical != 0 || remainingHorizontal != 0 }

        /// A reversal replaces the old tail so the first opposite tick answers at once.
        mutating func add(vertical: Double, horizontal: Double) {
            Self.add(vertical, to: &remainingVertical, glide: &glideVertical)
            Self.add(horizontal, to: &remainingHorizontal, glide: &glideHorizontal)
        }

        mutating func advance(elapsed: TimeInterval, response: Int, coast: Int) -> Frame {
            let v = ScrollWheelMath.frameDelta(remaining: remainingVertical, elapsed: elapsed,
                                               response: response, coast: coast, glide: glideVertical)
            let h = ScrollWheelMath.frameDelta(remaining: remainingHorizontal, elapsed: elapsed,
                                               response: response, coast: coast, glide: glideHorizontal)
            remainingVertical -= v
            remainingHorizontal -= h
            return Frame(vertical: v, horizontal: h, finished: !isActive)
        }

        mutating func reset() {
            remainingVertical = 0
            remainingHorizontal = 0
            glideVertical = 0
            glideHorizontal = 0
        }

        private static func add(_ distance: Double, to remaining: inout Double, glide: inout Double) {
            guard distance.isFinite, distance != 0 else { return }
            remaining = ScrollWheelMath.directionsOppose(distance, remaining) ? distance : remaining + distance
            glide = abs(remaining)
        }
    }

    // MARK: - Target latch

    struct Target: Equatable {
        let point: CGPoint
        let processID: pid_t
        let windowNumber: Int
    }

    /// Only wheel input updates the target. A tick within the drift tolerance
    /// in the same window extends the glide; otherwise a new glide starts.
    struct TargetLatch {
        static let driftTolerance: CGFloat = 24
        private(set) var target: Target?

        mutating func update(_ input: Target) -> Bool {
            defer { target = input }
            guard let target else { return true }
            return target.processID != input.processID
                || target.windowNumber != input.windowNumber
                || hypot(input.point.x - target.point.x, input.point.y - target.point.y) > Self.driftTolerance
        }

        mutating func reset() { target = nil }
    }

    // MARK: - Linear rewrite of a raw event

    struct AxisDelta: Equatable {
        var line: Int64
        var point: Int64
        var fixedPoint: Double
        var hasMovement: Bool { line != 0 || point != 0 || fixedPoint != 0 }
    }

    /// Fields to write back into a wheel event under linear scrolling, plus the
    /// fraction of a line to carry into the next event.
    static func linearDelta(_ delta: AxisDelta, isContinuous: Bool,
                            linesPerNotch: Int, carry: Double) -> (delta: AxisDelta, carry: Double) {
        let ticks = isContinuous
            ? continuousTicks(fixedPointDelta: delta.fixedPoint, pointDelta: Double(delta.point))
            : discreteTicks(line: delta.line, fixedPoint: delta.fixedPoint, point: delta.point)
        let lines = linearLines(ticks: ticks, linesPerNotch: linesPerNotch)
        let kept = self.carry(carry, continuing: lines)
        if isContinuous {
            let points = wholePixels(lines * pointsPerLine, carry: kept * pointsPerLine)
            let wholeLines = points.pixels / pointsPerLine
            return (AxisDelta(line: Int64(wholeLines.rounded(.towardZero)),
                              point: Int64(points.pixels),
                              fixedPoint: wholeLines),
                    points.carry / pointsPerLine)
        }
        let wholeLines = wholePixels(lines, carry: kept)
        return (AxisDelta(line: Int64(wholeLines.pixels), point: 0, fixedPoint: 0), wholeLines.carry)
    }

    // MARK: - Scroll direction inversion

    struct InversionPlan: Equatable {
        let vertical: Bool
        let horizontal: Bool
    }

    /// Shift redirects a discrete vertical wheel tick sideways above the event tap.
    /// Select the setting for the direction the user will see, while leaving
    /// genuine two-axis events independent.
    static func inversionPlan(hasVerticalMovement: Bool,
                              hasHorizontalMovement: Bool,
                              shiftRedirectsVertical: Bool,
                              invertVertical: Bool,
                              invertHorizontal: Bool) -> InversionPlan {
        let shiftRedirectsVertically = shiftRedirectsVertical
            && hasVerticalMovement
            && !hasHorizontalMovement
        return InversionPlan(
            vertical: hasVerticalMovement
                && (shiftRedirectsVertically ? invertHorizontal : invertVertical),
            horizontal: hasHorizontalMovement && invertHorizontal
        )
    }
}
