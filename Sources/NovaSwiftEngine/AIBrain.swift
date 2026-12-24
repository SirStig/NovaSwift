import Foundation
import NovaSwiftKit

public enum EscortOrder: String, Sendable, CaseIterable, Identifiable {
    case aggressive   // hunt the player's target / any nearby hostile
    case defensive    // fly formation, adopt the player's target, fight back
    case evasive      // avoid combat; flee threats, otherwise keep formation
    case hold         // stop and hold position; don't follow or engage
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .aggressive: return "Aggressive"
        case .defensive:  return "Defensive"
        case .evasive:    return "Evasive"
        case .hold:       return "Hold Position"
        }
    }
}

public enum AIState: String, Sendable {
    case spawning      // just arrived; pick an initial goal
    case traveling     // trader heading to a planet
    case landing       // trader on final approach, coasting to the pad
    case docked
    case patrolling    // warship roaming, watching for hostiles
    case orbiting
    case scanning
    case attacking     // engaged with a target
    case fleeing       // hurt / outmatched; running for the hyperspace edge
    case departing     // leaving the system (heading to the jump edge)
    case escorting     // sticking with a fleet leader
    case assisting
}

/// Fields mirrored from `OriginalAI`, which makes the decisions.
public final class AIBrain {
    public var aiType: AIType
    public var state: AIState = .spawning
    public var homeGovt: Int
    public var targetID: Int?
    /// Despite the name, fleet-wide: set on whichever side of a fight isn't in the player's fleet.
    public var provokedByPlayer = false
    /// `World.playerEntityID` (0) marks a player escort, commanded via `escortOrder`.
    public var leaderID: Int?
    public var formationSlot = 0
    /// Includes the flagship, which has no `leaderID`.
    public var isFleetMember = false
    public var fleetID: Int?
    /// Player escorts only; NPC-fleet escorts always behave as `.defensive`.
    public var escortOrder: EscortOrder = .defensive

    /// Mission `ShipBehav` override (Nova Bible).
    /// `.standard` (the default) leaves the ship on its normal
    /// disposition; the others replace who it treats as friend/foe. Set by
    /// `World.spawnMissionShips` on a mission's special ships:
    /// - `.attackPlayer`  — the player is always hostile, whatever the govt;
    ///   the ship locks the player and engages.
    /// - `.protectPlayer` — the player is never hostile; the ship is wired as
    ///   one of the player's escorts (`leaderID = playerEntityID`) at spawn, so
    ///   the existing escort logic makes it defend the player. Nothing extra is
    ///   needed here beyond the friend/foe flip.
    /// - `.attackStellars` — the original AI's 0x004053c0 directive takes the
    ///   ship to state 0x12 against a hostile destroyable stellar, else flies
    ///   it as a warship (`OriginalAI.stellarAttackDirective`).
    public var behaviorOverride: MissionShipBehavior = .standard

    var departViaGateID: Int?

    /// `pêrs.Aggress` (1 close ... 3 far) standoff distance; nil for ordinary NPCs.
    public var personAggression: Int?
    public var personCoward: Int?

    /// Original ship +0xc8cc: player-acquisition box of `cadence × 600` px per axis and retreat threshold (1: 30%, 2: 15%, else never).
    public var cadence = 2

    public static func cadence(forAggress aggress: Int) -> Int {
        aggress >= 3 ? 4 : max(1, aggress)
    }

    public init(aiType: AIType, govt: Int) {
        self.aiType = aiType
        self.homeGovt = govt
    }

    public func beginAssisting() {
        state = .assisting
    }


