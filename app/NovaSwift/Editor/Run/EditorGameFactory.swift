#if os(macOS)
import SwiftUI
import SpriteKit
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

// Playable sandbox sessions over base ⊕ plug-in layer; nothing here may reach player saves.
// The pilot is `PilotStore(editorSandbox:)`; only the throwaway `EditorSpriteSync` cache is written.

/// `@unchecked Sendable`: `Galaxy` is only used on the main actor after hand-off.
struct EditorBuild: @unchecked Sendable {
    let game: NovaGame
    let galaxy: Galaxy
    let collection: ResourceCollection
    let totalMillis: Double
    let spriteSyncMillis: Double
    let warmMillis: Double
    let changedSprites: Int
    var defaultStart: (systemID: Int, shipID: Int)? = nil
    var catalogs: EditorCatalogs? = nil
}

struct EditorCatalogs: Sendable {
    var ships: [EditorPick] = []
    var outfits: [EditorPick] = []
    var fleets: [EditorPick] = []
    var systems: [EditorPick] = []
    var missions: [EditorPick] = []
    var govts: [EditorPick] = []

    static func make(game: NovaGame) -> EditorCatalogs {
        EditorCatalogs(
            ships: game.ships().map { EditorPick(id: $0.id, title: $0.displayName, subtitle: "shïp") },
            outfits: game.outfits().map { EditorPick(id: $0.id, title: $0.outfitterDisplayName, subtitle: "oütf") },
            fleets: game.fleets().map { EditorPick(id: $0.id, title: $0.name.novaDisplayName, subtitle: "flët") },
            systems: game.systems().map { EditorPick(id: $0.id, title: $0.displayName, subtitle: "sÿst") },
            missions: game.missions().map { EditorPick(id: $0.id, title: $0.displayName, subtitle: "mïsn") },
            govts: game.govts().map { EditorPick(id: $0.id, title: $0.displayName, subtitle: "gövt") })
    }
}

enum EditorGameFactory {

    enum BuildError: LocalizedError {
        case noSystems
        case noShips
        var errorDescription: String? {
            switch self {
            case .noSystems: return "The collection has no star systems (sÿst)."
            case .noShips: return "The collection has no ships (shïp)."
            }
        }
    }

    /// `base` nil skips the disk cache. nil ids mean the scenario default, returned as `defaultStart`.
    static func build(collection: ResourceCollection,
                      base: ResourceCollection?,
                      flightTuning: FlightTuning,
                      systemID: Int?, shipID: Int?,
                      catalogs wantsCatalogs: Bool = false,
                      hd: EditorHD.Inputs? = nil) async -> Result<EditorBuild, Error> {
        await Task.detached(priority: .userInitiated) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            func ms(since t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000 }

            var syncMs = 0.0, changed = 0
            let cache: SpriteDiskCache?
            if let base {
                let t = DispatchTime.now().uptimeNanoseconds
                let r = EditorSpriteSync.shared.sync(effective: collection, base: base)
                cache = r.cache; changed = r.changed
                syncMs = ms(since: t)
            } else {
                cache = nil
            }

            var game = NovaGame(collection, spriteCache: cache)
            game.iniStringOverrides = [:]
            guard !game.systems().isEmpty else { return .failure(BuildError.noSystems) }
            guard !game.ships().isEmpty else { return .failure(BuildError.noShips) }
            let galaxy = Galaxy(game: game, flightTuning: flightTuning)

            if let hd { EditorHD.shared.ensure(collection: collection, game: game, inputs: hd) }
            let tw = DispatchTime.now().uptimeNanoseconds
            let dflt = defaultStart(game: game)
            warm(game: game, systemID: systemID ?? dflt?.systemID, shipID: shipID ?? dflt?.shipID)
            let cats: EditorCatalogs? = wantsCatalogs ? EditorCatalogs.make(game: game) : nil
            let warmMs = ms(since: tw)

            let total = ms(since: t0)
            Log.data.info("EditorGameFactory.build: \(total, format: .fixed(precision: 1), privacy: .public) ms (sync \(syncMs, format: .fixed(precision: 1), privacy: .public), warm \(warmMs, format: .fixed(precision: 1), privacy: .public), \(changed, privacy: .public) changed sprite(s))")
            return .success(EditorBuild(game: game, galaxy: galaxy, collection: collection,
                                        totalMillis: total, spriteSyncMillis: syncMs,
                                        warmMillis: warmMs, changedSprites: changed,
                                        defaultStart: dflt, catalogs: cats))
        }.value
    }

    /// Safe off-main: `NovaGame`'s caches are lock-guarded and shared by copies.
    static func warm(game: NovaGame, systemID: Int?, shipID: Int?) {
        if let systemID { _ = game.stellarObjects(in: systemID) }
        if let shipID {
            _ = game.shipSprite(shipID)
            _ = game.engineGlowSprite(shipID)
            _ = game.lightSprite(shipID)
            _ = game.weaponGlowSprite(shipID)
            _ = game.altSprite(shipID)
        }
    }

    static func defaultStart(game: NovaGame) -> (systemID: Int, shipID: Int)? {
        let sys = game.startingSystem()?.id ?? game.systems().first?.id
        let scenario = game.startingChar()
        let ship = scenario.flatMap { $0.shipID >= 128 ? $0.shipID : nil } ?? game.ships().first?.id
        guard let sys, let ship else { return nil }
        return (sys, ship)
    }
}

