import Foundation
import NovaSwiftKit

struct OriginalAIStellar {
    let id: Int
    /// +y up.
    let position: Vec2
    /// +y down, for the picker's literal `< 1000` test.
    let mapX: Int
    let mapY: Int
    /// `spöb` Flags 0x20.
    let uninhabited: Bool
    let hypergate: Bool
    let wormhole: Bool
    let government: Int
    var isGate: Bool { hypergate || wormhole }
}

struct OriginalAIHull {
    var flags = 0
    var flags2 = 0
    var flags3 = 0
    var mass = 0
    /// `shïp.Speed`
    var speed = 0
    var crew = 0
    var strength = 0
    var inherentAI = 1
    /// 0 fighter, 1 medium, 2 warship, 3 freighter.
    var escortClass = 0
    var inherentCombatGovt = -1
    var attributesGovt = -1
    var fuelCapacity = 0
}

/// Narrow seam between the original AI and the simulation.
protocol OriginalAIHost {
    var ships: [Ship] { get }
    var player: Ship { get }
    func ship(_ id: Int) -> Ship?
    func random(_ n: Int) -> Int
    /// 21 ms calls in this step.
    var rawCalls: Int { get }
    var stellars: [OriginalAIStellar] { get }
    func hull(of ship: Ship) -> OriginalAIHull
    func govt(_ id: Int) -> GovtRes?
    /// 0x0046bc90
    func areAllied(_ a: Int, _ b: Int) -> Bool
    /// 0x0046bdf0
    func areHostile(_ a: Int, _ b: Int) -> Bool
    /// 0x00464a90 minus the state-0x15 arm, which the AI applies itself.
    func canDetect(_ subject: Ship, by observer: Ship) -> Bool
    func rankForbidsAutoAttack(_ govt: Int) -> Bool
    func iffScrambled(_ govt: Int) -> Bool
    func reputationFlagsPlayer(govt: Int) -> Bool
    var playerReputationHere: Int { get }
    var systemGovernment: Int { get }
    /// AI-07
    func holdsGrudge(_ ship: Ship) -> Bool
    /// 0x00415c10: MassDmg > 0 without wëap Flags2 0x1000.
    func hasLethalWeapon(_ ship: Ship) -> Bool
    /// 0 all ready, 1 some ammo out, 2 nothing can fire.
    func ammoReadiness(_ ship: Ship) -> Int
    /// 0x0046cec0, px.
    func maxWeaponRange(_ ship: Ship) -> Double
    /// 0x00411600, bank -1: stock weapons' envelope.
    func withinStockWeaponRange(_ ship: Ship, of target: Ship) -> Bool
    /// `DAT_007353fe`, `DAT_00591a8c`
    var chatterIdle: Bool { get }
    /// 0x00426ce0
    func queueChatter(category: Int, govt: Int, voice: Int)
    /// The bank walk in 0x00410f20.
    func hasInterceptingGuidedBank(_ ship: Ship, against target: Ship) -> Bool
    /// wëap 0x81 range + 32.
    var escortProbeRange: Double { get }
    /// FL-04. Cue length in 60 Hz ticks.
    var jumpCueTicks60: Double { get }
    var timeScale: Double { get }
    func jumpMultiplier(_ ship: Ship) -> Double
    func canJump(_ ship: Ship) -> Bool
    /// 0x0046d080: skips the brake.
    func fastJump(_ ship: Ship) -> Bool
    var playerJumpTimer: Double { get }
    var playerCombatRating: Int { get }
    var classZeroStrength: Int { get }
    var playerInherentGovt: Int { get }
    /// `g_asteroid_states[0]`
    var firstAsteroid: (position: Vec2, velocity: Vec2)? { get }
    /// AI-31 (`DAT_0073548b`, 64 entries).
    var freeflightPositions: [Vec2] { get }
    func isMissionAttacker(_ ship: Ship) -> Bool
    /// `formationFlying` enhancement; reads `ControlIntent.thrust`.
    func fliesPortFormationModel(_ ship: Ship) -> Bool

    /// Degrees. 0x0043b740 leads only projectile banks.
    func leadBearingDeg(_ ship: Ship, target: Ship, bank: Int?) -> Double
    func reinforcementInbound(alliedWith govt: Int) -> Bool

    // Returns the forward bank armed, if any (AI-02).
    func steerFire(_ ship: Ship, _ fire: OriginalAIFire, intent: inout ControlIntent) -> Int?
    func scanPlayer(by ship: Ship)
    func board(_ victim: Ship, by ship: Ship)
    func depart(_ ship: Ship, viaGate gateID: Int?)
    func tryAssistanceEncounter(_ ship: Ship, odds: Double)
    func transferFuel(to ship: Ship, amount: Double)
    func repairAboveDisable(_ ship: Ship)
    /// Strength > 0 and still standing (0x0046e3c0).
    func stellarAttackable(_ id: Int) -> Bool
}

