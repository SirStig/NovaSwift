import NovaSwiftKit
import NovaSwiftEngine

/// Separate from tech gating, which hides fully; here the default is shown but unbuyable.
public enum LockState: Equatable, Sendable {
    case available
    case locked
    case hidden
}

extension NovaGame {
    /// Contribute bits from ship, outfits, and active ranks/cröns; must match `StoryEngine.activeContributeBits()`.
    public func contributedBits(pilot: PlayerState) -> UInt64 {
        var bits: UInt64 = ship(pilot.shipType)?.contribute ?? 0
        for (outfitID, qty) in pilot.ownedOutfits where qty > 0 {
            bits |= outfit(outfitID)?.contribute ?? 0
        }
        for rankID in pilot.activeRanks {
            bits |= rank(rankID)?.contribute ?? 0
        }
        for (cronID, rt) in pilot.cronRuntime where rt.contributes {
            bits |= cron(cronID)?.contribute ?? 0
        }
        return bits
    }

    /// 0x00491950. RequireGovt bands: 128-383 enforce only at that govt/ally; 1128-1383 also at independents; 2128-2383 waive at govt/ally, enforce elsewhere;
    /// 3128-3383 also waive at independents. Outside the bands, always enforced. Allied = 0x0046bc90.
    func requireBitsEnforced(_ requireGovt: Int, at spob: SpobRes) -> Bool {
        let table = RankPrivilege.govtTable(self)
        let independent = spob.government == -1
        func hereOrAlly(_ g: Int) -> Bool {
            spob.government == g || (!independent && GovtRelations.allied(spob.government, g, govts: table))
        }
        switch requireGovt {
        case 128...383:   return hereOrAlly(requireGovt)
        case 1128...1383: return independent || hereOrAlly(requireGovt - 1000)
        case 2128...2383: return !hereOrAlly(requireGovt - 2000)
        case 3128...3383: return !(independent || hereOrAlly(requireGovt - 3000))
        default:          return true
        }
    }

    public func lockState(for item: OutfRes, pilot: PlayerState, at spob: SpobRes, diplomacy: Diplomacy) -> LockState {
        // Note: `ignoresRequirements` (Bible `Flags` 0x0800) is sell-side only
        // ("can be sold anywhere, regardless of tech level, requirements, or
        // mission bits") — it does not waive the buy-side Require/Availability
        // gate here.
        // Owning one does not skip tech, Require or Availability (0x00491950; EC-12).
        let availOK = outfitAvailabilityPasses(item, pilot: pilot)
        let requireOK = outfitRequirePasses(item, pilot: pilot, at: spob, diplomacy: diplomacy)
        if availOK && requireOK { return .available }
        return item.hidesWhenLocked ? .hidden : .locked
    }

    public func outfitAvailabilityPasses(_ item: OutfRes, pilot: PlayerState) -> Bool {
        NCBTest(item.availBits).evaluate(pilot)
    }

    public func outfitRequirePasses(_ item: OutfRes, pilot: PlayerState, at spob: SpobRes, diplomacy: Diplomacy) -> Bool {
        !requireBitsEnforced(item.requireGovt, at: spob)
            || (item.require & contributedBits(pilot: pilot)) == item.require
    }

    public func lockState(for item: ShipRes, pilot: PlayerState) -> LockState {
        if pilot.shipType == item.id { return .available }
        let availOK = NCBTest(item.availBits).evaluate(pilot)
        let requireOK = (item.require & contributedBits(pilot: pilot)) == item.require
        if availOK && requireOK { return .available }
        // 0x00469e90: 0x0200 hides on failed Require, 0x0100 on failed Availability.
        if item.flags3 & 0x0200 != 0, !requireOK { return .hidden }
        if item.flags3 & 0x0100 != 0, !availOK { return .hidden }
        return .locked
    }
}
