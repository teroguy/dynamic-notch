//
//  BoringViewModel.swift
//  boringNotch
//
//  Created by Harsh Vardhan  Goswami  on 04/08/24.
//

import Combine
import Defaults
import SwiftUI

/// Lock-protected holder for `NSEvent` monitors. `BoringViewModel` is `@MainActor`, and a
/// nonisolated `deinit` cannot call an isolated teardown method. Keeping the monitor
/// handles (and their removal) in this nonisolated box guarantees they are removed even
/// when the view model is released without an explicit `destroy()`.
private final class EventMonitorStore: @unchecked Sendable {
    private let lock = NSLock()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    func set(global: Any?, local: Any?) {
        lock.lock()
        let previousGlobal = globalMonitor
        let previousLocal = localMonitor
        globalMonitor = global
        localMonitor = local
        lock.unlock()

        // Remove the previous pair outside the lock; `removeMonitor` may call back.
        if let previousGlobal { NSEvent.removeMonitor(previousGlobal) }
        if let previousLocal { NSEvent.removeMonitor(previousLocal) }
    }

    func removeAll() {
        lock.lock()
        let global = globalMonitor
        let local = localMonitor
        globalMonitor = nil
        localMonitor = nil
        lock.unlock()

        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
    }

    deinit { removeAll() }
}

@MainActor
class BoringViewModel: NSObject, ObservableObject {
    let coordinator = BoringViewCoordinator.shared
    let detector = FullscreenMediaDetector.shared

    let animationLibrary: BoringAnimations = .init()
    let animation: Animation?

    @Published var contentType: ContentType = .normal
    @Published private(set) var notchState: NotchState = .closed

    @Published var dragDetectorTargeting: Bool = false
    @Published var generalDropTargeting: Bool = false
    @Published var dropZoneTargeting: Bool = false
    @Published var dropEvent: Bool = false
    @Published var anyDropZoneTargeting: Bool = false
    var cancellables: Set<AnyCancellable> = []
    
    @Published var hideOnClosed: Bool = true

    @Published var edgeAutoOpenActive: Bool = false
    @Published var isHoveringCalendar: Bool = false
    @Published var isBatteryPopoverActive: Bool = false

    @Published var screenUUID: String? {
        didSet { refreshHardwareNotchFlag() }
    }

    /// Cached from the screen's safe-area inset. Views must not query
    /// `NSScreen.screen(withUUID:)` inside `body` on every evaluation.
    @Published private(set) var hasHardwareNotch: Bool = false

    @Published var notchSize: CGSize = getClosedNotchSize()
    @Published var closedNotchSize: CGSize = getClosedNotchSize()
    
    let webcamManager = WebcamManager.shared
    @Published var isCameraExpanded: Bool = false
    @Published var isRequestingAuthorization: Bool = false
    
    func destroy() {
        stopClickOutsideMonitoring()
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }

    init(screenUUID: String? = nil) {
        animation = animationLibrary.animation

        super.init()
        
        self.screenUUID = screenUUID
        notchSize = getClosedNotchSize(screenUUID: screenUUID)
        closedNotchSize = notchSize
        refreshHardwareNotchFlag()

        Publishers.CombineLatest3($dropZoneTargeting, $dragDetectorTargeting, $generalDropTargeting)
            .map { shelf, drag, general in
                shelf || drag || general
            }
            // `assign(to: &$publisher)` holds only the published property strongly, not
            // `self`; `.assign(to:on:self)` would create an unbreakable retain cycle.
            .assign(to: &$anyDropZoneTargeting)
        
        setupDetectorObserver()
    }
    
    private func setupDetectorObserver() {
        // Publisher for the user’s fullscreen detection setting
        let enabledPublisher = Defaults
            .publisher(.hideNotchOption)
            .map(\.newValue)
            .map { $0 != .never }
            .removeDuplicates()

        // Publisher for the current screen UUID (non-nil, distinct)
        let screenPublisher = $screenUUID
            .compactMap { $0 }
            .removeDuplicates()

        // Publisher for fullscreen status dictionary
        let fullscreenStatusPublisher = detector.$fullscreenStatus
            .removeDuplicates()

        // Combine all three: screen UUID, fullscreen status, and enabled setting
        Publishers.CombineLatest3(screenPublisher, fullscreenStatusPublisher, enabledPublisher)
            .map { screenUUID, fullscreenStatus, enabled in
                let isFullscreen = fullscreenStatus[screenUUID] ?? false
                return enabled && isFullscreen
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shouldHide in
                withAnimation(.smooth) {
                    self?.hideOnClosed = shouldHide
                }
            }
            .store(in: &cancellables)
    }

