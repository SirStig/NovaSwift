import Foundation
import NovaSwiftKit
import NovaSwiftEngine

// Mission runtime to live `World` glue, shared by the Apple app and Godot.

public protocol MissionShipHost: AnyObject {
    /// Checked before spawning so a system never stacks sets.
    func hasMissionShips(_ missionID: Int) -> Bool
    func missionShipInView(_ missionID: Int) -> Bool
    /// Jumps in after the original's rearm delay.
    func scheduleMissionArrival(missionID: Int, dudeID: Int, count: Int, goal: MissionShipGoal,
                                behavior: MissionShipBehavior, auxiliary: Bool,
                                preferredShipID: Int?, name: String, subtitle: String)
    @discardableResult
    func spawnMissionShips(missionID: Int, dudeID: Int, count: Int,
                           goal: MissionShipGoal, behavior: MissionShipBehavior,
                           government: Int?, arrival: World.ArrivalMode,
                           navStellarIndex: Int?, startsCloaked: Bool,
                           preferredShipID: Int?, name: String, subtitle: String) -> [Int]
}

public final class WorldMissionShipHost: MissionShipHost {
    public let world: World
    public var viewHalfExtent: Vec2

    public init(world: World, viewHalfExtent: Vec2 = Vec2(640, 400)) {
        self.world = world
        self.viewHalfExtent = viewHalfExtent
    }

    public func hasMissionShips(_ missionID: Int) -> Bool {
        world.npcs.contains { $0.missionID == missionID } || world.hasPendingMissionArrival(missionID: missionID)
    }

    public func missionShipInView(_ missionID: Int) -> Bool {
        let p = world.player.position
        return world.npcs.contains {
            $0.missionID == missionID && $0.isAlive && !$0.isCloaked
                && abs($0.position.x - p.x) <= viewHalfExtent.x
                && abs($0.position.y - p.y) <= viewHalfExtent.y
        }
    }

    public func scheduleMissionArrival(missionID: Int, dudeID: Int, count: Int, goal: MissionShipGoal,
                                       behavior: MissionShipBehavior, auxiliary: Bool,
                                       preferredShipID: Int?, name: String, subtitle: String) {
        let delay = auxiliary ? world.missionAuxDelay() : world.missionRearmDelay(goal: goal, behavior: behavior)
        world.scheduleMissionArrival(missionID: missionID, dudeID: dudeID, count: count, goal: goal,
                                     behavior: behavior, auxiliary: auxiliary, delayCalls: delay,
                                     preferredShipID: preferredShipID, name: name, subtitle: subtitle)
    }

    @discardableResult
    public func spawnMissionShips(missionID: Int, dudeID: Int, count: Int,
                                  goal: MissionShipGoal, behavior: MissionShipBehavior,
                                  government: Int?, arrival: World.ArrivalMode,
                                  navStellarIndex: Int?, startsCloaked: Bool,
                                  preferredShipID: Int?, name: String, subtitle: String) -> [Int] {
        world.spawnMissionShips(missionID: missionID, dudeID: dudeID, count: count, goal: goal,
                                behavior: behavior, government: government, arrival: arrival,
                                navStellarIndex: navStellarIndex, startsCloaked: startsCloaked,
                                preferredShipID: preferredShipID, name: name, subtitle: subtitle)
    }
}

public enum FlightMissions {

    /// `ShipStart` 1 jumps in; others just appear.
    public static func arrivalMode(forShipStart code: Int) -> World.ArrivalMode {
        code == 1 ? .hyperspace : .populate
    }

