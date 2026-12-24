import Foundation
import NovaSwiftKit

/// -1 = independent.
public let independentGovt = -1

/// Some fields (e.g. `flët.LinkSyst`) use a 0-based govt index; add this to get the resource id.
public let govtResourceBase = 128

/// Enemies when one's enemy classes intersect the other's classes; xenophobes attack any non-ally.
/// The player is judged on a per-system reputation (EC-02).
public final class Diplomacy {
    public private(set) var govts: [Int: GovtRes]
    public private(set) var reputation: [Int: Int] = [:]
    private var seededReputation: [Int: Int] = [:]
    public var currentSystemID = -1
    /// nil in unit tests, which assign `reputationMap` directly.
    public var game: NovaGame?
    public var reputationMap: ReputationMap {
        get {
            if let map = cachedMap { return map }
            let map = game?.reputationMap() ?? ReputationMap(systems: [])
            cachedMap = map
            return map
        }
        set { cachedMap = newValue }
    }
    private var cachedMap: ReputationMap?

    public private(set) var combatRating = 0

    private var warnedMissingGovt: Set<Int> = []

    public init(govts: [GovtRes], currentSystemID: Int = -1, game: NovaGame? = nil) {
        self.govts = Dictionary(uniqueKeysWithValues: govts.map { ($0.id, $0) })
        self.currentSystemID = currentSystemID
        self.game = game
    }

    public func govt(_ id: Int) -> GovtRes? {
        let g = govts[id]
        if g == nil { warnMissingGovt(id) }
        return g
    }

    /// A missing govt is silently peaceful, so warn; -1 is expected.
    private func warnMissingGovt(_ id: Int) {
        guard id != independentGovt, !warnedMissingGovt.contains(id) else { return }
        warnedMissingGovt.insert(id)
        Log.world.error("Diplomacy: no govt record for id \(id) — treating as no-government fallback (peaceful / never hostile)")
    }


    public func considersHostile(_ a: Int, toward b: Int) -> Bool {
        guard a != b else { return false }
        guard let ga = govts[a] else {
            warnMissingGovt(a)                                // independent / unknown: peaceful
            return false
        }
        let bClasses = govts[b]?.classes ?? []
        if !Set(ga.enemies).isDisjoint(with: bClasses) { return true }
        if ga.xenophobic {                                    // attacks all non-allies
            let allied = !Set(ga.allies).isDisjoint(with: bClasses)
            return !allied
        }
        return false
    }

    public func areEnemies(_ a: Int, _ b: Int) -> Bool {
        considersHostile(a, toward: b) || considersHostile(b, toward: a)
    }

    public func areAllied(_ a: Int, _ b: Int) -> Bool {
        if a == b { return true }
        let bClasses = govts[b]?.classes ?? []
        let aClasses = govts[a]?.classes ?? []
        if let ga = govts[a], !Set(ga.allies).isDisjoint(with: bClasses) { return true }
        if let gb = govts[b], !Set(gb.allies).isDisjoint(with: aClasses) { return true }
        return false
    }


    public var reputationHere: Int { reputation[currentSystemID] ?? 0 }

    public var currentSystemGovernment: Int { reputationMap.govt(of: currentSystemID) }

    /// `ränk.Flags` 0x0100 (rank privilege 0).
    public var rankProtectedGovts: Set<Int> = []
    /// Ship comm (0x0047e470): 0x0400 allied ships help free against a threat, 0x0800 assistance is free.
    public var activeRankFlags: [(govt: Int, flags: Int)] = []

    /// OS-10
    public var latches: GovernmentLatches = .shared

    /// Applied after the reputation ladder (0x0040e020).
    public func playerShielded(from g: Int) -> Bool {
        rankProtectedGovts.contains(g) || latches.isScrambled(g)
    }