    private func refreshHardwareNotchFlag() {
        let screen = screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        hasHardwareNotch = (screen?.safeAreaInsets.top ?? 0) > 0
    }

    // Computed property for effective notch height
    var effectiveClosedNotchHeight: CGFloat {
        let currentScreen = screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        let noNotchAndFullscreen = hideOnClosed && (currentScreen?.safeAreaInsets.top ?? 0 <= 0 || currentScreen == nil)
        return noNotchAndFullscreen ? 0 : closedNotchSize.height
    }

    var chinHeight: CGFloat {
        if !Defaults[.hideTitleBar] {
            return 0
        }

        guard let currentScreen = screenUUID.flatMap({ NSScreen.screen(withUUID: $0) }) else {
            return 0
        }

        if notchState == .open { return 0 }

        let menuBarHeight = currentScreen.frame.maxY - currentScreen.visibleFrame.maxY
        let currentHeight = effectiveClosedNotchHeight

        if currentHeight == 0 { return 0 }

        return max(0, menuBarHeight - currentHeight)
    }

    func toggleCameraPreview() {
        if isRequestingAuthorization {
            return
        }

        switch webcamManager.authorizationStatus {
        case .authorized:
            if webcamManager.isSessionRunning {
                webcamManager.stopSession()
                isCameraExpanded = false
            } else if webcamManager.cameraAvailable {
                webcamManager.startSession()
                isCameraExpanded = true
            }

        case .denied, .restricted:
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)

                let alert = NSAlert()
                alert.messageText = "Camera Access Required"
                alert.informativeText = "Please allow camera access in System Settings."
                alert.addButton(withTitle: "Open Settings")
                alert.addButton(withTitle: "Cancel")

                if alert.runModal() == .alertFirstButtonReturn {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }

                NSApp.setActivationPolicy(.accessory)
                NSApp.deactivate()
            }

