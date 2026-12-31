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

    /// Flags 0x0100 never spawns again, 0x0800 leaves, 0x0040 swaps in the mission's special ship.
    /// A boarding offer (0x0045a3d0) applies only 0x0100, declined or not; a hail (0x00454910) applies all three, on accept.
    public static func settle(personID: Int, mission: MissionRes, accepted: Bool, engine: StoryEngine,
                              state: inout PlayerState, world: World?, game: NovaGame) {
        guard let pers = game.pers(personID) else { return }
        let boarding = pers.offerMissionOnBoard
        if pers.deactivateAfterMission, accepted || boarding { state.recordPersDefeated(personID) }
        guard accepted, !boarding, let world else { return }
        if pers.leaveAfterMission {
            world.npcs.first { $0.personID == personID }?.brain?.state = .departing
        }
        if pers.replacedByMissionShip, mission.shipCount == 1, mission.shipDude >= 128,
           let am = state.activeMission(mission.id),
           let ship = world.npcs.first(where: { $0.personID == personID }),
           let id = world.replaceWithMissionShip(entityID: ship.entityID, missionID: mission.id,
                                                 dudeID: mission.shipDude,
                                                 goal: mission.shipGoal,
                                                 behavior: mission.shipBehaviorMode,
                                                 name: engine.missionShipName(am, mission),
                                                 subtitle: engine.missionShipSubtitle(am, mission)),
           let hull = world.ship(id: id)?.shipTypeID,
           mission.flags1 & 0x0800 != 0,
           let i = state.activeMissions.firstIndex(where: { $0.missionID == mission.id }) {
            state.activeMissions[i].lockedShipType = hull
        }
    }
}
