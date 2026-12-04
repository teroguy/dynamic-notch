//
//  MouseScrollService.swift
//  boringNotch
//
//  Smooth and linear scrolling for mouse wheels.
//  Behaviour ported from Vorssaint (https://github.com/vorssaint/vorssaint-utils),
//  GPL-3.0-or-later, Copyright (C) 2026 Vorssaint.
//
//  One event tap handles both features:
//  * Smooth scroll — each wheel tick is swallowed and replayed as a stream of
//    continuous pixel events that ease out, like a trackpad would produce.
//  * Linear scroll — every wheel notch scrolls the same distance regardless of
//    how fast the wheel spins (macOS's wheel acceleration is capped out).
//  Trackpads, Magic Mouse and momentum events are passed through untouched.
//  Nothing (tap or timer) exists while both features are off.
//  Requires Accessibility.
//

import AppKit
import ApplicationServices
import Combine
@preconcurrency import CoreGraphics
import Defaults
import QuartzCore

@MainActor
final class MouseScrollService: NSObject {
    static let shared = MouseScrollService()

    /// True while the event tap is installed.
    private(set) var isRunning = false

    // MARK: Settings (cached so the tap never touches UserDefaults per event)

    private struct Settings: Equatable {
        var invertVertical = false
        var invertHorizontal = false
        var smoothEnabled = false
        var step = ScrollWheelMath.defaultStep
        var response = ScrollWheelMath.defaultResponse
        var coast = ScrollWheelMath.defaultCoast
        var linearEnabled = false
        var linesPerNotch = ScrollWheelMath.defaultLinesPerNotch
        var autoExcludeGames = true
        var excludedApps: Set<String> = []

        var anyEnabled: Bool { invertVertical || invertHorizontal || smoothEnabled || linearEnabled }
        var invertAny: Bool { invertVertical || invertHorizontal }
        var linearCap: Int? { linearEnabled ? linesPerNotch : nil }

        static func current() -> Settings {
            Settings(
                invertVertical: Defaults[.mouseInvertScrollVertical],
                invertHorizontal: Defaults[.mouseInvertScrollHorizontal],
                smoothEnabled: Defaults[.mouseSmoothScrollEnabled],
                step: ScrollWheelMath.sanitizedStep(Defaults[.mouseSmoothScrollStep]),
                response: ScrollWheelMath.sanitizedResponse(Defaults[.mouseSmoothScrollResponse]),
                coast: ScrollWheelMath.sanitizedCoast(Defaults[.mouseSmoothScrollCoast]),
                linearEnabled: Defaults[.mouseLinearScrollEnabled],
                linesPerNotch: ScrollWheelMath.sanitizedLinesPerNotch(Defaults[.mouseLinearScrollLines]),
                autoExcludeGames: Defaults[.mouseAutoExcludeGames],
                excludedApps: Set(Defaults[.mouseExcludedApps].map { $0.lowercased() })
            )
        }
    }

    private var settings = Settings()
    private var pidExclusionCache: [pid_t: Bool] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var lifecycleObservers: [NSObjectProtocol] = []

    // MARK: Tap

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private static let ownProcessID = Int64(getpid())
    /// Timestamp (ns) of the last event carrying a gesture phase — only touch devices emit those.
    private var lastGesturePhaseTimestamp: UInt64?

    // MARK: Glide state

    private var displayLink: CADisplayLink?
    private var frameTimer: Timer?
    private var schedulerDisplayID: CGDirectDisplayID?
    private var engine = ScrollWheelMath.Engine()
    private var targetLatch = ScrollWheelMath.TargetLatch()
    /// Copy of the last wheel event: keeps the window server's routing data so
    /// glide frames can go straight to the receiving app.
    private var targetEvent: CGEvent?
    private var lastFrameTimestamp: TimeInterval?
    private var carryVertical: Double = 0
    private var carryHorizontal: Double = 0
    private var currentFlags: CGEventFlags = []
    private var glideFromContinuous = false

