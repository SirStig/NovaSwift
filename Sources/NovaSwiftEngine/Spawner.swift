import Foundation
import NovaSwiftKit

public struct SpawnTable {
    public var dudes: [(dudeID: Int, prob: Int)]
    public var fleets: [(fleetID: Int, prob: Int)]
    public var averageShips: Int
    public var systemGovt: Int
    /// This system's own `sÿst.id` — needed to test `flët.LinkSyst`'s
    /// "128-2175 = a specific system id" case. -1 when a
    /// table is built without a real system (e.g. ad-hoc/test tables), which
    /// simply makes that one `LinkSyst` band never match.
    public var systemID: Int
    /// Reactive reinforcement fleet + timing: `sÿst.ReinfFleet`/`ReinfTime`/
    /// `ReinfIntrval`. -1 = no reinforcement fleet configured
    /// for this system.
    public var reinforcementFleet: Int
    /// Frames.
    public var reinforcementDelay: Int
    /// Days.
    public var reinforcementRegen: Int

    public init(dudes: [(dudeID: Int, prob: Int)] = [],
                fleets: [(fleetID: Int, prob: Int)] = [],
                averageShips: Int = 4, systemGovt: Int = independentGovt,
                systemID: Int = -1, reinforcementFleet: Int = -1,
                reinforcementDelay: Int = 0, reinforcementRegen: Int = 0) {
        self.dudes = dudes; self.fleets = fleets
        self.averageShips = averageShips; self.systemGovt = systemGovt
        self.systemID = systemID
        self.reinforcementFleet = reinforcementFleet
        self.reinforcementDelay = reinforcementDelay
        self.reinforcementRegen = reinforcementRegen
    }

    public init(system: SystRes) {
        self.init(dudes: system.dudeSpawns, fleets: system.fleetSpawns,
                  averageShips: system.averageShips, systemGovt: system.government,
                  systemID: system.id, reinforcementFleet: system.reinforcementFleet,
                  reinforcementDelay: system.reinforcementDelay,
                  reinforcementRegen: system.reinforcementRegen)
    }
}

public final class Spawner {
    /// `.original` is the original's loop (AI-09..AI-12); `.port` is the tuned traffic behind the System Aliveness presets.
    public enum SpawnModel: Sendable { case original, port }

    public let galaxy: Galaxy
    public var table: SpawnTable
    public var model: SpawnModel = .original
    var originalPersCache: [PersRes]?
    var originalDudeWeightsCache: [(dudeID: Int, weight: Int)]?
    /// AI-16: nil until rolled, -1 once spent.
    var escalationCountdown: Int?
    /// Lone ships only; fleets come on top.
    public var targetPopulation: Int
    public var maxPopulation = 18
    public var populationScale: Double = 1.0 {
        didSet { rescaleForPopulationChange() }
    }
    public var maxConcurrentFleets: Int
    public var spawnInterval: Double = 6.0
    private var timer: Double = 0

    public var fleetInterval: Double = 26
    private var fleetTimer: Double = 8

    /// The system's galaxy-wide fleet pool: every `flët` whose `LinkSyst` band
    /// matches this system, merged with any fleets the system's
    /// own spawn table explicitly pins, each carrying a selection weight. This is
    /// the real backbone of EV Nova's fleet traffic — nearly no `sÿst` lists a
    /// fleet in its `DudeTypes` table, yet the galaxy is full of patrols and
    /// convoys because fleets sweep in by `LinkSyst`. Computed lazily on first use
    /// (needs `world.diplomacy` for the ally/enemy bands) and cached, since
    /// `LinkSyst` eligibility is static for a system's lifetime; the *dynamic*
    /// `AppearOn` gate is applied per-draw on top, not baked into this cache.
    private var linkFleetPool: [(fleetID: Int, weight: Int)]?

    /// Sim-seconds since this spawner was created — drives the reactive
    /// reinforcement-fleet timers below, independent of
    /// `timer` (which only gates *ambient* dude/fleet arrivals).
    private var simClock: Double = 0
    private var reinforcementDueAt: Double?
    /// `sÿst.ReinfIntrval` regen gate.
    private var reinforcementCooldownUntil: Double = 0
    /// AI-13
    private var reinforcementTriggeredAt: Double = 0
    private var reinforcementWarned = false
    /// EV Nova's `ReinfIntrval` is in calendar days, but nothing at this
    /// layer (`Spawner`/`World`) tracks a galaxy day clock — that lives in
    /// `NovaSwiftStory.GameDate`, a layer up, and isn't threaded through combat
    /// simulation. Treat a "day" as this many sim-seconds so the regen gate
    /// still does its job (suppressing back-to-back re-triggers) without
    /// pretending to calendar accuracy — an engine invention in the same
    /// spirit as `maxPopulation`/`spawnInterval` above.
    private let secondsPerReinforcementDay: Double = 60

