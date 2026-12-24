import Foundation
import NovaSwiftKit

/// The original engine's population rules, as numbers and pure helpers
/// (ENGINE_RULES AI-09..AI-12, AI-17). `Spawner`'s `.original` model below
/// drives a live `World` with them.
public enum OriginalSpawnRules {
    /// 64 slots less the player and an 8-slot reserve.
    public static let npcSlots = 55

    /// The exe sums the arrival brake (double 1.165 at 0x00575250) plus 1000: 2098.004 px. In play the brake runs per raw call, so ships rest near 1400 px.
    public static let jumpInRadius: Double = {
        var sum = 0.0
        var speed = Float(jumpInSpeedPerTick)
        repeat {
            sum += Double(speed)
            speed = Float(Double(speed) - arrivalBrakePerTick)
        } while speed > 0
        return Double(Float(sum) + 1000)
    }()
    /// 0x0041af90: Σ(45 - 1.165k) while positive, ≈ 892 px.
    public static let escortJumpLag: Double = {
        var sum: Float = 0
        var speed: Float = 45
        repeat {
            sum += speed
            speed = Float(Double(speed) - arrivalBrakePerTick)
        } while speed > 0
        return Double(sum)
    }()
    /// px/tick (`0x0057522c`).
    public static let jumpInSpeedPerTick = 50.0
    public static let arrivalBrakePerTick = 1.165
    public static var arrivalBrakePerSecondSquared: Double {
        OriginalClock.perSecondSquared(arrivalBrakePerTick / OriginalClock.rawCallTickScale)
    }
    /// px/tick; half for ships attached to the player.
    public static let gateExitSpeedPerTick = 30.0
    /// ±750 px per axis around the origin.
    public static let initialScatter = 750
    public static let escortScatter = 150
    /// `0x00575268`
    public static let anchorDistance = 100.0
    /// përs slot 0x3fe (AI-16).
    public static let revengePersID = 0x3fe + 128

    /// Dude weights not totalling 100 (or 0) are rescaled and truncated; fleets excluded.
    public static func normalizedDudeWeights(_ table: [(dudeID: Int, prob: Int)]) -> [(dudeID: Int, weight: Int)] {
        let total = table.reduce(0) { $0 + $1.prob }
        guard total != 0, total != 100 else { return table.map { ($0.dudeID, $0.prob) } }
        let scale = Float(100) / Float(total)
        return table.map { ($0.dudeID, Int(Float($0.prob) * scale)) }
    }

    /// `roll` is `range(total)`; first running total reaching `roll + 1` wins.
    public static func cumulativePick<T>(_ entries: [(T, Int)], roll: Int) -> T? {
        var acc = 0
        for (value, weight) in entries {
            acc += weight
            if roll + 1 <= acc { return value }
        }
        return nil
    }

    /// `LinkSyst` bands (0x00425280, 0x004235c0). Quirks: a value equal to the system's 0-based index also matches; the përs government band starts at 9999, not 10000.
    /// Ally/not/hostile bands never match independent systems.
    public static func linkSystMatches(_ link: Int, systemID: Int, systemGovt: Int,
                                       persBands: Bool,
                                       allied: (Int, Int) -> Bool,
                                       hostile: (Int, Int) -> Bool) -> Bool {
        let index = systemID - 128
        let govtIndex = systemGovt >= 128 ? systemGovt - 128 : -1
        if link == -1 || link == index { return true }
        if (128..<10000).contains(link), index == link - 128 { return true }
        if ((persBands ? 9999 : 10000)..<15000).contains(link), link - 10000 == govtIndex { return true }
        guard govtIndex >= 0 else { return false }
        switch link {
        case 15000..<20000: return allied(link - 15000 + 128, systemGovt)
        case 20000..<25000: return link - 20000 != govtIndex
        case 25000..<30000: return hostile(link - 25000 + 128, systemGovt)
        default: return false
        }
    }

    /// First `#` of a run becomes 1-9, the rest 0-9.
    public static func fillQuote(_ text: String, rng: inout NovaRandom) -> String {
        var out = ""
        var inRun = false
        for ch in text {
            if ch == "#" {
                out.append(Character(String(inRun ? rng.range(10) : rng.range(9) + 1)))
                inRun = true
            } else {
                out.append(ch)
                inRun = false
            }
        }
        return out
    }

