import Foundation
import NovaSwiftKit

/// The story engine's effects outside story state. Every method has a default so the engine runs and tests headless.
public protocol GameServices: AnyObject {
    /// The implementer calls back `accept`/`decline`.
    func presentMissionOffer(_ offer: MissionOffer)

    func showStoryText(_ text: String, title: String)

    func showStoryText(_ text: String, title: String, descID: Int)

    func playSound(id: Int)

    /// Tag ships with `missionID` so destruction and boarding get reported back.
    func spawnMissionShips(missionID: Int, mission: MissionRes)

    func changePlayerShip(to shipID: Int, mode: ChangeShipMode)

    func movePlayer(toSystem systemID: Int, keepPosition: Bool)

    func setStellarDestroyed(spobID: Int, destroyed: Bool)

    func leaveStellar(message: String?)

    func notify(_ event: StoryNotification)

    func showNews(text: String, govt: Int?)

    func showOverlayMessage(_ text: String)

    func closeSpaceportScreen()

    /// 0x00440aa0: ships are untagged and leave any group, but stay in the system.
    func releaseMissionShips(missionID: Int)

    /// The original's ship banks are the pilot's ammo, so fold live rounds into `player` before editing outfits. No-op when docked.
    func syncLiveMunitions(into player: inout PlayerState)

    /// Reload banks and bays after an op changes ammo, or the next fold-in undoes it.
    func reloadLiveMunitions(from player: PlayerState)
}

public extension GameServices {
    func showOverlayMessage(_ text: String) {}
    func closeSpaceportScreen() {}
    func releaseMissionShips(missionID: Int) {}
    func syncLiveMunitions(into player: inout PlayerState) {}
    func reloadLiveMunitions(from player: PlayerState) {}
}

public struct MissionOffer: Sendable {
    public let mission: MissionRes
    /// Wildcards expanded; `mission.displayName` still holds raw `<DST>`.
    public let title: String
    public let briefingText: String
    public let pictureID: Int?
    public let acceptButton: String
    public let refuseButton: String
    public let canRefuse: Bool
    public let canAccept: Bool

    public init(mission: MissionRes, title: String, briefingText: String, pictureID: Int? = nil,
                acceptButton: String, refuseButton: String, canRefuse: Bool, canAccept: Bool = true) {
        self.mission = mission
        self.title = title
        self.briefingText = briefingText
        self.pictureID = pictureID
        self.acceptButton = acceptButton
        self.refuseButton = refuseButton
        self.canRefuse = canRefuse
        self.canAccept = canAccept
    }
}

public enum StoryNotification: Sendable, Equatable {
    case missionAccepted(missionID: Int, name: String)
    case missionCompleted(missionID: Int, name: String)
    case missionFailed(missionID: Int, name: String)
    case missionAborted(missionID: Int, name: String)
    case creditsChanged(delta: Int, total: Int)
    case outfitGranted(outfitID: Int)
    case outfitRemoved(outfitID: Int)
    case rankActivated(rankID: Int)
    case rankDeactivated(rankID: Int)
    case cronStarted(cronID: Int)
    case cronEnded(cronID: Int)
    case disasterTriggered(oopsID: Int)
    case stellarDominated(spobID: Int)
    case stellarReleased(spobID: Int)
    case escortDailyFeeCharged(total: Int)
    case escortDeparted(escortID: Int, name: String)
}

open class LoggingGameServices: GameServices {
    public var log: [String] = []
    public var lastOffer: MissionOffer?
    public init() {}

    private func record(_ s: String) { log.append(s) }

    open func presentMissionOffer(_ offer: MissionOffer) {
        lastOffer = offer
        record("offer mission #\(offer.mission.id) \"\(offer.mission.name)\"")
    }
    open func showStoryText(_ text: String, title: String) {
        record("text[\(title)]: \(text.prefix(60))")
    }
    open func playSound(id: Int) { record("sound #\(id)") }
    open func spawnMissionShips(missionID: Int, mission: MissionRes) {
        record("spawn ships for mission #\(missionID) (count \(mission.shipCount))")
    }
    open func changePlayerShip(to shipID: Int, mode: ChangeShipMode) {
        record("change ship → #\(shipID) (\(mode))")
    }
    open func movePlayer(toSystem systemID: Int, keepPosition: Bool) {
        record("move player → system #\(systemID)")
    }
    open func setStellarDestroyed(spobID: Int, destroyed: Bool) {
        record("stellar #\(spobID) destroyed=\(destroyed)")
    }
    open func leaveStellar(message: String?) {
        record("leave stellar: \(message ?? "")")
    }
    open func notify(_ event: StoryNotification) { record("notify \(event)") }
    open func showNews(text: String, govt: Int?) {
        record("news[\(govt.map(String.init) ?? "independent")]: \(text.prefix(60))")
    }
    open func showOverlayMessage(_ text: String) { record("overlay: \(text)") }
    open func closeSpaceportScreen() { record("close spaceport screen") }
    open func releaseMissionShips(missionID: Int) { record("release ships of mission #\(missionID)") }
    open func syncLiveMunitions(into player: inout PlayerState) {}
    open func reloadLiveMunitions(from player: PlayerState) {}
}

public extension GameServices {
    func showStoryText(_ text: String, title: String, descID: Int) {
        showStoryText(text, title: title)
    }
}
