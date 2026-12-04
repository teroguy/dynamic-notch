import SwiftUI

/// Closed-notch battery banner.
///
/// Extracted from `ContentView.NotchLayout` so battery level/charging/power-mode
/// churn only re-renders this small banner instead of the whole notch tree.
struct BatteryClosedBannerView: View {
    @ObservedObject private var batteryModel = BatteryStatusViewModel.shared

    let closedNotchWidth: CGFloat
    let effectiveHeight: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HStack {
                Text(batteryModel.statusText)
                    .font(.subheadline)
                    .foregroundStyle(.white)
            }

            Rectangle()
                .fill(.black)
                .frame(width: closedNotchWidth + 10)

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
        .frame(height: effectiveHeight, alignment: .center)
    }
}
