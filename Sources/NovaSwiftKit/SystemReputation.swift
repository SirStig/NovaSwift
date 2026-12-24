import Foundation

// MARK: The player's legal record — one reputation per system (EC-02)
//
// The original keeps no per-government record. The player's legal standing is
// one signed 16-bit reputation per *system* (clamped to ±32000), and every
// consumer — AI hostility, landing access, prices, mission gates, the status
// labels — reads the value for the system it cares about, usually the one the
// player is in. A crime floods outward from the system it happened in; mission
// rewards walk every system in the galaxy.
//
// Addresses below are in the `4fd5d9b4…` EVNova.exe build; see
// docs/reverse-engineering/ENGINE_RULES.md EC-02 for the derivation and the
// emulator run that pinned the relation ladder.

/// Order matches the gövt penalty table: Smug, Disab, Board, Kill. ShootPenalty is never raised.
public enum CrimeKind: Int, Sendable, CaseIterable {
    case smuggling = 0
    case disable = 1
    case board = 2
    case kill = 3

    public func penalty(of govt: GovtRes) -> Int {
        switch self {
        case .smuggling: return govt.smugglePenalty
        case .disable:   return govt.disablePenalty
        case .board:     return govt.boardPenalty
        case .kill:      return govt.killPenalty
        }
    }
}

/// Original relation rules: a derelict gövt (Flags 0x0800) is allied/hostile with nobody, independent (-1) is hostile only to xenophobes, class sharing is slot-pairwise.
public enum GovtRelations {
    /// 0x0046bc90: same gövt, or either lists the other's class as ally. Never for derelict or independent.
    public static func allied(_ a: Int, _ b: Int, govts: [Int: GovtRes]) -> Bool {
        if a == b { return true }
        guard let ga = govts[a], let gb = govts[b] else { return false }
        if ga.startsDisabled || gb.startsDisabled { return false }
        return overlap(ga.classes, gb.allies) || overlap(gb.classes, ga.allies)
    }

    /// Allocation-free on purpose: the AI calls this thousands of times a tick.
    @inline(__always)
    static func overlap(_ a: [Int], _ b: [Int]) -> Bool {
        for x in a where b.contains(x) { return true }
        return false
    }

    /// 0x0046bdf0: either lists the other's class as enemy, or (if not allied) either is xenophobic. Derelict: never.
    public static func hostileOrXenophobic(_ a: Int, _ b: Int, govts: [Int: GovtRes]) -> Bool {
        if a == b { return false }
        let ga = govts[a], gb = govts[b]
        if let ga, let gb {
            if ga.startsDisabled || gb.startsDisabled { return false }
            if overlap(ga.classes, gb.enemies) || overlap(gb.classes, ga.enemies) {
                return true
            }
        }
        if allied(a, b, govts: govts) { return false }
        return (ga?.xenophobic ?? false) || (gb?.xenophobic ?? false)
    }

    /// 0x0046bff0: same gövt, or same class in the same slot; slots are never cross-compared.
    public static func shareClass(_ a: Int, _ b: Int, govts: [Int: GovtRes]) -> Bool {
        if a == b { return true }
        guard let ga = govts[a], let gb = govts[b] else { return false }
        return zip(ga.classSlots, gb.classSlots).contains { $0 >= 0 && $0 == $1 }
    }
}

/// Twins are systems sharing a map position. The flood changes a whole twin group and follows links to its lowest id.
public struct ReputationMap: Sendable {
    public struct System: Sendable {
        public let id: Int
        /// -1 = independent.
        public let govt: Int
        public let x: Int
        public let y: Int
        public let links: [Int]

        public init(id: Int, govt: Int, x: Int, y: Int, links: [Int]) {
            self.id = id; self.govt = govt; self.x = x; self.y = y; self.links = links
        }
    }

    public let systems: [Int: System]
    public let groups: [Int: [Int]]
    public let ids: [Int]

    public init(systems list: [System]) {
        var byID: [Int: System] = [:]
        for s in list where byID[s.id] == nil { byID[s.id] = s }
        systems = byID
        ids = byID.keys.sorted()
        var byPosition: [[Int]: [Int]] = [:]
        for id in ids {
            let s = byID[id]!
            byPosition[[s.x, s.y], default: []].append(id)
        }
        var g: [Int: [Int]] = [:]
        for members in byPosition.values {
            for id in members { g[id] = members }
        }
        groups = g
    }

