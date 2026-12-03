//
//  ContentView.swift
//  boringNotchApp
//
//  Created by Harsh Vardhan Goswami  on 02/08/24
//  Modified by Richard Kunkli on 24/08/2024.
//

import AVFoundation
import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect

struct NotchContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Canonical closed-notch wing geometry. Every closed live activity must use this
/// container (or these constants) so wings sit symmetrically outside the physical
/// camera housing instead of drifting under it.
enum NotchClosedGeometry {
    static let wingSpacing: CGFloat = 8

    static func wingSideWidth(for notchHeight: CGFloat) -> CGFloat {
        max(0, notchHeight - 12)
    }

    static func centerMaskWidth(for notchWidth: CGFloat) -> CGFloat {
        max(0, notchWidth - cornerRadiusInsets.closed.top)
    }

    /// Width the wings add to the notch chin/menu-bar filler.
    static func wingsContribution(for notchHeight: CGFloat) -> CGFloat {
        2 * wingSideWidth(for: notchHeight) + 20
    }
}

struct ClosedNotchWingsView<LeftContent: View, RightContent: View>: View {
    @EnvironmentObject var vm: BoringViewModel
    private let leftContent: LeftContent
    private let rightContent: RightContent

    init(@ViewBuilder left: () -> LeftContent, @ViewBuilder right: () -> RightContent) {
        self.leftContent = left()
        self.rightContent = right()
    }

    var body: some View {
        let wingWidth = NotchClosedGeometry.wingSideWidth(for: vm.effectiveClosedNotchHeight)
        HStack(spacing: NotchClosedGeometry.wingSpacing) {
            leftContent
                .frame(width: wingWidth, height: wingWidth, alignment: .center)
            Rectangle()
                .fill(.black)
                .frame(width: NotchClosedGeometry.centerMaskWidth(for: vm.closedNotchSize.width))
            rightContent
                .frame(width: wingWidth, height: wingWidth, alignment: .center)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }
}

@MainActor
struct ContentView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var webcamManager = WebcamManager.shared

    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var brightnessManager = BrightnessManager.shared
    @ObservedObject var volumeManager = VolumeManager.shared
    @ObservedObject var agentManager = AgentManager.shared
    @State private var hoverTask: Task<Void, Never>?
    @State private var isHovering: Bool = false
    @State private var anyDropDebounceTask: Task<Void, Never>?
    /// The open tab animates out for a moment after the state flips to `.closed`.
    /// Keep the chin banner unmounted until that transition settles so the two
    /// approval UIs never render at the same time.
    @State private var isNotchClosing = false
    @State private var notchCloseSettleTask: Task<Void, Never>?

    @State private var gestureProgress: CGFloat = .zero

    @State private var haptics: Bool = false

    @Namespace var albumArtNamespace

    @Default(.useMusicVisualizer) var useMusicVisualizer

    @Default(.showNotHumanFace) var showNotHumanFace

