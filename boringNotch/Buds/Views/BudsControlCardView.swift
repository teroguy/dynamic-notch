//
//  BudsControlCardView.swift
//  boringNotch
//
//  Compact Galaxy Buds card shown to the right of the player while the buds are
//  connected (and Camera Mirror is off).
//

import SwiftUI

enum BudsNameFormatter {
    /// Strips trailing Bluetooth hex tag like " (A1B2)" when the name is too long
    /// to fit cleanly in the compact split column.
    static func format(_ raw: String) -> String {
        guard raw.count > 12 else { return raw }
        return raw.replacingOccurrences(
            of: #" \([0-9A-Fa-f]{4,}\)$"#,
            with: "",
            options: .regularExpression
        )
    }
}

struct BudsControlCardView: View {
    @ObservedObject var manager = BudsManager.shared
    @State private var confirmFindInEar = false

    private var model: BudsModel? { manager.connectedModel }
    private var status: BudsStatus { manager.status }
    private var isWearingAny: Bool { status.isLeftWearing || status.isRightWearing }
    private var isAncActive: Bool { status.noiseControlMode == .anc }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headerRow
            batteryRow
            compactActionsStack
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: manager.isFindingBuds) { _, finding in
            if finding { confirmFindInEar = false }
        }
        .onChange(of: isWearingAny) { _, wearing in
            if !wearing { confirmFindInEar = false }
        }
    }

    // MARK: Row 1 — Device identity

    private var headerRow: some View {
        Button(action: {
            SettingsWindowController.shared.showWindow(tab: "Buds")
        }) {
            HStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Circle()
                        .fill(Color.effectiveAccent.opacity(0.22))
                        .frame(width: 24, height: 24)
                    Image(systemName: model?.iconName ?? "airpodspro")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 24)

                    Circle()
                        .fill(Color.green)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 1, y: 1)
                }

                Text(BudsNameFormatter.format(manager.connectedName ?? model?.rawValue ?? "Galaxy Buds"))
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .help("Открыть настройки Galaxy Buds")
    }

    // MARK: Row 2 — Battery

    private var batteryRow: some View {
        BudsBatteryLine(
            status: status,
            showsCase: model?.supportsCaseBattery ?? true,
            compact: true
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Row 3 — Stacked compact actions (ANC + Find)

    private var compactActionsStack: some View {
        let showsANC = model?.supportsANC == true
        return VStack(alignment: .leading, spacing: 5) {
            if showsANC {
                Button(action: {
                    manager.setNoiseControl(isAncActive ? .off : .anc)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "ear.badge.waveform")
                            .font(.system(size: 9, weight: .semibold))
                        Text("ANC")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundColor(isAncActive ? .white : .gray)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                    .background(
                        Capsule().fill(
                            isAncActive
                                ? Color.effectiveAccent.opacity(0.45)
                                : Color.white.opacity(0.08)
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
                .help(isAncActive ? "Выключить шумоподавление" : "Включить шумоподавление (ANC)")
            }

            Button(action: handleFindTap) {
                HStack(spacing: 4) {
                    Image(systemName: manager.isFindingBuds ? "bell.slash.fill" : "bell.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(findButtonTitle)
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundColor(findButtonForeground)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                .background(Capsule().fill(findButtonBackground))
                .contentShape(Capsule())
            }
            .buttonStyle(PlainButtonStyle())
            .help(isWearingAny && !manager.isFindingBuds ? "Наушники в ушах — нажмите ещё раз для подтверждения" : "Поиск наушников")
        }
    }

    private var findButtonTitle: String {
        if manager.isFindingBuds { return "Стоп" }
        if confirmFindInEar { return "В ушах?" }
        return "Поиск"
    }

    private var findButtonForeground: Color {
        if manager.isFindingBuds || confirmFindInEar { return .white }
        return .gray
    }

    private var findButtonBackground: Color {
        if manager.isFindingBuds { return Color.red.opacity(0.7) }
        if confirmFindInEar { return Color.orange.opacity(0.55) }
        return Color.white.opacity(0.08)
    }

    private func handleFindTap() {
        if manager.isFindingBuds {
            manager.findMyBuds(start: false)
            confirmFindInEar = false
            return
        }
        if isWearingAny && !confirmFindInEar {
            confirmFindInEar = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                confirmFindInEar = false
            }
            return
        }
        confirmFindInEar = false
        manager.findMyBuds(start: true)
    }
}