    /// Unscaled bases, so `applyHabitation` thinning and `populationScale` compose.
    private var baseTargetPopulation: Int
    private var baseMaxPopulation = 18
    private var baseMaxConcurrentFleets: Int
    private let baseSpawnInterval: Double = 6.0
    private let baseFleetInterval: Double = 26

    public init(galaxy: Galaxy, table: SpawnTable) {
        self.galaxy = galaxy
        self.table = table
        // Fill target is `sÿst.AvgShips`; fleets may push past it up to `maxPopulation`.
        let avg = max(3, table.averageShips)
        self.targetPopulation = min(maxPopulation, avg)
        self.maxConcurrentFleets = max(1, self.targetPopulation / 8)
        self.baseTargetPopulation = self.targetPopulation
        self.baseMaxConcurrentFleets = self.maxConcurrentFleets
    }

    private func rescaleForPopulationChange() {
        let scale = max(0.1, populationScale)
        targetPopulation = max(1, Int((Double(baseTargetPopulation) * scale).rounded()))
        maxPopulation = max(targetPopulation, Int((Double(baseMaxPopulation) * scale).rounded()))
        maxConcurrentFleets = max(0, Int((Double(baseMaxConcurrentFleets) * scale).rounded()))
        spawnInterval = baseSpawnInterval / scale
        fleetInterval = baseFleetInterval / scale
    }

    enum SpawnOrigin { case interior, edge, planet, hypergate(spobID: Int) }

    public func populate(_ world: World) {
        // `DAT_007d17ca`: `Rand(0x800)` per arrival or launch (0x0044f829, 0x004b3a05), used by STR# 7500+ greetings.
        world.commQuoteRoll = world.rng.range(0x800)
        if model == .original { populateOriginal(world); return }
        applyHabitation(world)
        if maxConcurrentFleets > 0, let fid = pickFleet(world, excluding: []) {
            spawnFleet(fid, into: world, origin: .interior)
        }
        // `sÿst.Person1-8`
        spawnPinnedPersons(into: world)
        // Count only single ships so the fleet doesn't use their budget.
        var guardCount = 0
        while singleShipCount(world) < targetPopulation,
              world.npcs.count < maxPopulation,
              guardCount < maxPopulation * 2 {
            spawnOne(into: world, origin: .interior)
            guardCount += 1
        }
    }

    private var habitationApplied = false

    /// Systems with nothing landable get a thin pass-through trickle and no fleets. Runs once.
    private func applyHabitation(_ world: World) {
        guard !habitationApplied else { return }
        habitationApplied = true
        let inhabited = world.systemContext.bodies.contains { $0.canLand }
        guard !inhabited else { return }
        baseTargetPopulation = min(baseTargetPopulation, world.systemContext.bodies.isEmpty ? 2 : 3)
        // 0 disables up-front and ongoing fleets.
        baseMaxConcurrentFleets = 0
        rescaleForPopulationChange()
    }

    public func update(_ dt: Double, world: World) {
        simClock += dt
        updateReinforcements(world)
        if model == .original {
            // Once per raw ~21 ms call.
            for _ in 0..<world.rawCallsThisStep { maintainOriginal(world) }
            return
        }
        applyHabitation(world)

        fleetTimer -= dt
        if fleetTimer <= 0 {
            fleetTimer = fleetInterval * world.rng.double(in: 0.6...1.4)
            if world.npcs.count < maxPopulation,
               currentFleetCount(world) < maxConcurrentFleets,
               let fid = pickFleet(world, excluding: presentFleetIDs(world)) {
                spawnFleet(fid, into: world, origin: .edge)
            }
        }

        // Count lone ships only, so a passing fleet doesn't starve the trickle.
        timer -= dt
        guard singleShipCount(world) < targetPopulation,
              world.npcs.count < maxPopulation, timer <= 0 else { return }
        timer = spawnInterval
        let hasPads = world.systemContext.bodies.contains { $0.canLand }
        let origin: SpawnOrigin = (hasPads && world.rng.double(in: 0...1) < 0.4) ? .planet : .edge
        spawnOne(into: world, origin: origin)
    }


    private func fleetShipCount(_ world: World) -> Int {
        world.npcs.reduce(0) { $0 + (($1.brain?.isFleetMember == true && !$1.disabled) ? 1 : 0) }
    }

