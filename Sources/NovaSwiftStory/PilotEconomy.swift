import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Pilot economy on `PlayerState`, shared by all frontends. No I/O or autosave; the caller persists.
public enum PilotEconomy {


    /// `state.outfits` already includes hull defaults and stock weapons, so both include flags are false or they double-count.
    /// NPCs keep `includeHullWeapons: true`, which is what arms them.
    public static func loadout(_ state: PlayerState, galaxy: Galaxy) -> Loadout? {
        galaxy.loadout(shipID: state.shipType, extraOutfits: state.outfits,
                       includeDefaultItems: false, includeHullWeapons: false)
    }

    /// `DefaultItems` and stock weapons as owned `oütf` ids. A weapon no outfit installs stays inherent to the hull.
    /// `includeDefaultItems: false` is for the mission `C` op.
    public static func hullFittings(_ ship: ShipRes, game: NovaGame,
                                    includeDefaultItems: Bool = true,
                                    seedBayFighters: Bool = true) -> [Int: Int] {
        var fittings: [Int: Int] = [:]
        if includeDefaultItems {
            for (oid, count) in ship.outfits where count > 0 {
                fittings[oid, default: 0] += count
            }
        }
        for w in ship.weapons {
            if let oid = game.outfitInstalling(weapon: w.id) {
                fittings[oid, default: 0] += max(1, w.count)
            }
            // `AmmoLoad` is one ammo outfit per round. The new-game seed and `Hxxx`/`Exxx` leave fighter bays empty.
            if !seedBayFighters, game.weapon(w.id)?.isFighterBay == true { continue }
            if w.ammo > 0, let ammoID = game.outfitLoadingAmmo(for: w.id) {
                fittings[ammoID, default: 0] += w.ammo
            }
        }
        return fittings
    }

    public static func grantHullFittings(_ state: inout PlayerState, ship: ShipRes, game: NovaGame,
                                         seedBayFighters: Bool = true) {
        state.hullFittingsGranted = true
        for (oid, count) in hullFittings(ship, game: game, seedBayFighters: seedBayFighters) {
            state.grantOutfit(oid, count: count)
        }
        // DefaultItems are owned at once (0x00492f30); stock weapons and ammo go to the banks (0x004b3350) until the outfitter promotes them.
        var bank = state.stockBank ?? [:]
        for (oid, count) in hullFittings(ship, game: game, includeDefaultItems: false,
                                         seedBayFighters: seedBayFighters) {
            bank[oid, default: 0] += count
        }
        state.stockBank = bank.isEmpty ? nil : bank
    }

    /// 0x00462ec0. Call before listing and before capturing `ownedAtOpen`.
    public static func openOutfitter(_ state: inout PlayerState) {
        state.promoteStockBank()
    }

    /// 0x0048ea70: Flags 0x0010 items and pure charts leave the inventory.
    public static func closeOutfitter(_ state: inout PlayerState, game: NovaGame) {
        for id in state.outfits.keys.sorted() {
            guard let o = game.outfit(id), o.flags & 0x0010 != 0 || o.isConsumableChart else { continue }
            state.outfits[id] = nil
        }
    }

    public static func beginVisit(_ state: inout PlayerState) {
        state.visitChartBought = nil
        state.visitAmnestyBought = nil
    }

    /// 0x0046d4b0: the six commodity bins scale by capacity/total (truncated); mission cargo and junk stay in the denominator.
    @discardableResult
    public static func shrinkCargoToCapacity(_ state: inout PlayerState, galaxy: Galaxy) -> Bool {
        let capacity = cargoCapacity(state, galaxy: galaxy)
        let total = state.usedCargoSpace
        guard capacity < total, total > 0 else { return false }
        let ratio = Float(capacity) / Float(total)
        let mission = missionCargo(state, game: galaxy.game)
        var changed = false
        for bin in 0..<6 {
            guard let held = state.cargo[bin], held > 0 else { continue }
            let kept = min(held, mission[bin] ?? 0)
            let ordinary = held - kept
            guard ordinary > 0 else { continue }
            let scaled = Int(Float(ordinary) * ratio)
            let left = kept + scaled
            if left != held { state.cargo[bin] = left > 0 ? left : nil; changed = true }
        }
        return changed
    }

