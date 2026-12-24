import XCTest
import Foundation
import NovaSwiftKit
import NovaSwiftEngine
@testable import NovaSwiftStory

/// `DefaultItems` and `WeapType` stock weapons both belong to the player (Bible). The stock Shuttle has only `WeapType`.
final class HullFittingsTests: XCTestCase {

    /// Same shape as the real #128.
    private func makeGameData() -> NovaGame {
        makeGame([
            shipResource(id: 128, cargo: 10, freeMass: 20,
                         stockWeapons: [(id: 300, count: 1, ammo: 0)], maxGuns: 2),
            shipResource(id: 129, cargo: 20, freeMass: 40,
                         defaultItems: [(id: 210, count: 1)],
                         stockWeapons: [(id: 301, count: 1, ammo: 12)], maxGuns: 2),
            weaponResource(id: 300, name: "Light Blaster"),
            weaponResource(id: 301, name: "Missile Launcher"),
            outfitResource(id: 200, name: "Light Blaster", mass: 3, cost: 5000,
                           installsWeapon: 300, isFixedGun: true),
            outfitResource(id: 201, name: "Missile Launcher", mass: 5, cost: 20000,
                           installsWeapon: 301, isFixedGun: true),
            outfitResource(id: 202, name: "Missile", mass: 0, cost: 750, ammoFor: 301),
            outfitResource(id: 210, name: "Shield Booster", mass: 4, cost: 9000),
        ])
    }

    private func charFor(ship: Int, cash: Int) -> CharRes {
        var b = [UInt8](repeating: 0, count: 362)
        Bytes.i32(&b, 0, cash)
        Bytes.i16(&b, 4, ship)
        Bytes.i16(&b, 6, 128)
        for i in 1..<4 { Bytes.i16(&b, 6 + i * 2, -1) }
        for i in 0..<4 { Bytes.i16(&b, 14 + i * 2, -1) }
        for i in 0..<4 { Bytes.i16(&b, 32 + i * 2, -1) }
        Bytes.i16(&b, 48, -1)
        Bytes.i16(&b, 308, 1); Bytes.i16(&b, 310, 1); Bytes.i16(&b, 312, 1177)
        return CharRes(Resource(type: NovaType.char, id: 128, name: ".Trader", data: Data(b)))
    }

    // MARK: A new pilot owns their hull's stock weapon

    func testNewPilotOwnsTheStartingHullsStockWeapon() {
        let game = makeGameData()
        let pilot = PilotFactory.make(name: "P", isMale: true,
                                      scenario: charFor(ship: 128, cash: 1000),
                                      game: game, seed: 1)
        XCTAssertEqual(pilot.outfits[200], 1,
                       "the Shuttle's stock blaster is owned as the outfit that installs it")
        XCTAssertEqual(pilot.hullFittingsGranted, true)
    }

    func testStockAmmoAndDefaultItemsArriveTogether() {
        let game = makeGameData()
        var pilot = PilotFactory.make(name: "P", isMale: true,
                                      scenario: charFor(ship: 128, cash: 10_000_000),
                                      game: game, seed: 1)
        XCTAssertTrue(PilotEconomy.buyShip(&pilot, game.ship(129)!, game: game))
        XCTAssertEqual(pilot.outfits[201], 1, "the launcher")
        XCTAssertEqual(pilot.outfits[202], 12, "…its 12 rounds of AmmoLoad")
        XCTAssertEqual(pilot.outfits[210], 1, "…and the hull's DefaultItems")
        XCTAssertNil(pilot.outfits[200], "the old hull's blaster went with the trade-in")
    }

    // MARK: …exactly once

    func testStockWeaponIsMountedOnceNotTwice() {
        let game = makeGameData()
        let galaxy = Galaxy(game: game)
        let pilot = PilotFactory.make(name: "P", isMale: true,
                                      scenario: charFor(ship: 128, cash: 1000),
                                      game: game, seed: 1)
        let lo = PilotEconomy.loadout(pilot, galaxy: galaxy)
        // Guards against a doubled stock blaster.
        XCTAssertEqual(lo?.weapons.first(where: { $0.id == 300 })?.count, 1)
        XCTAssertEqual(lo?.weapons.count, 1)
        // EC-08.
        XCTAssertEqual(PilotEconomy.freeMass(pilot, galaxy: galaxy), 20,
                       "a stock hull shows exactly its resource FreeMass")
        XCTAssertEqual(lo?.massCapacity, 23)
        XCTAssertEqual(lo?.freeGunSlots, 1,
                       "…and consumes one of the hull's two gun mounts")
    }

    /// NPCs ignore DefaultItems but keep stock weapons.
    func testNPCsStillGetTheirHullWeapons() {
        let galaxy = Galaxy(game: makeGameData())
        let npc = galaxy.loadout(shipID: 128, includeDefaultItems: false)
        XCTAssertEqual(npc?.weapons.first(where: { $0.id == 300 })?.count, 1)
    }

