//
//  BoringHeader.swift
//  boringNotch
//
//  Created by Harsh Vardhan Goswami on 04/08/24.
//

import Defaults
import SwiftUI

struct BoringHeader: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared

    @Default(.showBatteryIndicator) var showBatteryIndicator
    @Default(.settingsIconInNotch) var settingsIconInNotch
    @Default(.showMirror) var showMirror
    @Default(.showOpenNotchHUD) var showOpenNotchHUD

    var body: some View {
        HStack(spacing: 0) {
            // Left Wing: Settings & Mirror (on the left edge)
            HStack(spacing: 8) {
                if vm.notchState == .open {
                    if showMirror {
                        mirrorButton
                    }
                    if settingsIconInNotch {
                        settingsButton
                    }
                }
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .zIndex(2)

            // Center Notch Cutout Mask
            if vm.notchState == .open {
                Rectangle()
                    .fill(NSScreen.screen(withUUID: coordinator.selectedScreenUUID)?.safeAreaInsets.top ?? 0 > 0 ? .black : .clear)
                    .frame(
                        width: max(0, vm.closedNotchSize.width),
                        height: max(0, vm.effectiveClosedNotchHeight)
                    )
                    .mask {
                        NotchShape()
                    }
            }

            // Right Wing: Battery Indicator & HUD (on the right edge)
            HStack(spacing: 8) {
                if vm.notchState == .open {
                    if isHUDType(coordinator.sneakPeek.type) && coordinator.sneakPeek.show && showOpenNotchHUD {
                        OpenNotchHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    } else if showBatteryIndicator {
                        batteryView
                    }
                }
            }
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .zIndex(2)
        }
        .foregroundColor(.gray)
        .environmentObject(vm)
    }

    // MARK: - Buttons
    private var settingsButton: some View {
        Button(action: {
            DispatchQueue.main.async {
                SettingsWindowController.shared.showWindow()
            }
        }) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 26, height: 26)
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .help("Settings")
    }

    private var mirrorButton: some View {
        Button(action: {
            vm.toggleCameraPreview()
        }) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 26, height: 26)
                Image(systemName: "web.camera.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .help("Camera Preview")
    }

    private var batteryView: some View {
        BoringBatteryView(
            batteryWidth: 24,
            isCharging: batteryModel.isCharging,
            isInLowPowerMode: batteryModel.isInLowPowerMode,
            isPluggedIn: batteryModel.isPluggedIn,
            levelBattery: batteryModel.levelBattery,
            maxCapacity: batteryModel.maxCapacity,
            timeToFullCharge: batteryModel.timeToFullCharge,
            isForNotification: false
        )
        .fixedSize()
    }

    func isHUDType(_ type: SneakContentType) -> Bool {
        switch type {
        case .volume, .brightness, .backlight, .mic:
            return true
        default:
            return false
        }
    }
}