    /// Disabled hulks don't count: `AvgShips` means traffic, and pinned derelicts would eat the budget. `maxPopulation` still counts them.
    private func singleShipCount(_ world: World) -> Int {
        world.npcs.reduce(0) { $0 + ($1.disabled ? 0 : 1) } - fleetShipCount(world)
    }

    private func currentFleetCount(_ world: World) -> Int {
        world.npcs.reduce(0) {
            guard let b = $1.brain, b.isFleetMember, b.leaderID == nil else { return $0 }
            return $0 + 1
        }
    }

    private func presentFleetIDs(_ world: World) -> Set<Int> {
        Set(world.npcs.compactMap { $0.brain?.fleetID })
    }

    private func pickFleet(_ world: World, excluding present: Set<Int>) -> Int? {
        let pool = fleetPool(world: world).filter { !present.contains($0.fleetID) }
        guard !pool.isEmpty else { return nil }
        return weightedPick(pool.map { ($0.fleetID, $0.weight) },
                            roll: world.rng.int(in: 0...9999), world: world)
    }


    public func stressFill(_ world: World, count: Int) {
        for _ in 0..<count { spawnOne(into: world, origin: .interior) }
    }

    func spawnOne(into world: World, origin: SpawnOrigin) {
        // The ambient trickle is dudes only — the per-system `DudeTypes`/`%Prob`
        // background traffic (traders and lone patrols coming and going). Fleets
        // are a separate mechanism: they arrive as a group on the
        // dedicated `fleetTimer` cadence, drawn from the galaxy-wide `LinkSyst`
        // pool (`fleetPool`), never one-at-a-time here. Routing all fleets through
        // that one path keeps them from being double-spawned (once here, once on
        // the timer) and keeps the "traders wander / convoys jump in" split clean.
        let dudeWeight = table.dudes.reduce(0) { $0 + $1.prob }
        guard dudeWeight > 0 else { return }
        let dRoll = world.rng.int(in: 0...(dudeWeight - 1))
        if let did = weightedPick(table.dudes.map { ($0.dudeID, $0.prob) }, roll: dRoll, world: world) {
            spawnDude(did, into: world, origin: origin, leaderID: nil)
        }
    }


    /// The set of fleets that may spawn in this system, each with a selection
    /// weight, built once and cached. This is what fixes "you never see fleets":
    /// instead of only the fleets a `sÿst` explicitly pins in its `DudeTypes`
    /// table (nearly always none), it sweeps the whole `flët` catalog for any
    /// fleet whose `LinkSyst` band matches this system
    /// (interpretation B). `flët` carries no probability field, so swept fleets
    /// are uniform (weight 1); a fleet the system's own table *does* pin keeps
    /// its designer-set `%Prob` as its weight (min 1), so hand-placed fleets stay
    /// more common than the ambient galaxy-wide sweep. Union is by id, so a fleet
    /// that is both swept and pinned is counted once at its pinned weight. The
    /// `AppearOn` NCB gate is *not* applied here (it can change during a visit) —
    /// it's re-checked per draw in `fleetSpawnAllowed`.
    private func fleetPool(world: World) -> [(fleetID: Int, weight: Int)] {
        if let cached = linkFleetPool { return applyAppearOnGate(cached, world: world) }
        // In owned systems the sweep adds no fleets hostile to the local govt; pinned ones still apply.
        let systemIsOwned = table.systemGovt != independentGovt
        var weights: [Int: Int] = [:]
        for fleet in galaxy.fleetCatalog() where isFleetEligible(fleet, world: world) {
            if systemIsOwned, fleet.govt >= 128,
               world.diplomacy?.areEnemies(fleet.govt, table.systemGovt) ?? false { continue }
            weights[fleet.id] = 1
        }
        // Negative-id `DudeTypes` slots.
        for entry in table.fleets where isFleetEligible(entry.fleetID, world: world) {
            weights[entry.fleetID] = max(weights[entry.fleetID] ?? 0, max(1, entry.prob))
        }
        let pool = weights.map { (fleetID: $0.key, weight: $0.value) }
            .sorted { $0.fleetID < $1.fleetID }   // stable order → deterministic weightedPick
        linkFleetPool = pool
        return applyAppearOnGate(pool, world: world)
    }

    /// Non-blank `AppearOn` is host-evaluated via `fleetSpawnEligible`, which suppresses by default.
    private func applyAppearOnGate(_ pool: [(fleetID: Int, weight: Int)],
                                   world: World) -> [(fleetID: Int, weight: Int)] {
        pool.filter { fleetAppearOnAllowed($0.fleetID, world: world) }
    }