    /// Migration for old saves: tops up to the hull's fittings rather than adding, to avoid duplicates.
    @discardableResult
    public static func migrateHullFittings(_ state: inout PlayerState, game: NovaGame) -> Bool {
        guard state.hullFittingsGranted != true else { return false }
        state.hullFittingsGranted = true
        let hull = state.shipType
        guard let ship = game.ship(hull) else {
            Log.pilot.error("migrateHullFittings: pilot's hull \(hull, privacy: .public) is not in the loaded data — nothing to top up")
            return true
        }
        var added = 0
        for (oid, count) in hullFittings(ship, game: game) {
            let owned = state.outfits[oid] ?? 0
            guard owned < count else { continue }
            state.grantOutfit(oid, count: count - owned)
            added += count - owned
        }
        Log.pilot.notice("migrateHullFittings: hull \(hull, privacy: .public) topped up, \(added, privacy: .public) item(s) added")
        return true
    }

    /// 0x00469760: own holds plus non-mission freighter escorts (InherentAI < 3), capped at 32000.
    public static func cargoCapacity(_ state: PlayerState, galaxy: Galaxy) -> Int {
        let own = loadout(state, galaxy: galaxy)?.cargoCapacity
            ?? galaxy.game.ship(state.shipType)?.cargoSpace ?? 0
        var fleet = own
        for e in state.escortWing where e.missionID == nil {
            guard let hull = galaxy.game.ship(e.shipType), hull.inherentAI < 3 else { continue }
            fleet += max(0, hull.cargoSpace)
        }
        return min(32000, fleet)
    }
    public static func cargoUsed(_ state: PlayerState) -> Int { state.usedCargoSpace }
    public static func cargoFree(_ state: PlayerState, galaxy: Galaxy) -> Int {
        max(0, cargoCapacity(state, galaxy: galaxy) - cargoUsed(state))
    }

    /// 0x0046a730. Mission acceptance uses this, not the fleet.
    public static func shipCargoCapacity(_ state: PlayerState, galaxy: Galaxy) -> Int {
        loadout(state, galaxy: galaxy)?.cargoCapacity ?? galaxy.game.ship(state.shipType)?.cargoSpace ?? 0
    }

    /// 0x0046a7c0: escorts fill first with ordinary cargo.
    public static func remainingCargoSpace(_ state: PlayerState, galaxy: Galaxy) -> Int {
        let own = shipCargoCapacity(state, galaxy: galaxy)
        let fleet = cargoCapacity(state, galaxy: galaxy)
        let total = state.usedCargoSpace
        let mission = missionCargo(state, game: galaxy.game).values.reduce(0, +)
        if own < fleet {
            let share = max(0, total - mission - (fleet - own))
            return own - (share + mission)
        }
        return own - total
    }

    /// Mission cargo is merged into `state.cargo`, so subtract this first.
    public static func missionCargo(_ state: PlayerState, game: NovaGame) -> [Int: Int] {
        var tons: [Int: Int] = [:]
        for am in state.activeMissions where am.isCarryingCargo {
            let m = game.mission(am.missionID)
            let type = am.resolvedCargoType ?? m?.cargoType ?? -1
            let qty = am.resolvedCargoQty ?? m.map { abs($0.cargoQty) } ?? 0
            guard type >= 0, qty > 0 else { continue }
            tons[type, default: 0] += qty
        }
        return tons
    }

    public static func freeMass(_ state: PlayerState, galaxy: Galaxy) -> Int {
        loadout(state, galaxy: galaxy)?.freeMass
            ?? galaxy.game.ship(state.shipType)?.freeMass ?? 0
    }

    public static func owned(_ state: PlayerState, outfit id: Int) -> Int { state.ownedCount(id) }
    public static func held(_ state: PlayerState, cargo id: Int, game: NovaGame) -> Int {
        max(0, (state.cargo[id] ?? 0) - (missionCargo(state, game: game)[id] ?? 0))
    }

    /// Sum of ModType 32 ModVal, at least 1.
    public static func maxJumpHops(_ state: PlayerState, galaxy: Galaxy) -> Int {
        loadout(state, galaxy: galaxy)?.maxJumpHops ?? 1
    }

