import Foundation
import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

/// Our own JSON format, not EV Nova's obfuscated `.plt`.
@MainActor
final class PilotStore: ObservableObject {
    @Published var state: PlayerState
    @Published private(set) var started: Bool
    @Published private(set) var rosterID: UUID?
    /// FL-05. Session-only; reset on landing.
    var visitDays = SpaceportVisitDays()

    #if os(macOS)
    /// Editor test runs: in memory only, never reads or writes the player's saves.
    private(set) var isSandbox = false

    init(editorSandbox initial: PlayerState) {
        state = initial
        started = true
        isSandbox = true
    }
    #endif


    private static var saveURL: URL {
        // Per instance, so a second local-MP instance keeps its own autosave.
        let dir = NovaStorage.root.appendingPathComponent(AppInstance.saveFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pilot.json")
    }


    init() {
        if let data = try? Data(contentsOf: PilotStore.saveURL) {
            do {
                let loaded = try JSONDecoder().decode(PlayerState.self, from: data)
                state = loaded
                started = true
                rosterID = loaded.rosterID   // restore across relaunch, not just in-session
                Log.pilot.notice("PilotStore.init: loaded live pilot save (rosterID=\(loaded.rosterID?.uuidString ?? "none", privacy: .public))")
            } catch {
                // The save exists but didn't decode: possible data loss.
                Log.pilot.error("PilotStore.init: failed to decode live pilot save at \(PilotStore.saveURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
                state = PlayerState()
                started = false
            }
        } else {
            state = PlayerState()   // placeholder until `newGame` / `ensureStarted`
            started = false
            Log.pilot.debug("PilotStore.init: no live pilot save found on disk")
        }
    }

    var hasSave: Bool { FileManager.default.fileExists(atPath: PilotStore.saveURL.path) }

    func ensureStarted(game: NovaGame) {
        guard !started else { return }
        newGame(game: game)
    }

    /// Adds hull `DefaultItems` and stock weapons to `outfits` for older saves. Must run before the first flight build or the pilot launches unarmed.
    func migrateIfNeeded(game: NovaGame) {
        guard started else { return }
        guard PilotSaves.migrate(&state, game: game) else { return }
        save()
    }

    func newGame(game: NovaGame) {
        state = PilotFactory.makeDefault(name: "Captain", isMale: true, game: game)
        started = true
        Log.pilot.notice("PilotStore.newGame: started new live pilot, ship=\(self.state.shipType) system=\(self.state.currentSystem) credits=\(self.state.credits)")
        save()
    }

    func save() {
        #if os(macOS)
        if isSandbox { return }   // editor test run: in-memory only
        #endif
        guard started else { return }
        guard let data = try? JSONEncoder().encode(state) else {
            Log.pilot.error("PilotStore.save: failed to encode live pilot state; save skipped")
            return
        }
        do {
            try data.write(to: PilotStore.saveURL, options: .atomic)
        } catch {
            Log.pilot.error("PilotStore.save: failed to write live pilot save to \(PilotStore.saveURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    func begin(state: PlayerState, rosterID: UUID) {
        self.state = state
        self.state.rosterID = rosterID
        self.rosterID = rosterID
        self.started = true
        Log.pilot.notice("PilotStore.begin: adopted roster pilot \(rosterID, privacy: .public) as the live pilot")
        save()
    }

    func bind(rosterID: UUID) {
        guard self.rosterID == nil else {
            Log.pilot.debug("PilotStore.bind: already bound to roster \(self.rosterID!, privacy: .public); ignoring rebind to \(rosterID, privacy: .public)")
            return
        }
        self.rosterID = rosterID
        self.state.rosterID = rosterID
        Log.pilot.notice("PilotStore.bind: bound previously-unbound live pilot to roster \(rosterID, privacy: .public)")
        save()
    }

    func reset() {
        #if os(macOS)
        if isSandbox { state = PlayerState(); return }   // never touch the live save file
        #endif
        do {
            try FileManager.default.removeItem(at: PilotStore.saveURL)
        } catch {
            Log.pilot.debug("PilotStore.reset: no live save to remove, or removal failed: \(String(describing: error), privacy: .public)")
        }
        state = PlayerState()
        started = false
        rosterID = nil
        Log.pilot.notice("PilotStore.reset: live pilot save cleared")
    }

    // Logic lives in `PilotEconomy` (shared with Godot); these add autosave.

    func cargoCapacity(galaxy: Galaxy) -> Int { PilotEconomy.cargoCapacity(state, galaxy: galaxy) }
    func cargoUsed() -> Int { PilotEconomy.cargoUsed(state) }
    func cargoFree(galaxy: Galaxy) -> Int { PilotEconomy.cargoFree(state, galaxy: galaxy) }
    func freeMass(galaxy: Galaxy) -> Int { PilotEconomy.freeMass(state, galaxy: galaxy) }
    func owned(outfit id: Int) -> Int { PilotEconomy.owned(state, outfit: id) }
    func held(cargo id: Int, game: NovaGame) -> Int { PilotEconomy.held(state, cargo: id, game: game) }
    func maxJumpHops(galaxy: Galaxy) -> Int { PilotEconomy.maxJumpHops(state, galaxy: galaxy) }
    func hasInstantJump(galaxy: Galaxy) -> Bool { PilotEconomy.hasInstantJump(state, galaxy: galaxy) }
    func jumpSpeedFactor(galaxy: Galaxy) -> Double { PilotEconomy.jumpSpeedFactor(state, galaxy: galaxy) }
    func hyperspaceNoJumpRadius(galaxy: Galaxy) -> Double { PilotEconomy.hyperspaceNoJumpRadius(state, galaxy: galaxy) }

    var chartedSystems: Set<Int> { state.chartedSystems ?? [] }


    @discardableResult
    func buyCargo(id: Int, tons: Int, unitPrice: Int, cargoFree: Int) -> Int {
        let n = PilotEconomy.buyCargo(&state, id: id, tons: tons, unitPrice: unitPrice, cargoFree: cargoFree)
        if n > 0 { save() }
        return n
    }

    @discardableResult
    func sellCargo(id: Int, tons: Int, unitPrice: Int, game: NovaGame) -> Int {
        let n = PilotEconomy.sellCargo(&state, id: id, tons: tons, unitPrice: unitPrice, game: game)
        if n > 0 { save() }
        return n
    }

    /// EC-24. Not saved: the original saves only on leaving a spaceport.
    func runJunkCargoEvent(galaxy: Galaxy) -> Bool {
        PilotEconomy.runJunkCargoEvent(&state, galaxy: galaxy)
    }

    @discardableResult
    func collectCargo(id: Int, tons: Int, galaxy: Galaxy) -> Int {
        let n = PilotEconomy.collectCargo(&state, id: id, tons: tons, galaxy: galaxy)
        if n > 0 { save() }
        return n
    }

    @discardableResult
    func buyCommodity(_ c: Commodity, tons: Int, unitPrice: Int, cargoFree: Int) -> Int {
        buyCargo(id: c.cargoID, tons: tons, unitPrice: unitPrice, cargoFree: cargoFree)
    }

    @discardableResult
    func sellCommodity(_ c: Commodity, tons: Int, unitPrice: Int, game: NovaGame) -> Int {
        sellCargo(id: c.cargoID, tons: tons, unitPrice: unitPrice, game: game)
    }

    func effectiveCost(_ o: OutfRes, galaxy: Galaxy) -> Int {
        PilotEconomy.effectiveCost(state, o, galaxy: galaxy)
    }

    func rankPriceScale(at spob: SpobRes, galaxy: Galaxy) -> Float {
        LandedServices.rankPriceScale(state, stellarGovt: spob.government, game: galaxy.game,
                                      diplomacy: galaxy.makeDiplomacy())
    }

    func maxInstallable(_ o: OutfRes, galaxy: Galaxy) -> Int {
        PilotEconomy.maxInstallable(state, o, galaxy: galaxy)
    }

    func canBuyOutfit(_ o: OutfRes, galaxy: Galaxy) -> Bool {
        PilotEconomy.canBuyOutfit(state, o, galaxy: galaxy)
    }

    func canSellOutfit(_ o: OutfRes) -> Bool {
        PilotEconomy.canSellOutfit(state, o)
    }

    func outfitSalePrice(_ o: OutfRes, galaxy: Galaxy, ownedAtOpen: Int?) -> Int {
        PilotEconomy.outfitSalePrice(state, o, galaxy: galaxy, ownedAtOpen: ownedAtOpen)
    }

    @discardableResult
    func buyOutfit(_ o: OutfRes, galaxy: Galaxy) -> Bool {
        let ok = PilotEconomy.buyOutfit(&state, o, galaxy: galaxy)
        if ok { visitDays.outfitTransaction = true; save() }
        return ok
    }

    @discardableResult
    func buyOutfit(_ o: OutfRes, count: Int, galaxy: Galaxy) -> Int {
        let bought = PilotEconomy.buyOutfit(&state, o, count: count, galaxy: galaxy)
        if bought > 0 { visitDays.outfitTransaction = true; save() }
        return bought
    }

    @discardableResult
    func sellOutfit(_ o: OutfRes, galaxy: Galaxy, ownedAtOpen: Int?) -> Bool {
        let ok = PilotEconomy.sellOutfit(&state, o, galaxy: galaxy, ownedAtOpen: ownedAtOpen)
        if ok { visitDays.outfitTransaction = true; save() }
        return ok
    }

    @discardableResult
    func sellOutfit(_ o: OutfRes, count: Int, galaxy: Galaxy, ownedAtOpen: Int?) -> Int {
        let sold = PilotEconomy.sellOutfit(&state, o, count: count, galaxy: galaxy, ownedAtOpen: ownedAtOpen)
        if sold > 0 { visitDays.outfitTransaction = true; save() }
        return sold
    }

    func tradeInValue(at spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.tradeInValue(state, game: galaxy.game, scale: rankPriceScale(at: spob, galaxy: galaxy),
                                  stellarTech: spob.techLevel)
    }

    func shipPrice(_ ship: ShipRes, at spob: SpobRes, galaxy: Galaxy) -> Int {
        LandedServices.shipPrice(ship, scale: rankPriceScale(at: spob, galaxy: galaxy), stellarTech: spob.techLevel)
    }

    func netPrice(of ship: ShipRes, at spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.netPrice(state, of: ship, game: galaxy.game, scale: rankPriceScale(at: spob, galaxy: galaxy),
                              stellarTech: spob.techLevel)
    }

    /// Closing the prompt rerolls that class even without a purchase (0x00492f30).
    func beginShipPurchase(_ ship: ShipRes) {
        PilotEconomy.beginShipPurchase(&state, ship)
    }

    @discardableResult
    func buyShip(_ ship: ShipRes, at spob: SpobRes, galaxy: Galaxy,
                 shipName: String? = nil, alreadyRolled: Bool = false) -> Bool {
        if !alreadyRolled { beginShipPurchase(ship) }
        let ok = PilotEconomy.buyShip(&state, ship, game: galaxy.game, scale: rankPriceScale(at: spob, galaxy: galaxy),
                                      stellarTech: spob.techLevel, shipName: shipName, rolled: true)
        if ok { visitDays.shipPurchase = true; save() }
        return ok
    }

    func escortAvailableToday(_ ship: ShipRes, day: Int) -> Bool {
        PilotEconomy.escortAvailableToday(state, ship, day: day)
    }

    func escortHirePrice(_ ship: ShipRes, at spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.escortHirePrice(ship, scale: rankPriceScale(at: spob, galaxy: galaxy), stellarTech: spob.techLevel)
    }

    func canAddEscort() -> Bool {
        PilotEconomy.canAddEscort(state)
    }

    @discardableResult
    func hireEscort(_ ship: ShipRes, at spob: SpobRes, day: Int, galaxy: Galaxy) -> Bool {
        let ok = PilotEconomy.hireEscort(&state, ship, day: day, scale: rankPriceScale(at: spob, galaxy: galaxy),
                                         stellarTech: spob.techLevel)
        if ok { save() }
        return ok
    }

    @discardableResult
    func requestEscortUpgrade(recordID: Int, game: NovaGame) -> Int? {
        let target = PilotEconomy.requestEscortUpgrade(&state, recordID: recordID, game: game)
        if target != nil { save() }
        return target
    }

    func cancelEscortUpgrade(recordID: Int) {
        PilotEconomy.cancelEscortUpgrade(&state, recordID: recordID)
        save()
    }

    @discardableResult
    func requestEscortSale(recordID: Int) -> Bool {
        let marked = PilotEconomy.requestEscortSale(&state, recordID: recordID)
        if marked { save() }
        return marked
    }

    func cancelEscortSale(recordID: Int) {
        PilotEconomy.cancelEscortSale(&state, recordID: recordID)
        save()
    }

    /// EC-22: each sale/upgrade pair costs a visit day.
    @discardableResult
    func runEscortFleetPass(at spob: SpobRes, game: NovaGame, disabled: Set<Int>) -> PilotEconomy.EscortFleetPass {
        let pass = PilotEconomy.processEscortFleetAtStellar(&state, spob: spob, game: game, disabled: disabled)
        if pass.transactions > 0 { visitDays.escortsSoldOrUpgraded += pass.transactions; save() }
        return pass
    }

    func escortSellValue(for ship: ShipRes) -> Int { PilotEconomy.escortSellValue(for: ship) }
}
