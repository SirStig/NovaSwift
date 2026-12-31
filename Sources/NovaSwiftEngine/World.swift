import Foundation
import NovaSwiftKit

/// Player input and NPC AI both produce this; the simulation reads nothing else.
public struct ControlIntent: Equatable {
    public var turnLeft = false
    public var turnRight = false
    public var thrust = false
    public var reverse = false      // reverse thrust / brake-to-stop assist
    public var afterburner = false  // burn fuel for a speed / accel boost
    public var firePrimary = false
    public var fireSecondary = false
    /// Alt-−, UI-15. Ignored for NPCs.
    public var selfDestruct = false
    /// Radians, compass. Discrete turn input overrides it.
    public var desiredHeading: Double?
    /// nil = `npcSelectedMounts` chooses. Ignored for the player.
    public var npcMounts: Set<Int>?
    public init() {}

    /// Discrete turns win, else the first `desiredHeading`.
    public static func combined(_ sources: ControlIntent...) -> ControlIntent {
        var r = ControlIntent()
        for s in sources {
            r.turnLeft = r.turnLeft || s.turnLeft
            r.turnRight = r.turnRight || s.turnRight
            r.thrust = r.thrust || s.thrust
            r.reverse = r.reverse || s.reverse
            r.afterburner = r.afterburner || s.afterburner
            r.firePrimary = r.firePrimary || s.firePrimary
            r.fireSecondary = r.fireSecondary || s.fireSecondary
            r.selfDestruct = r.selfDestruct || s.selfDestruct
            if r.desiredHeading == nil { r.desiredHeading = s.desiredHeading }
        }
        // Opposing turns cancel and look broken, so log once per change.
        if r.turnLeft && r.turnRight {
            if !loggedTurnConflict {
                loggedTurnConflict = true
                Log.physics.debug("ControlIntent.combined: turnLeft and turnRight both set across combined sources — they cancel out to a net-zero turn")
            }
        } else {
            loggedTurnConflict = false
        }
        return r
    }
    private static var loggedTurnConflict = false
}

/// The original flies NPCs inertialess only with `shïp` Flags2 0x0040 (0x00433050); wider scopes are the `formationFlying` enhancement.
public enum AIInertialessScope: Sendable {
    case off
    case formations
    case all
}

public struct FlightTuning {
    public var speedScale: Double      // stat → max px/sec
    public var accelScale: Double      // stat → px/sec²
    public var turnScale: Double       // stat → deg/sec
    public var dragPerSecond: Double   // gentle space drag so ships settle (0 = pure Newtonian)
    public var aiInertialess: AIInertialessScope = .off

    /// Speed/100 px/tick, Accel/10000 × 2.0 px/tick², Maneuver × 0.1 deg/tick (0x004bd3c0, 0x004640a0, 0x004642e0).
    public static let original = FlightTuning(speedScale: 0.30, accelScale: 0.18,
                                              turnScale: 3.0, dragPerSecond: 0.0)

    public static let `default` = original

    public init(speedScale: Double, accelScale: Double, turnScale: Double, dragPerSecond: Double) {
        self.speedScale = speedScale
        self.accelScale = accelScale
        self.turnScale = turnScale
        self.dragPerSecond = dragPerSecond
    }

    public init(enhancements e: GameplayEnhancements) {
        self = .original
        aiInertialess = e.formationFlying ? .formations : .off
    }
}

public struct ShipStats {
    public let maxSpeed: Double        // px/sec
    public let acceleration: Double    // px/sec²
    public let turnRate: Double        // rad/sec
    public let rotationFrames: Int     // sprite frames for a full 360°
    /// `trunc(Maneuver × 0.1 + Σ ModType-9 × 0.01)` deg/tick, min 1 (0x00463e70, 0x0044c8d7). NPCs use unrounded `turnRate`.
    public let playerTurnDegPerTick: Int

    public init(maxSpeed: Double, acceleration: Double, turnRate: Double, rotationFrames: Int = 36) {
        self.maxSpeed = maxSpeed
        self.acceleration = acceleration
        self.turnRate = turnRate
        self.rotationFrames = rotationFrames
        let degPerTick = turnRate * 180 / .pi / OriginalClock.ticksPerSecond
        self.playerTurnDegPerTick = degPerTick > 0 ? max(1, Int((degPerTick + 1e-9).rounded(.down))) : 0
    }

    /// `turnBonus`: hundredths of a degree per tick.
    public init(speed: Int, acceleration: Int, turnRate: Int, turnBonus: Int = 0,
                rotationFrames: Int = 36, tuning: FlightTuning = .default) {
        self.maxSpeed = Double(speed) * tuning.speedScale
        self.acceleration = Double(acceleration) * tuning.accelScale
        // Hundredths keep truncation exact; a low rate floors to 1°/tick only if the hull's own is >= 1.
        let hundredths = turnRate * 10 + turnBonus
        let unrounded = turnRate >= 10 && hundredths < 100 ? 100 : max(0, hundredths)
        self.turnRate = Double(unrounded) / 10 * tuning.turnScale * .pi / 180.0
        self.rotationFrames = rotationFrames
        self.playerTurnDegPerTick = turnRate > 0 ? max(1, hundredths / 100) : max(0, hundredths / 100)
    }

    func scaled(speedAndThrust k: Double) -> ShipStats {
        ShipStats(maxSpeed: maxSpeed * k, acceleration: acceleration * k, turnRate: turnRate,
                  rotationFrames: rotationFrames, playerTurnDegPerTick: playerTurnDegPerTick)
    }

    private init(maxSpeed: Double, acceleration: Double, turnRate: Double,
                 rotationFrames: Int, playerTurnDegPerTick: Int) {
        self.maxSpeed = maxSpeed
        self.acceleration = acceleration
        self.turnRate = turnRate
        self.rotationFrames = rotationFrames
        self.playerTurnDegPerTick = playerTurnDegPerTick
    }
}

public struct RemotePlayerInfo: Equatable {
    public var peerID: String
    public var name: String
    public init(peerID: String, name: String) {
        self.peerID = peerID
        self.name = name
    }
}

/// Heading in radians, 0 = up, clockwise (sprite frame 0).
/// Nil `brain` = externally driven: player (id 0) or co-op `remotePlayer`.
public final class Ship {
    public var position: Vec2
    public var velocity: Vec2
    public var angle: Double
    public let stats: ShipStats
    public let name: String

    /// Render interpolation only; the simulation never reads these.
    public var renderPrevPosition: Vec2
    public var renderPrevAngle: Double

    /// Player == 0; not the `shïp` id.
    public var entityID: Int = 0
    /// 1...63, lowest free (0x004254b0); the target cycle follows slot order.
    public var slot: Int = 0
    /// `shän` Flags 0x0002.
    public var fold = HullFoldState()
    public var shipTypeID: Int = -1
    /// Stable `EscortRecord` link across jumps; `entityID` changes each spawn.
    public var escortRecordID: Int?
    public var explosionSoundID: Int?
    public var explosionBoomID: Int?
    public var government: Int = independentGovt
    public var radius: Double = 16
    public var exitPoints: ShipExitPoints?

    public var maxShield: Double = 100
    public var shield: Double = 100
    public var maxArmor: Double = 100
    public var armor: Double = 100
    public var shieldRechargePerSec: Double = 8
    public var armorRechargePerSec: Double = 0
    public var weapons: [WeaponMount] = []

    /// nil (`+0x72 == -1`, B-1) fires nothing. Player only.
    public var selectedSecondaryID: Int?

    public var secondaryWeaponIDs: [Int] {
        weapons.filter {
            // WP-27: wëap Flags 0x0002, guidance < 9 or bay.
            let g = $0.spec.guidance
            guard $0.spec.isSecondary, g.rawValue < 9 || g == .bay else { return false }
            // `wëap.Flags2` 0x0800 (0x0044bf50).
            if $0.spec.hiddenWhenOutOfAmmo, !canFireBank($0) { return false }
            return true
        }.map { $0.spec.id }
    }

    public var effectiveSecondaryID: Int? { selectedSecondaryID }

    public var effectiveSecondaryMount: WeaponMount? {
        guard let id = effectiveSecondaryID else { return nil }
        return weapons.first { $0.spec.id == id && $0.spec.isSecondary }
    }

    /// The original's "S" key (UI-15).
    public func clearSecondary() { selectedSecondaryID = nil }

    /// 0x0044bf50: weapon-id order, wrapping.
    public func cycleSecondary(forward: Bool) {
        let ids = secondaryWeaponIDs
        guard !ids.isEmpty else { return }
        guard let current = selectedSecondaryID else {
            selectedSecondaryID = forward ? ids.first : ids.last
            return
        }
        if forward {
            selectedSecondaryID = ids.first { $0 > current } ?? ids.first
        } else {
            selectedSecondaryID = ids.last { $0 < current } ?? ids.last
        }
    }

    /// 0x0044b120: drop a wëap Flags 0x0800 bank that can't fire.
    func autoClearSecondary() {
        guard let id = selectedSecondaryID,
              let mount = weapons.first(where: { $0.spec.id == id }) else { return }
        if mount.spec.flags.persistentSmoke, !canFireBank(mount) { selectedSecondaryID = nil }
    }

    /// 0x00468990 without reload: NPCs skip Flags2 0x0100; cloaked needs 0x4000; 0x0080 needs a key ship; bays a fighter; ammo a round; fuel `(|AmmoType| - 1000) × 0.1`.
    public func canFireBank(_ mount: WeaponMount) -> Bool {
        let spec = mount.spec
        if !isPlayerControlled && spec.aiWontUse { return false }
        if isCloaked && !spec.firesWhileCloaked { return false }
        if spec.requiresKeyCarriedAboard && !carriesKeyShip { return false }
        if spec.guidance == .bay {
            return (fighterBays.first { $0.spec.bayWeaponID == spec.id }?.docked ?? mount.ammo) >= 1
        }
        let t = spec.ammoTypeRaw
        if (0...255).contains(t) { return mount.ammo != 0 }
        if t <= -1000 { return fuel >= Double(abs(t) - 1000) * 0.1 }
        return true
    }

    public func muzzle(exitType: WeaponExitType, index: Int) -> Vec2 {
        let nose = radius + 4
        guard let ep = exitPoints else {
            return position + Vec2.heading(angle) * nose
        }
        // Offsets rotate with the sprite frame's whole-degree heading (B-12).
        if exitType == .center { return position }
        let frames = max(1, stats.rotationFrames)
        let frameDeg = Double((spriteFrame % frames) * 360 / frames)
        return position + ep.muzzleOffset(type: exitType, index: index, angle: frameDeg * .pi / 180, nose: nose)
    }

    public func muzzle(for mount: WeaponMount) -> Vec2 {
        muzzle(exitType: mount.spec.exitType, index: mount.exitCursor)
    }