        case .notDetermined:
            isRequestingAuthorization = true
            webcamManager.checkAndRequestVideoAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.isRequestingAuthorization = false
            }

        default:
            break
        }
    }
    
    private let eventMonitorStore = EventMonitorStore()

    deinit {
        // Nonisolated; the store is lock-protected and must remove both monitors even if
        // `destroy()`/`stopClickOutsideMonitoring()` was never called.
        eventMonitorStore.removeAll()
    }

    /// Timestamp of the last automatic `.agents` open caused by an approval/question.
    /// Clicks in the IDE/terminal that happen at that exact moment must not dismiss
    /// the notch before the user can read or answer the prompt.
    private(set) var lastAgentAutoOpenAt: Date?
    private let agentAutoOpenGraceInterval: TimeInterval = 1.5

    var isWithinAgentAutoOpenGraceWindow: Bool {
        guard let lastAgentAutoOpenAt else { return false }
        return Date().timeIntervalSince(lastAgentAutoOpenAt) < agentAutoOpenGraceInterval
    }

    func noteAgentAutoOpen() {
        lastAgentAutoOpenAt = Date()
    }

    func startClickOutsideMonitoring() {
        stopClickOutsideMonitoring()

        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                guard self.notchState == .open,
                      !self.isBatteryPopoverActive,
                      !SharingStateManager.shared.preventNotchClose,
                      !self.isWithinAgentAutoOpenGraceWindow else { return }

                if !self.isMouseHovering() {
                    self.close()
                }
            }
        }

        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self else { return event }
            if self.notchState == .open && !self.isBatteryPopoverActive
                && !SharingStateManager.shared.preventNotchClose
                && !self.isWithinAgentAutoOpenGraceWindow {
                if !self.isMouseHovering() {
                    self.close()
                }
            }
            return event
        }

        eventMonitorStore.set(global: globalMonitor, local: localMonitor)
    }

    func stopClickOutsideMonitoring() {
        eventMonitorStore.removeAll()
    }

    func isMouseHovering(position: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let frame = getScreenFrame(screenUUID) else { return false }

        if notchState == .open {
            let width = notchSize.width
            let bufferX: CGFloat = 10
            let bufferY: CGFloat = 10
            let totalHeight = notchSize.height + 8 + 36 + bufferY
            let minY = frame.maxY - totalHeight
            let maxY = frame.maxY + 4
            let minX = frame.midX - width / 2 - bufferX
            let maxX = frame.midX + width / 2 + bufferX

            return position.y >= minY && position.y <= maxY && position.x >= minX && position.x <= maxX
        } else {
            let buffer: CGFloat = 10
            let minY = frame.maxY - notchSize.height - buffer
            let maxY = frame.maxY + 4
            let minX = frame.midX - notchSize.width / 2 - buffer
            let maxX = frame.midX + notchSize.width / 2 + buffer

            return position.y >= minY && position.y <= maxY && position.x >= minX && position.x <= maxX
        }
    }

    @Published var isPlayerDrawerOpen: Bool = false
    /// The drawer tab currently selected on the player. Lives on the view model so
    /// `currentOpenNotchSize` can size the drawer to the list it actually shows.
    @Published var activePlayerDrawerTab: PlayerDrawerTab = .output

    /// Galaxy Buds split is visible only while connected and not replaced by Mirror.
    var showsBudsInHome: Bool {
        Defaults[.enableGalaxyBudsIntegration]
            && BudsManager.shared.isConnected
            && !(Defaults[.showMirror] && WebcamManager.shared.cameraAvailable && isCameraExpanded)
    }

    var currentOpenNotchSize: CGSize {
        let width: CGFloat
        let height: CGFloat
        switch coordinator.view(for: screenUUID) {
        case .home:
            width = showsBudsInHome ? 552 : 520
            if isPlayerDrawerOpen {
                let count: Int
                switch activePlayerDrawerTab {
                case .output:
                    count = AudioOutputDeviceManager.shared.devices.count
                case .apps:
                    count = AppVolumeMixerManager.shared.apps.count
                case .queue:
                    count = YandexMusicService.shared.queue.count
                }
                let drawerHeight = 36 + min(CGFloat(max(count, 1)) * 36, 145)
                height = 168 + drawerHeight
            } else {
                height = 168
            }
        case .calendar:
            width = 520
            height = 205
        case .weather:
            width = 520
            height = 162
        case .shelf:
            width = 520
            height = 168
        case .agents:
            width = 520
            if AgentManager.shared.sessions.isEmpty {
                height = 150
            } else if AgentManager.shared.pendingApprovalCount > 0 || AgentManager.shared.sessions.count > 1 {
                height = 270
            } else {
                height = 220
            }
        }
        return CGSize(width: width, height: height)
    }

    func open() {
        withAnimation(.spring(response: 0.40, dampingFraction: 0.82, blendDuration: 0)) {
            self.notchSize = currentOpenNotchSize
            self.notchState = .open
        }

        startClickOutsideMonitoring()

        // Force music information update when notch is opened
        MusicManager.shared.forceUpdate()
    }

    func close() {
        // Do not close while a share picker or sharing service is active
        if SharingStateManager.shared.preventNotchClose {
            return
        }

        stopClickOutsideMonitoring()

        withAnimation(.spring(response: 0.42, dampingFraction: 0.88, blendDuration: 0)) {
            self.notchSize = getClosedNotchSize(screenUUID: self.screenUUID)
            self.closedNotchSize = self.notchSize
            self.notchState = .closed
            self.isBatteryPopoverActive = false
            self.coordinator.sneakPeek.show = false
            self.edgeAutoOpenActive = false
            self.isPlayerDrawerOpen = false
        }

        // Preserve tabs that must not be stolen on close. In particular an active
        // agent approval/question must survive so the next open lands back on it.
        let currentView = coordinator.view(for: screenUUID)
        let preservesTab = coordinator.openLastTabByDefault
            || currentView == .agents
            || currentView == .calendar
            || currentView == .weather

        if !preservesTab {
            if !ShelfStateViewModel.shared.isEmpty && Defaults[.openShelfByDefault] {
                coordinator.setView(.shelf, for: screenUUID)
            } else {
                coordinator.setView(.home, for: screenUUID)
            }
        }
    }

    func closeHello() {
        Task { @MainActor in
            withAnimation(animationLibrary.animation) {
                coordinator.helloAnimationRunning = false
                close()
            }
        }
    }
}