// MARK: - Sprite cache for edited rlëD resources

/// Own cache directory, since the app's (keyed by disk files and bare rlëD id) would shadow or be poisoned by edited sprites.
/// Wiped on first use per process; reverted ids are restored from base.
final class EditorSpriteSync: @unchecked Sendable {
    static let shared = EditorSpriteSync()
    private let lock = NSLock()
    private var cache: SpriteDiskCache?
    private var opened = false
    /// rlëD id → content hash, for ids differing from base.
    private var tracked: [Int: Int] = [:]

    private static let subdirectory = "NovaSwift/EditorSprites"
    private static let fingerprint = "session"

    func sync(effective: ResourceCollection, base: ResourceCollection) -> (cache: SpriteDiskCache?, changed: Int) {
        lock.lock(); defer { lock.unlock() }
        if !opened {
            opened = true
            if let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: false) {
                try? FileManager.default.removeItem(
                    at: caches.appendingPathComponent(Self.subdirectory, isDirectory: true))
            }
            cache = SpriteDiskCache(fingerprint: Self.fingerprint, subdirectory: Self.subdirectory)
        }
        guard let cache else { return (nil, 0) }

        var changedNow: [Int: Resource] = [:]
        for (id, r) in effective.byType[NovaType.rleD] ?? [:] {
            if let b = base.resource(NovaType.rleD, id), b.data == r.data { continue }
            changedNow[id] = r
        }
        for (id, r) in changedNow {
            let h = r.data.hashValue
            guard tracked[id] != h else { continue }
            if let sheet = try? RLED.decode(r.data) { cache.store(id, sheet) }
            tracked[id] = h
        }
        for id in Array(tracked.keys) where changedNow[id] == nil {
            if let b = base.resource(NovaType.rleD, id), let sheet = try? RLED.decode(b.data) {
                cache.store(id, sheet)
            }
            tracked[id] = nil
        }
        return (cache, changedNow.count)
    }
}


struct EditorHostOptions {
    var systemID: Int
    var shipID: Int
    /// Owns hull DefaultItems and stock weapons; nil = stock fittings.
    var outfits: [Int: Int]? = nil
    var position: Vec2? = nil
    var angle: Double = 0
    var velocity: Vec2 = Vec2()
    /// Damage scale 0; separate from the panel's god mode.
    var invulnerable: Bool = false
    var muted: Bool = false
    /// Runs before the first world is built so spawn gates (përs ActiveOn, shïp AppearOn) apply.
    var prepareScene: ((GameScene) -> Void)? = nil
    var hidePlayer: Bool = false
    var shipName: String? = nil
}

extension GameHost {