    /// Name without `;` subtitle; duplicates count as one (original bug #128).
    public static func persDedupName(_ name: String) -> String {
        name.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
    }

    /// 0x0040c790
    public struct TravelStellar {
        public let index: Int
        /// Present with x < 1000 and y < 1000 in data coordinates.
        public let usable: Bool
        public let uninhabited: Bool
        public let hostile: Bool
        public let hypergate: Bool
        public let wormhole: Bool
        public init(index: Int, usable: Bool, uninhabited: Bool, hostile: Bool, hypergate: Bool, wormhole: Bool) {
            self.index = index; self.usable = usable; self.uninhabited = uninhabited
            self.hostile = hostile; self.hypergate = hypergate; self.wormhole = wormhole
        }
    }

    /// `strict` is the `Rand(3) == 0` roll of 0x0046e9e0; uniform, as the original's `Rand(16)` retry.
    public static func travelCandidates(_ stellars: [TravelStellar], govtFlags2: Int, strict: Bool) -> [Int] {
        let avoidsGates = govtFlags2 & 0x20 != 0
        let prefersGates = govtFlags2 & 0x40 != 0
        let prefersWormholes = govtFlags2 & 0x80 != 0
        let open = stellars.filter { $0.usable && !$0.hostile }
        let gates = open.filter(\.hypergate)
        let wormholes = open.filter(\.wormhole)
        let ports = open.filter { !$0.uninhabited }
        let plainPorts = ports.filter { !$0.hypergate && !$0.wormhole }
        if prefersWormholes, !wormholes.isEmpty { return wormholes.map(\.index) }
        if prefersGates, !gates.isEmpty { return gates.map(\.index) }
        if !ports.isEmpty, strict, !avoidsGates, !plainPorts.isEmpty || !gates.isEmpty {
            return ports.filter { !$0.wormhole }.map(\.index)
        }
        guard !ports.isEmpty, !plainPorts.isEmpty || (!gates.isEmpty && !avoidsGates) else { return [] }
        return ports.filter { s in
            !(s.wormhole && !prefersWormholes) && !(s.hypergate && avoidsGates)
        }.map(\.index)
    }
}

// MARK: - The original maintenance loop

extension Spawner {

    /// 0x0041af90: `AvgShips` attempts, each a përs (1/7), else LinkSyst fleet (1/7), else dude; then Person1-8 roll %Prob.
    func populateOriginal(_ world: World) {
        for _ in 0..<max(0, table.averageShips) {
            originalDudeAttempt(world, maintenance: false)
        }
        for slot in galaxy.game.system(table.systemID)?.persons ?? [] {
            guard world.persSpawnEligible(slot.id) else { continue }
            guard world.rng.range(100) + 1 <= slot.chance else { continue }
            if let ship = originalSpawnPers(world, maintenance: false, forcedID: slot.id) {
                placeInitialFill(ship, world: world)
                world.addNPC(ship, arrival: .populate)
            }
        }
        originalTryAmbush(world)
    }

    /// 0x00426dd0: after dominating a world, the revenge përs (1150) ambushes 1 in 10 arrivals (1 in 5 with more).
    func originalTryAmbush(_ world: World) {
        let revengeID = OriginalSpawnRules.revengePersID
        let dominated = world.dominatedStellars.count
        guard dominated > 0, world.persSpawnEligible(revengeID),
              world.rng.range(dominated == 1 ? 10 : 5) == 0,
              let ship = originalSpawnPers(world, maintenance: true, forcedID: revengeID) else { return }
        ship.brain?.behaviorOverride = .attackPlayer
        // Placed like a përs spawn, not jumping in.
        let span = 2 * OriginalSpawnRules.initialScatter
        ship.position = Vec2(Double(world.rng.range(span) - OriginalSpawnRules.initialScatter),
                             Double(world.rng.range(span) - OriginalSpawnRules.initialScatter))
        world.addNPC(ship, arrival: .populate)
        // 0x00426d10: 'STR ' HailQuote + 4999 overrides STR# 7101. `<OSN>` = speaking përs (0x004444f0).
        if let pers = galaxy.game.pers(revengeID), pers.hailQuote > 0 {
            let quotes = galaxy.game.stringList(7101)?.strings ?? []
            let quote = galaxy.game.singleString(pers.hailQuote + 4999)
                ?? (pers.hailQuote <= quotes.count ? quotes[pers.hailQuote - 1] : nil)
            if let quote, !quote.isEmpty {
                world.postOverlayMessage(quote.replacingOccurrences(of: "<OSN>", with: pers.name), frames: 0x1a4,
                                         beep: 154)
            }
        }
    }

