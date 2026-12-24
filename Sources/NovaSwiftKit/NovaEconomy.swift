import Foundation

// The spaceport economy layer: what a `spöb` sells and at what price. This adds
// only *derived* views on top of the already-decoded resources — the raw byte
// layout stays owned by `NovaModels.swift`. Everything here is additive
// (extensions + small value types), so the interaction/landing UI can read a
// planet's market, outfitter and shipyard without new field decoding.
//
// All offsets are big-endian and verified against the real game data (see
// docs/reverse-engineering/DATA_FORMAT.md): the `spöb` `flags` word (@6) packs both the six standard
// commodity price levels (one nibble each in the upper 24 bits, Food first) and
// the service bits (low byte); `chär` holds the starting pilot. The standard
// commodity base prices are scenario data: the original reads each one from a
// single `STR ` override (9300-9305) when present, else from `STR# 4004`
// entries 1-6 (`Ship_InitGameplayDataTables` 0x004b0c20) — see
// `NovaGame.commodityBasePrice(_:)`.

// MARK: Local big-endian helpers (the ones in NovaModels are file-private)

@inline(__always) private func be16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (Int(d[b]) << 8) | Int(d[b + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func be32(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    return Int(Int32(bitPattern: v))
}


public enum Commodity: Int, CaseIterable, Sendable {
    case food = 0, industrial, medical, luxury, metal, equipment

    /// `STR# 4000` index; mission cargo uses ids >= 6.
    public var cargoID: Int { rawValue }

    public var fallbackName: String {
        switch self {
        case .food:       return "Food"
        case .industrial: return "Industrial"
        case .medical:    return "Medical Supplies"
        case .luxury:     return "Luxury Goods"
        case .metal:      return "Metal"
        case .equipment:  return "Equipment"
        }
    }

    public var fallbackBasePrice: Int {
        switch self {
        case .food:       return 75
        case .industrial: return 350
        case .medical:    return 750
        case .luxury:     return 900
        case .metal:      return 200
        case .equipment:  return 550
        }
    }

    /// 0x0048c730: low = trunc(base / scale), high = trunc(base × scale), each at least 5.
    public static func prices(base: Int, scale: Float = 1.25) -> (low: Int, medium: Int, high: Int) {
        let low = Int((Float(base) / scale).rounded(.towardZero))
        let high = Int((Float(base) * scale).rounded(.towardZero))
        return (max(5, low), max(5, base), max(5, high))
    }

    public static func standard(cargoID: Int) -> Commodity? { Commodity(rawValue: cargoID) }
}

public enum PriceLevel: Int, Sendable, Equatable {
    case notTraded = 0, low, medium, high

    /// Bits tested 1, 2, 4 in order, so 6 reads medium; 0 or 8 = not traded (0x00469d30).
    public init(nibble: Int) {
        if nibble & 1 != 0 { self = .low }
        else if nibble & 2 != 0 { self = .medium }
        else if nibble & 4 != 0 { self = .high }
        else { self = .notTraded }
    }

    public var isTraded: Bool { self != .notTraded }

    public var label: String {
        switch self {
        case .notTraded: return "—"
        case .low:       return "Low"
        case .medium:    return "Med"
        case .high:      return "High"
        }
    }
}

// MARK: - spöb services & prices (derived from the flags word)

extension SpobRes {
    public var canLand: Bool               { flags & 0x01 != 0 }
    public var hasCommodityExchange: Bool  { flags & 0x02 != 0 }
    public var hasOutfitter: Bool          { flags & 0x04 != 0 }
    public var hasShipyard: Bool           { flags & 0x08 != 0 }
    public var isStation: Bool             { flags & 0x10 != 0 }
    public var isUninhabited: Bool         { flags & 0x20 != 0 }
    public var hasBar: Bool                { flags & 0x40 != 0 }
    public var landsOnlyWhenDestroyed: Bool { flags & 0x80 != 0 }

    /// 0x0046e440: canLand, not a gate, `destroyed` matching Flags 0x0080.
    public func usableForTravel(destroyed: Bool) -> Bool {
        canLand && !isGate && destroyed == landsOnlyWhenDestroyed
    }

    public var isLandable: Bool { canLand || (landingPictID > 0 && landingPictID != 0xFFFF) }

    /// Nibbles in the upper 24 bits of `flags`, Food highest.
    public func priceLevel(_ commodity: Commodity) -> PriceLevel {
        let shift = UInt32(28 - 4 * commodity.rawValue)
        return PriceLevel(nibble: Int((flags >> shift) & 0xF))
    }
}


extension NovaGame {
    public func startingChar() -> CharRes? {
        resources.resources(of: NovaType.char).min { $0.id < $1.id }.map(CharRes.init)
    }

    public func commodityName(_ commodity: Commodity) -> String {
        // `STR ` 9000+i wins over STR# 4000 entry i+1 (0x004c7040).
        return commodityDisplayName(commodity.rawValue) ?? commodity.fallbackName
    }

    /// `STR ` (not `STR#`): the original checks these as per-id overrides.
    public func singleString(_ id: Int) -> String? {
        guard let d = resources.resource(FourCharCode("STR ")!, id)?.data, !d.isEmpty else { return nil }
        let length = Int(d[d.startIndex])
        guard length > 0, d.count >= 1 + length else { return nil }
        let raw = d.subdata(in: (d.startIndex + 1)..<(d.startIndex + 1 + length))
        return String(macRoman: raw)
    }

    /// `STR ` 9300+index, else `STR# 4004` entry index+1.
    public func commodityBasePrice(_ commodity: Commodity) -> Int {
        let raw = singleString(9300 + commodity.rawValue)
            ?? stringList(4004).flatMap { list in
                commodity.rawValue < list.strings.count ? list.strings[commodity.rawValue] : nil
            }
        guard let raw, let value = Self.stringToNum(raw) else { return commodity.fallbackBasePrice }
        return value
    }

    /// Truncated to 16 bits as stored.
    static func stringToNum(_ s: String) -> Int? {
        var chars = Substring(s.trimmingCharacters(in: .whitespaces))
        var negative = false
        if let sign = chars.first, sign == "-" || sign == "+" {
            negative = sign == "-"
            chars = chars.dropFirst()
        }
        let digits = chars.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        var value = 0
        for d in digits { value = (value &* 10 &+ Int(String(d))!) & 0xFFFF }
        let int16 = Int(Int16(truncatingIfNeeded: value))
        return negative ? -int16 : int16
    }

    public func commodityPrices(_ commodity: Commodity) -> (low: Int, medium: Int, high: Int) {
        Commodity.prices(base: commodityBasePrice(commodity))
    }

    /// Eight SpecialTech slots: @14/@16/@18 and @1092-@1100.
    public func spobSpecialTech(_ spobID: Int) -> [Int] {
        guard let d = resources.resource(NovaType.spob, spobID)?.data else { return [] }
        let offsets = [14, 16, 18, 1092, 1094, 1096, 1098, 1100]
        return offsets.filter { $0 + 2 <= d.count }.map { be16(d, $0) }.filter { $0 > 0 }
    }

    /// `TechLevel` <= 0 means never stocked (oütf #342 is a placeholder); only an exact SpecialTech match stocks it.
    public func sells(techLevel: Int, at spob: SpobRes) -> Bool {
        guard techLevel > 0 else { return spobSpecialTech(spob.id).contains(techLevel) }
        return techLevel <= spob.techLevel || spobSpecialTech(spob.id).contains(techLevel)
    }

    public func commodityMarket(at spob: SpobRes) -> [(commodity: Commodity, level: PriceLevel, price: Int)] {
        guard spob.hasCommodityExchange else { return [] }
        return Commodity.allCases.compactMap { c in
            let level = spob.priceLevel(c)
            guard level.isTraded else { return nil }
            let prices = commodityPrices(c)
            let price: Int
            switch level {
            case .low:       price = prices.low
            case .medium:    price = prices.medium
            case .high:      price = prices.high
            case .notTraded: return nil
            }
            return (c, level, price)
        }
    }

    /// `day` nil skips `BuyRandom`. Owned items skip the roll (0x0046a220).
    public func outfitsSold(at spob: SpobRes, day: Int? = nil, owned: Set<Int> = []) -> [OutfRes] {
        outfitList(at: spob, day: day, owned: Dictionary(uniqueKeysWithValues: owned.map { ($0, 1) }),
                   availabilityPasses: { _ in true }, requirePasses: { _ in true })
    }

    /// 0x0046a220, original test order: (1) Flags2 0x0400 spöb with one owned and oütf 0x0008 clear, or TechLevel in stellar tech/specials; (2) if none owned, Availability (0x4000), Require (0x0100), BuyRandom (< 1 never); (3) 0x0800 owned forces in; (4) 0x1000 hides higher ids of equal DispWeight; sort DispWeight desc, id.
    public func outfitList(at spob: SpobRes, day: Int?, owned: [Int: Int],
                           availabilityPasses: (OutfRes) -> Bool,
                           requirePasses: (OutfRes) -> Bool) -> [OutfRes] {
        guard spob.hasOutfitter else { return [] }
        let special = spobSpecialTech(spob.id)
        var listed: [OutfRes] = []
        for o in outfits().sorted(by: { $0.id < $1.id }) {
            let count = owned[o.id] ?? 0
            var available = spob.buysAnyOutfit && count > 0 && !o.cannotBeSold
            if o.techLevel >= 0, o.techLevel < 0x7fff,
               spob.techLevel >= o.techLevel || special.contains(o.techLevel) { available = true }
            if available, o.flags & 0x4000 != 0, count < 1 { available = availabilityPasses(o) }
            if available, o.flags & 0x0100 != 0, count < 1 { available = requirePasses(o) }
            if available, count < 1, let day {
                available = Self.stocked(buyRandom: o.buyRandom,
                                         roll: Self.dailyStockRoll(day: day, itemID: o.id, salt: 0))
            }
            if o.ignoresRequirements, count > 0 { available = true }
            if available { listed.append(o) }
        }
        // Flags 0x1000, in id order, so a suppressed item no longer suppresses.
        var hidden = Set<Int>()
        for (i, o) in listed.enumerated() where o.suppressesHigherIDsAtSameWeight && !hidden.contains(o.id) {
            for later in listed[(i + 1)...] where later.displayWeight == o.displayWeight { hidden.insert(later.id) }
        }
        return listed.filter { !hidden.contains($0.id) }.sorted {
            $0.displayWeight != $1.displayWeight ? $0.displayWeight > $1.displayWeight : $0.id < $1.id
        }
    }

    /// `redraws`: same-day re-rolls; buying a ship redraws its class (0x00492f30).
    public func shipsSold(at spob: SpobRes, day: Int? = nil,
                          redraws: (Int) -> Int = { _ in 0 }) -> [ShipRes] {
        guard spob.hasShipyard else { return [] }
        return shipyardList(at: spob, hire: false, stocked: { ship in
            guard let day else { return true }
            return Self.stocked(buyRandom: ship.buyRandom,
                                roll: Self.dailyStockRoll(day: day, itemID: ship.id, salt: 1,
                                                          redraw: redraws(ship.id)))
        }, availabilityPasses: { _ in true }, requirePasses: { _ in true })
    }

    /// 0x00469e90 (`hire` = bar): TechLevel >= 0 and within tech/special, then daily roll; Flags3 0x0200 hides on failed Require, 0x0100 on Availability, 0x4000 hides later ids of equal DispWeight. Sort DispWeight desc, id. No shipyard flag checked.
    public func shipyardList(at spob: SpobRes, hire: Bool, stocked: (ShipRes) -> Bool,
                             availabilityPasses: (ShipRes) -> Bool,
                             requirePasses: (ShipRes) -> Bool) -> [ShipRes] {
        let special = spobSpecialTech(spob.id)
        var eligible = ships().sorted { $0.id < $1.id }.filter { s in
            guard s.techLevel >= 0, s.techLevel <= spob.techLevel || special.contains(s.techLevel) else { return false }
            guard stocked(s) else { return false }
            if s.flags3 & 0x0200 != 0, !requirePasses(s) { return false }
            if s.flags3 & 0x0100 != 0, !availabilityPasses(s) { return false }
            return true
        }
        var hidden = Set<Int>()
        for (i, s) in eligible.enumerated() where s.flags3 & 0x4000 != 0 && !hidden.contains(s.id) {
            for later in eligible[(i + 1)...] where later.displayWeight == s.displayWeight {
                hidden.insert(later.id)
            }
        }
        eligible.removeAll { hidden.contains($0.id) }
        return eligible.sorted {
            $0.displayWeight != $1.displayWeight ? $0.displayWeight > $1.displayWeight : $0.id < $1.id
        }
    }

    public static func hireable(_ ship: ShipRes, day: Int, redraw: Int = 0) -> Bool {
        stocked(buyRandom: ship.hireRandom,
                roll: dailyStockRoll(day: day, itemID: ship.id, salt: 2, redraw: redraw))
    }

    public static func stocked(buyRandom chance: Int, roll: Int) -> Bool {
        chance >= 1 && roll <= chance
    }

    /// 1...100; salt 0 outfit, 1 shipyard, 2 hire. The original redraws one roll per item daily (0x00466cb0); derived from the day so nothing is saved.
    public static func dailyStockRoll(day: Int, itemID: Int, salt: Int, redraw: Int = 0) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037            // FNV-1a offset basis
        for value in [day, itemID, salt, redraw] {
            for byte in withUnsafeBytes(of: Int64(value).bigEndian, Array.init) {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211                 // FNV-1a prime
            }
        }
        return Int(hash % 100) + 1
    }
}