    /// Spawns special and aux ships when the player is in the matching system. Returns true if the player changed (legacy ShipSyst resolved); adopt `engine.player`.
    @discardableResult
    public static func spawnActiveShips(engine: StoryEngine, host: MissionShipHost, currentSystem: Int) -> Bool {
        let game = engine.game
        var changed = false
        // Legacy slots saved before ShipSyst was resolved at accept.
        if engine.player.activeMissions.contains(where: { $0.shipSystemResolved != true }) {
            engine.resolveLegacyMissionShipSystems()
            changed = true
        }
        for am in engine.player.activeMissions {
            guard let m = game.mission(am.missionID), !host.hasMissionShips(m.id) else { continue }

            // 0x0041d6e0: spawn whenever ShipSyst matches, whatever the goal, only as many as are still alive.
            let liveCount = specialShipsToSpawn(am, m)
            let goalEligible = liveCount > 0 && m.shipDude >= 128
            let goalSystemMatches = engine.shipSystemMatches(am, currentSystem: currentSystem)
            let shipName = engine.missionShipName(am, m)
            let shipSubtitle = engine.missionShipSubtitle(am, m)
            if goalEligible, goalSystemMatches {
                if m.shipStart == 1 {
                    // ShipStart 1 waits its rearm delay, then jumps in from the previous system's side.
                    host.scheduleMissionArrival(missionID: m.id, dudeID: m.shipDude,
                                                count: liveCount, goal: m.shipGoal,
                                                behavior: m.shipBehaviorMode, auxiliary: false,
                                                preferredShipID: am.lockedShipType,
                                                name: shipName, subtitle: shipSubtitle)
                } else {
                    host.spawnMissionShips(missionID: m.id, dudeID: m.shipDude,
                                           count: liveCount, goal: m.shipGoal,
                                           behavior: m.shipBehaviorMode, government: nil,
                                           arrival: arrivalMode(forShipStart: m.shipStart),
                                           navStellarIndex: (-16 ... -1).contains(m.shipStart) ? -1 - m.shipStart : nil,
                                           startsCloaked: m.shipStart == 2,
                                           preferredShipID: am.lockedShipType,
                                           name: shipName, subtitle: shipSubtitle)
                }
            } else if m.shipCount > 0 {
                Log.mission.debug("spawnActiveShips: mission \(m.id) goal ships not spawned (eligible=\(goalEligible), systemMatches=\(goalSystemMatches), shipSystem=\(m.shipSystem), currentSys=\(currentSystem), remaining=\(am.shipObjectivesRemaining))")
            }

            // Aux ships jump in after `Rand(70) + 70` ticks; without Flags 0x0010 each spends the budget.
            let auxLeft = m.infiniteAuxShips ? m.auxShipCount : (am.auxShipsRemaining ?? m.auxShipCount)
            if auxLeft > 0, m.auxShipDude >= 128,
               engine.auxSystemMatches(am, m, currentSystem: currentSystem) {
                host.scheduleMissionArrival(missionID: m.id, dudeID: m.auxShipDude, count: auxLeft,
                                            goal: .none, behavior: .standard, auxiliary: true,
                                            preferredShipID: nil, name: "", subtitle: "")
            }
        }
        return changed
    }

    /// The original's live count (0x0041af90): destroyed fleet ships never respawn, goal-less ones included. Kill-type goals also stop at targets already dealt with.
    public static func specialShipsToSpawn(_ am: ActiveMission, _ m: MissionRes) -> Int {
        guard m.shipCount > 0 else { return 0 }
        let passiveGoal = m.shipGoal == .escort || m.shipGoal == .observe || m.shipGoal == .none
        let alive = max(0, m.shipCount - (am.shipsDestroyed ?? 0))
        return passiveGoal ? alive : min(alive, am.shipObjectivesRemaining)
    }

    /// Escort counts once its ships exist, observe once one is visible and uncloaked.
    public static func dueSightings(state: PlayerState, game: NovaGame, host: MissionShipHost) -> [Int] {
        state.activeMissions.compactMap { am -> Int? in
            guard !(am.shipsSighted ?? false), let m = game.mission(am.missionID) else { return nil }
            switch m.shipGoal {
            case .escort:  return host.hasMissionShips(m.id) ? m.id : nil
            case .observe: return host.missionShipInView(m.id) ? m.id : nil
            default:       return nil
            }
        }
    }

    /// Last ship with no return leg completes and pays.
    public static func shipGoalReached(engine: StoryEngine, missionID: Int, goal: MissionShipGoal) {
        switch goal {
        case .disable, .escort: engine.missionShipDisabled(missionID: missionID)
        case .board, .rescue:   engine.missionShipBoarded(missionID: missionID)
        default:                engine.missionShipDestroyed(missionID: missionID)
        }
    }

    /// Destroyed fails disable, escort and unboarded board/rescue goals; chase-off also counts a jump out.
    public static func shipLost(engine: StoryEngine, missionID: Int, goal: MissionShipGoal) {
        if goal == .chaseOff {
            engine.missionShipLeft(missionID: missionID)
        } else {
            engine.missionShipDestroyed(missionID: missionID)
        }
    }

    @discardableResult
    public static func failActive(engine: StoryEngine, where predicate: (MissionRes) -> Bool) -> Bool {
        let ids = engine.player.activeMissions.map(\.missionID)
        var failedAny = false
        for id in ids {
            guard let m = engine.game.mission(id), predicate(m) else { continue }
            engine.failMission(id)
            failedAny = true
        }
        return failedAny
    }

    /// 0x0041ad50, capped at AuxShipCount.
    public static func creditSurvivingAuxShips(_ survivors: [Int: Int], state: inout PlayerState, game: NovaGame) {
        for (missionID, count) in survivors {
            guard let m = game.mission(missionID), !m.infiniteAuxShips,
                  let i = state.activeMissions.firstIndex(where: { $0.missionID == missionID })
            else { continue }
            let left = state.activeMissions[i].auxShipsRemaining ?? m.auxShipCount
            state.activeMissions[i].auxShipsRemaining = min(m.auxShipCount, left + count)
        }
    }
}