    /// Flags2 0x0020 or ModType 37: skips the brake, not the spin-up.
    public static func hasInstantJump(_ state: PlayerState, galaxy: Galaxy) -> Bool {
        loadout(state, galaxy: galaxy)?.instantJump ?? false
    }

    /// `quickHyperjump` enhancement only; the original counts ModType 22 as travel days.
    public static func jumpSpeedFactor(_ state: PlayerState, galaxy: Galaxy) -> Double {
        let bonus = loadout(state, galaxy: galaxy)?.hyperspaceSpeedBonus ?? 0
        return min(4.0, max(1.0, 1.0 + Double(bonus) / 100.0))
    }

    /// By hull mass plus ModType 22 `count × ModVal`, at least 1.
    public static func travelDays(_ state: PlayerState, galaxy: Galaxy) -> Int {
        galaxy.hyperspaceTravelDays(hull: state.shipType, ownedOutfits: state.outfits)
    }

    /// 1000 plus ModType 23. The original squares it (0x00465610), so compare squares.
    public static func hyperspaceNoJumpRadius(_ state: PlayerState, galaxy: Galaxy) -> Double {
        let bonus = loadout(state, galaxy: galaxy)?.hyperspaceDistBonus ?? 0
        return 1000 + Double(bonus)
    }


    /// `id` is a commodity (0-5) or jünk id (128+).
    @discardableResult
    public static func buyCargo(_ state: inout PlayerState, id: Int, tons: Int, unitPrice: Int, cargoFree: Int) -> Int {
        guard unitPrice > 0 else { return 0 }
        let affordable = state.credits / unitPrice
        let n = max(0, min(tons, cargoFree, affordable))
        guard n > 0 else { return 0 }
        state.credits -= n * unitPrice
        state.cargo[id, default: 0] += n
        return n
    }

    @discardableResult
    public static func sellCargo(_ state: inout PlayerState, id: Int, tons: Int, unitPrice: Int,
                                 game: NovaGame) -> Int {
        let n = max(0, min(tons, held(state, cargo: id, game: game)))
        guard n > 0 else { return 0 }
        state.credits += n * unitPrice
        let left = (state.cargo[id] ?? 0) - n
        if left > 0 { state.cargo[id] = left } else { state.cargo[id] = nil }
        return n
    }

    /// Junk effects run when the 0...1024 counter is a multiple of 250, so the last gap is 25 frames.
    public static let junkCargoFramePeriod = 1025

    public static func junkCargoEventDue(frame: Int) -> Bool {
        let f = ((frame % junkCargoFramePeriod) + junkCargoFramePeriod) % junkCargoFramePeriod
        return f % 250 == 0
    }

    /// 0x0044aa70: with free space, each tribble (Flags 0x1) grows a ton and each perishable (0x2 only) loses one.
    /// Perishables rot only while a tribble rides along (the original reads uninitialized stack; user ruling).
    @discardableResult
    public static func runJunkCargoEvent(_ state: inout PlayerState, galaxy: Galaxy) -> Bool {
        guard !state.cargo.isEmpty else { return false }
        let junk = state.cargo.keys.sorted().compactMap { id -> JunkRes? in
            guard (state.cargo[id] ?? 0) > 0 else { return nil }
            return galaxy.game.junk(id)
        }
        let tribbles = junk.filter(\.multipliesInCargoHold)
        guard !tribbles.isEmpty, cargoFree(state, galaxy: galaxy) > 0 else { return false }
        for j in tribbles { state.cargo[j.id, default: 0] += 1 }
        for j in junk where j.decaysInCargoHold && !j.multipliesInCargoHold {
            let left = (state.cargo[j.id] ?? 0) - 1
            state.cargo[j.id] = left > 0 ? left : nil
        }
        return true
    }

    /// For mined yield. Returns tons stowed.
    @discardableResult
    public static func collectCargo(_ state: inout PlayerState, id: Int, tons: Int, galaxy: Galaxy) -> Int {
        let n = max(0, min(tons, cargoFree(state, galaxy: galaxy)))
        guard n > 0 else { return 0 }
        state.cargo[id, default: 0] += n
        return n
    }

    @discardableResult
    public static func buyCommodity(_ state: inout PlayerState, _ c: Commodity, tons: Int, unitPrice: Int, cargoFree: Int) -> Int {
        buyCargo(&state, id: c.cargoID, tons: tons, unitPrice: unitPrice, cargoFree: cargoFree)
    }

