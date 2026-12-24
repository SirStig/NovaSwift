import Foundation
import NovaSwiftKit

/// The original's NPC AI: supervisor picks `ai_state_code`, 0x00405590 maps it to a control mode, 0x00408150 applies controls, 0x00433050 integrates.
/// Shared fields are mirrored onto `AIBrain`. All rolls use the world RNG.
public final class OriginalAI {
    public private(set) var records: [Int: OriginalAIShipState] = [:]
    public var lastEscortOrderChanged = false
    private var hulls: [Int: OriginalAIHull] = [:]
    private var stellarCache: (ids: [Int], value: [OriginalAIStellar])?
    private var persFlagCache: [Int: Int] = [:]
    var strengthCache: [Int: Int] = [:]
    var pressingCache: [Int: Bool] = [:]
    /// `spaceflight_frame_counter`
    public private(set) var frame = 0
    public private(set) var clock60: Double = 0
    /// `DAT_007354c4`: order per escort category; -1 (startup) reads as Formation.
    public internal(set) var categoryCommand = [-1, -1, -1, -1] {
        didSet { if categoryCommand != oldValue { onCategoryCommandChanged?(categoryCommand) } }
    }
    public var onCategoryCommandChanged: (([Int]) -> Void)?
    public func restoreCategoryCommand(_ saved: [Int]) {
        guard saved.count == 4 else { return }
        let cb = onCategoryCommandChanged; onCategoryCommandChanged = nil
        categoryCommand = saved
        onCategoryCommandChanged = cb
    }

    public init() {}

    public func record(for entityID: Int) -> OriginalAIShipState? { records[entityID] }

    /// `+0xb9` boarded latch (0x00408150 mode 0x0f); the player has no AI record.
    var playerBoardedLatch = false

    func isBoarded(_ id: Int) -> Bool {
        id == World.playerEntityID ? playerBoardedLatch : (records[id]?.boarded ?? false)
    }

    func setBoarded(_ id: Int, _ value: Bool) {
        if id == World.playerEntityID { playerBoardedLatch = value } else { records[id]?.boarded = value }
    }


    func beginStep(_ world: World, dt: Double) {
        let host = WorldAIHost(world: world, ai: self)
        frame &+= 1
        // Jump timers follow the wall clock, which doesn't speed up with `timeScale`.
        clock60 += dt * 60 / max(world.timeScale, GameSpeedRules.minimumMultiplier)
        strengthCache.removeAll(keepingCapacity: true)
        pressingCache.removeAll(keepingCapacity: true)
        let live = Set(world.allShips.map(\.entityID))
        records = records.filter { live.contains($0.key) }
        hulls = hulls.filter { live.contains($0.key) }

        for event in world.events {
            switch event {
            case let .shipEmergedFromGate(id, gateID, _):
                if let ship = world.ship(id: id), ship.brain != nil {
                    enterGateEmergence(ensureRecord(ship, host: host), ship: ship, gateID: gateID, host: host)
                }
            default:
                break
            }
        }
        // AI-12: player escorts leaving the gate hold `Rand(20) + 15` ticks, not 60 (0x00457580).
        for (id, entry) in world.escortGateEmergences {
            guard let ship = world.ship(id: id), ship.brain != nil else { continue }
            let rec = ensureRecord(ship, host: host)
            enterGateEmergence(rec, ship: ship, gateID: entry.gateID, host: host)
            rec.maneuverTimer = entry.hold
        }
        world.escortGateEmergences.removeAll()

        for ship in world.npcs where ship.isAlive && ship.disabled && !ship.networkMirror {
            guard let rec = records[ship.entityID] else { continue }
            // 0x00401000: a crippled ship drops targets; a player escort stays in the wing.
            if ship.brain?.leaderID != World.playerEntityID { ship.brain?.leaderID = nil }
            rec.primary = nil
            rec.secondary = .none
            rec.hostility = 0
            rec.state = OriginalAIState.idle
            rec.mode = OriginalAIMode.idle
            mirror(rec, ship)
        }

        for ship in world.npcs where ship.brain != nil && ship.isAlive && !ship.networkMirror {
            _ = ensureRecord(ship, host: host)
        }
        tickCategoryCommands(host)
        tickLeaderFlags(host)
        for leader in host.ships where leader.isPlayer || (records[leader.entityID]?.isSquadLeader ?? false) {
            updateEscortFormations(leader: leader, host: host)
        }
        for ship in world.npcs where ship.isAlive {
            guard let rec = records[ship.entityID] else { continue }
            rec.odds = combatOdds(ship, host: host)
        }
    }

