import Foundation

@inline(__always) private func pi16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (Int(d[b]) << 8) | Int(d[b + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}
@inline(__always) private func pi32(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    return Int(Int32(bitPattern: v))
}
@inline(__always) private func pu16(_ d: Data, _ off: Int) -> UInt16 {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let b = d.startIndex + off
    return UInt16(d[b]) << 8 | UInt16(d[b + 1])
}
@inline(__always) private func pcstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
    guard off >= 0, off < d.count else { return "" }
    let start = d.startIndex + off, end = min(start + maxLen, d.endIndex)
    var bytes: [UInt8] = []; var i = start
    while i < end, d[i] != 0 { bytes.append(d[i]); i += 1 }
    return String(macRoman: bytes)
}

// MARK: përs — a named AI personality the player can encounter

/// përs. Offsets checked against all 516 shipped records. GrantCount@310 and GrantProb@312 are the reverse of the Bible's order (0x004bd3c0).
public struct PersRes {
    public let id: Int
    public let name: String
    /// @0: -1 anywhere; 128-2175 system; 9999-10255 govt; 15000-15255 ally; 20000-20255 not govt; 25000-25255 enemy.
    public let linkSyst: Int
    /// @2, -1 = independent.
    public let govt: Int
    /// @4: 1 wimpy trader ... 4 interceptor.
    public let aiType: Int
    /// @6: 1 close ... 3 far.
    public let aggression: Int
    /// As the loader stores it: 1 and 2 kept, 3+ becomes 4, below 1 becomes 1.
    public var aggressionLevel: Int { aggression >= 3 ? 4 : max(1, aggression) }
    /// @8: flee at this shield percent.
    public let coward: Int
    /// @10: shïp id.
    public let shipType: Int
    /// Extra weapons on top of the hull's stock fit. @12-19 / @20-27 / @28-35.
    public let weapType: [Int]
    public let weapCount: [Int]
    public let ammoLoad: [Int]
    /// @36 (int32), ±25%.
    public let credits: Int
    /// @40: percent (100 = stock, <0 = invincible). In the original a positive value also scales armor.
    public let shieldMod: Int
    /// @42: PICT for the comms dialog.
    public let hailPict: Int
    /// @44: 1-based index into STR# 7100.
    public let commQuote: Int
    /// @46: 1-based index into STR# 7101, radio message gated by flags.
    public let hailQuote: Int
    /// @48: mïsn id offered on hail or board.
    public let linkMission: Int
    /// @50.
    public let flags: UInt16
    /// Payload +0x17e, runtime +0x16: 0x0001 spawns with no fuel (0x004235c0).
    public let flags2: UInt16
    /// @52: NCB test.
    public let activeOn: String
    /// @308: oütf ItemClass, 0/-1 = none.
    public let grantClass: Int
    /// @312, percent.
    public let grantProb: Int
    /// @310: actual count is GrantCount/2...GrantCount.
    public let grantCount: Int
    /// @378: 15-bit RGB tint; 0 = neutral (0x0046e470).
    public let color: Int

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Person \(r.id)" : r.name
        let d = r.data
        linkSyst = pi16(d, 0)
        govt = pi16(d, 2)
        aiType = pi16(d, 4)
        aggression = pi16(d, 6)
        coward = pi16(d, 8)
        shipType = pi16(d, 10)
        weapType = (0..<4).map { pi16(d, 12 + $0 * 2) }
        weapCount = (0..<4).map { pi16(d, 20 + $0 * 2) }
        ammoLoad = (0..<4).map { pi16(d, 28 + $0 * 2) }
        credits = pi32(d, 36)
        shieldMod = pi16(d, 40)
        hailPict = pi16(d, 42)
        commQuote = pi16(d, 44)
        hailQuote = pi16(d, 46)
        linkMission = pi16(d, 48)
        flags = pu16(d, 50)
        activeOn = pcstr(d, 52, 255)
        // The original's loader voids the whole grant for a class below 1.
        let itemClass = pi16(d, 308)
        grantClass = itemClass < 1 ? -1 : itemClass
        grantCount = itemClass < 1 ? 0 : max(0, pi16(d, 310))
        grantProb = itemClass < 1 ? 0 : min(100, max(0, pi16(d, 312)))
        flags2 = pu16(d, 382)
        color = Int(pu16(d, 378))
    }

    public var grantsLoot: Bool { grantClass > 0 && grantProb > 0 && grantCount > 0 }

    public var holdsGrudge: Bool { flags & 0x0001 != 0 }
    public var usesEscapePod: Bool { flags & 0x0002 != 0 }
    public var hailQuoteWhenGrudge: Bool { flags & 0x0004 != 0 }
    public var hailQuoteWhenLikes: Bool { flags & 0x0008 != 0 }
    public var hailQuoteWhenAttacking: Bool { flags & 0x0010 != 0 }
    public var hailQuoteWhenDisabled: Bool { flags & 0x0020 != 0 }
    /// Swapped for the mission's special ship, at the same spot.
    public var replacedByMissionShip: Bool { flags & 0x0040 != 0 }
    public var quoteOnce: Bool { flags & 0x0080 != 0 }
    public var deactivateAfterMission: Bool { flags & 0x0100 != 0 }
    public var offerMissionOnBoard: Bool { flags & 0x0200 != 0 }
    public var noQuoteWithoutMission: Bool { flags & 0x0400 != 0 }
    public var leaveAfterMission: Bool { flags & 0x0800 != 0 }
    public var showsDisasterInfo: Bool { flags & 0x8000 != 0 }
}

extension NovaGame {
    public func pers(_ id: Int) -> PersRes? { resources.resource(NovaType.pers, id).map(PersRes.init) }
    public func perses() -> [PersRes] { resources.resources(of: NovaType.pers).map(PersRes.init) }

    public func outfits(ofClass itemClass: Int) -> [Int] {
        guard itemClass > 0 else { return [] }
        return outfits().filter { $0.itemClass == itemClass }.map(\.id).sorted()
    }

    public func personBoardingGrant(_ pers: PersRes, seed: UInt64) -> [Int] {
        guard pers.grantsLoot else { return [] }
        let pool = outfits(ofClass: pers.grantClass)
        guard !pool.isEmpty else { return [] }
        var h = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        func next() -> UInt64 { h ^= h << 13; h ^= h >> 7; h ^= h << 17; return h }

        if Int(next() % 100) >= pers.grantProb { return [] }   // GrantProb% chance
        let lo = max(1, pers.grantCount / 2)
        let span = max(0, pers.grantCount - lo)
        let n = lo + (span > 0 ? Int(next() % UInt64(span + 1)) : 0)
        return (0..<n).map { _ in pool[Int(next() % UInt64(pool.count))] }
    }
}
