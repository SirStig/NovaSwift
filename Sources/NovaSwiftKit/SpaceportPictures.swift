import Foundation

extension NovaGame {
    /// `CustPicID` when >= 128, else `Graphic + 10000` (0x0048e970). May not exist.
    public func landscapePictID(for spob: SpobRes) -> Int {
        spob.landingPictID >= 128 && spob.landingPictID != 0xFFFF ? spob.landingPictID : spob.graphicRaw + 10000
    }

    public func outfitPictID(_ outfit: OutfRes) -> Int { outfit.id - 128 + 6000 }

    /// PICT id - 128 + 5000. Only base hulls have one; variants borrow from the lowest-numbered hull with the same display name.
    public func shipPictID(for ship: ShipRes) -> Int? {
        let own = ship.id - 128 + 5000
        if hasPICT(own) { return own }
        let target = ship.displayName
        let base = ships()
            .filter { $0.id != ship.id && $0.displayName == target }
            .sorted { $0.id < $1.id }
            .first { hasPICT($0.id - 128 + 5000) }
        return base.map { $0.id - 128 + 5000 }
    }

    public func hasPICT(_ id: Int) -> Bool {
        resources.resource(NovaType.pict, id) != nil
    }

    public func pictSheet(_ id: Int) -> SpriteSheet? {
        guard let data = resources.resource(NovaType.pict, id)?.data else { return nil }
        return PICT.decodeLogged(data, id: id)
    }
}
