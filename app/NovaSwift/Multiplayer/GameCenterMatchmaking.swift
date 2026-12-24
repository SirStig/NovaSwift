#if canImport(GameKit)
import SwiftUI
import GameKit

/// A `GKMatch` has no host, so both peers must independently compute the same one.
enum OnlineRole: Equatable {
    case hosting
    case guest(hostID: String)
    /// Lowest `gamePlayerID` hosts.
    case autoMatch
}

/// Invites only arrive via `GKLocalPlayerListener`, so register at authentication, not from a screen.
@MainActor
final class GameCenterManager: NSObject, ObservableObject {
    @Published private(set) var isAuthenticated = false
    @Published var lastError: String?

    var onMatch: ((GKMatch, OnlineRole) -> Void)?

    /// `matchmakerDelegate` is weak and several can be live, so retain each.
    private var inviteCoordinators: [ObjectIdentifier: InviteMatchmakerCoordinator] = [:]

    /// Pulled on demand: an invite can arrive long after plug-ins changed.
    var playerGroupProvider: (() -> Int)?

    /// GameKit calls the handler again on state changes.
    func authenticate() {
        GKLocalPlayer.local.authenticateHandler = { [weak self] viewController, error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.lastError = error.localizedDescription }
                if let viewController { GameCenterPresenter.present(viewController) }
                let wasAuthenticated = self.isAuthenticated
                self.isAuthenticated = GKLocalPlayer.local.isAuthenticated
                // Registration needs an authenticated player.
                if self.isAuthenticated && !wasAuthenticated {
                    GKLocalPlayer.local.register(self)
                }
            }
        }
    }

    func queryPlayerCount(playerGroup: Int) async -> Int? {
        await withCheckedContinuation { continuation in
            GKMatchmaker.shared().queryPlayerGroupActivity(playerGroup) { count, error in
                continuation.resume(returning: error == nil ? count : nil)
            }
        }
    }

    /// With a match, `addPlayers`; alone, present a matchmaker (`GKMatch` can't be pre-created with one player). We host. False = invite not sent.
    @discardableResult
    func invite(playerID: String, into match: GKMatch?) async -> Bool {
        let players = await (LegacyPlayerLoader() as PlayerLoading).loadPlayers(ids: [playerID])
        guard !players.isEmpty else {
            lastError = "Couldn't find that player on Game Center."
            return false
        }
        let request = makeMatchRequest(playerGroup: playerGroupProvider?() ?? 0)
        request.recipients = players
        if let match {
            do {
                try await GKMatchmaker.shared().addPlayers(to: match, matchRequest: request)
                return true
            } catch {
                lastError = error.localizedDescription
                return false
            }
        }
        guard let vc = GKMatchmakerViewController(matchRequest: request) else {
            lastError = "Couldn't start that match."
            return false
        }
        present(vc, role: .hosting)
        return true
    }

    private func presentMatchmaker(for invite: GKInvite) {
        let hostID = invite.sender.gamePlayerID
        guard let vc = GKMatchmakerViewController(invite: invite) else {
            lastError = "Couldn't open that invite."
            return
        }
        present(vc, role: .guest(hostID: hostID))
    }

    private func presentMatchmaker(recipients: [GKPlayer], playerGroup: Int) {
        let request = makeMatchRequest(playerGroup: playerGroup)
        request.recipients = recipients
        guard let vc = GKMatchmakerViewController(matchRequest: request) else {
            lastError = "Couldn't start that match."
            return
        }
        present(vc, role: .hosting)
    }

    private func present(_ vc: GKMatchmakerViewController, role: OnlineRole) {
        let key = ObjectIdentifier(vc)
        let coordinator = InviteMatchmakerCoordinator { [weak self] result in
            guard let self else { return }
            self.inviteCoordinators[key] = nil      // only this one — others may still be up
            switch result {
            case .matched(let match): self.onMatch?(match, role)
            case .cancelled: break
            case .failed(let message): self.lastError = message
            }
        }
        inviteCoordinators[key] = coordinator
        vc.matchmakerDelegate = coordinator
        GameCenterPresenter.present(vc)
    }
}


extension GameCenterManager: GKLocalPlayerListener {
    nonisolated func player(_ player: GKPlayer, didAccept invite: GKInvite) {
        Task { @MainActor in self.presentMatchmaker(for: invite) }
    }

    nonisolated func player(_ player: GKPlayer, didRequestMatchWithRecipients recipients: [GKPlayer]) {
        Task { @MainActor in
            self.presentMatchmaker(recipients: recipients,
                                   playerGroup: self.playerGroupProvider?() ?? 0)
        }
    }
}

private enum MatchmakerResult {
    case matched(GKMatch)
    case cancelled
    case failed(String)
}

