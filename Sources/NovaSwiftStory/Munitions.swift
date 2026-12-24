import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// In the original an ammo outfit's count is the bank's loaded rounds (0x00462ec0), so spent rounds stay spent.
/// This folds flight usage back into `PlayerState.outfits`.
public enum Munitions {

    @discardableResult
    public static func record(_ ship: Ship, into state: inout PlayerState, game: NovaGame) -> Bool {
        var rounds: [Int: Int] = [:]                       // ammo pool → rounds aboard
        for mount in ship.weapons where mount.spec.ammoPerShot > 0 && mount.ammo >= 0 {
            guard mount.spec.ammoTypeRaw >= 0, !isFighterBay(mount.spec.id, ship: ship) else { continue }
            let pool = 128 + mount.spec.ammoTypeRaw
            // Mounts sharing a pool were each seeded with all of it, so the emptiest is what's left.
            rounds[pool] = min(rounds[pool] ?? .max, mount.ammo)
        }
        for bay in ship.fighterBays {
            rounds[bay.spec.bayWeaponID, default: 0] += bay.docked + bay.deployed.count
        }
        var changed = false
        for (pool, aboard) in rounds {
            changed = reconcile(pool: pool, rounds: aboard, state: &state, game: game) || changed
        }
        return changed
    }

    /// nil if no outfit loads the bay; it then flies full.
    public static func carriedFighters(bayWeaponID: Int, capacity: Int, state: PlayerState, game: NovaGame) -> Int? {
        let loaders = ammoOutfits(forPool: bayWeaponID, game: game)
        guard !loaders.isEmpty else { return nil }
        let owned = loaders.reduce(0) { $0 + (state.outfits[$1] ?? 0) }
        return min(capacity, owned)
    }

    public static func loadCarriedFighters(into ship: Ship, state: PlayerState, game: NovaGame) {
        for bay in ship.fighterBays {
            guard let carried = carriedFighters(bayWeaponID: bay.spec.bayWeaponID, capacity: bay.spec.capacity,
                                                state: state, game: game) else { continue }
            bay.docked = carried
            ship.weapons.first { $0.spec.id == bay.spec.bayWeaponID }?.ammo = carried
        }
    }

    /// Banks sharing a pool hold the whole count; a bay keeps deployed fighters and docks the rest.
    public static func reload(_ ship: Ship, from state: PlayerState, game: NovaGame) {
        for mount in ship.weapons where mount.spec.ammoPerShot > 0 && mount.ammo >= 0 {
            guard mount.spec.ammoTypeRaw >= 0, !isFighterBay(mount.spec.id, ship: ship) else { continue }
            let loaders = ammoOutfits(forPool: 128 + mount.spec.ammoTypeRaw, game: game)
            guard !loaders.isEmpty else { continue }
            mount.ammo = loaders.reduce(0) { $0 + (state.outfits[$1] ?? 0) }
        }
        for bay in ship.fighterBays {
            guard let carried = carriedFighters(bayWeaponID: bay.spec.bayWeaponID, capacity: bay.spec.capacity,
                                                state: state, game: game) else { continue }
            bay.docked = max(0, carried - bay.deployed.count)
            ship.weapons.first { $0.spec.id == bay.spec.bayWeaponID }?.ammo = bay.docked
        }
    }


    private static func isFighterBay(_ weaponID: Int, ship: Ship) -> Bool {
        ship.fighterBays.contains { $0.spec.bayWeaponID == weaponID }
    }

    private static func ammoOutfits(forPool pool: Int, game: NovaGame) -> [Int] {
        game.outfits().filter { $0.ammoFor.contains(pool) }.map(\.id).sorted()
    }

    private static func reconcile(pool: Int, rounds: Int, state: inout PlayerState, game: NovaGame) -> Bool {
        let loaders = ammoOutfits(forPool: pool, game: game)
        guard !loaders.isEmpty else { return false }
        let before = loaders.map { state.outfits[$0] ?? 0 }
        var balance = max(0, rounds)
        for id in loaders {
            let owned = state.outfits[id] ?? 0
            guard owned > 0 else { continue }
            if owned < balance {
                balance -= owned
            } else {
                state.outfits[id] = balance > 0 ? balance : nil
                balance = 0
            }
        }
        if balance > 0 {
            let first = loaders[0]
            state.outfits[first, default: 0] += balance
        }
        return loaders.map { state.outfits[$0] ?? 0 } != before
    }
}
