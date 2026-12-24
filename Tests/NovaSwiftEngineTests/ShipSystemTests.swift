import XCTest
@testable import NovaSwiftKit
@testable import NovaSwiftEngine

final class ShipSystemTests: XCTestCase {

    // MARK: byte builders

    private func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
        let u = UInt16(bitPattern: Int16(truncatingIfNeeded: v))
        b[off] = UInt8(u >> 8); b[off + 1] = UInt8(u & 0xff)
    }

    private func weapon(_ id: Int, name: String) -> Resource {
        var b = [UInt8](repeating: 0, count: 130)
        put16(&b, 0, 30)    // reload
        put16(&b, 2, 60)    // duration
        put16(&b, 4, 10)    // armor damage
        put16(&b, 6, 10)    // shield damage
        put16(&b, 8, -1)    // guidance: unguided
        put16(&b, 10, 100)  // speed
        return Resource(type: NovaType.weapon, id: id, name: name, data: Data(b))
    }

    private func makeGame() -> NovaGame {
        var col = ResourceCollection()

        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 0, 50)    // cargo
        put16(&ship, 2, 100)   // shield
        put16(&ship, 4, 200)   // accel
        put16(&ship, 6, 300)   // speed
        put16(&ship, 8, 30)    // turn
        put16(&ship, 10, 400)  // fuel (4 jumps)
        put16(&ship, 12, 40)   // free mass
        put16(&ship, 14, 80)   // armor
        put16(&ship, 16, 20)   // shield recharge
        put16(&ship, 42, 4)    // max guns
        put16(&ship, 18, 128); put16(&ship, 26, 1)   // stock weapon 128 ×1
        put16(&ship, 78, 200); put16(&ship, 86, 1)   // preinstalled outfit 200 ×1
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var out = [UInt8](repeating: 0, count: 40)
        put16(&out, 2, 5)                     // mass 5
        put16(&out, 26, 4); put16(&out, 28, 50)  // shield +50
        put16(&out, 18, 2); put16(&out, 20, 30)   // freeCargo +30
        put16(&out, 22, 15); put16(&out, 24, 37)  // afterburner (fuel 37)
        put16(&out, 6, 1); put16(&out, 8, 129) // grants weapon 129
        col.add(Resource(type: NovaType.outfit, id: 200, name: "Combat Kit", data: Data(out)))

        col.add(weapon(128, name: "Blaster"))
        col.add(weapon(129, name: "Missile"))
        return NovaGame(col)
    }

    // MARK: loadout aggregation

    func testLoadoutAggregatesOutfits() throws {
        let galaxy = Galaxy(game: makeGame())
        let lo = try XCTUnwrap(galaxy.loadout(shipID: 128))

        XCTAssertEqual(lo.maxShield, 150, "base 100 + outfit 50")
        XCTAssertEqual(lo.maxArmor, 80)
        XCTAssertEqual(lo.cargoCapacity, 80, "base 50 + outfit 30")
        XCTAssertEqual(lo.maxFuel, 400)
        XCTAssertEqual(lo.jumpRange, 4)
        XCTAssertNotNil(lo.afterburner, "outfit grants an afterburner")
        XCTAssertEqual(lo.usedMass, 5)
        // EC-08: the loader adds the stock loadout's mass to FreeMass.
        XCTAssertEqual(lo.massCapacity, 45, "FreeMass 40 + the 5 t DefaultItem")
        XCTAssertEqual(lo.freeMass, 40, "45 capacity − 5 used by the preinstalled outfit")
        XCTAssertEqual(Set(lo.weapons.map(\.id)), [128, 129])
    }

    func testFreeMassActuallyShrinksAsOutfitsAreBought() throws {
        // Regression: `freeMass` collapsed to the hull constant regardless of outfits.
        let galaxy = Galaxy(game: makeGame())
        let zero = try XCTUnwrap(galaxy.loadout(shipID: 128, extraOutfits: [:]))
        let one = try XCTUnwrap(galaxy.loadout(shipID: 128, extraOutfits: [200: 1]))
        let three = try XCTUnwrap(galaxy.loadout(shipID: 128, extraOutfits: [200: 3]))

        XCTAssertEqual(zero.freeMass, 40, "the stock hull shows its FreeMass (EC-08)")
        XCTAssertEqual(one.freeMass, 35, "one more 5-ton outfit bought on top")
        XCTAssertEqual(three.freeMass, 25, "three more 5-ton outfits bought on top")
        XCTAssertEqual(one.massCapacity, zero.massCapacity, "the ceiling itself never moves, only usedMass")
    }

    func testMassExpansionSellsCargoForMass() throws {
        // Mass Expansion is just negative `Mass` plus negative `.freeCargo`.
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 0, 50)    // cargo (Holds)
        put16(&ship, 12, 10)   // free mass
        col.add(Resource(type: NovaType.ship, id: 128, name: "Hauler", data: Data(ship)))

        var out = [UInt8](repeating: 0, count: 40)
        put16(&out, 2, -10)                       // Mass field: frees 10 tons
        put16(&out, 18, 2); put16(&out, 20, -15)   // freeCargo −15
        col.add(Resource(type: NovaType.outfit, id: 300, name: "Mass Expansion", data: Data(out)))

        let galaxy = Galaxy(game: NovaGame(col))
        let lo = try XCTUnwrap(galaxy.loadout(shipID: 128, extraOutfits: [300: 1]))
        XCTAssertEqual(lo.cargoCapacity, 35, "50 − 15 tons sold off")
        XCTAssertEqual(lo.freeMass, 20, "10 + 10 tons freed up")
    }

    func testJumpOutfitsAggregateHopsAndInstantJump() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300)                          // speed
        put16(&ship, 10, 400)                         // fuel
        put16(&ship, 12, 40)                          // free mass
        put16(&ship, 78, 201); put16(&ship, 86, 1)    // preinstalled jump outfit 201 ×1
        col.add(Resource(type: NovaType.ship, id: 128, name: "Runner", data: Data(ship)))

        var out = [UInt8](repeating: 0, count: 40)
        put16(&out, 6, 32);  put16(&out, 8, 2)        // multiJump +2 hops
        put16(&out, 18, 37); put16(&out, 20, 0)       // fastJump (instant; value ignored)
        col.add(Resource(type: NovaType.outfit, id: 201, name: "Jump Organ", data: Data(out)))

        let lo = try XCTUnwrap(Galaxy(game: NovaGame(col)).loadout(shipID: 128))
        XCTAssertEqual(lo.multiJumpDepth, 3, "base 1 + multiJump 2")
        XCTAssertEqual(lo.maxJumpHops, 2, "the jump crosses depth − 1 = 2 route systems (FL-06)")
        XCTAssertTrue(lo.instantJump, "a fastJump outfit makes jumps instant")

        var plain = [UInt8](repeating: 0, count: 2000)
        put16(&plain, 6, 300); put16(&plain, 10, 400); put16(&plain, 12, 40)
        var col2 = ResourceCollection()
        col2.add(Resource(type: NovaType.ship, id: 128, name: "Plain", data: Data(plain)))
        let lo2 = try XCTUnwrap(Galaxy(game: NovaGame(col2)).loadout(shipID: 128))
        XCTAssertEqual(lo2.maxJumpHops, 1)
        XCTAssertFalse(lo2.instantJump)
    }

    func testMakeLoadedShipAppliesEverything() throws {
        let galaxy = Galaxy(game: makeGame())
        let ship = try XCTUnwrap(galaxy.makeLoadedShip(128))

        XCTAssertEqual(ship.maxShield, 150)
        XCTAssertEqual(ship.shield, 150, "starts full")
        XCTAssertEqual(ship.maxFuel, 400)
        XCTAssertEqual(ship.fuel, 400)
        XCTAssertEqual(ship.cargoCapacity, 80)
        XCTAssertNotNil(ship.afterburner)
        XCTAssertEqual(ship.weapons.count, 2, "two resolved weapon mounts")
    }

    /// Regression: ammo 0 was coerced to -1 (unlimited).
    func testAmmoWeaponWithNothingBoughtStartsEmptyNotUnlimited() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 78, 300); put16(&ship, 86, 1)   // preinstalled launcher outfit 300 ×1
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var out = [UInt8](repeating: 0, count: 40)
        put16(&out, 6, 1); put16(&out, 8, 400)     // grants weapon 400
        col.add(Resource(type: NovaType.outfit, id: 300, name: "Missile Launcher", data: Data(out)))

        var wep = [UInt8](repeating: 0, count: 130)
        put16(&wep, 0, 30); put16(&wep, 4, 10); put16(&wep, 6, 10); put16(&wep, 8, -1); put16(&wep, 10, 100)
        put16(&wep, 108, 8)   // MaxAmmo 8 — this weapon tracks ammo
        col.add(Resource(type: NovaType.weapon, id: 400, name: "Missile", data: Data(wep)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        let mount = try XCTUnwrap(ship2.weapons.first { $0.spec.id == 400 })
        XCTAssertEqual(mount.ammo, 0, "no ammo outfit bought — should be empty, not unlimited")
        XCTAssertFalse(mount.ready, "an ammo weapon with zero ammo can't fire")
    }

    func testAmmoWeaponWithAmmoBoughtStartsLoaded() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 78, 300); put16(&ship, 86, 1)   // launcher outfit 300 ×1
        put16(&ship, 80, 301); put16(&ship, 88, 5)   // ammo outfit 301 ×5
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var launcher = [UInt8](repeating: 0, count: 40)
        put16(&launcher, 6, 1); put16(&launcher, 8, 400)   // grants weapon 400
        col.add(Resource(type: NovaType.outfit, id: 300, name: "Missile Launcher", data: Data(launcher)))

        var ammo = [UInt8](repeating: 0, count: 40)
        put16(&ammo, 6, 3); put16(&ammo, 8, 400)   // ammunition for weapon 400
        col.add(Resource(type: NovaType.outfit, id: 301, name: "Missile", data: Data(ammo)))

        var wep = [UInt8](repeating: 0, count: 130)
        put16(&wep, 0, 30); put16(&wep, 4, 10); put16(&wep, 6, 10); put16(&wep, 8, -1); put16(&wep, 10, 100)
        put16(&wep, 12, 272)  // AmmoType 272 → 128+272 = 400 (its own id — self-pooled)
        put16(&wep, 108, 8)   // MaxAmmo 8
        col.add(Resource(type: NovaType.weapon, id: 400, name: "Missile", data: Data(wep)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        let mount = try XCTUnwrap(ship2.weapons.first { $0.spec.id == 400 })
        XCTAssertEqual(mount.ammo, 5, "5 ammo outfits owned, 1 each")
        XCTAssertTrue(mount.ready)
    }

    /// Ammo without a launcher must not create a weapon; players can buy it that way.
    func testAmmoWithNoLauncherDoesNotMaterializeAPhantomWeapon() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 78, 301); put16(&ship, 86, 5)   // ammo outfit 301 ×5 — no launcher owned
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var ammo = [UInt8](repeating: 0, count: 40)
        put16(&ammo, 6, 3); put16(&ammo, 8, 400)   // ammunition for weapon 400
        col.add(Resource(type: NovaType.outfit, id: 301, name: "Missile", data: Data(ammo)))

        var wep = [UInt8](repeating: 0, count: 130)
        put16(&wep, 0, 30); put16(&wep, 4, 10); put16(&wep, 6, 10); put16(&wep, 8, -1); put16(&wep, 10, 100)
        put16(&wep, 108, 8)   // MaxAmmo 8
        col.add(Resource(type: NovaType.weapon, id: 400, name: "Missile", data: Data(wep)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        XCTAssertNil(ship2.weapons.first { $0.spec.id == 400 },
                     "ammo with no launcher must not create a weapon mount")
        XCTAssertTrue(ship2.weapons.isEmpty)
    }

    /// `AmmoType`, not `MaxAmmo == 0`, says whether ammo is tracked (wëap #134: MaxAmmo 0, AmmoType 6).
    func testAmmoTypeNotMaxAmmoDeterminesAmmoTracking() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 78, 300); put16(&ship, 86, 1)   // launcher outfit 300 ×1
        put16(&ship, 80, 301); put16(&ship, 88, 3)   // ammo outfit 301 ×3
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var launcher = [UInt8](repeating: 0, count: 40)
        put16(&launcher, 6, 1); put16(&launcher, 8, 400)   // grants weapon 400
        col.add(Resource(type: NovaType.outfit, id: 300, name: "Missile Launcher", data: Data(launcher)))

        var ammo = [UInt8](repeating: 0, count: 40)
        put16(&ammo, 6, 3); put16(&ammo, 8, 400)   // ammunition for weapon 400
        col.add(Resource(type: NovaType.outfit, id: 301, name: "Missile", data: Data(ammo)))

        var wep = [UInt8](repeating: 0, count: 130)
        put16(&wep, 0, 30); put16(&wep, 4, 10); put16(&wep, 6, 10); put16(&wep, 8, -1); put16(&wep, 10, 100)
        put16(&wep, 12, 272)   // AmmoType 272 → 128+272 = 400 (its own id — self-pooled)
        put16(&wep, 108, 0)    // MaxAmmo 0 — deliberately "unset" per the Bible's documented meaning
        col.add(Resource(type: NovaType.weapon, id: 400, name: "Missile", data: Data(wep)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        let mount = try XCTUnwrap(ship2.weapons.first { $0.spec.id == 400 })
        XCTAssertEqual(mount.ammo, 3, "MaxAmmo == 0 must not force unlimited ammo when AmmoType tracks a pool")
        XCTAssertTrue(mount.ready)
    }

    func testAmmoTypeMinusOneIsAlwaysUnlimited() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 18, 128); put16(&ship, 26, 1)   // stock weapon 128 ×1
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var wep = [UInt8](repeating: 0, count: 130)
        put16(&wep, 0, 30); put16(&wep, 4, 10); put16(&wep, 6, 10); put16(&wep, 8, -1); put16(&wep, 10, 100)
        put16(&wep, 12, -1)     // AmmoType -1 — unlimited
        put16(&wep, 108, 50)    // MaxAmmo set anyway — must still be ignored
        col.add(Resource(type: NovaType.weapon, id: 128, name: "Blaster", data: Data(wep)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        let mount = try XCTUnwrap(ship2.weapons.first { $0.spec.id == 128 })
        XCTAssertEqual(mount.ammo, -1, "AmmoType -1 is unlimited regardless of MaxAmmo")
        XCTAssertTrue(mount.ready)
    }

    /// Mounts can share a pool: `AmmoType` + 128 names the pool's wëap (#138/#139).
    func testSharedAmmoPoolAcrossMountVariants() throws {
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 6, 300); put16(&ship, 10, 400); put16(&ship, 12, 40)
        put16(&ship, 78, 300); put16(&ship, 86, 2)   // turret outfit 300 ×2 — no pod owned
        put16(&ship, 80, 301); put16(&ship, 88, 15)  // ammo outfit 301 ×15
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))

        var turretOutfit = [UInt8](repeating: 0, count: 40)
        put16(&turretOutfit, 6, 1); put16(&turretOutfit, 8, 401)   // grants weapon 401 (turret variant)
        col.add(Resource(type: NovaType.outfit, id: 300, name: "Raven Rocket Turret", data: Data(turretOutfit)))

        var ammoOutfit = [UInt8](repeating: 0, count: 40)
        put16(&ammoOutfit, 6, 3); put16(&ammoOutfit, 8, 400)   // .ammunition names weapon 400 (the pod variant, unowned)
        col.add(Resource(type: NovaType.outfit, id: 301, name: "Raven Rocket", data: Data(ammoOutfit)))

        var pod = [UInt8](repeating: 0, count: 130)
        put16(&pod, 0, 15); put16(&pod, 4, 12); put16(&pod, 6, 8); put16(&pod, 8, -1); put16(&pod, 10, 1500)
        put16(&pod, 12, 272)   // AmmoType 272 → 128+272 = 400 (its own id)
        col.add(Resource(type: NovaType.weapon, id: 400, name: "Raven Rocket", data: Data(pod)))

        var turretWeapon = [UInt8](repeating: 0, count: 130)
        put16(&turretWeapon, 0, 20); put16(&turretWeapon, 4, 12); put16(&turretWeapon, 6, 6); put16(&turretWeapon, 8, -1); put16(&turretWeapon, 10, 1300)
        put16(&turretWeapon, 12, 272)   // AmmoType 272 → 128+272 = 400 (the pod's id, NOT its own 401)
        col.add(Resource(type: NovaType.weapon, id: 401, name: "Raven Turret", data: Data(turretWeapon)))

        let ship2 = try XCTUnwrap(Galaxy(game: NovaGame(col)).makeLoadedShip(128))
        let mount = try XCTUnwrap(ship2.weapons.first { $0.spec.id == 401 })
        XCTAssertEqual(mount.count, 2)
        XCTAssertEqual(mount.ammo, 15, "the turret must draw from the pod's ammo pool despite the id mismatch")
        XCTAssertTrue(mount.ready)
        XCTAssertNil(ship2.weapons.first { $0.spec.id == 400 }, "the pod variant itself was never owned")
    }

    func testSkillVarianceScalesSpeedAndThrustButNotTurn() throws {
        // FL-15: (range(2p + 1) + 100 − p) × 0.01 on speed and thrust, times SkillMult.
        var col = ResourceCollection()
        var ship = [UInt8](repeating: 0, count: 2000)
        put16(&ship, 4, 200)   // accel
        put16(&ship, 6, 300)   // speed
        put16(&ship, 8, 30)    // turn
        put16(&ship, 96, 20)   // SkillVar: 20%
        col.add(Resource(type: NovaType.ship, id: 128, name: "Fighter", data: Data(ship)))
        var govt = [UInt8](repeating: 0, count: 200)
        put16(&govt, 48, 150)  // SkillMult 1.5
        col.add(Resource(type: NovaType.govt, id: 128, name: "Elite", data: Data(govt)))
        let galaxy = Galaxy(game: NovaGame(col))

        let stock = try XCTUnwrap(galaxy.makeShip(128))
        XCTAssertEqual(stock.stats.acceleration, 200 * 0.18, accuracy: 1e-9, "no roll supplied -> no variance")
        XCTAssertEqual(stock.stats.maxSpeed, 300 * 0.30, accuracy: 1e-9)

        var rng = NovaRandom(seed: 1 as UInt32)
        var scales: [Double] = []
        for _ in 0..<500 { scales.append(galaxy.skillVarianceScale(classOf: 128, rng: &rng)) }
        XCTAssertEqual(scales.min()!, 0.80, accuracy: 1e-9)
        XCTAssertEqual(scales.max()!, 1.20, accuracy: 1e-9)

        let ace = try XCTUnwrap(galaxy.makeShip(128, government: independentGovt, skillScale: 1.2))
        XCTAssertEqual(ace.stats.acceleration, 200 * 0.18 * 1.2, accuracy: 1e-9)
        XCTAssertEqual(ace.stats.maxSpeed, 300 * 0.30 * 1.2, accuracy: 1e-9)
        XCTAssertEqual(ace.stats.turnRate, stock.stats.turnRate, accuracy: 1e-12, "variance never touches turn")

        let elite = try XCTUnwrap(galaxy.makeShip(128, government: 128, skillScale: 1.0))
        XCTAssertEqual(elite.stats.maxSpeed, 300 * 0.30 * 1.5, accuracy: 1e-9, "gövt SkillMult scales top speed")
        XCTAssertEqual(elite.stats.acceleration, 200 * 0.18 * 1.5, accuracy: 1e-9, "…and thrust")
    }

    // MARK: fuel / jumps

    func testHyperspaceFuelConsumption() throws {
        let ship = try XCTUnwrap(Galaxy(game: makeGame()).makeLoadedShip(128))
        XCTAssertTrue(ship.canJump)
        XCTAssertTrue(ship.consumeJumpFuel())
        XCTAssertEqual(ship.fuel, 300, "one jump costs 100")
        XCTAssertTrue(ship.consumeJumpFuel()); XCTAssertTrue(ship.consumeJumpFuel())
        XCTAssertTrue(ship.consumeJumpFuel())     // 0 left
        XCTAssertFalse(ship.canJump)
        XCTAssertFalse(ship.consumeJumpFuel(), "no fuel → no jump, no spend")
        XCTAssertEqual(ship.fuel, 0)
    }

    // MARK: afterburner

    func testAfterburnerBurnsFuelAndBoosts() throws {
        let ship = try XCTUnwrap(Galaxy(game: makeGame()).makeLoadedShip(128))
        var intent = ControlIntent()
        intent.thrust = true; intent.afterburner = true
        let before = ship.fuel
        ship.step(1.0, intent: intent, tuning: .default)
        XCTAssertTrue(ship.afterburnerActive)
        XCTAssertEqual(ship.fuel, before - 37 * 0.999, accuracy: 0.001, "ModVal × 0.0333 per tick")
        for _ in 0..<20 { ship.step(0.1, intent: intent, tuning: .default) }
        XCTAssertGreaterThan(ship.fuel, 0, "still burning")
        XCTAssertTrue(ship.afterburnerActive)
        XCTAssertGreaterThan(ship.velocity.length, ship.stats.maxSpeed)
    }

    func testAfterburnerInertWithoutFuel() throws {
        let ship = try XCTUnwrap(Galaxy(game: makeGame()).makeLoadedShip(128))
        ship.fuel = 0
        var intent = ControlIntent(); intent.thrust = true; intent.afterburner = true
        ship.step(1.0, intent: intent, tuning: .default)
        XCTAssertFalse(ship.afterburnerActive, "no fuel → no burn")
    }

    // MARK: cargo hold

    func testCargoLoadRespectsCapacity() throws {
        let ship = try XCTUnwrap(Galaxy(game: makeGame()).makeLoadedShip(128))
        XCTAssertEqual(ship.cargoFree, 80)
        XCTAssertEqual(ship.loadCargo(1, tons: 30), 30)
        XCTAssertEqual(ship.cargoUsed, 30)
        XCTAssertEqual(ship.loadCargo(2, tons: 100), 50, "only 50 tons of room left")
        XCTAssertEqual(ship.cargoUsed, 80)
        XCTAssertEqual(ship.loadCargo(3, tons: 10), 0, "hold is full")
        XCTAssertEqual(ship.unloadCargo(1, tons: 10), 10)
        XCTAssertEqual(ship.cargoUsed, 70)
        XCTAssertEqual(ship.unloadCargo(1, tons: 999), 20, "can't remove more than held")
        XCTAssertNil(ship.cargo[1])
    }

    // MARK: `shïp.DefaultItems` is player-only

    /// `DefaultItems` apply when the player buys or captures; AI ships ignore them (Bible).
    func testAIShipsIgnoreDefaultItemsButThePlayerGetsThem() throws {
        let galaxy = Galaxy(game: makeGame())

        let player = try XCTUnwrap(galaxy.makeLoadedShip(128))
        XCTAssertEqual(player.maxShield, 150, "hull 100 + the preinstalled kit's +50")
        XCTAssertEqual(player.cargoCapacity, 80, "hull 50 + the kit's +30")
        XCTAssertNotNil(player.afterburner, "the kit's afterburner is fitted")
        XCTAssertEqual(Set(player.weapons.map(\.spec.id)), [128, 129],
                       "stock weapon plus the one the kit grants")

        let npc = try XCTUnwrap(galaxy.makeLoadedShip(128, includeDefaultItems: false))
        XCTAssertEqual(npc.maxShield, 100, "an AI hull gets no DefaultItems shield boost")
        XCTAssertEqual(npc.cargoCapacity, 50, "…nor the extra hold")
        XCTAssertNil(npc.afterburner, "…nor the afterburner")
        XCTAssertEqual(Set(npc.weapons.map(\.spec.id)), [128],
                       "an NPC flies its hull's own stock armament, nothing more")

        let equipped = try XCTUnwrap(galaxy.makeLoadedShip(128, extraOutfits: [200: 1],
                                                           includeDefaultItems: false))
        XCTAssertEqual(equipped.maxShield, 150)
    }

    // MARK: disable-only weapons (`wëap.Flags2` 0x1000)

    private func pound(with weapon: WeaponSpec) -> Ship {
        let attacker = Ship(name: "A", stats: ShipStats(maxSpeed: 300, acceleration: 200, turnRate: .pi))
        let world = World(player: attacker)
        let victim = Ship(name: "B", stats: ShipStats(maxSpeed: 300, acceleration: 200, turnRate: .pi),
                          position: Vec2(0, 300))
        victim.maxShield = 0; victim.shield = 0
        victim.maxArmor = 100; victim.armor = 100
        victim.shieldRechargePerSec = 0; victim.armorRechargePerSec = 0
        victim.radius = 20
        victim.government = 200
        _ = world.addNPC(victim)

        attacker.weapons = [WeaponMount(spec: weapon)]
        attacker.currentTargetID = victim.entityID
        world.intent.firePrimary = true
        for _ in 0..<120 { world.step(1.0 / 30.0) }
        return victim
    }

    private func stunner(disablesOnly: Bool) -> WeaponSpec {
        var flags = WeaponBehaviorFlags(); flags.disablesOnly = disablesOnly
        return WeaponSpec(id: 400, name: "Stunner", shieldDamage: 0, armorDamage: 1000,
                          reloadSeconds: 0.1, projectileSpeed: 900, range: 2000,
                          accuracyRadians: 0, isBeam: false, isGuided: false, turnRate: 0,
                          blastRadius: 0, ammoPerShot: 0, flags: flags)
    }

    func testDisableOnlyWeaponCripplesButNeverKills() {
        let victim = pound(with: stunner(disablesOnly: true))
        XCTAssertTrue(victim.isAlive, "a disable-only weapon must never finish a ship off")
        XCTAssertTrue(victim.disabled, "…but it does carry it down to a boardable hulk")

        // `wëap` Flags2 0x1000.
        let killed = pound(with: stunner(disablesOnly: false))
        XCTAssertFalse(killed.isAlive, "the same weapon without Flags2 0x1000 destroys the target")
    }
}