    /// 0x0041d6e0: `Rand(30) + 30` calls after arrival, non-mission trader escorts' holds: >= 200 t brings flët 383, 50-199 flët 382.
    func originalEscalationTick(_ world: World) {
        if escalationCountdown == nil { escalationCountdown = world.rng.range(30) + 30 }
        guard let left = escalationCountdown, left >= 0 else { return }
        guard left == 0 else { escalationCountdown = left - 1; return }
        escalationCountdown = -1
        let holds = world.npcs.reduce(0) { sum, ship in
            guard ship.brain?.leaderID == World.playerEntityID, ship.missionID == nil,
                  let hull = galaxy.game.ship(ship.shipTypeID), hull.inherentAI < 3 else { return sum }
            return sum + hull.cargoSpace
        }
        if holds >= 200 {
            originalSpawnFleet(383, world: world, leadAI: .interceptor, showQuote: true)
        } else if holds >= 50 {
            originalSpawnFleet(382, world: world, leadAI: .interceptor, showQuote: true)
        }
    }

    /// 0x0041d6e0, per raw call below `AvgShips`: `Rand(500)` 1 = pinned fleet if `Rand(100) + 1` <= summed %Prob; 0 or a failed 1 = one dude attempt.
    func maintainOriginal(_ world: World) {
        maintainOriginalAmbient(world)
        originalEscalationTick(world)
    }

    private func maintainOriginalAmbient(_ world: World) {
        guard originalAmbientCount(world) < table.averageShips,
              world.npcs.count < OriginalSpawnRules.npcSlots else { return }
        var draw = world.rng.range(500)
        if draw == 1 {
            let prob = table.fleets.reduce(0) { $0 + $1.prob }
            if !table.fleets.isEmpty, world.rng.range(100) + 1 <= prob,
               let fleetID = pickPinnedFleet(world) {
                originalSpawnFleet(fleetID, world: world, leadAI: nil, showQuote: true)
            } else {
                draw = 0
            }
        }
        guard draw == 0, !originalDudeWeights().filter({ $0.weight > 0 }).isEmpty else { return }
        originalDudeAttempt(world, maintenance: true)
    }

    func originalAmbientCount(_ world: World) -> Int {
        world.npcs.reduce(0) { n, ship in
            n + (world.isPlayerFleetMember(ship.entityID) ? 0 : 1)
        }
    }

    /// 0x0041c710: përs on `Rand(7) == 0`, else LinkSyst fleet on `Rand(7) == 0`, else system dude.
    func originalDudeAttempt(_ world: World, maintenance: Bool) {
        if world.rng.range(7) == 0 {
            guard let ship = originalSpawnPers(world, maintenance: maintenance, forcedID: nil) else { return }
            if maintenance {
                placeArrival(ship, world: world)
            } else {
                placeInitialFill(ship, world: world)
                world.addNPC(ship, arrival: .populate)
            }
        } else if world.rng.range(7) == 0 {
            originalLinkSystSweep(world, showQuote: maintenance)
        } else {
            guard let ship = originalSpawnSystemDude(world, anchorWarships: !maintenance) else { return }
            if maintenance {
                // 0x0041c710
                guard ship.maxFuel >= 1 else { return }
                placeArrival(ship, world: world)
            } else {
                placeInitialFill(ship, world: world, keepPosition: ship.position != Vec2())
                world.addNPC(ship, arrival: .populate)
            }
        }
    }

    func originalDudeWeights() -> [(dudeID: Int, weight: Int)] {
        if let cached = originalDudeWeightsCache { return cached }
        let weights = OriginalSpawnRules.normalizedDudeWeights(table.dudes)
        originalDudeWeightsCache = weights
        return weights
    }

