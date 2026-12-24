import Foundation
import NovaSwiftKit

struct StellarDefense {
    let spobID: Int
    let dudeID: Int
    let govt: Int
    /// Concurrent defender count, topped up one per loss; not a batch.
    let waveSize: Int
    var poolRemaining: Int
}

// EV Nova's planetary domination ("Demand Tribute"), from the stellar comm
// window (0x00480030, EC-16). Every demand is a crime against the stellar's
// government; below a combat rating of 12,800 the demand is laughed off. A
// stellar with nothing left to fight — no garrison and no defender up —
// submits to the first demand made in a comm window; otherwise it launches its
// `DefenseDude` defenders until its `DefCount` pool is spent. Once dominated it
// pays `Tribute` credits per day (the day clock, in NovaSwiftStory, does the
// paying).
extension World {

    /// 0x3200
    public static let tributeCombatRating = 12_800

    public func tributeRatingRequired(for spob: SpobRes) -> Int { Self.tributeCombatRating }

    /// Only the first press in a comm window can win a stellar with nothing left.
    /// Each demand costs the kill penalty once; dominating or opening the defence adds five more.
    @discardableResult
    public func demandTribute(spobID: Int, firstPressInWindow: Bool = true) -> TributeOutcome {
        if dominatedStellars.contains(spobID) {
            emit(.tributeRefused(spobID: spobID, reason: .alreadyDominated))
            return .refused(.alreadyDominated)
        }
        guard let galaxy = galaxy, let spob = galaxy.game.spob(spobID),
              systemContext.bodies.contains(where: { $0.id == spobID }) else {
            emit(.tributeRefused(spobID: spobID, reason: .notDominatable))
            return .refused(.notDominatable)
        }
        if spob.startsDominated {
            dominatedStellars.insert(spobID)
            emit(.stellarDominated(spobID: spobID))
            return .dominated
        }

        applyTributeCrime(spob, floods: 1, lowerToMinStatus: true)
        if playerCombatRating < Self.tributeCombatRating {
            emit(.tributeRefused(spobID: spobID, reason: .combatRatingTooLow(required: Self.tributeCombatRating)))
            Log.world.notice("\(LogTag.spob(id: spobID, name: spob.name)) tribute refused — combat rating \(self.playerCombatRating) below \(Self.tributeCombatRating)")
            return .refused(.combatRatingTooLow(required: Self.tributeCombatRating))
        }

        let garrison = stellarDefenses[spobID]?.poolRemaining
            ?? stellarGarrisons[spobID] ?? (spob.hasDefenseFleet ? spob.defenseTotal : 0)
        let mounted = liveDefenders(of: spobID) > 0
        if firstPressInWindow, garrison < 1, !mounted {
            applyTributeCrime(spob, floods: 5, lowerToMinStatus: false)
            stellarDefenses[spobID] = nil
            stellarGarrisons[spobID] = 0
            touchedGarrisons.insert(spobID)
            dominatedStellars.insert(spobID)
            emit(.stellarDominated(spobID: spobID))
            Log.world.notice("\(LogTag.spob(id: spobID, name: spob.name)) dominated — nothing left to defend it")
            return .dominated
        }

        if var defense = stellarDefenses[spobID] {
            _ = topUpDefenders(&defense, spob: spob)
            stellarDefenses[spobID] = defense
            return .stillDefending
        }
        guard spob.hasDefenseFleet else { return .stillDefending }

        applyTributeCrime(spob, floods: 5, lowerToMinStatus: false)
        // 0x00421fd0 writes the govt raw (independent stays -1).
        let govt = spob.government >= 128 ? spob.government : independentGovt
        var defense = StellarDefense(spobID: spobID, dudeID: spob.defenseDude, govt: govt,
                                     waveSize: spob.defenseWaveSize, poolRemaining: garrison)
        let n = topUpDefenders(&defense, spob: spob)
        // Only the opening wave announces on the HUD.
        if n > 0 {
            emit(.stellarDefendersLaunched(spobID: spobID, count: n, remainingPool: defense.poolRemaining))
        }
        stellarDefenses[spobID] = defense
        Log.world.notice("\(LogTag.spob(id: spobID, name: spob.name)) tribute demand opened — \(n) defenders launched, pool \(defense.poolRemaining)")
        return .defending(launched: n)
    }

    /// EC-16: stops tribute, reseeds the garrison. The host runs `OnRelease`.
    public func releaseStellar(spobID: Int) {
        dominatedStellars.remove(spobID)
        stellarDefenses[spobID] = nil
        stellarGarrisons[spobID] = nil   // reseeded: a full DefCount again
        touchedGarrisons.insert(spobID)
        if let spob = galaxy?.game.spob(spobID) {
            applyTributeCrime(spob, floods: 0, lowerToMinStatus: true)
        }
    }