    func fleetAppearOnAllowed(_ fleetID: Int, world: World) -> Bool {
        guard let fleet = galaxy.game.fleet(fleetID) else { return false }
        if fleet.appearOn.isEmpty { return true }
        return world.fleetSpawnEligible(fleetID)
    }


    /// `flët.LinkSyst`: which systems a fleet may spawn in
    /// (Bible: "-1 Any system · 128-2175 ID of a specific system · 10000-10255
    /// Any system belonging to this specific government · 15000-15255 Any
    /// system belonging to an ally of this govt · 20000-20255 Any system
    /// belonging to any but this govt · 25000-25255 Any system belonging to
    /// an enemy of this govt"). Looks the fleet up by id first; missing data
    /// is not eligible (nothing to check).
    private func isFleetEligible(_ fleetID: Int, world: World) -> Bool {
        guard let fleet = galaxy.game.fleet(fleetID) else { return false }
        return isFleetEligible(fleet, world: world)
    }

    /// The government referenced by each banded `LinkSyst` range is *not*
    /// necessarily the fleet's own `Govt` — it's an independent government id
    /// encoded directly in the `LinkSyst` value (e.g. a pirate fleet can be
    /// flagged eligible for "systems hostile to the Federation" without the
    /// fleet itself belonging to the Federation). Ally/enemy tests reuse
    /// `Diplomacy.areAllied`/`.areEnemies`.
    func isFleetEligible(_ fleet: FleetRes, world: World) -> Bool {
        systemMatchesLink(fleet.linkSystem, world: world)
    }

    /// -1 any, 128-2175 system, 10000+ govt, 15000+ ally, 20000+ not govt, 25000+ enemy.
    /// Govt bands hold 0-based indexes: add `govtResourceBase`.
    func systemMatchesLink(_ link: Int, world: World) -> Bool {
        switch link {
        case -1:
            return true
        case 128...2175:
            return link == table.systemID
        case 10000...10255:
            return table.systemGovt == (link - 10000) + govtResourceBase
        case 15000...15255:
            guard let dip = world.diplomacy else { return true }
            return dip.areAllied(table.systemGovt, (link - 15000) + govtResourceBase)
        case 20000...20255:
            return table.systemGovt != (link - 20000) + govtResourceBase
        case 25000...25255:
            guard let dip = world.diplomacy else { return true }
            return dip.areEnemies(table.systemGovt, (link - 25000) + govtResourceBase)
        default:
            // Permissive so test fixtures and pinned fleets aren't zeroed out.
            return true
        }
    }

    // MARK: Reactive reinforcement fleets (sÿst.ReinfFleet/ReinfTime/ReinfIntrval)

    /// The reactive half of reinforcement: `AIBrain.favorableOdds` already
    /// gates whether an individual ship picks a fight; this is the other
    /// half — when a government's ships already *in* this system are
    /// outnumbered and under attack, summon `table.reinforcementFleet` after
    /// its frame delay, then hold off retriggering until the regen window
    /// passes. One reinforcement can be in flight (triggered-but-not-yet-
    /// arrived) at a time per system, matching "a fleet jumps in as a unit."
    private func updateReinforcements(_ world: World) {
        guard table.reinforcementFleet >= 128 else { return }

        if let dueAt = reinforcementDueAt {
            // AI-13: warn when under a quarter of the countdown remains (STR# 2002 #306/#307, 240 frames).
            if model == .original, !reinforcementWarned,
               (dueAt - simClock) < (dueAt - reinforcementTriggeredAt) * 0.25 {
                reinforcementWarned = true
                postReinforcementWarning(world)
            }
            guard simClock >= dueAt else { return }
            reinforcementDueAt = nil
            if isFleetEligible(table.reinforcementFleet, world: world),
               fleetAppearOnAllowed(table.reinforcementFleet, world: world) {
                if model == .original {
                    originalSpawnFleet(table.reinforcementFleet, world: world, leadAI: .interceptor, showQuote: true)
                } else {
                    spawnFleet(table.reinforcementFleet, into: world, origin: .edge)
                }
            }
            // Original delay is `max(ReinfIntrval, 1)` days and no day passes in flight: once per visit.
            reinforcementCooldownUntil = model == .original ? .infinity
                : simClock + Double(max(0, table.reinforcementRegen)) * secondsPerReinforcementDay
            return
        }

        guard simClock >= reinforcementCooldownUntil,
              let fleet = galaxy.game.fleet(table.reinforcementFleet) else { return }
        let reinforcementGovt = fleet.govt >= 128 ? fleet.govt : table.systemGovt
        guard !isReinforcementInhibited(reinforcementGovt, world: world) else { return }
        guard governmentUnderAttackAndOutmatched(reinforcementGovt, world: world) else { return }

        beginReinforcementCountdown(for: reinforcementGovt)
    }