    func think(ship: Ship, world: World, dt: Double) -> ControlIntent {
        let host = WorldAIHost(world: world, ai: self)
        let rec = ensureRecord(ship, host: host)
        bridgeOutsideWrites(rec, ship: ship, host: host)
        let ticks = dt * OriginalClock.ticksPerSecond
        rec.fire = []
        update(rec, ship: ship, host: host, ticks: ticks)
        var intent = integrate(rec, ship: ship, host: host, ticks: ticks)
        // Mirror first so the selectors and `fireWeapons` see this frame's target.
        mirror(rec, ship)
        if let bank = host.steerFire(ship, rec.fire, intent: &intent) { rec.activeBank = bank }
        return intent
    }

    // MARK: Dispatcher (Ship_UpdateShipAI 0x00401000)

    /// `DAT_00591184`: 1 at frame scale <= 1.0, 2 to 1.3, 4 to 1.7, 8 above.
    static func updatePeriod(averageScale: Double) -> Int {
        if averageScale <= 1.0 { return 1 }
        if averageScale <= 1.3 { return 2 }
        if averageScale <= 1.7 { return 4 }
        return 8
    }

    /// 0x00401242: only busy ships skip, outside their phase.
    static func throttles(state: Int, mode: Int, frame: Int, instance: Int, period: Int) -> Bool {
        guard period > 1 else { return false }
        if [0x00, 0x0f, 0x11, 0x14].contains(mode) { return false }
        if [0x00, 0x08, 0x09, 0x0f, 0x12].contains(state) { return false }
        return frame % period != instance % period
    }

    func update(_ rec: OriginalAIShipState, ship: Ship, host: OriginalAIHost, ticks: Double) {
        if rec.maneuverTimer <= 0 { updateCloak(rec, ship: ship, host: host) }

        let arrivalSentinel = rec.jumpTimer < -900
        let entryMode = rec.mode
        let jumpControl = entryMode == OriginalAIMode.jumpSpinUp || entryMode == OriginalAIMode.squadJumpHold
        var ordinary = false
        var skipHeavy = false

        if arrivalSentinel {
            rec.state = OriginalAIState.arrival
            rec.mode = OriginalAIMode.arrivalSlowdown
            ship.fold.unfoldIfIdle()   // 0x00401000: unfold while the jump-in slows down
        } else if jumpControl {
            ship.fold.foldForJump()    // 0x00401000: a folding hull folds in control mode 4 / 0x0d
            if rec.state == OriginalAIState.squadJump, let leaderID = leader(of: ship) {
                if leaderID == World.playerEntityID {
                    if host.player.disabled { abortSquadJump(rec) }
                } else if rec.jumpTimer <= 1, let leaderShip = host.ship(leaderID),
                          !leaderShip.disabled, records[leaderID]?.state == OriginalAIState.attack {
                    abortSquadJump(rec)
                }
            }
        } else {
            ordinary = true
            if rec.state == OriginalAIState.arrival { rec.state = OriginalAIState.idle }
            if rec.isSquadLeader, frame % 8 == (ship.entityID % 64) >> 3 {
                issueEscortOrders(rec, ship: ship, host: host)
            }
            if rec.state == OriginalAIState.disengaged {
                // About 1/100 per tick back to idle.
                let n = ticks > 0 ? Int(100 / ticks) : 100
                if host.random(n) == 0 {
                    rec.state = OriginalAIState.idle
                } else {
                    skipHeavy = true
                }
            } else if Self.throttles(state: rec.state, mode: rec.mode, frame: frame, instance: ship.entityID,
                                     period: Self.updatePeriod(averageScale: ticks)) {
                skipHeavy = true
            }
        }

        if !skipHeavy {
            if ordinary && rec.state != OriginalAIState.gateEmerge {
                if !swarmMateStillValid(rec, ship: ship, host: host) { findSwarmMate(rec, ship: ship, host: host) }
                runSupervisor(rec, ship: ship, host: host)
            }
            updateState(rec, ship: ship, host: host, ticks: ticks)
        }
        // 0x00401000
        if ordinary, rec.maneuverTimer <= 0, rec.state != OriginalAIState.travel { ship.fold.unfoldIfIdle() }
        applyControls(rec, ship: ship, host: host, ticks: ticks)
    }

