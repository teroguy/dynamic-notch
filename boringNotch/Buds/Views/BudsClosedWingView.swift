//
//  BudsClosedWingView.swift
//  boringNotch
//
//  Closed-notch expanding banner shown when the Galaxy Buds connect.
//

import SwiftUI

struct BudsClosedWingView: View {
    @ObservedObject var manager = BudsManager.shared
    @EnvironmentObject var vm: BoringViewModel

    var body: some View {
        // Equal-width wings keep the black center mask exactly over the hardware
        // notch; asymmetric content pushes one side underneath the camera housing.
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "airpodspro")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.effectiveAccent)
                Text(manager.connectedName ?? "Galaxy Buds")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 140, alignment: .trailing)

            Rectangle()
                .fill(.black)
                .frame(width: vm.closedNotchSize.width + 10)

            HStack(spacing: 7) {
                battery("L", manager.status.batteryLeft, manager.status.isLeftCharging)
                battery("R", manager.status.batteryRight, manager.status.isRightCharging)
            }
            .frame(width: 140, alignment: .leading)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }

    private func battery(_ label: String, _ value: Int, _ charging: Bool) -> some View {
        HStack(spacing: 1) {
            Text(label)
                .foregroundColor(.gray)
            Text("\(value)%")
                .foregroundColor(value <= 10 ? .red : value <= 20 ? .orange : .white.opacity(0.85))
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(.green)
            }
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
    }
}
