//
//  boringNotchApp.swift
//  boringNotchApp
//
//  Created by Harsh Vardhan  Goswami  on 02/08/24.
//

import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI

@main
struct DynamicNotchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Default(.menubarIcon) var showMenuBarIcon
    @Environment(\.openWindow) var openWindow

    init() {
        // A crash-guard child relaunches this binary only to restore mouse
        // acceleration values; it must exit before anything else starts.
        MouseAccelerationGuard.runIfRequestedAndExit()

        signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        MenuBarExtra("boring.notch", systemImage: "sparkle", isInserted: $showMenuBarIcon) {
            Button(String(localized: "Settings")) {
                DispatchQueue.main.async {
                    SettingsWindowController.shared.showWindow()
                }
            }
            .keyboardShortcut(KeyEquivalent(","), modifiers: .command)
            Divider()
            Button(String(localized: "Restart Boring Notch")) {
                ApplicationRelauncher.restart()
            }
            Button(String(localized: "Quit"), role: .destructive) {
                NSApplication.shared.terminate(self)
            }
            .keyboardShortcut(KeyEquivalent("Q"), modifiers: .command)
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [String: NSWindow] = [:] // UUID -> NSWindow
    var viewModels: [String: BoringViewModel] = [:] // UUID -> BoringViewModel
    var window: NSWindow?
    let vm: BoringViewModel = .init()
    let coordinator = BoringViewCoordinator.shared
    var quickShareService = QuickShareService.shared
    var whatsNewWindow: NSWindow?
    private var previousScreens: [NSScreen]?
    private var onboardingWindowController: NSWindowController?
    private var onboardingStep: OnboardingStep?
    private var screenLockedObserver: Any?
    private var screenUnlockedObserver: Any?
    private var isScreenLocked: Bool = false
    private var windowScreenDidChangeObservers: [ObjectIdentifier: Any] = [:]
    private var notificationObservers: [NSObjectProtocol] = []
    private var sigtermSource: DispatchSourceSignal?
    private var agentIntegrationObserver: AnyCancellable?
    private var budsIntegrationObserver: AnyCancellable?
    private var deprecationStatusObserver: AnyCancellable?
    private var dragDetector: DragDetector?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        // Block-based observers are not removed by `removeObserver(self)`; keep their
        // tokens so they do not outlive the delegate.
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        if let observer = screenLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenLockedObserver = nil
        }
        if let observer = screenUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenUnlockedObserver = nil
        }
        MusicManager.shared.destroy()
        cleanupDragDetectors()
        cleanupWindows()
        XPCHelperClient.shared.stopMonitoringAccessibilityAuthorization()
        // Destroy every private process tap synchronously; otherwise a muted tap
        // could outlive the app and silence an application's audio.
        MainActor.assumeIsolated {
            AppVolumeMixerManager.shared.stopAll()
            BudsManager.shared.shutdown()
        }
        AgentServer.shared.stop()
        MouseScrollService.shared.shutdown()
        MouseAccelerationService.shared.shutdown()
        MainActor.assumeIsolated {
            AudioOutputDeviceManager.shared.removeListeners()
            VolumeManager.shared.shutdown()
            ShelfItemViewModel.releaseAllCopiedSecurityScopes()
        }
    }

    @MainActor
    func onScreenLocked(_ notification: Notification) {
        isScreenLocked = true
        if !Defaults[.showOnLockScreen] {
            cleanupWindows()
        } else {
            enableSkyLightOnAllWindows()
        }
    }

    @MainActor
    func onScreenUnlocked(_ notification: Notification) {
        isScreenLocked = false
        if !Defaults[.showOnLockScreen] {
            adjustWindowPosition(changeAlpha: true)
        } else {
            disableSkyLightOnAllWindows()
        }
    }
    
    @MainActor
    private func enableSkyLightOnAllWindows() {
        if Defaults[.showOnAllDisplays] {
            windows.values.forEach { window in
                if let skyWindow = window as? BoringNotchSkyLightWindow {
                    skyWindow.enableSkyLight()
                }
            }
        } else {
            if let skyWindow = window as? BoringNotchSkyLightWindow {
                skyWindow.enableSkyLight()
            }
        }
    }
    
    @MainActor
    private func disableSkyLightOnAllWindows() {
        // Delay disabling SkyLight to avoid flicker during unlock transition
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            await MainActor.run {
                if Defaults[.showOnAllDisplays] {
                    self.windows.values.forEach { window in
                        if let skyWindow = window as? BoringNotchSkyLightWindow {
                            skyWindow.disableSkyLight()
                        }
                    }
                } else {
                    if let skyWindow = self.window as? BoringNotchSkyLightWindow {
                        skyWindow.disableSkyLight()
                    }
                }
            }
        }
    }

    private func cleanupWindows(shouldInvert: Bool = false) {
        let shouldCleanupMulti = shouldInvert ? !Defaults[.showOnAllDisplays] : Defaults[.showOnAllDisplays]

        if shouldCleanupMulti {
            for uuid in Array(windows.keys) {
                guard let window = windows[uuid] else { continue }
                teardownWindow(window, viewModel: viewModels[uuid])
                windows.removeValue(forKey: uuid)
                viewModels.removeValue(forKey: uuid)
            }
        } else if let window = window {
            // `vm` is reused when the single-display window is recreated, so do not
            // `destroy()` it here. Its click-outside monitors, however, belong to the
            // window being torn down and must not outlive it.
            vm.stopClickOutsideMonitoring()
            teardownWindow(window, viewModel: nil)
            self.window = nil
        }
    }

    /// Releases everything a notch window owns: click-outside monitors, Combine
    /// subscriptions, SkyLight state and the hosted SwiftUI hierarchy. Window
    /// instances are retained by `NotchSpaceManager`, so simply closing them leaks.
    @MainActor
    private func teardownWindow(_ window: NSWindow, viewModel: BoringViewModel?) {
        viewModel?.destroy()
        if let skyWindow = window as? BoringNotchSkyLightWindow {
            skyWindow.disableSkyLight()
        }
        removeScreenDidChangeObserver(for: window)
        NotchSpaceManager.shared.notchSpace.windows.remove(window)
        window.contentView = nil
        window.close()
    }

    private func cleanupDragDetectors() {
        dragDetector?.stopMonitoring()
        dragDetector = nil
    }

    private func setupDragDetectors() {
        guard Defaults[.expandedDragDetection] else {
            cleanupDragDetectors()
            return
        }

        var regions: [String: CGRect] = [:]
        let screens: [NSScreen]
        if Defaults[.showOnAllDisplays] {
            screens = NSScreen.screens
        } else if let preferredScreen = window?.screen
            ?? NSScreen.screen(withUUID: coordinator.selectedScreenUUID)
            ?? NSScreen.main {
            screens = [preferredScreen]
        } else {
            screens = []
        }

        for screen in screens {
            guard let uuid = screen.displayUUID else { continue }
            let screenFrame = screen.frame
            regions[uuid] = CGRect(
                x: screenFrame.midX - openNotchSize.width / 2,
                y: screenFrame.maxY - openNotchSize.height,
                width: openNotchSize.width,
                height: openNotchSize.height
            )
        }

        guard !regions.isEmpty else {
            cleanupDragDetectors()
            return
        }

        if let detector = dragDetector {
            detector.updateRegions(regions)
        } else {
            // One detector for every display: 3 global monitors total, regardless of
            // how many screens are attached.
            let detector = DragDetector(notchRegions: regions)
            detector.onDragEntersNotchRegion = { [weak self] uuid in
                Task { @MainActor in
                    self?.handleDragEntersNotchRegion(onScreenUUID: uuid)
                }
            }
            detector.startMonitoring()
            dragDetector = detector
        }
    }

    private func handleDragEntersNotchRegion(onScreenUUID uuid: String) {
        if Defaults[.showOnAllDisplays], let viewModel = viewModels[uuid] {
            coordinator.setView(.shelf, for: uuid)
            viewModel.open()
        } else if !Defaults[.showOnAllDisplays],
                  let windowScreen = window?.screen,
                  windowScreen.displayUUID == uuid {
            coordinator.setView(.shelf, for: vm.screenUUID)
            vm.open()
        }
    }

    private func createBoringNotchWindow(for screen: NSScreen, with viewModel: BoringViewModel) -> NSWindow {
        let rect = NSRect(x: 0, y: 0, width: windowSize.width, height: windowSize.height)
        let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow]
        
        let window = BoringNotchSkyLightWindow(contentRect: rect, styleMask: styleMask, backing: .buffered, defer: false)
        
        // Enable SkyLight only when screen is locked
        if isScreenLocked {
            window.enableSkyLight()
        } else {
            window.disableSkyLight()
        }

        window.contentView = NSHostingView(
            rootView: ContentView()
                .environmentObject(viewModel)
        )

        window.orderFrontRegardless()
        NotchSpaceManager.shared.notchSpace.windows.insert(window)

        // Observe when the window's screen changes so we can update drag detectors.
        // Keep one observer per window so multi-display mode never overwrites (and leaks) another window's token.
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.setupDragDetectors()
                }
        }
        windowScreenDidChangeObservers[ObjectIdentifier(window)] = observer
        return window
    }

    private func removeScreenDidChangeObserver(for window: NSWindow) {
        if let observer = windowScreenDidChangeObservers.removeValue(forKey: ObjectIdentifier(window)) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    @MainActor
    private func positionWindow(_ window: NSWindow, on screen: NSScreen, changeAlpha: Bool = false) {
        if changeAlpha {
            window.alphaValue = 0
        }

        let screenFrame = screen.frame
        window.setFrameOrigin(
            NSPoint(
                x: screenFrame.origin.x + (screenFrame.width / 2) - window.frame.width / 2,
                y: screenFrame.origin.y + screenFrame.height - window.frame.height
            ))
        window.alphaValue = 1
    }

    func applicationDidFinishLaunching(_ notification: Notification) {

        // Exit cleanly on SIGTERM (launchd, kill, installer scripts) instead of requiring SIGKILL,
        // so children and observers are torn down by applicationWillTerminate.
        signal(SIGTERM, SIG_IGN)
        let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigtermSource.setEventHandler {
            NSApp.terminate(nil)
        }
        sigtermSource.resume()
        self.sigtermSource = sigtermSource

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenConfigurationDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.selectedScreenChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.adjustWindowPosition(changeAlpha: true)
                self?.setupDragDetectors()
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.notchHeightChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.adjustWindowPosition()
                self?.setupDragDetectors()
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.automaticallySwitchDisplayChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.window != nil else { return }
                self.window?.alphaValue = self.coordinator.selectedScreenUUID == self.coordinator.preferredScreenUUID ? 1 : 0
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.showOnAllDisplaysChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.cleanupWindows(shouldInvert: true)
                self.adjustWindowPosition(changeAlpha: true)
                self.setupDragDetectors()
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.expandedDragDetectionChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.setupDragDetectors()
            }
        })

        // Use closure-based observers for DistributedNotificationCenter and keep tokens for removal
        screenLockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsLocked"),
            object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor in
                    self?.onScreenLocked(notification)
                }
        }

        screenUnlockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsUnlocked"),
            object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor in
                    self?.onScreenUnlocked(notification)
                }
        }

        KeyboardShortcuts.onKeyDown(for: .toggleSneakPeek) { [weak self] in
            guard let self = self else { return }
            if Defaults[.sneakPeekStyles] == .inline {
                let newStatus = !self.coordinator.expandingView.show
                self.coordinator.toggleExpandingView(status: newStatus, type: .music)
            } else {
                self.coordinator.toggleSneakPeek(
                    status: !self.coordinator.sneakPeek.show,
                    type: .music,
                    duration: 3.0
                )
            }
        }

        KeyboardShortcuts.onKeyDown(for: .toggleNotchOpen) { [weak self] in
            Task { [weak self] in
                guard let self = self else { return }

                let mouseLocation = NSEvent.mouseLocation

                var viewModel = self.vm

                if Defaults[.showOnAllDisplays] {
                    for screen in NSScreen.screens {
                        if screen.frame.contains(mouseLocation) {
                            if let uuid = screen.displayUUID, let screenViewModel = self.viewModels[uuid] {
                                viewModel = screenViewModel
                                break
                            }
                        }
                    }
                }

                switch viewModel.notchState {
                case .closed:
                    await MainActor.run {
                        viewModel.open()
                    }
                case .open:
                    await MainActor.run {
                        viewModel.close()
                    }
                }
            }
        }

        if !Defaults[.showOnAllDisplays] {
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                let viewModel = self.vm
                let window = createBoringNotchWindow(for: screen, with: viewModel)
                self.window = window
                adjustWindowPosition(changeAlpha: true)
            } else {
                // Headless / clamshell / disconnected display at launch: never force-unwrap.
                // screenConfigurationDidChange creates the window as soon as a screen appears.
                print("[AppDelegate] No screens available at launch; deferring notch window creation")
            }
        } else {
            adjustWindowPosition(changeAlpha: true)
        }

        setupDragDetectors()

        if coordinator.firstLaunch {
            DispatchQueue.main.async {
                self.showOnboardingWindow()
            }
            playWelcomeSound()
        } else if MusicManager.shared.isDeprecationStatusResolved {
            showMusicPermissionOnboardingIfNeeded()
        } else {
            // The deprecation probe runs asynchronously inside MusicManager.init(). Reading
            // isNowPlayingDeprecated right now would always see the default false, so wait
            // for the probe to resolve before deciding about the .musicPermission step.
            deprecationStatusObserver = MusicManager.shared.$isDeprecationStatusResolved
                .receive(on: DispatchQueue.main)
                .sink { [weak self] resolved in
                    guard resolved, let self = self else { return }
                    self.showMusicPermissionOnboardingIfNeeded()
                    self.deprecationStatusObserver = nil
                }
        }

        previousScreens = NSScreen.screens

        // Stage-2 forced Antigravity approvals on for every install. Antigravity IDE's
        // Turbo/Review policy cannot be detected from hooks, so restore the opt-in
        // default once; questions and Claude approvals are unaffected.
        if !Defaults[.didMigrateAntigravityApprovalDefaultV2] {
            Defaults[.antigravityRequireToolApproval] = false
            Defaults[.didMigrateAntigravityApprovalDefaultV2] = true
        }

        // Defaults reads persisted values only, so an explicit -enableAgentIntegration NO
        // launch argument must be honoured before the persisted flag is consulted. When the
        // override is present the setting is ignored for the whole run (no observer either),
        // so neither the socket server nor the hook files are touched.
        if Self.agentIntegrationDisabledByCLI() {
            print("[AppDelegate] Agent integration disabled by command line override")
        } else {
            if Defaults[.enableAgentIntegration] {
                AgentServer.shared.start()
                AgentHookInstaller.shared.ensureInstalledIfNeeded()
            }

            // Reflect later changes of the setting without requiring an app restart.
            agentIntegrationObserver = Defaults.publisher(.enableAgentIntegration)
                .sink { change in
                    if change.newValue {
                        AgentServer.shared.start()
                        AgentHookInstaller.shared.ensureInstalledIfNeeded()
                    } else {
                        AgentServer.shared.stop()
                    }
                }
        }

        // Galaxy Buds: only prime Bluetooth when already authorized or a saved
        // device exists, so users without Galaxy Buds never see a TCC prompt.
        if Defaults[.enableGalaxyBudsIntegration] {
            MainActor.assumeIsolated {
                BudsManager.shared.startIfAuthorizedOrSaved()
            }
        }
        budsIntegrationObserver = Defaults.publisher(.enableGalaxyBudsIntegration)
            .dropFirst()
            .sink { change in
                Task { @MainActor in
                    if change.newValue {
                        BudsManager.shared.startIfAuthorizedOrSaved()
                    } else {
                        BudsManager.shared.shutdown()
                    }
                }
            }

        // Mouse enhancements (smooth/linear scroll, acceleration off)
        MouseAccelerationService.shared.start()
        MouseScrollService.shared.start()
        _ = YandexMusicService.shared
        _ = WeatherService.shared
    }

    /// Shows the media-permission onboarding step only when NowPlaying is unavailable
    /// and the user actually relies on the NowPlaying controller.
    @MainActor
    private func showMusicPermissionOnboardingIfNeeded() {
        guard MusicManager.shared.isNowPlayingDeprecated,
              Defaults[.mediaController] == .nowPlaying else { return }
        DispatchQueue.main.async {
            self.showOnboardingWindow(step: .musicPermission)
        }
    }

    /// True when the process was launched with an explicit -enableAgentIntegration NO|0|false override.
    private static func agentIntegrationDisabledByCLI() -> Bool {
        let arguments = CommandLine.arguments
        for (index, argument) in arguments.enumerated() {
            let value: String?
            if argument == "-enableAgentIntegration", index + 1 < arguments.count {
                value = arguments[index + 1]
            } else if argument.hasPrefix("-enableAgentIntegration=") {
                value = String(argument.dropFirst("-enableAgentIntegration=".count))
            } else {
                value = nil
            }
            if let value = value {
                return ["NO", "0", "FALSE"].contains(value.uppercased())
            }
        }
        return false
    }

    func playWelcomeSound() {
        let audioPlayer = AudioPlayer()
        audioPlayer.play(fileName: "boring", fileExtension: "m4a")
    }

    @objc func screenConfigurationDidChange() {
        let currentScreens = NSScreen.screens

        let screensChanged =
            currentScreens.count != previousScreens?.count
            || Set(currentScreens.compactMap { $0.displayUUID })
                != Set(previousScreens?.compactMap { $0.displayUUID } ?? [])
            || currentScreens.map(\.frame) != (previousScreens?.map(\.frame) ?? [])

        previousScreens = currentScreens

        if screensChanged {
            DispatchQueue.main.async { [weak self] in
                self?.cleanupWindows()
                self?.adjustWindowPosition()
                self?.setupDragDetectors()
            }
        }
    }

    @objc func adjustWindowPosition(changeAlpha: Bool = false) {
        if Defaults[.showOnAllDisplays] {
            let currentScreenUUIDs = Set(NSScreen.screens.compactMap { $0.displayUUID })

            // Remove windows for screens that no longer exist
            for uuid in Array(windows.keys) where !currentScreenUUIDs.contains(uuid) {
                guard let window = windows[uuid] else { continue }
                teardownWindow(window, viewModel: viewModels[uuid])
                windows.removeValue(forKey: uuid)
                viewModels.removeValue(forKey: uuid)
            }

            // Create or update windows for all screens
            for screen in NSScreen.screens {
                guard let uuid = screen.displayUUID else { continue }
                
                if windows[uuid] == nil {
                    let viewModel = BoringViewModel(screenUUID: uuid)
                    let window = createBoringNotchWindow(for: screen, with: viewModel)

                    windows[uuid] = window
                    viewModels[uuid] = viewModel
                }

                if let window = windows[uuid], let viewModel = viewModels[uuid] {
                    positionWindow(window, on: screen, changeAlpha: changeAlpha)

                    if viewModel.notchState == .closed {
                        viewModel.close()
                    }
                }
            }
        } else {
            let selectedScreen: NSScreen

            if let preferredScreen = NSScreen.screen(withUUID: coordinator.preferredScreenUUID ?? "") {
                coordinator.selectedScreenUUID = coordinator.preferredScreenUUID ?? ""
                selectedScreen = preferredScreen
            } else if Defaults[.automaticallySwitchDisplay], let mainScreen = NSScreen.main,
                      let mainUUID = mainScreen.displayUUID {
                coordinator.selectedScreenUUID = mainUUID
                selectedScreen = mainScreen
            } else {
                if let window = window {
                    window.alphaValue = 0
                }
                return
            }

            vm.screenUUID = selectedScreen.displayUUID
            vm.notchSize = getClosedNotchSize(screenUUID: selectedScreen.displayUUID)

            if window == nil {
                window = createBoringNotchWindow(for: selectedScreen, with: vm)
            }

            if let window = window {
                positionWindow(window, on: selectedScreen, changeAlpha: changeAlpha)

                if vm.notchState == .closed {
                    vm.close()
                }
            }
        }
    }

    @objc func togglePopover(_ sender: Any?) {
        if window?.isVisible == true {
            window?.orderOut(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    private func showOnboardingWindow(step: OnboardingStep = .welcome) {
        if onboardingWindowController != nil, onboardingStep != step {
            // A different step was requested (e.g. .musicPermission) after the window
            // was already created: rebuild its content so the new step is honored.
            dismissOnboardingWindow()
        }

        if onboardingWindowController == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.center()
            window.title = "Onboarding"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.contentView = NSHostingView(
                rootView: OnboardingView(
                    step: step,
                    onFinish: { [weak self, weak window] in
                        window?.orderOut(nil)
                        window?.close()
                        NSApp.deactivate()
                        self?.dismissOnboardingWindow()
                    },
                    onOpenSettings: { [weak self, weak window] in
                        window?.close()
                        SettingsWindowController.shared.showWindow()
                        self?.dismissOnboardingWindow()
                    }
                ))
            window.isRestorable = false
            window.identifier = NSUserInterfaceItemIdentifier("OnboardingWindow")

            onboardingWindowController = NSWindowController(window: window)
            onboardingStep = step
        }

//        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindowController?.window?.makeKeyAndOrderFront(nil)
        onboardingWindowController?.window?.orderFrontRegardless()
    }

    /// Breaks the NSHostingView → OnboardingView closures → window retain cycle.
    @MainActor
    private func dismissOnboardingWindow() {
        guard let controller = onboardingWindowController else { return }
        controller.window?.contentView = nil
        controller.window?.orderOut(nil)
        onboardingWindowController = nil
        onboardingStep = nil
    }
}

extension Notification.Name {
    static let selectedScreenChanged = Notification.Name("SelectedScreenChanged")
    static let notchHeightChanged = Notification.Name("NotchHeightChanged")
    static let showOnAllDisplaysChanged = Notification.Name("showOnAllDisplaysChanged")
    static let automaticallySwitchDisplayChanged = Notification.Name("automaticallySwitchDisplayChanged")
    static let expandedDragDetectionChanged = Notification.Name("expandedDragDetectionChanged")
}