    private func abortSquadJump(_ rec: OriginalAIShipState) {
        rec.standDown()
        rec.jumpTimer = 0
    }

    func runSupervisor(_ rec: OriginalAIShipState, ship: Ship, host: OriginalAIHost) {
        let hull = host.hull(of: ship)
        if ship.missionID != nil, ship.brain?.behaviorOverride == .attackStellars {
            stellarAttackDirective(rec, ship: ship, host: host)
        } else if rec.defenseHome != nil {
            defenseFleet(rec, ship: ship, host: host)
        } else if hull.flags3 & 0x0003 != 0, leader(of: ship) == nil {
            asteroidMiner(rec, ship: ship, host: host)
        } else {
            switch rec.behavior {
            case 1: wimpyTrader(rec, ship: ship, host: host)
            case 2: braveTrader(rec, ship: ship, host: host)
            case 3:
                if let g = host.govt(ship.government), g.flags1 & 0x1000 != 0 {
                    plunderer(rec, ship: ship, host: host)
                } else {
                    warship(rec, ship: ship, host: host)
                }
            case 4: interceptor(rec, ship: ship, host: host)
            case 5...: escortSupervisor(rec, ship: ship, host: host)
            default: break
            }
        }
    }

    /// 0x004053c0 (ShipBehav 2): attack the first hostile/xenophobic destroyable stellar with a non-beam planet-type weapon (state 0x12); else fly as warship.
    func stellarAttackDirective(_ rec: OriginalAIShipState, ship: Ship, host: OriginalAIHost) {
        guard !ship.disabled, ship.isAlive, rec.state != OriginalAIState.yield else { return }
        let target = host.stellars.first { s in
            host.stellarAttackable(s.id) && host.areHostile(s.government, ship.government)
        }
        let weapon = ship.weapons.contains { mount in
            let g = mount.spec.guidance.rawValue
            return mount.spec.isPlanetTypeWeapon && !mount.spec.isBeam && mount.count > 0 && mount.ready
                && g != WeaponGuidance.beam.rawValue && g != WeaponGuidance.beamTurret.rawValue && g < 8
        }
        if let target, weapon {
            rec.primary = nil
            rec.secondary = .stellar(target.id)
            rec.state = OriginalAIState.stellarAttack
            return
        }
        if rec.state == OriginalAIState.stellarAttack {
            rec.primary = nil
            rec.secondary = .none
            rec.state = OriginalAIState.idle
            rec.mode = OriginalAIMode.idle
        }
        warship(rec, ship: ship, host: host)
    }


    func ensureRecord(_ ship: Ship, host: OriginalAIHost) -> OriginalAIShipState {
        if let rec = records[ship.entityID] { return rec }
        let behavior = Self.initialBehavior(ship, hull: host.hull(of: ship))
        // Cadence is seeded at spawn (0x0041bf32 / 0x00422400); brainless ships get the dude roll here.
        let cadence: Int
        if let brain = ship.brain {
            cadence = brain.personAggression.map(AIBrain.cadence(forAggress:)) ?? brain.cadence
        } else {
            cadence = behavior >= 5 ? 2 : host.random(3) ^ 2
        }
        let rec = OriginalAIShipState(entityID: ship.entityID, behavior: behavior, cadence: cadence)
        rec.defenseHome = ship.spobDefenderOf
        rec.afterburnerLatch = canUseAfterburner(ship, host: host)
        records[ship.entityID] = rec
        if ship.entryOverspeed > 0 { enterArrival(rec, ship: ship, host: host) }
        return rec
    }