    // Shared interactive spring for movement/resizing to avoid conflicting animations
    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)

    private let extendedHoverPadding: CGFloat = 30
    private let zeroHeightHoverPadding: CGFloat = 10

    private var topCornerRadius: CGFloat {
       ((vm.notchState == .open) && Defaults[.cornerRadiusScaling])
                ? cornerRadiusInsets.opened.top
                : cornerRadiusInsets.closed.top
    }

    private var currentNotchShape: NotchShape {
        NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: ((vm.notchState == .open) && Defaults[.cornerRadiusScaling])
                ? cornerRadiusInsets.opened.bottom
                : cornerRadiusInsets.closed.bottom
        )
    }

    /// True while an agent confirmation is waiting on the agents tab. Auto-close
    /// gestures must not dismiss it before the user can act.
    private var hasPendingAgentAttention: Bool {
        coordinator.view(for: vm.screenUUID) == .agents
            && agentManager.pendingApprovalCount > 0
    }

    private var computedChinWidth: CGFloat {
        var chinWidth: CGFloat = vm.closedNotchSize.width

        // Urgent agent approvals beat the passive Buds connect banner.
        if vm.notchState == .closed && Defaults[.agentLiveActivityEnabled]
            && agentManager.latestPendingSession != nil && !vm.hideOnClosed
        {
            chinWidth += NotchClosedGeometry.wingsContribution(for: vm.effectiveClosedNotchHeight)
        } else if coordinator.expandingView.type == .battery && coordinator.expandingView.show
            && vm.notchState == .closed && Defaults[.showPowerStatusNotifications]
        {
            chinWidth = 640
        } else if coordinator.expandingView.type == .buds && coordinator.expandingView.show
            && vm.notchState == .closed && Defaults[.budsShowConnectNotification]
            && !vm.hideOnClosed
        {
            chinWidth = 560
        } else if (!coordinator.expandingView.show || coordinator.expandingView.type == .music)
            && vm.notchState == .closed && (musicManager.isPlaying || !musicManager.isPlayerIdle)
            && coordinator.musicLiveActivityEnabled && !vm.hideOnClosed
            && agentManager.latestPendingSession == nil
        {
            chinWidth += NotchClosedGeometry.wingsContribution(for: vm.effectiveClosedNotchHeight)
        } else if !coordinator.expandingView.show && vm.notchState == .closed
            && (!musicManager.isPlaying && musicManager.isPlayerIdle) && Defaults[.showNotHumanFace]
            && !vm.hideOnClosed
        {
            chinWidth += NotchClosedGeometry.wingsContribution(for: vm.effectiveClosedNotchHeight)
        } else if vm.notchState == .closed && Defaults[.agentLiveActivityEnabled]
            && agentManager.hasActiveSessions && !vm.hideOnClosed
        {
            chinWidth += NotchClosedGeometry.wingsContribution(for: vm.effectiveClosedNotchHeight)
        }

        return chinWidth
    }

    var body: some View {
        // Calculate scale based on gesture progress only
        let gestureScale: CGFloat = {
            guard gestureProgress != 0 else { return 1.0 }
            let scaleFactor = 1.0 + gestureProgress * 0.01
            return max(0.6, scaleFactor)
        }()
        
        ZStack(alignment: .top) {
            VStack(spacing: 8) {
                let mainLayout = NotchLayout()
                    .frame(maxWidth: vm.notchState == .open ? .infinity : nil, alignment: .top)
                    .padding(
                        .horizontal,
                        vm.notchState == .open
                        ? Defaults[.cornerRadiusScaling]
                        ? (cornerRadiusInsets.opened.top) : (cornerRadiusInsets.opened.bottom)
                        : cornerRadiusInsets.closed.bottom
                    )
                    .padding([.horizontal, .bottom], vm.notchState == .open ? 10 : 0)
                    .frame(
                        width: vm.notchState == .open ? vm.notchSize.width : nil,
                        alignment: .top
                    )
                    .background(.black)
                    .clipShape(currentNotchShape)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(.black)
                            .frame(height: 1)
                            .padding(.horizontal, topCornerRadius)
                    }
                    .shadow(
                        color: ((vm.notchState == .open || isHovering) && Defaults[.enableShadow])
                            ? .black.opacity(0.7) : .clear, radius: Defaults[.cornerRadiusScaling] ? 6 : 4
                    )

                mainLayout
                    .frame(
                        width: vm.notchState == .open ? vm.notchSize.width : nil,
                        alignment: .top
                    )
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: NotchContentHeightKey.self,
                                value: geo.size.height
                            )
                        }
                    )
                    .onPreferenceChange(NotchContentHeightKey.self) { newHeight in
                        if newHeight > 0 && vm.notchState == .open && abs(vm.notchSize.height - newHeight) > 1 {
                            vm.notchSize.height = newHeight
                        }
                    }
                    .conditionalModifier(true) { view in
                        let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.8, blendDuration: 0)
                        let closeAnimation = Animation.spring(response: 0.45, dampingFraction: 1.0, blendDuration: 0)
                        
                        return view
                            .animation(vm.notchState == .open ? openAnimation : closeAnimation, value: vm.notchState)
                            .animation(.smooth, value: gestureProgress)
                    }
                    .contentShape(Rectangle())
                    // Hover belongs to the notch itself, never to the outer VStack that
                    // also hosts the chin approval banner. Otherwise reaching for
                    // Allow/Deny auto-opens the notch and removes the banner under the
                    // cursor before the click lands.
                    .onHover { hovering in
                        handleHover(hovering)
                    }
                    .onTapGesture {
                        if vm.notchState == .closed {
                            doOpen()
                        }
                    }
                    .conditionalModifier(Defaults[.enableGestures]) { view in
                        // Both directions share one modifier so only a single NSEvent
                        // scroll monitor is installed per window.
                        let directions: Set<PanDirection> = Defaults[.closeGestureEnabled]
                            ? [.up, .down]
                            : [.down]
                        return view.panGesture(directions: directions) { direction, translation, phase in
                            if direction == .down {
                                handleDownGesture(translation: translation, phase: phase)
                            } else {
                                handleUpGesture(translation: translation, phase: phase)
                            }
                        }
                    }
                    .onChange(of: coordinator.view(for: vm.screenUUID)) { _, newView in
                        if newView != .home {
                            BudsManager.shared.stopTransientModes()
                        }
                        if vm.notchState == .open {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                                vm.notchSize = vm.currentOpenNotchSize
                            }
                        }
                    }
                    .onReceive(BudsManager.shared.$isConnected) { _ in
                        if vm.notchState == .open,
                           coordinator.view(for: vm.screenUUID) == .home {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                                vm.notchSize = vm.currentOpenNotchSize
                            }
                        }
                    }
                    .onChange(of: vm.isCameraExpanded) { _, _ in
                        guard vm.notchState == .open,
                              coordinator.view(for: vm.screenUUID) == .home else { return }
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                            vm.notchSize = vm.currentOpenNotchSize
                        }
                    }
                    .onReceive(AgentManager.shared.$sessions) { _ in
                        if vm.notchState == .open && coordinator.view(for: vm.screenUUID) == .agents {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                                vm.notchSize = vm.currentOpenNotchSize
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenNotchToAgents"))) { notification in
                        // Multi-display setups get one window per screen; only open the screen
                        // that the notification is addressed to. Single-display mode posts no
                        // filter so the one window always responds.
                        if let target = notification.userInfo?["screenUUID"] as? String,
                           !target.isEmpty,
                           let ownUUID = vm.screenUUID,
                           target != ownUUID {
                            return
                        }
                        coordinator.setView(.agents, for: vm.screenUUID)
                        vm.noteAgentAutoOpen()
                        if vm.notchState == .closed {
                            doOpen()
                        } else {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                                vm.notchSize = vm.currentOpenNotchSize
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                        // Never drop a file-share lock here: opening the share picker itself
                        // resigns app activity, and closing the notch would kill the sheet.
                        if !SharingStateManager.shared.isLocked(by: .fileShare) {
                            SharingStateManager.shared.releaseAllLocks()
                        }
                        if vm.notchState == .open && !vm.isBatteryPopoverActive
                            && !SharingStateManager.shared.preventNotchClose
                            && !hasPendingAgentAttention {
                            vm.close()
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                        if vm.notchState == .open && !vm.isBatteryPopoverActive && !SharingStateManager.shared.preventNotchClose {
                            hoverTask?.cancel()
                            hoverTask = Task {
                                try? await Task.sleep(for: .milliseconds(150))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    if self.vm.notchState == .open && !self.vm.isBatteryPopoverActive && !SharingStateManager.shared.preventNotchClose {
                                        self.vm.close()
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: vm.notchState) { _, newState in
                        notchCloseSettleTask?.cancel()
                        if newState == .closed {
                            // Never leave earbuds ringing or fit-testing after the notch
                            // is dismissed.
                            BudsManager.shared.stopTransientModes()
                            // The open tab's scale/opacity transition still runs for a
                            // moment. Delay the chin banner until it is gone.
                            isNotchClosing = true
                            notchCloseSettleTask = Task {
                                // Matches the open tab's 0.35 s removal transition.
                                try? await Task.sleep(for: .milliseconds(400))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    isNotchClosing = false
                                }
                            }
                        } else {
                            isNotchClosing = false
                        }

                        if newState == .closed && isHovering {
                            withAnimation {
                                isHovering = false
                            }
                        }
                    }
                    .onChange(of: vm.isBatteryPopoverActive) {
                        if !vm.isBatteryPopoverActive && !isHovering && vm.notchState == .open && !SharingStateManager.shared.preventNotchClose {
                            hoverTask?.cancel()
                            hoverTask = Task {
                                try? await Task.sleep(for: .milliseconds(100))
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    if !self.vm.isBatteryPopoverActive && !self.isHovering && self.vm.notchState == .open && !SharingStateManager.shared.preventNotchClose {
                                        self.vm.close()
                                    }
                                }
                            }
                        }
                    }
                    .sensoryFeedback(.alignment, trigger: haptics)
                    .contextMenu {
                        Button(String(localized: "Settings")) {
                            DispatchQueue.main.async {
                                SettingsWindowController.shared.showWindow()
                            }
                        }
                        .keyboardShortcut(KeyEquivalent(","), modifiers: .command)
                        //                    Button("Edit") { // Doesnt work....
                        //                        let dn = DynamicNotch(content: EditPanelView())
                        //                        dn.toggle()
                        //                    }
                        //                    .keyboardShortcut("E", modifiers: .command)
                    }
                if vm.chinHeight > 0 && vm.notchState == .closed {
                    Rectangle()
                        .fill(Color.black.opacity(0.01))
                        .frame(width: computedChinWidth, height: vm.chinHeight)
                }

                // Agent approval / question banner below the closed notch. Only one
                // approval surface may exist: the banner is unmounted while the notch
                // opens and until the close transition has settled.
                if vm.notchState == .closed && !isNotchClosing
                    && Defaults[.agentLiveActivityEnabled]
                    && agentManager.hasActiveSessions
                {
                    AgentChinNotificationView(onWillInteract: {
                        hoverTask?.cancel()
                    })
                    .transition(.identity)
                }

                // Floating Bottom Navigation Bar (Separated from notch by 8px gap)
                if vm.notchState == .open {
                    TabSelectionView()
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        .onHover { hovering in
                            handleHover(hovering)
                        }
                }
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .compositingGroup()
        .scaleEffect(
            x: gestureScale,
            y: gestureScale,
            anchor: .top
        )
        .animation(.smooth, value: gestureProgress)
        .background(dragDetector)
        .preferredColorScheme(.dark)
        .environmentObject(vm)
        .onChange(of: vm.anyDropZoneTargeting) { _, isTargeted in
            anyDropDebounceTask?.cancel()

            if isTargeted {
                if vm.notchState == .closed {
                    coordinator.setView(.shelf, for: vm.screenUUID)
                    doOpen()
                }
                return
            }

            anyDropDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }

                if vm.dropEvent {
                    vm.dropEvent = false
                    return
                }

                vm.dropEvent = false
                if !SharingStateManager.shared.preventNotchClose {
                    vm.close()
                }
            }
        }
    }

    @ViewBuilder
    func NotchLayout() -> some View {
        VStack(alignment: .center, spacing: 0) {
            VStack(alignment: .center, spacing: 0) {
                if coordinator.helloAnimationRunning {
                    Spacer()
                    HelloAnimation(onFinish: {
                        vm.closeHello()
                    }).frame(
                        width: getClosedNotchSize(screenUUID: vm.screenUUID).width,
                        height: 80
                    )
                    .padding(.top, 40)
                    Spacer()
                } else {
                    // Urgent agent approvals always win over passive banners.
                    if vm.notchState == .closed && Defaults[.agentLiveActivityEnabled]
                        && agentManager.latestPendingSession != nil && !vm.hideOnClosed
                    {
                        AgentLiveActivityView()
                            .frame(alignment: .center)
                    } else if coordinator.expandingView.type == .battery && coordinator.expandingView.show
                        && vm.notchState == .closed && Defaults[.showPowerStatusNotifications]
                    {
                        HStack(spacing: 0) {
                            HStack {
                                Text(batteryModel.statusText)
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                            }

                            Rectangle()
                                .fill(.black)
                                .frame(width: vm.closedNotchSize.width + 10)

                            HStack {
                                BoringBatteryView(
                                    batteryWidth: 30,
                                    isCharging: batteryModel.isCharging,
                                    isInLowPowerMode: batteryModel.isInLowPowerMode,
                                    isPluggedIn: batteryModel.isPluggedIn,
                                    levelBattery: batteryModel.levelBattery,
                                    isForNotification: true
                                )
                            }
                            .frame(width: 76, alignment: .trailing)
                        }
                        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
                      } else if coordinator.expandingView.type == .buds
                          && coordinator.expandingView.show && vm.notchState == .closed
                          && Defaults[.budsShowConnectNotification] && !vm.hideOnClosed
                      {
                          BudsClosedWingView()
                      } else if coordinator.sneakPeek.show && Defaults[.inlineHUD] && (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && vm.notchState == .closed {
                          InlineHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon, hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                              .transition(.opacity)
                      } else if (!coordinator.expandingView.show || coordinator.expandingView.type == .music) && vm.notchState == .closed && (musicManager.isPlaying || !musicManager.isPlayerIdle) && coordinator.musicLiveActivityEnabled && !vm.hideOnClosed && agentManager.latestPendingSession == nil {
                          MusicLiveActivity()
                              .frame(alignment: .center)
                      } else if vm.notchState == .closed && Defaults[.agentLiveActivityEnabled]
                          && agentManager.hasActiveSessions && !vm.hideOnClosed
                          && !coordinator.expandingView.show
                      {
                          AgentLiveActivityView()
                              .frame(alignment: .center)
                      } else if !coordinator.expandingView.show && vm.notchState == .closed && (!musicManager.isPlaying && musicManager.isPlayerIdle) && Defaults[.showNotHumanFace] && !vm.hideOnClosed  {
                          BoringFaceAnimation()
                       } else if vm.notchState == .open {
                           BoringHeader()
                               .frame(height: max(24, vm.effectiveClosedNotchHeight))
                               .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
                       } else {
                           Rectangle().fill(.clear).frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                       }

                      if coordinator.sneakPeek.show {
                          if (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && !Defaults[.inlineHUD] && vm.notchState == .closed {
                              SystemEventIndicatorModifier(
                                  eventType: $coordinator.sneakPeek.type,
                                  value: $coordinator.sneakPeek.value,
                                  icon: $coordinator.sneakPeek.icon,
                                  sendEventBack: { newVal in
                                      switch coordinator.sneakPeek.type {
                                      case .volume:
                                          VolumeManager.shared.setAbsolute(Float32(newVal))
                                      case .brightness:
                                          BrightnessManager.shared.setAbsolute(value: Float32(newVal))
                                      case .backlight:
                                          KeyboardBacklightManager.shared.setAbsolute(value: Float32(newVal))
                                      default:
                                          break
                                      }
                                  }
                              )
                              .padding(.bottom, 10)
                              .padding(.leading, 4)
                              .padding(.trailing, 8)
                          }
                          // Old sneak peek music
                          else if coordinator.sneakPeek.type == .music {
                              if vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard {
                                  HStack(alignment: .center) {
                                      Image(systemName: "music.note")
                                      GeometryReader { geo in
                                          MarqueeText(.constant(musicManager.songTitle + " - " + musicManager.artistName),  textColor: Defaults[.playerColorTinting] ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6) : .gray, minDuration: 1, frameWidth: geo.size.width)
                                      }
                                  }
                                  .foregroundStyle(.gray)
                                  .padding(.bottom, 10)
                              }
                          }
                      }
                  }
              }
              .conditionalModifier((coordinator.sneakPeek.show && (coordinator.sneakPeek.type == .music) && vm.notchState == .closed && !vm.hideOnClosed && Defaults[.sneakPeekStyles] == .standard) || (coordinator.sneakPeek.show && (coordinator.sneakPeek.type != .music) && (vm.notchState == .closed))) { view in
                  view
                      .fixedSize()
              }
              .zIndex(2)
            if vm.notchState == .open {
                VStack(spacing: 0) {
                    switch coordinator.view(for: vm.screenUUID) {
                    case .home:
                        NotchHomeView(albumArtNamespace: albumArtNamespace)
                    case .calendar:
                        CalendarFullView()
                    case .weather:
                        WeatherNotchView()
                    case .shelf:
                        ShelfView()
                    case .agents:
                        AgentNotchView()
                    }
                }
                .transition(
                    .scale(scale: 0.8, anchor: .top)
                    .combined(with: .opacity)
                    .animation(.smooth(duration: 0.35))
                )
                .zIndex(1)
                .allowsHitTesting(vm.notchState == .open)
                .opacity(gestureProgress != 0 ? 1.0 - min(abs(gestureProgress) * 0.1, 0.3) : 1.0)
            }
        }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], delegate: GeneralDropTargetDelegate(isTargeted: $vm.generalDropTargeting))
    }

    @ViewBuilder
    func BoringFaceAnimation() -> some View {
        ClosedNotchWingsView {
            Color.clear
        } right: {
            // The face is authored at 30x20; scale it into the shared wing box so it
            // can never slide under the physical notch.
            MinimalFaceFeatures()
                .scaleEffect(0.66)
        }
    }

    private var closedMusicAlbumArt: some View {
        Image(nsImage: musicManager.albumArt)
            .resizable()
            .clipped()
            .clipShape(
                RoundedRectangle(
                    cornerRadius: MusicPlayerImageSizes.cornerRadiusInset.closed)
            )
            .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
            .frame(
                width: max(0, vm.effectiveClosedNotchHeight - 12),
                height: max(0, vm.effectiveClosedNotchHeight - 12)
            )
    }

    @ViewBuilder
    private var closedMusicVisualizer: some View {
        HStack {
            if useMusicVisualizer {
                Rectangle()
                    .fill(
                        Defaults[.coloredSpectrogram]
                            ? Color(nsColor: musicManager.avgColor).gradient
                            : Color.gray.gradient
                    )
                    .frame(width: 50, alignment: .center)
                    .matchedGeometryEffect(id: "spectrum", in: albumArtNamespace)
                    .mask {
                        AudioSpectrumView(isPlaying: $musicManager.isPlaying)
                            .frame(width: 16, height: 12)
                    }
            } else {
                LottieAnimationContainer()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(
            width: max(
                0,
                vm.effectiveClosedNotchHeight - 12
                    + gestureProgress / 2
            ),
            height: max(
                0,
                vm.effectiveClosedNotchHeight - 12
            ),
            alignment: .center
        )
    }

    @ViewBuilder
    func MusicLiveActivity() -> some View {
        let isInlineExpanded = coordinator.expandingView.show
            && coordinator.expandingView.type == .music
            && Defaults[.sneakPeekStyles] == .inline

        if isInlineExpanded {
            HStack {
                closedMusicAlbumArt

                Rectangle()
                    .fill(.black)
                    .overlay(
                        HStack(alignment: .top) {
                            MarqueeText(
                                .constant(musicManager.songTitle),
                                textColor: Defaults[.coloredSpectrogram]
                                    ? Color(nsColor: musicManager.avgColor) : Color.gray,
                                minDuration: 0.4,
                                frameWidth: 100
                            )
                            Spacer(minLength: vm.closedNotchSize.width)
                            Text(musicManager.artistName)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(
                                    Defaults[.coloredSpectrogram]
                                        ? Color(nsColor: musicManager.avgColor)
                                        : Color.gray
                                )
                        }
                    )
                    .frame(width: 380)

                closedMusicVisualizer
            }
            .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
        } else {
            ClosedNotchWingsView {
                closedMusicAlbumArt
            } right: {
                closedMusicVisualizer
            }
        }
    }

    @ViewBuilder
    var dragDetector: some View {
        if Defaults[.boringShelf] && vm.notchState == .closed {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
            vm.dropEvent = true
            ShelfStateViewModel.shared.load(providers)
            return true
        }
        } else {
            EmptyView()
        }
    }

    private func doOpen() {
        withAnimation(animationSpring) {
            vm.open()
        }
    }

    // MARK: - Hover Management

    private func handleHover(_ hovering: Bool) {
        if coordinator.firstLaunch { return }
        hoverTask?.cancel()
        
        if hovering {
            withAnimation(animationSpring) {
                isHovering = true
            }
            MusicManager.shared.forceUpdate()

            if vm.notchState == .closed && Defaults[.enableHaptics] {
                haptics.toggle()
            }
            
            guard vm.notchState == .closed,
                  !coordinator.sneakPeek.show,
                  Defaults[.openNotchOnHover] else { return }
            
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(Defaults[.minimumHoverDuration]))
                guard !Task.isCancelled else { return }
                
                await MainActor.run {
                    guard self.vm.notchState == .closed,
                          self.isHovering,
                          !self.coordinator.sneakPeek.show else { return }

                    // Hovering an urgent confirmation must land on the agents tab,
                    // never on whatever tab happened to be selected before.
                    if AgentManager.shared.latestPendingSession != nil {
                        self.coordinator.setView(.agents, for: self.vm.screenUUID)
                    }
                    self.doOpen()
                }
            }
        } else {
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }

                var checkCount = 0
                while self.vm.isMouseHovering() && checkCount < 15 {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled else { return }
                    checkCount += 1
                }

                // The poll budget can run out while the cursor is still inside the notch;
                // never close the notch under a cursor that is hovering it.
                guard !self.vm.isMouseHovering() else { return }

                await MainActor.run {
                    withAnimation(animationSpring) {
                        self.isHovering = false
                    }

                    if self.vm.notchState == .open && !self.vm.isBatteryPopoverActive
                        && !SharingStateManager.shared.preventNotchClose
                        && !self.hasPendingAgentAttention {
                        self.vm.close()
                    }
                }
            }
        }
    }

    // MARK: - Gesture Handling

    private func handleDownGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .closed else { return }

        if phase == .ended {
            withAnimation(animationSpring) { gestureProgress = .zero }
            return
        }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * 20
        }

        if translation > Defaults[.gestureSensitivity] {
            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
            doOpen()
        }
    }

    private func handleUpGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .open
            && !vm.isHoveringCalendar
            && coordinator.view(for: vm.screenUUID) != .agents
            && coordinator.view(for: vm.screenUUID) != .weather
            && coordinator.view(for: vm.screenUUID) != .calendar
            && !vm.isPlayerDrawerOpen
        else { return }

        withAnimation(animationSpring) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * -20
        }

        if phase == .ended {
            withAnimation(animationSpring) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            withAnimation(animationSpring) {
                isHovering = false
            }
            if !SharingStateManager.shared.preventNotchClose { 
                gestureProgress = .zero
                vm.close()
            }

            if Defaults[.enableHaptics] {
                haptics.toggle()
            }
        }
    }
}

struct FullScreenDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onDrop: () -> Void

    func dropEntered(info _: DropInfo) {
        isTargeted = true
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func performDrop(info _: DropInfo) -> Bool {
        isTargeted = false
        onDrop()
        return true
    }

}

struct GeneralDropTargetDelegate: DropDelegate {
    @Binding var isTargeted: Bool

    func dropEntered(info: DropInfo) {
        isTargeted = true
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        return DropProposal(operation: .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        return false
    }
}

#Preview {
    let vm = BoringViewModel()
    vm.open()
    return ContentView()
        .environmentObject(vm)
        .frame(width: vm.notchSize.width, height: vm.notchSize.height)
}
