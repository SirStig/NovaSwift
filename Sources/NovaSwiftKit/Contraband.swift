import Foundation

// Contraband & scan-fine mechanics (EV Nova `gövt.ScanMask` / `ScanFine` /
// `SmugPenalty`). A government polices the cargo and equipment whose own
// `ScanMask` shares a set bit with the government's `ScanMask`. When one of its
// ships scans the player and finds such an item — and the player isn't yet
// criminal enough to simply be attacked — it fines him.
//
// Ground truth (EV Nova Bible):
//   ScanMask   "If any of the 1 bits in a government's ScanMask field match any
//              of the 1 bits in a mission's [/jünk/oütf] ScanMask field, that
//              government will consider that cargo illegal."
//   ScanFine   ">=1 fine this amount; 0 no fine, just a warning; -1 and below
//              fine this % of the player's cash."
//   SmugPenalty "The amount of evilness a player gains for being detected
//              smuggling illegal cargo (defined in a mïsn resource)."

public enum Contraband {
    /// 0x00401800 (EC-15): only SmugPenalty ≠ 0 govts scan, then `Rand(100) <= 75`, rolled only past that gate. Caller checks behavior 3/4 within 100 px (AI-24).
    public static func scanFires(smugglePenalty: Int, rand100: () -> Int) -> Bool {
        smugglePenalty != 0 && rand100() <= 75
    }

    public static func matches(_ itemMask: UInt16, _ govtMask: UInt16) -> Bool {
        itemMask != 0 && govtMask != 0 && (itemMask & govtMask) != 0
    }

    /// Flat fines are capped at `cash`. Negative: `trunc(cash × -ScanFine × 0.0001) × 100`, at least 1 (0x00401800).
    public static func fine(scanFine: Int, cash: Int) -> (amount: Int, warningOnly: Bool) {
        let cash = max(0, cash)
        if scanFine == 0 { return (0, true) }
        if scanFine >= 1 { return (min(scanFine, cash), false) }
        let amount = max(1, Int(Double(cash) * Double(-scanFine) * 1e-4) * 100)
        return (min(amount, cash), false)
    }
}

extension NovaGame {
    public func governmentScanMask(_ govtID: Int) -> UInt16 { govt(govtID)?.scanMask ?? 0 }

    public func isOutfitContraband(_ outfitID: Int, to govtID: Int) -> Bool {
        guard let o = outfit(outfitID) else { return false }
        return Contraband.matches(o.scanMask, governmentScanMask(govtID))
    }

    /// Standard commodities have no `jünk` record, so are never contraband.
    public func isCargoContraband(_ cargoID: Int, to govtID: Int) -> Bool {
        guard let j = junk(cargoID) else { return false }
        return Contraband.matches(j.scanMask, governmentScanMask(govtID))
    }

    public func isMissionCargoContraband(_ missionID: Int, to govtID: Int) -> Bool {
        guard let m = mission(missionID), m.scanMask != 0 else { return false }
        return Contraband.matches(UInt16(truncatingIfNeeded: m.scanMask), governmentScanMask(govtID))
    }
}