    static func initialBehavior(_ ship: Ship, hull: OriginalAIHull) -> Int {
        if ship.carrierID != nil { return 5 }
        if ship.brain?.leaderID != nil { return 6 }
        let raw = ship.brain?.aiType.rawValue ?? 0
        if (1...4).contains(raw) { return raw }
        return (1...4).contains(hull.inherentAI) ? hull.inherentAI : 1
    }

    /// 0x0046b260, rolled once at spawn.
    func canUseAfterburner(_ ship: Ship, host: OriginalAIHost) -> Bool {
        if records.contains(where: { $0.key != ship.entityID && $0.value.swarmMate == ship.entityID }) { return false }
        let hull = host.hull(of: ship)
        if hull.flags & 0x0400 != 0 { return false }
        if let pid = ship.personID, let world = (host as? WorldAIHost)?.world,
           persFlags(pid, world: world) & 0x0002 != 0 {
            return true
        }
        if hull.flags & 0x0040 != 0 { return true }
        if hull.flags & 0x0020 != 0 {
            let roll = host.random(0x540)
            return roll + 0x100 <= host.playerCombatRating / max(1, host.classZeroStrength)
        }
        return false
    }

    func hull(of ship: Ship, world: World) -> OriginalAIHull {
        if let h = hulls[ship.entityID] { return h }
        var h = OriginalAIHull()
        h.flags = ship.hullFlags
        h.flags2 = ship.hullFlags2
        h.mass = Int(ship.massTons)
        h.speed = Int(ship.stats.maxSpeed / FlightTuning.original.speedScale)
        h.crew = ship.crew
        h.strength = Int(ship.combatStrength)
        if let res = world.galaxy?.game.ship(ship.shipTypeID) {
            h.flags = Int(res.flags)
            h.flags2 = Int(res.flags2)
            h.flags3 = Int(res.flags3)
            h.mass = res.mass
            h.speed = res.speed
            h.crew = res.crew
            h.strength = res.strength
            h.inherentAI = res.inherentAI
            h.escortClass = res.escortClass
            h.inherentCombatGovt = res.inherentCombatGovt
            h.attributesGovt = res.inherentAttributesGovt
            h.fuelCapacity = res.fuelCapacity
        } else {
            h.inherentAI = ship.brain?.aiType.rawValue ?? 1
            h.escortClass = h.inherentAI < 3 ? 3 : h.mass < 50 ? 0 : h.mass < 200 ? 1 : 2
        }
        hulls[ship.entityID] = h
        return h
    }

    func stellars(of world: World) -> [OriginalAIStellar] {
        let ids = world.systemContext.bodies.map(\.id)
        if let cache = stellarCache, cache.ids == ids { return cache.value }
        let value = world.systemContext.bodies.map { body -> OriginalAIStellar in
            let spob = world.galaxy?.game.spob(body.id)
            return OriginalAIStellar(
                id: body.id, position: body.position,
                mapX: Int(body.position.x.rounded()), mapY: Int((-body.position.y).rounded()),
                uninhabited: spob.map { $0.isUninhabited } ?? !body.canLand,
                hypergate: body.isHypergate, wormhole: body.isWormhole, government: body.government)
        }
        stellarCache = (ids, value)
        return value
    }

    private var cachedProbe: Double?

    /// FL-04: always 350 ticks, whatever snd 128 a plug-in ships.
    func jumpCueTicks60(_ world: World) -> Double { PlayerHyperjump.defaultCueTicks60 }

    /// Bank 1 (wëap 0x81) via 0x00411600: `BeamLength + 32` or `trunc(range + 32)`.
    func escortProbeRange(_ world: World) -> Double {
        if let p = cachedProbe { return p }
        var p = 382.0
        if let spec = world.galaxy?.weaponSpec(0x81) {
            p = spec.guidance == .beam || spec.guidance == .beamTurret
                ? spec.beamLength + 32 : (spec.range + 32).rounded(.towardZero)
        }
        cachedProbe = p
        return p
    }

    func persFlags(_ id: Int, world: World) -> Int {
        if let f = persFlagCache[id] { return f }
        let f = Int(world.galaxy?.game.pers(id)?.flags ?? 0)
        persFlagCache[id] = f
        return f
    }