    /// 0x0041ba80: unavailable hulls leave the weights before the roll; independent if no govt, InherentAI if no AIType. Returned unplaced unless `anchorWarships`.
    func originalSpawnSystemDude(_ world: World, anchorWarships: Bool) -> Ship? {
        let weights = originalDudeWeights().map { ($0.dudeID, $0.weight) }
        let total = weights.reduce(0) { $0 + $1.1 }
        guard total > 0,
              let dudeID = OriginalSpawnRules.cumulativePick(weights, roll: world.rng.range(total)),
              let dude = galaxy.game.dude(dudeID) else { return nil }
        let hulls = dude.ships.filter { entry in
            guard let res = galaxy.game.ship(entry.shipID) else { return false }
            return res.appearOn.isEmpty || world.shipSpawnEligible(entry.shipID)
        }.map { ($0.shipID, $0.prob) }
        let hullTotal = hulls.reduce(0) { $0 + $1.1 }
        guard hullTotal > 0,
              let shipID = OriginalSpawnRules.cumulativePick(hulls, roll: world.rng.range(hullTotal)),
              let hull = galaxy.game.ship(shipID) else { return nil }
        let govt = dude.govt >= 128 ? dude.govt : independentGovt
        let ai = dude.aiTypeRaw >= 1 ? dude.aiType : AIType(raw: hull.inherentAI)
        let heading = Double(world.rng.range(360)) * .pi / 180
        guard let ship = galaxy.makeLoadedShip(shipID, government: govt, at: Vec2(), angle: heading,
                                               skillScale: galaxy.skillVarianceScale(classOf: shipID, rng: &world.rng),
                                               includeDefaultItems: false, defaultItemCapabilities: true) else { return nil }
        ship.dudeID = dudeID
        let brain = AIBrain(aiType: ai, govt: govt)
        // 0x0041bf32: a third retreat at 15%, a third never, a third never pick the player up by distance (AI-05, AI-20).
        brain.cadence = world.rng.range(3) ^ 2
        ship.brain = brain
        rollDudeCargo(dude, into: ship, world: world)
        world.assignBootyCredits(ship, dude: dude)          // Booty: credits + boarding cargo (EC-18)
        if anchorWarships, ai == .warship, hull.speed == 0,
           let first = world.systemContext.bodies.first {
            let bearing = Double(world.rng.range(360)) * .pi / 180
            ship.position = first.position + Vec2(sin(bearing), cos(bearing)) * OriginalSpawnRules.anchorDistance
        }
        return ship
    }

    func placeInitialFill(_ ship: Ship, world: World, keepPosition: Bool = false) {
        if !keepPosition {
            let span = 2 * OriginalSpawnRules.initialScatter
            ship.position = Vec2(Double(world.rng.range(span) - OriginalSpawnRules.initialScatter),
                                 Double(world.rng.range(span) - OriginalSpawnRules.initialScatter))
        }
        ship.velocity = Vec2(sin(ship.angle), cos(ship.angle)) * ship.stats.maxSpeed
        ship.throttleSpeed = ship.stats.maxSpeed
    }

    /// Gate if the travel pick is a hypergate or wormhole (0x0046e9e0), else jump-in.
    func placeArrival(_ ship: Ship, world: World) {
        if let gate = originalTravelStellar(for: ship.government, world: world).flatMap({ $0.isGate ? $0 : nil }) {
            ship.position = gate.position
            ship.angle = gate.gateEmergeAngle ?? Double(world.rng.range(360)) * .pi / 180
            world.addNPC(ship, arrival: .gate(spobID: gate.id))
            return
        }
        let bearing = Double(world.rng.range(360)) * .pi / 180
        ship.position = Vec2(sin(bearing), cos(bearing)) * OriginalSpawnRules.jumpInRadius
        ship.angle = OriginalMath.bearingRadians(from: ship.position, to: Vec2())
        world.addNPC(ship, arrival: .hyperspace)
    }