    // MARK: Linear (raw path) state

    private var linearCarryVertical: Double = 0
    private var linearCarryHorizontal: Double = 0

    private override init() {
        super.init()
    }

    // MARK: - Lifecycle

    /// Call once at launch. Observes the preferences and Accessibility grant.
    func start() {
        guard cancellables.isEmpty else { return }
        Defaults.publisher(keys: .mouseInvertScrollVertical, .mouseInvertScrollHorizontal,
                           .mouseSmoothScrollEnabled, .mouseSmoothScrollStep,
                           .mouseSmoothScrollResponse, .mouseSmoothScrollCoast,
                           .mouseLinearScrollEnabled, .mouseLinearScrollLines,
                           .mouseAutoExcludeGames, .mouseExcludedApps)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWithPreferences() }
            .store(in: &cancellables)

        // Accessibility may be granted while the app runs; re-check when it is.
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            lifecycleObservers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pidExclusionCache.removeAll() }
            })
        }
        lifecycleObservers.append(center.addObserver(
            forName: .accessibilityAuthorizationChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithPreferences() }
        })
        lifecycleObservers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithPreferences() }
        })
        lifecycleObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopGlide() }
        })
        lifecycleObservers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine.isActive else { return }
                self.startGlideIfNeeded()
            }
        })
        syncWithPreferences()
    }

    /// Applies the persisted preferences; safe to call repeatedly.
    func syncWithPreferences() {
        settings = Settings.current()
        pidExclusionCache.removeAll()
        if settings.anyEnabled && AXIsProcessTrusted() {
            installTap()
        } else {
            removeTap()
        }
    }

    /// Removes the tap and every observer/subscription (used on termination).
    func shutdown() {
        removeTap()
        let centers: [NotificationCenter] = [.default, NSWorkspace.shared.notificationCenter]
        for observer in lifecycleObservers {
            for center in centers {
                center.removeObserver(observer)
            }
        }
        lifecycleObservers.removeAll()
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }

    private func installTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            isRunning = true
            return
        }
        guard let created = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<MouseScrollService>.fromOpaque(userInfo).takeUnretainedValue()
                // The tap source lives on the main run loop.
                return MainActor.assumeIsolated { service.handle(type: type, event: event) }
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            isRunning = false
            return
        }
        tap = created
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        isRunning = true
    }

    private func removeTap() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
        runLoopSource = nil
        stopGlide()
        linearCarryVertical = 0
        linearCarryHorizontal = 0
        isRunning = false
    }

    // MARK: - Event handling

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS disables taps that stall or when the session locks; re-arm.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stopGlide()
            if settings.anyEnabled, AXIsProcessTrusted(), let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }

        // Our own glide frames coming back through the tap.
        let sourceProcessID = event.getIntegerValueField(.eventSourceUnixProcessID)
        guard event.getIntegerValueField(.eventSourceUserData) != ScrollWheelMath.syntheticTag,
              sourceProcessID != Self.ownProcessID else {
            return Unmanaged.passUnretained(event)
        }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let scrollCount = event.getIntegerValueField(.scrollWheelEventScrollCount)
        let timestamp = Self.nanoseconds()
        let secondsSinceGesturePhase = lastGesturePhaseTimestamp.map {
            Double(timestamp &- $0) / 1_000_000_000.0
        }
        if momentumPhase != 0 || scrollPhase != 0 {
            lastGesturePhaseTimestamp = timestamp
        }
        guard ScrollWheelMath.isMouseWheel(isContinuous: isContinuous,
                                           momentumPhase: momentumPhase,
                                           scrollPhase: scrollPhase,
                                           scrollCount: scrollCount,
                                           secondsSinceLastGesturePhase: secondsSinceGesturePhase) else {
            stopGlide()
            return Unmanaged.passUnretained(event)
        }

        // Control-scroll keeps its native meaning (zoom).
        if event.flags.contains(.maskControl) {
            stopGlide()
            return Unmanaged.passUnretained(event)
        }

        // Excluded apps and games (e.g. War Thunder, which already applies its
        // own -100x scroll multiplier) receive raw hardware wheel events so
        // inversion/smoothing never double-inverts or breaks in-game controls.
        let targetProcessID = event.getIntegerValueField(.eventTargetUnixProcessID)
        if isEventExcluded(targetProcessID: targetProcessID) {
            stopGlide()
            return Unmanaged.passUnretained(event)
        }

        let resolvedPID: pid_t = {
            if let pid = pid_t(exactly: targetProcessID), pid > 0 { return pid }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        }()
        // Creating an `NSEvent` here is comparatively expensive; only the smooth path
        // needs the window number, so skip it when smoothing is off.
        let windowNumber = settings.smoothEnabled ? (NSEvent(cgEvent: event)?.windowNumber ?? 0) : 0

        if settings.smoothEnabled, resolvedPID > 0, windowNumber > 0,
           let template = event.copy() {
            return handleSmooth(event: event, template: template, isContinuous: isContinuous,
                                processID: resolvedPID, windowNumber: windowNumber)
        }

        stopGlide()
        if let cap = settings.linearCap {
            guard applyLinear(to: event, isContinuous: isContinuous, linesPerNotch: cap) else {
                return nil
            }
        } else {
            linearCarryVertical = 0
            linearCarryHorizontal = 0
        }
        if settings.invertAny {
            applyInversion(to: event, isContinuous: isContinuous)
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: Smooth path

    private func handleSmooth(event: CGEvent, template: CGEvent, isContinuous: Bool,
                              processID: pid_t, windowNumber: Int) -> Unmanaged<CGEvent>? {
        let shiftPressed = event.flags.contains(.maskShift)
        let linearCap = settings.linearCap
        let invertVertical = settings.invertVertical ? -1.0 : 1.0
        let invertHorizontal = settings.invertHorizontal ? -1.0 : 1.0
        let vertical: Double
        let horizontal: Double
        let step: Double

        if isContinuous {
            let userStep = Double(settings.step)
            let vFixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let vPoint = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            let hFixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let hPoint = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
            if let linearCap {
                vertical = ScrollWheelMath.linearContinuousDistance(
                    fixedPointDelta: vFixed, pointDelta: vPoint, step: userStep, linesPerNotch: linearCap) * invertVertical
                horizontal = ScrollWheelMath.linearContinuousDistance(
                    fixedPointDelta: hFixed, pointDelta: hPoint, step: userStep, linesPerNotch: linearCap) * invertHorizontal
            } else {
                vertical = ScrollWheelMath.continuousDistance(fixedPointDelta: vFixed, pointDelta: vPoint, step: userStep) * invertVertical
                horizontal = ScrollWheelMath.continuousDistance(fixedPointDelta: hFixed, pointDelta: hPoint, step: userStep) * invertHorizontal
            }
            // Already in pixels.
            step = 1
        } else {
            let vLine = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let vFixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let vPoint = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            let hLine = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            let hFixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let hPoint = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
            var vTicks = ScrollWheelMath.ticks(line: Double(vLine), fixedPoint: vFixed)
            var hTicks = ScrollWheelMath.ticks(line: Double(hLine), fixedPoint: hFixed)
            if let linearCap {
                vTicks = ScrollWheelMath.linearLines(
                    ticks: ScrollWheelMath.discreteTicks(line: vLine, fixedPoint: vFixed, point: vPoint),
                    linesPerNotch: linearCap)
                hTicks = ScrollWheelMath.linearLines(
                    ticks: ScrollWheelMath.discreteTicks(line: hLine, fixedPoint: hFixed, point: hPoint),
                    linesPerNotch: linearCap)
            }
            let axes = ScrollWheelMath.axes(vertical: vTicks, horizontal: hTicks, shiftPressed: shiftPressed)
            vertical = axes.vertical * invertVertical
            horizontal = axes.horizontal * invertHorizontal
            step = Double(settings.step)
        }
        guard vertical != 0 || horizontal != 0 else { return Unmanaged.passUnretained(event) }

        let retargeted = targetLatch.update(.init(point: event.location,
                                                  processID: processID,
                                                  windowNumber: windowNumber))
        targetEvent = template

        // Changing axis intent, device kind or target drops the old tail.
        if currentFlags.contains(.maskShift) != shiftPressed
            || glideFromContinuous != isContinuous || retargeted {
            engine.reset()
            carryVertical = 0
            carryHorizontal = 0
        }
        let verticalDistance = vertical * step
        let horizontalDistance = horizontal * step
        carryVertical = ScrollWheelMath.carry(carryVertical, continuing: verticalDistance)
        carryHorizontal = ScrollWheelMath.carry(carryHorizontal, continuing: horizontalDistance)
        engine.add(vertical: verticalDistance, horizontal: horizontalDistance)
        currentFlags = event.flags
        glideFromContinuous = isContinuous
        startGlideIfNeeded()
        // The tick itself is swallowed; the glide replays its distance.
        return nil
    }

    // MARK: Linear & Inversion (raw) path

    /// Returns false when a sub-notch fraction was carried into the next event
    /// and the current event should be swallowed.
    private func applyLinear(to event: CGEvent, isContinuous: Bool, linesPerNotch: Int) -> Bool {
        // Capture both axes before any set: writing a line delta makes the
        // system rederive its point and fixed-point fields.
        let rawV = ScrollWheelMath.AxisDelta(
            line: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
            point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
            fixedPoint: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        let rawH = ScrollWheelMath.AxisDelta(
            line: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
            point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
            fixedPoint: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
        let linV = ScrollWheelMath.linearDelta(rawV, isContinuous: isContinuous,
                                               linesPerNotch: linesPerNotch, carry: linearCarryVertical)
        let linH = ScrollWheelMath.linearDelta(rawH, isContinuous: isContinuous,
                                               linesPerNotch: linesPerNotch, carry: linearCarryHorizontal)
        linearCarryVertical = linV.carry
        linearCarryHorizontal = linH.carry
        // A fraction of a notch is carried rather than delivered as a no-op event.
        if rawV.hasMovement || rawH.hasMovement, !linV.delta.hasMovement, !linH.delta.hasMovement {
            return false
        }
        if rawV.hasMovement { event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: linV.delta.line) }
        if rawH.hasMovement { event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: linH.delta.line) }
        if isContinuous {
            if rawV.hasMovement {
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: linV.delta.point)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: linV.delta.fixedPoint)
            }
            if rawH.hasMovement {
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: linH.delta.point)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: linH.delta.fixedPoint)
            }
        }
        return true
    }

    private func applyInversion(to event: CGEvent, isContinuous: Bool) {
        let verticalLine = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let verticalPoint = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let verticalFixedPoint = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let horizontalLine = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let horizontalPoint = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let horizontalFixedPoint = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let hasVerticalMovement = verticalLine != 0 || verticalPoint != 0 || verticalFixedPoint != 0
        let hasHorizontalMovement = horizontalLine != 0 || horizontalPoint != 0 || horizontalFixedPoint != 0
        let plan = ScrollWheelMath.inversionPlan(
            hasVerticalMovement: hasVerticalMovement,
            hasHorizontalMovement: hasHorizontalMovement,
            shiftRedirectsVertical: !isContinuous && event.flags.contains(.maskShift),
            invertVertical: settings.invertVertical,
            invertHorizontal: settings.invertHorizontal
        )
        if plan.vertical {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -verticalLine)
            if isContinuous || verticalLine == 0 || verticalPoint != 0 || verticalFixedPoint != 0 {
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -verticalFixedPoint)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -verticalPoint)
            }
        }
        if plan.horizontal {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -horizontalLine)
            if isContinuous || horizontalLine == 0 || horizontalPoint != 0 || horizontalFixedPoint != 0 {
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -horizontalFixedPoint)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -horizontalPoint)
            }
        }
    }

    // MARK: - App & Game Exclusions

    private static let knownGameBundleIDs: Set<String> = [
        "com.gaijinent.warthunder",
        "com.gaijinent.warthunderdl"
    ]

    private func isEventExcluded(targetProcessID: Int64) -> Bool {
        if let targetPID = pid_t(exactly: targetProcessID), targetPID > 0, isProcessExcluded(targetPID) {
            return true
        }
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID > 0,
           isProcessExcluded(frontPID) {
            return true
        }
        return false
    }

    private func isProcessExcluded(_ pid: pid_t) -> Bool {
        if pid == Self.ownProcessID { return false }
        if let cached = pidExclusionCache[pid] { return cached }

        let result = evaluateProcessExclusion(pid)
        pidExclusionCache[pid] = result
        return result
    }

    private func evaluateProcessExclusion(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }

        var candidateIDs = Set<String>()
        var candidateCategories = Set<String>()
        var candidatePaths = [String]()

        if let id = app.bundleIdentifier?.lowercased() {
            candidateIDs.insert(id)
        }
        if let bundleURL = app.bundleURL {
            candidatePaths.append(bundleURL.path.lowercased())
            collectBundleMetadata(from: bundleURL, ids: &candidateIDs, categories: &candidateCategories)
        }
        if let execURL = app.executableURL {
            candidatePaths.append(execURL.path.lowercased())
            collectBundleMetadata(from: execURL, ids: &candidateIDs, categories: &candidateCategories)
        }

        // 1. Explicit user-configured exclusions (by bundle ID or .app path)
        if !settings.excludedApps.isDisjoint(with: candidateIDs) {
            return true
        }
        for excluded in settings.excludedApps {
            if candidatePaths.contains(where: { $0 == excluded || $0.hasPrefix(excluded + "/") }) {
                return true
            }
        }

        // 2. Automatic game detection (War Thunder, Steam games, macOS Games category)
        if settings.autoExcludeGames {
            if candidateCategories.contains("public.app-category.games") {
                return true
            }
            if !Self.knownGameBundleIDs.isDisjoint(with: candidateIDs) {
                return true
            }
            for path in candidatePaths {
                if path.contains("/steamapps/common/")
                    || path.contains("/warthunder.app/")
                    || path.contains("/warthunderlauncher.app/")
                    || path.hasSuffix("/macos/aces") {
                    return true
                }
            }
        }

        return false
    }

    /// Walks up from `url` to inspect every enclosing `.app` bundle (handles
    /// nested game bundles like `WarThunderLauncher.app/Contents/WarThunder.app`).
    private func collectBundleMetadata(from url: URL,
                                       ids: inout Set<String>,
                                       categories: inout Set<String>) {
        var current = url
        while current.path.count > 1 {
            if current.pathExtension.lowercased() == "app" {
                if let bundle = Bundle(url: current) {
                    if let id = bundle.bundleIdentifier?.lowercased() {
                        ids.insert(id)
                    }
                    if let category = (bundle.infoDictionary?["LSApplicationCategoryType"] as? String)?.lowercased() {
                        categories.insert(category)
                    }
                }
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
    }

    // MARK: - Glide scheduling

    private func startGlideIfNeeded() {
        // A live scheduler already ticks at the display rate. Re-scanning every screen
        // on every wheel event only to rediscover the same display is wasted work.
        if displayLink != nil || frameTimer != nil { return }

        let screen = Self.screenWithMouse()
        let displayID = screen.flatMap(Self.displayID(of:))

        stopFrameScheduler()
        if let screen, let displayID {
            let link = screen.displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
            displayLink = link
            schedulerDisplayID = displayID
            link.add(to: .main, forMode: .common)
            return
        }

        lastFrameTimestamp = ProcessInfo.processInfo.systemUptime - ScrollWheelMath.frameInterval
        let timer = Timer(timeInterval: ScrollWheelMath.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitTimerFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        emitTimerFrame()
    }

    private func stopGlide() {
        stopFrameScheduler()
        engine.reset()
        targetLatch.reset()
        targetEvent = nil
        carryVertical = 0
        carryHorizontal = 0
    }

    private func stopFrameScheduler() {
        displayLink?.invalidate()
        displayLink = nil
        schedulerDisplayID = nil
        frameTimer?.invalidate()
        frameTimer = nil
        lastFrameTimestamp = nil
    }

    @objc private func displayLinkDidFire(_ link: CADisplayLink) {
        let firstElapsed = link.targetTimestamp - link.timestamp
        emitFrame(at: link.timestamp,
                  firstElapsed: firstElapsed > 0 ? firstElapsed : ScrollWheelMath.frameInterval)
    }

    private func emitTimerFrame() {
        emitFrame(at: ProcessInfo.processInfo.systemUptime, firstElapsed: ScrollWheelMath.frameInterval)
    }

    private func emitFrame(at timestamp: TimeInterval, firstElapsed: TimeInterval) {
        let elapsed = lastFrameTimestamp.map { timestamp - $0 } ?? firstElapsed
        lastFrameTimestamp = timestamp
        let frame = engine.advance(elapsed: elapsed, response: settings.response, coast: settings.coast)
        if frame.vertical != 0 || frame.horizontal != 0 {
            post(vertical: frame.vertical, horizontal: frame.horizontal, landing: frame.finished)
        }
        if frame.finished {
            stopFrameScheduler()
            targetLatch.reset()
            targetEvent = nil
            carryVertical = 0
            carryHorizontal = 0
        }
    }

    private func post(vertical: Double, horizontal: Double, landing: Bool) {
        let up = landing
            ? (pixels: ScrollWheelMath.finalPixels(vertical, carry: carryVertical), carry: 0.0)
            : ScrollWheelMath.wholePixels(vertical, carry: carryVertical)
        let across = landing
            ? (pixels: ScrollWheelMath.finalPixels(horizontal, carry: carryHorizontal), carry: 0.0)
            : ScrollWheelMath.wholePixels(horizontal, carry: carryHorizontal)
        carryVertical = up.carry
        carryHorizontal = across.carry
        guard up.pixels != 0 || across.pixels != 0 else { return }
        guard let target = targetLatch.target, let event = targetEvent?.copy(),
              let pixels = CGEvent(scrollWheelEvent2Source: nil,
                                   units: .pixel,
                                   wheelCount: 2,
                                   wheel1: Self.pixelField(up.pixels),
                                   wheel2: Self.pixelField(across.pixels),
                                   wheel3: 0) else { return }
        // Keep the original routing metadata, replace every wheel field with a
        // continuous pixel event.
        for field: CGEventField in [
            .scrollWheelEventIsContinuous,
            .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2, .scrollWheelEventDeltaAxis3,
            .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventPointDeltaAxis3,
            .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase, .scrollWheelEventScrollCount,
        ] {
            event.setIntegerValueField(field, value: pixels.getIntegerValueField(field))
        }
        for field: CGEventField in [
            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis3,
        ] {
            event.setDoubleValueField(field, value: pixels.getDoubleValueField(field))
        }
        event.setIntegerValueField(.eventSourceUserData, value: ScrollWheelMath.syntheticTag)
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Self.ownProcessID)
        event.flags = currentFlags
        event.timestamp = pixels.timestamp
        event.postToPid(target.processID)
    }

    // MARK: - Helpers

    private static func pixelField(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(clamping: Int(min(max(value, -1_000_000), 1_000_000)))
    }

    private static func nanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    private static func screenWithMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              number.uint32Value != 0 else { return nil }
        return number.uint32Value
    }
}