    /// 0x00410e20: on the entry radius facing centre, state 8 (sentinel -999) slides at 50 px/tick easing by 1.165 per tick (mode 0x0a).
    func enterArrival(_ rec: OriginalAIShipState, ship: Ship, host: OriginalAIHost) {
        rec.state = OriginalAIState.arrival
        rec.mode = OriginalAIMode.arrivalSlowdown
        rec.jumpTimer = -999
        rec.desiredSpeed = -50
        ship.fold.beginArrival()   // 0x00410e20: set 0, unfolding
        // AI-12: `Spawner` owns placement; keep the pose.
        ship.entryOverspeed = 0
        ship.entryOverspeedDecayPerSec = 0
        ship.velocity = Vec2.heading(ship.angle) * OriginalClock.perSecond(50)
        ship.throttleSpeed = OriginalClock.perSecond(50)
    }

    /// 0x004159e0: 60-tick hold, then slide at 30 px/tick (15 for player escorts).
    func enterGateEmergence(_ rec: OriginalAIShipState, ship: Ship, gateID: Int, host: OriginalAIHost) {
        rec.state = OriginalAIState.gateEmerge
        rec.mode = OriginalAIMode.idle
        rec.primary = nil
        rec.secondary = .stellar(gateID)
        rec.maneuverTimer = 60
        rec.jumpTimer = 0
        rec.jumpDestination = host.hull(of: ship).fuelCapacity >= 1 ? gateID : -2
        rec.desiredSpeed = leader(of: ship) == World.playerEntityID ? -15 : -30
        rec.thrustCommand = -3
        ship.velocity = Vec2()
        ship.throttleSpeed = 0
    }


    func mirror(_ rec: OriginalAIShipState, _ ship: Ship) {
        ship.brain?.targetID = rec.primary
        ship.currentTargetID = rec.primary
        let mapped = Self.brainState(rec.state)
        ship.brain?.state = mapped
        rec.mirroredState = mapped
    }

    static func brainState(_ code: Int) -> AIState {
        switch code {
        case OriginalAIState.travel, OriginalAIState.gateEntry: return .traveling
        case OriginalAIState.departJump: return .departing
        case OriginalAIState.retreat: return .fleeing
        case OriginalAIState.attack, OriginalAIState.board, OriginalAIState.stellarAttack: return .attacking
        case OriginalAIState.returnToLeader, OriginalAIState.escortStation,
             OriginalAIState.squadJump, OriginalAIState.playerStation: return .escorting
        case OriginalAIState.park: return .orbiting
        case OriginalAIState.scanApproach: return .scanning
        case OriginalAIState.arrival, OriginalAIState.gateEmerge: return .spawning
        case OriginalAIState.refuel, OriginalAIState.repair: return .assisting
        default: return .patrolling
        }
    }

    /// The app still writes `AIBrain.state` (`.departing`, `.assisting`); translate to original states.
    private func bridgeOutsideWrites(_ rec: OriginalAIShipState, ship: Ship, host: OriginalAIHost) {
        guard let brain = ship.brain, let mirrored = rec.mirroredState, brain.state != mirrored else { return }
        switch brain.state {
        case .departing:
            rec.enterDeparture(clock60: clock60)
        case .assisting:
            beginAssistance(rec, repair: host.player.disabled)
        default:
            break
        }
    }


    /// 0x0044b120: Return lapses when no ordered fighter is out; any order lapses with no escort of the category.
    func tickCategoryCommands(_ host: OriginalAIHost) {
        let wing = host.ships.filter { !$0.isPlayer && $0.isAlive && leader(of: $0) == World.playerEntityID }
        func ordered(_ s: Ship) -> Bool { records[s.entityID]?.escortCommandPending ?? false }
        for c in 0..<4 where categoryCommand[c] == OriginalEscortCommand.returnToHangar {
            let out = wing.contains { host.hull(of: $0).escortClass == c && records[$0.entityID]?.behavior == 5 && ordered($0) }
            if !out { categoryCommand[c] = OriginalEscortCommand.formation }
        }
        for c in 0..<4 where categoryCommand[c] != OriginalEscortCommand.formation {
            if !wing.contains(where: { host.hull(of: $0).escortClass == c && ordered($0) }) {
                categoryCommand[c] = OriginalEscortCommand.formation
            }
        }
    }

