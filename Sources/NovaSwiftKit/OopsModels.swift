import Foundation

// Typed decoder for `öops` — the Bible's "disaster" resource, explicitly
// documented as a misnomer: "these occurrences simply affect the price of a
// single commodity at a planet or station, for good or bad" (lines 1792-1819).
// A scripted, timed price-modifier event for one of the six standard
// commodities (`Commodity` in NovaEconomy.swift) — not a catastrophe with any
// other gameplay effect.
//
// Byte layout (TMPL #512, `Templates.rsrc`, 282 bytes total) — confirmed
// against all 19 real records in `Nova Data 2.rez` (ids 128-146):
// `Stellar`@0 (RSID, 2B) `Commodity`@2 (CASR 6-case enum, 2B) `PriceDelta`@4
// (2B) `Duration`@6 (2B) `Freq`@8 (2B) `ActivateOn`@10 (n100/NCB Test, 256B)
// `[unused]`@266 (F010, 16B).

// MARK: Byte helpers (big-endian, bounds-safe; file-private, matching the

@inline(__always) private func oi16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    let v = (Int(d[base]) << 8) | Int(d[base + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func ocstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
    guard off >= 0, off < d.count else { return "" }
    let start = d.startIndex + off
    let end = min(start + maxLen, d.endIndex)
    var bytes: [UInt8] = []
    var i = start
    while i < end {
        let b = d[i]
        if b == 0 { break }
        bytes.append(b)
        i += 1
    }
    return String(macRoman: bytes)
}

/// A "disaster": a scripted, per-day-rolled price-modifier event for one
/// standard commodity at a stellar (or galaxy-wide). The resource's own
/// `name` doubles as the in-UI label shown in the commodity exchange dialog
/// while it's active (Bible). Verified against `öops` 128 "An enormous food
/// surplus".
public struct OopsRes {
    public let id: Int
    public let name: String

    /// @0: spöb id (128-1628), -1 = any stellar, -2 = news only with no price effect.
    public let stellar: Int
    /// `Commodity`@2 — which of the six standard commodities to affect (0 =
    /// food ... 5 = equipment). The Bible's own `CASR` enum for this field is
    /// a closed six-way choice; every real record stays in 0-5
    /// §4's resolved question). Use `commodityEnum` for the typed value.
    public let commodity: Int
    /// @4: added to the price (negative lowers it).
    public let priceDelta: Int
    /// @6: days.
    public let duration: Int
    /// @8: percent chance per day.
    public let freq: Int
    /// @10, 256B: NCB test expression. Blank = no gate.
    public let activateOn: String

    public var commodityEnum: Commodity? { Commodity(rawValue: commodity) }
    /// -1: each activation picks one random inhabited stellar (0x00424f90), not all of them.
    public var picksRandomStellar: Bool { stellar == -1 }
    public var isNewsOnly: Bool { stellar == -2 }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Oops \(r.id)" : r.name
        let d = r.data
        stellar = oi16(d, 0)
        commodity = oi16(d, 2)
        priceDelta = oi16(d, 4)
        duration = oi16(d, 6)
        freq = oi16(d, 8)
        activateOn = ocstr(d, 10, 256)
    }
}

extension NovaGame {
    public func oops(_ id: Int) -> OopsRes? {
        resources.resource(NovaType.oops, id).map(OopsRes.init)
    }
    public func oopses() -> [OopsRes] {
        resources.resources(of: NovaType.oops).map(OopsRes.init)
    }

}