    /// 0x0040e020 (AI-05), current system reputation `rep`:
    /// owner `rep < -CrimeTol`; independent or neutral: nosy (0x0002) only, `< -2·CrimeTol`; enemy of owner or xenophobic: `rep > CrimeTol` (original bug #132); ally: `< -1.5·CrimeTol`. Flags 0x0040 blocks.
    public func reputationFlagsPlayer(_ g: Int) -> Bool {
        guard let gov = govts[g] else { return false }
        // `Flags` 0x0004: hostile on arrival whatever the record.
        if gov.alwaysAttacksPlayer { return true }
        if gov.xenophobic { return xenophobeTargetsPlayer(g) }
        guard !gov.neverAttacksPlayer, !playerShielded(from: g) else { return false }
        return reputationLadderFlagsPlayer(g)
    }

    /// Without the Flags 0x0004/0x0040, rank and scrambler checks; `OriginalAI` applies those in 0x0040e020 order.
    public func reputationLadderFlagsPlayer(_ g: Int) -> Bool {
        guard let gov = govts[g] else { return false }
        let rep = reputationHere
        let tol = gov.crimeTolerance
        let owner = currentSystemGovernment
        if g == owner { return rep < -tol }
        if owner == independentGovt { return gov.nosy && rep < tol * -2 }
        if GovtRelations.hostileOrXenophobic(g, owner, govts: govts) { return tol < rep }
        if GovtRelations.allied(g, owner, govts: govts) { return Double(rep) < Double(-tol) * 1.5 }
        return gov.nosy && rep < tol * -2
    }

    /// 0x0040e020: in its own system a reputation >= 1 keeps the peace. No acquisition box.
    public func xenophobeTargetsPlayer(_ g: Int) -> Bool {
        guard let gov = govts[g], !gov.neverAttacksPlayer, !playerShielded(from: g) else { return false }
        return g == currentSystemGovernment ? reputationHere < 1 : true
    }

    /// 1-in-50 roll (caller rolls).
    public func inherentGovtGrudge(_ g: Int, playerHullGovt: Int) -> Bool {
        guard g != independentGovt, playerHullGovt != independentGovt,
              !playerShielded(from: g) else { return false }
        return GovtRelations.hostileOrXenophobic(g, playerHullGovt, govts: govts)
    }

    /// No per-ship box or roll; used by radar colour and the reinforcement gate.
    public func isHostileToPlayer(_ g: Int) -> Bool {
        guard govts[g] != nil else {
            warnMissingGovt(g)
            return false
        }
        return reputationFlagsPlayer(g)
    }

    /// 0x004629e0: batteries fire when `rep < -CrimeTol`; else non-xenophobes if the player hull's inherent govt is hostile, xenophobes if `rep < 0`.
    public func stellarBatteriesTargetPlayer(stellarGovt: Int, playerHullGovt: Int) -> Bool {
        let g = stellarGovt == independentGovt ? currentSystemGovernment : stellarGovt
        guard let gov = govts[g] else { return false }
        let rep = reputationHere
        var hostile = rep < -gov.crimeTolerance
        if !hostile {
            if gov.xenophobic {
                hostile = rep < 0
            } else if GovtRelations.hostileOrXenophobic(playerHullGovt, stellarGovt, govts: govts) {
                hostile = true
            }
        }
        return hostile && !playerShielded(from: g)
    }

    /// Debug override: no flood, counts as synced.
    public func setReputationHere(_ value: Int) {
        let v = SystemReputation.clamp(value)
        reputation[currentSystemID] = v == 0 ? nil : v
        seededReputation[currentSystemID] = reputation[currentSystemID]
    }

    /// 0x00480030: direct write, no flood. MinStatus ±32767 never lowers.
    public func lowerReputationHere(belowMinStatus minStatus: Int) {
        guard minStatus > -32767, minStatus != 32767, reputationHere >= minStatus else { return }
        let v = minStatus - 1
        reputation[currentSystemID] = v == 0 ? nil : v
    }

    /// Call once, before any combat: a fresh `Diplomacy` is built per system session.
    public func seed(reputation persisted: [Int: Int]) {
        reputation = persisted
        seededReputation = persisted
    }