    /// `wëap.Flags3` 0x0010; 0 if <= 1 point.
    public func closestExitIndex(exitType: WeaponExitType, to target: Vec2) -> Int {
        guard let ep = exitPoints else { return 0 }
        let n = ep.points(for: exitType).count
        guard n > 1 else { return 0 }
        var best = 0
        var bestD = Double.greatestFiniteMagnitude
        for i in 0..<n {
            let d = (muzzle(exitType: exitType, index: i) - target).length
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    /// `shïp.Strength`, for the `gövt.MaxOdds` check.
    public var combatStrength: Double = 1
    /// 10% with `shïp.Flags` 0x0010 (0x004687b0).
    public var disableArmorFraction: Double = Ship.standardDisableFraction
    /// `armor × 100 < maxArmor × 33.333` (0x00575808); 10.0 (0x005757f8) with Flags 0x0010.
    public static let standardDisableFraction = 0.33333
    public static let lowDisableFraction = 0.10
    /// `shïp.Flags2` 0x0080
    public var fleeWhenOutOfAmmo: Bool = false

    public var ionCharge: Double = 0
    /// 0 = hull defines none, never ionized.
    public var ionizeMax: Double = 0
    /// `shïp.Deionize` per tick; 0 sheds 1.0 (`ShipRes.deionizePerTick`).
    public var deionizePerSec: Double = 0
    public var isIonized: Bool { ionizeMax > 0 && ionCharge >= ionizeMax }
    /// 0x0046c160, capped at 0.7: fraction of thrust, coasting turn and top speed lost.
    public var ionIntensity: Double {
        guard ionizeMax > 0, ionCharge > 0 else { return 0 }
        return min(0.7, ionCharge / ionizeMax)
    }
    /// From the last ion hit's `IonizeColor`; nil = default. Cleared when charge dissipates.
    public var ionizeColor: (r: Double, g: Double, b: Double)?
    /// ModTypes 33-36, one per jammer type.
    public var jamming: [Int] = [0, 0, 0, 0]
    public var displayName: String?
    public var displaySubtitle: String?
    /// Raw `shïp.TurnRate`, for rules stated in raw units. 0 if no resource.
    public var rawTurnRate: Int = 0
    /// `shïp.KeyCarried`, < 128 = none. Flags2 0x0080 weapons need one docked.
    public var keyCarriedShipID: Int = -1
    /// 0x00464670. False without KeyCarried (B-9).
    public var carriesKeyShip: Bool {
        guard keyCarriedShipID >= 128 else { return false }
        return fighterBays.contains { $0.spec.fighterShipID == keyCarriedShipID && $0.docked > 0 }
    }
    /// Own plus govt `InhJam1-4`, clamped 0...100.
    public func combinedJamming(govtJamming: [Int]?) -> [Int] {
        (0..<4).map { i in
            let g = (govtJamming?.count ?? 0) > i ? govtJamming![i] : 0
            let s = jamming.count > i ? jamming[i] : 0
            return max(0, min(100, g + s))
        }
    }
    /// ModType 31 or `shïp.Flags3` 0x0002. Only the player's collection emits an event.
    public var hasMiningScoop: Bool = false
    /// ModType 49; NPCs benefit too.
    public var hasRepairSystem: Bool = false
    /// 0x0046d080 (OS-01).
    public var instantJump: Bool = false
    public var hasDensityScanner: Bool = false
    /// ModType 44, -1 = all. Only set on the player.
    public var reinforcementInhibitorClasses: Set<Int> = []
    /// ModType 48, -1 = all.
    public var iffScramblerClasses: Set<Int> = []
    public var paintColor: (r: Double, g: Double, b: Double)?
    /// `shïp.Flags3` 0x0020: ignores gravity and deadly stellars (0x0046e120 / 0x0046e210).
    public var hullShieldsStellars: Bool = false
    /// ModType 41. Only the player's counts.
    public var hasGravityResistOutfit: Bool = false
    /// ModType 42. Only the player's counts.
    public var hasStellarResistOutfit: Bool = false

    public var maxFuel: Double = 0
    public var fuel: Double = 0
    public var fuelRegenPerSec: Double = 0
    public var afterburner: Afterburner?
    public private(set) var afterburnerActive = false
    public internal(set) var engineGlow = EngineGlow()
    /// Turn made in the last step: +1 right, -1 left, 0 when aligned within one step.
    var turnDirection = 0
    var turnAssisted = false
    var lastTurnAngle: Double?

    // Commodity id → tons.
    public var cargoCapacity: Int = 0
    public var cargo: [Int: Int] = [:]
    public var cargoUsed: Int { cargo.values.reduce(0, +) }
    public var cargoFree: Int { max(0, cargoCapacity - cargoUsed) }

    /// -1 = not rolled; 0 once taken, so re-boarding can't duplicate it.
    public var plunderCredits: Int = -1
    /// düde `Booty` flags, 0 for other ships (EC-18).
    public var dudeBooty: Int = 0
    /// 0x00484230: rolled on first boarding; nil = not yet.
    public var plunderCargoRoll: (commodity: Int, tons: Int)??
    public var plunderFuelRoll: Int?
    /// wëap id, rolled once (B-11).
    var plunderAmmoBankID: Int?

    public var crew: Int = 0
    /// Positive `oütf` ModType 25.
    public var marineCrew: Int = 0
    /// Negative `oütf` ModType 25.
    public var captureOddsBonus: Int = 0

    public final class FighterBay {
        public let spec: FighterBaySpec
        public var docked: Int
        public var launchCooldown: Double = 0
        public var deployed: Set<Int> = []
        public init(spec: FighterBaySpec) { self.spec = spec; self.docked = max(0, spec.capacity) }
    }
    public var fighterBays: [FighterBay] = []

    public var cloakFlags: Int = 0
    public var cloakScannerFlags: Int = 0
    public var hasCloak: Bool { cloakFlags != 0 }
    public var cloakEngaged = false
    /// The original's 0-32 fade over 32 (OS-04).
    public var cloakLevel: Double = 0
    /// 0x0046c7a0: past 24/32 fading in, until under 8/32 fading out, past 16/32 at rest.
    public var isCloaked: Bool { Ship.cloakHides(level: cloakLevel, engaged: cloakEngaged) }
    static func cloakHides(level: Double, engaged: Bool) -> Bool {
        let progress = level * 32
        if engaged && level < 1 { return progress > 24 }
        if !engaged && level > 0 { return progress >= 8 }
        return progress > 16
    }
    public var cloakFuelPerSec: Double {
        Double((cloakFlags & 0x0010 != 0 ? 1 : 0) + (cloakFlags & 0x0020 != 0 ? 2 : 0)
             + (cloakFlags & 0x0040 != 0 ? 4 : 0) + (cloakFlags & 0x0080 != 0 ? 8 : 0))
    }
    public var cloakShieldPerSec: Double {
        Double((cloakFlags & 0x0100 != 0 ? 1 : 0) + (cloakFlags & 0x0200 != 0 ? 2 : 0)
             + (cloakFlags & 0x0400 != 0 ? 4 : 0) + (cloakFlags & 0x0800 != 0 ? 8 : 0))
    }
    public var cloakVisibleOnRadar: Bool { cloakFlags & 0x0002 != 0 }
    public var cloakDropsShields: Bool { cloakFlags & 0x0004 != 0 }
    public var cloakDropsOnDamage: Bool { cloakFlags & 0x0008 != 0 }
    public var cloakIsArea: Bool { cloakFlags & 0x1000 != 0 }
    public var areaCloakLevel: Double = 0
    public var effectiveCloakLevel: Double { max(cloakLevel, areaCloakLevel) }
    public var isEffectivelyCloaked: Bool { isCloaked || areaCloakLevel * 32 > 16 }
    public var interferenceReduction: Int = 0
    public var murkModifier: Int = 0
    public var hasEscapePod: Bool = false
    public var hasAutoEject: Bool = false
    public var carrierID: Int?
    public var personID: Int?
    /// 0x0001: a player hit makes it hold a grudge (AI-07).
    public var personFlags = 0
    /// ship +0x78; nil for fleet, përs and fighters. Greetings read its InfoTypes (AI-43).
    public var dudeID: Int?

    public var missionID: Int?
    public var missionShipGoal: MissionShipGoal?
    /// The goal stays set (rescue cleanup needs it); this stops double counting.
    public fileprivate(set) var missionBoardingGoalReported = false
    /// `AuxShipDude` (+0x8a). Survivors return to the aux budget (0x0041ad50).
    public var missionAuxiliary = false

    /// `spöb` id of a defense-fleet ship (`DefenseDude`).
    public var spobDefenderOf: Int?
    /// nil = not rolled, empty = taken.
    public var plunderOutfits: [Int]?
    public var recallToCarrier = false

    public var canJump: Bool { fuel >= ShipFuel.perJump }
    @discardableResult
    public func consumeJumpFuel() -> Bool {
        guard fuel >= ShipFuel.perJump else { return false }
        fuel -= ShipFuel.perJump
        return true
    }
    @discardableResult
    public func loadCargo(_ id: Int, tons: Int) -> Int {
        let n = min(max(0, tons), cargoFree)
        if n > 0 { cargo[id, default: 0] += n }
        return n
    }
    @discardableResult
    public func unloadCargo(_ id: Int, tons: Int) -> Int {
        let have = cargo[id] ?? 0
        let n = min(max(0, tons), have)
        if n > 0 { let left = have - n; cargo[id] = left > 0 ? left : nil }
        return n
    }

    public var brain: AIBrain?

    /// Co-op client mirror of an authority's NPC: pose from snapshots, never thinks. A brain may be kept for host promotion.
    public var networkMirror = false

    /// Another co-op player: no brain, driven by `World.remoteIntents[entityID]`.
    public var remotePlayer: RemotePlayerInfo?
    public var currentTargetID: Int?
    /// One loop per mount instead of a one-shot every reload.
    var activeBeamLoopMounts: Set<Int> = []
    /// Jump or gate departure done: remove the ship where it is.
    public var departsInPlace = false
    public var wantsToDepart = false
    public var wantsToLand = false
    public var landingSpob: Int?

    // px/s above the cap, decaying after a hyperspace arrival.
    public var entryOverspeed: Double = 0
    public var entryOverspeedDecayPerSec: Double = 0

    /// 0x004687b0: derived from armor on each read. `heldDisabled` covers govt Flags 0x0800 and un-boarded rescue ships. Defense ships are never disabled by armor.
    public var disabled: Bool {
        get {
            if heldDisabled { return true }
            if !isPlayer, spobDefenderOf != nil { return false }
            return armor < maxArmor * disableArmorFraction
        }
        set { heldDisabled = newValue }
    }
    public var heldDisabled = false
    /// shïp PodCount (0x00433050, ship+0xc908).
    var debrisPodsLeft: Int?
    /// `DAT_0073549c`: 300 ticks after disable, holds off the repair system (OS-07).
    public var recentlyHitTicks: Double = -1

    public var killedByPlayer = false
    /// Player or direct escort, excluding defense ships and derelicts.
    public var killCredited = false
    /// Tons; >= 100 blasts on death (WP-13). 0 = synthetic.
    public var massTons: Double = 0
    /// `shïp.Flags` 0x0400: only planet-type weapons hit it; impact never pushes it.
    public var isPlanetTypeShip = false
    /// WP-26: 80 fighter, 90 medium, 100 warship/freighter. 100 if synthetic.
    public var turretRating = 100
    /// `shïp.InherentGovt`, for `InhJam1-4`.
    public var inherentJamGovt = -1
    /// -1 = none. Drives the 1-in-50 hostility roll and battery grudge (AI-05).
    public var inherentCombatGovt = -1
    /// shïp 895; no shot can hit it.
    public static let escapePodShipID = 895

    public var deathTimer: Double? = nil
    /// B-6
    var dyingBaysCleared = false

    /// 0x00428340: `DeathDelay` (× 3 for player) raw calls down to 2. 1.8 s for synthetic ships.
    var deathSequenceDuration: Double {
        guard deathDelayTicks > 0 else { return 1.8 }
        let start = deathDelayTicks * (isPlayer ? 3 : 1)
        return max(0, start - 2) * OriginalClock.rawCallSeconds
    }

    public var invulnerable = false

    /// 1.5 for the player and direct escorts off Strict Play (0x004642e0).
    public internal(set) var topSpeedFactor: Double = 1
    /// A matched NPC has a third of top speed and turn, thrust × 0.333 not 2.0 (0x004640a0, 0x004642e0, 0x00463e70).
    public var velocityMatchTargetID: Int?
    /// +0xc8dc: refreshed on each tractor hit (0x0042f270).
    var beamLockTicksLeft: Double = 0
    /// Stops the afterburner widening speed caps (0x0043adb0).
    var inGravityPull = false
    /// px/s.
    var speedCapX: Double = 0
    var speedCapY: Double = 0

    private var velocityMatched: Bool {
        guard let id = velocityMatchTargetID else { return false }
        return id != entityID && !isPlayerControlled
    }
    public var effectiveMaxSpeed: Double {
        stats.maxSpeed * (velocityMatched ? 0.333 : 1) * topSpeedFactor
    }
    /// `stats.acceleration` includes ×2.0; a matched ship swaps it for ×0.333.
    public var effectiveAcceleration: Double {
        velocityMatched ? stats.acceleration * (0.333 / 2.0) : stats.acceleration
    }
    /// rad/s.
    var effectiveTurnRate: Double { stats.turnRate * (velocityMatched ? 0.333 : 1) }
    var playerTurnStep: Int { stats.playerTurnDegPerTick }

    /// `shïp` Flags2 0x0040 or ModType 38.
    public var inertialess = false
    /// In control mode 0x0C with a leader, `Outfit_ShipIsInertialess` (0x0046df70) says no (D-2).
    var velocityMatchLed = false
    var isInertialessNow: Bool { inertialess && !velocityMatchLed }
    var throttleSpeed: Double = 0

    private var lastFinitePosition = Vec2()
    private var loggedFuelEmpty = false
    private var loggedCanJump: Bool?
    private var loggedNoBrain = false

    public var isPlayer: Bool { entityID == 0 }
    public var isPlayerControlled: Bool { isPlayer || remotePlayer != nil }
    public var isAlive: Bool { armor > 0 }
    public var healthFraction: Double {
        let maxTotal = maxShield + maxArmor
        return maxTotal > 0 ? (max(0, shield) + max(0, armor)) / maxTotal : 0
    }
    /// Can go below zero (-10% broken-shield floor); reads 0.
    public var armorFraction: Double { maxArmor > 0 ? max(0, armor) / maxArmor : 0 }
    public var shieldFraction: Double { maxShield > 0 ? max(0, shield) / maxShield : 0 }

    public init(name: String, stats: ShipStats, position: Vec2 = Vec2(), angle: Double = 0) {
        self.name = name
        self.stats = stats
        self.position = position
        self.velocity = Vec2()
        self.angle = angle
        self.lastFinitePosition = position
        self.renderPrevPosition = position
        self.renderPrevAngle = angle
    }

    /// AI-41: carried fighters get × 1.333 shield, armor and shield regen (float-rounded). This is the "fighters take 75% damage" effect.
    func applyCarriedFighterScale(keepingLevels: Bool = false) {
        guard preFighterScale == nil else { return }
        preFighterScale = (maxShield, maxArmor, shieldRechargePerSec)
        maxShield = Double(Float(maxShield * 1.333))
        maxArmor = Double(Float(maxArmor * 1.333))
        shieldRechargePerSec *= 1.333
        if !keepingLevels { shield = maxShield; armor = maxArmor }
    }

    /// The original recomputes pools from live behavior (0x00463550 / 0x004637a0); current levels are clamped.
    func removeCarriedFighterScale() {
        guard let pre = preFighterScale else { return }
        preFighterScale = nil
        maxShield = pre.maxShield; maxArmor = pre.maxArmor; shieldRechargePerSec = pre.shieldRegen
        shield = min(shield, maxShield); armor = min(armor, maxArmor)
    }

    var preFighterScale: (maxShield: Double, maxArmor: Double, shieldRegen: Double)?

    /// `+0xc8de`, AI-38: lets repair or boarding bring it back.
    public enum FormerWingRole: Sendable { case fighter, escort }
    public var formerWingRole: FormerWingRole?

    public var refillsDefensesEveryTick = false

    /// WP-25, started at random.
    var exitQuadrants: [WeaponExitType: Int] = [:]

    /// WP-25: no death sequence.
    var diesInstantly = false
    /// OS-02: if already dying, the host's player death sequence plays its explosions.
    public var wreckOfPlayer = false

    func applyHullTraits(_ res: ShipRes) {
        massTons = Double(max(0, res.mass))
        isPlanetTypeShip = res.flags & 0x0400 != 0
        turretRating = [80, 90, 100, 100][max(0, min(3, res.escortClass))]
        inherentJamGovt = res.inherentAttributesGovt
        inherentCombatGovt = res.inherentCombatGovt
        hullFlags = Int(res.flags)
        hullFlags2 = Int(res.flags2)
        deathDelayTicks = Double(max(0, res.deathDelay))
    }

    public var hullFlags = 0
    public var hullFlags2 = 0
    /// `shïp.DeathDelay` ticks, × 3 for the player (WP-13).
    public var deathDelayTicks: Double = 0

    public var spriteFrame: Int {
        SpriteFrames.headingFrame(angle: angle, frames: stats.rotationFrames)
    }


    /// 0x004192d0: energy hits shields; once <= 0, mass hits armor and shields floor at -10%. `wëap` Flags 0x0020 hits armor only. Non-lethal (Flags2 0x1000) leaves 1. Returns true if destroyed.
    @discardableResult
    public func applyDamage(shield dmgShield: Double, armor dmgArmor: Double,
                            piercing: Bool = false, nonLethal: Bool = false) -> Bool {
        if invulnerable { return false }
        func hitArmor() {
            guard dmgArmor > 0 else { return }
            if nonLethal, armor > 0, armor - dmgArmor <= 0 {
                armor = 1
            } else {
                armor -= dmgArmor
            }
        }
        if piercing {
            hitArmor()
        } else {
            if dmgShield > 0 { shield -= dmgShield }
            if shield <= 0 {
                hitArmor()
                shield = max(shield, -maxShield * 0.1)
            }
        }
        return armor <= 0
    }

    func regen(_ dt: Double) {
        // Dead wrecks must not regenerate back to life.
        guard armor > 0 else { return }
        if shield < maxShield { shield = min(maxShield, shield + shieldRechargePerSec * dt) }
        // Player armor regen waits out the post-disable window (0x0044c8d0); NPCs don't.
        if armor < maxArmor && armorRechargePerSec > 0 && (!isPlayer || recentlyHitTicks < 0) {
            armor = min(maxArmor, armor + armorRechargePerSec * dt)
        }
        if !isPlayer { regenFuel(dt) }
        logFuelTransitions()
    }

    /// FL-07: negative drains; runs even while disabled.
    func regenFuel(_ dt: Double) {
        guard fuelRegenPerSec != 0, armor > 0 else { return }
        if fuelRegenPerSec > 0, fuel < maxFuel {
            fuel = min(maxFuel, fuel + fuelRegenPerSec * dt)
        } else if fuelRegenPerSec < 0, fuel > 0 {
            fuel = max(0, fuel + fuelRegenPerSec * dt)
        }
    }

    /// Runs even for hulks. Also pulls speed toward `(1 - I) × top` at 0.025 px/tick per axis (0x00433050, 0x0045073f).
    func deionize(_ dt: Double) {
        guard ionCharge > 0 else { return }
        ionCharge = max(0, ionCharge - deionizePerSec * dt)
        if ionCharge == 0 { ionizeColor = nil; return }   // glow fades with the charge
        let cap = (1 - ionIntensity) * effectiveMaxSpeed
        let step = OriginalClock.perSecond(0.025) * dt * OriginalClock.ticksPerSecond
        var v = velocity
        if v.x > cap { v.x -= step }
        if v.x < -cap { v.x += step }
        if v.y > cap { v.y -= step }
        if v.y < -cap { v.y += step }
        velocity = v
    }

    private func logFuelTransitions() {
        let shipName = name, shipID = entityID
        if fuel <= 0 {
            if !loggedFuelEmpty {
                loggedFuelEmpty = true
                Log.physics.debug("Ship \(shipName) [\(shipID)] fuel depleted (0)")
            }
        } else {
            loggedFuelEmpty = false
        }
        let nowCanJump = canJump
        if loggedCanJump != nowCanJump {
            loggedCanJump = nowCanJump
            let curFuel = fuel
            Log.physics.debug("Ship \(shipName) [\(shipID)] canJump -> \(nowCanJump) (fuel=\(curFuel))")
        }
    }

    /// Logs and restores the last good position if motion goes non-finite.
    private func guardFiniteMotion() {
        if position.x.isFinite, position.y.isFinite,
           velocity.x.isFinite, velocity.y.isFinite {
            lastFinitePosition = position
            return
        }
        let shipName = name, shipID = entityID
        let badPos = position, badVel = velocity
        Log.physics.error("Ship \(shipName) [\(shipID)] non-finite motion detected — position=(\(badPos.x), \(badPos.y)) velocity=(\(badVel.x), \(badVel.y)); resetting to last known-good position and zeroing velocity")
        position = lastFinitePosition
        velocity = Vec2()
    }

    func logNoBrainOnce() {
        guard !loggedNoBrain else { return }
        loggedNoBrain = true
        let shipName = name, shipID = entityID
        Log.ai.debug("NPC \(shipName) [\(shipID)] has no AIBrain attached — will drift with zero control input")
    }

    /// Own flag wins; AI ships may also per `FlightTuning.aiInertialess`. A player without the flag stays Newtonian.
    func fliesInertialess(_ tuning: FlightTuning) -> Bool {
        if isInertialessNow { return true }
        guard let brain = brain else { return false }
        switch tuning.aiInertialess {
        case .off:        return false
        case .formations:
            // Attacking ships fly Newtonian; the driftless model is only for holding formation.
            if brain.state == .attacking { return false }
            return brain.leaderID != nil || brain.isFleetMember
        case .all:        return true
        }
    }

    /// Player flies the 0x0044aa70 tick, others 0x00433050.
    /// `rawCalls`: 21 ms calls in this step; afterburner push and cap decay run once per call.
    func step(_ dt: Double, intent: ControlIntent, tuning: FlightTuning, rawCalls: Int = 1) {
        // WP-11: I = min(0.7, charge / capacity) scales thrust, and turn while coasting, by (1 - I).
        let controllable = true
        let ion = ionIntensity
        let ionTurn = ion > 0 && !intent.thrust ? 1 - ion : 1

        let manual = isPlayerControlled
        let ticks = dt * OriginalClock.ticksPerSecond
        let accel = effectiveAcceleration * (1 - ion)
        let topSpeed = effectiveMaxSpeed

        let continuousTurn = effectiveTurnRate * dt * ionTurn
        // Whole degrees per tick (0x0044c8d7): Maneuver 25 turns like 20.
        let quantized = manual
        let playerStep = ionTurn < 1
            ? Double(Int((stats.turnRate * 180 / .pi / OriginalClock.ticksPerSecond * ionTurn + 1e-9).rounded(.down)))
            : Double(playerTurnStep)
        let turnStep = quantized ? playerStep * ticks * .pi / 180 : continuousTurn
        // Reverse (0x0044fff0): turn retrograde while an axis is >= 0.05 px/tick; overrides turn keys and face-target.
        var autoHeading = intent.desiredHeading
        var turnKeysLive = true
        if manual, controllable, intent.reverse, !isInertialessNow {
            let gate = OriginalClock.perSecond(0.05)
            if abs(velocity.x) >= gate || abs(velocity.y) >= gate {
                autoHeading = OriginalMath.bearingRadians(of: velocity) + .pi
                turnKeysLive = false
            }
        }
        turnDirection = 0
        turnAssisted = false
        if controllable, turnKeysLive, intent.turnLeft || intent.turnRight {
            if intent.turnLeft { angle -= turnStep; turnDirection -= 1 }
            if intent.turnRight { angle += turnStep; turnDirection += 1 }
        } else if controllable, let target = autoHeading {
            let delta = angleDelta(from: angle, to: target)
            turnAssisted = manual
            if abs(delta) > turnStep { turnDirection = delta > 0 ? 1 : -1 }
            if quantized {
                // Stops within one step, without snapping.
                if abs(delta) > turnStep { angle += delta > 0 ? turnStep : -turnStep }
            } else {
                angle += max(-turnStep, min(turnStep, delta))
            }
        }

        // NPCs never burn: rate is 0 for them (0x0046e060).
        afterburnerActive = false
        if controllable, manual, intent.afterburner, let ab = afterburner, fuel > 0,
           ab.fuelPerSecond / OriginalClock.ticksPerSecond <= fuel {
            afterburnerActive = true
            fuel = max(0, fuel - ab.fuelPerSecond * dt)
            logFuelTransitions()
        }
        let playerBurn = afterburnerActive && manual
        let widen = playerBurn && !inGravityPull

        let overspeeding = entryOverspeed > 0
        if overspeeding {
            entryOverspeed = max(0, entryOverspeed - entryOverspeedDecayPerSec * dt)
        }
        let cruise = topSpeed + entryOverspeed

        // Caps widen to 1.8 × top speed (0x00575610), then decay by thrust × 0.4 per raw call (0x00575680).
        if manual {
            if widen {
                speedCapX = cruise * 1.8
                speedCapY = cruise * 1.8
            } else {
                let decay = OriginalClock.perSecond(OriginalClock.perTickSquared(accel) * 0.4) * Double(rawCalls)
                if speedCapX > cruise { speedCapX -= decay }
                if speedCapY > cruise { speedCapY -= decay }
            }
            speedCapX = max(speedCapX, cruise)
            speedCapY = max(speedCapY, cruise)
        }

        let dirDeg = wholeDegreeHeading
        if isInertialessNow {
            // MARK: Inertialess hull (shïp Flags2 0x0040 / ModType 38)
            // Velocity steers toward heading × speed by at most 4 × thrust per tick per axis (0x0043b020).
            if controllable {
                if intent.thrust { throttleSpeed = min(throttleSpeed + accel * dt, cruise) }
                if intent.reverse { throttleSpeed = max(0, throttleSpeed - accel * dt) }
            }
            if playerBurn {
                let push = OriginalClock.perSecond(OriginalClock.perTickSquared(accel) * 2.75)
                throttleSpeed = min(throttleSpeed + push * Double(rawCalls), topSpeed * 1.8)
            }
            throttleSpeed = min(throttleSpeed, manual ? speedCapX : cruise)
            let target = Vec2.heading(dirDeg) * throttleSpeed
            let maxDv = 4 * accel * dt
            velocity = Vec2(velocity.x + max(-maxDv, min(maxDv, target.x - velocity.x)),
                            velocity.y + max(-maxDv, min(maxDv, target.y - velocity.y)))
        } else if fliesInertialess(tuning) {
            if controllable {
                if intent.thrust { throttleSpeed += accel * dt }
                else { throttleSpeed -= accel * dt }
            }
            throttleSpeed = min(max(throttleSpeed, 0), cruise)
            let heading = Vec2.heading(angle)
            let speed = velocity.length
            let velDir = speed > 1e-6 ? velocity * (1 / speed) : heading
            let toNose = angleDelta(from: velDir.angle, to: angle)
            let steered = Vec2.heading(velDir.angle + max(-continuousTurn, min(continuousTurn, toNose)))
            let dSpeed = throttleSpeed - speed
            let maxDv = accel * dt * 2
            let newSpeed = abs(dSpeed) <= maxDv ? throttleSpeed : speed + (dSpeed > 0 ? maxDv : -maxDv)
            velocity = steered * max(0, newSpeed)
        } else {
            // Per-axis clamp (0x0043b4e0), so turning under thrust can slightly exceed top speed.
            if controllable, intent.thrust {
                addPolarVelocityWithClamp(heading: dirDeg, step: accel * dt,
                                          max: widen ? cruise * 1.8 : cruise)
            }
            if tuning.dragPerSecond > 0 {
                velocity = velocity * max(0, 1 - tuning.dragPerSecond * dt)
            }
            if manual {
                // 0x0044d05b, then per raw call: thrust × 2.75 per axis within 1.8 × share, else × 0.99.
                velocity = Vec2(max(-speedCapX, min(speedCapX, velocity.x)),
                                max(-speedCapY, min(speedCapY, velocity.y)))
                if playerBurn {
                    let dir = Vec2.heading(dirDeg)
                    let push = dir * OriginalClock.perSecond(OriginalClock.perTickSquared(accel) * 2.75)
                    let bound = dir * (topSpeed * 1.8)
                    func tail(_ thrust: Double, _ bound: Double, _ v: Double) -> Double {
                        (thrust > 0 && v < bound) || (thrust <= 0 && bound < v) ? v + thrust : v * 0.99
                    }
                    for _ in 0..<rawCalls {
                        velocity = Vec2(tail(push.x, bound.x, velocity.x), tail(push.y, bound.y, velocity.y))
                    }
                }
            }
            if overspeeding {
                let speed = velocity.length
                if speed > cruise, speed > 0 { velocity = velocity.normalized * cruise }
            }
        }
        position += velocity * dt
        inferNetworkTurn(dt)
        if manual {
            engineGlow.tickPlayer(calls: rawCalls, thrust: intent.thrust, inertialessTarget: inertialessGlowTarget,
                                  disabled: disabled, afterburner: playerBurn, turn: bankInput)
        }
        guardFiniteMotion()
    }

    /// 0x0043b4e0: each axis gains only while below its share of `max`; never pulls back.
    func addPolarVelocityWithClamp(heading: Double, step: Double, max: Double) {
        let dir = Vec2.heading(heading)
        func axis(_ cap: Double, _ delta: Double, _ cur: Double) -> Double {
            if delta <= 0 || cap <= 0 {
                if delta < 0 && cap < 0 { return cap < cur ? cur + delta : cur }
                return cur + delta
            }
            return cur < cap ? cur + delta : cur
        }
        velocity = Vec2(axis(dir.x * max, dir.x * step, velocity.x),
                        axis(dir.y * max, dir.y * step, velocity.y))
    }

    var wholeDegreeHeading: Double {
        var deg = angle * 180 / .pi
        deg = deg.truncatingRemainder(dividingBy: 360)
        if deg < 0 { deg += 360 }
        return (deg + 1e-9).rounded(.down) * .pi / 180   // 30° stored as 29.999… is still 30
    }
}

public final class World {
    public static let playerEntityID = 0

    public var player: Ship
    public var intent = ControlIntent()

    /// Keyed by `entityID`, set before `step`. No entry = empty intent. Cleared by `removeShip`.
    public var remoteIntents: [Int: ControlIntent] = [:]

    public var spawningPaused = false

    /// `SessionRules.allowPvP`: player-vs-player direct hits only.
    public var pvpAllowed = false
    /// `SessionRules.friendlyFire`: splash only, on top of `pvpAllowed`.
    public var friendlyFireAllowed = false
    public var enhancements = GameplayEnhancements()
    /// Off (default): player and direct escorts fly 1.5 × top speed (FL-03).
    public var strictPlay = false
    /// FL-04: host swaps systems on `.fired`, clears on `.collapsed`.
    public var playerJump: PlayerHyperjump?
    /// `GameSpeedRules.effectiveMultiplier`; wall-clock jump timers advance `1 / timeScale` per tick.
    public var timeScale: Double = 1
    /// `DAT_00596d34`
    public var x2Mode = false
    public private(set) var rawCallsThisStep = 0
    private var cadence = RawCallCadence()
    /// `DAT_00597992`
    private(set) var rawCallCounter = 0
    /// 0x005914ac
    public internal(set) var debrisPuffs = [DebrisPuff](repeating: DebrisPuff(), count: 32)
    /// `Shot_UpdateBeamHitQueue`
    private var beamRecords: [BeamRecord] = []
    /// `SessionRules.pvpDamageReal`: false registers the hit with zero damage.
    public var pvpDamageReal = true
    /// `SessionRules.deathReal`: false floors player armor at 1.
    public var playerDeathReal = true
    /// False for a visitor whose shared fight doesn't persist: damage, record and rating are discarded on leaving.
    public var persistSharedEncounter = true

    public var tuning: FlightTuning
    public var combatTuning: CombatTuning
    private var playerDeathReported = false
    /// OS-02
    private(set) var playerDeathElapsed: Double = 0
    private(set) var playerDeathSequenceOver = false
    var playerDeathEjected = false
    var playerDeathReportedForEject: Bool { playerDeathReported }
    /// OS-02
    var ejectRequested = false
    /// UI-15: 30 Hz ticks, -1 = disarmed (`DAT_00735498`).
    public internal(set) var selfDestructCountdown: Double = -1
    public internal(set) var escapePodTicksLeft: Double?
    public internal(set) var escapePodLanded = false

    public private(set) var npcs: [Ship] = []
    public private(set) var projectiles: [Projectile] = []
    public internal(set) var activeBeams: [ActiveBeam] = []
    public private(set) var events: [WorldEvent] = []

    func emit(_ event: WorldEvent) { events.append(event) }

    public func emitExplosion(at position: Vec2, radius: Double, soundID: Int? = nil, boomID: Int? = nil) {
        events.append(.explosion(at: position, radius: radius, soundID: soundID, boomID: boomID))
    }

    /// nil = nobody is hostile.
    public var diplomacy: Diplomacy?
    public var systemContext = SystemContext() { didSet { pendingChatter = nil } }
    public var galaxy: Galaxy?
    /// Off, one sprite set and no folding (0x004b4ee0). Set before adding ships.
    public var shipAnimations = true {
        didSet {
            guard shipAnimations != oldValue else { return }
            foldConfigs.removeAll()
            for s in allShips { s.fold.configResolved = false }
        }
    }
    var foldConfigs: [Int: HullFoldConfig] = [:]
    public var spawner: Spawner?
    public let originalAI = OriginalAI()
    public var stellarFrames: [Int: Int] = [:]
    var playerCloakWasEngaged = false
    var pendingChatter: (category: Int, govt: Int, voice: Int)?
    /// `DAT_00591a8c`
    public var combatChatterPlaying = false

    /// Set only while the debug suite is attached; phase names like "sim.ai".
    public var profiler: ((_ phase: String, _ seconds: Double) -> Void)?
    private var profMeasuredNs: UInt64 = 0

    @inline(__always)
    private func prof(_ name: String, _ body: () -> Void) {
        guard let profiler else { body(); return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        body()
        let dtn = DispatchTime.now().uptimeNanoseconds &- t0
        profMeasuredNs &+= dtn
        profiler(name, Double(dtn) / 1_000_000_000)
    }


    /// `PlayerState.combatRating`, synced by the host; gates tribute demands.
    public var playerCombatRating: Int = 0
    /// `PlayerState.dominatedStellars` plus this world's conquests.
    public var dominatedStellars: Set<Int> = []
    var stellarDefenses: [Int: StellarDefense] = [:]
    public internal(set) var pendingMissionArrivals: [PendingMissionArrival] = []
    /// AI-14: radians (`Vec2(sin, cos)`) toward the previous system; nil = Rand(360).
    public var previousSystemBearing: Double?
    /// AI-15: `spöb` id → ships left; absent = full `DefCount`.
    public var stellarGarrisons: [Int: Int] = [:]
    var touchedGarrisons: Set<Int> = []
    var stellarWeaponMounts: [Int: WeaponMount] = [:]
    /// `spöb.Strength` > 0 only (none in the base game). Host persists it across visits (OS-13).
    public var stellarArmor: [Int: Double] = [:]
    /// Host drains this for `OnDestroy` and `DeadTime`; also blocks re-targeting.
    public internal(set) var stellarsDestroyedThisSession: Set<Int> = []

    public private(set) var asteroids: [Asteroid] = []

    public var rng = NovaRandom(seed: 0xE70A_5EED as UInt32)
    /// `DAT_007d17ca`: `Rand(0x800)` per arrival or launch, -1 after a stellar comm opens. Picks STR# 7500+ quotes (AI-43).
    public var commQuoteRoll = 0
    private var nextEntityID = 1
    private var nextAsteroidID = 1

    /// Global scan cooldown so patrols can't chain-scan the player.
    public var playerScanCooldown: Double = 0
    /// One scan per system visit (World is rebuilt per system).
    public var playerScanned = false

    /// Govts the player's fleet has hit this visit: hostile and reinforcement-eligible regardless of legal record.
    public var provokedGovernments: Set<Int> = []

    public init(player: Ship, tuning: FlightTuning = .default,
                combatTuning: CombatTuning = .default) {
        self.player = player
        self.tuning = tuning
        self.combatTuning = combatTuning
        player.entityID = 0
        refreshRoster()
    }


    public private(set) var allShips: [Ship] = []
    private var shipByID: [Int: Ship] = [:]

    /// Call after adding or removing ships, before reading `allShips` or `ship(id:)`.
    private func refreshRoster() {
        allShips = [player] + npcs
        shipByID = Dictionary(uniqueKeysWithValues: allShips.map { ($0.entityID, $0) })
    }

    public func ship(id: Int) -> Ship? { shipByID[id] }

    /// Call before each fixed step. Render interpolation only.
    public func snapshotRenderState() {
        player.renderPrevPosition = player.position
        player.renderPrevAngle = player.angle
        for npc in npcs {
            npc.renderPrevPosition = npc.position
            npc.renderPrevAngle = npc.angle
        }
        for shot in projectiles {
            shot.renderPrevPosition = shot.position
        }
        for rock in asteroids { rock.renderPrevPosition = rock.position }
        for box in freeflightObjects { box.renderPrevPosition = box.position }
    }

    public enum ArrivalMode { case populate, hyperspace, launch, gate(spobID: Int) }

    @discardableResult
    public func addNPC(_ ship: Ship, arrival: ArrivalMode = .populate) -> Int {
        ship.entityID = nextEntityID
        nextEntityID += 1
        ship.slot = lowestFreeShipSlot()
        resolveFoldConfig(ship)
        ship.engineGlow.level = isDerelictGovernment(ship.government) ? 0 : EngineGlow.full
        npcs.append(ship)
        switch arrival {
        case .populate:
            events.append(.shipArrived(entityID: ship.entityID, at: ship.position, fromHyperspace: false))
        case .hyperspace:
            // AI-12 (0x00410e20): jump-in starts at 50 px/tick, braking 1.165 px/tick per raw call (about 27 ticks).
            // A co-op peer's ship keeps the port's capped inrush.
            let inbound = Vec2(sin(ship.angle), cos(ship.angle))
            let entrySpeed = ship.brain == nil ? min(ship.stats.maxSpeed * 2.4, 3200)
                : OriginalClock.perSecond(OriginalSpawnRules.jumpInSpeedPerTick)
            ship.velocity = inbound * entrySpeed
            // Seed inertialess throttle so arrivals don't snap to cruise.
            ship.throttleSpeed = entrySpeed
            ship.entryOverspeed = max(0, entrySpeed - ship.stats.maxSpeed)
            ship.entryOverspeedDecayPerSec = ship.brain == nil ? ship.entryOverspeed / 1.3
                : OriginalSpawnRules.arrivalBrakePerSecondSquared
            events.append(.shipArrived(entityID: ship.entityID, at: ship.position, fromHyperspace: true))
        case .launch:
            events.append(.shipLaunched(entityID: ship.entityID, at: ship.position))
        case let .gate(spobID):
            // AI-12 (0x004159e0): leave the gate at 30 px/tick (15 if attached to the player), same braking. AI holds it inside 60 ticks first.
            let outward = Vec2(sin(ship.angle), cos(ship.angle))
            let attached = ship.brain?.leaderID == World.playerEntityID
            let exitSpeed = OriginalClock.perSecond(attached ? OriginalSpawnRules.gateExitSpeedPerTick / 2
                                                                  : OriginalSpawnRules.gateExitSpeedPerTick)
            ship.velocity = outward * exitSpeed
            ship.throttleSpeed = exitSpeed
            ship.entryOverspeed = max(0, exitSpeed - ship.stats.maxSpeed)
            ship.entryOverspeedDecayPerSec = OriginalSpawnRules.arrivalBrakePerSecondSquared
            events.append(.shipEmergedFromGate(entityID: ship.entityID, gateSpobID: spobID, at: ship.position))
        }
        ship.renderPrevPosition = ship.position
        ship.renderPrevAngle = ship.angle
        applyDerelictGovtIfNeeded(ship)
        refreshRoster()
        return ship.entityID
    }

    /// AI-12 (0x00457580): player's heading, holds `Rand(20) + 15` ticks not 60, slides out at 15 px/tick.
    @discardableResult
    public func addEscortEmergingWithPlayer(_ ship: Ship, gateID: Int) -> Int {
        if let gate = systemContext.bodies.first(where: { $0.id == gateID }) {
            ship.position = Vec2(gate.position.x.rounded(.towardZero), gate.position.y.rounded(.towardZero))
        }
        ship.angle = player.angle
        let id = addNPC(ship, arrival: .gate(spobID: gateID))
        escortGateEmergences[id] = (gateID, Double(rng.range(20) + 15))
        return id
    }

    /// Host adds these between steps, so the AI starts emergence next step.
    var escortGateEmergences: [Int: (gateID: Int, hold: Double)] = [:]

    /// `frames` are 30 Hz ticks; `beep` is snd 150-154.
    public func postOverlayMessage(_ text: String, frames: Int, beep: Int? = nil) {
        overlayTicks = frames
        events.append(.overlayMessage(text: text, frames: frames))
        if let beep { events.append(.interfaceBeep(soundID: beep)) }
    }

    /// `DAT_00597a12`: raw calls left, -1 = none. Distress calls wait for it (AI-32).
    public internal(set) var overlayTicks = -1
    /// AI-32: OR of `mïsn.ScanMask` for carried mission cargo.
    public var missionCargoScanMask: UInt16 = 0
    public var pilotName = ""
    /// The scan warning uses the ship name; empty falls back to `pilotName`.
    public var playerShipName = ""

    /// `gövt.Flags` 0x0800: starts disabled (derelicts). Applied after arrival mode to cancel inrush velocity.
    private func applyDerelictGovtIfNeeded(_ ship: Ship) {
        guard !ship.disabled, ship.government >= 128,
              galaxy?.game.govt(ship.government)?.startsDisabled == true else { return }
        ship.disabled = true
        ship.shield = 0
        ship.velocity = Vec2()
        ship.throttleSpeed = 0
        ship.entryOverspeed = 0
        ship.wantsToDepart = false
        ship.currentTargetID = nil
        ship.brain?.targetID = nil
        Log.world.debug("\(LogTag.ship(id: ship.entityID, name: ship.name)) spawned as a derelict (gövt \(ship.government) Flags 0x0800)")
    }

    /// Co-op: brainless ship driven by `remoteIntents[id]`. Keep the id to `removeShip` later.
    @discardableResult
    public func spawnRemotePlayer(_ ship: Ship, info: RemotePlayerInfo,
                                  arrival: ArrivalMode = .hyperspace) -> Int {
        ship.brain = nil
        ship.remotePlayer = info
        return addNPC(ship, arrival: arrival)
    }

    public var remotePlayerShips: [Ship] { npcs.filter { $0.remotePlayer != nil } }

    /// Co-op mirror driven by snapshots. Brain is cleared; the sync layer may reattach it for promotion.
    @discardableResult
    public func spawnNetworkMirror(_ ship: Ship, arrival: ArrivalMode = .populate) -> Int {
        ship.brain = nil
        ship.networkMirror = true
        return addNPC(ship, arrival: arrival)
    }

    /// Drops ambient NPCs when a client mirrors an authority. Keeps co-op mirrors, the local fleet and mission ships. No events.
    public func removeAINPCs() {
        func keep(_ s: Ship) -> Bool {
            s.remotePlayer != nil || s.networkMirror || s.missionID != nil || isPlayerFleetMember(s.entityID)
        }
        let survivors = npcs.filter(keep)
        guard survivors.count != npcs.count else { return }
        for gone in npcs where !keep(gone) {
            clearTarget(gone.entityID)
            stopAllBeamLoops(for: gone)
            remoteIntents[gone.entityID] = nil
        }
        npcs = survivors
        refreshRoster()
    }


    /// Kill or disable earned by a remote player's ship, to forward to that peer.
    public struct RemoteKillCredit: Equatable, Sendable {
        public var peerID: String
        public var shipTypeID: Int
        public var government: Int
        public var missionID: Int?
        public var strength: Int
        public var disabled: Bool
    }
    public private(set) var remoteKillCredits: [RemoteKillCredit] = []

    public func drainRemoteKillCredits() -> [RemoteKillCredit] {
        defer { remoteKillCredits.removeAll(keepingCapacity: true) }
        return remoteKillCredits
    }

    /// Records an authority's kill credit like a local kill. Call after `step`.
    public func applyNetworkKillCredit(government: Int, shipStrength: Int, missionID: Int?, disabled: Bool) {
        if disabled {
            diplomacy?.recordDisable(of: government, missionShip: missionID != nil)
            return
        }
        diplomacy?.recordKill(of: government, shipStrength: shipStrength, missionShip: missionID != nil)
        if let mid = missionID {
            events.append(.missionShipGoalReached(missionID: mid, entityID: -1, goal: .destroy, byPlayer: true))
        }
    }

    /// Co-op visual-only shot; `ownerID` lets a client skip its own.
    public func spawnVisualProjectile(position: Vec2, velocity: Vec2, facing: Double, life: Double,
                                      ownerID: Int, weaponID: Int, graphicSpinID: Int?,
                                      spinShots: Bool, translucentShots: Bool) {
        let p = Projectile(position: position, velocity: velocity, life: life,
                           shieldDamage: 0, armorDamage: 0, blastRadius: 0,
                           ownerID: ownerID, ownerGovt: independentGovt, homing: false,
                           turnRate: 0, speed: velocity.length, targetID: nil,
                           facing: facing, graphicSpinID: graphicSpinID, spinShots: spinShots,
                           weaponID: weaponID, translucentShots: translucentShots)
        p.visualOnly = true
        projectiles.append(p)
    }

    public func clearVisualProjectiles() {
        projectiles.removeAll { $0.visualOnly }
    }

    /// Co-op visual-only beam, never refreshed or expired by life count.
    public func spawnVisualBeam(shooterID: Int, weaponID: Int, from: Vec2, to: Vec2, hit: Bool,
                                width: Double, color: (r: Double, g: Double, b: Double)?,
                                coronaColor: (r: Double, g: Double, b: Double)? = nil,
                                coronaFalloff: Double = 0) {
        let beam = ActiveBeam(shooterID: shooterID, mountIndex: 0, weaponID: weaponID,
                              from: from, to: to, hit: hit, continuous: false,
                              life: .infinity, width: width, color: color,
                              coronaColor: coronaColor, coronaFalloff: coronaFalloff)
        beam.visualOnly = true
        activeBeams.append(beam)
    }

    public func clearVisualBeams() {
        activeBeams.removeAll { $0.visualOnly }
    }

    /// Call after `step`, which clears `events`.
    public func emitVisualExplosion(at position: Vec2, radius: Double, boomID: Int?) {
        events.append(.explosion(at: position, radius: radius, soundID: nil, boomID: boomID))
    }

    func testInjectProjectile(_ projectile: Projectile) {
        projectiles.append(projectile)
    }

    func testFire(_ ship: Ship, primary: Bool) {
        var intent = ControlIntent()
        intent.firePrimary = primary
        fireWeapons(from: ship, intent: intent)
    }

    func testRock(at position: Vec2, hp: Double) -> Asteroid? {
        var d = [UInt8](repeating: 0, count: 24)
        d[1] = UInt8(max(1, min(255, Int(hp))))
        d[23] = 50
        let roid = RoidRes(Resource(type: NovaType.roid, id: 128, data: Data(d)))
        let rock = Asteroid(id: asteroids.count, roidTypeID: 128, position: position, angle: 0,
                            roid: roid, radius: 10, hpScale: 1)
        rock.hp = hp
        asteroids.append(rock)
        return rock
    }

    /// EC-15; 0x00401800 drops a player scan, after its roll, once jump progress > 0 and not disabled (Q-EC-11).
    public func reportScan(scannerID: Int, targetID: Int, at: Vec2) {
        if targetID == Self.playerEntityID, let jump = playerJump, !player.disabled, jump.progress > 0 { return }
        if targetID == 0 { playerScanCooldown = 60; playerScanned = true }
        events.append(.shipScanned(scannerID: scannerID, targetID: targetID, at: at))
    }

    public func drainEvents() -> [WorldEvent] {
        let e = events
        events.removeAll(keepingCapacity: true)
        return e
    }

    public func removeAllNPCs() {
        for npc in npcs {
            stopAllBeamLoops(for: npc)
            clearTarget(npc.entityID)
        }
        npcs.removeAll()
        refreshRoster()
    }

    // MARK: Mission ships (mïsn special/aux ships)

    /// Caller ensures the mission's system is this one. `.rescue` starts disabled; `.protectPlayer` makes escorts.
    @discardableResult
    /// Resolved `mïsn.ShipName` / `ShipSubtitle` for the target display.
    public func spawnMissionShips(missionID: Int, dudeID: Int, count: Int,
                                  goal: MissionShipGoal = .none,
                                  behavior: MissionShipBehavior = .standard,
                                  government: Int? = nil,
                                  arrival: ArrivalMode = .hyperspace,
                                  navStellarIndex: Int? = nil,
                                  jumpBearing: Double? = nil,
                                  startsCloaked: Bool = false,
                                  preferredShipID: Int? = nil,
                                  auxiliary: Bool = false,
                                  name: String = "", subtitle: String = "") -> [Int] {
        guard count > 0, let galaxy = galaxy, let dude = galaxy.game.dude(dudeID) else { return [] }
        var placed: [Int] = []
        // AI-14: one bearing for the whole batch.
        var batchBearing: Double?
        switch arrival {
        case .hyperspace, .gate: batchBearing = jumpBearing ?? Double(rng.range(360)) * .pi / 180
        case .populate, .launch: break
        }
        for i in 0..<count {
            // A locked (mïsn Flags 0x0800) or përs hull wins if the dude flies it. Special ships fall back to any hull (0x0041cf40); aux ships don't spawn (0x0041c9f0).
            let preferred = preferredShipID.flatMap { id in dude.ships.contains { $0.shipID == id } ? id : nil }
            guard let shipID = preferred ?? missionHull(dude, allowUnavailable: !auxiliary) else { continue }
            let govt = government ?? (dude.govt >= 128 ? dude.govt : independentGovt)
            var (pos, ang) = missionSpawnPose(arrival: arrival, bearing: batchBearing)
            // AI-14 (0x0041af90): escort goal ships sit within ±256 px of origin; negative ShipStart puts them on that nav stellar.
            if goal == .escort, batchBearing == nil {
                pos = Vec2(Double(rng.range(512) - 256), Double(rng.range(512) - 256))
            }
            if let nav = navStellarIndex, systemContext.bodies.indices.contains(nav) {
                pos = systemContext.bodies[nav].position
            }
            guard let ship = galaxy.makeLoadedShip(shipID, government: govt, at: pos, angle: ang,
                                                   skillScale: galaxy.skillVarianceScale(classOf: shipID, rng: &rng),
                                                   includeDefaultItems: false, defaultItemCapabilities: true) else { continue }
            let ai = dude.aiTypeRaw >= 1 ? dude.aiType
                : AIType(raw: galaxy.game.ship(shipID)?.inherentAI ?? dude.aiTypeRaw)
            let brain = AIBrain(aiType: ai, govt: ship.government)
            brain.behaviorOverride = behavior
            if behavior == .protectPlayer {
                brain.leaderID = World.playerEntityID
                brain.escortOrder = .defensive
                brain.formationSlot = i
            }
            ship.brain = brain
            ship.missionID = missionID
            ship.missionShipGoal = goal
            ship.missionAuxiliary = auxiliary
            ship.dudeID = dudeID
            assignBootyCredits(ship, dude: dude)
            if !name.isEmpty { ship.displayName = name }
            if !subtitle.isEmpty { ship.displaySubtitle = subtitle }
            // Held disabled at real armor until boarded (`Ship_IsShipDisabled` ShipGoal 5).
            var mode = arrival
            if goal == .rescue {
                // AI-14: random heading, armor at 1/3 (1/10 with Flags 0x10) minus 1.
                ship.disabled = true
                ship.shield = 0
                ship.angle = Double(rng.range(360)) * .pi / 180
                let fraction = ship.disableArmorFraction == Ship.lowDisableFraction ? 0.1 : 0.33
                ship.armor = Double(Float(ship.maxArmor) * Float(fraction) - 1)
                mode = .populate   // it's adrift in-system, not warping in
            }
            placed.append(addNPC(ship, arrival: mode))
            // ShipStart 2 (0x0041af90)
            if startsCloaked { ship.cloakEngaged = true }
        }
        if !placed.isEmpty {
            events.append(.missionShipsSpawned(missionID: missionID, entityIDs: placed))
        }
        return placed
    }

    /// 0x0046b4b0: `Rand(total)` over hulls passing AppearOn.
    func missionHull(_ dude: DudeRes, allowUnavailable: Bool) -> Int? {
        func pick(_ entries: [(Int, Int)]) -> Int? {
            let total = entries.reduce(0) { $0 + $1.1 }
            guard total > 0 else { return nil }
            return OriginalSpawnRules.cumulativePick(entries, roll: rng.range(total))
        }
        let available = dude.ships.filter { entry in
            guard let res = galaxy?.game.ship(entry.shipID) else { return false }
            return res.appearOn.isEmpty || shipSpawnEligible(entry.shipID)
        }.map { ($0.shipID, $0.prob) }
        if let id = pick(available) { return id }
        return allowUnavailable ? pick(dude.ships.map { ($0.shipID, $0.prob) }) : nil
    }

    /// 0x0041ad50: counts and unmarks live aux ships returning to each active mission.
    public func collectSurvivingAuxiliaryShips() -> [Int: Int] {
        var counts: [Int: Int] = [:]
        for npc in npcs where npc.missionAuxiliary && npc.isAlive {
            if let mid = npc.missionID { counts[mid, default: 0] += 1 }
            npc.missionAuxiliary = false
        }
        return counts
    }

    /// AI-39 (0x00454910): replacement isn't a player escort until the next jump (original bug #119).
    @discardableResult
    public func replaceWithMissionShip(entityID: Int, missionID: Int, dudeID: Int,
                                       goal: MissionShipGoal, behavior: MissionShipBehavior,
                                       name: String = "", subtitle: String = "") -> Int? {
        guard let old = ship(id: entityID), !old.isPlayer else { return nil }
        let ids = spawnMissionShips(missionID: missionID, dudeID: dudeID, count: 1, goal: goal,
                                    behavior: behavior == .protectPlayer ? .standard : behavior,
                                    arrival: .populate, preferredShipID: old.shipTypeID,
                                    name: name, subtitle: subtitle)
        guard let id = ids.first, let ship = ship(id: id) else { return nil }
        ship.position = old.position
        ship.velocity = old.velocity
        ship.angle = old.angle
        removeShip(entityID: entityID)
        return id
    }

    /// AI-14: delay in raw calls. ShipStart-1 goal ships `Rand(100) + 100` (30 for escorts), aux `Rand(70) + 70`.
    public struct PendingMissionArrival: Sendable {
        public let missionID: Int
        public let dudeID: Int
        public let count: Int
        public let goal: MissionShipGoal
        public let behavior: MissionShipBehavior
        public let auxiliary: Bool
        public let name: String
        public let subtitle: String
        public var callsLeft: Int
        public var preferredShipID: Int? = nil
    }

    public func scheduleMissionArrival(missionID: Int, dudeID: Int, count: Int,
                                       goal: MissionShipGoal = .none,
                                       behavior: MissionShipBehavior = .standard,
                                       auxiliary: Bool, delayCalls: Int,
                                       preferredShipID: Int? = nil,
                                       name: String = "", subtitle: String = "") {
        guard count > 0 else { return }
        pendingMissionArrivals.append(PendingMissionArrival(
            missionID: missionID, dudeID: dudeID, count: count, goal: goal, behavior: behavior,
            auxiliary: auxiliary, name: name, subtitle: subtitle, callsLeft: max(0, delayCalls),
            preferredShipID: preferredShipID))
    }

    /// 0x0043f8c0 / 0x00448910
    public func missionRearmDelay(goal: MissionShipGoal, behavior: MissionShipBehavior) -> Int {
        behavior == .protectPlayer && goal == .escort ? 30 : rng.range(100) + 100
    }

    public func missionAuxDelay() -> Int { rng.range(0x46) + 0x46 }

    public func hasPendingMissionArrival(missionID: Int) -> Bool {
        pendingMissionArrivals.contains { $0.missionID == missionID }
    }

    func tickPendingMissionArrivals() {
        guard !pendingMissionArrivals.isEmpty else { return }
        var due: [PendingMissionArrival] = []
        for i in pendingMissionArrivals.indices {
            pendingMissionArrivals[i].callsLeft -= rawCallsThisStep
            if pendingMissionArrivals[i].callsLeft <= 0 { due.append(pendingMissionArrivals[i]) }
        }
        pendingMissionArrivals.removeAll { $0.callsLeft <= 0 }
        for batch in due {
            let placed = spawnMissionShips(missionID: batch.missionID, dudeID: batch.dudeID, count: batch.count,
                                           goal: batch.goal, behavior: batch.behavior, arrival: .hyperspace,
                                           jumpBearing: batch.auxiliary ? nil : previousSystemBearing,
                                           preferredShipID: batch.preferredShipID,
                                           auxiliary: batch.auxiliary,
                                           name: batch.name, subtitle: batch.subtitle)
            if batch.auxiliary, !placed.isEmpty {
                events.append(.missionAuxShipsArrived(missionID: batch.missionID, count: placed.count))
            }
        }
    }

    /// Not a kill: no wreck or legal record hit.
    @discardableResult
    public func despawnMissionShips(missionID: Int) -> [Int] {
        let leaving = npcs.filter { $0.missionID == missionID }
        guard !leaving.isEmpty else { return [] }
        var removedIDs: [Int] = []
        for npc in leaving {
            events.append(.shipDeparted(entityID: npc.entityID, at: npc.position, heading: npc.angle))
            clearTarget(npc.entityID)
            stopAllBeamLoops(for: npc)
            removedIDs.append(npc.entityID)
        }
        let removing = Set(removedIDs)
        npcs.removeAll { removing.contains($0.entityID) }
        refreshRoster()
        events.append(.missionShipsDespawned(missionID: missionID, entityIDs: removedIDs))
        return removedIDs
    }

    /// 0x00440aa0: grouped ships revert to class AI with no target. During the landing window the original removes them instead.
    @discardableResult
    public func releaseMissionShips(missionID: Int, aiType: (Int) -> AIType) -> [Int] {
        var released: [Int] = []
        for npc in npcs where npc.missionID == missionID {
            npc.missionID = nil
            npc.missionShipGoal = nil
            if let brain = npc.brain, brain.leaderID != nil {
                brain.leaderID = nil
                brain.aiType = aiType(npc.shipTypeID)
                npc.currentTargetID = nil
            }
            released.append(npc.entityID)
        }
        if !released.isEmpty { refreshRoster() }
        return released
    }

    public func removeShip(entityID: Int) {
        guard entityID != Self.playerEntityID, let ship = shipByID[entityID] else { return }
        events.append(.shipDeparted(entityID: entityID, at: ship.position, heading: ship.angle))
        clearTarget(entityID)
        stopAllBeamLoops(for: ship)
        remoteIntents[entityID] = nil   // no orphaned input for a departed remote player
        npcs.removeAll { $0.entityID == entityID }
        refreshRoster()
    }

    public func missionShips(missionID: Int? = nil) -> [Ship] {
        npcs.filter { $0.missionID != nil && (missionID == nil || $0.missionID == missionID) }
    }

    private func missionSpawnPose(arrival: ArrivalMode, bearing: Double? = nil) -> (Vec2, Double) {
        // AI-14: original radius, ±256 px scatter, random bearing (the original uses the previous system's). Others spawn in [-750, 750)².
        switch arrival {
        case .hyperspace, .gate:
            let bearing = bearing ?? Double(rng.range(360)) * .pi / 180
            let pos = Vec2(sin(bearing), cos(bearing)) * OriginalSpawnRules.jumpInRadius
                + Vec2(Double(rng.range(512) - 256), Double(rng.range(512) - 256))
            return (pos, OriginalMath.bearingRadians(from: pos, to: Vec2()))
        case .populate, .launch:
            let span = 2 * OriginalSpawnRules.initialScatter
            let pos = Vec2(Double(rng.range(span) - OriginalSpawnRules.initialScatter),
                           Double(rng.range(span) - OriginalSpawnRules.initialScatter))
            return (pos, Double(rng.range(360)) * .pi / 180)
        }
    }


    /// 0x004216b0: the 16-slot field follows the player's viewport, not the system.
    public func populateAsteroids(typeIDs: [Int], count: Int) {
        asteroidTypeIDs = typeIDs
        asteroidFieldSize = typeIDs.isEmpty ? 0 : min(max(0, count), 16)
        asteroidFieldScattered = false
    }

    private var asteroidTypeIDs: [Int] = []
    private var asteroidFieldSize = 0
    private var asteroidFieldScattered = false
    /// px. Set by the host from window and zoom; default is 800×600 less the sidebar.
    public var viewportHalfExtent = Vec2(320, 300)

    /// 0x00421830 / 0x00421e60: spin `(range(41) + 80) × 0.01 × SpinRate`, reversed half the time.
    private func makeFieldAsteroid(typeID: Int?, at position: Vec2, velocity: Vec2) -> Asteroid? {
        guard let game = galaxy?.game else { return nil }
        let type: Int
        if let typeID {
            type = typeID
        } else {
            guard asteroidTypeIDs.contains(where: { (128..<144).contains($0) }) else { return nil }
            var k = 128 + rng.range(16)
            while !asteroidTypeIDs.contains(k) { k = 128 + rng.range(16) }
            type = k
        }
        guard let roid = game.roid(type) else { return nil }
        let radius = game.spin(type + 672).map { Double($0.tileWidth) / 2 } ?? 24
        let rock = Asteroid(id: nextAsteroidID, roidTypeID: type, position: position,
                            angle: Double(rng.range(36)) * 10 * .pi / 180,
                            roid: roid, radius: radius, hpScale: combatTuning.hpScale)
        nextAsteroidID += 1
        rock.velocity = velocity
        rock.angularVelocityDegPerSec *= Double(rng.range(41) + 80) * 0.01
        if rng.range(2) == 0 { rock.angularVelocityDegPerSec = -rock.angularVelocityDegPerSec }
        return rock
    }

    /// `(range(400) - 200) × 0.01` px/tick per axis, returned in px/s.
    private func fieldDrift() -> Vec2 {
        Vec2(OriginalClock.perSecond(Double(rng.range(400) - 200) * 0.01),
             OriginalClock.perSecond(Double(rng.range(400) - 200) * 0.01))
    }

    /// Call after a mid-session rebuild so rocks show on the first frame.
    public func prepareAsteroidField() {
        if !asteroidFieldScattered, asteroidFieldSize > 0 { scatterAsteroidField() }
    }

    /// Within `(half + 128) / 2` of the player per axis.
    private func scatterAsteroidField() {
        asteroidFieldScattered = true
        let w = Int(viewportHalfExtent.x) + 128, h = Int(viewportHalfExtent.y) + 128
        for _ in 0..<asteroidFieldSize {
            let offset = Vec2(Double(rng.range(w)) - Double(w) * 0.5,
                              Double(rng.range(h)) - Double(h) * 0.5)
            if let rock = makeFieldAsteroid(typeID: nil, at: player.position + offset, velocity: fieldDrift()) {
                asteroids.append(rock)
            }
        }
    }

    /// 0x00436910
    private func stepAsteroidField(_ dt: Double, rawCalls: Int) {
        if !asteroidFieldScattered, asteroidFieldSize > 0 { scatterAsteroidField() }
        let half = viewportHalfExtent
        for rock in asteroids where rock.isAlive {
            rock.position += rock.velocity * dt
            rock.angle += rock.angularVelocityDegPerSec * .pi / 180.0 * dt
            // Original screen-space test (y down): margin one sprite width right/bottom, two left/top.
            let w = rock.radius * 2
            let dx = rock.position.x - player.position.x
            let dy = player.position.y - rock.position.y
            if dx > half.x + 32 + w / 2 || dx < -half.x - 1.5 * w - 32
                || dy > half.y + 32 + w / 2 || dy < -half.y - 1.5 * w - 32 {
                rock.isAlive = false
            }
        }
        asteroids.removeAll { !$0.isAlive }
        guard asteroidFieldSize > 0 else { return }
        for _ in 0..<rawCalls where asteroids.count < asteroidFieldSize {
            // Both axes use the half-height (original quirk).
            let c = max(half.y.rounded(.down), 2)
            let reach = Int((c / 2).rounded(.down))
            var screen = Vec2(), drift = Vec2()
            if rng.range(2) == 0 {
                screen.x = c + Double(rng.range(reach)); drift.x = Double(rng.range(200)) * -0.01
            } else {
                screen.x = -c - Double(rng.range(reach)); drift.x = Double(rng.range(200)) * 0.01
            }
            if rng.range(2) == 0 {
                screen.y = c + Double(rng.range(reach)); drift.y = Double(rng.range(200)) * -0.01
            } else {
                screen.y = -c - Double(rng.range(reach)); drift.y = Double(rng.range(200)) * 0.01
            }
            let position = player.position + Vec2(screen.x, -screen.y)
            let velocity = Vec2(OriginalClock.perSecond(drift.x), OriginalClock.perSecond(-drift.y))
            if let rock = makeFieldAsteroid(typeID: nil, at: position, velocity: velocity) {
                asteroids.append(rock)
            }
        }
    }

    /// 0x00462550: `trunc((range(101) + 50) × YieldQty × 0.01)` boxes; `range(FragCount) + FragCount / 2` fragments, so FragCount 1 yields none.
    private func destroyAsteroid(_ rock: Asteroid, killerID: Int = -1) {
        rock.isAlive = false
        let rockBoomSound = rock.explosionBoomID.flatMap { galaxy?.game.boom($0)?.soundID }
        events.append(.explosion(at: rock.position, radius: max(20, rock.radius * 1.2),
                                 soundID: rockBoomSound, boomID: rock.explosionBoomID))
        if rock.partCount > 0 {
            events.append(.asteroidDebris(at: rock.position, color: rock.partColor, count: rock.partCount))
        }
        if rock.yieldQty > 0 {
            let boxes = (rng.range(101) + 50) * rock.yieldQty / 100
            let spriteSet = ((rock.roidTypeID - 128) >> 2) + 1
            for _ in 0..<boxes {
                spawnFreeflightObject(at: rock.position, cargoType: rock.yieldType, spriteSet: spriteSet)
            }
        }
        guard rock.fragCount > 0 else { return }
        let n = rng.range(rock.fragCount) + rock.fragCount / 2
        for _ in 0..<n {
            let a = rock.fragType1 >= 128 ? rock.fragType1 : nil
            let b = rock.fragType2 >= 128 ? rock.fragType2 : nil
            let type: Int
            switch (a, b) {
            case let (a?, b?): type = rng.range(2) == 0 ? a : b
            case let (a?, nil): type = a
            case let (nil, b?): type = b
            case (nil, nil): return
            }
            guard asteroids.filter(\.isAlive).count < 16 else { return }
            let drift = Vec2(OriginalClock.perSecond(Double(rng.range(200) - 100) * 0.01),
                             OriginalClock.perSecond(Double(rng.range(200) - 100) * 0.01))
            if let frag = makeFieldAsteroid(typeID: type, at: rock.position, velocity: drift) {
                asteroids.append(frag)
            }
        }
    }


    public private(set) var freeflightObjects: [FreeflightObject] = []
    private var nextFreeflightID = 1
    public var playerHoldHasRoom: () -> Bool = { true }

    /// `(range(81) + 60) × 0.002` px/tick, `range(360)` heading, 300-499 ticks.
    public func spawnFreeflightObject(at position: Vec2, cargoType: Int, spriteSet: Int) {
        guard freeflightObjects.count < 64 else { return }
        let life = Double(rng.range(200) + 300) / OriginalClock.ticksPerSecond
        let frame = Double(rng.range(36))
        let spin = [-1, 0, 0, 1][rng.range(4)]
        let speed = Double(rng.range(81) + 60) * 0.2 * 0.01
        let heading = Double(rng.range(360)) * .pi / 180
        freeflightObjects.append(FreeflightObject(
            id: nextFreeflightID, position: position,
            velocity: Vec2.heading(heading) * OriginalClock.perSecond(speed),
            lifeRemaining: life, frame: frame, spin: spin,
            cargoType: cargoType, spriteSet: spriteSet))
        nextFreeflightID += 1
    }

    /// 0x0041f800 (UI-13): spïn 500 pods, speed `(rand(40) + 30) / 100` px/tick at `180 + rand(30) - rand(15)`°, 180-269 ticks. They carry no cargo, so scoops miss them.
    public func spawnJettisonedPods(from ship: Ship, count: Int) {
        let back = ship.angle + .pi
        for _ in 0..<count {
            guard freeflightObjects.count < 64 else { return }
            let life = Double(rng.range(90) + 180) / OriginalClock.ticksPerSecond
            let frame = Double(rng.range(36))
            let spin = [-1, 0, 0, 1][rng.range(4)]
            let position = ship.position + Vec2.heading(back) * Double(ship.radius)
            let speed = Double(rng.range(40) + 30) / 100
            let jitter = Double(rng.range(30) - rng.range(15)) * .pi / 180
            let velocity = ship.velocity + Vec2.heading(back + jitter) * OriginalClock.perSecond(speed)
            freeflightObjects.append(FreeflightObject(
                id: nextFreeflightID, position: position, velocity: velocity,
                lifeRemaining: life, frame: frame, spin: spin, cargoType: -1, spriteSet: 0))
            nextFreeflightID += 1
        }
    }

    /// ModType 31 scoop, one ton per box (0x004374f0).
    private func stepFreeflightObjects(_ dt: Double) {
        guard !freeflightObjects.isEmpty else { return }
        let ticks = dt * OriginalClock.ticksPerSecond
        let scooping = player.isAlive && player.hasMiningScoop && playerHoldHasRoom()
        freeflightObjects.removeAll { box in
            box.position += box.velocity * dt
            box.frame = (box.frame + Double(box.spin) * ticks).truncatingRemainder(dividingBy: 36)
            if box.frame < 0 { box.frame += 36 }
            box.lifeRemaining -= dt
            if box.lifeRemaining < 0 { return true }
            if scooping, box.cargoType >= 0, (box.position - player.position).length < player.radius + 6 {
                events.append(.asteroidMined(cargoType: box.cargoType, quantity: 1, at: box.position))
                return true
            }
            // AI-31: state 0x11 miners scoop boxes; junk only counts for the player.
            if let miner = npcs.first(where: { npc in
                npc.isAlive && !npc.disabled
                    && originalAI.record(for: npc.entityID)?.state == OriginalAIState.debris
                    && (box.position - npc.position).length < npc.radius + 6
            }) {
                if (0...5).contains(box.cargoType) { miner.cargo[box.cargoType, default: 0] += 1 }
                return true
            }
            return false
        }
    }


    public func step(_ dt: Double) {
        profMeasuredNs = 0
        let profStepT0 = profiler != nil ? DispatchTime.now().uptimeNanoseconds : 0

        events.removeAll(keepingCapacity: true)
        for s in allShips where !s.fold.configResolved { resolveFoldConfig(s) }
        playerScanCooldown = max(0, playerScanCooldown - dt)
        latchPlayerOutfitGovernments()
        rawCallsThisStep = cadence.advance(dt)
        let rawCalls = rawCallsThisStep
        rawCallCounter &+= rawCalls
        tickDebrisPuffs(rawCalls: rawCalls)

        prof("sim.spawn") {
            if !spawningPaused { spawner?.update(dt, world: self) }   // paused on a co-op client (mirrors the authority)
            updateStellarDefenses()   // relaunch tribute-defense waves as they're cleared
            tickPendingMissionArrivals()   // AI-14 delayed mission jump-ins
            if overlayTicks > -1 { overlayTicks = max(-1, overlayTicks - rawCalls) }
            refreshRoster()
        }
        updateCombatChatter()

        // A dead player's wreck is frozen and ignores input.
        refreshFlightFactors()

        prof("sim.player") {
            // Counts down even when disabled (0x0044aa70); gates repair and armor regen (0x0044c8d0).
            if player.recentlyHitTicks >= 0 {
                player.recentlyHitTicks -= dt * OriginalClock.ticksPerSecond
            }
            if escapePodTicksLeft != nil {
                stepEscapePod(dt)
                player.fadeEngineGlow(calls: rawCalls)
            } else if escapePodLanded {
                player.velocity = Vec2()   // waiting for the host's respawn
            } else if player.isAlive, var jump = playerJump {
                player.fold.foldForPlayerJump()   // 0x0044c4e9: a folding hull folds as the jump engages
                // 0x00422340: synced to escorts before the timer advances.
                if jump.phase == .spinUp { originalAI.syncSquadJump(world: self, leaderTimer: max(1, jump.timer)) }
                jump.tick(player, dt: dt, timeScale: timeScale, x2Mode: x2Mode, rawCalls: rawCalls)
                playerJump = jump
            } else if player.isAlive, player.disabled {
                // WP-03: disabled keeps only face-target; drifts × 0.995 per raw call (0x0044b240).
                var drift = ControlIntent()
                drift.desiredHeading = intent.desiredHeading
                fireWeapons(from: player, intent: ControlIntent())
                player.velocity = player.velocity * pow(0.995, Double(rawCalls))
                player.step(dt, intent: drift, tuning: tuning, rawCalls: rawCalls)
                tickRepairSystem(player, dt: dt)
            } else if player.isAlive {
                player.autoClearSecondary()
                fireWeapons(from: player, intent: intent)
                updateBeamLock(player, dt: dt)
                player.step(dt, intent: intent, tuning: tuning, rawCalls: rawCalls)
            } else {
                player.velocity = Vec2()
                player.step(dt, intent: ControlIntent(), tuning: tuning, rawCalls: rawCalls)
            }
            stepEjection()
            stepSelfDestruct(held: intent.selfDestruct, ticks: dt * OriginalClock.ticksPerSecond)
            recenterForWorldWrap()
        }

        // Disabled hulks don't think; heading stays frozen.
        prof("sim.ai") {
            originalAI.beginStep(self, dt: dt)
            for npc in npcs where npc.isAlive {
                if npc.refillsDefensesEveryTick { npc.shield = npc.maxShield; npc.armor = npc.maxArmor }
                if npc.disabled {
                    // × 0.995 per raw call (0x00433050).
                    let damp = pow(0.995, Double(rawCalls))
                    npc.velocity = npc.velocity * damp
                    npc.throttleSpeed *= damp
                    npc.position += npc.velocity * dt
                    npc.fadeEngineGlow(calls: rawCalls)
                    tickRepairSystem(npc, dt: dt)
                    continue
                }
                let npcIntent: ControlIntent
                if npc.networkMirror {
                    npcIntent = ControlIntent()
                } else if npc.brain != nil {
                    npcIntent = originalAI.think(ship: npc, world: self, dt: dt)
                    npc.velocityMatchLed = npc.brain?.leaderID != nil
                        && originalAI.record(for: npc.entityID)?.mode == OriginalAIMode.velocityMatch
                } else if npc.remotePlayer != nil {
                    npcIntent = remoteIntents[npc.entityID] ?? ControlIntent()
                } else {
                    npc.logNoBrainOnce()
                    npcIntent = ControlIntent()
                }
                fireWeapons(from: npc, intent: npcIntent)
                updateBeamLock(npc, dt: dt)
                npc.step(dt, intent: npcIntent, tuning: tuning, rawCalls: rawCalls)
                if npc.brain == nil, !npc.isPlayerControlled { npc.inferEngineGlow(calls: rawCalls) }
            }
        }

        prof("sim.regen") {
            for s in allShips {
                for w in s.weapons {
                    w.tick(dt)
                    // Seeker 0x0020 (B-2): reload pinned at one tick while ionized: player at any charge (0x0044aa70), NPC at whole intensity >= 1 (0x00433050).
                    if w.spec.cantFireWhileIonized,
                       s.isPlayerControlled ? s.ionCharge > 0 : s.isIonized {
                        w.cooldown = 1 / OriginalClock.ticksPerSecond
                    }
                }
                s.deionize(dt)
                s.fold.step(ticks: dt * OriginalClock.ticksPerSecond)   // 0x00428340 fold branch
                if !s.disabled { s.regen(dt) }
                if s.isPlayer { s.regenFuel(dt) }
            }
        }

        prof("sim.bays") { updateFighterBays(dt) }
        prof("sim.cloak") { stepCloak(dt) }

        prof("sim.asteroids") {
            stepAsteroidField(dt, rawCalls: rawCalls)
            stepFreeflightObjects(dt)
        }

        prof("sim.gravity") { applyStellarGravity(dt) }
        prof("sim.deadlyStellars") { checkDeadlyStellarCollisions() }
        prof("sim.stellarWeapons") { updateStellarWeapons(dt) }
        prof("sim.pointDefense") { runPointDefense(rawCalls: rawCalls) }
        prof("sim.projectiles") {
            stepBeamRecords(rawCalls: rawCalls)
            stepProjectiles(dt, rawCalls: rawCalls)
        }
        prof("sim.despawn") { despawnDepartedAndDead(dt) }
        prof("sim.beams") { refreshActiveBeams(dt) }
        reportPlayerDeathIfNeeded(dt)

        if let profiler {
            let totalNs = DispatchTime.now().uptimeNanoseconds &- profStepT0
            profiler("sim.other", Double(totalNs &- min(totalNs, profMeasuredNs)) / 1_000_000_000)
        }
    }

    /// OS-07, ModType 49 (0x0046e540): 1 in 500 per tick after the post-disable window; armor to `max/3 + 1` (`max/10 + 1` with Flags 0x0010).
    func tickRepairSystem(_ ship: Ship, dt: Double) {
        let ticks = dt * OriginalClock.ticksPerSecond
        if ship !== player, ship.recentlyHitTicks >= 0 { ship.recentlyHitTicks -= ticks }
        guard ship.hasRepairSystem, ship.disabled, !ship.heldDisabled, ship.isAlive,
              ship.recentlyHitTicks < 0 else { return }
        let rolls = max(1, Int(ticks.rounded()))
        guard (0..<rolls).contains(where: { _ in rng.range(500) == 0 }) else { return }
        let fraction = ship.disableArmorFraction < Ship.standardDisableFraction ? 0.1 : 0.3333
        ship.armor = ship.maxArmor * fraction + 1
        events.append(.repairSystemEngaged(entityID: ship.entityID))
        if ship.formerWingRole != nil { rejoinWing(ship) }
        Log.combat.debug("\(ship.name) [\(ship.entityID)] repair system brought it back above the disable line")
    }

    /// 0x0043adb0 / 0x0046e2f0: pull `Gravity / max(d², 30)` px/tick, d in hundreds of px. Shielded by Flags3 0x0020, inertialess, or player ModType 41 (0x0046e120). Flags3 0x0010 is never read.
    func applyStellarGravity(_ dt: Double) {
        let wells = systemContext.bodies.filter { $0.gravity != 0 }
        guard !wells.isEmpty else { return }
        let ticks = dt * OriginalClock.ticksPerSecond
        for ship in allShips where ship.isAlive && !hasGravityShielding(ship) {
            for body in wells {
                let rel = body.position - ship.position
                guard rel.x != 0 || rel.y != 0 else { continue }
                let hundreds = rel * 0.01
                let d2 = max(hundreds.x * hundreds.x + hundreds.y * hundreds.y, 30)
                let pullPerTick = Double(body.gravity) / d2 * ticks
                ship.velocity += rel.normalized * OriginalClock.perSecond(pullPerTick)
            }
        }
    }

    func hasGravityShielding(_ ship: Ship) -> Bool {
        ship.hullShieldsStellars || ship.fliesInertialess(tuning)
            || (ship.isPlayerControlled && ship.hasGravityResistOutfit)
    }

    /// `spöb.Flags2` 0x0100 kills on touch. Immune: `shïp.Flags3` 0x0020 or player ModType 42 (0x0046e210).
    private func checkDeadlyStellarCollisions() {
        let deadly = systemContext.bodies.filter { $0.isDeadly }
        guard !deadly.isEmpty else { return }
        // Includes hulks; instant (WP-25).
        for ship in allShips where ship.isAlive {
            if ship.hullShieldsStellars || (ship.isPlayerControlled && ship.hasStellarResistOutfit) { continue }
            for body in deadly where touchesDeadlyStellar(ship, body) {
                ship.shield = 0
                ship.armor = 0
                ship.diesInstantly = true
                Log.combat.debug("\(ship.name) [\(ship.entityID)] touched deadly stellar #\(body.id) — destroyed")
                break
            }
        }
    }

    /// 0x0043aed0: sprite-mask overlap at the current frame; falls back to circles.
    private func touchesDeadlyStellar(_ ship: Ship, _ body: StellarBody) -> Bool {
        guard let galaxy, let hull = galaxy.hullCollisionMask(ship.shipTypeID),
              let stellar = galaxy.stellarCollisionMask(body.id) else {
            return (ship.position - body.position).length < body.radius + ship.radius
        }
        let a = ContactSprite.hull(hull.mask, frame: hull.frame(angle: ship.angle), at: ship.position)
        let b = ContactSprite.hull(stellar, frame: min(max(0, stellarFrames[body.id] ?? 0), stellar.frameCount - 1),
                                   at: body.position)
        return SpriteContact.boundsOverlap(a, b) && SpriteContact.masksOverlap(a, b)
    }

    /// The player isn't in `npcs`, so report once here.
    private func reportPlayerDeathIfNeeded(_ dt: Double) {
        if playerDeathEjected {
            // Ejected: the wreck finishes as an NPC; new craft resets.
            playerDeathEjected = false
            playerDeathReported = false
            playerDeathElapsed = 0
        }
        if playerDeathReported, !playerDeathSequenceOver {
            playerDeathElapsed += dt
            let timerTicks = player.deathDelayTicks * 3 - playerDeathElapsed / OriginalClock.rawCallSeconds
            if dyingCarrierEscapeDue(player, timerTicks: timerTicks) { dyingCarrierEscape(player) }
            if playerDeathElapsed >= player.deathSequenceDuration {
                playerDeathSequenceOver = true
                deathBlast(of: player)
                events.append(.playerDestroyed)
            }
        }
        guard !playerDeathReported, !player.isAlive else { return }
        playerDeathReported = true
        // The dead player skips `fireWeapons`, so stop beam loops here.
        stopAllBeamLoops(for: player)
        events.append(.explosion(at: player.position, radius: max(24, player.radius * 1.5),
                                 soundID: player.explosionSoundID, boomID: player.explosionBoomID))
        events.append(.playerDying)
    }

    /// 0x0045baa0: past 15000 px on an axis, player and everything within 15000 shift 25000 back. Stellars don't move.
    private func recenterForWorldWrap() {
        func shift(_ v: Double) -> Double { v > 15000 ? -25000 : (v < -15000 ? 25000 : 0) }
        let delta = Vec2(shift(player.position.x), shift(player.position.y))
        guard delta.x != 0 || delta.y != 0 else { return }
        let origin = player.position
        func near(_ p: Vec2) -> Bool {
            abs((p.x - origin.x).rounded(.towardZero)) < 15000
                && abs((p.y - origin.y).rounded(.towardZero)) < 15000
        }
        for ship in npcs where near(ship.position) {
            ship.position += delta
            ship.renderPrevPosition += delta
        }
        for p in projectiles where near(p.position) {
            p.position += delta
            p.renderPrevPosition += delta
        }
        for rock in asteroids where near(rock.position) {
            rock.position += delta
            rock.renderPrevPosition += delta
        }
        for box in freeflightObjects where near(box.position) {
            box.position += delta
            box.renderPrevPosition += delta
        }
        player.position += delta
        player.renderPrevPosition += delta
        Log.physics.debug("World wrap: recentred by (\(delta.x), \(delta.y))")
    }

    private func refreshFlightFactors() {
        let bonus = strictPlay ? 1.0 : 1.5
        let pull = systemContext.bodies.contains { $0.gravity != 0 }
        player.topSpeedFactor = bonus
        player.inGravityPull = pull
        for npc in npcs {
            let ledByPlayer = npc.isPlayerControlled || npc.brain?.leaderID == World.playerEntityID
            npc.topSpeedFactor = ledByPlayer ? bonus : 1
            npc.inGravityPull = pull
        }
    }

    /// px/s, bonus included; used for hyperspace arrival.
    public func effectiveMaxSpeed(of ship: Ship) -> Double {
        let ledByPlayer = ship.isPlayerControlled || ship.brain?.leaderID == World.playerEntityID
        let factor = ledByPlayer && !strictPlay ? 1.5 : 1
        return ship.stats.maxSpeed * factor
    }

    /// 0x0043a310: first ready Guidance 9/10 bank only. Reach `range × 1.5` (9) or `BeamLength` (10). Targets homing shots (no `wëap` Flags 0x0080) aimed at self or leader, else attacking Flags2 0x0008 ships. Beam bites `Mass + trunc(Energy / 2)` per call.
    private func runPointDefense(rawCalls: Int) {
        guard rawCalls > 0 else { return }
        for ship in allShips where ship.isAlive && !ship.disabled && !ship.isEffectivelyCloaked {
            for _ in 0..<rawCalls {
                guard let mount = ship.weapons.first(where: {
                    $0.spec.isPointDefense && $0.ready
                        && (!ship.isEffectivelyCloaked || $0.spec.firesWhileCloaked)
                }) else { break }
                let spec = mount.spec
                let reach = spec.guidance == .pointDefense
                    ? (Double(Int(spec.range)) * 1.5).rounded(.down) : spec.beamLength
                let leader = ship.brain?.leaderID
                var bestShot: Projectile?
                var bestShip: Ship?
                var bestD = Double.greatestFiniteMagnitude
                for p in projectiles where p.alive && !p.visualOnly && p.guidance == .guided
                    && p.guidanceState == 0 && p.vulnerableToPD {
                    guard let tid = p.targetID, tid == ship.entityID || tid == leader else { continue }
                    let d = (p.position - ship.position).length
                    guard d <= reach, d < bestD,
                          !turretBlind(ship, spec: spec, bearing: OriginalMath.bearingRadians(from: ship.position, to: p.position)) else { continue }
                    bestD = d; bestShot = p
                }
                if bestShot == nil {
                    for other in allShips where other.entityID != ship.entityID && other.entityID != leader
                        && other.isAlive && !other.disabled && other.hullFlags2 & 0x0008 != 0 {
                        // Never just the current target, or locking a neutral would draw PD fire.
                        guard originalAI.pointDefenseMayEngage(other, defender: ship, world: self) else { continue }
                        let d = (other.position - ship.position).length
                        guard d <= reach, d < bestD,
                              !turretBlind(ship, spec: spec, bearing: OriginalMath.bearingRadians(from: ship.position, to: other.position)) else { continue }
                        bestD = d; bestShip = other
                    }
                }
                guard bestShot != nil || bestShip != nil else { break }
                let aimPoint = bestShot?.position ?? bestShip!.position
                if spec.guidance == .pointDefense {
                    // 0x0043a310: missiles aimed straight, only ships are lead-aimed.
                    var aim = OriginalMath.bearingRadians(from: ship.position, to: aimPoint)
                    if let target = bestShip {
                        aim = leadAngle(from: ship.position, shooterVel: ship.velocity, target: target,
                                        spec: spec)
                    }
                    aim = wholeDegrees(aim)
                    if spec.inaccuracyDegrees > 0 {
                        aim += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
                    }
                    let round = spawnProjectile(spec: spec, muzzle: ship.position, aim: aim,
                                                ownerID: ship.entityID, ownerGovt: ship.government,
                                                ownerVelocity: ship.velocity, targetID: nil,
                                                subDepth: 0, shooter: ship)
                    round.isPointDefenseRound = true
                    round.pointDefenseBite = spec.armorDamage + (spec.shieldDamage / 2).rounded(.down)
                } else {
                    queueBeam(from: ship, mountIndex: ship.weapons.firstIndex { $0 === mount } ?? 0,
                              spec: spec, targetShipID: bestShip?.entityID, targetShot: bestShot)
                }
                mount.cooldown += spec.reloadSeconds / Double(max(1, mount.count))
                events.append(.weaponFired(shooterID: ship.entityID, at: ship.position,
                                           heading: (aimPoint - ship.position).angle,
                                           soundID: spec.fireSoundID, weaponID: spec.id))
            }
        }
    }


    private func fireWeapons(from ship: Ship, intent: ControlIntent) {
        let primary = intent.firePrimary
        let secondary = intent.fireSecondary
        let anyTrigger = primary || secondary
        // AI-02: NPCs only set `firePrimary`; it fires their armed forward and turret banks.
        let isAI = ship.brain != nil
        updateBeamLoops(for: ship, primary: primary, secondary: secondary, isAI: isAI)
        guard anyTrigger, ship.isAlive, !ship.disabled else { return }
        // 0x00414550 / 0x00455150: folded-weapon hulls (shän 0x0002 + 0x0080) unfold instead of firing.
        if ship.fold.noteFireAttempt() { return }
        let target = ship.currentTargetID.flatMap { self.ship(id: $0) }
        // AI-03: slower reload against a low-rated player.
        let reloadScale = isAI && ship.currentTargetID == World.playerEntityID
            ? Self.ratingFireRamp(rating: livePlayerCombatRating, classZeroStrength: classZeroStrength) : 1
        let npcBanks = isAI ? (intent.npcMounts ?? npcSelectedMounts(for: ship, target: target)) : []

        for (mountIndex, mount) in ship.weapons.enumerated() {
            let spec = mount.spec
            if spec.isPointDefense { continue }
            if isAI && spec.guidance != .bay && !npcBanks.contains(mountIndex) { continue }
            // Player: primary guns plus the selected secondary. NPCs: everything on the held trigger.
            let triggered: Bool
            if isAI {
                triggered = anyTrigger
            } else if spec.isSecondary {
                triggered = secondary && spec.id == ship.effectiveSecondaryID
            } else {
                triggered = primary
            }
            guard triggered else { continue }
            // Seeker 0x0020
            if spec.cantFireWhileIonized,
               ship.isPlayerControlled ? ship.ionCharge > 0 : ship.isIonized {
                mount.cooldown = 1 / OriginalClock.ticksPerSecond
                continue
            }
            guard mount.ready else {
                mount.logBlockedIfNeeded(for: ship)
                continue
            }
            // 0x00414550: beams need the target within `BeamLength + 32` on both axes, turrets `range + 32`; others fire freely.
            if isAI, let target, let envelope = Self.npcFireEnvelope(spec) {
                let d = target.position - ship.position
                guard abs(d.x) < envelope, abs(d.y) < envelope else { continue }
            }
            // Flags2 0x0100 is AI-only. Flags 0x0008 is not read by either fire path (B-4).
            if isAI && spec.aiWontUse { continue }
            // Flags2 0x0080
            if spec.requiresKeyCarriedAboard && !ship.carriesKeyShip { continue }
            // Flags2 0x4000 (inverted): a cloaked ship holds fire unless cleared to fire cloaked.
            if ship.isCloaked && !spec.firesWhileCloaked { continue }
            // Flags3 0x0004
            if spec.cantRefireUntilShotEnds,
               projectiles.contains(where: { $0.alive && $0.ownerID == ship.entityID && $0.weaponID == spec.id }) {
                continue
            }
            // AmmoType <= -1000
            if spec.fuelPerShot > 0 && ship.fuel < spec.fuelPerShot { continue }

            // OS-03: bays launch from the player's secondary; NPCs use `updateFighterBays`.
            if spec.guidance == .bay {
                guard !isAI else { continue }
                launchPlayerBayFighter(from: ship, mount: mount)
                continue
            }

            // WP-20: Reload 0 fires every raw call.
            let volleys = spec.reloadSeconds <= 0 ? max(1, rawCallsThisStep) : 1
            var fired = 0
            var charged = 0
            for _ in 0..<volleys {
                guard mount.ready, canFireBank(ship, mount) else { break }
                // B-10: each barrel re-checks, so a volley never overspends.
                let shotsThisVolley = fireVolley(from: ship, mount: mount, mountIndex: mountIndex,
                                                 spec: spec, target: target,
                                                 limit: volleyAllowance(ship, mount))
                guard shotsThisVolley > 0 else { break }
                fired += shotsThisVolley
                charged += mount.didFire(shots: shotsThisVolley, reloadScale: reloadScale)
                if spec.reloadSeconds > 0 { break }
            }
            guard fired > 0 else { continue }
            applyRecoil(to: ship, spec: spec)
            if spec.fuelPerShot > 0 {
                ship.fuel = max(0, ship.fuel - spec.fuelPerShot * Double(charged))
            }
            // AmmoType -999 self-destructs.
            if spec.selfDestructsOnFire {
                ship.shield = 0
                ship.armor = 0
            }
            // Flags3 0x0020: all banks wait this cooldown plus 2 ticks (0x00575040).
            if spec.isExclusive {
                let hold = mount.cooldown + 2 / OriginalClock.ticksPerSecond
                for other in ship.weapons where other !== mount && other.cooldown < hold {
                    other.cooldown = hold
                }
            }
        }
    }

    private func fireVolley(from ship: Ship, mount: WeaponMount, mountIndex: Int,
                            spec: WeaponSpec, target: Ship?, limit: Int = .max) -> Int {
        let barrels = max(1, mount.count)
        let shots = min(spec.fireSimultaneously ? barrels : 1, max(0, limit))
        var fired = 0
        for k in 0..<shots {
            // Flags3 0x0010: exit point closest to the target; else the cursor, random start, +1 mod 4 (0x0046c320, WP-25).
            _ = k
            let exitIndex: Int
            if spec.firesFromClosestExit, let target {
                exitIndex = ship.closestExitIndex(exitType: spec.exitType, to: target.position)
                // A shot stores best + 1 (0x0046c320); a beam advances the old cursor (0x00427a90).
                if spec.isBeam {
                    _ = nextExitQuadrant(ship, spec.exitType)
                } else if ship.exitPoints != nil, spec.exitType != .center {
                    ship.exitQuadrants[spec.exitType] = (exitIndex + 1) % 4
                }
            } else {
                exitIndex = nextExitQuadrant(ship, spec.exitType)
            }
            mount.exitCursor = exitIndex
            let muzzle = ship.muzzle(exitType: spec.exitType, index: exitIndex)
            // nil = no target in arc.
            guard let aim = fireAngle(for: spec, ship: ship, muzzle: muzzle, target: target) else { continue }
            if spec.isBeam {
                let record = queueBeam(from: ship, mountIndex: mountIndex, spec: spec,
                                       targetShipID: spec.guidance == .beamTurret ? target?.entityID : nil,
                                       targetShot: nil, exitIndex: exitIndex)
                // Flags 0x0010 is applied by the mixer (0x00414550 / 0x00455150).
                events.append(.beam(shooterID: ship.entityID, mountIndex: mountIndex, from: muzzle,
                                    to: record?.lastEnd ?? muzzle + Vec2.heading(aim) * spec.beamLength,
                                    hit: record?.lastHit ?? false,
                                    soundID: fired == 0 ? spec.fireSoundID : nil, weaponID: spec.id))
            } else {
                let launchAim = parallelLaunchAim(aim, spec: spec, ship: ship, exitIndex: exitIndex)
                spawnProjectile(spec: spec, muzzle: muzzle, aim: launchAim,
                                ownerID: ship.entityID, ownerGovt: ship.government,
                                ownerVelocity: ship.velocity,
                                targetID: spec.homes ? ship.currentTargetID : nil,
                                subDepth: 0, shooter: ship)
                // One sound per volley (0x00414550).
                events.append(.weaponFired(shooterID: ship.entityID, at: muzzle, heading: launchAim,
                                           soundID: fired == 0 ? spec.fireSoundID : nil, weaponID: spec.id))
            }
            fired += 1
        }
        return fired
    }

    private func nextExitQuadrant(_ ship: Ship, _ type: WeaponExitType) -> Int {
        let current = ship.exitQuadrants[type] ?? rng.range(4)
        ship.exitQuadrants[type] = (current + 1) % 4
        return current
    }

    /// Negative `Inaccuracy` = parallel launch: no spread, `|s|` degrees off toward the exit point's side (0x0041fd30).
    private func parallelLaunchAim(_ aim: Double, spec: WeaponSpec, ship: Ship, exitIndex: Int) -> Double {
        guard spec.inaccuracyDegrees < 0, let ep = ship.exitPoints else { return aim }
        let pts = ep.points(for: spec.exitType)
        guard !pts.isEmpty else { return aim }
        let x = pts[((exitIndex % pts.count) + pts.count) % pts.count].x
        guard x != 0 else { return aim }
        let offset = Double(-spec.inaccuracyDegrees) * .pi / 180
        return wholeDegrees(ship.angle) + (x > 0 ? offset : -offset)
    }

    /// 0x00414550; nil = fires at any range.
    static func npcFireEnvelope(_ spec: WeaponSpec) -> Double? {
        switch spec.guidance {
        case .beam, .beamTurret: return spec.beamLength + 32
        case .turret, .frontQuadrant, .rearQuadrant: return (spec.range + 32).rounded(.down)
        default: return nil
        }
    }

    /// AI-03: ×1.75 / 1.5 / 1.25 / 1.1 below class 0 Strength × 100 / 400 / 800 / 1600.
    static func ratingFireRamp(rating: Int, classZeroStrength: Int) -> Double {
        let s = classZeroStrength
        if rating < s * 100 { return 1.75 }
        if rating < s * 400 { return 1.5 }
        if rating < s * 800 { return 1.25 }
        if rating < s * 1600 { return 1.1 }
        return 1
    }

    /// Synced value plus kills since the last fold.
    public var livePlayerCombatRating: Int {
        CombatRatingRule.fold(playerCombatRating, adding: diplomacy?.combatRating ?? 0)
    }

    var classZeroStrength: Int { galaxy?.game.ship(128)?.strength ?? 2 }

    /// nil = hold. Turrets and in-arc quadrant guns lead the target (0x0043b740). Gun 7 out of its 46° arc dumb-fires for the player only; 8 holds. Spread `rand(2s) - s`, except bombs.
    private func fireAngle(for spec: WeaponSpec, ship: Ship, muzzle: Vec2, target: Ship?) -> Double? {
        let heading = wholeDegrees(ship.angle)
        var aim: Double
        switch spec.guidance {
        case .turret, .beamTurret:
            guard let t = target else { return nil }
            let bearing = OriginalMath.bearingRadians(from: ship.position, to: t.position)
            guard !turretBlind(ship, spec: spec, bearing: bearing) else { return nil }
            aim = spec.isBeam ? OriginalMath.bearingRadians(from: muzzle, to: t.position)
                              : leadAngle(from: muzzle, shooterVel: ship.velocity, target: t, spec: spec)
        case .frontQuadrant, .rearQuadrant:
            let rear = spec.guidance == .rearQuadrant
            let inArc: Bool
            if let t = target {
                let base = rear ? ship.angle + .pi : ship.angle
                inArc = abs(angleDelta(from: wholeDegrees(base), to: OriginalMath.bearingRadians(from: ship.position, to: t.position))) < 46 * .pi / 180
            } else {
                inArc = false
            }
            if let t = target, inArc {
                aim = leadAngle(from: muzzle, shooterVel: ship.velocity, target: t, spec: spec)
            } else if !rear && ship.brain == nil {
                aim = heading
            } else if !rear && target == nil {
                aim = heading
            } else {
                return nil
            }
        default:
            aim = heading
        }
        if spec.inaccuracyDegrees > 0, spec.guidance != .freefallBomb {
            aim += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
        }
        return aim
    }

    /// 0x0046b360: under 46° front, under 136° sides, else rear; weapon or hull Flags 0x1000/0x2000/0x4000.
    func turretBlind(_ ship: Ship, spec: WeaponSpec, bearing: Double) -> Bool {
        let off = abs(angleDelta(from: wholeDegrees(ship.angle), to: wholeDegrees(bearing))) * 180 / .pi
        let bit = off < 46 ? 0x1000 : off < 136 ? 0x2000 : 0x4000
        let weaponBlind = bit == 0x1000 ? spec.flags.turretBlindFront
            : bit == 0x2000 ? spec.flags.turretBlindSides : spec.flags.turretBlindRear
        return weaponBlind || ship.hullFlags & bit != 0
    }

    func wholeDegrees(_ angle: Double) -> Double {
        var deg = (angle * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if deg < 0 { deg += 360 }
        return (deg + 1e-9).rounded(.down) * .pi / 180
    }

    /// 0x0043b740: rocket time is `(d - 19.59v) / v + 2.067` beyond 19.59 speeds, else `d / (0.316v)`. Whole-degree bearing.
    func leadAngle(from origin: Vec2, shooterVel: Vec2, target: Ship, spec: WeaponSpec) -> Double {
        let rel = target.position - origin
        let speed = spec.speedPerTick
        guard speed > 0 else { return OriginalMath.bearingRadians(of: rel) }
        let dist = rel.length
        let ticks: Double
        if spec.guidance == .rocket {
            ticks = dist > speed * 19.59 ? (dist - speed * 19.59) / speed + 2.066666666666667
                                         : dist / (speed * 0.316)
        } else {
            ticks = dist / speed
        }
        let relVelPerTick = (target.velocity - shooterVel) * (1 / OriginalClock.ticksPerSecond)
        return OriginalMath.bearingRadians(of: rel + relVelPerTick * ticks)
    }

    func leadAngle(from origin: Vec2, shooterVel: Vec2, target: Ship,
                   shotSpeed: Double, instantHit: Bool) -> Double {
        let rel = target.position - origin
        guard !instantHit, shotSpeed > 0 else { return OriginalMath.bearingRadians(of: rel) }
        let t = rel.length / shotSpeed
        return OriginalMath.bearingRadians(of: rel + (target.velocity - shooterVel) * t)
    }

    /// 0x0041fd30: ship velocity plus `Speed`, except player bombs keep 0.8 × ship velocity and player rockets start at it. Submunitions start at rest (rockets keep parent velocity). Modes 4 and 9 roll turret tracking (WP-26).
    @discardableResult
    func spawnProjectile(spec: WeaponSpec, muzzle: Vec2, aim: Double,
                         ownerID: Int, ownerGovt: Int, ownerVelocity: Vec2,
                         targetID: Int?, subDepth: Int, shooter: Ship? = nil) -> Projectile {
        let dir = Vec2.heading(aim)
        let homing = spec.homes
        let accelerating = spec.accelerates
        let ownerIsPlayer = shooter?.isPlayerControlled ?? false
        var vel = ownerVelocity
        if subDepth > 0 && spec.guidance != .rocket { vel = Vec2() }
        let skipsLaunchSpeed = ownerIsPlayer && subDepth == 0
            && (spec.guidance == .freefallBomb || spec.guidance == .rocket)
        if ownerIsPlayer && subDepth == 0 && spec.guidance == .freefallBomb { vel = vel * 0.8 }
        if !skipsLaunchSpeed { vel += dir * spec.projectileSpeed }
        if homing { vel = dir * spec.projectileSpeed }
        var facing = aim
        if spec.guidance == .freefallBomb, spec.inaccuracyDegrees > 0 {
            facing += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
        }
        let lifeTicks = spec.lifeTicks > 0 ? spec.lifeTicks : spec.range / max(1, spec.speedPerTick)
        let p = Projectile(position: muzzle, velocity: vel, life: lifeTicks / OriginalClock.ticksPerSecond,
                           shieldDamage: spec.shieldDamage, armorDamage: spec.armorDamage,
                           blastRadius: spec.blastRadius, ownerID: ownerID, ownerGovt: ownerGovt,
                           homing: homing, turnRate: spec.turnRate, speed: spec.projectileSpeed,
                           targetID: homing ? targetID : nil,
                           vulnerableToPD: spec.vulnerableToPD, ionization: spec.ionization,
                           accelerating: accelerating, facing: facing,
                           decayPerSec: spec.decayPerSec, proxRadius: spec.proxRadius,
                           proxSafetyRemaining: spec.proxSafetySeconds, proxHitAll: spec.proxHitAll,
                           detonateOnExpire: spec.detonateOnExpire, impact: spec.impact,
                           submunition: spec.submunition, subDepth: subDepth,
                           explosionBoomID: spec.explosionBoomID,
                           graphicSpinID: spec.graphicSpinID, spinShots: spec.spinShots,
                           confusedByInterference: spec.confusedByInterference,
                           turnsAwayIfJammed: spec.turnsAwayIfJammed,
                           penetratesShields: spec.penetratesShields,
                           weaponID: spec.id, pdDurability: spec.durability,
                           translucentShots: spec.translucentShots, flags: spec.flags)
        p.ionizeColor = spec.ionizeColor
        p.guidance = spec.guidance == .unguided && spec.isGuided ? .guided : spec.guidance
        p.lifeTicks = lifeTicks
        p.decayInterval = spec.decayTicks
        p.animFrameDelayTicks = spec.animFrameDelayTicks
        p.animFlags2 = spec.animFlags2
        p.headingDegrees = wholeDegrees(facing) * 180 / .pi
        p.turnDegreesPerTick = spec.turnDegreesPerTick
        p.hitsAnyShip = spec.hitsAnyShip
        p.subsOnExpire = !spec.noSubmunitionsOnExpire
        p.bigExplosion = spec.explosionIsBig
        p.expiryBlast = spec.detonateOnExpire && spec.blastRadius > 0 && !spec.isPlanetTypeWeapon
        p.shotTargetID = subDepth == 0 ? (shooter?.currentTargetID ?? targetID) : targetID
        // A1 (0x0041fd30)
        if let shooter, !spec.disablesOnly {
            p.nonLethal = originalAI.shotIsNonLethal(shooter: shooter, target: p.shotTargetID.flatMap { ship(id: $0) })
        } else {
            p.nonLethal = spec.disablesOnly
        }
        p.ownerLeaderID = shooter?.brain?.leaderID
        p.jamLocks = spec.jamVulnerability.map { $0 > 0 ? rng.range($0 + 1) : 0 }
        if let shooter, subDepth == 0,
           spec.guidance == .turret || spec.guidance == .pointDefense {
            p.turretRoll = shooter.turretRating < 1 ? rng.range(100) + 1 : rng.range(shooter.turretRating) + 1
        }
        // Seeker 0x0008 (WP-10): confused (state 999) if `rand(100 / scale) + 1 <= Interference`, scale 0.63.
        if p.guidance == .guided, spec.confusedByInterference {
            let bound = max(1, Int(100 / OriginalClock.rawCallTickScale))
            if rng.range(bound) + 1 <= systemInterference { p.guidanceState = 999 }
        }
        // 128-slot pool (0x0041fd30); extra shots aren't fired.
        if projectiles.count < OriginalRendering.shotPoolSize { projectiles.append(p) }
        return p
    }

    /// 0x0046ba30: distance is `trunc|dx|² + trunc|dy|²` in an Int16 (wraps past ~181 px); only strictly smaller replaces.
    private func nearestHostile(to pos: Vec2, shot: Projectile) -> Ship? {
        var best: Ship?
        var bestD: Int16 = 0
        for other in allShips where other.isAlive {
            guard canShotHit(shot, other) else { continue }
            let dx = Int16(truncatingIfNeeded: Int(abs(other.position.x.rounded(.towardZero) - pos.x.rounded(.towardZero))))
            let dy = Int16(truncatingIfNeeded: Int(abs(other.position.y.rounded(.towardZero) - pos.y.rounded(.towardZero))))
            let d = dx &* dx &+ dy &* dy
            if best == nil || d < bestD { bestD = d; best = other }
        }
        return best
    }

    /// One loop per mount, plus the persistent `ActiveBeam`.
    private func updateBeamLoops(for ship: Ship, primary: Bool, secondary: Bool, isAI: Bool) {
        for (idx, mount) in ship.weapons.enumerated() where mount.spec.isBeam && mount.spec.loopSound {
            // A player's secondary beam loops only while selected, matching `fireWeapons`.
            let spec = mount.spec
            let held: Bool
            if isAI {
                held = primary || secondary
            } else if spec.isSecondary {
                held = secondary && spec.id == ship.effectiveSecondaryID
            } else {
                held = primary
            }
            let looping = ship.activeBeamLoopMounts.contains(idx)
            // A dry energy beam flickers and does no damage, as in EV Nova.
            let hasFuel = spec.fuelPerShot <= 0 || ship.fuel >= spec.fuelPerShot
            let wantOn: Bool
            if held && ship.isAlive {
                if hasFuel {
                    wantOn = true
                } else if mount.cooldown <= 0 {
                    wantOn = !looping
                    mount.cooldown = wantOn ? Self.dryBeamFlickerOn : Self.dryBeamFlickerOff
                } else {
                    wantOn = looping   // mid-phase: hold until the cooldown drains
                }
            } else {
                wantOn = false
            }
            if wantOn {
                if !looping {
                    ship.activeBeamLoopMounts.insert(idx)
                    events.append(.beamLoopStart(shooterID: ship.entityID, mountIndex: idx,
                                                 soundID: spec.fireSoundID))
                    spawnActiveBeam(for: ship, mount: mount, mountIndex: idx, continuous: true)
                }
            } else if looping {
                ship.activeBeamLoopMounts.remove(idx)
                events.append(.beamLoopStop(shooterID: ship.entityID, mountIndex: idx))
                removeActiveBeam(shooterID: ship.entityID, mountIndex: idx)
            }
        }
    }

    private static let dryBeamFlickerOn: Double = 0.06
    private static let dryBeamFlickerOff: Double = 0.10

    private func stopAllBeamLoops(for ship: Ship) {
        guard !ship.activeBeamLoopMounts.isEmpty else { return }
        for idx in ship.activeBeamLoopMounts.sorted() {   // stable event order
            events.append(.beamLoopStop(shooterID: ship.entityID, mountIndex: idx))
            removeActiveBeam(shooterID: ship.entityID, mountIndex: idx)
        }
        ship.activeBeamLoopMounts.removeAll()
    }

    /// 0x00414550 / 0x00455150: `Recoil / mass` px/tick rearward, up to base top speed. Player only if positive; NPC any value but -1.
    private func applyRecoil(to ship: Ship, spec: WeaponSpec) {
        guard spec.recoil != 0, ship.massTons > 0 else { return }
        if ship.isPlayerControlled && spec.recoil < 0 { return }
        let step = OriginalClock.perSecond(spec.recoil / ship.massTons)
        ship.addPolarVelocityWithClamp(heading: wholeDegrees(ship.angle) + .pi, step: step,
                                       max: ship.stats.maxSpeed)
    }

    /// 0x00427a90 / 0x0042f270: lives `Count` raw calls (plus `16 - CoronaFalloff` fading if `Decay > 0`), dealing full damage each call, so Count > Reload stacks.
    final class BeamRecord {
        let shooterID: Int
        let mountIndex: Int
        let spec: WeaponSpec
        let targetShipID: Int?
        weak var targetShot: Projectile?
        let exitIndex: Int
        var callsLeft: Int
        var fadeCallsLeft: Int
        var visual: ActiveBeam?
        var lastEnd = Vec2()
        var lastHit = false
        /// +0x20
        var nonLethal = false
        init(shooterID: Int, mountIndex: Int, spec: WeaponSpec, targetShipID: Int?,
             targetShot: Projectile?, exitIndex: Int) {
            self.shooterID = shooterID; self.mountIndex = mountIndex; self.spec = spec
            self.targetShipID = targetShipID; self.targetShot = targetShot
            self.exitIndex = exitIndex
            callsLeft = max(1, Int(spec.lifeTicks)); fadeCallsLeft = spec.beamFadeCalls
        }
    }

    @discardableResult
    private func queueBeam(from ship: Ship, mountIndex: Int, spec: WeaponSpec,
                           targetShipID: Int?, targetShot: Projectile?, exitIndex: Int? = nil) -> BeamRecord? {
        guard beamRecords.count < Self.beamRecordLimit else { return nil }
        let record = BeamRecord(shooterID: ship.entityID, mountIndex: mountIndex, spec: spec,
                                targetShipID: targetShipID, targetShot: targetShot,
                                exitIndex: exitIndex ?? (mountIndex < ship.weapons.count ? ship.weapons[mountIndex].exitCursor : 0))
        // A1 (0x00427a90); never for a beam aimed at a shot.
        record.nonLethal = spec.disablesOnly
            || (targetShot == nil && originalAI.beamIsNonLethal(
                shooter: ship, target: ship.currentTargetID.flatMap { self.ship(id: $0) }))
        if !spec.loopSound || spec.isPointDefense {
            let visual = ActiveBeam(shooterID: ship.entityID, mountIndex: mountIndex, weaponID: spec.id,
                                    from: ship.position, to: ship.position, hit: false,
                                    continuous: false, life: .infinity,
                                    maxLife: Double(record.callsLeft + record.fadeCallsLeft) * OriginalClock.rawCallSeconds,
                                    width: spec.beamWidth, color: spec.beamColor,
                                    coronaColor: spec.coronaColor, coronaFalloff: spec.coronaFalloff)
            record.visual = visual
            activeBeams.append(visual)
        }
        beamRecords.append(record)
        runBeamRecord(record)
        return record
    }

    static let beamRecordLimit = 64

    private func stepBeamRecords(rawCalls: Int) {
        guard !beamRecords.isEmpty else { return }
        for _ in 0..<rawCalls {
            for record in beamRecords where record.callsLeft > 0 || record.fadeCallsLeft > 0 {
                if record.callsLeft > 0 { record.callsLeft -= 1 } else { record.fadeCallsLeft -= 1 }
                if record.callsLeft > 0 || record.fadeCallsLeft > 0 { runBeamRecord(record) }
            }
        }
        beamRecords.removeAll { record in
            let done = record.callsLeft <= 0 && record.fadeCallsLeft <= 0
            if done, let visual = record.visual { activeBeams.removeAll { $0 === visual } }
            return done
        }
    }

    /// Fading (`callsLeft == 0`) draws but doesn't hurt.
    private func runBeamRecord(_ record: BeamRecord) {
        guard let ship = ship(id: record.shooterID), ship.isAlive else {
            record.callsLeft = 0; record.fadeCallsLeft = 0; return
        }
        let spec = record.spec
        let origin = ship.muzzle(exitType: spec.exitType, index: record.exitIndex)
        var angle: Double
        if spec.guidance == .pointDefenseBeam {
            guard let shot = record.targetShot, shot.alive else {
                if let tid = record.targetShipID, let t = self.ship(id: tid), t.isAlive {
                    angle = OriginalMath.bearingRadians(from: origin, to: t.position)
                    return castAndHitBeam(record, ship: ship, origin: origin, angle: angle)
                }
                record.callsLeft = 0; record.fadeCallsLeft = 0; return
            }
            angle = OriginalMath.bearingRadians(from: origin, to: shot.position)
            record.visual?.from = origin
            record.visual?.to = shot.position
            record.visual?.hit = true
            guard record.callsLeft > 0 else { return }
            if shot.pdDurability < 1 {
                shot.alive = false
                events.append(.explosion(at: shot.position, radius: 10, soundID: nil, boomID: nil))
                record.callsLeft = 0
            } else {
                shot.pdDurability -= Int(spec.armorDamage + (spec.shieldDamage / 2).rounded(.down))
            }
            return
        }
        if spec.guidance == .beamTurret {
            guard let tid = record.targetShipID, let t = self.ship(id: tid), t.isAlive else {
                record.callsLeft = 0; record.fadeCallsLeft = 0; return
            }
            angle = OriginalMath.bearingRadians(from: origin, to: t.position)
        } else {
            angle = spriteFrameHeading(ship)
        }
        if spec.inaccuracyDegrees > 0 {
            angle += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
        }
        castAndHitBeam(record, ship: ship, origin: origin, angle: angle)
    }

    private func castAndHitBeam(_ record: BeamRecord, ship: Ship, origin: Vec2, angle: Double) {
        let spec = record.spec
        let dir = Vec2.heading(angle)
        let cast = beamCast(from: origin, dir: dir, range: spec.beamLength, ownerID: ship.entityID,
                            ownerGovt: ship.government, planetTypeOnly: spec.isPlanetTypeWeapon)
        let hit = cast.hitShip != nil || cast.hitAsteroid != nil || cast.hitStellar != nil
        if let visual = record.visual { visual.from = origin; visual.to = cast.end; visual.hit = hit }
        record.lastEnd = cast.end
        record.lastHit = hit
        guard record.callsLeft > 0 else { return }
        if let body = cast.hitStellar {
            applyStellarHit(body, shield: spec.shieldDamage, armor: spec.armorDamage, ownerID: ship.entityID)
        } else if let h = cast.hitShip {
            if spec.impact < 0, h.entityID != ship.entityID {
                applyBeamLock(owner: ship, victim: h, impact: spec.impact, hitPoint: cast.end)
            }
            applyHit(to: h, shield: spec.shieldDamage, armor: spec.armorDamage, ownerID: ship.entityID,
                     ionization: spec.ionization, ionizeColor: spec.ionizeColor,
                     piercing: spec.penetratesShields, weaponID: spec.id,
                     disablesOnly: record.nonLethal,
                     impact: spec.impact, impactFrom: origin, hitPoint: cast.end)
        } else if let rock = cast.hitAsteroid {
            applyAsteroidHit(rock, shield: spec.shieldDamage, armor: spec.armorDamage,
                             tenTimes: spec.tenTimesVersusAsteroids, shooterID: ship.entityID,
                             impact: spec.impact, from: origin)
        }
    }

    /// 0x0042f270
    private func spriteFrameHeading(_ ship: Ship) -> Double {
        let frames = max(1, ship.stats.rotationFrames)
        return Double(ship.spriteFrame % frames) * (2 * .pi / Double(frames))
    }

    /// 0x0042f270: ship centre within `w/2 + range` and `w × 10 / 32` degrees (w = 0.66 × sprite width; no wrap at north); ends 0.2 widths short. Ignores govt: spares own squad, escape pod, other planet-type class.
    func beamCast(from origin: Vec2, dir: Vec2, range: Double, ownerID: Int, ownerGovt: Int,
                  planetTypeOnly: Bool = false)
        -> (end: Vec2, hitShip: Ship?, hitAsteroid: Asteroid?, hitStellar: StellarBody?) {
        var bestT = range
        var hitShip: Ship?
        var hitAsteroid: Asteroid?
        var hitStellar: StellarBody?
        let shooter = ship(id: ownerID)
        let shooterInPlayerSquad = shooter.map { isPlayerFleetMember($0.entityID) } ?? false
        let beamDeg = Int((wholeDegrees(dir.angle) * 180 / .pi).rounded())
        var bestShipDist = Double.greatestFiniteMagnitude
        for other in allShips where other.entityID != ownerID && other.isAlive
            && other.shipTypeID != Ship.escapePodShipID && other.isPlanetTypeShip == planetTypeOnly {
            if let shooter {
                if other.brain?.leaderID == shooter.entityID { continue }
                if shooter.brain?.leaderID == other.entityID { continue }
                if shooterInPlayerSquad && isPlayerFleetMember(other.entityID) { continue }
                if other.isPlayerControlled, shooter.isPlayerControlled, !pvpAllowed { continue }
            }
            let w = (2 * other.radius * 0.66).rounded()
            let reach = w / 2 + range
            let rel = other.position - origin
            let d = rel.length
            guard d <= reach else { continue }
            let bearing = OriginalMath.bearing(from: origin, to: origin + rel)
            guard Double(abs(bearing - beamDeg)) <= (w * 10 / 32).rounded(.towardZero) else { continue }
            if d < bestShipDist { bestShipDist = d; hitShip = other }
        }
        if let h = hitShip { bestT = max(0, bestShipDist - 2 * h.radius * 0.2) }
        if !planetTypeOnly {
            for rock in asteroids where rock.isAlive {
                let rel = rock.position - origin
                let along = rel.dot(dir)
                guard along > 0, along <= range else { continue }
                let perp = (rel - dir * along).length
                if perp <= rock.radius + 4 && along < bestT {
                    bestT = along; hitAsteroid = rock; hitShip = nil; hitStellar = nil
                }
            }
        }
        // `wëap.Flags2` 0x0400
        if planetTypeOnly {
            for body in destroyableStellars {
                let rel = body.position - origin
                let along = rel.dot(dir)
                guard along > 0, along <= range else { continue }
                let perp = (rel - dir * along).length
                if perp <= body.radius + 4 && along < bestT {
                    bestT = along; hitStellar = body; hitShip = nil; hitAsteroid = nil
                }
            }
        }
        let anyHit = hitShip != nil || hitAsteroid != nil || hitStellar != nil
        let end = anyHit ? origin + dir * bestT : origin + dir * range
        return (end, hitShip, hitAsteroid, hitStellar)
    }

    private func spawnActiveBeam(for ship: Ship, mount: WeaponMount, mountIndex: Int, continuous: Bool) {
        guard !activeBeams.contains(where: { $0.shooterID == ship.entityID && $0.mountIndex == mountIndex }) else { return }
        let beam = ActiveBeam(shooterID: ship.entityID, mountIndex: mountIndex,
                              weaponID: mount.spec.id, from: ship.position, to: ship.position, hit: false,
                              continuous: continuous, life: .infinity,
                              width: mount.spec.beamWidth, color: mount.spec.beamColor,
                              coronaColor: mount.spec.coronaColor, coronaFalloff: mount.spec.coronaFalloff)
        activeBeams.append(beam)
        refreshBeam(beam)
    }

    private func removeActiveBeam(shooterID: Int, mountIndex: Int) {
        activeBeams.removeAll { $0.shooterID == shooterID && $0.mountIndex == mountIndex }
    }

    private func refreshBeam(_ beam: ActiveBeam) {
        guard let ship = ship(id: beam.shooterID), ship.isAlive,
              beam.mountIndex < ship.weapons.count else { return }
        let mount = ship.weapons[beam.mountIndex]
        let spec = mount.spec
        let origin = ship.muzzle(for: mount)
        // Same aim as `runBeamRecord`, without spread.
        let target: Ship? = ship.currentTargetID.flatMap { self.ship(id: $0) }.flatMap { $0.isAlive ? $0 : nil }
        let aim = spec.guidance == .beamTurret && target != nil
            ? OriginalMath.bearingRadians(from: origin, to: target!.position) : spriteFrameHeading(ship)
        let cast = beamCast(from: origin, dir: Vec2.heading(aim), range: spec.beamLength,
                            ownerID: ship.entityID, ownerGovt: ship.government,
                            planetTypeOnly: spec.isPlanetTypeWeapon)
        beam.from = origin
        beam.to = cast.end
        beam.hit = cast.hitShip != nil || cast.hitAsteroid != nil || cast.hitStellar != nil
    }

    private func refreshActiveBeams(_ dt: Double) {
        guard !activeBeams.isEmpty else { return }
        activeBeams.removeAll { beam in
            if beam.visualOnly { return false }   // co-op echo: left as-is, replaced by the next snapshot
            if beam.continuous {
                guard let ship = ship(id: beam.shooterID), ship.isAlive,
                      ship.activeBeamLoopMounts.contains(beam.mountIndex) else { return true }
                refreshBeam(beam)
                return false
            } else {
                beam.life -= dt
                return beam.life <= 0
            }
        }
    }

    /// WP-18: energy damage only (× 10 with Flags2 0x8000); breaks below zero. Nudge `impact / mass` px/tick (A7, 0x00436ff0), axes clamped ±2.
    func applyAsteroidHit(_ rock: Asteroid, shield: Double, armor: Double, tenTimes: Bool = false,
                          shooterID: Int, impact: Double = 0, from: Vec2? = nil, shotHeading: Double? = nil) {
        rock.hp -= shield * (tenTimes ? 10 : 1)
        if rock.hp < 0 {
            destroyAsteroid(rock, killerID: shooterID)
        } else if impact != 0, rock.mass > 0, let from {
            let heading = shotHeading.map(wholeDegrees) ?? OriginalMath.bearingRadians(from: from, to: rock.position)
            let dir = Vec2.heading(heading)
            let step = OriginalClock.perSecond(impact / rock.mass)
            let cap = OriginalClock.perSecond(2)
            func axis(_ capShare: Double, _ delta: Double, _ cur: Double) -> Double {
                if delta <= 0 || capShare <= 0 {
                    if delta < 0 && capShare < 0 { return capShare < cur ? cur + delta : cur }
                    return cur + delta
                }
                return cur < capShare ? cur + delta : cur
            }
            let v = Vec2(axis(dir.x * cap, dir.x * step, rock.velocity.x),
                         axis(dir.y * cap, dir.y * step, rock.velocity.y))
            rock.velocity = Vec2(max(-cap, min(cap, v.x)), max(-cap, min(cap, v.y)))
        }
    }

    /// A7 (0x00436ff0): only the player's blast splashes; not planet-type, player only if Flags 0x0100 clear.
    func splashFromAsteroidHit(_ p: Projectile) {
        if (galaxy?.game.weapon(p.weaponID)?.hitParticles.count ?? 0) > 0 {
            emit(.armorHit(at: p.position, weaponID: p.weaponID))
        }
        guard p.ownerID == Self.playerEntityID, p.blastRadius > 0, !p.flags.isPlanetTypeWeapon else { return }
        let r = p.blastRadius.rounded(.towardZero)
        for s in allShips where s.isAlive && !s.isPlanetTypeShip {
            if s.entityID == p.ownerID && p.flags.blastSparesPlayer { continue }
            guard abs(s.position.x - p.position.x) <= r, abs(s.position.y - p.position.y) <= r else { continue }
            applyHit(to: s, shield: p.baseShieldDamage, armor: p.baseArmorDamage, ownerID: p.ownerID,
                     ionization: p.ionization, ionizeColor: p.ionizeColor,
                     piercing: p.penetratesShields, weaponID: p.weaponID,
                     disablesOnly: p.nonLethal, impact: p.impact, impactFrom: p.position)
        }
    }


    /// 0x00435830, 0x00431530, 0x00437e20. Proximity `trunc(ProxRadius + 0.333 × width)` releases submunitions; contact doesn't. Neither before `ProxSafety`.
    private func stepProjectiles(_ dt: Double, rawCalls: Int) {
        var spawned: [Projectile] = []
        let ticks = dt * OriginalClock.ticksPerSecond
        for p in projectiles where p.alive {
            if p.visualOnly {
                if p.spinShots { advanceShotAnimation(p, rawCalls: rawCalls) }
                p.facing = p.velocity.angle
                p.position += p.velocity * dt
                p.life -= dt
                if p.life <= 0 { p.alive = false }
                continue
            }
            p.proxSafetyRemaining = max(0, p.proxSafetyRemaining - dt)
            p.ageTicks += ticks
            p.life -= dt
            // One point per `Decay` ticks, counted per raw call.
            if p.decayInterval > 0 {
                for _ in 0..<rawCalls {
                    p.decayTimer += OriginalClock.rawCallTickScale
                    if p.decayTimer > p.decayInterval { p.decayTimer = 0; p.decayPoints += 1 }
                }
            }
            p.shieldDamage = p.decayedShieldDamage
            p.armorDamage = p.decayedArmorDamage
            if p.life <= 0 {
                p.alive = false
                expire(p, spawned: &spawned)
                continue
            }
            // State 998: inert.
            if p.guidance == .guided, p.guidanceState == 0, let tid = p.targetID,
               ship(id: tid)?.isAlive != true {
                p.guidanceState = 998
                p.targetID = nil
            }
            stepGuidance(p, dt: dt, ticks: ticks, rawCalls: rawCalls)
            if p.spinShots { advanceShotAnimation(p, rawCalls: rawCalls) }
            // Sweep from here so fast shots don't tunnel.
            let prevPos = p.position
            p.stepOrigin = prevPos
            p.position += p.velocity * dt

            guard p.guidanceState != 998, p.proxSafetyRemaining <= 0 else { continue }

            if p.flags.isPlanetTypeWeapon,
               let body = destroyableStellarHit(from: prevPos, to: p.position, reach: p.proxRadius) {
                applyStellarHit(body, shield: p.shieldDamage, armor: p.armorDamage, ownerID: p.ownerID)
                p.alive = false
                explode(p, at: p.position)
                continue
            }

            // Mode 9 rounds are handled in `pointDefenseContacts`.

            var struck: Ship?
            var byProximity = false
            if p.proxRadius > 0 {
                // A8: whole-pixel per axis (0x00437e20).
                for other in allShips where other.isAlive && canShotHit(p, other) {
                    let fuse = (p.proxRadius + 0.333 * hullFrameWidth(other)).rounded(.towardZero)
                    let dx = other.position.x.rounded(.towardZero) - p.position.x.rounded(.towardZero)
                    let dy = other.position.y.rounded(.towardZero) - p.position.y.rounded(.towardZero)
                    if dx * dx + dy * dy <= fuse * fuse {
                        struck = other; byProximity = true; break
                    }
                }
            }
            if struck == nil, !p.isPointDefenseRound {
                if galaxy == nil {
                    for other in allShips where other.isAlive && canShotHit(p, other) {
                        if Self.segmentPointDistance(prevPos, p.position, other.position) <= other.radius {
                            struck = other; break
                        }
                    }
                } else {
                    struck = spriteContact(p, from: prevPos, rawCalls: rawCalls)
                }
            }
            if let h = struck {
                p.alive = false
                resolveHit(p, on: h, linkedShots: byProximity, spawned: &spawned)
                continue
            }

            // Seeker 0x0001 passes over asteroids.
            if !p.flags.passesOverAsteroids && !p.flags.isPlanetTypeWeapon {
                // A8: rock centre within ProxRadius per axis, no rock radius; `wëap` Flags2 0x0004 is never read.
                let prox = p.proxRadius.rounded(.towardZero)
                for rock in asteroids where rock.isAlive {
                    let dx = abs(rock.position.x - p.position.x).rounded(.towardZero)
                    let dy = abs(rock.position.y - p.position.y).rounded(.towardZero)
                    let fused = prox > 0 && dx * dx + dy * dy <= prox * prox
                    if fused || Self.segmentPointDistance(prevPos, p.position, rock.position) <= rock.radius {
                        splashFromAsteroidHit(p)
                        applyAsteroidHit(rock, shield: p.baseShieldDamage, armor: p.baseArmorDamage,
                                         tenTimes: p.flags.tenTimesVersusAsteroids, shooterID: p.ownerID,
                                         impact: p.impact, from: p.position, shotHeading: p.facing)
                        p.alive = false
                        explode(p, at: p.position)
                        break
                    }
                }
            }
        }
        pointDefenseContacts(rawCalls: rawCalls)
        projectiles.append(contentsOf: spawned.prefix(max(0, OriginalRendering.shotPoolSize - projectiles.count)))
        projectiles.removeAll { !$0.alive }
        asteroids.removeAll { !$0.isAlive }
    }

    /// WP-14 (0x00438630): PD sprite rect overlap with homing missiles each raw call, friend or foe. Missile loses `Mass + trunc(Energy / 2)`; impact at the round.
    func pointDefenseContacts(rawCalls: Int = 1) {
        guard rawCalls > 0,
              projectiles.contains(where: { $0.alive && $0.isPointDefenseRound }) else { return }
        let rounds = projectiles.filter {
            $0.isPointDefenseRound && !$0.visualOnly && $0.guidanceState != 998 && $0.proxSafetyRemaining <= 0
        }
        let marks = projectiles.filter { $0.guidance == .guided && !$0.visualOnly }
        guard !rounds.isEmpty, !marks.isEmpty else { return }
        func at(_ q: Projectile, _ f: Double) -> Vec2 { q.stepOrigin + (q.position - q.stepOrigin) * f }
        for call in 1...rawCalls {
            let f = Double(call) / Double(rawCalls)
            for p in rounds where p.alive {
                let pp = at(p, f)
                let (phx, phy) = shotHalfExtents(p)
                for m in marks where m.alive && m !== p {
                    let (mhx, mhy) = shotHalfExtents(m)
                    let d = pp - at(m, f)
                    guard abs(d.x) <= phx + mhx, abs(d.y) <= phy + mhy else { continue }
                    if m.pdDurability > 0 {
                        m.pdDurability -= Int(p.pointDefenseBite)
                    } else {
                        m.alive = false
                        events.append(.explosion(at: pp, radius: 10, soundID: nil, boomID: nil))
                    }
                    p.alive = false
                    break
                }
            }
        }
    }

    /// No sprite data or under 6 px counts as 6 × 6.
    func shotHalfExtents(_ p: Projectile) -> (Double, Double) {
        let minimum = 3.0
        guard let mask = p.graphicSpinID.flatMap({ galaxy?.shotCollisionMask(spinID: $0) }) else {
            return (minimum, minimum)
        }
        // Height takes the larger side (`SpriteContact.boundsOverlap`).
        let w = Double(mask.width), h = Double(max(mask.height, mask.width))
        return (max(minimum, w / 2), max(minimum, h / 2))
    }

    /// 0x00462390; diameter without sprite data.
    func hullFrameWidth(_ ship: Ship) -> Double {
        if let hull = galaxy?.hullCollisionMask(ship.shipTypeID) { return Double(hull.mask.width) }
        return 2 * ship.radius
    }

    /// 0x00435830: wraps, or holds with Flags2 0x0002; Flags2 0x0001 shows frame 0 during ProxSafety.
    func advanceShotAnimation(_ p: Projectile, rawCalls: Int) {
        guard let spin = p.graphicSpinID,
              let count = galaxy?.shotCollisionMask(spinID: spin)?.frameCount, count > 0 else { return }
        for _ in 0..<rawCalls {
            p.animElapsed += OriginalClock.rawCallTickScale
            if p.animFrameDelayTicks < 1 || p.animElapsed >= p.animFrameDelayTicks {
                p.animFrame += 1
                p.animElapsed = 0
            }
            if p.animFrame >= count { p.animFrame = p.animFlags2 & 0x0002 == 0 ? 0 : count - 1 }
            if p.animFlags2 & 0x0003 == 0x0003, p.proxSafetyRemaining > 0 { p.animFrame = 0 }
        }
    }

    func shotSpriteFrame(_ p: Projectile, frameCount: Int) -> Int {
        guard frameCount > 1 else { return 0 }
        if !p.spinShots { return SpriteFrames.headingFrame(degrees: p.headingDegrees, frames: frameCount) }
        if p.animFlags2 & 0x0001 != 0, p.proxSafetyRemaining > 0 { return 0 }
        return min(max(0, p.animFrame), frameCount - 1)
    }

    /// WP-17 (0x004374f0): tested per raw-call position, no sweep. Hull <= 32 px by circle (0x00475be0), else pixel overlap (0x00475c80).
    func spriteContact(_ p: Projectile, from prev: Vec2, rawCalls: Int) -> Ship? {
        let shotMask = p.graphicSpinID.flatMap { galaxy?.shotCollisionMask(spinID: $0) }
        let shotFrame = shotMask.map { shotSpriteFrame(p, frameCount: $0.frameCount) } ?? 0
        let calls = max(1, rawCalls)
        let travel = p.position - prev
        for k in 1...calls {
            let pos = k == calls ? p.position : prev + travel * (Double(k) / Double(calls))
            let shot = ContactSprite.shot(shotMask, frame: shotFrame, at: pos)
            for other in allShips where other.isAlive && canShotHit(p, other) {
                guard let hull = galaxy?.hullCollisionMask(other.shipTypeID) else {
                    if k == calls, Self.segmentPointDistance(prev, p.position, other.position) <= other.radius {
                        return other
                    }
                    continue
                }
                let ship = ContactSprite.hull(hull.mask, frame: hull.frame(angle: other.angle), at: other.position)
                guard SpriteContact.boundsOverlap(ship, shot) else { continue }
                if SpriteContact.shotTouchesShip(ship: ship, shot: shot) { return other }
            }
        }
        return nil
    }

    /// 0x00431530.
    /// - Homing (1): pure pursuit after 15 raw calls, `GuidedTurn × 0.1`°/tick without overshoot. Jammed (`jamScore > 100 - lock`) flies straight (Seeker 0x0010 turns away; 0x8000 turns on owner 1/500, or 1/1000 on cloak loss). 0x4000 drops targets within 250 px >45° off; 0x0002 asteroids steal lock 1/10.
    /// - 999: weaves on a 300-call phase. Rocket (6): `v = (95v + 5 × Speed) / 100` per call. Bomb (5): sprite turns 1° toward velocity.
    private func stepGuidance(_ p: Projectile, dt: Double, ticks: Double, rawCalls: Int) {
        func setHeading(_ deg: Double) {
            var d = deg.truncatingRemainder(dividingBy: 360)
            if d < 0 { d += 360 }
            p.headingDegrees = d
            p.facing = d * .pi / 180
        }
        func flyAtSpeed() { p.velocity = Vec2.heading(p.facing) * p.speed }
        func bearingDegrees(to point: Vec2) -> Double {
            (OriginalMath.bearingRadians(from: p.position, to: point) * 180 / .pi)
        }
        func delta(to target: Double) -> Double {
            var d = (target - p.headingDegrees.rounded(.down)).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            return d
        }
        switch p.guidance {
        case .guided:
            switch p.guidanceState {
            case 0:
                var turn = p.turnDegreesPerTick
                let target = p.targetID.flatMap { ship(id: $0) }
                let desired = target.map { bearingDegrees(to: $0.position) } ?? p.headingDegrees.rounded(.down)
                if p.ageTicks > 15 * OriginalClock.rawCallTickScale {
                    if let t = target {
                        let jam = jamScores(of: t)
                        if (0..<4).contains(where: { p.jamLocks[$0] > 0 && jam[$0] > 100 - p.jamLocks[$0] }) {
                            if turn > 0 { turn = p.turnsAwayIfJammed ? -turn : 0 }
                            if p.flags.mayAttackParentIfJammed, oneIn(500, rawCalls: rawCalls) {
                                retargetOwner(p)
                            }
                        }
                    }
                    if let t = p.targetID.flatMap({ ship(id: $0) }), let owner = ship(id: p.ownerID),
                       !canDetect(t, by: owner) {
                        turn = 0
                        if p.flags.mayAttackParentIfJammed, oneIn(1000, rawCalls: rawCalls) { retargetOwner(p) }
                    }
                    if p.flags.losesLockOffBoresight, let t = p.targetID.flatMap({ ship(id: $0) }) {
                        let rel = t.position - p.position
                        if abs(rel.x) < 250, abs(rel.y) < 250,
                           abs(angleDelta(from: p.facing, to: OriginalMath.bearingRadians(of: rel))) > 45 * .pi / 180 {
                            p.targetID = nil
                        }
                    }
                    let d = delta(to: desired)
                    if abs(turn) < abs(d) {
                        setHeading(p.headingDegrees + (d > 0 ? turn : -turn) * ticks)
                    }
                }
                flyAtSpeed()
                if p.flags.decoyedByAsteroids, oneIn(10, rawCalls: rawCalls),
                   let rock = asteroids.first(where: {
                       $0.isAlive && abs($0.position.x - p.position.x) < 200
                           && abs($0.position.y - p.position.y) < 200
                           && abs(delta(to: bearingDegrees(to: $0.position))) < 16
                   }) {
                    p.guidanceState = 1
                    p.decoyRock = rock
                    p.targetID = nil
                }
            case 999:
                if p.ageTicks > 15 {
                    for k in 0..<rawCalls {
                        let sign: Double = (rawCallCounter - rawCalls + 1 + k) % 300 < 150 ? -1 : 1
                        setHeading(p.headingDegrees + sign * p.turnDegreesPerTick)
                    }
                }
                flyAtSpeed()
                if p.flags.mayAttackParentIfJammed, oneIn(1000, rawCalls: rawCalls) {
                    retargetOwner(p)
                    p.guidanceState = 0
                }
            case 1:
                if let rock = p.decoyRock, rock.isAlive {
                    let desired = bearingDegrees(to: rock.position)
                    if p.ageTicks > 15 {
                        for _ in 0..<rawCalls {
                            let d = delta(to: desired)
                            if p.turnDegreesPerTick < abs(d) {
                                setHeading(p.headingDegrees + (d > 0 ? p.turnDegreesPerTick : -p.turnDegreesPerTick))
                            }
                        }
                    }
                } else {
                    p.decoyRock = nil
                }
                flyAtSpeed()
            default:
                break   // 998: inert, coasting on
            }
        case .rocket:
            let polar = Vec2.heading(p.facing) * p.speed
            for _ in 0..<rawCalls { p.velocity = (p.velocity * 95 + polar * 5) * 0.01 }
        case .freefallBomb:
            for _ in 0..<rawCalls {
                guard p.velocity.length > 0 else { break }
                let d = delta(to: bearingDegrees(to: p.position + p.velocity))
                if d != 0 { setHeading(p.headingDegrees + (d > 0 ? 1 : -1)) }
            }
        default:
            break
        }
    }

    private func oneIn(_ n: Int, rawCalls: Int) -> Bool {
        for _ in 0..<rawCalls where rng.range(n) == 0 { return true }
        return false
    }

    /// Seeker 0x8000
    private func retargetOwner(_ p: Projectile) {
        guard let owner = ship(id: p.ownerID), owner.isAlive else { return }
        p.targetID = owner.entityID
        p.turnedOnParent = true
    }

    /// 0x00464810: govt InhJam + jammer outfits, halved for NPC govt Flags 0x0080, 0 while disabled.
    func jamScores(of ship: Ship) -> [Int] {
        guard !ship.disabled else { return [0, 0, 0, 0] }
        let inherent = govtRes(ship.inherentJamGovt)?.jamming ?? []
        let halve = !ship.isPlayerControlled && (govtRes(ship.government)?.flags1 ?? 0) & 0x0080 != 0
        return (0..<4).map { ch in
            var v = (inherent.count > ch ? inherent[ch] : 0) + (ship.jamming.count > ch ? ship.jamming[ch] : 0)
            if halve { v = (v + (v < 0 ? 0 : 1)) >> 1 }
            return max(0, min(100, v))
        }
    }

    func govtRes(_ id: Int) -> GovtRes? {
        guard id >= 128 else { return nil }
        return diplomacy?.govt(id) ?? galaxy?.game.govt(id)
    }

    static func segmentPointDistance(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
        let ab = b - a
        let len2 = ab.x * ab.x + ab.y * ab.y
        guard len2 > 1e-9 else { return (c - a).length }
        var t = ((c - a).x * ab.x + (c - a).y * ab.y) / len2
        t = max(0, min(1, t))
        return (c - (a + ab * t)).length
    }

    /// 0x00437780: blast does full undecayed damage to others in `BlastRadius`, any govt; player spared only with Flags 0x0100. Ionization falls off `1 - d²/r²`.
    private func resolveHit(_ p: Projectile, on victim: Ship, linkedShots: Bool,
                            spawned: inout [Projectile]) {
        applyHit(to: victim, shield: p.shieldDamage, armor: p.armorDamage, ownerID: p.ownerID,
                 ionization: p.ionization, ionizeColor: p.ionizeColor,
                 piercing: p.penetratesShields, weaponID: p.weaponID,
                 disablesOnly: p.nonLethal || p.flags.disablesOnly,
                 impact: p.impact, impactFrom: p.position, hitPoint: p.position,
                 shotTargetID: .some(p.shotTargetID))
        blast(p, at: p.position, sparing: victim, expiry: false)
        explode(p, at: p.position)
        if linkedShots { spawnSubmunitions(p, at: p.position, spawned: &spawned) }
    }

    /// Submunitions unless Flags2 0x0020; blast only with Flags 0x8000 (WP-07, WP-08).
    private func expire(_ p: Projectile, spawned: inout [Projectile]) {
        if p.subsOnExpire { spawnSubmunitions(p, at: p.position, spawned: &spawned) }
        if p.expiryBlast || (p.detonateOnExpire && p.lifeTicks == 0 && p.blastRadius > 0) {
            blast(p, at: p.position, sparing: nil, expiry: true)
            explode(p, at: p.position)
        } else if p.explosionBoomID != nil {
            explode(p, at: p.position)
        }
    }

    /// Square, full damage. Expiry blasts skip planet-type ships.
    private func blast(_ p: Projectile, at pos: Vec2, sparing direct: Ship?, expiry: Bool) {
        guard p.blastRadius > 0 else { return }
        let r = p.blastRadius
        let ownerIsPlayer = ship(id: p.ownerID)?.isPlayerControlled == true
        for splash in allShips where splash.isAlive && splash !== direct {
            if splash.entityID == p.ownerID && (!ownerIsPlayer || p.flags.blastSparesPlayer) { continue }
            if ownerIsPlayer, splash.isPlayerControlled, splash.entityID != p.ownerID,
               !friendlyFireAllowed { continue }
            if expiry && splash.isPlanetTypeShip { continue }
            let d = splash.position - pos
            guard abs(d.x) <= r, abs(d.y) <= r else { continue }
            let falloff = max(0, 1 - (d.x * d.x + d.y * d.y) / (r * r))
            applyHit(to: splash, shield: p.baseShieldDamage, armor: p.baseArmorDamage,
                     ownerID: p.ownerID, ionization: p.ionization * falloff, ionizeColor: p.ionizeColor,
                     piercing: p.penetratesShields, weaponID: p.weaponID,
                     disablesOnly: p.nonLethal || p.flags.disablesOnly,
                     impact: p.impact, impactFrom: pos)
        }
    }

    private func explode(_ p: Projectile, at pos: Vec2) {
        guard p.blastRadius > 0 || p.explosionBoomID != nil else { return }
        let boomSound = p.explosionBoomID.flatMap { galaxy?.game.boom($0)?.soundID }
        let radius = p.blastRadius > 0 ? p.blastRadius : 12
        events.append(.explosion(at: pos, radius: max(8, radius), soundID: boomSound,
                                 boomID: p.explosionBoomID))
        if p.bigExplosion, p.blastRadius > 0 { events.append(.areaBlast(at: pos, blastRadius: Int(p.blastRadius))) }
    }

    /// 0x00420d30: positive `SubTheta` = `rand(2θ) - θ`, negative fans evenly. Flags2 0x0010 aims at nearest.
    private func spawnSubmunitions(_ p: Projectile, at pos: Vec2, spawned: inout [Projectile]) {
        guard let sub = p.submunition, sub.count > 0, p.subDepth <= sub.limit,
              let subSpec = galaxy?.weaponSpec(sub.weaponID) else { return }
        let theta = Int((sub.thetaRadians * 180 / .pi).rounded())
        for i in 0..<sub.count {
            var aim = wholeDegrees(p.facing)
            var subTarget = p.targetID
            // 0x00420d30: PD parents pass their target; falls back to parent's.
            if p.guidance != .pointDefense, sub.fireAtNearest {
                if let near = nearestHostile(to: pos, shot: p) ?? p.targetID.flatMap({ ship(id: $0) }) {
                    aim = OriginalMath.bearingRadians(from: pos, to: near.position)
                    subTarget = near.entityID
                }
            }
            if theta > 0 {
                aim += Double(rng.range(2 * theta) - theta) * .pi / 180
            } else if theta < 0, sub.count > 1 {
                let span = Double(-theta) * 2
                aim += (Double(theta) + span * Double(i) / Double(sub.count - 1)) * .pi / 180
            }
            let parentVelocity = subSpec.guidance == .rocket ? p.velocity : Vec2()
            let child = spawnProjectile(spec: subSpec, muzzle: pos, aim: aim,
                                        ownerID: p.ownerID, ownerGovt: p.ownerGovt,
                                        ownerVelocity: parentVelocity, targetID: subTarget,
                                        subDepth: p.subDepth + 1, shooter: ship(id: p.ownerID))
            if projectiles.last === child { projectiles.removeLast(); spawned.append(child) }
        }
    }

    /// 0x00426ef0: never owner, inert shot or pod. Homing hits only its target unless Flags2 0x0008. Spares squad, own govt, co-defenders. Turrets pass under-rated targets (WP-26). Planet-type weapons and ships only hit each other. Batteries hit only their target.
    func canShotHit(_ shot: Projectile, _ victim: Ship) -> Bool {
        guard victim.isAlive else { return false }
        if victim.entityID == shot.ownerID && !shot.turnedOnParent { return false }
        if shot.guidanceState == 998 || victim.shipTypeID == Ship.escapePodShipID { return false }
        if shot.guidance == .guided, !shot.hitsAnyShip, victim.entityID != shot.targetID { return false }
        if victim.isPlanetTypeShip != shot.flags.isPlanetTypeWeapon { return false }
        if shot.ownerID < 0 {
            if let tid = shot.targetID ?? shot.batteryTargetID, tid != victim.entityID { return false }
            return true
        }
        let owner = ship(id: shot.ownerID)
        // 0x00426ef0: miners (state 0x10) never hit ships.
        if let owner, !owner.isPlayerControlled,
           originalAI.record(for: owner.entityID)?.state == OriginalAIState.asteroid { return false }
        if victim.isPlayerControlled, owner?.isPlayerControlled == true, victim.entityID != shot.ownerID {
            return pvpAllowed
        }
        if let leader = shot.ownerLeaderID, victim.brain?.leaderID == leader { return false }
        // The player's govt slot is -1 in the original.
        if shot.ownerGovt >= 128, victim.government == shot.ownerGovt,
           owner?.isPlayerControlled != true { return false }
        if let stellar = owner?.spobDefenderOf, victim.spobDefenderOf == stellar { return false }
        if shot.turretRoll > 0, victim.turretRating < shot.turretRoll, !victim.disabled { return false }
        let ownerInPlayerSquad = isPlayerFleetMember(shot.ownerID)
        if ownerInPlayerSquad {
            if let lid = victim.brain?.leaderID, lid != World.playerEntityID,
               ship(id: lid)?.brain?.leaderID == World.playerEntityID { return false }
            if (govtRes(victim.government)?.flags1 ?? 0) & 0x0008 != 0 { return false }
            // Original quirk (0x00426ef0): an escort of a govt with 0x0040 hits nothing.
            if let owner, !owner.isPlayerControlled,
               (govtRes(owner.government)?.flags1 ?? 0) & 0x0040 != 0 { return false }
        }
        if !victim.isPlayer, (govtRes(victim.government)?.flags1 ?? 0) & 0x0040 != 0,
           isCreditedToPlayer(shot.ownerID) { return false }
        if !shot.turnedOnParent, let owner, squadRoot(of: owner) == squadRoot(of: victim) { return false }
        return true
    }

    func squadRoot(of ship: Ship) -> Int {
        var id = ship.entityID
        for _ in 0..<8 {
            guard let leader = self.ship(id: id)?.brain?.leaderID, leader != id else { return id }
            id = leader
        }
        return id
    }

    /// 0x004192d0. Player and direct escorts, except vs defense ships: disable costs `DisabPenalty` (also when skipped past), kill `KillPenalty` plus rating unless derelict.
    /// `nonLethal` stops armor at 1; impact 0 = no push.
    func applyHit(to ship: Ship, shield: Double, armor: Double, ownerID: Int,
                  ionization: Double = 0, ionizeColor: (r: Double, g: Double, b: Double)? = nil,
                  piercing: Bool = false, weaponID: Int = -1,
                  disablesOnly: Bool = false, impact: Double = 0, impactFrom: Vec2? = nil,
                  keepsAboveDisable: Bool = false, hitPoint: Vec2? = nil,
                  shotTargetID: Int?? = nil) {
        // Co-op mirrors take no damage; snapshots carry health.
        if ship.networkMirror {
            events.append(ship.shield > 0 && !piercing ? .shieldHit(at: hitPoint ?? ship.position, weaponID: weaponID)
                                                       : .armorHit(at: hitPoint ?? ship.position, weaponID: weaponID))
            return
        }
        var shield = shield, armor = armor
        // Difficulty enhancement; 1.0 is original.
        if ship.isPlayer, combatTuning.playerDamageScale != 1.0 {
            shield *= combatTuning.playerDamageScale
            armor  *= combatTuning.playerDamageScale
        }
        if !pvpDamageReal, ship.isPlayerControlled,
           let ownerShip = self.ship(id: ownerID), ownerShip.isPlayerControlled {
            shield = 0; armor = 0
        }
        if impact != 0, let from = impactFrom { applyKnockback(to: ship, impact: impact, from: from) }
        let wasDisabled = ship.disabled
        let wasAlive = ship.isAlive
        let hadShield = ship.shield > 0
        // A1 (0x004192d0): an NPC hitting its primary while boarding never destroys it.
        let nonLethal = disablesOnly
            || (ownerID > 0 && self.ship(id: ownerID).map {
                originalAI.hitIsNonLethal(attacker: $0, victimID: ship.entityID) } == true)
        ship.applyDamage(shield: shield, armor: armor, piercing: piercing, nonLethal: nonLethal)
        originalAI.noteHit(ship, attackerID: ownerID, shield: shield, armor: armor, world: self)
        // Death blasts never disable: armor reset to `max × 0.3333 + 1` (0.1 with Flags 0x0010).
        if keepsAboveDisable, !wasDisabled, ship.disabled, ship.isAlive {
            let fraction = ship.disableArmorFraction < Ship.standardDisableFraction ? 0.1 : 0.3333
            ship.armor = ship.maxArmor * fraction + 1
        }
        if !playerDeathReal, ship.isPlayerControlled, ship.armor < 1 { ship.armor = 1 }
        // Flag 0x0008 (OS-04)
        if ship.cloakEngaged, ship.cloakDropsOnDamage { ship.cloakEngaged = false }
        if ionization > 0, ship.ionizeMax > 0 {
            // WP-11: uncapped; intensity caps at 0.7.
            ship.ionCharge += ionization
            ship.ionizeColor = ionizeColor ?? ship.ionizeColor
        }
        // WP-24
        let at = hitPoint ?? ship.position
        events.append(hadShield && !piercing ? .shieldHit(at: at, weaponID: weaponID)
                                             : .armorHit(at: at, weaponID: weaponID))

        // Player-fleet hits provoke the victim against the whole fleet. `ShootPenalty` is ignored by the real game.
        if !isPlayerFleetMember(ship.entityID), isPlayerFleetMember(ownerID) {
            // Self-defense must not mark the victim's government provoked, or hostility cascades.
            let wasAlreadyFightingFleet = ship.brain?.provokedByPlayer == true
                || ship.currentTargetID.map(isPlayerFleetMember) == true
                || (diplomacy?.isHostileToPlayer(ship.government) ?? false)
            ship.brain?.provokedByPlayer = true
            if !wasAlreadyFightingFleet {
                if ship.government >= 128 { provokedGovernments.insert(ship.government) }
            }
            // AI-06 (0x004102e0): uses the shot's stored target (0x00437780); beams read it at hit (0x0042f270).
            let aimedAt = shotTargetID ?? player.currentTargetID
            if ownerID == World.playerEntityID, aimedAt == ship.entityID {
                propagateHostilityFromPlayerAttack(on: ship)
            }
        }
        // AI-07
        if ownerID == World.playerEntityID, let pid = ship.personID, ship.personFlags & 0x0001 != 0,
           !playerPersGrudges.contains(pid) {
            playerPersGrudges.insert(pid)
            events.append(.personGrudge(personID: pid))
        }
        if isPlayerFleetMember(ship.entityID), !isPlayerFleetMember(ownerID),
           let attacker = self.ship(id: ownerID) {
            attacker.brain?.provokedByPlayer = true
        }

        let credited = !ship.isPlayer && ship.spobDefenderOf == nil && isCreditedToPlayer(ownerID)
        if credited, !wasDisabled, ship.disabled {
            diplomacy?.recordDisable(of: ship.government, missionShip: ship.missionID != nil)
        }
        if !ship.isPlayerControlled, ship.spobDefenderOf == nil, let peer = self.ship(id: ownerID)?.remotePlayer?.peerID,
           !isDerelictGovernment(ship.government) {
            let killed = wasAlive && !ship.isAlive
            if killed || (!wasDisabled && ship.disabled && ship.isAlive) {
                remoteKillCredits.append(RemoteKillCredit(
                    peerID: peer, shipTypeID: ship.shipTypeID, government: ship.government,
                    missionID: ship.missionID, strength: Int(ship.combatStrength), disabled: !killed))
            }
        }
        if wasAlive, !ship.isAlive {
            ship.killedByPlayer = ownerID == World.playerEntityID
            ship.killCredited = credited && !isDerelictGovernment(ship.government)
            originalAI.escortsSawKill(of: ship, world: self)
            return
        }
        if !wasDisabled, ship.disabled { didBecomeDisabled(ship, ownerID: ownerID) }
    }

    func isCreditedToPlayer(_ ownerID: Int) -> Bool {
        ownerID == World.playerEntityID || ship(id: ownerID)?.brain?.leaderID == World.playerEntityID
    }

    /// `gövt` Flags 0x0800
    func isDerelictGovernment(_ govt: Int) -> Bool {
        govt >= 128 && galaxy?.game.govt(govt)?.startsDisabled == true
    }

    /// Player gets STR# 2002 #287, a 300-tick window and truncated armor.
    private func didBecomeDisabled(_ ship: Ship, ownerID: Int) {
        ship.wantsToDepart = false
        ship.currentTargetID = nil
        ship.brain?.targetID = nil
        clearTarget(ship.entityID)               // everyone stops shooting it
        stopAllBeamLoops(for: ship)               // a hulk doesn't fire — stop its beam loop
        if ship.isPlayer {
            ship.recentlyHitTicks = 300
            ship.armor = ship.armor.rounded(.down)
        }
        events.append(.shipDisabled(entityID: ship.entityID, at: ship.position))
        leaveWingWhenDisabled(ship)
        // MS-11: meets a disable goal, fails an escort. Board/rescue wait for boarding.
        if let mid = ship.missionID, let goal = ship.missionShipGoal,
           goal == .disable || goal == .escort {
            events.append(.missionShipGoalReached(missionID: mid, entityID: ship.entityID,
                                                   goal: goal, byPlayer: ownerID == 0))
        }
        Log.combat.notice("\(LogTag.ship(id: ship.entityID, name: ship.name)) disabled (armor below \(Int(ship.disableArmorFraction * 100))% of max) — now a drifting hulk")
    }

    /// 0x00428340: përs 1150 (slot 0x3fe) dies on `Rand(8) == 0`; others unless Flags 0x0002.
    static func persDiesWithShip(_ persID: Int, flags: Int, rng: inout NovaRandom) -> Bool {
        if persID == 1150 { return rng.range(8) == 0 }
        return flags & 0x0002 == 0
    }

    /// OS-10: latched for the session, so selling the outfit changes nothing.
    func latchPlayerOutfitGovernments() {
        let scramblers = player.iffScramblerClasses, inhibitors = player.reinforcementInhibitorClasses
        guard !scramblers.isEmpty || !inhibitors.isEmpty, let dip = diplomacy,
              latchedOutfitClasses != [scramblers, inhibitors] else { return }
        latchedOutfitClasses = [scramblers, inhibitors]
        dip.latches.latch(scramblerClasses: scramblers, inhibitorClasses: inhibitors,
                          govts: Array(dip.govts.values))
    }

    /// AI-06 (0x004102e0): warships/interceptors allied with the victim or nosy (0x0002) turn on the player. Xenophobic victims call only own govt. Derelict (0x0800) or ignored (0x0020) victims call nobody. No range limit.
    func propagateHostilityFromPlayerAttack(on victim: Ship) {
        guard let dip = diplomacy, victim.personID != 1151 else { return }
        let govts = dip.govts
        let victimGovt = victim.government
        let vg = govts[victimGovt]
        if vg?.startsDisabled == true || vg?.ignoredWhenAttacked == true { return }
        for responder in npcs where responder.entityID != victim.entityID && responder.isAlive {
            guard !responder.networkMirror,
                  let brain = responder.brain, brain.aiType.isWarship, brain.state != .attacking,
                  responder.personID != 1151, !isPlayerFleetMember(responder.entityID) else { continue }
            let rg = responder.government
            let nosy = govts[rg]?.nosy ?? false
            var eligible = true
            if rg != independentGovt, victimGovt != independentGovt {
                if GovtRelations.hostileOrXenophobic(rg, victimGovt, govts: govts) { continue }
                if vg?.xenophobic == true, rg != victimGovt { eligible = false }
                if dip.rankProtectedGovts.contains(rg) { eligible = false }
                if !GovtRelations.allied(rg, victimGovt, govts: govts), !nosy { eligible = false }
                if GovtRelations.allied(rg, player.government, govts: govts) { eligible = false }
            } else if rg != independentGovt {
                eligible = nosy
            } else if victimGovt != independentGovt {
                eligible = !(vg?.xenophobic ?? false)
            }
            guard eligible else { continue }
            brain.provokedByPlayer = true
            // State 4 on the attacker (0x004102e0).
            originalAI.joinAttack(responder, attackerID: World.playerEntityID)
        }
    }

    /// 0x004192d0: `impact / mass` px/tick, per axis to base top speed. None if massless, Flags 0x0400 or player jumping; tractor dropped within 50 px.
    func applyKnockback(to ship: Ship, impact: Double, from: Vec2) {
        guard ship.massTons > 0, !ship.isPlanetTypeShip, !(ship.isPlayer && playerJump != nil) else { return }
        // +0x50 > 0
        if (originalAI.record(for: ship.entityID)?.jumpTimer ?? 0) > 0 { return }
        let rel = ship.position - from
        if impact < 0, abs(rel.x) < 50 || abs(rel.y) < 50 { return }
        guard rel.x != 0 || rel.y != 0 else { return }
        let step = OriginalClock.perSecond(impact / ship.massTons)
        ship.addPolarVelocityWithClamp(heading: OriginalMath.bearingRadians(from: from, to: ship.position),
                                       step: step, max: ship.stats.maxSpeed)
        let cap = ship.isPlayerControlled && ship.afterburnerActive && !ship.inGravityPull
            ? ship.effectiveMaxSpeed * 1.8 : ship.effectiveMaxSpeed
        ship.velocity = Vec2(max(-cap, min(cap, ship.velocity.x)), max(-cap, min(cap, ship.velocity.y)))
    }

    // MARK: Beam lock

    /// 0x00433050: lapses 30 ticks after last hit; drags velocity by a quarter of ship slot 0's thrust for every ship (original bug).
    private func updateBeamLock(_ s: Ship, dt: Double) {
        guard let lockID = s.velocityMatchTargetID else { return }
        var target = Vec2()
        if lockID != s.entityID {
            guard let locker = ship(id: lockID), locker.isAlive, !locker.disabled else {
                s.velocityMatchTargetID = nil; s.beamLockTicksLeft = 0; return
            }
            target = locker.velocity
        }
        let ticks = dt * OriginalClock.ticksPerSecond
        s.beamLockTicksLeft -= ticks
        if s.beamLockTicksLeft <= 0 { s.velocityMatchTargetID = nil; return }
        if s.isPlayerControlled { return }
        let t = player.effectiveAcceleration / OriginalClock.ticksPerSecond * 0.25 * ticks
        func drag(_ v: Double, _ goal: Double) -> Double {
            if goal + t < v { return v - t }
            if v < goal - t { return v + t }
            return v
        }
        s.velocity = Vec2(drag(s.velocity.x, target.x), drag(s.velocity.y, target.y))
    }

    /// 0x0042f270: owner holds if 3/4 victim mass fits it, else the victim holds the owner.
    private func applyBeamLock(owner: Ship, victim: Ship, impact: Double, hitPoint: Vec2) {
        guard victim.massTons > 0, !victim.isPlanetTypeShip else { return }
        if victim.massTons * 0.75 <= owner.massTons {
            victim.velocityMatchTargetID = owner.entityID
            victim.beamLockTicksLeft = 30
        } else if owner.massTons > 0, !owner.isPlanetTypeShip {
            if owner.velocityMatchTargetID == nil { owner.velocityMatchTargetID = owner.entityID }
            owner.beamLockTicksLeft = 30
            // Sign oracle-checked (0x0043b670 / 0x0043b4a0); skipped within 50 px on both axes.
            let toVictim = victim.position - hitPoint
            if abs(toVictim.x) >= 50 || abs(toVictim.y) >= 50 {
                let step = OriginalClock.perSecond(-impact / owner.massTons)
                owner.addPolarVelocityWithClamp(heading: toVictim.angle, step: step, max: owner.stats.maxSpeed)
                let cap = owner.effectiveMaxSpeed
                owner.velocity = Vec2(max(-cap, min(cap, owner.velocity.x)), max(-cap, min(cap, owner.velocity.y)))
            }
        }
    }


    private func despawnDepartedAndDead(_ dt: Double) {
        var survivors: [Ship] = []
        var dyingCarriers: [Ship] = []
        defer { for carrier in dyingCarriers { dyingCarrierEscape(carrier) } }
        for npc in npcs {
            if !npc.isAlive {
                if npc.deathTimer == nil {
                    npc.deathTimer = 0
                    npc.velocity = Vec2()
                    // Reuses hulk rendering; safe since `isAlive` is false.
                    npc.disabled = true
                    if npc.killCredited, let dip = diplomacy {
                        dip.recordKill(of: npc.government, shipStrength: Int(npc.combatStrength),
                                       missionShip: npc.missionID != nil)
                    }
                    // UI-17: dead përs stay dead unless Flags 0x0002; 1150 one in eight.
                    if let pid = npc.personID, Self.persDiesWithShip(pid, flags: npc.personFlags, rng: &rng) {
                        events.append(.personDefeated(personID: pid))
                    }
                    if !npc.wreckOfPlayer {
                        events.append(.explosion(at: npc.position, radius: max(24, npc.radius * 1.5),
                                                 soundID: npc.explosionSoundID, boomID: npc.explosionBoomID))
                        events.append(.shipDying(entityID: npc.entityID, at: npc.position,
                                                 boomID: npc.explosionBoomID))
                    }
                    Log.combat.notice("\(LogTag.ship(id: npc.entityID, name: npc.name)) destroyed\(npc.killedByPlayer ? " by player" : "")")
                    if let mid = npc.missionID, let goal = npc.missionShipGoal,
                       goal == .destroy || goal == .chaseOff {
                        events.append(.missionShipGoalReached(missionID: mid, entityID: npc.entityID,
                                                              goal: goal, byPlayer: npc.killedByPlayer))
                    }
                    // MS-11 (0x00428340): other mission-ship deaths count as losses; aux ships don't.
                    if let mid = npc.missionID, let goal = npc.missionShipGoal,
                       goal != .destroy, goal != .chaseOff,
                       goal != .none || !npc.missionAuxiliary,
                       !npc.missionBoardingGoalReported {
                        events.append(.missionShipLost(missionID: mid, goal: goal))
                    }
                    Log.combat.debug("\(npc.name) [\(npc.entityID)] destroyed (shipTypeID=\(npc.shipTypeID))")
                    clearTarget(npc.entityID)
                    stopAllBeamLoops(for: npc)
                    survivors.append(npc)
                    continue
                }
                npc.deathTimer! += dt
                let timerTicks = npc.deathDelayTicks - npc.deathTimer! / OriginalClock.rawCallSeconds
                if dyingCarrierEscapeDue(npc, timerTicks: timerTicks) { dyingCarriers.append(npc) }
                if npc.deathTimer! < npc.deathSequenceDuration, !npc.diesInstantly {
                    survivors.append(npc)
                    continue
                }
                // WP-13
                deathBlast(of: npc)
                events.append(.shipDestroyed(entityID: npc.entityID, shipTypeID: npc.shipTypeID,
                                             at: npc.position))
                continue
            }
            if npc.wantsToLand, let sid = npc.landingSpob {
                events.append(.shipLanded(entityID: npc.entityID, spobID: sid, at: npc.position))
                clearTarget(npc.entityID)
                stopAllBeamLoops(for: npc)
                continue
            }
            if npc.wantsToDepart, npc.departsInPlace {
                if let gateID = npc.brain?.departViaGateID {
                    events.append(.shipDepartedViaGate(entityID: npc.entityID, gateSpobID: gateID, at: npc.position))
                } else {
                    events.append(.shipDeparted(entityID: npc.entityID, at: npc.position, heading: npc.angle))
                }
                clearTarget(npc.entityID)
                stopAllBeamLoops(for: npc)
                continue
            }
            if npc.wantsToDepart {
                let chasedOff: WorldEvent? = npc.missionShipGoal == .chaseOff
                    ? npc.missionID.map { .missionShipLost(missionID: $0, goal: .chaseOff) } : nil
                if let gateID = npc.brain?.departViaGateID,
                   let gate = systemContext.bodies.first(where: { $0.id == gateID }) {
                    let d = (npc.position - gate.position).length
                    if d <= gate.radius + 40 {
                        events.append(.shipDepartedViaGate(entityID: npc.entityID, gateSpobID: gateID,
                                                           at: npc.position))
                        if let chasedOff { events.append(chasedOff) }
                        clearTarget(npc.entityID)
                        stopAllBeamLoops(for: npc)
                        continue
                    }
                } else {
                    let d = (npc.position - systemContext.center).length
                    if d >= systemContext.jumpRadius {
                        events.append(.shipDeparted(entityID: npc.entityID, at: npc.position,
                                                    heading: npc.angle))
                        if let chasedOff { events.append(chasedOff) }
                        clearTarget(npc.entityID)
                        stopAllBeamLoops(for: npc)
                        continue
                    }
                }
            }
            survivors.append(npc)
        }
        npcs = survivors
        refreshRoster()
    }

    /// WP-13 (0x00428340): hulls >= 100 t hit ships within `trunc(mass × 0.075 + 50)` px per axis for `trunc(mass × 0.0375 + 25)` damage, impact 750. Non-lethal, can't disable.
    func deathBlast(of dying: Ship) {
        guard dying.massTons >= 100, !dying.isPlanetTypeShip else { return }
        let radius = (dying.massTons * 0.075 + 50).rounded(.down)
        let damage = (dying.massTons * 0.0375 + 25).rounded(.down)
        for other in allShips where other !== dying && other.isAlive {
            let d = other.position - dying.position
            guard abs(d.x) <= radius, abs(d.y) <= radius else { continue }
            applyHit(to: other, shield: damage, armor: damage, ownerID: dying.entityID,
                     disablesOnly: true, impact: 750, impactFrom: dying.position,
                     keepsAboveDisable: true)
        }
    }

    private func clearTarget(_ id: Int) {
        if player.currentTargetID == id { player.currentTargetID = nil }
        for s in npcs where s.currentTargetID == id {
            s.currentTargetID = nil
            s.brain?.targetID = nil
        }
    }

    // MARK: Player target-lock

    /// px; matches audio falloff range.
    public static let targetLockRange: Double = 3000

    /// The AI's own hostility test, broader than `Diplomacy.isHostileToPlayer`. Own escorts never.
    public func isEffectivelyHostileToPlayer(_ npc: Ship) -> Bool {
        guard !isPlayerFleetMember(npc.entityID) else { return false }
        // Mirror brains are dormant, so judge by government.
        guard let brain = npc.brain, !npc.networkMirror else {
            return diplomacy?.isHostileToPlayer(npc.government) == true
        }
        return brain.isHostile(npc, player, self)
    }

    /// Nearest includes disabled hulks (for boarding), hostile excludes them. Own fleet is never picked.
    @discardableResult
    public func selectNearestTarget(hostileOnly: Bool) -> Ship? {
        let candidates = npcs.filter { npc in
            npc.isAlive && canTarget(npc, by: player)
                && !isPlayerFleetMember(npc.entityID)
                && (!hostileOnly || (!npc.disabled && isEffectivelyHostileToPlayer(npc)))
        }
        guard let nearest = candidates.min(by: {
            ($0.position - player.position).length < ($1.position - player.position).length
        }), (nearest.position - player.position).length <= Self.targetLockRange else {
            return nil
        }
        player.currentTargetID = nearest.entityID
        events.append(.targetAcquired(entityID: nearest.entityID))
        return nearest
    }

    public func clearPlayerTarget() {
        player.currentTargetID = nil
    }


    public var playerEscorts: [Ship] {
        npcs.filter { $0.isAlive && $0.brain?.leaderID == Self.playerEntityID }
    }

    /// Follows the whole leader chain (a fighter's leader is its carrier), or own ships turn on each other.
    public func isPlayerFleetMember(_ entityID: Int) -> Bool {
        var id = entityID
        for _ in 0..<8 {
            if id == Self.playerEntityID { return true }
            guard let leader = ship(id: id)?.brain?.leaderID else { return false }
            id = leader
        }
        return false
    }

    public func isPlayerEscort(_ ship: Ship) -> Bool {
        !ship.isPlayer && isPlayerFleetMember(ship.entityID)
    }

    public func setPlayerEscortOrder(_ order: EscortOrder) {
        for npc in npcs where npc.isAlive && isPlayerEscort(npc) { npc.brain?.escortOrder = order }
        originalAI.commandPlayerEscorts(order, world: self)
    }

    public var playerEscortOrder: EscortOrder? {
        let orders = playerEscorts.compactMap { $0.brain?.escortOrder }
        guard let first = orders.first else { return nil }
        return orders.allSatisfy { $0 == first } ? first : nil
    }

    // MARK: Cloaking & sensors (oütf ModType 17/24/30; sÿst Interference)

    /// `pêrs` grudges (Flags 0x0001), synced by the host.
    public var playerPersGrudges: Set<Int> = []
    var latchedOutfitClasses: [Set<Int>] = []
    /// `ActiveOn` and not defeated.
    public var persSpawnEligible: (Int) -> Bool = { _ in true }

    /// `flët.AppearOn`. Defaults to false so gated fleets can't spoil the story before it's wired.
    public var fleetSpawnEligible: (Int) -> Bool = { _ in false }

    /// `shïp.AppearOn`. Defaults to true so düde spawns aren't thinned.
    public var shipSpawnEligible: (Int) -> Bool = { _ in true }
    /// 0x0045a3d0: mïsn Flags 0x0001 and ShipCount 1.
    public var missionBoardStandsDown: (Int) -> Bool = { _ in false }
    /// mïsn Flags 0x0008 (0x0045a3d0)
    public var missionBoardTransfersFuel: (Int) -> Bool = { _ in false }

    /// `sÿst.Interference`, 0-100.
    public var systemInterference: Int = 0
    /// `sÿst.Murk`, 0-100; negative hides the starfield. Visual only.
    public var systemMurk: Int = 0
    /// `sÿst.BkgndColor`, 0x00RRGGBB. Visual only.
    public var systemBackgroundColor = NovaColor(r: 0, g: 0, b: 0)

    /// OS-05: interference never shortens sensor range.
    public func effectiveSensorRange(_ base: Double, for observer: Ship) -> Double { base }

    /// Percent per radar refresh (max every 250 ms) of pure static (0x0045d030, 0x0046abb0; OS-05).
    public func radarStaticChance(for observer: Ship) -> Int {
        max(0, min(100, systemInterference - max(-100, min(100, observer.interferenceReduction))))
    }

    /// 0x0046c250: murk (negative = 0) plus ModType 28, clamped 0-100. Starfield hiding reads raw `systemMurk`.
    public func effectiveMurk(for observer: Ship) -> Int {
        max(0, min(100, max(systemMurk, 0) + observer.murkModifier))
    }

    /// 0x00464a90: cloaked ships show only within 200 px per axis to scanner bit 0x0002, or to their own escorts.
    public func canDetect(_ target: Ship, by observer: Ship) -> Bool {
        guard target.isEffectivelyCloaked else { return true }
        if observer.brain?.leaderID == target.entityID { return true }
        let d = target.position - observer.position
        return observer.cloakScannerFlags & 0x0002 != 0 && abs(d.x) < 200 && abs(d.y) < 200
    }

    /// OS-12: hull Flags2 0x0004 needs scanner bit 0x0004 to target.
    public func canTarget(_ target: Ship, by observer: Ship) -> Bool {
        guard canDetect(target, by: observer) else { return false }
        return target.hullFlags2 & 0x0004 == 0 || observer.cloakScannerFlags & 0x0004 != 0
    }

    private func formationKey(_ s: Ship) -> Int { s.brain?.leaderID ?? s.entityID }

    /// OS-04 (0x00428340; 0x00464db0, 0x00465090, 0x00467e80): fades 0.75 of 32 per tick (1.5 with hull Flags2 0x0001). Shield drain stops under a tick's worth; 0x0004 zeroes player shields every tick. Forced off when disabled, out of fuel, or jumping (unless Flags2 0x0400).
    private func stepCloak(_ dt: Double) {
        defer {
            if player.cloakEngaged != playerCloakWasEngaged {
                playerCloakWasEngaged = player.cloakEngaged
                emit(.playerCloakChanged(engaging: player.cloakEngaged))
            }
        }
        let ticks = dt * OriginalClock.ticksPerSecond
        for s in allShips where s.hasCloak {
            if s.cloakEngaged {
                let jumping = s.isPlayer && playerJump != nil && s.hullFlags2 & 0x0400 == 0
                if s.disabled || s.fuel <= 0 || jumping { s.cloakEngaged = false }
            }
            let rate = (s.hullFlags2 & 0x0001 != 0 ? 1.5 : 0.75) / 32 * ticks
            if s.cloakEngaged {
                if s.cloakDropsShields, s.isPlayer || s.cloakLevel == 0 { s.shield = 0 }
                s.cloakLevel = min(1, s.cloakLevel + rate)
                if s.cloakFuelPerSec > 0 { s.fuel = max(0, s.fuel - s.cloakFuelPerSec * dt) }
                let shieldDrain = s.cloakShieldPerSec * dt
                if shieldDrain > 0, s.shield >= shieldDrain { s.shield -= shieldDrain }
            } else if s.cloakLevel > 0 {
                s.cloakLevel = max(0, s.cloakLevel - rate)
            }
        }

        var groupCloak: [Int: Double] = [:]
        for s in allShips where s.hasCloak && s.cloakIsArea && s.cloakLevel > 0 {
            let key = formationKey(s)
            groupCloak[key] = max(groupCloak[key] ?? 0, s.cloakLevel)
        }
        for s in allShips {
            s.areaCloakLevel = groupCloak[formationKey(s)] ?? 0
        }
    }

    public func togglePlayerCloak() {
        guard player.hasCloak else { return }
        player.cloakEngaged.toggle()
    }

    // MARK: Fighter bays (wëap Guidance 99)

    /// 0x0040d9a0: launching needs a target.
    private func carrierTarget(_ carrier: Ship) -> Ship? {
        guard let tid = carrier.currentTargetID, let t = ship(id: tid), t.isAlive else { return nil }
        return t
    }

    /// OS-03: NPC bay cooldown is `Reload / mounted` (mounts, not fighters: a quirk). Docking within 75 px per axis; an empty bay re-arms to full Reload (0x00415ea0). Carrier death orphans fighters.
    private func updateFighterBays(_ dt: Double) {
        guard galaxy != nil else { return }   // fighters are spawned via the galaxy

        for carrier in allShips where !carrier.fighterBays.isEmpty && carrier.isAlive && !carrier.disabled {
            var nextFormationSlot = allShips.filter { $0.brain?.leaderID == carrier.entityID }.count
            for bay in carrier.fighterBays {
                bay.launchCooldown = max(0, bay.launchCooldown - dt)
                bay.deployed = bay.deployed.filter { ship(id: $0)?.carrierID == carrier.entityID }
            }
            if !carrier.isPlayer, carrierTarget(carrier) != nil,
               let bay = carrier.fighterBays.first(where: { $0.docked > 0 && $0.launchCooldown <= 0 }),
               let fighter = launchFighter(from: carrier, bay: bay, formationSlot: nextFormationSlot) {
                nextFormationSlot += 1
                bay.docked -= 1
                bay.deployed.insert(fighter.entityID)
                bay.launchCooldown = bayReload(carrier, bay) / Double(bayMounted(carrier, bay))
            }
            for bay in carrier.fighterBays {
                if let mount = carrier.weapons.first(where: { $0.spec.id == bay.spec.bayWeaponID }) {
                    mount.ammo = bay.docked
                }
            }
            if !carrier.isPlayer, carrierTarget(carrier) == nil {
                for bay in carrier.fighterBays {
                    for id in bay.deployed { ship(id: id)?.recallToCarrier = true }
                }
            }
        }

        var docked: Set<Int> = []
        for f in npcs where f.carrierID != nil && f.isAlive {
            guard let carrier = ship(id: f.carrierID!), carrier.isAlive else {
                f.carrierID = nil; f.recallToCarrier = false; f.brain?.leaderID = nil
                continue
            }
            // A disabled carrier keeps its wing but can't dock it.
            guard !carrier.disabled, f.recallToCarrier else { continue }
            let d = f.position - carrier.position
            guard abs(d.x) < 75, abs(d.y) < 75 else { continue }
            if let bay = carrier.fighterBays.first(where: { $0.deployed.contains(f.entityID) })
                ?? carrier.fighterBays.first(where: { $0.spec.fighterShipID == f.shipTypeID }) {
                bay.deployed.remove(f.entityID)
                if bay.docked == 0 { bay.launchCooldown = max(bay.launchCooldown, bayReload(carrier, bay)) }
                bay.docked += 1
            }
            docked.insert(f.entityID)
        }
        if !docked.isEmpty {
            for id in docked { clearTarget(id) }
            npcs.removeAll { docked.contains($0.entityID) }
        }
    }

    private func bayReload(_ carrier: Ship, _ bay: Ship.FighterBay) -> Double {
        Double(bay.spec.launchIntervalFrames) / OriginalClock.ticksPerSecond
    }
    private func bayMounted(_ carrier: Ship, _ bay: Ship.FighterBay) -> Int {
        max(1, carrier.weapons.first(where: { $0.spec.id == bay.spec.bayWeaponID })?.count ?? 1)
    }

    /// OS-03: unlike NPCs (0x0040d9a0), the player needs no target (0x00455150).
    private func launchPlayerBayFighter(from ship: Ship, mount: WeaponMount) {
        let spec = mount.spec
        guard let bay = ship.fighterBays.first(where: { $0.spec.bayWeaponID == spec.id }),
              bay.docked > 0 else { mount.logBlockedIfNeeded(for: ship); return }
        let slot = allShips.filter { $0.brain?.leaderID == ship.entityID }.count
        guard let fighter = launchFighter(from: ship, bay: bay, formationSlot: slot) else { return }
        bay.docked -= 1
        bay.deployed.insert(fighter.entityID)
        mount.ammo = bay.docked   // `bay.docked` stays the single source of truth
        mount.cooldown = spec.reloadSeconds / Double(max(1, mount.count))
        events.append(.weaponFired(shooterID: ship.entityID, at: ship.position, heading: ship.angle,
                                   soundID: spec.fireSoundID, weaponID: spec.id))
    }

    /// 0x0041e640 (AI-41, A3, A4): behavior-5 escort, starts at carrier velocity, heading ± Inaccuracy, plus bay `Speed / 100` px/tick. Takes the carrier's target unless the carrier is the player or target is in squad.
    @discardableResult
    func launchFighter(from carrier: Ship, bay: Ship.FighterBay, formationSlot: Int) -> Ship? {
        guard let galaxy else { return nil }
        // 0x004254b0: reserve of 8, so needs a free slot below 56 or fails silently.
        guard allShips.count < 64 - 8 else { return nil }
        let bayMount = carrier.weapons.first(where: { $0.spec.id == bay.spec.bayWeaponID })
        var heading = carrier.angle
        if let spec = bayMount?.spec, spec.inaccuracyDegrees > 0 {
            heading += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
        }
        guard let fighter = galaxy.makeLoadedShip(bay.spec.fighterShipID, government: carrier.government,
                                                  at: carrier.position, angle: heading,
                                                  includeDefaultItems: false, defaultItemCapabilities: true) else { return nil }
        fighter.applyCarriedFighterScale()
        let brain = fighter.brain ?? AIBrain(aiType: .interceptor, govt: carrier.government)
        fighter.brain = brain
        brain.leaderID = carrier.entityID
        brain.escortOrder = carrier.isPlayer ? (playerEscortOrder ?? .defensive)
                                             : (carrier.brain?.escortOrder ?? .defensive)
        brain.formationSlot = formationSlot
        brain.provokedByPlayer = carrier.isPlayer ? false : (carrier.brain?.provokedByPlayer ?? false)
        fighter.carrierID = carrier.entityID
        var target = carrier.isPlayer ? nil : carrierTarget(carrier)
        if let t = target, t.entityID == carrier.entityID || t.brain?.leaderID == carrier.entityID {
            target = nil
        }
        fighter.currentTargetID = target?.entityID
        brain.targetID = target?.entityID
        fighter.velocity = carrier.velocity
        fighter.addPolarVelocityWithClamp(heading: wholeDegrees(heading),
                                          step: bayMount?.spec.projectileSpeed ?? 0,
                                          max: fighter.effectiveMaxSpeed)
        _ = addNPC(fighter, arrival: .launch)
        // 0x00402810; coasts for the bay's Count (wëap +2).
        let rec = originalAI.ensureRecord(fighter, host: WorldAIHost(world: self, ai: originalAI))
        rec.primary = target?.entityID
        rec.maneuverTimer = Double(galaxy.game.weapon(bay.spec.bayWeaponID)?.duration ?? 0)
        originalAI.rollVoice(rec, hull: originalAI.hull(of: fighter, world: self),
                             host: WorldAIHost(world: self, ai: originalAI))
        originalAI.noteFighterLaunched(fighter, world: self)
        return fighter
    }

    public func playerRecallFighters() {
        for f in npcs where f.carrierID == World.playerEntityID {
            f.recallToCarrier = true
        }
    }


    public struct BoardingManifest {
        public let shipID: Int
        public let name: String
        public let credits: Int
        public let cargo: [(commodity: Int, tons: Int)]
        public let captureChance: Int?   // percent, nil = can't be captured
        public var grantedOutfits: [Int] = []
    }

    public func boardingManifest(for shipID: Int) -> BoardingManifest? {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled else { return nil }
        let cargo = rolledPlunderCargo(s).map { [$0] } ?? []
        return BoardingManifest(shipID: shipID, name: personName(s) ?? s.name,
                                credits: rolledPlunderCredits(s), cargo: cargo,
                                captureChance: captureChance(of: s),
                                grantedOutfits: rolledPlunderOutfits(s))
    }

    private func personName(_ s: Ship) -> String? {
        guard let pid = s.personID else { return nil }
        return galaxy?.game.pers(pid)?.name
    }

    private func rolledPlunderOutfits(_ s: Ship) -> [Int] {
        if s.plunderOutfits == nil {
            guard let pid = s.personID, let pers = galaxy?.game.pers(pid) else { s.plunderOutfits = []; return [] }
            let seed = UInt64(bitPattern: Int64(s.entityID &* 2_654_435_761)) ^ UInt64(bitPattern: Int64(pid &+ 1))
            s.plunderOutfits = galaxy?.game.personBoardingGrant(pers, seed: seed == 0 ? 1 : seed) ?? []
        }
        return s.plunderOutfits ?? []
    }

    public func takePlunderOutfits(from shipID: Int) -> [Int] {
        guard let s = ship(id: shipID) else { return [] }
        let loot = rolledPlunderOutfits(s)
        s.plunderOutfits = []
        return loot
    }

    /// 0x00484230 (EC-18): class Crew and Strength, plus a tenth (truncated per escort) of non-mission escorts with InherentAI > 2, plus marines.
    public var playerBoardingForce: (crew: Int, strength: Int) {
        var crew = player.crew
        var strength = classStrength(player)
        for e in playerEscorts where e.missionID == nil {
            if let eh = galaxy?.game.ship(e.shipTypeID), eh.inherentAI <= 2 { continue }
            strength = Int(Double(strength) + Double(classStrength(e)) * 0.1)
            crew = Int(Double(crew) + Double(e.crew) * 0.1)
        }
        return (crew + player.marineCrew, strength)
    }

    private func classStrength(_ s: Ship) -> Int {
        galaxy?.game.ship(s.shipTypeID)?.strength ?? Int(s.combatStrength)
    }

    public var playerBoardingCrew: Int { playerBoardingForce.crew }

    /// 0x00484230: `trunc(crew / (targetCrew × 10) × 100)` + marines bonus + 10 if player strength > 5 × target class; 1-75%. 0 for derelict govt or full wing. ±5 jitter is applied at the attempt.
    public func captureChance(of target: Ship) -> Int? {
        guard target.crew > 0 else { return nil }   // nothing to overpower
        let force = playerBoardingForce
        var odds = Int(Double(force.crew) / (Double(target.crew) * 10) * 100) + player.captureOddsBonus
        if classStrength(target) * 5 < force.strength { odds += 10 }
        odds = min(75, max(1, odds))
        if let g = diplomacy?.govt(target.government), g.flags1 & 0x0800 != 0 { return 0 }
        if !playerHasEscortRoom { return 0 }
        return odds
    }

    /// 0x00468920: fewer than six non-mission escorts.
    public var playerHasEscortRoom: Bool {
        playerEscorts.filter { $0.carrierID != Self.playerEntityID && $0.missionID == nil }.count < 6
    }

    // MARK: Disabled escorts (AI-38, AI-41)

    /// 0x004192d0: a disabled wing ship leaves at once (+0xc8de). Freighter escorts (InherentAI < 3) take their cargo share (0x00469810).
    func leaveWingWhenDisabled(_ ship: Ship) {
        guard !ship.isPlayerControlled, ship.missionID == nil, ship.spobDefenderOf == nil,
              let brain = ship.brain, brain.leaderID == Self.playerEntityID else { return }
        let inherent = galaxy?.game.ship(ship.shipTypeID)?.inherentAI ?? 0
        let fighter = ship.carrierID == Self.playerEntityID
        ship.formerWingRole = fighter ? .fighter : .escort
        brain.leaderID = nil
        brain.aiType = AIType(raw: inherent)
        if fighter {
            for bay in player.fighterBays { bay.deployed.remove(ship.entityID) }
            ship.carrierID = nil
            ship.recallToCarrier = false
            ship.removeCarriedFighterScale()
        }
        events.append(.escortLeftWingDisabled(entityID: ship.entityID, freighter: !fighter && inherent < 3))
        Log.combat.notice("\(LogTag.ship(id: ship.entityID, name: ship.name)) disabled — left the player's wing")
    }

    /// 0x00433050: rejoins with shields 0 (STR# 2002 #128 / #127). No wing-size check.
    func rejoinWing(_ ship: Ship) {
        guard let role = ship.formerWingRole else { return }
        ship.formerWingRole = nil
        ship.shield = 0
        ship.currentTargetID = nil
        switch role {
        case .fighter:
            let brain = ship.brain ?? AIBrain(aiType: .interceptor, govt: player.government)
            ship.brain = brain
            brain.leaderID = Self.playerEntityID
            brain.targetID = nil
            brain.escortOrder = playerEscortOrder ?? .defensive
            ship.carrierID = Self.playerEntityID
            player.fighterBays.first { $0.spec.fighterShipID == ship.shipTypeID }?.deployed.insert(ship.entityID)
            ship.applyCarriedFighterScale(keepingLevels: true)
        case .escort:
            recruitEscort(ship)
        }
        events.append(.escortRejoined(entityID: ship.entityID, fighter: role == .fighter))
    }

    /// 0x0045a3d0, non-mission non-përs: a former escort is repaired at `max/3 + 1` armor (`max/10 + 1` with Flags 0x0010) with its cargo; a former or carryable fighter goes into a bay (#128 / #129). nil = plunder.
    public enum BoardingRecovery: Equatable, Sendable {
        case escortRepaired(cargo: [Int: Int])
        case fighterRepaired
        case fighterCaptured
    }

    public func recoverOnBoarding(shipID: Int) -> BoardingRecovery? {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled,
              s.missionID == nil, s.personID == nil else { return nil }
        if s.formerWingRole == .escort, playerHasEscortRoom {
            s.formerWingRole = nil
            s.armor = s.maxArmor * (s.disableArmorFraction < Ship.standardDisableFraction ? 0.1 : 0.3333) + 1
            let cargo = s.cargo
            s.cargo = [:]
            recruitEscort(s)
            events.append(.escortRejoined(entityID: s.entityID, fighter: false))
            return .escortRepaired(cargo: cargo)
        }
        guard s.formerWingRole != .escort, let bay = playerBayWithRoom(for: s.shipTypeID) else { return nil }
        let captured = s.formerWingRole == nil
        s.formerWingRole = nil
        if bay.docked == 0 { bay.launchCooldown = max(bay.launchCooldown, Double(bay.spec.launchIntervalFrames) / OriginalClock.ticksPerSecond) }
        bay.docked += 1
        if let mount = player.weapons.first(where: { $0.spec.id == bay.spec.bayWeaponID }) { mount.ammo = bay.docked }
        clearTarget(s.entityID)
        npcs.removeAll { $0 === s }
        events.append(.fighterRecoveredToBay(entityID: s.entityID, captured: captured))
        return captured ? .fighterCaptured : .fighterRepaired
    }

    /// 0x004694a0: counts fighters in flight.
    func playerBayWithRoom(for shipTypeID: Int) -> Ship.FighterBay? {
        player.fighterBays.first { bay in
            guard bay.spec.fighterShipID == shipTypeID else { return false }
            let flying = npcs.filter { $0.isAlive && $0.carrierID == Self.playerEntityID
                && $0.shipTypeID == shipTypeID && $0.missionID == nil }.count
            return bay.docked + flying < bay.spec.capacity
        }
    }

    public enum MissionBoarding: Sendable { case plunder, board, noRoom }

    /// 0x0045a3d0. False = plunder instead.
    public func boardMissionShip(shipID: Int, as boarding: MissionBoarding) -> Bool {
        guard boarding != .plunder, let s = ship(id: shipID), s !== player,
              s.isAlive, s.disabled, let mid = s.missionID else { return false }

        if s.missionBoardingGoalReported || originalAI.isBoarded(shipID) {
            postCantBoard()
            return true
        }
        if boarding == .noRoom {
            events.append(.missionShipGoalReached(missionID: mid, entityID: shipID,
                                                  goal: s.missionShipGoal ?? .none, byPlayer: true))
            postCantBoard()
            return true
        }

        board(shipID: shipID)
        player.velocity = s.velocity
        originalAI.setBoarded(shipID, true)
        originalAI.clearShipsTargeting(s, in: self)
        return true
    }

    private var persOfferShipID: Int?

    public func canBoardPers(shipID: Int) -> Bool {
        guard ship(id: shipID)?.personID != nil, originalAI.isBoarded(shipID) else { return true }
        postCantBoard()
        return false
    }

    /// 0x0045a3d0: the offer replaces the plunder window.
    public func boardForPersOffer(shipID: Int) -> Bool {
        guard let s = ship(id: shipID), board(shipID: shipID) != nil else { return false }
        player.velocity = s.velocity
        persOfferShipID = shipID
        return true
    }

    public func finishPersOffer(accepted: Bool) {
        guard let id = persOfferShipID else { return }
        persOfferShipID = nil
        guard accepted, let s = ship(id: id) else { return }
        originalAI.setBoarded(id, true)
        originalAI.clearShipsTargeting(s, in: self)
    }

    private func postCantBoard() {
        guard let line = galaxy?.game.stringList(2002)?.string(at: 130) else { return }
        postOverlayMessage(line, frames: 0x168, beep: 153)
    }

    @discardableResult
    public func board(shipID: Int) -> BoardingManifest? {
        guard let manifest = boardingManifest(for: shipID), let s = ship(id: shipID) else { return nil }
        events.append(.shipBoarded(entityID: s.entityID, at: s.position))
        // Boarding itself is the crime (`BoardPenalty`); përs 1150 and 1151 are exempt (0x0045a3d0).
        if s.personID != 1150 && s.personID != 1151 {
            diplomacy?.recordBoard(of: s.government, missionShip: s.missionID != nil)
        }
        // Counts once per ship, including hulks that started disabled.
        if let mid = s.missionID, let goal = s.missionShipGoal,
           (goal == .board || goal == .rescue), !s.missionBoardingGoalReported {
            s.missionBoardingGoalReported = true
            if goal == .rescue { s.heldDisabled = false }
            // 0x0045a3d0: coasts 100 calls; attackers stand down (0x00415dc0).
            if missionBoardStandsDown(mid) {
                originalAI.setManeuverTimer(s, 100)
                originalAI.clearShipsTargeting(s, in: self)
                // 0x0045a3d0: STR# 2002 #126 or, with Flags 0x0008, #3. 0xfa raw calls, snd 154.
                if let list = galaxy?.game.stringList(2002) {
                    let line: String
                    if missionBoardTransfersFuel(mid) {
                        let shipClass = galaxy?.game.ship(s.shipTypeID)?.name ?? s.name
                        let name = playerShipName.isEmpty ? pilotName : playerShipName
                        line = "\(shipClass):  \(list.string(at: 3) ?? ""), \(name)."
                    } else {
                        line = list.string(at: 126) ?? ""
                    }
                    postOverlayMessage(line, frames: 0xfa, beep: 154)
                }
            }
            events.append(.missionShipGoalReached(missionID: mid, entityID: s.entityID,
                                                  goal: goal, byPlayer: true))
        }
        return manifest
    }

    /// EC-18: Booty 0x40 sets them at spawn; përs carry `bootyCredits(Credits, × 0.5)`, no floor.
    private func rolledPlunderCredits(_ s: Ship) -> Int {
        if s.plunderCredits < 0 {
            if let pid = s.personID, let pers = galaxy?.game.pers(pid) {
                s.plunderCredits = Self.bootyCredits(base: pers.credits, factor: 0.5, floorAt1000: false) { rng.range($0) }
            } else {
                s.plunderCredits = 0
            }
        }
        return s.plunderCredits
    }

    public func takePlunderCredits(from shipID: Int) -> Int {
        guard let s = ship(id: shipID) else { return 0 }
        let c = rolledPlunderCredits(s)
        s.plunderCredits = 0
        return c
    }

    /// 0x00484230 (EC-18): from düde Booty, not the hold. One commodity by `rand(7)` until a set bit (0x01-0x20), `rand(holds/2) + holds/2` tons. High-bits-only Booty hangs the original; here it gives nothing.
    private func rolledPlunderCargo(_ s: Ship) -> (commodity: Int, tons: Int)? {
        if let roll = s.plunderCargoRoll { return roll }
        var roll: (commodity: Int, tons: Int)?
        if s.dudeBooty & 0x3f != 0 {
            var commodity = rng.range(7)
            while commodity > 5 || s.dudeBooty & (1 << commodity) == 0 { commodity = rng.range(7) }
            let holds = galaxy?.game.ship(s.shipTypeID)?.cargoSpace ?? 0
            if holds >= 1 {
                let half = holds / 2
                let tons = rng.range(half) + half
                if tons >= 1 { roll = (commodity, tons) }
            }
        }
        s.plunderCargoRoll = .some(roll)
        return roll
    }

    /// The roll is spent even with no room (0x00482940).
    @discardableResult
    public func takePlunderCargo(from shipID: Int, room: Int? = nil) -> [(commodity: Int, tons: Int)] {
        guard let s = ship(id: shipID), let roll = rolledPlunderCargo(s) else { return [] }
        s.plunderCargoRoll = .some(nil)
        let move = min(roll.tons, room ?? player.cargoFree)
        guard move >= 1 else { return [] }
        player.cargo[roll.commodity, default: 0] += move
        return [(roll.commodity, move)]
    }

    /// `roll` 0-99; odds jittered ±5%. The caller decides escort or take command.
    public func attemptCapture(shipID: Int, roll: Int) -> (shipTypeID: Int, name: String)? {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled,
              let chance = captureChance(of: s), chance > 0 else { return nil }
        let effective = min(75, max(1, chance + 5 - rng.range(11)))
        guard roll <= effective else { return nil }
        events.append(.shipCaptured(entityID: s.entityID, shipTypeID: s.shipTypeID, at: s.position))
        Log.combat.notice("\(LogTag.ship(id: s.entityID, name: s.name)) captured (roll \(roll) < \(effective))")
        return (s.shipTypeID, personName(s) ?? s.name)
    }

    /// 0x00482940:426-530 (#10)
    public enum CaptureOutcome: Equatable {
        /// STR# 2002 #125
        case failed
        /// One success in ten (#113).
        case selfDestructs
        /// #124
        case noRoom
        /// Player hull has no crew to spare: joins without asking.
        case joinsAsEscort(shipTypeID: Int, name: String)
        /// DLOG 1018
        case offerChoice(shipTypeID: Int, name: String)
    }

    /// Original order: `Rand(100)`, `Rand(10) == 0` self-destruct, escort room, crew.
    public func resolveCapture(shipID: Int) -> CaptureOutcome {
        guard let cap = attemptCapture(shipID: shipID, roll: rng.range(100)) else { return .failed }
        if rng.range(10) == 0 { return .selfDestructs }
        guard playerHasEscortRoom else { return .noRoom }
        if player.crew < 1 { return .joinsAsEscort(shipTypeID: cap.shipTypeID, name: cap.name) }
        return .offerChoice(shipTypeID: cap.shipTypeID, name: cap.name)
    }

    /// STR# 2002 #119: class name plus three `Rand(9) + 1` digits.
    public func capturedShipDefaultName(shipTypeID: Int) -> String {
        let base = galaxy?.game.ship(shipTypeID)?.name ?? ""
        let digits = (0..<3).map { _ in String(rng.range(9) + 1) }.joined()
        return base + " " + digits
    }

    public func recruitCapturedEscort(shipID: Int) {
        guard let s = ship(id: shipID) else { return }
        recruitEscort(s)
        // +0xb9
        originalAI.setBoarded(s.entityID, true)
    }

    public func finishBoardingWithoutCapture(shipID: Int) {
        // The original only leaves the hulk drifting disabled (EC-18).
        _ = shipID
    }

    /// 0x00482940, 0x00422400 (#13, #2): no govt unless a mission ship, not a përs, attackers stand down.
    public func recruitEscort(_ ship: Ship) {
        let brain = ship.brain ?? AIBrain(aiType: .warship, govt: player.government)
        ship.brain = brain
        if ship.missionID == nil { ship.government = independentGovt }
        ship.personID = nil
        brain.leaderID = Self.playerEntityID
        brain.escortOrder = .defensive
        brain.provokedByPlayer = false
        brain.formationSlot = playerEscorts.filter { $0.entityID != ship.entityID }.count
        // 0x00482940. Disable derives from armor.
        if ship.disabled { ship.armor = ship.maxArmor * 0.5 }
        ship.disabled = false
        ship.currentTargetID = nil
        originalAI.adoptIntoPlayerWing(ship, world: self)
        Log.combat.notice("\(LogTag.ship(id: ship.entityID, name: ship.name)) recruited as escort")
    }

    /// 0x004853a0
    public func releaseFromPlayerCommand(_ ship: Ship, aiType: AIType) {
        guard let brain = ship.brain, brain.leaderID == Self.playerEntityID else { return }
        brain.leaderID = nil
        brain.aiType = aiType
        ship.currentTargetID = nil
        Log.combat.notice("\(LogTag.ship(id: ship.entityID, name: ship.name)) released from the player's command")
    }

    @discardableResult
    public func selectTarget(id: Int) -> Ship? {
        guard let ship = npcs.first(where: { $0.entityID == id }), ship.isAlive,
              canTarget(ship, by: player) else { return nil }
        player.currentTargetID = id
        events.append(.targetAcquired(entityID: id))
        return ship
    }

    /// One jump of fuel; armor raised to a floor, never lowered.
    public func deliverAssistance(from shipID: Int) {
        player.fuel = min(player.maxFuel, player.fuel + ShipFuel.perJump)
        let safeArmor = player.maxArmor * 0.4
        if player.armor < safeArmor { player.armor = safeArmor }
        events.append(.assistanceDelivered(entityID: shipID, refuel: false))
    }
}


extension Vec2 {
    /// 0 = up, clockwise.
    public var angle: Double { atan2(x, y) }
    public func dot(_ o: Vec2) -> Double { x * o.x + y * o.y }
}

/// Radians, -π…π.
public func angleDelta(from a: Double, to b: Double) -> Double {
    let twoPi = 2 * Double.pi
    var d = (b - a).truncatingRemainder(dividingBy: twoPi)
    if d > .pi { d -= twoPi }
    if d < -.pi { d += twoPi }
    return d
}
