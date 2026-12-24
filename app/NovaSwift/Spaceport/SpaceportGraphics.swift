import SwiftUI
import NovaSwiftKit

@MainActor
final class SpaceportGraphics {
    let game: NovaGame
    private var cache: [Int: CGImage] = [:]
    private var missed: Set<Int> = []
    private var shipFallbackCache: [Int: CGImage?] = [:]
    private var shipPictIDCache: [Int: Int?] = [:]

    init(game: NovaGame) {
        self.game = game
        Log.spaceport.debug("SpaceportGraphics created for this session")
    }

    // MARK: Frame + interface PICT ids (from the real data's PICT names)
    enum Frame: Int {
        case spaceport = 8500, shipyard = 8501, outfit = 8502
        case bar = 8503, barPict = 8504, missionBBS = 8505, trade = 8510
    }

    func pict(_ id: Int) -> CGImage? {
        if let c = cache[id] { return c }
        if missed.contains(id) { return nil }
        guard let data = game.resources.resource(NovaType.pict, id)?.data else {
            Log.spaceport.error("PICT \(id, privacy: .public) not found in loaded data — falling back to placeholder")
            missed.insert(id); return nil
        }
        guard let sheet = PICT.decodeLogged(data, id: id), let cg = sheet.makeCGImage() else {
            Log.spaceport.error("PICT \(id, privacy: .public) found (\(data.count, privacy: .public) bytes) but failed to decode — falling back to placeholder")
            missed.insert(id); return nil
        }
        cache[id] = cg
        return cg
    }

    func frame(_ f: Frame) -> CGImage? { pict(f.rawValue) }

    // MARK: Buttons — three-slice PICTs (left cap / tiling middle / right cap)
    enum ButtonState { case normal, clicked, grey }

    private var buttonSliceCache: [Int: CGImage] = [:]

    /// As `NovaUi_InitThreeStateButtonArt` 0x004a2f50: caps (7500/7502 + 3*state) masked by 7600/7602 + 3*state (black = drawn), middle unmasked.
    /// Missing art is a 12x24 black slot; a missing mask leaves the cap opaque.
    func buttonSlices(_ state: ButtonState) -> (left: CGImage?, middle: CGImage?, right: CGImage?) {
        let s: ThreeStateButton.State
        switch state {
        case .normal:  s = .normal
        case .clicked: s = .pressed
        case .grey:    s = .grey
        }
        return (maskedSlice(s, 0), slice(ThreeStateButton.artID(state: s, slice: 1)), maskedSlice(s, 2))
    }

    private func slice(_ id: Int) -> CGImage? {
        if let c = buttonSliceCache[id] { return c }
        let img = pict(id) ?? Self.blackSlot()
        buttonSliceCache[id] = img
        return img
    }

    private func maskedSlice(_ state: ThreeStateButton.State, _ index: Int) -> CGImage? {
        let id = ThreeStateButton.artID(state: state, slice: index)
        if let c = buttonSliceCache[id] { return c }
        guard let art = pict(id) else {
            let black = Self.blackSlot()
            buttonSliceCache[id] = black
            return black
        }
        let maskID = ThreeStateButton.maskID(state: state, slice: index)
        let masked: CGImage
        if game.resources.resource(NovaType.pict, maskID) != nil, let mask = pict(maskID) {
            masked = Self.apply(mask: mask, to: art) ?? art
        } else {
            masked = art   // no mask PICT: the slot's mask stays solid black → opaque
        }
        buttonSliceCache[id] = masked
        return masked
    }