    /// 0x0046e9e0
    func originalTravelStellar(for govt: Int, world: World) -> StellarBody? {
        let bodies = world.systemContext.bodies
        let dip = world.diplomacy
        let stellars = bodies.enumerated().map { i, body in
            OriginalSpawnRules.TravelStellar(
                index: i,
                usable: body.position.x < 1000 && -body.position.y < 1000,
                uninhabited: body.isUninhabited && !body.isGate,
                hostile: govt >= 128 && body.government >= 128 && (dip?.areEnemies(govt, body.government) ?? false),
                hypergate: body.isHypergate, wormhole: body.isWormhole)
        }
        let flags2 = govt >= 128 ? Int(galaxy.game.govt(govt)?.flags2 ?? 0) : 0
        let strict = world.rng.range(3) == 0
        let picks = OriginalSpawnRules.travelCandidates(stellars, govtFlags2: flags2, strict: strict)
        guard !picks.isEmpty else { return nil }
        return bodies[picks[world.rng.range(picks.count)]]
    }

    /// 0x0046b6d0; only AppearOn-available fleets.
    func pickPinnedFleet(_ world: World) -> Int? {
        let open = table.fleets.filter { fleetAppearOnAllowed($0.fleetID, world: world) }.map { ($0.fleetID, $0.prob) }
        let total = open.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        return OriginalSpawnRules.cumulativePick(open, roll: world.rng.range(total))
    }

    /// 0x00425280: draws one of 256 slots, spawns if LinkSyst matches and available. No enemy filter.
    func originalLinkSystSweep(_ world: World, showQuote: Bool) {
        let fleetID = world.rng.range(256) + 128
        guard let fleet = galaxy.game.fleet(fleetID), fleet.leadShip >= 128,
              originalLinkMatches(fleet.linkSystem, world: world, persBands: false),
              fleetAppearOnAllowed(fleetID, world: world) else { return }
        originalSpawnFleet(fleetID, world: world, leadAI: nil, showQuote: showQuote)
    }

    func originalLinkMatches(_ link: Int, world: World, persBands: Bool) -> Bool {
        let dip = world.diplomacy
        return OriginalSpawnRules.linkSystMatches(
            link, systemID: table.systemID, systemGovt: table.systemGovt, persBands: persBands,
            allied: { dip?.areAllied($0, $1) ?? false },
            hostile: { dip?.areEnemies($0, $1) ?? false })
    }

    /// 0x004259b0. Fleet Flags 0x0001 puts `Rand(holds) + 1` t of one commodity on hulls with InherentAI < 3. `showQuote`: 360 frames.
    func originalSpawnFleet(_ fleetID: Int, world: World, leadAI: AIType?, showQuote: Bool) {
        guard let fleet = galaxy.game.fleet(fleetID),
              world.npcs.count < OriginalSpawnRules.npcSlots else { return }
        let govt = fleet.govt >= 128 ? fleet.govt : independentGovt
        guard let lead = galaxy.makeLoadedShip(fleet.leadShip, government: govt, at: Vec2(), angle: 0,
                                               skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                               includeDefaultItems: false, defaultItemCapabilities: true) else { return }
        let hullAI = galaxy.game.ship(fleet.leadShip).map { AIType(raw: $0.inherentAI) } ?? .warship
        let leadBrain = AIBrain(aiType: leadAI ?? (hullAI == .unknown ? .warship : hullAI), govt: govt)
        leadBrain.isFleetMember = true
        leadBrain.fleetID = fleetID
        lead.brain = leadBrain
        placeArrival(lead, world: world)
        let leadID = lead.entityID

        var slot = 0
        for escort in fleet.escorts {
            let count = world.rng.range(escort.max - escort.min + 1) + escort.min
            // 0x004259b0: unavailable (AppearOn) escort hulls spawn none.
            let hullAvailable = galaxy.game.ship(escort.shipID).map {
                $0.appearOn.isEmpty || world.shipSpawnEligible(escort.shipID)
            } ?? false
            for _ in 0..<(hullAvailable ? max(0, count) : 0) {
                guard world.npcs.count < OriginalSpawnRules.npcSlots else { break }
                let span = 2 * OriginalSpawnRules.escortScatter
                let offset = Vec2(Double(world.rng.range(span) - OriginalSpawnRules.escortScatter),
                                  Double(world.rng.range(span) - OriginalSpawnRules.escortScatter))
                guard let e = galaxy.makeLoadedShip(escort.shipID, government: govt,
                                                    at: lead.position + offset, angle: lead.angle,
                                                    skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                                    includeDefaultItems: false, defaultItemCapabilities: true) else { continue }
                let escortAI = galaxy.game.ship(escort.shipID).map { AIType(raw: $0.inherentAI) } ?? .interceptor
                let brain = AIBrain(aiType: escortAI == .unknown ? .interceptor : escortAI, govt: govt)
                brain.cadence = 2   // a class-spawned escort (0x00422400)
                brain.leaderID = leadID
                brain.formationSlot = slot
                brain.isFleetMember = true
                brain.fleetID = fleetID
                e.brain = brain
                if let gateID = gateID(of: lead, world: world) {
                    e.position = lead.position
                    let eid = world.addNPC(e, arrival: .gate(spobID: gateID))
                    // Rand(15) + 5 ticks over the usual 60.
                    world.escortGateEmergences[eid] = (gateID, 60 + Double(world.rng.range(15) + 5))
                } else {
                    world.addNPC(e, arrival: .hyperspace)
                }
                slot += 1
            }
        }
        if showQuote, fleet.hailQuote > 0,
           let strings = galaxy.game.stringList(fleet.hailQuote)?.strings, !strings.isEmpty {
            let line = strings[world.rng.range(strings.count)]
            // 0x004259b0
            world.postOverlayMessage(OriginalSpawnRules.fillQuote(line, rng: &world.rng), frames: 360, beep: 154)
        }
    }

