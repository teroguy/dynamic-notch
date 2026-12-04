//
//  BudsComponents.swift
//  boringNotch
//
//  Shared Galaxy Buds controls used across the notch card and Settings.
//

import SwiftUI

// MARK: - Battery line

struct BudsBatteryLine: View {
    let status: BudsStatus
    let showsCase: Bool
    var compact: Bool = true

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            if status.batteryLeft == 0 && status.batteryRight == 0 {
                Text("Синхронизация...")
                    .font(.system(size: compact ? 9.5 : 11, weight: .medium, design: .rounded))
                    .foregroundColor(.gray)
            } else {
                battery("L", status.batteryLeft, charging: status.isLeftCharging)
                battery("R", status.batteryRight, charging: status.isRightCharging)
                if showsCase && status.batteryCase > 0 {
                    battery("C", status.batteryCase, charging: false)
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }

    private func battery(_ label: String, _ value: Int, charging: Bool) -> some View {
        HStack(spacing: 1) {
            Text(label)
                .foregroundColor(.gray)
            Text("\(value)%")
                .foregroundColor(color(for: value))
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(.green)
            }
        }
        .font(.system(size: compact ? 10 : 11, weight: .medium, design: .rounded).monospacedDigit())
    }

    private func color(for value: Int) -> Color {
        if value <= 10 { return .red }
        if value <= 20 { return .orange }
        return .white.opacity(0.85)
    }
}

// MARK: - Listening mode

struct BudsListenModePicker: View {
    @ObservedObject var manager = BudsManager.shared
    var compact: Bool = true

    private var modes: [NoiseControlMode] {
        manager.connectedModel?.listenModes ?? [.off, .ambient, .anc]
    }

    private func compactLabel(for mode: NoiseControlMode) -> String {
        mode == .adaptive ? "Adapt" : mode.shortName
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(modes) { mode in
                Button(action: {
                    manager.setNoiseControl(mode)
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: mode.iconName)
                            .font(.system(size: compact ? 11 : 13, weight: .semibold))
                        Text(compact ? compactLabel(for: mode) : mode.shortName)
                            .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundColor(manager.status.noiseControlMode == mode ? .white : .gray)
                    .padding(.horizontal, compact ? 4 : 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        Capsule().fill(
                            manager.status.noiseControlMode == mode
                                ? Color.effectiveAccent.opacity(0.85)
                                : Color.clear
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
                .help(mode.displayName)
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: compact ? 32 : 30)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

// MARK: - ANC strength

struct BudsAncStrengthStepper: View {
    @ObservedObject var manager = BudsManager.shared
    let count: Int
    var compact: Bool = true

    private var level: Int { max(0, min(count - 1, manager.status.ancLevel)) }

    var body: some View {
        HStack(spacing: compact ? 4 : 8) {
            Button(action: {
                manager.setAncLevel(level - 1)
            }) {
                Image(systemName: "minus")
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
                    .foregroundColor(level > 0 ? .white.opacity(0.85) : .gray.opacity(0.4))
                    .frame(width: compact ? 18 : 24, height: compact ? 18 : 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(level == 0)

            HStack(spacing: compact ? 4 : 6) {
                ForEach(0..<count, id: \.self) { index in
                    Capsule()
                        .fill(index <= level ? Color.effectiveAccent : Color.white.opacity(0.16))
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 5 : 6)
                        .onTapGesture {
                            manager.setAncLevel(index)
                        }
                }
            }
            .frame(maxWidth: .infinity)

            Button(action: {
                manager.setAncLevel(level + 1)
            }) {
                Image(systemName: "plus")
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
                    .foregroundColor(level < count - 1 ? .white.opacity(0.85) : .gray.opacity(0.4))
                    .frame(width: compact ? 18 : 24, height: compact ? 18 : 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(level >= count - 1)
        }
    }
}

// MARK: - Ambient volume

struct BudsAmbientVolumeBar: View {
    @ObservedObject var manager = BudsManager.shared
    var compact: Bool = true

    private var maxVolume: Int { manager.connectedModel?.maxAmbientVolume ?? 4 }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "ear")
                .font(.system(size: compact ? 9 : 11, weight: .semibold))
                .foregroundColor(.gray)

            GeometryReader { geo in
                let width = geo.size.width
                let progress = CGFloat(
                    max(0, min(maxVolume, manager.status.ambientSoundVolume))
                ) / CGFloat(max(maxVolume, 1))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: compact ? 5 : 7)
                    Capsule()
                        .fill(Color.effectiveAccent.opacity(0.85))
                        .frame(width: max(4, width * progress), height: compact ? 5 : 7)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let fraction = max(0, min(1, value.location.x / max(width, 1)))
                            let volume = Int(round(fraction * CGFloat(maxVolume)))
                            // The drag reports every pixel; only send when the rounded
                            // value actually changes.
                            guard volume != manager.status.ambientSoundVolume else { return }
                            manager.setAmbientVolume(volume)
                        }
                )
            }
            .frame(height: compact ? 12 : 16)

            Text("\(manager.status.ambientSoundVolume)/\(maxVolume)")
                .font(.system(size: compact ? 8.5 : 10, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)
        }
    }
}
