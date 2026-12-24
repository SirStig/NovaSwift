import Foundation

extension NovaGame {
    /// oütf ModType 27: cap = base.max × owned expanders pointing at this outfit.
    /// With none owned, base.max stands. base.max 0 = unlimited.
    public func effectiveMaxInstallable(of outfitID: Int, ownedOutfits: [Int: Int]) -> Int {
        guard let base = outfit(outfitID)?.maxInstallable else { return 0 }
        guard base > 0 else { return 0 }   // 0 = unlimited, never capped

        var expanders = 0
        for (ownedID, count) in ownedOutfits where count > 0 {
            if outfit(ownedID)?.increasesMaxOf.contains(outfitID) ?? false {
                expanders += count
            }
        }
        return expanders >= 1 ? base * expanders : base
    }
}