    /// A disabled hulk is still hostile to a ship with a lethal weapon (AI-04).
    func isHostile(_ me: Ship, _ other: Ship, _ world: World) -> Bool {
        guard other.isAlive, other.entityID != me.entityID else { return false }
        guard !other.disabled || Self.hasLethalWeapon(me) else { return false }
        guard world.canTarget(other, by: me) else { return false }
        if other.isPlayer {
            switch behaviorOverride {
            case .attackPlayer:  return true
            case .protectPlayer: return false
            case .standard, .attackStellars: break
            }
            if world.isPlayerFleetMember(me.entityID) { return false }
            if provokedByPlayer { return true }
            // Grudges apply only to përs with Flags 0x0001 (AI-07).
            if let pid = me.personID, me.personFlags & 0x0001 != 0,
               world.playerPersGrudges.contains(pid) { return true }
            return flagsPlayer(me, player: other, world)
        }
        // The player's whole fleet, including escorts' fighters, shares enemies.
        let meIsFleet = world.isPlayerFleetMember(me.entityID)
        let otherIsFleet = world.isPlayerFleetMember(other.entityID)
        if meIsFleet != otherIsFleet {
            let outsider = meIsFleet ? other : me
            if outsider.brain?.provokedByPlayer == true { return true }
        }
        return world.diplomacy?.areEnemies(me.government, other.government) ?? false
    }

    /// Player-hostility arm of 0x0040e020 (AI-05): never for independents; xenophobes see the player anywhere; others need them within `cadence × 600` px per axis.
    func flagsPlayer(_ me: Ship, player: Ship, _ world: World) -> Bool {
        guard let dip = world.diplomacy, me.government != independentGovt,
              let gov = dip.govt(me.government) else { return false }
        if gov.alwaysAttacksPlayer { return true }
        if gov.xenophobic { return dip.xenophobeTargetsPlayer(me.government) }
        let reach = Double(cadence * 600)
        let d = player.position - me.position
        return abs(d.x) <= reach && abs(d.y) <= reach && dip.reputationFlagsPlayer(me.government)
    }

    // MARK: Helpers shared with the original AI

    /// 0x00415c10: a primary that does armor damage, isn't disable-only and has ammo.
    static func hasLethalWeapon(_ ship: Ship) -> Bool {
        ship.weapons.contains {
            $0.spec.guidance != .bay && !$0.spec.isSecondary && $0.spec.armorDamage > 0
                && !$0.spec.disablesOnly && $0.ammo != 0
        }
    }


    /// Follows course while moving, nose when slow, blended around 15% of top speed to avoid snapping the wedge.
    public static func wingHeading(for leader: Ship) -> Double {
        let speedFrac = leader.velocity.length / max(leader.stats.maxSpeed, 1)
        let lo = 0.08, hi = 0.22   // band centered on the old 0.15 cutoff
        let raw = min(1, max(0, (speedFrac - lo) / (hi - lo)))
        let t = raw * raw * (3 - 2 * raw)
        let delta = angleDelta(from: leader.angle, to: leader.velocity.angle)
        return leader.angle + t * delta
    }

    public static func formationStation(leaderPosition: Vec2, leaderRadius: Double,
                                        heading: Double, slot: Int, escortRadius: Double) -> Vec2 {
        // Filled wedge with the leader as lone apex: escort row r (from 1) holds r+1 ships.
        var remaining = slot
        var row = 1                      // leader is the tip (row 0); escorts begin at row 1
        while remaining > row {          // row r holds r+1 ships (row 1 = 2, row 2 = 3, …)
            remaining -= (row + 1)
            row += 1
        }
        let rowCap = row + 1
        let col = remaining              // 0..<rowCap within this row
        // Spacing keys off the escort's hull, not the leader's.
        let lateralSpacing = max(20, escortRadius * 2 + 6)
        let depthSpacing = max(24, escortRadius * 2 + 8)
        let firstRowGap = leaderRadius + escortRadius + 10
        let lateral = (Double(col) - Double(rowCap - 1) / 2.0) * lateralSpacing  // right of the leader (+) / left (−)
        let behind = -(firstRowGap + depthSpacing * Double(row - 1))             // trailing the leader (row 1 sits one clearance back)
        // forward = (sin a, cos a), right = (cos a, -sin a).
        let fwd = Vec2(sin(heading), cos(heading))
        let right = Vec2(cos(heading), -sin(heading))
        return leaderPosition + fwd * behind + right * lateral
    }
}
