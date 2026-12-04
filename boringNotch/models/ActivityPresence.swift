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
/// priority logic. Mirrors `AgentManager.updateCounts()` exactly, but is computed
/// from the emitted `sessions` value (a `@Published` sink fires in `willSet`, so
/// reading the manager's derived properties from inside the sink would be stale).
@MainActor
final class AgentPresence: ObservableObject {
    static let shared = AgentPresence()

    @Published private(set) var hasActiveSessions: Bool
    @Published private(set) var hasPendingApproval: Bool
    @Published private(set) var pendingApprovalCount: Int

    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let manager = AgentManager.shared
        hasActiveSessions = manager.hasActiveSessions
        hasPendingApproval = manager.latestPendingSession != nil
        pendingApprovalCount = manager.pendingApprovalCount

        manager.$sessions
            .sink { [weak self] sessions in
                let isPending: (AgentSession) -> Bool = {
                    $0.status == .waitingForApproval || $0.status == .waitingForAnswer
                }
                let isActive: (AgentSession) -> Bool = {
                    $0.status == .running || isPending($0)
                }
                let pendingCount = sessions.filter(isPending).count
                let hasPending = sessions.contains(where: isPending)
                let hasActive = sessions.contains(where: isActive)

                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.pendingApprovalCount != pendingCount {
                        self.pendingApprovalCount = pendingCount
                    }
                    if self.hasPendingApproval != hasPending {
                        self.hasPendingApproval = hasPending
                    }
                    if self.hasActiveSessions != hasActive {
                        self.hasActiveSessions = hasActive
                    }
                }
            }
            .store(in: &cancellables)
    }
}
