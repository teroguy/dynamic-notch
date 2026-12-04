//
//  PanGesture.swift
//  boringNotch
//
//  Created by Richard Kunkli on 21/08/2024.
//

import AppKit
import SwiftUI

enum PanDirection {
    case left, right, up, down

    var isHorizontal: Bool { self == .left || self == .right }
    var sign: CGFloat { (self == .right || self == .down) ? 1 : -1 }

    func signed(from translation: CGSize) -> CGFloat { (isHorizontal ? translation.width : translation.height) * sign }
    func signed(deltaX: CGFloat, deltaY: CGFloat) -> CGFloat { (isHorizontal ? deltaX : deltaY) * sign }
}

extension View {
    /// Single-direction pan gesture (kept for call sites that only need one axis).
    func panGesture(direction: PanDirection, threshold: CGFloat = 4, action: @escaping (CGFloat, NSEvent.Phase) -> Void) -> some View {
        panGesture(directions: [direction], threshold: threshold) { _, translation, phase in
            action(translation, phase)
        }
    }

    /// Multi-direction pan gesture. All directions share ONE scroll monitor, so stacking
    /// gestures no longer installs a separate NSEvent monitor per modifier.
    func panGesture(
        directions: Set<PanDirection>,
        threshold: CGFloat = 4,
        action: @escaping (PanDirection, CGFloat, NSEvent.Phase) -> Void
    ) -> some View {
        self
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard let direction = PanDirection.resolved(directions: directions, deltaX: value.translation.width, deltaY: value.translation.height) else {
                            return
                        }
                        let s = direction.signed(from: value.translation)
                        guard s > 0, s.magnitude >= threshold else { return }
                        action(direction, s.magnitude, .changed)
                    }
                    .onEnded { value in
                        // Resolve from the actual drag so a terminated upward gesture is
                        // not reported as "down" merely because of Set ordering.
                        let direction = PanDirection.resolved(
                            directions: directions,
                            deltaX: value.translation.width,
                            deltaY: value.translation.height
                        ) ?? PanDirection.preferred(in: directions)
                        action(direction, 0, .ended)
                    }
            )
            .background(ScrollMonitor(directions: directions, threshold: threshold, action: action))
    }
}

extension PanDirection {
    /// Stable priority order. `Set.first` is unordered and changes between launches.
    static let stableOrder: [PanDirection] = [.left, .right, .up, .down]

    /// Deterministic fallback when a gesture ends without a resolvable direction.
    static func preferred(in directions: Set<PanDirection>) -> PanDirection {
        stableOrder.first(where: directions.contains) ?? .down
    }

    /// Picks the configured direction that matches the dominant axis and sign of a delta.
    static func resolved(directions: Set<PanDirection>, deltaX: CGFloat, deltaY: CGFloat) -> PanDirection? {
        let absX = abs(deltaX)
        let absY = abs(deltaY)

        if absX > absY {
            let horizontal: PanDirection = deltaX > 0 ? .right : .left
            return directions.contains(horizontal) ? horizontal : nil
        }
        let vertical: PanDirection = deltaY > 0 ? .down : .up
        return directions.contains(vertical) ? vertical : nil
    }
}

private struct ScrollMonitor: NSViewRepresentable {
    let directions: Set<PanDirection>
    let threshold: CGFloat
    let action: (PanDirection, CGFloat, NSEvent.Phase) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.installMonitor(on: view)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(directions: directions, threshold: threshold, action: action)
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.removeMonitor() }

    func makeCoordinator() -> Coordinator {
        Coordinator(directions: directions, threshold: threshold, action: action)
    }

    @MainActor final class Coordinator: NSObject {
        private var directions: Set<PanDirection>
        private var threshold: CGFloat
        private var action: (PanDirection, CGFloat, NSEvent.Phase) -> Void
        private var monitor: Any?
        private var accumulated: CGFloat = 0
        private var active = false
        private var activeDirection: PanDirection?
            private var endTask: Task<Void, Never>?
        private let noiseThreshold: CGFloat = 0.2

        init(directions: Set<PanDirection>, threshold: CGFloat, action: @escaping (PanDirection, CGFloat, NSEvent.Phase) -> Void) {
            self.directions = directions
            self.threshold = threshold
            self.action = action
        }

        /// Applies new gesture settings live, without reinstalling the monitor.
        func update(
            directions: Set<PanDirection>,
            threshold: CGFloat,
            action: @escaping (PanDirection, CGFloat, NSEvent.Phase) -> Void
        ) {
            self.directions = directions
            self.threshold = threshold
            self.action = action
        }

        private func scheduleEndTimeout() {
            // Cancel any existing scheduled end and schedule a new one.
            endTask?.cancel()
            endTask = Task { @MainActor [weak self] in
                // If no new scroll event arrives within this window, consider the gesture ended.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                if self.active {
                    self.action(self.activeDirection ?? PanDirection.preferred(in: self.directions), self.accumulated.magnitude, .ended)
                } else {
                    self.action(PanDirection.preferred(in: self.directions), 0, .ended)
                }
                self.active = false
                self.activeDirection = nil
                self.accumulated = 0
            }
        }

        func installMonitor(on view: NSView) {
            removeMonitor()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self, weak view] event in
                guard let self = self, event.window === view?.window else { return event }
                self.handleScroll(event)
                return event
            }
        }

        func removeMonitor() {
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            accumulated = 0
            active = false
            endTask?.cancel()
            endTask = nil
        }

        private func handleScroll(_ event: NSEvent) {
            if event.phase == .ended || event.momentumPhase == .ended {
                // Cancel the timeout first: it would otherwise fire a second `.ended`
                // 300 ms later.
                endTask?.cancel()
                endTask = nil
                if active {
                    action(activeDirection ?? PanDirection.preferred(in: directions), accumulated.magnitude, .ended)
                } else {
                    action(PanDirection.preferred(in: directions), 0, .ended)
                }
                active = false
                activeDirection = nil
                accumulated = 0
                return
            }

            // Only consider scroll events that are primarily along the configured axis.
            let absDX = abs(event.scrollingDeltaX)
            let absDY = abs(event.scrollingDeltaY)
            // Require the movement along the gesture axis to be at least 1.5x the orthogonal axis.
            let axisDominanceFactor: CGFloat = 1.5
            let isAxisDominant: Bool = absDX > absDY
                ? (absDX >= axisDominanceFactor * absDY)
                : (absDY >= axisDominanceFactor * absDX)
            guard isAxisDominant else { return }

            guard let direction = PanDirection.resolved(
                directions: directions,
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY) else { return }

            // Scale non-precise (mouse wheel) scrolling deltas so they feel similar to
            // trackpad gestures.
            let raw = direction.signed(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
            let s = raw * scale
            guard s.magnitude > noiseThreshold else { return }
            accumulated = s > 0 ? accumulated + s : 0

            if !active && accumulated >= threshold {
                active = true
                activeDirection = direction
                action(direction, accumulated.magnitude, .began)
            } else if active {
                action(activeDirection ?? direction, accumulated.magnitude, .changed)
            }
            // Schedule a timeout to end the gesture if no further scroll events arrive.
            scheduleEndTimeout()
        }
    }
}
