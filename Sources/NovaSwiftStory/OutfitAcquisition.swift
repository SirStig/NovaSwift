import Foundation
import NovaSwiftKit

// Campaign effects of acquiring an outfit (ModType 16 map, 21 clean record). `OnPurchase` is excluded: it fires only for shop purchases.

extension PlayerState {
    /// Idempotent. Returns systems a map reached, for nebula OnExplore.
    @discardableResult
    public mutating func applyOutfitAcquisition(_ o: OutfRes, game: NovaGame, fromSystem: Int) -> [Int] {
        // Hidden systems stop the flood.
        var reached: [Int] = []
        let me = self
        for modVal in o.mapModVals {
            let order = game.mapRevealOrder(modVal: modVal, from: fromSystem) { id in
                guard let test = game.system(id)?.visibility, !test.isEmpty else { return true }
                return NCBTest(test).evaluate(me)
            }
            chartSystems(order)
            reached += order
        }
        // -1 = everywhere.
        for govt in o.cleanRecordGovts {
            cleanLegalRecord(govt == -1 ? .everywhere : .government(govt), game: game)
        }
        return reached
    }
}