    /// `ReinfTime` is in 30 Hz ticks.
    private func beginReinforcementCountdown(for govt: Int) {
        let delaySeconds = Double(max(0, table.reinforcementDelay)) / max(1, galaxy.combatTuning.framesPerSecond)
        reinforcementDueAt = simClock + delaySeconds
        reinforcementTriggeredAt = simClock
        reinforcementWarned = false
        Log.world.debug("Spawner: reinforcement fleet \(self.table.reinforcementFleet) triggered for govt \(govt), arriving in \(delaySeconds, format: .fixed(precision: 1))s")
    }

    // MARK: AI-13 · the original AI's per-ship call

    /// 0x00402e50 / 0x00403de0: doubles the retreat MaxOdds threshold.
    func reinforcementInbound(alliedWith govt: Int, world: World) -> Bool {
        guard govt >= govtResourceBase, reinforcementDueAt != nil, table.reinforcementFleet >= 128,
              let fleet = galaxy.game.fleet(table.reinforcementFleet),
              let dip = world.diplomacy else { return false }
        return GovtRelations.allied(govt, fleet.govt, govts: dip.govts)
    }

    /// AI-13
    public func holdReinforcements(retriggerDaysLeft days: Int) {
        if days > 0 { reinforcementCooldownUntil = .infinity }
    }

    /// 0x00413610 (AI-13): needs ReinfFleet, no countdown, delay spent, `odds > 0`, allied fleet govt, and `MaxOdds × 0.5 < odds` unless `forced`.
    /// A ModType-44 inhibitor costs the call for the rest of the visit.
    @discardableResult
    func requestAssistance(govt: Int, odds: Double, forced: Bool, world: World) -> Bool {
        guard govt >= govtResourceBase, table.reinforcementFleet >= 128,
              let fleet = galaxy.game.fleet(table.reinforcementFleet), let dip = world.diplomacy,
              reinforcementDueAt == nil, simClock >= reinforcementCooldownUntil, odds > 0,
              GovtRelations.allied(govt, fleet.govt, govts: dip.govts),
              let fleetGovt = dip.govts[fleet.govt] else { return false }
        guard forced || fleetGovt.maxOddsRatio * 0.5 < odds else { return false }
        if dip.latches.isInhibited(govt) || dip.latches.isInhibited(fleet.govt) {
            reinforcementCooldownUntil = .infinity
            world.emit(.reinforcementsCalled(systemID: table.systemID, retriggerDays: 1))
            return false
        }
        beginReinforcementCountdown(for: fleet.govt)
        world.emit(.reinforcementsCalled(systemID: table.systemID,
                                                  retriggerDays: max(table.reinforcementRegen, 1)))
        return true
    }

    private func postReinforcementWarning(_ world: World) {
        guard let fleet = galaxy.game.fleet(table.reinforcementFleet),
              let strings = galaxy.game.stringList(2002)?.strings, strings.count >= 307 else { return }
        let govt = fleet.govt >= 128 ? fleet.govt : table.systemGovt
        let name = galaxy.game.govt(govt)?.mediumName ?? ""
        // 0x0043a020
        world.postOverlayMessage(strings[305] + name + strings[306], frames: 240, beep: 154)
    }

    /// ModType 44, -1 = all. Latched once owned and outlasts a sale (OS-10).
    private func isReinforcementInhibited(_ govt: Int, world: World) -> Bool {
        world.diplomacy?.latches.isInhibited(govt) ?? false
    }

