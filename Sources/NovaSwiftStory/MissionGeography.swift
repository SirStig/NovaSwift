import Foundation
import NovaSwiftKit

/// Galaxy tables for the mission rules, memoized since a fresh `StoryEngine` is built per event. Govt ids below 128 are independent (-1).
struct MissionGeography {
    struct Stellar {
        let id: Int
        let system: Int?
        let govt: Int
        let flags: UInt32
        let flags2: UInt32
        let x: Int, y: Int
        let name: String
    }

    struct System {
        let id: Int
        let x: Int, y: Int
        let links: [Int]
        let spobs: [Int]
        let govt: Int
        let visibility: String
    }

    let stellars: [Int: Stellar]
    let stellarIDs: [Int]
    let systems: [Int: System]
    let govts: [Int: GovtRes]
    /// Lowest-id system at the same map position; the original treats twins as one place.
    let twinRoot: [Int: Int]
    let twinGroups: [Int: [Int]]

    static func of(_ game: NovaGame) -> MissionGeography {
        game.memo("NovaSwiftStory.MissionGeography") { MissionGeography(game: game) }
    }

    private init(game: NovaGame) {
        var systems: [Int: System] = [:]
        var spobSystem: [Int: Int] = [:]
        for s in game.systems() {
            systems[s.id] = System(id: s.id, x: s.x, y: s.y, links: s.links.filter { $0 >= 128 },
                                   spobs: s.spobs.filter { $0 >= 128 },
                                   govt: s.government >= 128 ? s.government : -1,
                                   visibility: s.visibility)
            for sp in s.spobs where sp >= 128 && spobSystem[sp] == nil { spobSystem[sp] = s.id }
        }
        var stellars: [Int: Stellar] = [:]
        for sp in game.spobs() {
            stellars[sp.id] = Stellar(id: sp.id, system: spobSystem[sp.id],
                                      govt: sp.government >= 128 ? sp.government : -1,
                                      flags: sp.flags, flags2: sp.flags2,
                                      x: sp.x, y: sp.y, name: sp.name)
        }
        var root: [Int: Int] = [:]
        var groups: [Int: [Int]] = [:]
        var byPosition: [String: Int] = [:]
        for id in systems.keys.sorted() {
            let s = systems[id]!
            let key = "\(s.x),\(s.y)"
            let r = byPosition[key] ?? id
            byPosition[key] = r
            root[id] = r
            groups[r, default: []].append(id)
        }
        var govts: [Int: GovtRes] = [:]
        for g in game.govts() { govts[g.id] = g }
        self.stellars = stellars
        self.stellarIDs = stellars.keys.sorted()
        self.systems = systems
        self.govts = govts
        self.twinRoot = root
        self.twinGroups = groups
    }

    func root(_ system: Int?) -> Int? { system.flatMap { twinRoot[$0] ?? $0 } }

    // MARK: Government relations (0x0046bc90, 0x0046bdf0, 0x0046bff0)

    /// Derelicts (Flags 0x0800) ally with no one.
    func allied(_ a: Int, _ b: Int) -> Bool { GovtRelations.allied(a, b, govts: govts) }

    func hostileOrXenophobic(_ a: Int, _ b: Int) -> Bool { GovtRelations.hostileOrXenophobic(a, b, govts: govts) }

    func shareClass(_ a: Int, _ b: Int) -> Bool { GovtRelations.shareClass(a, b, govts: govts) }


    /// 0x0046efd0: same id, or same spot and name.
    func equivalent(_ a: Int?, _ b: Int?) -> Bool {
        guard let a, let b else { return false }
        if a == b { return true }
        guard let sa = stellars[a], let sb = stellars[b] else { return false }
        return sa.x == sb.x && sa.y == sb.y && sa.name == sb.name
    }

    func usableForTravel(_ s: Stellar, destroyed: Bool) -> Bool {
        guard s.flags & 0x0001 != 0, s.flags2 & 0x3000 == 0 else { return false }
        return destroyed == (s.flags & 0x0080 != 0)
    }

    /// 0x00468b50: not in or adjacent to the reference's system or twins, and present in every twin of its own.
    func validRandomDestination(_ candidate: Int, reference: Int?) -> Bool {
        guard let c = stellars[candidate], let cSys = c.system else { return false }
        func persistent() -> Bool {
            let group = twinGroups[root(cSys) ?? cSys] ?? [cSys]
            return group.allSatisfy { systems[$0]?.spobs.contains(candidate) ?? false }
        }
        guard let reference, let r = stellars[reference], let rSys = r.system else { return persistent() }
        if cSys == rSys { return false }
        let cRoot = root(cSys), rRoot = root(rSys)
        if cRoot == rRoot { return false }
        if systems[cSys]?.links.contains(where: { root($0) == rRoot }) == true { return false }
        if systems[rSys]?.links.contains(where: { root($0) == cRoot }) == true { return false }
        return persistent()
    }
}