    static func makeEditorHost(model: AppModel, build: EditorBuild,
                               options o: EditorHostOptions) -> GameHost? {
        let game = build.game, galaxy = build.galaxy
        guard let ship = editorShip(game: game, galaxy: galaxy, shipID: o.shipID, outfits: o.outfits) else {
            return nil
        }
        let art = editorShipArt(game: game, shipID: o.shipID)
        let system = game.system(o.systemID) ?? game.startingSystem() ?? game.systems().first
        let systemID = system?.id ?? 0
        let planets = system.map { editorPlanets(game: game, systemID: $0.id) } ?? []
        let center = galaxy.systemContext(for: systemID).center
        ship.position = o.position ?? (center + Vec2(0, -700))
        ship.angle = o.angle
        ship.velocity = o.velocity
        if o.invulnerable { ship.invulnerable = true }

        let name = o.shipName ?? game.ship(o.shipID)?.displayName ?? "Test Ship"
        let host = GameHost(training: model, ship: ship, textures: art.textures,
                            engineTextures: art.engine, shipName: name, systemID: systemID,
                            planets: planets, systemName: system?.displayName ?? "",
                            game: game, galaxy: galaxy,
                            shieldTextures: art.shield, lightTextures: art.lights,
                            weaponGlowTextures: art.weaponGlow, altTextures: art.alt,
                            hullAnim: art.hullAnim,
                            playerDamageScale: o.invulnerable ? 0 : nil,
                            muted: o.muted, prepareScene: o.prepareScene)
        if o.hidePlayer { host.scene.editorSetPlayerVisible(false) }
        return host
    }

    static func editorStockOutfits(game: NovaGame, shipID: Int) -> [Int: Int] {
        guard let res = game.ship(shipID) else { return [:] }
        return PilotEconomy.hullFittings(res, game: game)
    }

    static func editorShip(game: NovaGame, galaxy: Galaxy, shipID: Int, outfits: [Int: Int]?) -> Ship? {
        let inventory = outfits ?? editorStockOutfits(game: game, shipID: shipID)
        // Include flags off: the inventory owns everything.
        guard let ship = galaxy.makeLoadedShip(shipID, extraOutfits: inventory,
                                               includeDefaultItems: false,
                                               includeHullWeapons: false) else { return nil }
        ship.armor = ship.maxArmor
        ship.shield = ship.maxShield
        ship.fuel = ship.maxFuel
        return ship
    }

    struct EditorShipArt {
        var textures: [SKTexture] = [], engine: [SKTexture] = [], shield: [SKTexture] = []
        var lights: [SKTexture] = [], weaponGlow: [SKTexture] = [], alt: [SKTexture] = []
        var hullAnim = HullAnim()
    }

    static func editorShipArt(game: NovaGame, shipID: Int) -> EditorShipArt {
        var a = EditorShipArt()
        if let s = game.shipSprite(shipID) { a.textures = SpriteTextures.allFrames(from: s) }
        if let g = game.engineGlowSprite(shipID) { a.engine = SpriteTextures.allFrames(from: g) }
        let prefs = GameSettings.load()
        if prefs.runningLights, let l = game.lightSprite(shipID) { a.lights = SpriteTextures.allFrames(from: l) }
        if prefs.weaponEffects, let w = game.weaponGlowSprite(shipID) { a.weaponGlow = SpriteTextures.allFrames(from: w) }
        if let alt = game.altSprite(shipID) { a.alt = SpriteTextures.allFrames(from: alt) }
        if let b = game.shieldSprite(shipID) { a.shield = SpriteTextures.rotationFrames(from: b) }
        a.hullAnim = game.shan(shipID).map(HullAnim.init) ?? HullAnim()
        return a
    }

    static func editorPlanets(game: NovaGame, systemID: Int) -> [PlanetVisual] {
        game.stellarObjects(in: systemID).compactMap { entry in
            let spob = entry.spob
            let tex = entry.sprite.flatMap { SpriteTextures.rotationFrames(from: $0, rotationCount: 1).first }
            let radius = CGFloat(entry.sprite?.frameWidth ?? 48) / 2
            var visual = PlanetVisual(id: spob.id, name: spob.name,
                                      position: CGPoint(x: spob.x, y: -spob.y),
                                      texture: tex, radius: radius,
                                      government: spob.government,
                                      isUninhabited: spob.isUninhabited,
                                      isHypergate: spob.isHypergate, isWormhole: spob.isWormhole)
            let anim = GameScene.stellarAnimation(spob: spob, sheet: entry.sprite,
                                                  destroyed: game.spobDestroyedSprite(spob.id))
            visual.frames = anim.frames
            visual.destroyedFrames = anim.destroyedFrames
            visual.animator = anim.animator
            visual.animatesOnlyWhenDestroyed = spob.animatesOnlyWhenDestroyed
            return visual
        }
    }
}
#endif