    /// Lowest id; where links resolve to (0x0046b9b0).
    public func root(of id: Int) -> Int { groups[id]?.first ?? id }

    public func govt(of id: Int) -> Int { systems[id]?.govt ?? -1 }
}

/// Sparse [system id: value]; missing reads 0.
public enum SystemReputation {
    public static let limit = 32000
    public static let spreadFactor: Float = 0.65

    public static func clamp(_ value: Int) -> Int { min(limit, max(-limit, value)) }

    /// Mission rewards write unclamped, so the 16-bit field wraps.
    static func int16(_ value: Int) -> Int { Int(Int16(truncatingIfNeeded: value)) }


    /// Crime flood (0x00466fc0, 0x00467140). By each system's gövt S:
    /// - victim or ally: full penalty; any other S: minus half S's own penalty; independent: quarter of victim's, or minus half if victim is xenophobic.
    /// - independent victim: half gövt 128's in independent systems, minus half S's in xenophobe, plus half in nosy (Flags 0x0002), else 0.
    /// rep = trunc(rep - d·w), ±32000, for each twin with |d·w| >= 1; w ×0.65 per level, depth-first, each system once, stopping where unchanged.
    /// No change for derelict victims (0x0800) or mission ships.
    public static func applyCrime(_ kind: CrimeKind, victim: Int, inSystem origin: Int,
                                  to reputation: inout [Int: Int],
                                  govts: [Int: GovtRes], map: ReputationMap,
                                  missionShip: Bool = false) {
        if let v = govts[victim], v.startsDisabled { return }
        guard !missionShip else { return }
        var visited = Set<Int>()
        flood(kind, victim: victim, system: origin, weight: 1.0,
              reputation: &reputation, visited: &visited, govts: govts, map: map)
    }

    public static func crimeDelta(_ kind: CrimeKind, victim: Int, systemGovt owner: Int,
                                  govts: [Int: GovtRes]) -> Float {
        let victimGovt = govts[victim]
        let victimXeno = victimGovt?.xenophobic ?? false
        func pen(_ g: GovtRes?) -> Float { Float(g.map { kind.penalty(of: $0) } ?? 0) }
        if owner == -1 || govts[owner] == nil {
            if victim == -1 || victimGovt == nil {
                // gövt record 0, i.e. the first gövt.
                return pen(govts[firstGovernmentID]) * 0.5
            }
            return victimXeno ? -pen(victimGovt) * 0.5 : pen(victimGovt) * 0.25
        }
        let s = govts[owner]!
        if owner == victim { return pen(victimGovt) }
        if victim == -1 || victimGovt == nil {
            if s.xenophobic { return -pen(s) * 0.5 }
            if s.nosy { return pen(s) * 0.5 }
            return 0
        }
        guard GovtRelations.allied(victim, owner, govts: govts),
              !GovtRelations.hostileOrXenophobic(victim, owner, govts: govts) else {
            return -pen(s) * 0.5
        }
        return pen(victimGovt)
    }

    static let firstGovernmentID = 128

    private static func flood(_ kind: CrimeKind, victim: Int, system: Int, weight: Double,
                              reputation: inout [Int: Int], visited: inout Set<Int>,
                              govts: [Int: GovtRes], map: ReputationMap) {
        guard map.systems[system] != nil, !visited.contains(system) else { return }
        visited.insert(system)
        var changed = false
        for member in map.groups[system] ?? [system] {
            visited.insert(member)
            let d = crimeDelta(kind, victim: victim, systemGovt: map.govt(of: member), govts: govts)
                * Float(weight)
            guard abs(d) >= 1 else { continue }
            changed = true
            let current = Float(reputation[member] ?? 0)
            store(clamp(Int((current - d).rounded(.towardZero))), at: member, in: &reputation)
        }
        guard changed, let links = map.systems[system]?.links else { return }
        let next = weight * Double(spreadFactor)
        for link in links {
            flood(kind, victim: victim, system: map.root(of: link), weight: next,
                  reputation: &reputation, visited: &visited, govts: govts, map: map)
        }
    }

    static func store(_ value: Int, at system: Int, in reputation: inout [Int: Int]) {
        reputation[system] = value == 0 ? nil : value
    }

    // MARK: Missions (MS-10 owns which paths call these)