struct WorldAIHost: OriginalAIHost {
    unowned let world: World
    let ai: OriginalAI

    var ships: [Ship] { world.allShips }
    var player: Ship { world.player }
    func ship(_ id: Int) -> Ship? { world.ship(id: id) }
    func random(_ n: Int) -> Int { world.rng.range(n) }
    var rawCalls: Int { world.rawCallsThisStep }
    var stellars: [OriginalAIStellar] { ai.stellars(of: world) }
    func stellarAttackable(_ id: Int) -> Bool {
        guard let body = world.systemContext.bodies.first(where: { $0.id == id }), body.isDestroyable else { return false }
        return !world.stellarsDestroyedThisSession.contains(id) && (world.stellarArmor[id] ?? body.strength) >= 0
    }
    func hull(of ship: Ship) -> OriginalAIHull { ai.hull(of: ship, world: world) }
    func govt(_ id: Int) -> GovtRes? { id >= govtResourceBase ? world.diplomacy?.govt(id) : nil }

    func areAllied(_ a: Int, _ b: Int) -> Bool {
        if a == b { return true }
        guard let dip = world.diplomacy else { return false }
        return GovtRelations.allied(a, b, govts: dip.govts)
    }

    func areHostile(_ a: Int, _ b: Int) -> Bool {
        guard let dip = world.diplomacy else { return false }
        return GovtRelations.hostileOrXenophobic(a, b, govts: dip.govts)
    }

    func canDetect(_ subject: Ship, by observer: Ship) -> Bool { world.canDetect(subject, by: observer) }

    func rankForbidsAutoAttack(_ govt: Int) -> Bool {
        world.diplomacy?.rankProtectedGovts.contains(govt) ?? false
    }

    func iffScrambled(_ govt: Int) -> Bool {
        let scrambled = world.player.iffScramblerClasses
        guard !scrambled.isEmpty else { return false }
        if scrambled.contains(-1) { return true }
        guard let classes = self.govt(govt)?.classes else { return false }
        return !scrambled.isDisjoint(with: classes)
    }

    /// AI-05. The caller applies Flags 0x0040, rank privilege and IFF scrambler.
    func reputationFlagsPlayer(govt id: Int) -> Bool {
        guard govt(id) != nil else { return false }
        return world.diplomacy?.reputationLadderFlagsPlayer(id) ?? false
    }

    var playerReputationHere: Int { world.diplomacy?.reputationHere ?? 0 }
    var systemGovernment: Int { world.diplomacy?.currentSystemGovernment ?? world.systemContext.systemGovt }

    /// AI-07: only përs with Flags 0x0001 honour it.
    func holdsGrudge(_ ship: Ship) -> Bool {
        guard let pid = ship.personID, ship.personFlags & 0x0001 != 0 else { return false }
        return world.playerPersGrudges.contains(pid)
    }

    func hasLethalWeapon(_ ship: Ship) -> Bool { AIBrain.hasLethalWeapon(ship) }

    func ammoReadiness(_ ship: Ship) -> Int { world.ammoReadiness(ship) }

    func maxWeaponRange(_ ship: Ship) -> Double { Double(world.maxWeaponRange(ship)) }

    func withinStockWeaponRange(_ ship: Ship, of target: Ship) -> Bool {
        world.withinStockWeaponRange(ship, of: target)
    }

    var chatterIdle: Bool { world.combatChatterIdle }

    func queueChatter(category: Int, govt: Int, voice: Int) {
        world.queueCombatChatter(category: category, govt: govt, voice: voice)
    }

    func hasInterceptingGuidedBank(_ ship: Ship, against target: Ship) -> Bool {
        let d = target.position - ship.position
        let d2 = d.x * d.x + d.y * d.y
        return ship.weapons.contains { m in
            m.spec.guidance == .guided && m.ammo != 0 && m.cooldown <= 0
                && d2 * 0.95 <= m.spec.range * m.spec.range
        }
    }

    var escortProbeRange: Double { ai.escortProbeRange(world) }

    var jumpCueTicks60: Double { ai.jumpCueTicks60(world) }
    var timeScale: Double { world.timeScale }

    func jumpMultiplier(_ ship: Ship) -> Double {
        PlayerHyperjump.durationMultiplier(hullFlags: hull(of: ship).flags)
    }

