//
//  TabSelectionView.swift
//  boringNotch
//
//  Created in NotchNook Pro style.
//  Floating bottom navigation capsule bar matching [Image #28]-[Image #29].
//

import Defaults
import SwiftUI

struct TabModel: Identifiable, Equatable {
    let id = UUID()
    let label: String
    let icon: String
    let view: NotchViews
}

let tabs = [
    TabModel(label: "Music", icon: "play.fill", view: .home),
    TabModel(label: "Calendar", icon: "calendar", view: .calendar),
    TabModel(label: "Weather", icon: "cloud.sun.fill", view: .weather),
    TabModel(label: "Shelf", icon: "tray.fill", view: .shelf),
    TabModel(label: "Agents", icon: "sparkles", view: .agents)
]

struct TabSelectionView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    @Default(.showCalendar) private var showCalendar
    @Namespace var animation

    /// The Calendar tab is optional and controlled by Settings.
    private var visibleTabs: [TabModel] {
        tabs.filter { $0.view != .calendar || showCalendar }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(visibleTabs) { tab in
                let isSelected = coordinator.view(for: vm.screenUUID) == tab.view

                Button(action: {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                        coordinator.setView(tab.view, for: vm.screenUUID)
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11, weight: .semibold))

                        if isSelected {
                            Text(LocalizedStringKey(tab.label))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .foregroundColor(isSelected ? .white : .gray.opacity(0.85))
                    .padding(.horizontal, isSelected ? 12 : 10)
                    .padding(.vertical, 6)
                    .frame(minWidth: isSelected ? nil : 38, minHeight: 28)
                    .background {
                        ZStack {
                            if isSelected {
                                Capsule()
                                    .fill(Color.white.opacity(0.20))
                                    .matchedGeometryEffect(id: "navActiveCapsule", in: animation)
                            }
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.85))
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.4), radius: 8, y: 3)
        )
    }
}