    @discardableResult
    public static func sellCommodity(_ state: inout PlayerState, _ c: Commodity, tons: Int, unitPrice: Int,
                                     game: NovaGame) -> Int {
        sellCargo(&state, id: c.cargoID, tons: tons, unitPrice: unitPrice, game: game)
    }

    /// 0x0046e910: Flags 0x0200 scales by hull mass, never below base. Rank PriceMod never applies.
    public static func effectiveCost(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Int {
        galaxy.effectiveCost(of: o, forShip: state.shipType)
    }

    /// ModType 27 included; 0 = unlimited.
    public static func maxInstallable(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Int {
        galaxy.game.effectiveMaxInstallable(of: o.id, ownedOutfits: state.outfits)
    }

    public static func canBuyOutfit(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Bool {
        guard state.credits >= effectiveCost(state, o, galaxy: galaxy) else { return false }
        if o.has(.map), state.visitChartBought == true { return false }
        if o.has(.cleanRecord), state.visitAmnestyBought == true { return false }
        let addedMass = galaxy.effectiveMass(of: o, forShip: state.shipType)
        if addedMass > 0, freeMass(state, galaxy: galaxy) < addedMass { return false }
        // This is the only gate against selling hold space below what's loaded.
        let cargoDelta = o.value(of: .freeCargo)
        if cargoDelta < 0, let lo = loadout(state, galaxy: galaxy) {
            if lo.blocksMassExpansion { return false }
            if cargoUsed(state) > lo.cargoCapacity + cargoDelta { return false }
        }
        let cap = maxInstallable(state, o, galaxy: galaxy)
        if cap > 0, owned(state, outfit: o.id) >= cap { return false }
        if let ammoCap = ammoLimit(state, o, galaxy: galaxy), owned(state, outfit: o.id) >= ammoCap { return false }
        if o.isFixedGunOutfit || o.isTurretOutfit,
           let lo = loadout(state, galaxy: galaxy) {
            if o.isFixedGunOutfit, lo.freeGunSlots < 1 { return false }
            if o.isTurretOutfit, lo.freeTurretSlots < 1 { return false }
        }
        return true
    }

    /// 0x004656a0: at most `MaxAmmo × launchers`. nil = no ammo cap.
    public static func ammoLimit(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Int? {
        guard let first = o.modifiers.first, first.type == .ammunition,
              let w = galaxy.game.weapon(first.value), w.maxAmmo > 0 else { return nil }
        let launchers = loadout(state, galaxy: galaxy)?.weapons
            .filter { $0.id == w.id }.reduce(0) { $0 + $1.count } ?? 0
        return w.maxAmmo * launchers
    }

    /// 0x004656a0. A limit of 0 never clamps. The original's stale limit across outfits is not reproduced.
    public static func clampOwnedOutfitsToLimits(_ state: inout PlayerState, galaxy: Galaxy) {
        for id in state.outfits.keys.sorted() {
            guard let owned = state.outfits[id], owned > 0, let o = galaxy.game.outfit(id) else { continue }
            var limit = maxInstallable(state, o, galaxy: galaxy)
            if let ammo = ammoLimit(state, o, galaxy: galaxy), ammo > 0 { limit = limit > 0 ? min(limit, ammo) : ammo }
            if limit > 0, limit < owned { state.outfits[id] = limit }
        }
    }

    private static func buyOutfitUnit(_ state: inout PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Bool {
        guard canBuyOutfit(state, o, galaxy: galaxy) else { return false }
        state.credits -= effectiveCost(state, o, galaxy: galaxy)
        state.grantOutfit(o.id)
        let charted = state.applyOutfitAcquisition(o, game: galaxy.game, fromSystem: state.currentSystem)
        StoryEngine.exploreNebulae(charted, state: &state, game: galaxy.game)
        runOutfitScript(&state, o.onPurchase, outfit: o, field: "OnPurchase", game: galaxy.game)
        // Flags 0x0010 items stay until the outfitter closes (0x0048ea70).
        if o.has(.map) { state.visitChartBought = true }
        if o.has(.cleanRecord) { state.visitAmnestyBought = true }
        return true
    }

    @discardableResult
    public static func buyOutfit(_ state: inout PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Bool {
        buyOutfitUnit(&state, o, galaxy: galaxy)
    }

    @discardableResult
    public static func buyOutfit(_ state: inout PlayerState, _ o: OutfRes, count: Int, galaxy: Galaxy) -> Int {
        var bought = 0
        while bought < count, buyOutfitUnit(&state, o, galaxy: galaxy) {
            bought += 1
        }
        return bought
    }

    /// Flags 0x0008 can't be sold (0x0048ea70).
    public static func canSellOutfit(_ state: PlayerState, _ o: OutfRes) -> Bool {
        owned(state, outfit: o.id) > 0 && o.flags & 0x0008 == 0
    }

    /// 0x0048ea70: half price, except units bought this visit refund in full. nil `ownedAtOpen` = all predate the visit.
    public static func outfitSalePrice(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy, ownedAtOpen: Int?) -> Int {
        let price = effectiveCost(state, o, galaxy: galaxy)
        let held = owned(state, outfit: o.id)
        guard held <= (ownedAtOpen ?? held) else { return price }
        return Int(Double(price) * 0.5)
    }

    private static func sellOutfitUnit(_ state: inout PlayerState, _ o: OutfRes, galaxy: Galaxy, ownedAtOpen: Int?) -> Bool {
        guard canSellOutfit(state, o) else { return false }
        let price = outfitSalePrice(state, o, galaxy: galaxy, ownedAtOpen: ownedAtOpen)
        if sellRefused(state, o, galaxy: galaxy) { return false }
        state.credits += price
        state.removeOutfit(o.id)
        runOutfitScript(&state, o.onSell, outfit: o, field: "OnSell", game: galaxy.game)
        shrinkCargoToCapacity(&state, galaxy: galaxy)      // EC-27: a hold expansion sold
        return true
    }

    /// 0x0048ea70 refuses: selling negative mass you can't absorb, a ModType 27 expander still needed, or a launcher whose ammo would exceed the cap.
    private static func sellRefused(_ state: PlayerState, _ o: OutfRes, galaxy: Galaxy) -> Bool {
        let game = galaxy.game
        let mass = galaxy.effectiveMass(of: o, forShip: state.shipType)
        if mass < 0, let raw = rawFreeMass(state, galaxy: galaxy), max(0, raw) + mass < 0 { return true }
        let ownedNow = state.ownedCount(o.id)
        for t in o.increasesMaxOf where (128..<640).contains(t) {
            guard let target = game.outfit(t) else { continue }
            if state.ownedCount(t) - (ownedNow - 1) * target.maxInstallable > 0 { return true }
        }
        if let first = o.modifiers.first, first.type == .weapon, let w = game.weapon(first.value), w.maxAmmo > 0 {
            let pool = (w.ammoType >= 0 && w.ammoType <= 255 && !w.isFighterBay) ? 128 + w.ammoType : w.id
            let ammo = game.outfits().filter { $0.ammoFor.contains(pool) }
                .reduce(0) { $0 + (state.outfits[$1.id] ?? 0) }
            if ammo > 0, ammo - (ownedNow - 1) * w.maxAmmo > 0 { return true }
        }
        return false
    }

    private static func rawFreeMass(_ state: PlayerState, galaxy: Galaxy) -> Int? {
        loadout(state, galaxy: galaxy).map { $0.massCapacity - $0.usedMass }
    }

    @discardableResult
    public static func sellOutfit(_ state: inout PlayerState, _ o: OutfRes, galaxy: Galaxy, ownedAtOpen: Int? = nil) -> Bool {
        sellOutfitUnit(&state, o, galaxy: galaxy, ownedAtOpen: ownedAtOpen)
    }

    @discardableResult
    public static func sellOutfit(_ state: inout PlayerState, _ o: OutfRes, count: Int, galaxy: Galaxy, ownedAtOpen: Int? = nil) -> Int {
        var sold = 0
        while sold < count, sellOutfitUnit(&state, o, galaxy: galaxy, ownedAtOpen: ownedAtOpen) {
            sold += 1
        }
        return sold
    }

    private static func runOutfitScript(_ state: inout PlayerState, _ expr: String,
                                        outfit o: OutfRes, field: String, game: NovaGame) {
        runControlBitSet(&state, expr, game: game,
                         source: "oütf \(o.id) \"\(o.name)\" \(field)")
    }

    private static func runControlBitSet(_ state: inout PlayerState, _ expr: String,
                                         game: NovaGame, source: String) {
        guard !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let engine = StoryEngine(game: game, player: state)
        engine.apply(set: expr, source: source)
        state = engine.player
    }

    public static func tradeInValue(_ state: PlayerState, game: NovaGame, scale: Float = 1, stellarTech: Int = 0) -> Int {
        LandedServices.tradeInValue(state, game: game, scale: scale, stellarTech: stellarTech)
    }

    public static func netPrice(_ state: PlayerState, of ship: ShipRes, game: NovaGame, scale: Float = 1, stellarTech: Int = 0) -> Int {
        max(0, LandedServices.shipPrice(ship, scale: scale, stellarTech: stellarTech)
               - tradeInValue(state, game: game, scale: scale, stellarTech: stellarTech))
    }

    /// The class's roll redraws even if the naming prompt is cancelled (0x00492f30).
    public static func beginShipPurchase(_ state: inout PlayerState, _ ship: ShipRes) {
        state.rerollStock(shipType: ship.id, hire: false, day: state.date.julianDay)
    }

    /// 0x00492f30: trade-in, OnRetire, full price, keep Flags 0x0004 outfits, fittings, OnPurchase, redraw.
    @discardableResult
    public static func buyShip(_ state: inout PlayerState, _ ship: ShipRes, game: NovaGame, scale: Float = 1,
                               stellarTech: Int = 0, shipName: String? = nil, rolled: Bool = false) -> Bool {
        let price = LandedServices.shipPrice(ship, scale: scale, stellarTech: stellarTech)
        let tradeIn = tradeInValue(state, game: game, scale: scale, stellarTech: stellarTech)
        guard state.credits + tradeIn >= price, ship.id != state.shipType else { return false }
        state.credits += tradeIn
        if let oldShip = game.ship(state.shipType) {
            runControlBitSet(&state, oldShip.onRetire, game: game,
                             source: "shïp \(oldShip.id) \"\(oldShip.name)\" OnRetire")
        }
        state.credits = max(0, state.credits - price)
        state.shipType = ship.id
        state.shipName = shipName ?? ship.displayName
        state.outfits = state.outfits.filter { id, _ in
            guard let o = game.outfit(id) else { return false }
            // A ship purchase clears paint (ModType 43).
            return o.flags & 0x0004 != 0 && !o.has(.paint)
        }
        state.stockBank = nil
        grantHullFittings(&state, ship: ship, game: game)
        runControlBitSet(&state, ship.onPurchase, game: game,
                         source: "shïp \(ship.id) \"\(ship.name)\" OnPurchase")
        // nil means full; old raw values would otherwise carry over.
        state.armor = nil
        state.shield = nil
        state.fuel = nil
        if !rolled { beginShipPurchase(&state, ship) }
        shrinkCargoToCapacity(&state, galaxy: Galaxy(game: game))
        return true
    }

    /// 0x00423fa0: non-persistent outfits are lost, OnRetire then OnCapture, old hull joins as captured escort. Shields 0, armor at disable + 1, random fuel.
    @discardableResult
    public static func takeCommandOfCapturedHull(_ state: inout PlayerState, hull: Int, game: NovaGame,
                                                 prizeCargo: [Int: Int]? = nil) -> Bool {
        let oldType = state.shipType
        state.outfits = state.outfits.filter { id, _ in (game.outfit(id)?.flags ?? 0) & 0x0004 != 0 }
        if let old = game.ship(oldType) {
            runControlBitSet(&state, old.onRetire, game: game, source: "shïp \(old.id) \"\(old.name)\" OnRetire")
        }
        state.shipType = hull
        state.stockBank = nil
        if let prize = game.ship(hull) {
            state.shipName = prize.displayName
            grantHullFittings(&state, ship: prize, game: game)
            runControlBitSet(&state, prize.onCapture, game: game, source: "shïp \(prize.id) \"\(prize.name)\" OnCapture")
            let fraction = prize.flags & 0x0010 != 0 ? 0.1 : 0.3333
            state.armor = Double(prize.armor) * fraction + 1
        }
        state.registerEscort(shipType: oldType, name: game.ship(oldType)?.name ?? "Escort", origin: .captured)
        if let prizeCargo {
            state.cargo = prizeCargo
        } else {
            shrinkCargoToCapacity(&state, galaxy: Galaxy(game: game))
        }
        state.shield = 0
        let capacity = Int(loadout(state, galaxy: Galaxy(game: game))?.maxFuel ?? 0)
        state.fuel = capacity < 1 ? 0 : Double(Int.random(in: 0..<capacity))
        return true
    }

    /// One roll per class per day across all bars; HireRandom 0 = never.
    public static func escortAvailableToday(_ state: PlayerState, _ ship: ShipRes, day: Int) -> Bool {
        NovaGame.hireable(ship, day: day, redraw: state.stockRerollCount(shipType: ship.id, hire: true, day: day))
    }

    /// 0x00468920.
    public static let maxEscorts = 6

    public static func escortsCounted(_ state: PlayerState) -> Int {
        state.escortWing.filter { $0.missionID == nil }.count
    }

    public static func canAddEscort(_ state: PlayerState) -> Bool {
        escortsCounted(state) < maxEscorts
    }

    public static func escortHirePrice(_ ship: ShipRes, scale: Float = 1, stellarTech: Int = 0) -> Int {
        LandedServices.hirePrice(ship, scale: scale, stellarTech: stellarTech)
    }

    @discardableResult
    public static func hireEscort(_ state: inout PlayerState, _ ship: ShipRes, day: Int,
                                  scale: Float = 1, stellarTech: Int = 0) -> Bool {
        guard escortAvailableToday(state, ship, day: day) else { return false }
        guard canAddEscort(state) else { return false }
        let fee = escortHirePrice(ship, scale: scale, stellarTech: stellarTech)
        guard state.credits >= fee else { return false }
        state.credits -= fee
        state.registerEscort(shipType: ship.id, name: ship.name, origin: .hired,
                             hireFee: fee, dailyFee: ship.escortDailyFee)
        state.rerollStock(shipType: ship.id, hire: true, day: day)
        return true
    }

    public static func escortUpgradeTarget(_ state: PlayerState, recordID: Int, game: NovaGame) -> ShipRes? {
        guard let rec = state.escort(id: recordID), let ship = game.ship(rec.shipType),
              ship.escortUpgradesTo >= 128, let target = game.ship(ship.escortUpgradesTo),
              NCBTest(target.availBits).evaluate(state) else { return nil }
        return target
    }

    /// Only a mark, processed on leaving a shipyard; clears a sale mark.
    @discardableResult
    public static func requestEscortUpgrade(_ state: inout PlayerState, recordID: Int, game: NovaGame) -> Int? {
        guard let target = escortUpgradeTarget(state, recordID: recordID, game: game) else { return nil }
        state.setPendingEscortUpgrade(id: recordID, to: target.id)
        return target.id
    }

    public static func cancelEscortUpgrade(_ state: inout PlayerState, recordID: Int) {
        state.clearPendingEscortUpgrade(id: recordID)
    }

    public static func canSellEscort(_ state: PlayerState, recordID: Int) -> Bool {
        guard let rec = state.escort(id: recordID) else { return false }
        return rec.origin != .hired && rec.missionID == nil
    }

    @discardableResult
    public static func requestEscortSale(_ state: inout PlayerState, recordID: Int) -> Bool {
        guard canSellEscort(state, recordID: recordID) else { return false }
        state.setPendingEscortSale(id: recordID)
        return true
    }

    public static func cancelEscortSale(_ state: inout PlayerState, recordID: Int) {
        state.clearPendingEscortSale(id: recordID)
    }

    public struct EscortFleetPass: Sendable, Equatable {
        public var soldIDs: [Int] = []
        public var saleCredits = 0
        public var upgradedIDs: [Int] = []
        public var upgradeCost = 0

        public init() {}

        public var transactions: Int { soldIDs.count + upgradedIDs.count }
    }

    /// 0x004229d0, shipyard stellars only: sells marked escorts, then upgrades affordable marked ones; others stay marked. The caller runs payroll.
    @discardableResult
    public static func processEscortFleetAtStellar(_ state: inout PlayerState, spob: SpobRes, game: NovaGame,
                                                   disabled: Set<Int> = []) -> EscortFleetPass {
        var pass = EscortFleetPass()
        guard spob.hasShipyard else { return pass }
        for rec in state.escortWing where rec.pendingSale == true && rec.missionID == nil && !disabled.contains(rec.id) {
            guard let ship = game.ship(rec.shipType) else { continue }
            let value = escortSellValue(for: ship)
            state.credits += value
            pass.saleCredits += value
            pass.soldIDs.append(rec.id)
            state.removeEscort(id: rec.id)
        }
        for rec in state.escortWing where rec.pendingUpgradeTo != nil && rec.missionID == nil {
            guard let ship = game.ship(rec.shipType), ship.escortUpgradesTo >= 128,
                  let target = game.ship(ship.escortUpgradesTo),
                  ship.escortUpgradeCost <= state.credits else { continue }
            let cost = max(0, ship.escortUpgradeCost)
            state.credits -= cost
            pass.upgradeCost += cost
            pass.upgradedIDs.append(rec.id)
            state.upgradeEscort(id: rec.id, to: target.id, dailyFee: target.escortDailyFee)
        }
        return pass
    }

    public static func escortFleetPassText(_ pass: EscortFleetPass, game: NovaGame) -> String {
        let text = OriginalText(game: game)
        func line(_ count: Int, _ verb: Int, _ credits: Int) -> String {
            "\(text.capitalizedCountWord(count)) \(text.misc(count == 1 ? 298 : 299)) \(text.misc(verb)) "
                + "\(OriginalText.grouped(credits)) \(text.misc(credits < 2 ? 32 : 33))."
        }
        var parts: [String] = []
        if !pass.soldIDs.isEmpty { parts.append(line(pass.soldIDs.count, 300, pass.saleCredits)) }
        if !pass.upgradedIDs.isEmpty { parts.append(line(pass.upgradedIDs.count, 301, pass.upgradeCost)) }
        return parts.joined(separator: "\n\n")         // the original's two carriage returns
    }

    /// 0x00469810: stacks lose `trunc(tons × min(1, recipientHolds/fleet))`; mission cargo untouched.
    /// Returns commodity tons moved (junk is lost), recovered by boarding (0x0045a3d0).
    @discardableResult
    public static func transferCargoToEscort(_ state: inout PlayerState, recipientHolds: Int,
                                             missionCargo: [Int: Int], galaxy: Galaxy) -> [Int: Int] {
        var movedCommodities: [Int: Int] = [:]
        var fleet = loadout(state, galaxy: galaxy)?.cargoCapacity ?? galaxy.game.ship(state.shipType)?.cargoSpace ?? 0
        for e in state.escortWing where e.missionID == nil {
            guard let hull = galaxy.game.ship(e.shipType), hull.inherentAI < 3 else { continue }
            fleet += max(0, hull.cargoSpace)
        }
        guard fleet > 0 else { return [:] }
        let ratio = min(1, Float(recipientHolds) / Float(fleet))
        for (type, held) in state.cargo {
            let mission = min(held, missionCargo[type] ?? 0)
            let own = held - mission
            guard own > 0 else { continue }
            let moved = Int(Float(own) * ratio)
            let left = max(0, own - moved) + mission
            state.cargo[type] = left > 0 ? left : nil
            if type >= 0, type < 128, moved > 0 { movedCommodities[type] = min(moved, own) }
        }
        return movedCommodities
    }

    /// `EscSellValue`, or 10% of Cost when <= 0 (all retail ships).
    public static func escortSellValue(for ship: ShipRes) -> Int {
        ship.escortSellValue > 0 ? ship.escortSellValue : Int(Double(ship.cost) * 0.1)
    }
}

/// 0x00455e10, 0x00491f30, 0x004229d0: launch costs 1 day, +1 for outfit trade, +4 for a ship, +escort sales and upgrades / 2.
public struct SpaceportVisitDays: Sendable, Equatable {
    public var outfitTransaction = false
    public var shipPurchase = false
    public var escortsSoldOrUpgraded = 0

    public init() {}

    public var departureDays: Int {
        1 + (outfitTransaction ? 1 : 0) + (shipPurchase ? 4 : 0) + escortsSoldOrUpgraded / 2
    }
}
