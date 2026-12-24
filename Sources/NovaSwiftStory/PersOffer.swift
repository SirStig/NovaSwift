import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Holds the per-person aftermath of accepting, shared by all frontends.
public enum FlightPersOffer {

    /// False also when a textless can't-refuse offer activated silently; adopt `engine.player`.
    public static func present(missionID: Int, engine: StoryEngine, game: NovaGame) -> Bool {
        guard let mission = game.mission(missionID) else { return false }
        return engine.present(mission)
    }

    /// 0x0100 never spawns again, 0x0800 leaves, 0x0040 swaps in the mission's special ship.
    public static func afterAccept(personID: Int, offer: MissionOffer, engine: StoryEngine,
                                   state: inout PlayerState, world: World?, game: NovaGame) {
        guard let pers = game.pers(personID) else { return }
        if pers.deactivateAfterMission { state.recordPersDefeated(personID) }
        guard let world else { return }
        if pers.leaveAfterMission {
            world.npcs.first { $0.personID == personID }?.brain?.state = .departing
        }
        if pers.replacedByMissionShip, offer.mission.shipCount == 1, offer.mission.shipDude >= 128,
           let am = state.activeMission(offer.mission.id),
           let ship = world.npcs.first(where: { $0.personID == personID }),
           let id = world.replaceWithMissionShip(entityID: ship.entityID, missionID: offer.mission.id,
                                                 dudeID: offer.mission.shipDude,
                                                 goal: offer.mission.shipGoal,
                                                 behavior: offer.mission.shipBehaviorMode,
                                                 name: engine.missionShipName(am, offer.mission),
                                                 subtitle: engine.missionShipSubtitle(am, offer.mission)),
           let hull = world.ship(id: id)?.shipTypeID,
           offer.mission.flags1 & 0x0800 != 0,
           let i = state.activeMissions.firstIndex(where: { $0.missionID == offer.mission.id }) {
            state.activeMissions[i].lockedShipType = hull
        }
    }
}