    func testUnsellableHullWeaponStaysWithTheHull() {
        let game = makeGame([
            shipResource(id: 128, cargo: 10, freeMass: 20,
                         stockWeapons: [(id: 400, count: 2, ammo: 0)]),
            weaponResource(id: 400, name: "Prototype Lance"),
        ])
        let galaxy = Galaxy(game: game)
        XCTAssertTrue(PilotEconomy.hullFittings(game.ship(128)!, game: game).isEmpty,
                      "nothing to materialise — no outfit installs weapon 400")
        var pilot = PlayerState(shipType: 128)
        pilot.hullFittingsGranted = true
        XCTAssertEqual(PilotEconomy.loadout(pilot, galaxy: galaxy)?
                        .weapons.first(where: { $0.id == 400 })?.count, 2,
                       "so the hull keeps carrying it")
    }

    // MARK: Old saves

    func testMigrationArmsAnOlderPilotAndIsIdempotent() {
        let game = makeGameData()
        var pilot = PlayerState(pilotName: "Old", shipType: 128)
        XCTAssertNil(pilot.hullFittingsGranted)

        XCTAssertTrue(PilotEconomy.migrateHullFittings(&pilot, game: game))
        XCTAssertEqual(pilot.outfits[200], 1,
                       "without this the pilot would launch unarmed")
        XCTAssertEqual(pilot.hullFittingsGranted, true)

        XCTAssertFalse(PilotEconomy.migrateHullFittings(&pilot, game: game))
        XCTAssertEqual(pilot.outfits[200], 1, "a second pass hands out nothing more")
    }

    func testMigrationDoesNotDuplicateAPurchasedHullsFittings() {
        let game = makeGameData()
        var pilot = PlayerState(pilotName: "Old", shipType: 129)
        pilot.outfits = [201: 1, 202: 12, 210: 1]

        XCTAssertTrue(PilotEconomy.migrateHullFittings(&pilot, game: game))
        XCTAssertEqual(pilot.outfits[201], 1)
        XCTAssertEqual(pilot.outfits[202], 12)
        XCTAssertEqual(pilot.outfits[210], 1)
    }

    // MARK: Mission hull swaps

    /// 0x00449370 (MS-18).
    func testMissionKeepOutfitsSwapChangesOnlyTheClass() {
        let game = makeGameData()
        var pilot = PlayerState(shipType: 128)
        pilot.outfits = [200: 1]
        let engine = StoryEngine(game: game, player: pilot)
        engine.apply(set: "C129")

        XCTAssertEqual(engine.player.shipType, 129)
        XCTAssertEqual(engine.player.outfits, [200: 1], "C keeps what the player brought and adds nothing")
    }

    func testDefaultOutfitSwapClampsOwnedCounts() {
        var resources = [
            shipResource(id: 128, cargo: 10, freeMass: 20, maxGuns: 2),
            shipResource(id: 129, cargo: 20, freeMass: 40,
                         stockWeapons: [(id: 301, count: 1, ammo: 12)], maxGuns: 2),
            outfitResource(id: 201, name: "Missile Launcher", mass: 5, cost: 20000,
                           installsWeapon: 301, isFixedGun: true),
            outfitResource(id: 202, name: "Missile", mass: 0, cost: 750, ammoFor: 301),
        ]
        var launcher = [UInt8](weaponResource(id: 301, name: "Missile Launcher").data)
        Bytes.i16(&launcher, 108, 20)                      // MaxAmmo 20
        resources.append(Resource(type: NovaType.weapon, id: 301, name: "Missile Launcher", data: Data(launcher)))
        let game = makeGame(resources)
        var pilot = PlayerState(shipType: 128)
        pilot.outfits = [202: 30]
        let engine = StoryEngine(game: game, player: pilot)
        engine.apply(set: "E129")
        XCTAssertEqual(engine.player.outfits[201], 1)
        XCTAssertEqual(engine.player.outfits[202], 20, "30 + 12 missiles clamped to one launcher's 20")
    }

    // MARK: Original quirk: carried fighters omitted on Hxxx/Exxx and new pilots

    private func carrierGame() -> NovaGame {
        var bay = [UInt8](weaponResource(id: 305, name: "Fighter Bay").data)
        Bytes.i16(&bay, 8, 99)                             // guidance 99: carried ship
        Bytes.i16(&bay, 12, 129)
        return makeGame([
            shipResource(id: 129, cargo: 10, freeMass: 40, stockWeapons: [(id: 305, count: 1, ammo: 4)]),
            Resource(type: NovaType.weapon, id: 305, name: "Fighter Bay", data: Data(bay)),
            outfitResource(id: 203, name: "Fighter Bay", installsWeapon: 305),
            outfitResource(id: 204, name: "Fighter", ammoFor: 305),
        ])
    }

    func testHxxxLeavesBayEmptyButPurchaseKeepsFighters() {
        let game = carrierGame()
        var pilot = PlayerState(shipType: 128)
        let engine = StoryEngine(game: game, player: pilot)
        engine.apply(set: "H129")
        XCTAssertEqual(engine.player.outfits[203], 1, "the bay itself is installed")
        XCTAssertNil(engine.player.outfits[204], "original: the class-slot write leaves the bay with no fighters")
        PilotEconomy.grantHullFittings(&pilot, ship: game.ship(129)!, game: game)
        XCTAssertEqual(pilot.outfits[204], 4)
    }
}
