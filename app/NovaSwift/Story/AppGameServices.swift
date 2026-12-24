import Foundation
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

/// Spawning, hull-swap and retarget hooks not yet wired are logged rather than silently ignored.
@MainActor
final class AppGameServices: GameServices, ObservableObject {
    @Published var pendingOffer: MissionOffer?
    /// Oldest first; each text gets its own modal dialog (0x004982a0).
    @Published private(set) var storyQueue: [(title: String, text: String)] = []
    private var queuedDescIDs: [Int?] = []
    private var stagedDescID: Int?
    /// The text's `dësc` (nil = plain). Set just before assigning `storyText`.
    var storyDescID: Int? {
        get { queuedDescIDs.first ?? nil }
        set { stagedDescID = newValue }
    }
    /// Queue head. Assigning appends; assigning nil dismisses the shown one.
    var storyText: (title: String, text: String)? {
        get { storyQueue.first }
        set {
            if let newValue { storyQueue.append(newValue); queuedDescIDs.append(stagedDescID); stagedDescID = nil }
            else if !storyQueue.isEmpty { storyQueue.removeFirst(); if !queuedDescIDs.isEmpty { queuedDescIDs.removeFirst() } }
        }
    }

    var audio: GameAudio?

    // Live-world hooks, set only on the flight-side instance. The engine already mutates `PlayerState`; nil just delays the visible effect to takeoff.
    var onChangePlayerShip: ((_ shipID: Int, _ mode: ChangeShipMode) -> Void)?
    var onMovePlayer: ((_ systemID: Int, _ keepPosition: Bool) -> Void)?
    var onLeaveStellar: ((_ message: String?) -> Void)?
    var onOverlayMessage: ((_ message: String) -> Void)?
    /// Set by each spaceport screen's services instance for a landed `Q`.
    var onCloseSpaceportScreen: (() -> Void)?
    var onSetStellarDestroyed: ((_ spobID: Int, _ destroyed: Bool) -> Void)?
    var onSpawnMissionShips: ((_ missionID: Int, _ mission: MissionRes) -> Void)?
    var onEscortDeparted: ((_ escortID: Int, _ name: String) -> Void)?
    /// 0x00440aa0.
    var onReleaseMissionShips: ((_ missionID: Int) -> Void)?

    nonisolated func releaseMissionShips(missionID: Int) {
        MainActor.assumeIsolated { onReleaseMissionShips?(missionID) }
    }

    /// Set on the flight-side instance only.
    var liveFlightShip: (() -> (ship: Ship, game: NovaGame)?)?

    nonisolated func syncLiveMunitions(into player: inout PlayerState) {
        var p = player
        MainActor.assumeIsolated {
            guard let live = liveFlightShip?(), live.ship.isAlive else { return }
            Munitions.record(live.ship, into: &p, game: live.game)
        }
        player = p
    }

    nonisolated func reloadLiveMunitions(from player: PlayerState) {
        MainActor.assumeIsolated {
            guard let live = liveFlightShip?(), live.ship.isAlive else { return }
            Munitions.reload(live.ship, from: player, game: live.game)
        }
    }

    // `GameServices` is not main-actor isolated, but this app only calls it from the MainActor; `assumeIsolated` avoids delaying `@Published` updates.

    nonisolated func presentMissionOffer(_ offer: MissionOffer) {
        MainActor.assumeIsolated { pendingOffer = offer }
    }

    nonisolated func showStoryText(_ text: String, title: String) {
        MainActor.assumeIsolated { storyDescID = nil; storyText = (title, text) }
    }

    nonisolated func showStoryText(_ text: String, title: String, descID: Int) {
        MainActor.assumeIsolated { storyDescID = descID; storyText = (title, text) }
    }

    nonisolated func playSound(id: Int) {
        MainActor.assumeIsolated { audio?.playSound(id) }
    }

    nonisolated func spawnMissionShips(missionID: Int, mission: MissionRes) {
        MainActor.assumeIsolated {
            if let onSpawnMissionShips {
                onSpawnMissionShips(missionID, mission)
            } else {
                // With no live world, ships spawn on the next system rebuild.
                Log.story.debug("spawnMissionShips: no live world (mission #\(missionID, privacy: .public)); deferred to next system build")
            }
        }
    }

    nonisolated func changePlayerShip(to shipID: Int, mode: ChangeShipMode) {
        MainActor.assumeIsolated {
            onChangePlayerShip?(shipID, mode)
        }
    }

    nonisolated func movePlayer(toSystem systemID: Int, keepPosition: Bool) {
        MainActor.assumeIsolated {
            onMovePlayer?(systemID, keepPosition)
        }
    }

    nonisolated func setStellarDestroyed(spobID: Int, destroyed: Bool) {
        MainActor.assumeIsolated { onSetStellarDestroyed?(spobID, destroyed) }
    }

    nonisolated func leaveStellar(message: String?) {
        MainActor.assumeIsolated {
            if let onLeaveStellar {
                onLeaveStellar(message)
            } else if let message {
                storyDescID = nil
                storyText = ("", message)
            }
        }
    }

    nonisolated func showOverlayMessage(_ text: String) {
        MainActor.assumeIsolated {
            if let onOverlayMessage { onOverlayMessage(text) } else { storyText = ("", text) }
        }
    }

    nonisolated func closeSpaceportScreen() {
        MainActor.assumeIsolated {
            pendingOffer = nil
            onCloseSpaceportScreen?()
        }
    }

    nonisolated func notify(_ event: StoryNotification) {
        Log.story.debug("notify: \(String(describing: event), privacy: .public)")
        MainActor.assumeIsolated {
            switch event {
            case let .escortDeparted(escortID, name):
                onEscortDeparted?(escortID, name)
            default:
                break
            }
        }
    }

    // Crön news is not popped here; it is read at a spaceport via `stationNews(forGovt:)`.
    nonisolated func showNews(text: String, govt: Int?) {
        Log.story.debug("showNews (cron fired; read at station via stationNews): govt \(govt.map(String.init) ?? "independent", privacy: .public)")
    }
}
