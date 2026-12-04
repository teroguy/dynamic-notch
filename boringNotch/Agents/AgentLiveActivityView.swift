//
//  AgentLiveActivityView.swift
//  boringNotch
//
//  Created for AI Agent Integration.
//  Renders closed-notch live activity and chin notification banner.
//

import Defaults
import SwiftUI

// MARK: - Closed Notch Agent Live Activity (left & right wings of notch)
public struct AgentLiveActivityView: View {
    @ObservedObject var agentManager = AgentManager.shared

    public init() {}

    public var body: some View {
        if let session = agentManager.primaryActiveSession {
            // A child view observing the session directly is required: AgentManager
            // publishes nothing for idle -> completed/error transitions (counts unchanged).
            // `.id` forces a clean re-init (pulse animation + observation) when the
            // primary session switches from one session to another.
            AgentLiveActivityWings(session: session)
                .id(session.id)
        }
    }
}

/// Observes the concrete session so every status transition re-renders the wings.
private struct AgentLiveActivityWings: View {
    @ObservedObject var session: AgentSession
    @State private var pulseAnimation = false

    private var shouldPulse: Bool {
        session.status == .running
            || session.status == .waitingForApproval
            || session.status == .waitingForAnswer
    }

    var body: some View {
        ClosedNotchWingsView {
            // Left Wing: agent icon with a status indicator.
            HStack(spacing: 3) {
                Image(systemName: session.agentType.systemIcon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(session.agentType.brandColor)

                Circle()
                    .fill(session.status.statusColor)
                    .frame(width: 4.5, height: 4.5)
                    .scaleEffect(shouldPulse && pulseAnimation ? 1.3 : 1.0)
                    .opacity(shouldPulse ? (pulseAnimation ? 1.0 : 0.6) : 1.0)
                    .animation(
                        shouldPulse
                            ? Animation.easeInOut(duration: 0.8)
                                .repeatForever(autoreverses: true)
                            : .default,
                        value: pulseAnimation
                    )
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        } right: {
            // Right Wing: distinct icon per status (idle/error/completed used to
            // collapse into the same gray checkmark).
            HStack(spacing: 2) {
                switch session.status {
                case .waitingForApproval:
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.orange)
                case .waitingForAnswer:
                    Image(systemName: "questionmark.bubble.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.purple)
                case .running:
                    ForEach(0..<3) { _ in
                        Circle()
                            .fill(Color.green)
                            .frame(width: 3, height: 3)
                    }
                case .idle, .completed, .error:
                    Image(systemName: session.status.statusIcon)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(session.status.statusColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear {
            pulseAnimation = shouldPulse
        }
        .onChange(of: session.status) { _, _ in
            pulseAnimation = shouldPulse
        }
    }
}

// MARK: - Expanding Chin Notification View
public struct AgentChinNotificationView: View {
    @ObservedObject var agentManager = AgentManager.shared
    @EnvironmentObject var vm: BoringViewModel
    /// Cancels a pending hover auto-open so clicking the banner never has to race it.
    private let onWillInteract: (() -> Void)?

    public init(onWillInteract: (() -> Void)? = nil) {
        self.onWillInteract = onWillInteract
    }

    private func openAgents() {
        onWillInteract?()
        vm.coordinator.setView(.agents, for: vm.screenUUID)
        if vm.notchState == .closed {
            withAnimation(.spring(response: 0.40, dampingFraction: 0.82, blendDuration: 0)) {
                vm.open()
            }
        }
    }

    public var body: some View {
        if let session = agentManager.latestPendingSession,
           let req = session.pendingPermission {
            HStack(spacing: 8) {
                // Icon + text: clicking this area opens the agents tab. Keep it as a
                // separate hit target so it never competes with the Allow/Deny buttons.
                HStack(spacing: 8) {
                    Image(systemName: req.isQuestion ? "questionmark.circle.fill" : "exclamationmark.shield.fill")
                        .foregroundColor(req.isQuestion ? .purple : .orange)
                        .font(.system(size: 13, weight: .bold))

                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(session.agentType.displayName) — \(session.projectName)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)

                        Text(req.isQuestion
                             ? (req.questions?.first?.question ?? "Has an interactive question")
                             : (req.command ?? req.description ?? "Needs permission for \(req.toolName)"))
                            .font(.system(size: 9))
                            .foregroundColor(.gray)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    openAgents()
                }

                Spacer()

                // Quick Allow / Deny buttons if tool approval
                if !req.isQuestion {
                    Button(action: {
                        onWillInteract?()
                        agentManager.approve(session: session)
                    }) {
                        Text("Allow")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green))
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: {
                        onWillInteract?()
                        agentManager.deny(session: session)
                    }) {
                        Text("Deny")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.red.opacity(0.8)))
                    }
                    .buttonStyle(PlainButtonStyle())
                } else {
                    Button(action: openAgents) {
                        Text("Ответить →")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.purple)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.2)))
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: 420)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.85)))
            .padding(.bottom, 6)
        }
    }
}