    /// Per government and system, unlike `AIBrain.favorableOdds`; strength scaled 30-100% by shields, against `gövt.MaxOdds`.
    private func governmentUnderAttackAndOutmatched(_ govt: Int, world: World) -> Bool {
        guard govt >= 128, let dip = world.diplomacy, let gov = dip.govt(govt), gov.maxOdds > 0 else { return false }

        func isFriend(_ s: Ship) -> Bool { s.government == govt || dip.areAllied(govt, s.government) }
        func isFoe(_ s: Ship) -> Bool {
            // A provocation this visit counts even before CrimeTol is crossed.
            s.isPlayer ? (dip.isHostileToPlayer(govt) || world.provokedGovernments.contains(govt))
                       : dip.areEnemies(govt, s.government)
        }
        func power(_ s: Ship) -> Double { s.combatStrength * (0.3 + 0.7 * s.shieldFraction) }

        let living = world.allShips.filter { $0.isAlive && !$0.disabled }
        let friends = living.filter(isFriend)
        let foes = living.filter(isFoe)
        guard !foes.isEmpty else { return false }

        // Port model only: a non-hostile player ganged up on in this govt's own system always gets backup.
        if model == .port,
           !dip.isHostileToPlayer(govt),
           let player = living.first(where: { $0.isPlayer }),
           foes.contains(where: { $0.currentTargetID == player.entityID }) {
            return true
        }
        // AI-13: under the original AI the ships make the call (`requestAssistance`).
        if model == .original { return false }
        guard !friends.isEmpty else { return false }

        let friendUnderFire = friends.contains { friend in
            foes.contains { $0.currentTargetID == friend.entityID }
        }
        guard friendUnderFire else { return false }

        let friendlyStrength = friends.reduce(0.0) { $0 + power($1) }
        let enemyStrength = foes.reduce(0.0) { $0 + power($1) }
        guard friendlyStrength > 0 else { return true }
        let tolerated = friendlyStrength * (Double(gov.maxOdds) / 100.0)
        return enemyStrength > tolerated
    }