    /// 0x00440410: every system, no decay or clamp. +delta where owned by `govt`, -delta/2 hostile or xenophobic, +delta/2 allied; halves truncate, sum wraps at 16 bits.
    public static func applyMissionSuccess(govt: Int, delta: Int, to reputation: inout [Int: Int],
                                           govts: [Int: GovtRes], map: ReputationMap) {
        guard delta != 0 else { return }
        for id in map.ids {
            let owner = map.govt(of: id)
            let current = reputation[id] ?? 0
            if owner == govt {
                store(int16(current + delta), at: id, in: &reputation)
            } else if owner != -1 {
                let half = Float(delta) * 0.5
                if GovtRelations.hostileOrXenophobic(owner, govt, govts: govts) {
                    store(int16(Int((Float(current) - half).rounded(.towardZero))), at: id, in: &reputation)
                } else if GovtRelations.allied(owner, govt, govts: govts) {
                    store(int16(Int((Float(current) + half).rounded(.towardZero))), at: id, in: &reputation)
                }
            }
        }
    }

    /// 0x00440930: -trunc(delta/2) in systems `govt` owns.
    public static func applyMissionFailure(govt: Int, delta: Int, to reputation: inout [Int: Int],
                                           map: ReputationMap) {
        add(-(delta / 2), toSystemsOf: govt, in: &reputation, map: map)
    }

    /// Mission computer abort (0x00446150, Flags 0x0040): -5 × delta in systems `govt` owns.
    public static func applyMissionAbort(govt: Int, delta: Int, to reputation: inout [Int: Int],
                                         map: ReputationMap) {
        add(-5 * delta, toSystemsOf: govt, in: &reputation, map: map)
    }

    private static func add(_ delta: Int, toSystemsOf govt: Int, in reputation: inout [Int: Int],
                            map: ReputationMap) {
        guard delta != 0, govt != -1 else { return }
        for id in map.ids where map.govt(of: id) == govt {
            store(int16((reputation[id] ?? 0) + delta), at: id, in: &reputation)
        }
    }


    public enum CleanScope: Sendable {
        /// oütf ModType 21 with ModVal -1.
        case everywhere
        /// ModType 21; mission PayVal -10000 - n.
        case government(Int)
        /// PayVal -20000 - n.
        case alliesOf(Int)
        /// PayVal -30000 - n.
        case classmatesOf(Int)
    }

    /// 0x00427770, 0x00440750: cleaning only lifts negative reputation to 0.
    public static func clean(_ scope: CleanScope, in reputation: inout [Int: Int],
                             govts: [Int: GovtRes], map: ReputationMap) {
        for (id, value) in reputation where value < 0 {
            let owner = map.govt(of: id)
            let hit: Bool
            switch scope {
            case .everywhere:           hit = true
            case .government(let g):    hit = owner == g
            case .alliesOf(let g):      hit = GovtRelations.allied(owner, g, govts: govts)
            case .classmatesOf(let g):  hit = GovtRelations.shareClass(owner, g, govts: govts)
            }
            if hit { reputation[id] = nil }
        }
    }


    /// 0x004b4220 sets each system to its owner's InitialRec (independent 0), then 0x004cd4b0 overwrites with chär statuses: +status for allies, -status for hostile or xenophobe.
    public static func initial(statuses: [(govt: Int, status: Int)], govts: [Int: GovtRes],
                               map: ReputationMap) -> [Int: Int] {
        var rep: [Int: Int] = [:]
        for id in map.ids {
            let owner = map.govt(of: id)
            store(max(0, govts[owner]?.initialRecord ?? 0), at: id, in: &rep)
        }
        for entry in statuses where entry.govt >= 128 {
            for id in map.ids {
                let owner = map.govt(of: id)
                if GovtRelations.allied(owner, entry.govt, govts: govts) {
                    store(int16(entry.status), at: id, in: &rep)
                } else if GovtRelations.hostileOrXenophobic(owner, entry.govt, govts: govts) {
                    store(int16(-entry.status), at: id, in: &rep)
                }
            }
        }
        return rep
    }

    /// Seeds per-system reputations for a pilot saved under the old
    /// per-government model: each system takes the record its owning
    /// government held there (`standing(govt, system)`), an independent system
    /// 0, clamped to ±32000. This is the "migration default" user decision in
    /// ENGINE_RULES.md (Q-EC-10).
    public static func migrated(map: ReputationMap,
                                standing: (_ govt: Int, _ system: Int) -> Int) -> [Int: Int] {
        var rep: [Int: Int] = [:]
        for id in map.ids {
            let owner = map.govt(of: id)
            guard owner != -1 else { continue }
            store(clamp(standing(owner, id)), at: id, in: &rep)
        }
        return rep
    }
}