    /// 0x00480030: record drops to `MinStatus - 1`, then a kill penalty floods `floods` times (EC-02).
    func applyTributeCrime(_ spob: SpobRes, floods: Int, lowerToMinStatus: Bool) {
        guard let diplomacy else { return }
        // The original passes -1 straight through.
        let victim = spob.government >= govtResourceBase ? spob.government : independentGovt
        if lowerToMinStatus {
            diplomacy.lowerReputationHere(belowMinStatus: spob.minStatus)
        }
        for _ in 0..<floods {
            diplomacy.recordCrime(.kill, against: victim)
        }
    }

    /// Dev tools: same outcome as a real win.
    public func debugForceDominate(spobID: Int) {
        guard !dominatedStellars.contains(spobID),
              let galaxy, galaxy.game.spob(spobID) != nil,
              systemContext.bodies.contains(where: { $0.id == spobID }) else { return }
        stellarDefenses[spobID] = nil
        dominatedStellars.insert(spobID)
        emit(.stellarDominated(spobID: spobID))
    }

    public func debugSetGarrison(spobID: Int, count: Int) {
        stellarGarrisons[spobID] = max(0, count)
        touchedGarrisons.insert(spobID)
    }

    /// AI-15: pool plus surviving defenders, per stellar. nil = reseed to full `DefCount`.
    public func garrisonSnapshot() -> [Int: Int?] {
        var out: [Int: Int?] = [:]
        for spobID in touchedGarrisons { out[spobID] = stellarGarrisons[spobID] }
        for (spobID, defense) in stellarDefenses {
            let alive = npcs.reduce(0) { $0 + (($1.spobDefenderOf == spobID && $1.isAlive) ? 1 : 0) }
            out[spobID] = defense.poolRemaining + alive
        }
        return out
    }

    /// AI-15: a disabled defender still holds its wave slot and blocks surrender (0x0041d6e0).
    public func liveDefenders(of spobID: Int) -> Int {
        npcs.reduce(0) { $0 + (($1.spobDefenderOf == spobID && $1.isAlive) ? 1 : 0) }
    }

    func updateStellarDefenses() {
        guard !stellarDefenses.isEmpty else { return }
        // AI-15: at most one launch per raw call (0x0041d6e0).
        var budget = rawCallsThisStep
        for spobID in stellarDefenses.keys.sorted() where budget > 0 {
            guard var defense = stellarDefenses[spobID], defense.poolRemaining > 0,
                  let spob = galaxy?.game.spob(spobID) else { continue }
            let deficit = defense.waveSize - liveDefenders(of: defense.spobID)
            guard deficit > 0 else { continue }
            let launched = launchDefenders(&defense, spob: spob, count: min(deficit, budget))
            if launched > 0 {
                budget -= launched
                stellarDefenses[spobID] = defense
            }
        }
    }

    @discardableResult
    private func topUpDefenders(_ defense: inout StellarDefense, spob: SpobRes) -> Int {
        let deficit = defense.waveSize - liveDefenders(of: defense.spobID)
        guard deficit > 0, defense.poolRemaining > 0 else { return 0 }
        return launchDefenders(&defense, spob: spob, count: min(deficit, defense.poolRemaining))
    }

    /// The caller emits the HUD notice.
    private func launchDefenders(_ defense: inout StellarDefense, spob: SpobRes, count: Int) -> Int {
        guard let galaxy = galaxy, let dude = galaxy.game.dude(defense.dudeID),
              defense.poolRemaining > 0, count > 0 else { return 0 }
        let want = min(count, defense.poolRemaining)
        // AI-15 (0x00421fd0): spawns on the stellar with warship AI, full speed, random heading.
        let origin = systemContext.bodies.first { $0.id == defense.spobID }?.position ?? systemContext.center
        var launched: [Int] = []
        for _ in 0..<want {
            // An available hull first, then any (0x0041c9f0).
            guard let shipID = missionHull(dude, allowUnavailable: true) else { continue }
            let ang = Double(rng.range(360)) * .pi / 180
            guard let ship = galaxy.makeLoadedShip(shipID, government: defense.govt,
                                                   at: origin, angle: ang,
                                                   skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &rng),
                                                   includeDefaultItems: false, defaultItemCapabilities: true) else { continue }
            ship.velocity = Vec2(sin(ang), cos(ang)) * ship.stats.maxSpeed
            ship.throttleSpeed = ship.stats.maxSpeed
            let brain = AIBrain(aiType: .warship, govt: defense.govt)
            brain.behaviorOverride = .attackPlayer   // defenders exist to repel the player
            ship.brain = brain
            ship.spobDefenderOf = defense.spobID
            ship.dudeID = defense.dudeID
            launched.append(addNPC(ship, arrival: .launch))
        }
        defense.poolRemaining -= launched.count
        return launched.count
    }
}