    /// 0x004048a0 / 0x00415cb0: `Rand(2)` unless the hull's attribute govt fixes it.
    func rollVoice(_ rec: OriginalAIShipState, hull: OriginalAIHull, host: OriginalAIHost) {
        rec.voice = host.random(2)
        if let g = host.govt(hull.attributesGovt), g.fixedVoice >= 0 { rec.voice = g.fixedVoice }
    }

    /// 0x00482940: behavior 6, AI fields reset (0x00402810), it and ships targeting it stand down (0x00415cb0).
    func adoptIntoPlayerWing(_ ship: Ship, world: World) {
        let host = WorldAIHost(world: world, ai: self)
        let rec = ensureRecord(ship, host: host)
        rec.behavior = 6
        rec.defenseHome = nil
        resetRuntimeFields(rec)
        for (id, other) in records where id != ship.entityID && other.primary == ship.entityID {
            other.state = OriginalAIState.idle
            other.mode = OriginalAIMode.idle
            other.primary = nil
            other.secondary = .none
            other.hostility = 0
            other.defenseHome = nil
            if let s = world.ship(id: id) { mirror(other, s) }
        }
        rec.primary = nil
        rec.secondary = .none
        rec.hostility = 0
        rollVoice(rec, hull: host.hull(of: ship), host: host)
        mirror(rec, ship)
    }

    /// 0x00402810
    func resetRuntimeFields(_ rec: OriginalAIShipState) {
        rec.state = OriginalAIState.idle
        rec.mode = OriginalAIMode.idle
        rec.jumpDestination = -2
        rec.cachedScanTarget = nil
        rec.playerOrder = -1
        rec.swarmMate = nil
        rec.resolvedLeader = nil
    }

    /// 0x0041e640: a lone player fighter launch clears a standing Return order.
    func noteFighterLaunched(_ fighter: Ship, world: World) {
        let host = WorldAIHost(world: world, ai: self)
        guard leader(of: fighter) == World.playerEntityID, host.hull(of: fighter).escortClass == 0 else { return }
        let alone = !world.npcs.contains { $0 !== fighter && $0.isAlive && leader(of: $0) == World.playerEntityID }
        if alone, categoryCommand[0] == OriginalEscortCommand.returnToHangar { categoryCommand[0] = -1 }
    }


    /// 0x004124f0: state 0x0D, or state 4 mode 0x0F, on `targetID`.
    func isLockedOnTarget(_ shooter: Ship, targetID: Int) -> Bool {
        guard let rec = records[shooter.entityID], rec.primary == targetID else { return false }
        return rec.state == OriginalAIState.board
            || (rec.state == OriginalAIState.attack && rec.mode == OriginalAIMode.boardHold)
    }

    /// 0x0041fd30 / 0x004115a0: locked on a not-yet-disabled target, or boarding.
    func shotIsNonLethal(shooter: Ship, target: Ship?) -> Bool {
        guard !shooter.isPlayerControlled, let rec = records[shooter.entityID] else { return false }
        if let target, !target.disabled, isLockedOnTarget(shooter, targetID: target.entityID) { return true }
        return rec.state == OriginalAIState.board
    }

    /// 0x00427a90: locked-on case only; never for beams aimed at shots.
    func beamIsNonLethal(shooter: Ship, target: Ship?) -> Bool {
        guard !shooter.isPlayerControlled, let target, !target.disabled else { return false }
        return isLockedOnTarget(shooter, targetID: target.entityID)
    }

    /// 0x004192d0: non-lethal while the attacker or its NPC leader is boarding (0x00415e80).
    func hitIsNonLethal(attacker: Ship, victimID: Int) -> Bool {
        guard !attacker.isPlayerControlled, let rec = records[attacker.entityID],
              rec.primary == victimID else { return false }
        if rec.state == OriginalAIState.board { return true }
        guard let l = leader(of: attacker), l != World.playerEntityID else { return false }
        return records[l]?.state == OriginalAIState.board
    }


    func leader(of ship: Ship) -> Int? { ship.brain?.leaderID }

    func setLeader(_ ship: Ship, _ id: Int?) { ship.brain?.leaderID = id }
}
