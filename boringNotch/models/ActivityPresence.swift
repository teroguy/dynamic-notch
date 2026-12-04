import Combine
import Foundation

/// Lightweight observation proxies for `MusicManager` / `AgentManager`.
///
/// `ContentView` only reads a couple of derived flags from these singletons, yet
/// observing the managers directly re-evaluated the whole 900+ line view for every
/// album-art, lyric, elapsed-time or session-count change. These proxies publish
/// *only* the flags the notch chrome needs, and only when the derived value
/// actually changes.
///
/// Both are `@MainActor` because their sources are main-actor isolated; every
/// `@Published` write on the managers already happens on the main actor, so the
/// `assumeIsolated` hop below is a static assertion, not a thread switch.
@MainActor
final class MusicActivityPresence: ObservableObject {
    static let shared = MusicActivityPresence()

    @Published private(set) var isPlaying: Bool
    @Published private(set) var isPlayerIdle: Bool

    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let manager = MusicManager.shared
        isPlaying = manager.isPlaying
        isPlayerIdle = manager.isPlayerIdle

        manager.$isPlaying
            .removeDuplicates()
            .sink { [weak self] value in
                MainActor.assumeIsolated {
                    guard let self, self.isPlaying != value else { return }
                    self.isPlaying = value
                }
            }
            .store(in: &cancellables)

        manager.$isPlayerIdle
            .removeDuplicates()
            .sink { [weak self] value in
                MainActor.assumeIsolated {
                    guard let self, self.isPlayerIdle != value else { return }
                    self.isPlayerIdle = value
                }
            }
            .store(in: &cancellables)
    }
}

/// Narrow projection of `AgentManager` used by `ContentView`'s closed-notch
/// priority logic.
///
/// This observes the manager's *aggregate* `@Published` counters rather than
/// `$sessions`. `AgentSession` is a reference type, so an in-place
/// `.running → .waitingForApproval` change never republished the sessions array
/// and these flags froze (no chin banner, no wings, notch could auto-close during
/// an outstanding approval). `updateCounts()` republishes the counters on every
/// mutation, so the projection stays live. The pure derivation is in
/// `AgentPresenceSnapshot` and covered by `BoringNotchCore` tests.
@MainActor
final class AgentPresence: ObservableObject {
    static let shared = AgentPresence()

    @Published private(set) var hasActiveSessions: Bool
    @Published private(set) var hasPendingApproval: Bool
    @Published private(set) var pendingApprovalCount: Int

    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let manager = AgentManager.shared
        let initial = AgentPresenceSnapshot(
            activeCount: manager.activeSessionCount,
            pendingCount: manager.pendingApprovalCount,
            latestPendingExists: manager.latestPendingSession != nil
        )
        hasActiveSessions = initial.hasActiveSessions
        hasPendingApproval = initial.hasPendingApproval
        pendingApprovalCount = initial.pendingApprovalCount

        Publishers.CombineLatest3(
            manager.$activeSessionCount,
            manager.$pendingApprovalCount,
            manager.$latestPendingSession
        )
        .sink { [weak self] activeCount, pendingCount, latestPending in
            let snapshot = AgentPresenceSnapshot(
                activeCount: activeCount,
                pendingCount: pendingCount,
                latestPendingExists: latestPending != nil
            )
            MainActor.assumeIsolated {
                self?.apply(snapshot)
            }
        }
        .store(in: &cancellables)
    }

    /// Writes only changed values so `ContentView` is not invalidated on every
    /// duplicate emission (CombineLatest fires once per counter assignment).
    private func apply(_ snapshot: AgentPresenceSnapshot) {
        if hasActiveSessions != snapshot.hasActiveSessions {
            hasActiveSessions = snapshot.hasActiveSessions
        }
        if hasPendingApproval != snapshot.hasPendingApproval {
            hasPendingApproval = snapshot.hasPendingApproval
        }
        if pendingApprovalCount != snapshot.pendingApprovalCount {
            pendingApprovalCount = snapshot.pendingApprovalCount
        }
    }
}
