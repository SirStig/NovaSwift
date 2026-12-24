import Foundation

/// `ai_state_code` 0x00-0x16 (0x00405590), kept as the original's integers.
public enum OriginalAIState {
    public static let idle = 0x00
    public static let travel = 0x01
    public static let departJump = 0x02
    public static let retreat = 0x03
    public static let attack = 0x04
    public static let returnToLeader = 0x05
    public static let park = 0x06
    public static let scanApproach = 0x07
    public static let arrival = 0x08
    public static let refuel = 0x09
    public static let escortStation = 0x0a
    public static let squadJump = 0x0b
    public static let playerStation = 0x0c
    public static let board = 0x0d
    public static let coast = 0x0e
    public static let repair = 0x0f
    public static let asteroid = 0x10
    public static let debris = 0x11
    public static let stellarAttack = 0x12
    public static let disengaged = 0x13
    public static let gateEntry = 0x14
    public static let gateEmerge = 0x15
    public static let yield = 0x16
}

/// `ai_control_mode` 0x00-0x17 (0x00408150); unrelated to the state numbers.
public enum OriginalAIMode {
    public static let idle = 0x00
    public static let brake = 0x01
    public static let travel = 0x02
    public static let departCentre = 0x03
    public static let jumpSpinUp = 0x04
    public static let strafeAway = 0x05
    public static let pursuit = 0x06
    public static let strafe = 0x07
    public static let follow = 0x08
    public static let holdAtDistance = 0x09
    public static let arrivalSlowdown = 0x0a
    public static let formationHold = 0x0b
    public static let velocityMatch = 0x0c
    public static let squadJumpHold = 0x0d
    public static let combatBrake = 0x0e
    public static let boardHold = 0x0f
    public static let evasiveBreak = 0x10
    public static let boost = 0x11
    public static let swarm = 0x12
    public static let scriptedManeuver = 0x13
    public static let scriptedMatch = 0x14
    public static let freeflightAnchor = 0x15
    public static let stellarAim = 0x16
    public static let gateHandoff = 0x17
}

/// The original stores a ship slot or a stellar resource id here.
public enum OriginalAIRef: Equatable, Sendable {
    case none
    case ship(Int)
    case stellar(Int)

    var shipID: Int? {
        if case let .ship(id) = self { return id }
        return nil
    }

    public var stellarID: Int? {
        if case let .stellar(id) = self { return id }
        return nil
    }
}

/// One bank per request via selectors 0x0040d470, 0x0040d220, 0x0040ce00, 0x0040d910, 0x0040d7e0.
struct OriginalAIFire: OptionSet {
    let rawValue: Int
    static let direct = OriginalAIFire(rawValue: 1)
    static let guided = OriginalAIFire(rawValue: 2)
    static let turret = OriginalAIFire(rawValue: 4)
    static let general = OriginalAIFire(rawValue: 8)
    static let unguided = OriginalAIFire(rawValue: 16)
}

/// Positions use engine units on `Ship`; speeds here are the original's px/tick.
public final class OriginalAIShipState {
    public let entityID: Int
    /// `ai_behavior_code`: 1-4 Bible AI types, 5 carried fighter, 6 escort.
    public internal(set) var behavior: Int
    public internal(set) var state = OriginalAIState.idle
    public internal(set) var mode = OriginalAIMode.idle
    public internal(set) var primary: Int?
    public internal(set) var secondary: OriginalAIRef = .none
    /// `ai_hostility_accumulator`: damage since last stand-down; wraps as signed 16-bit.
    public internal(set) var hostility: Int16 = 0
    /// `random_ai_render_cadence`: aggression. `Rand(3) ^ 2`, 2 for escorts, përs Aggress 1/2/4. Sets the acquisition box (× 600 px) and retreat threshold.
    public internal(set) var cadence: Int
    /// `ai_maneuver_timer_ms`, actually ticks; while positive the ship coasts.
    var maneuverTimer: Double = 0
    /// `hyperspace_jump_timer`; -999 = fresh arrival.
    var jumpTimer: Double = 0
    /// `ai_mode_start_time_ms`: 60 Hz clock at spin-up start.
    var modeStart60: Double = 0
    var desiredHeadingDeg = 0
    /// `ai_desired_speed` px/tick; negative = arrival override.
    var desiredSpeed: Double = 0
    /// `ai_forward_thrust_cmd` px/tick².
    var thrustCommand: Double = 0
    /// The original advances the arrival override once per raw call.
    var arrivalCallPhase: Double = 0
    var evasiveHeadingDeg = 0
    /// `jump_destination_stellar_id`; -2 = none.
    var jumpDestination = -2
    var cachedScanTarget: Int?
    var swarmMate: Int?
    /// `escort_command_code`: 0 Formation, 1 Defend, 2 Attack, 3 Return, 4 Hold.
    public internal(set) var escortCommand = -1
    /// `+0xc4`: ordered since spawn. Fighters need it to obey Return; a category order lapses when no escort holds it.
    var escortCommandPending = false
    /// `+0xc90a`: copied each frame from `categoryCommand`; -1 = Formation.
    public internal(set) var playerOrder = -1
    /// `+0xc922`: chatter voice 0 or 1; -1 until rolled.
    var voice = -1
    var isSquadLeader = false
    var resolvedLeader: Int?
    var formationOffset: Vec2?
    /// `ai_odds_score` (0x004133f0): hostile over allied strength.
    var odds: Double = 0
    var patience: Double = -1
    /// `+0xBD`: gates mode-0x11 boosts.
    var afterburnerLatch = false
    /// `defense_fleet_home_stellar_id`
    var defenseHome: Int?
    var boarded = false
    var fire = OriginalAIFire()
    /// `active_weapon_bank_slot` (+0x72): persists until a selector arms another; aim leads with it.
    var activeBank: Int?
    var mirroredState: AIState?

    /// 0x00428340, in ticks: emerging ships hide until the timer reaches 16, then lose the white wash; entering ships (mode 0x17) wash to white. `white` = fog level / 32.
    public var gateFade: (hidden: Bool, white: Double)? {
        if mode == OriginalAIMode.gateHandoff {
            let level = min(max((32 - 2 * maneuverTimer).rounded(), 0), 32)
            return (false, level / 32)
        }
        guard state == OriginalAIState.gateEmerge else { return nil }
        if maneuverTimer > 16 { return (true, 1) }
        let elapsed = min(max((16 - maneuverTimer).rounded(), 0), 16)
        return (false, 1 - elapsed / 16)
    }

    init(entityID: Int, behavior: Int, cadence: Int) {
        self.entityID = entityID
        self.behavior = behavior
        self.cadence = cadence
    }

    /// 0x00410670
    func enterDeparture(clock60: Double) {
        state = OriginalAIState.departJump
        if jumpTimer < 0 { jumpTimer = 0 }
        primary = nil
        modeStart60 = clock60
    }

    /// 0x00410dd0
    func resetTargets() {
        if state != OriginalAIState.refuel && state != OriginalAIState.repair {
            state = OriginalAIState.idle
            mode = OriginalAIMode.idle
        }
        secondary = .none
        jumpTimer = 0
        thrustCommand = 0
        desiredSpeed = 0
    }

    func standDown() {
        state = OriginalAIState.idle
        mode = OriginalAIMode.idle
        primary = nil
        secondary = .none
    }
}
