import Foundation
import NovaSwiftKit

public enum GameSession {

    /// `seed` makes a session replayable. `configure` runs before the initial population, so pilot-dependent gating applies to the first fill.
    @discardableResult
    public static func makeWorld(game: NovaGame, systemID: Int, player: Ship,
                                 galaxy existing: Galaxy? = nil,
                                 flightTuning: FlightTuning = .default,
                                 combatTuning: CombatTuning = .default,
                                 seed: UInt64 = 0x5EED_1234,
                                 spawnModel: Spawner.SpawnModel = .original,
                                 enhancements: GameplayEnhancements = GameplayEnhancements(),
                                 configure: ((World) -> Void)? = nil) -> (world: World, galaxy: Galaxy) {
        let galaxy = existing ?? Galaxy(game: game, flightTuning: flightTuning, combatTuning: combatTuning)

        if player.weapons.isEmpty, player.shipTypeID >= 128, let spec = galaxy.shipSpec(player.shipTypeID) {
            player.maxShield = spec.maxShield; player.shield = spec.maxShield
            player.maxArmor = spec.maxArmor; player.armor = spec.maxArmor
            player.shieldRechargePerSec = spec.shieldRechargePerSec
            player.armorRechargePerSec = spec.armorRechargePerSec
            player.radius = spec.radius
            player.exitPoints = spec.exitPoints
            player.weapons = spec.mounts.map { WeaponMount(spec: $0.spec, ammo: $0.ammo, count: $0.count) }
            if player.government == independentGovt { player.government = spec.government }
        }

        // A reused galaxy built ships with its own scales; keep them.
        let world = World(player: player, tuning: existing?.flightTuning ?? flightTuning, combatTuning: combatTuning)
        world.rng = NovaRandom(seed: seed)
        world.galaxy = galaxy
        world.player.engineGlow = EngineGlow()
        world.beginPlayerHullLaunch()   // takeoff / arrival: a folding hull unfolds (0x00457580)
        world.enhancements = enhancements
        world.diplomacy = galaxy.makeDiplomacy()
        world.systemContext = galaxy.systemContext(for: systemID)
        if let sys = game.system(systemID) {
            world.systemInterference = sys.interference   // sensor static (sÿst.Interference)
            world.systemMurk = sys.murk                    // visual fog (sÿst.Murk)
            world.systemBackgroundColor = sys.backgroundColor  // backdrop tint (sÿst.BkgndColor)
            let spawner = Spawner(galaxy: galaxy, table: SpawnTable(system: sys))
            spawner.model = spawnModel
            world.spawner = spawner
            configure?(world)
            spawner.populate(world)
            world.populateAsteroids(typeIDs: sys.asteroidTypeIDs, count: sys.asteroidCount)
        } else {
            configure?(world)
        }
        return (world, galaxy)
    }

    /// Same day = same cast. Wrapping arithmetic so it can't trap.
    public static func worldSeed(systemID: Int, day: Int) -> UInt64 {
        var h = UInt64(bitPattern: Int64(systemID)) &* 0x9E37_79B9_7F4A_7C15
        h = (h ^ UInt64(bitPattern: Int64(day))) &* 0xD1B5_4A32_D192_ED03
        h ^= h >> 29
        return h &+ 0x5EED_1234
    }
}