    /// 0x00415b80: jump fuel and no tractor lock on another ship.
    func canJump(_ ship: Ship) -> Bool {
        ship.fuel >= ShipFuel.perJump
            && (ship.velocityMatchTargetID == nil || ship.velocityMatchTargetID == ship.entityID)
    }

    /// NPCs include DefaultItems (`ShipLoadout.instantJump`).
    func fastJump(_ ship: Ship) -> Bool { ship.instantJump || ship.hullFlags2 & 0x0020 != 0 }

    var playerJumpTimer: Double {
        guard let jump = world.playerJump else { return 0 }
        return jump.phase == .spinUp ? max(1, jump.timer) : 0
    }

    var playerCombatRating: Int { world.livePlayerCombatRating }
    var classZeroStrength: Int { world.classZeroStrength }

    var playerInherentGovt: Int { hull(of: world.player).inherentCombatGovt }

    var firstAsteroid: (position: Vec2, velocity: Vec2)? {
        world.asteroids.first.map { ($0.position, $0.velocity) }
    }

    var freeflightPositions: [Vec2] { world.freeflightObjects.map(\.position) }

    func isMissionAttacker(_ ship: Ship) -> Bool { ship.brain?.behaviorOverride == .attackPlayer }

    func fliesPortFormationModel(_ ship: Ship) -> Bool {
        !ship.inertialess && ship.fliesInertialess(world.tuning)
    }

    /// AI-02: one forward bank, guided > direct > unguided > general; turrets arm their own.
    func steerFire(_ ship: Ship, _ fire: OriginalAIFire, intent: inout ControlIntent) -> Int? {
        guard !fire.isEmpty else { return nil }
        let target = ship.currentTargetID.flatMap { world.ship(id: $0) }
        var forward: Int?
        if let target {
            if fire.contains(.guided) { forward = world.npcGuidedBank(for: ship, target: target) }
            if forward == nil, fire.contains(.direct) {
                forward = world.npcDirectFireBank(for: ship, target: target, allowGuided: false)
            }
        }
        if forward == nil, fire.contains(.unguided) { forward = world.npcUnguidedBank(for: ship, target: target) }
        if forward == nil, fire.contains(.general) { forward = world.npcGeneralBank(for: ship) }
        var mounts = Set([forward].compactMap { $0 })
        if fire.contains(.turret), let target, let turret = world.npcTurretBank(for: ship, target: target) {
            mounts.insert(turret)
        }
        guard !mounts.isEmpty else { return nil }
        intent.npcMounts = (intent.npcMounts ?? []).union(mounts)
        intent.firePrimary = true
        return forward
    }

    func leadBearingDeg(_ ship: Ship, target: Ship, bank: Int?) -> Double {
        let straight = OriginalAI.bearingDeg(ship.position, target.position)
        guard let bank, ship.weapons.indices.contains(bank) else { return straight }
        let spec = ship.weapons[bank].spec
        switch spec.guidance {
        case .unguided, .turret, .rocket, .frontQuadrant, .rearQuadrant, .pointDefense: break
        default: return straight
        }
        var deg = world.leadAngle(from: ship.position, shooterVel: ship.velocity, target: target, spec: spec)
            * 180 / .pi
        deg = deg.truncatingRemainder(dividingBy: 360)
        return deg < 0 ? deg + 360 : deg
    }

    func reinforcementInbound(alliedWith govt: Int) -> Bool {
        world.spawner?.reinforcementInbound(alliedWith: govt, world: world) ?? false
    }

    /// EC-15 (0x00401800). Findings and fines are run by the host on `.shipScanned`.
    func scanPlayer(by ship: Ship) {
        guard let g = govt(ship.government),
              Contraband.scanFires(smugglePenalty: g.smugglePenalty, rand100: { random(100) }) else { return }
        world.reportScan(scannerID: ship.entityID, targetID: World.playerEntityID, at: ship.position)
    }

    /// AI-29 (0x00412550)
    func board(_ victim: Ship, by ship: Ship) {
        world.npcBoard(victim, by: ship)
    }

    func depart(_ ship: Ship, viaGate gateID: Int?) {
        ship.wantsToDepart = true
        ship.departsInPlace = true
        ship.brain?.departViaGateID = gateID
    }

    /// AI-13 (0x00413610)
    func tryAssistanceEncounter(_ ship: Ship, odds: Double) {
        world.spawner?.requestAssistance(govt: ship.government, odds: odds, forced: false, world: world)
    }

    func transferFuel(to ship: Ship, amount: Double) { ship.fuel += amount }

    /// The original adds 1 armor at a time until not disabled, all in one frame.
    func repairAboveDisable(_ ship: Ship) {
        guard ship.isAlive, !ship.heldDisabled else { return }
        while ship.disabled { ship.armor += 1 }
    }
}