    private func gateID(of ship: Ship, world: World) -> Int? {
        world.systemContext.bodies.first { $0.isGate && $0.position == ship.position }?.id
    }

    /// 0x004235c0: without `forcedID`, draws one of 1022 slots and spawns only if eligible (maintenance drops derelict govts). Names already in system are skipped.
    func originalSpawnPers(_ world: World, maintenance: Bool, forcedID: Int?) -> Ship? {
        let all = originalPerses()
        let present = Set(world.npcs.compactMap { npc in
            npc.personID.flatMap { pid in all.first { $0.id == pid } }.map { OriginalSpawnRules.persDedupName($0.name) }
        })
        func eligible(_ p: PersRes) -> Bool {
            if let forcedID { return p.id == forcedID }
            guard p.aiType > 0, p.shipType >= 128, world.persSpawnEligible(p.id),
                  originalLinkMatches(p.linkSyst, world: world, persBands: true) else { return false }
            if maintenance, p.govt >= 128, galaxy.game.govt(p.govt)?.startsDisabled == true { return false }
            return true
        }
        let candidates = all.filter { eligible($0) && !present.contains(OriginalSpawnRules.persDedupName($0.name)) }
        guard !candidates.isEmpty else { return nil }
        let id = forcedID ?? (world.rng.range(0x3fe) + 128)
        guard let pers = candidates.first(where: { $0.id == id }), pers.shipType >= 128 else { return nil }
        let govt = pers.govt >= 128 ? pers.govt : independentGovt
        let heading = Double(world.rng.range(360)) * .pi / 180
        guard let ship = galaxy.makeLoadedShip(pers.shipType, government: govt, at: Vec2(), angle: heading,
                                               skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                               includeDefaultItems: false, defaultItemCapabilities: true) else { return nil }
        ship.brain = AIBrain(aiType: AIType(raw: pers.aiType), govt: govt)
        ship.personID = pers.id
        applyPersonCustomization(pers, to: ship, world: world)
        if govt >= 128, galaxy.game.govt(govt)?.startsDisabled == true {
            // AI-17 derelict: no shields; armor a third (a tenth for hull Flags 0x10) less one.
            let fraction = ship.disableArmorFraction == Ship.lowDisableFraction ? 0.1 : 0.33
            ship.armor = Double(Float(ship.maxArmor) * Float(fraction) - 1)
            ship.shield = 0
        }
        return ship
    }

    func originalPerses() -> [PersRes] {
        if let cached = originalPersCache { return cached }
        let all = galaxy.game.perses().sorted { $0.id < $1.id }
        originalPersCache = all
        return all
    }
}