    /// Resets the baseline, so repeated drains never double-count.
    public func consumeReputationDelta() -> [Int: Int] {
        defer { seededReputation = reputation }
        var result: [Int: Int] = [:]
        for id in Set(reputation.keys).union(seededReputation.keys) {
            let delta = (reputation[id] ?? 0) - (seededReputation[id] ?? 0)
            if delta != 0 { result[id] = delta }
        }
        return result
    }

    public func consumeCombatRatingDelta() -> Int {
        defer { combatRating = 0 }
        return combatRating
    }

    /// Crimes against mission ships change nothing.
    public func recordCrime(_ kind: CrimeKind, against govt: Int, missionShip: Bool = false) {
        SystemReputation.applyCrime(kind, victim: govt, inSystem: currentSystemID, to: &reputation,
                                    govts: govts, map: reputationMap, missionShip: missionShip)
        if !missionShip { crimeEvents.append((kind, govt)) }
    }

    /// For rank revocation (EC-10), applied by the host.
    private var crimeEvents: [(kind: CrimeKind, victim: Int)] = []

    public func consumeCrimeEvents() -> [(kind: CrimeKind, victim: Int)] {
        defer { crimeEvents = [] }
        return crimeEvents
    }

    // The original never raises `ShootPenalty`, so gunfire alone doesn't touch the record.

    public func recordKill(of govt: Int, shipStrength: Int, missionShip: Bool = false) {
        combatRating += CombatRatingRule.points(forStrength: shipStrength)
        recordCrime(.kill, against: govt, missionShip: missionShip)
    }

    public func recordDisable(of govt: Int, missionShip: Bool = false) {
        recordCrime(.disable, against: govt, missionShip: missionShip)
    }

    /// One "forced entry" event, whatever is taken.
    public func recordBoard(of govt: Int, missionShip: Bool = false) {
        recordCrime(.board, against: govt, missionShip: missionShip)
    }

    public func recordSmuggling(against govt: Int) {
        recordCrime(.smuggling, against: govt)
    }
}

/// OS-10 (0x0046d4b0): IFF scrambler (ModType 48) and reinforcement inhibitor (44) latch govts of the ModVal class until quit; selling doesn't clear. Inhibitor ModVal -1 = all; scrambler -1 = none.
/// Process-wide, as in the original.
public final class GovernmentLatches: @unchecked Sendable {
    public static let shared = GovernmentLatches()

    private let lock = NSLock()
    private var scrambled: Set<Int> = []
    private var inhibited: Set<Int> = []
    private var inhibitAll = false

    public init() {}

    public func latch(scramblerClasses: Set<Int>, inhibitorClasses: Set<Int>, govts: [GovtRes]) {
        guard !scramblerClasses.isEmpty || !inhibitorClasses.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if inhibitorClasses.contains(-1) { inhibitAll = true }
        for g in govts {
            let classes = Set(g.classes)
            if !classes.isDisjoint(with: scramblerClasses) { scrambled.insert(g.id) }
            if !classes.isDisjoint(with: inhibitorClasses) { inhibited.insert(g.id) }
        }
    }

    public func isScrambled(_ govt: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return scrambled.contains(govt)
    }

    public func isInhibited(_ govt: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return inhibitAll || inhibited.contains(govt)
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        scrambled = []; inhibited = []; inhibitAll = false
    }
}

/// 0x0046f1e0: strength < 5 earns 1, else `trunc(strength × 0.2)`; pinned at 10,000,000.
public enum CombatRatingRule {
    public static let cap = 10_000_000

    public static func points(forStrength strength: Int) -> Int {
        strength < 5 ? 1 : Int((Double(strength) * 0.2).rounded(.down))
    }

    public static func fold(_ rating: Int, adding points: Int) -> Int {
        guard points != 0 else { return rating }
        return rating >= cap ? cap : rating + points
    }
}