    private static func blackSlot() -> CGImage? {
        let w = ThreeStateButton.missingSlotWidth, h = ThreeStateButton.missingSlotHeight
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 3, to: px.count, by: 4) { px[i] = 255 }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Mask is drawn scaled to the art; dark keeps, light clears.
    private static func apply(mask: CGImage, to art: CGImage) -> CGImage? {
        let w = art.width, h = art.height
        guard w > 0, h > 0 else { return nil }
        let cs = CGColorSpaceCreateDeviceRGB()
        func rgba(_ img: CGImage) -> [UInt8]? {
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return px
        }
        guard var px = rgba(art), let m = rgba(mask) else { return nil }
        for i in stride(from: 0, to: px.count, by: 4)
        where !ThreeStateButton.maskOpaque(r: m[i], g: m[i + 1], b: m[i + 2]) {
            px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func buttonLabel(_ index1: Int, fallback: String) -> String {
        guard let list = game.stringList(150) else {
            Log.spaceport.error("STR# 150 (button labels) missing from loaded data — using fallback \"\(fallback, privacy: .public)\"")
            return fallback
        }
        guard let s = list.string(at: index1) else {
            Log.spaceport.error("STR# 150 has no entry at index \(index1, privacy: .public) — using fallback \"\(fallback, privacy: .public)\"")
            return fallback
        }
        return s
    }

    // MARK: Per-item pictures

    func landscape(for spob: SpobRes) -> CGImage? {
        pict(game.landscapePictID(for: spob))
    }

    /// `pictID = id - 128 + 6000`.
    func outfitPicture(_ outfit: OutfRes) -> CGImage? {
        pict(game.outfitPictID(outfit))
    }

    /// `pictID = id - 128 + 5000`. Variant hulls without one borrow the base hull's by display name (#371 uses #137's PICT 5009).
    func shipPicture(_ ship: ShipRes) -> CGImage? {
        let pictID = shipPictID(ship)
        let classic = pictID.flatMap { pict($0) }
        if let base = game.shan(ship.id)?.baseSpriteID {
            if let classic, let pictID,
               let shown = HDGraphics.shared.portrait(baseSpriteID: base, over: classic, key: pictID) {
                return shown
            }
            if let portrait = HDGraphics.shared.portrait(baseSpriteID: base, onBlack: true) { return portrait }
        }
        return classic
    }

    private func shipPictID(_ ship: ShipRes) -> Int? {
        if let cached = shipPictIDCache[ship.id] { return cached }
        let id = game.shipPictID(for: ship)
        if id == nil {
            Log.spaceport.error("No shipyard art for ship \(ship.id, privacy: .public) (\(ship.name, privacy: .public)) and no base hull named \"\(ship.displayName, privacy: .public)\" has any either")
        }
        shipPictIDCache[ship.id] = .some(id)
        return id
    }

    /// Cached: `SpriteSheet.frameCGImage` copies the whole sheet on every call.
    func shipFallbackPicture(_ ship: ShipRes) -> CGImage? {
        // HD portrait is not cached here: HD can be toggled.
        if let base = game.shan(ship.id)?.baseSpriteID,
           let portrait = HDGraphics.shared.portrait(baseSpriteID: base, onBlack: false) {
            return portrait
        }
        if let sheet = game.shipSprite(ship.id), let hd = HDGraphics.shared.frameImage(for: sheet, frame: 0) {
            return hd
        }
        if let c = shipFallbackCache[ship.id] { return c }
        let image = game.shipSprite(ship.id)?.frameCGImage(0)
        shipFallbackCache[ship.id] = .some(image)
        return image
    }
}

/// Button label indices in `STR# 150`.
enum SpaceportLabel {
    static let leave = 1, buy = 2, sell = 3, buyShip = 4, done = 5, recharge = 6
    static let tradeCenter = 7, outfitter = 8, shipyard = 9, bar = 10
    static let gamble = 11, holovid = 12, hireEscort = 13, bet1000 = 14, bet5000 = 15
    static let missionBBS = 16
    static let bet = 59
    // Player-info dialog (DITL #1017) tabs and controls.
    static let abort = 35
    static let infoGeneral = 36, infoCargo = 37, infoExtras = 38, infoHonors = 39
    static let info = 48
    static let jettisonCargo = 61
    // STR# 150 has no "Request Landing" entry.
    static let closeChannel = 21, greetings = 22, requestAssistance = 23
    static let offerBribe = 24, demandTribute = 45
    static let acceptPrice = 30, lowerPrice = 31, release = 32
    static let requestLanding = -1   // no STR# entry — literal fallback only
}