    private func weightedPick(_ entries: [(Int, Int)], roll: Int, world: World) -> Int? {
        guard !entries.isEmpty else { return nil }
        let total = entries.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return entries.first?.0 }
        var acc = 0
        let target = ((roll % total) + total) % total
        for e in entries { acc += e.1; if target < acc { return e.0 } }
        return entries.last?.0
    }

    @discardableResult
    func spawnDude(_ dudeID: Int, into world: World, origin: SpawnOrigin,
                           leaderID: Int?) -> Ship? {
        guard let dude = galaxy.game.dude(dudeID) else { return nil }
        let roll = world.rng.int(in: 0...9999)
        guard let shipID = dude.pickShip(roll: roll) else { return nil }
        // Non-blank `shïp.AppearOn` is host-evaluated; a gated hull is skipped.
        if let s = galaxy.game.ship(shipID), !s.appearOn.isEmpty, !world.shipSpawnEligible(shipID) {
            return nil
        }
        let govt = dude.govt >= 128 ? dude.govt : (galaxy.shipSpec(shipID)?.government ?? independentGovt)

        // Leaders and solo ships only; escorts stay with their leader.
        var effectiveOrigin = origin
        if case .edge = origin, leaderID == nil,
           let gate = emergenceGate(for: govt, world: world) {
            effectiveOrigin = .hypergate(spobID: gate.id)
        }
        let (pos, ang, arrival, _) = spawnPose(world, origin: effectiveOrigin)
        // AI ships ignore DefaultItems (Bible).
        guard let ship = galaxy.makeLoadedShip(shipID, government: govt, at: pos, angle: ang,
                                               skillScale: galaxy.skillVarianceScale(classOf: shipID, rng: &world.rng),
                                               includeDefaultItems: false, defaultItemCapabilities: true) else { return nil }
        ship.dudeID = dudeID
        let brain = AIBrain(aiType: dude.aiType, govt: govt)
        brain.leaderID = leaderID
        ship.brain = brain
        rollDudeCargo(dude, into: ship, world: world)
        world.assignBootyCredits(ship, dude: dude)
        // Bible: 5% chance of an AI-person.
        assignPersonIfLucky(to: ship, shipID: shipID, govt: govt, world: world)
        world.addNPC(ship, arrival: arrival)
        return ship
    }

    /// The Bible doesn't say how much; 30-80% of the hold split across types is this engine's choice.
    func rollDudeCargo(_ dude: DudeRes, into ship: Ship, world: World) {
        let commodities = dude.bootyCommodities
        guard !commodities.isEmpty, ship.cargoCapacity > 0 else { return }
        let total = Int(Double(ship.cargoCapacity) * world.rng.double(in: 0.3...0.8))
        guard total > 0 else { return }
        let perType = max(1, total / commodities.count)
        for commodity in commodities {
            ship.cargo[commodity.rawValue, default: 0] += perType
        }
    }

    private func spawnPinnedPersons(into world: World) {
        guard let sys = galaxy.game.system(table.systemID) else { return }
        for persID in sys.pinnedPersons {
            guard world.npcs.count < maxPopulation else { break }
            guard let pers = galaxy.game.pers(persID), pers.shipType >= 128 else { continue }
            guard world.persSpawnEligible(persID) else { continue }
            guard !world.npcs.contains(where: { $0.personID == persID }) else { continue }
            let govt = pers.govt >= 128 ? pers.govt : table.systemGovt
            let (pos, ang, arrival, _) = spawnPose(world, origin: .interior)
            guard let ship = galaxy.makeLoadedShip(pers.shipType, government: govt, at: pos, angle: ang,
                                                   skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                                   includeDefaultItems: false, defaultItemCapabilities: true) else { continue }
            ship.brain = AIBrain(aiType: AIType(raw: pers.aiType), govt: govt)
            ship.personID = pers.id
            applyPersonCustomization(pers, to: ship, world: world)
            world.addNPC(ship, arrival: arrival)
        }
    }

    private func assignPersonIfLucky(to ship: Ship, shipID: Int, govt: Int, world: World) {
        guard world.rng.int(in: 0...99) < 5 else { return }
        let candidates = galaxy.game.perses().filter { candidate in
            candidate.shipType == shipID && (candidate.govt == govt || candidate.govt == -1)
                && systemMatchesLink(candidate.linkSyst, world: world)   // LinkSyst spawn-location band
                && !world.npcs.contains { npc in npc.personID == candidate.id }
                && world.persSpawnEligible(candidate.id)   // ActiveOn NCB + not-yet-defeated
        }
        guard !candidates.isEmpty else { return }
        let pers = candidates[world.rng.int(in: 0...candidates.count - 1)]
        ship.personID = pers.id
        applyPersonCustomization(pers, to: ship, world: world)
    }

    /// `ShieldMod` < 0 = refilled every tick.
    func applyPersonCustomization(_ pers: PersRes, to ship: Ship, world: World) {
        // përs Flags2 0x0001 (0x004235c0, AI-11).
        if pers.flags2 & 0x0001 != 0 { ship.fuel = 0 }
        if pers.shieldMod < 0 {
            // AI-41: negative `ShieldMod` refills every call (0x00433050) instead of scaling.
            ship.refillsDefensesEveryTick = true
        } else if pers.shieldMod > 0, pers.shieldMod != 100 {
            // The original stores ShieldMod / 100 as Float32.
            let scale = Double(Float(Double(pers.shieldMod) / 100.0))
            ship.maxShield *= scale; ship.shield = ship.maxShield
            ship.maxArmor *= scale; ship.armor = ship.maxArmor
        }
        if pers.credits > 0 {
            // AI-11 (OQ C6): credits used as is, no jitter.
            ship.plunderCredits = pers.credits
        }
        ship.brain?.personAggression = pers.aggression
        ship.brain?.personCoward = pers.coward
        ship.personFlags = Int(pers.flags)
        ship.brain?.cadence = AIBrain.cadence(forAggress: pers.aggression)
        applyPersonWeapons(pers, to: ship)
    }

    /// Negative `WeapCount` removes copies. A later triple for the same weapon replaces the earlier one (AI-11).
    func applyPersonWeapons(_ pers: PersRes, to ship: Ship) {
        var deltas: [(weapon: Int, count: Int, ammo: Int)] = []
        for i in 0..<4 {
            let wtype = pers.weapType[i]
            let wcount = pers.weapCount[i]
            guard wtype > 0, wcount != 0 else { continue }
            let entry = (weapon: wtype, count: wcount, ammo: pers.ammoLoad[i])
            if let at = deltas.firstIndex(where: { $0.weapon == wtype }) {
                deltas[at] = entry
            } else {
                deltas.append(entry)
            }
        }
        for (wtype, wcount, ammoLoad) in deltas {
            if wcount > 0 {
                guard let spec = galaxy.weaponSpec(wtype) else { continue }
                if let existing = ship.weapons.first(where: { $0.spec.id == wtype }) {
                    existing.count += wcount
                    if ammoLoad > 0, existing.ammo >= 0 { existing.ammo += ammoLoad }
                } else {
                    ship.weapons.append(WeaponMount(spec: spec, ammo: ammoLoad > 0 ? ammoLoad : -1, count: wcount))
                }
            } else {
                var remaining = -wcount
                ship.weapons.removeAll { mount in
                    guard mount.spec.id == wtype, remaining > 0 else { return false }
                    if mount.count <= remaining {
                        remaining -= mount.count
                        return true
                    } else {
                        mount.count -= remaining
                        remaining = 0
                        return false
                    }
                }
            }
        }
    }

    private func spawnFleet(_ fleetID: Int, into world: World, origin: SpawnOrigin) {
        guard let fleet = galaxy.game.fleet(fleetID) else { return }
        let govt = fleet.govt >= 128 ? fleet.govt
                 : (galaxy.shipSpec(fleet.leadShip)?.government ?? table.systemGovt)

        let (pos, ang, arrival, _) = spawnPose(world, origin: origin)
        guard let lead = galaxy.makeLoadedShip(fleet.leadShip, government: govt, at: pos, angle: ang,
                                               skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                               includeDefaultItems: false, defaultItemCapabilities: true) else { return }
        let leadAI = galaxy.game.ship(fleet.leadShip).map { AIType(raw: $0.inherentAI) } ?? .warship
        let leadBrain = AIBrain(aiType: leadAI == .unknown ? .warship : leadAI, govt: govt)
        leadBrain.isFleetMember = true
        leadBrain.fleetID = fleetID
        lead.brain = leadBrain
        // flët `Flags` 0x0001 (random cargo) does nothing in the original.
        let leadID = world.addNPC(lead, arrival: arrival)

        var slot = 0
        for escort in fleet.escorts {
            let count = escort.min == escort.max ? escort.min
                      : world.rng.int(in: escort.min...max(escort.min, escort.max))
            for _ in 0..<max(0, count) {
                guard world.npcs.count < maxPopulation else { return }
                let offset = Vec2(world.rng.double(in: -120...120), world.rng.double(in: -120...120))
                guard let e = galaxy.makeLoadedShip(escort.shipID, government: govt,
                                                    at: pos + offset, angle: ang,
                                                    skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng),
                                                    includeDefaultItems: false, defaultItemCapabilities: true) else { continue }
                // So they behave sensibly if the flagship dies.
                let escortAI = galaxy.game.ship(escort.shipID).map { AIType(raw: $0.inherentAI) } ?? .interceptor
                let brain = AIBrain(aiType: escortAI == .unknown ? .interceptor : escortAI, govt: govt)
                brain.leaderID = leadID
                brain.formationSlot = slot
                brain.isFleetMember = true
                brain.fleetID = fleetID
                e.brain = brain
                world.addNPC(e, arrival: arrival)
                slot += 1
            }
        }
    }

    /// Govts that prefer gates use them often, others rarely, "don't use" never. Prefers an owned gate.
    func emergenceGate(for govt: Int, world: World) -> StellarBody? {
        let gates = world.systemContext.bodies.filter { $0.isHypergate }
        guard !gates.isEmpty else { return nil }
        guard let g = galaxy.game.govt(govt), !g.avoidsHypergates else { return nil }
        let chancePercent = g.prefersHypergates ? 35 : 4
        guard world.rng.int(in: 0...99) < chancePercent else { return nil }
        let owned = gates.filter { $0.government == govt }
        let pool = owned.isEmpty ? gates : owned
        return pool[world.rng.int(in: 0...(pool.count - 1))]
    }

    /// The last value is the pad id for `.planet`, else nil.
    func spawnPose(_ world: World, origin: SpawnOrigin) -> (Vec2, Double, World.ArrivalMode, Int?) {
        let ctx = world.systemContext
        switch origin {
        case let .hypergate(spobID):
            if let gate = ctx.bodies.first(where: { $0.id == spobID }) {
                let ang = gate.gateEmergeAngle ?? world.rng.double(in: 0...(2 * .pi))
                let pos = gate.position + Vec2(sin(ang), cos(ang)) * (gate.radius + 30)
                return (pos, ang, .gate(spobID: spobID), nil)
            }
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let pos = ctx.center + Vec2(sin(bearing), cos(bearing)) * ctx.spawnRadius
            return (pos, (ctx.center - pos).angle, .hyperspace, nil)
        case .planet:
            let pads = ctx.bodies.filter { $0.canLand }
            if !pads.isEmpty {
                let pad = pads[world.rng.int(in: 0...(pads.count - 1))]
                // Spawn clear of the pad: at distance 0 it counts as arrived and lands again the same tick.
                var outward = pad.position - ctx.center
                if outward.length < 1 { outward = Vec2(0, 1) }
                let dir = outward.normalized
                let pos = pad.position + dir * (pad.radius + 60)
                return (pos, dir.angle, .launch, pad.id)
            }
            fallthrough
        case .edge:
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let pos = ctx.center + Vec2(sin(bearing), cos(bearing)) * ctx.spawnRadius
            return (pos, (ctx.center - pos).angle, .hyperspace, nil)
        case .interior:
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let r = world.rng.double(in: 300...(ctx.jumpRadius * 0.6))
            let pos = ctx.center + Vec2(sin(bearing), cos(bearing)) * r
            return (pos, (ctx.center - pos).angle, .populate, nil)
        }
    }
}