private final class InviteMatchmakerCoordinator: NSObject, GKMatchmakerViewControllerDelegate {
    private let onResult: (MatchmakerResult) -> Void
    init(onResult: @escaping (MatchmakerResult) -> Void) { self.onResult = onResult }

    func matchmakerViewControllerWasCancelled(_ vc: GKMatchmakerViewController) {
        GameCenterPresenter.dismiss(vc)
        onResult(.cancelled)
    }

    func matchmakerViewController(_ vc: GKMatchmakerViewController, didFailWithError error: Error) {
        GameCenterPresenter.dismiss(vc)
        onResult(.failed(error.localizedDescription))
    }

    func matchmakerViewController(_ vc: GKMatchmakerViewController, didFind match: GKMatch) {
        GameCenterPresenter.dismiss(vc)
        onResult(.matched(match))
    }
}

enum GameCenterPresenter {
    #if os(iOS) || os(tvOS)
    static func present(_ vc: UIViewController) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController else { return }
        // Present on the top-most controller.
        var top = root
        while let presented = top.presentedViewController { top = presented }
        top.present(vc, animated: true)
    }

    static func dismiss(_ vc: UIViewController) { vc.dismiss(animated: true) }
    #elseif os(macOS)
    static func present(_ vc: NSViewController) {
        guard let content = NSApp.keyWindow?.contentViewController else { return }
        content.presentAsSheet(vc)
    }

    static func dismiss(_ vc: NSViewController) { vc.dismiss(vc) }
    #endif
}

/// `playerGroup` buckets auto-match by plug-in set; invites bypass it.
func makeMatchRequest(playerGroup: Int) -> GKMatchRequest {
    let request = GKMatchRequest()
    request.minPlayers = 2
    request.maxPlayers = 4
    request.playerGroup = playerGroup
    request.inviteMessage = "Fly with me in Nova Swift."
    return request
}

#if os(iOS) || os(tvOS)
struct GameCenterMatchmakerView: UIViewControllerRepresentable {
    var playerGroup: Int = 0
    var onMatch: (GKMatch) -> Void
    var onCancel: () -> Void
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> GKMatchmakerViewController {
        let vc = GKMatchmakerViewController(matchRequest: makeMatchRequest(playerGroup: playerGroup))
            ?? GKMatchmakerViewController()
        vc.matchmakerDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: GKMatchmakerViewController, context: Context) {}

    final class Coordinator: NSObject, GKMatchmakerViewControllerDelegate {
        let parent: GameCenterMatchmakerView
        init(_ parent: GameCenterMatchmakerView) { self.parent = parent }
        func matchmakerViewControllerWasCancelled(_ vc: GKMatchmakerViewController) { parent.onCancel() }
        func matchmakerViewController(_ vc: GKMatchmakerViewController, didFailWithError error: Error) {
            parent.onError(error.localizedDescription)
        }
        func matchmakerViewController(_ vc: GKMatchmakerViewController, didFind match: GKMatch) {
            parent.onMatch(match)
        }
    }
}
#elseif os(macOS)
struct GameCenterMatchmakerView: NSViewControllerRepresentable {
    var playerGroup: Int = 0
    var onMatch: (GKMatch) -> Void
    var onCancel: () -> Void
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSViewController(context: Context) -> GKMatchmakerViewController {
        let vc = GKMatchmakerViewController(matchRequest: makeMatchRequest(playerGroup: playerGroup))
            ?? GKMatchmakerViewController()
        vc.matchmakerDelegate = context.coordinator
        return vc
    }

    func updateNSViewController(_ vc: GKMatchmakerViewController, context: Context) {}

    final class Coordinator: NSObject, GKMatchmakerViewControllerDelegate {
        let parent: GameCenterMatchmakerView
        init(_ parent: GameCenterMatchmakerView) { self.parent = parent }
        func matchmakerViewControllerWasCancelled(_ vc: GKMatchmakerViewController) { parent.onCancel() }
        func matchmakerViewController(_ vc: GKMatchmakerViewController, didFailWithError error: Error) {
            parent.onError(error.localizedDescription)
        }
        func matchmakerViewController(_ vc: GKMatchmakerViewController, didFind match: GKMatch) {
            parent.onMatch(match)
        }
    }
}
#endif

/// `loadPlayers(forIdentifiers:)` is deprecated but `loadFriends` only covers friends. The protocol indirection hides the warning.
private protocol PlayerLoading {
    func loadPlayers(ids: [String]) async -> [GKPlayer]
}

private struct LegacyPlayerLoader: PlayerLoading {
    @available(*, deprecated, message: "GameKit has no async, non-friends-only replacement for loadPlayers(forIdentifiers:)")
    func loadPlayers(ids: [String]) async -> [GKPlayer] {
        await withCheckedContinuation { continuation in
            GKPlayer.loadPlayers(forIdentifiers: ids) { players, _ in
                continuation.resume(returning: players ?? [])
            }
        }
    }
}
#endif
