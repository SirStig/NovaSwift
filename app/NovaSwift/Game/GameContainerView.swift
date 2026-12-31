import SwiftUI
import Combine
import SpriteKit
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory
import NovaSwiftNet

@MainActor
final class GameHost {
    let scene = GameScene(size: CGSize(width: 1024, height: 768))
    let input = InputController()
    let hud = GameHUDModel()
    let controller: GameControllerInput
    private(set) var hudStyle: AuthenticHUDStyle?
    let game: NovaGame?
    let galaxy: Galaxy?
    let graphics: SpaceportGraphics?

    private var targetSpriteCache: [Int: CGImage?] = [:]

    /// Uses the in-flight sprite: shipyard art has an opaque background that would tint solid red.
    func targetSilhouette(shipType id: Int) -> CGImage? {
        if HDGraphics.shared.isActive, let ship = game?.ship(id), let hd = graphics?.shipFallbackPicture(ship),
           hd.width > (game?.shipSprite(id)?.frameWidth ?? .max) {
            return hd   // the HD portrait (or HD frame), tinted red by the HUD like the original
        }
        if let cached = targetSpriteCache[id] { return cached }
        let img = game?.ship(id).flatMap { graphics?.shipFallbackPicture($0) }
        targetSpriteCache[id] = img
        return img
    }

    private var memoryPressureSource: DispatchSourceMemoryPressure?

    func evictSpriteCaches(reason: String) {
        let released = game?.flushSpriteSheets() ?? 0
        scene.evictTextureCaches()
        targetSpriteCache.removeAll()
        PerfMonitor.shared.noteEviction("memory pressure (\(reason)): \(released) sprite sheet(s)")
        Log.scene.notice("memory pressure (\(reason, privacy: .public)): flushed \(released, privacy: .public) sprite sheet(s) + scene texture caches")
    }

    private func startMemoryPressureMonitoring() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let critical = self.memoryPressureSource?.data.contains(.critical) ?? false
                self.evictSpriteCaches(reason: critical ? "critical" : "warning")
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    deinit { memoryPressureSource?.cancel() }

    init(model: AppModel, systemID: Int? = nil, arrivedViaJump: Bool = false) {
        controller = GameControllerInput(input: input)
        controller.bindings = model.padBindings
        controller.wheels = model.actionWheels
        hudStyle = GameHost.makeHUDStyle(model.data.game, shipType: model.pilot.state.shipType)
        hud.credits = model.pilot.state.credits
        scene.scaleMode = .resizeFill

        let pilot = model.pilot.state
        let ship: Ship
        var textures: [SKTexture] = []
        var engineTextures: [SKTexture] = []
        var shieldTextures: [SKTexture] = []
        var lightTextures: [SKTexture] = []
        var weaponGlowTextures: [SKTexture] = []
        var altTextures: [SKTexture] = []
        var hullAnim = HullAnim()
        var planets: [PlanetVisual] = []
        var systemName = ""
        var buoyMessage: String?
        var aiGame: NovaGame?
        var aiGalaxy: Galaxy?
        var aiSystemID = 0

        if let game = model.data.game {
            let galaxy = Galaxy(game: game, flightTuning: FlightTuning(enhancements: model.settings.enhancements))
            aiGame = game
            aiGalaxy = galaxy
            let target = systemID ?? pilot.currentSystem
            // Each jump builds a fresh Galaxy and Diplomacy, so seed per-system reputation (EC-02).
            let dip = galaxy.makeDiplomacy()
            WorldPilotLink.seedDiplomacy(dip, pilot: pilot, game: game, systemID: target)
            let session = GameHost.buildPlayerShip(model: model, galaxy: galaxy, game: game)
            ship = session.ship
            textures = session.textures
            engineTextures = session.engineTextures
            shieldTextures = session.shieldTextures
            lightTextures = session.lightTextures
            weaponGlowTextures = session.weaponGlowTextures
            altTextures = session.altTextures
            hullAnim = session.hullAnim
            hud.shipName = session.shipName
            // `target` may fall back to `startingSystem()`; correct `dip`'s origin to match.
            let targetSystem = game.system(target) ?? game.startingSystem()
            if let system = targetSystem {
                systemName = system.name
                aiSystemID = system.id
                dip.currentSystemID = system.id
                // `sÿst.Message` → STR# 1000, 1-based.
                if arrivedViaJump, let text = game.systemMessageText(system.message) {
                    buoyMessage = text
                }
                // Destroyed stellars show `DestroyedGraphic` and can't be landed on (no art: hidden).
                // Flags 0x0080 stellars appear only when destroyed.
                let destroyed = model.pilot.state.destroyedStellars ?? []
                planets = game.stellarObjects(in: system.id).compactMap { entry in
                    let spob = entry.spob
                    let isDestroyed = destroyed.contains(spob.id)
                    if spob.landableOnlyWhenDestroyed && !isDestroyed { return nil }   // hidden until revealed
                    var sprite = entry.sprite
                    var wreck = false
                    if isDestroyed && !spob.landableOnlyWhenDestroyed {
                        guard let ws = game.spobDestroyedSprite(spob.id) else { return nil } // no wreck art → vanish
                        sprite = ws
                        wreck = true
                    }
                    let tex = sprite.flatMap { SpriteTextures.rotationFrames(from: $0, rotationCount: 1).first }
                    let radius = CGFloat(sprite?.frameWidth ?? 48) / 2
                    // `spöb.X/Y` is +y down; flip.
                    var visual = PlanetVisual(id: spob.id, name: spob.name,
                                              position: CGPoint(x: spob.x, y: -spob.y),
                                              texture: tex, radius: radius,
                                              government: spob.government,
                                              isUninhabited: spob.isUninhabited || wreck,
                                              isHypergate: spob.isHypergate, isWormhole: spob.isWormhole)
                    let anim = GameScene.stellarAnimation(spob: spob, sheet: entry.sprite,
                                                          destroyed: game.spobDestroyedSprite(spob.id))
                    visual.frames = anim.frames
                    visual.destroyedFrames = anim.destroyedFrames
                    visual.animator = anim.animator
                    visual.animatesOnlyWhenDestroyed = spob.animatesOnlyWhenDestroyed
                    return visual
                }
                // Saved while docked: lift off from that pad. Else use the saved position; legacy saves start south of centre.
                let sysCtx = galaxy.systemContext(for: system.id)
                if let sid = pilot.landedSpob,
                   let body = sysCtx.bodies.first(where: { $0.id == sid }) {
                    // FL-20: at the stellar's centre, at rest, random whole-degree heading.
                    ship.position = body.position
                    ship.angle = Double(Int.random(in: 0..<360)) * .pi / 180
                    ship.velocity = Vec2()
                } else if let x = pilot.shipPositionX, let y = pilot.shipPositionY {
                    ship.position = Vec2(x, y)
                    ship.angle = pilot.shipHeading ?? 0
                    ship.velocity = Vec2()
                } else {
                    ship.position = sysCtx.center + Vec2(0, -700)
                }
            }
        } else {
            ship = Ship(name: "Test Craft",
                        stats: ShipStats(speed: 300, acceleration: 500, turnRate: 40))
            hud.shipName = "Test Craft"
        }
        self.game = aiGame
        self.galaxy = aiGalaxy
        self.graphics = aiGame.map { SpaceportGraphics(game: $0) }
        hud.systemName = systemName
        // Seed by game day so re-entry differs. Set before configure.
        let seedPilot = model.pilot
        scene.worldSeedDayProvider = { [weak seedPilot] in seedPilot?.state.date.julianDay ?? 0 }
        scene.strictPlay = model.pilot.state.isStrictPlay
        scene.playerCombatRatingProvider = { [weak seedPilot] in seedPilot?.state.combatRating ?? 0 }
        // AI-13 / AI-15: reinforcement days and garrisons persist in the save.
        scene.escortOrdersProvider = { [weak seedPilot] in seedPilot?.state.escortCategoryOrders }
        scene.onEscortOrdersChanged = { [weak seedPilot] in seedPilot?.state.escortCategoryOrders = $0 }
        scene.defenseStateProvider = { [weak seedPilot] in
            (seedPilot?.state.reinforcementRetriggerDays ?? [:], seedPilot?.state.stellarGarrisons ?? [:])
        }
        scene.broadcastContextProvider = { [weak seedPilot] in
            guard let state = seedPilot?.state, let game = aiGame else { return ("", "", 0) }
            var mask: UInt16 = 0
            for am in state.activeMissions where am.isCarryingCargo {
                mask |= UInt16(truncatingIfNeeded: game.mission(am.missionID)?.scanMask ?? 0)
            }
            return (state.pilotName, state.shipAddressName(game: game), mask)
        }
        scene.onReinforcementsCalled = { [weak seedPilot] systemID, days in
            guard let seedPilot else { return }
            var delays = seedPilot.state.reinforcementRetriggerDays ?? [:]
            delays[systemID] = max(delays[systemID] ?? 0, days)
            seedPilot.state.reinforcementRetriggerDays = delays
        }
        scene.onGarrisonSnapshot = { [weak seedPilot] changes in
            guard let seedPilot else { return }
            var garrisons = seedPilot.state.stellarGarrisons ?? [:]
            for (spobID, count) in changes { garrisons[spobID] = count }
            seedPilot.state.stellarGarrisons = garrisons.isEmpty ? nil : garrisons
        }
        // Spawn gates must be installed before configure populates the first world.
        scene.persGrudges = model.pilot.state.persGrudges ?? []
        if let scanGame = aiGame {
            let pilotStore = model.pilot
            // OS-13.
            scene.stellarStrengthLeft = { [weak pilotStore] in pilotStore?.state.stellarStrengthLeft ?? [:] }
            scene.persSpawnEligible = { [weak pilotStore] id in
                guard let store = pilotStore else { return true }
                return WorldPilotLink.persSpawnEligible(id, pilot: store.state, game: scanGame)
            }
            scene.shipSpawnEligible = { [weak pilotStore] id in
                guard let store = pilotStore else { return true }
                return WorldPilotLink.shipSpawnEligible(id, pilot: store.state, game: scanGame)
            }
            scene.missionBoardStandsDown = { scanGame.mission($0)?.boardingStandsDown ?? false }
            scene.missionBoardTransfersFuel = { scanGame.mission($0)?.costsJumpOfFuel ?? false }
            scene.missionBoarding = { [weak pilotStore] id in
                guard let store = pilotStore else { return .plunder }
                return WorldPilotLink.missionBoarding(id, pilot: store.state, game: scanGame)
            }
            scene.persBoardingOffer = { [weak pilotStore] id in
                guard let store = pilotStore else { return nil }
                return WorldPilotLink.persBoardingOffer(id, pilot: store.state, game: scanGame)
            }
            if let holdGalaxy = aiGalaxy {
                scene.playerHoldHasRoom = { [weak pilotStore] in
                    guard let store = pilotStore else { return false }
                    return PilotEconomy.cargoFree(store.state, galaxy: holdGalaxy) > 0
                }
            }
        }
        scene.configure(player: ship, textures: textures, engineTextures: engineTextures,
                        shieldTextures: shieldTextures,
                        lightTextures: lightTextures, weaponGlowTextures: weaponGlowTextures,
                        altTextures: altTextures,
                        hullAnim: hullAnim,
                        settings: model.settings,
                        input: input, controller: controller, hud: hud, audio: model.audio,
                        planets: planets, systemName: systemName,
                        game: aiGame, systemID: aiSystemID, galaxy: aiGalaxy,
                        arrivedViaJump: arrivedViaJump)

        if let buoyMessage { hud.post(buoyMessage) }

        // `ScanMask`, `ScanFine`, `SmugPenalty`; needs live pilot state, so wired here.
        if let scanGame = aiGame {
            let pilotStore = model.pilot
            scene.onPlayerScanned = { [weak pilotStore, weak hud, weak scene] scannerGovt, scannerLabel in
                guard let pilotStore else { return }
                // mïsn Flags 0x0020 fails on a scan, independent of the contraband fine.
                let scanFailIDs = pilotStore.state.activeMissions.map(\.missionID).filter { id in
                    guard let m = scanGame.mission(id), m.failIfScanned else { return false }
                    let cargoType = pilotStore.state.activeMission(id)?.resolvedCargoType ?? m.cargoType
                    let carrying = (pilotStore.state.cargo[cargoType] ?? 0) > 0
                    return carrying && scanGame.isMissionCargoContraband(id, to: scannerGovt)
                }
                // Mission Flags 0x0400 suppresses the failure line and beep.
                let failShown = scanFailIDs.first.flatMap { scanGame.mission($0)?.invisible == false } ?? false
                if !scanFailIDs.isEmpty {
                    let engine = StoryEngine(game: scanGame, player: pilotStore.state)
                    for id in scanFailIDs { engine.failMission(id) }
                    pilotStore.state = engine.player
                    if failShown { model.audio.play(.beep2) }   // Ship_ScanPlayerForContraband 0x00401800, snd 151
                    pilotStore.save()
                }
                let result = ContrabandScan.enforce(on: &pilotStore.state, game: scanGame,
                                                    govtID: scannerGovt, recordCrime: false)
                if let result, result.foundContraband {
                    // snd 154 (0x00401800).
                    if result.smugglingPenalty > 0 { scene?.recordSmuggling(against: scannerGovt) }
                    model.audio.play(.beep5)   // the scan result line sounds snd 154 (0x00401800)
                }
                // STR# 2002 #286, #375-#380.
                for line in ContrabandScan.scanLines(failed: failShown, result: result, state: pilotStore.state,
                                                     game: scanGame, scanner: scannerLabel) {
                    hud?.post(line, rawCalls: 400)   // 0x190 raw calls
                }
                pilotStore.save()
            }

            // STR# 2002 #22-31 (UI-11).
            scene.onTravelHintTick = { [weak scene, weak hud] elapsed in
                guard let scene, let game = model.data.game else { return }
                let tracker = model.travelHints
                if scene.isJumping { tracker.latch(); return }   // the spin-up latches it (0x0044c561)
                guard let inputs = scene.travelHintInputs() else { return }
                let nearest = inputs.nearestSpobID.flatMap { game.spob($0) }
                    .map { TravelHintTracker.Stellar(name: $0.displayName, isStation: $0.isStation) }
                let bindings = model.bindings
                func key(_ action: GameAction) -> String {
                    let token = bindings.token(for: action)
                    return token.isEmpty ? "" : KeyToken.label(token)
                }
                let keys = TravelHintTracker.Keys(land: key(.land), map: key(.galaxyMap), jump: key(.hyperjump))
                if let hint = tracker.tick(rawCalls: elapsed / OriginalClock.rawCallSeconds,
                                           distanceSquared: inputs.distanceSquared, disabled: inputs.disabled,
                                           nearest: nearest, keys: keys, text: OriginalText(game: game)) {
                    hud?.post(hint.text, rawCalls: hint.rawCalls)
                    model.audio.play(.beep5)   // DAT_00591570, snd 154, priority 1
                }
            }

            scene.playerHasIFF = aiGalaxy
                .flatMap { PilotEconomy.loadout(model.pilot.state, galaxy: $0) }?
                .outfits.keys.contains { scanGame.outfit($0)?.has(.iff) == true } ?? false

            scene.destroyedStellarIDs = model.pilot.state.destroyedStellars ?? []
            // 0x004612c0.
            scene.cargoPanelProvider = { [weak pilotStore] in
                guard let state = pilotStore?.state else { return ([], "", 0) }
                return GameContainerView.cargoPanel(state, game: scanGame)
            }
            scene.onAsteroidMined = { [weak pilotStore] cargoType, quantity in
                guard let store = pilotStore,
                      let mined = WorldPilotLink.collectMined(cargoType: cargoType, quantity: quantity,
                                                              pilot: &store.state, galaxy: Galaxy(game: scanGame))
                else { return nil }
                store.save()
                return mined
            }
            // EC-24.
            scene.onJunkCargoEvent = { [weak pilotStore] in
                _ = pilotStore?.runJunkCargoEvent(galaxy: Galaxy(game: scanGame))
            }
            scene.onPersGrudge = { [weak pilotStore] pid in
                pilotStore?.state.recordPersGrudge(pid); pilotStore?.save()
            }
            scene.onPersDefeated = { [weak pilotStore] pid in
                pilotStore?.state.recordPersDefeated(pid); pilotStore?.save()
            }
            // OS-02: eject is handled by the container. Nothing saved, so resume from last launch; Strict Play deletes the pilot (FL-03).
            scene.onPlayerDestroyed = { [weak pilotStore] in
                guard let pilotStore else { return }
                if pilotStore.state.strictPlayDeathDeletesPilot { model.deleteStrictPlayPilot() }
                else { model.killedPilotID = pilotStore.rosterID }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    model.returnToMainMenu()
                }
            }
            scene.syncPreStep = { world in model.session.syncPreStep(world: world) }
            scene.syncPostStep = { world in model.session.syncPostStep(world: world) }
            scene.gameSpeedMultiplierOverride = {
                model.session.isActive ? model.session.rules.gameSpeedMultiplier : nil
            }
        }
        startMemoryPressureMonitoring()
    }


    /// Tutorial sandbox: no pilot-save callbacks; never reads or writes the live pilot.
    static func makeTrainingHost(model: AppModel) -> GameHost? {
        guard let game = model.data.game else { return nil }
        let galaxy = Galaxy(game: game, flightTuning: FlightTuning(enhancements: model.settings.enhancements))

        let scenario = game.startingChar()
        let shipID = scenario.flatMap { $0.shipID >= 128 ? $0.shipID : nil }
            ?? game.ships().first?.id ?? 128
        guard let ship = galaxy.makeLoadedShip(shipID) else { return nil }
        ship.armor = ship.maxArmor
        ship.shield = ship.maxShield

        var textures: [SKTexture] = []
        var engineTextures: [SKTexture] = []
        if let sheet = game.shipSprite(shipID) { textures = SpriteTextures.rotationFrames(from: sheet) }
        if let glow = game.engineGlowSprite(shipID) { engineTextures = SpriteTextures.rotationFrames(from: glow) }
        let shipName = game.ship(shipID)?.displayName ?? "Trainer"

        var planets: [PlanetVisual] = []
        var systemName = ""
        var systemID = 0
        if let system = game.startingSystem() {
            systemName = system.name
            systemID = system.id
            planets = game.stellarObjects(in: system.id).compactMap { entry in
                let spob = entry.spob
                let tex = entry.sprite.flatMap { SpriteTextures.rotationFrames(from: $0, rotationCount: 1).first }
                let radius = CGFloat(entry.sprite?.frameWidth ?? 48) / 2
                return PlanetVisual(id: spob.id, name: spob.name,
                                    position: CGPoint(x: spob.x, y: -spob.y),
                                    texture: tex, radius: radius,
                                    government: spob.government,
                                    isUninhabited: spob.isUninhabited)
            }
            let sysCenter = galaxy.systemContext(for: system.id).center
            ship.position = sysCenter + Vec2(0, -700)
        }

        return GameHost(training: model, ship: ship, textures: textures,
                        engineTextures: engineTextures, shipName: shipName,
                        systemID: systemID, planets: planets, systemName: systemName,
                        game: game, galaxy: galaxy)
    }

    /// Defaults must keep tutorial behaviour; extra parameters serve the Plugin Editor.
    init(training model: AppModel, ship: Ship, textures: [SKTexture],
         engineTextures: [SKTexture], shipName: String, systemID: Int,
         planets: [PlanetVisual], systemName: String, game: NovaGame?, galaxy: Galaxy?,
         shieldTextures: [SKTexture] = [], lightTextures: [SKTexture] = [],
         weaponGlowTextures: [SKTexture] = [], altTextures: [SKTexture] = [],
         hullAnim: HullAnim = HullAnim(),
         playerDamageScale: Double? = 0, muted: Bool = false,
         prepareScene: ((GameScene) -> Void)? = nil) {
        controller = GameControllerInput(input: input)
        controller.bindings = model.padBindings
        controller.wheels = model.actionWheels
        self.game = game
        self.galaxy = galaxy
        self.graphics = game.map { SpaceportGraphics(game: $0) }
        hudStyle = GameHost.makeHUDStyle(game, shipType: ship.shipTypeID)
        hud.credits = 0
        hud.shipName = shipName
        hud.systemName = systemName
        scene.scaleMode = .resizeFill
        prepareScene?(scene)   // spawn gates must exist before the first world is populated
        scene.configure(player: ship, textures: textures, engineTextures: engineTextures,
                        shieldTextures: shieldTextures,
                        lightTextures: lightTextures, weaponGlowTextures: weaponGlowTextures,
                        altTextures: altTextures, hullAnim: hullAnim,
                        settings: model.settings,
                        input: input, controller: controller, hud: hud,
                        audio: muted ? nil : model.audio,
                        planets: planets, systemName: systemName,
                        game: game, systemID: systemID, galaxy: galaxy,
                        arrivedViaJump: false, playerDamageScaleOverride: playerDamageScale)
        startMemoryPressureMonitoring()
    }

    /// Shared by the initial build and takeoff reload. nil saved fuel/armor/shield = full.
    struct PlayerSession {
        let ship: Ship
        let textures: [SKTexture]
        let engineTextures: [SKTexture]
        let shieldTextures: [SKTexture]
        let lightTextures: [SKTexture]
        let weaponGlowTextures: [SKTexture]
        let altTextures: [SKTexture]
        let hullAnim: HullAnim
        let shipName: String
    }
    static func buildPlayerShip(model: AppModel, galaxy: Galaxy, game: NovaGame) -> PlayerSession {
        let pilot = model.pilot.state
        let shipID = pilot.shipType
        let res = game.ship(shipID)
        // Both flags off: `pilot.outfits` already holds hull defaults and stock weapons, else they'd double (`PilotEconomy.loadout`).
        let ship = galaxy.makeLoadedShip(shipID, extraOutfits: pilot.outfits,
                                         includeDefaultItems: false,
                                         includeHullWeapons: false)
            ?? Ship(name: res?.displayName ?? "Ship",
                    stats: ShipStats(speed: res?.speed ?? 300, acceleration: res?.acceleration ?? 400,
                                     turnRate: res?.turnRate ?? 30, rotationFrames: 36))
        ship.cargo = pilot.cargo
        if let lo = PilotEconomy.loadout(pilot, galaxy: galaxy) {
            ship.fuel = pilot.fuel.map { min($0, lo.maxFuel) } ?? lo.maxFuel
            // Player fuel regen needs shïp Flags 0x0008 (FL-07).
            ship.fuelRegenPerSec = lo.playerFuelRegenPerSec
        }
        ship.armor = pilot.armor.map { min($0, ship.maxArmor) } ?? ship.maxArmor
        ship.shield = pilot.shield.map { min($0, ship.maxShield) } ?? ship.maxShield
        // Only owned fighters are loaded (UI-02).
        Munitions.loadCarriedFighters(into: ship, state: pilot, game: game)
        var textures: [SKTexture] = []
        var engineTextures: [SKTexture] = []
        var shieldTextures: [SKTexture] = []
        var lightTextures: [SKTexture] = []
        var weaponGlowTextures: [SKTexture] = []
        var altTextures: [SKTexture] = []
        if let sheet = game.shipSprite(shipID) { textures = SpriteTextures.allFrames(from: sheet) }
        if let glow = game.engineGlowSprite(shipID) { engineTextures = SpriteTextures.allFrames(from: glow) }
        let prefs = GameSettings.load()
        if prefs.runningLights, let lights = game.lightSprite(shipID) { lightTextures = SpriteTextures.allFrames(from: lights) }
        if prefs.weaponEffects, let wg = game.weaponGlowSprite(shipID) { weaponGlowTextures = SpriteTextures.allFrames(from: wg) }
        if let alt = game.altSprite(shipID) { altTextures = SpriteTextures.allFrames(from: alt) }
        if let bubble = game.shieldSprite(shipID) { shieldTextures = SpriteTextures.rotationFrames(from: bubble) }
        let hullAnim = game.shan(shipID).map(HullAnim.init) ?? HullAnim()
        let name = pilot.shipName.isEmpty ? (res?.displayName ?? "") : pilot.shipName
        return PlayerSession(ship: ship, textures: textures, engineTextures: engineTextures,
                             shieldTextures: shieldTextures, lightTextures: lightTextures,
                             weaponGlowTextures: weaponGlowTextures, altTextures: altTextures,
                             hullAnim: hullAnim, shipName: name)
    }

    func refreshHUDStyle(model: AppModel) {
        hudStyle = GameHost.makeHUDStyle(model.data.game, shipType: model.pilot.state.shipType)
        hud.credits = model.pilot.state.credits
    }

    #if os(macOS)
    func editorRefreshHUD(shipType: Int, credits: Int) {
        hudStyle = GameHost.makeHUDStyle(game, shipType: shipType)
        hud.credits = credits
    }
    #endif

    /// The hull's inherent government picks the interface (`gövt.Interface`); under 128 falls back to 128.
    static func makeHUDStyle(_ game: NovaGame?, shipType: Int? = nil) -> AuthenticHUDStyle? {
        guard let game else {
            Log.hud.debug("makeHUDStyle: no game loaded — falling back to GameHUDView")
            return nil
        }
        let intfID: Int = {
            guard let shipType, let ship = game.ship(shipType) else { return 128 }
            // `InherentGovt` is encoded (1130 = attributes govt 130), so decode it.
            let govtID = ship.inherentAttributesGovt >= 128 ? ship.inherentAttributesGovt
                                                            : ship.inherentCombatGovt
            guard govtID >= 128, let iid = game.govt(govtID)?.interface, iid >= 128 else { return 128 }
            return iid
        }()
        guard let intf = game.interface(intfID) ?? game.interface() else {
            Log.hud.error("makeHUDStyle: no ïntf(\(intfID)) or ïntf(128) resource — falling back to GameHUDView")
            return nil
        }
        // 0x004cda50: clamp StatusBkgnd >= 128; missing backdrop draws PICT 128.
        let backdropID = max(128, intf.backgroundPictID)
        guard let pictData = (game.resources.resource(NovaType.pict, backdropID)
                              ?? game.resources.resource(NovaType.pict, 128))?.data else {
            Log.hud.error("makeHUDStyle: backdrop PICT #\(backdropID) and PICT #128 missing — falling back to GameHUDView")
            return nil
        }
        guard let sheet = PICT.decodeLogged(pictData, id: backdropID) else {
            Log.hud.error("makeHUDStyle: PICT #\(backdropID) failed to decode — falling back to GameHUDView")
            return nil
        }
        guard let cg = sheet.makeCGImage() else {
            Log.hud.error("makeHUDStyle: PICT #\(backdropID) decoded but makeCGImage() failed — falling back to GameHUDView")
            return nil
        }
        // Log every rect: a bad ïntf decode gives zero-size, invisible elements.
        let rects: [(String, NovaRect)] = [
            ("radarArea", intf.radarArea), ("shieldArea", intf.shieldArea),
            ("armorArea", intf.armorArea), ("fuelArea", intf.fuelArea),
            ("navArea", intf.navArea), ("weaponArea", intf.weaponArea),
            ("targetArea", intf.targetArea), ("cargoArea", intf.cargoArea),
        ]
        for (name, r) in rects {
            if r.width <= 0 || r.height <= 0 {
                Log.hud.error("makeHUDStyle: ïntf.\(name, privacy: .public) decoded to a degenerate rect \(String(describing: r), privacy: .public) (width=\(r.width, privacy: .public) height=\(r.height, privacy: .public)) — it will render invisibly")
            } else {
                Log.hud.debug("makeHUDStyle: ïntf.\(name, privacy: .public) = \(String(describing: r), privacy: .public)")
            }
        }
        return AuthenticHUDStyle(image: cg, intf: intf)
    }
}

struct GameContainerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var host: GameHost?
    @StateObject private var nav = NavigationModel(game: nil, startSystemID: 128)
    @State private var navReady = false
    /// `.onChange(of: nav.currentSystemID)` fires after `navReady`, so compare against the host's system to avoid a second `GameHost` (duplicate `InputController`, ship won't move).
    @State private var hostSystemID: Int?
    @State private var showMenu = false
    /// 0x004a9b30.
    @State private var routeMapShownAt: Date?
    @State private var routeMapUnitsPerPixel = 0.5625

    private var sidebarEnabled: Bool {
        #if os(iOS)
        return true
        #else
        return model.settings.sidebarPauseMenu
        #endif
    }

    @StateObject private var debug = DebugController()
    @ObservedObject private var actionWheel = ActionWheelState.shared
    @StateObject private var console = ConsoleController()
    @State private var landedSpobID: Int?
    @State private var landConfirmID: Int?
    @State private var gateMapOrigin: Int?
    @StateObject private var gateMovie = DescMoviePlayback()
    @State private var showFlightHints = false
    private static let seenHintsKey = "novaswift.seenFlightHints"
    /// `.focusable()` alone never grabs focus; without setting this, `.onKeyPress` never fires. Re-assert after overlays close.
    @FocusState private var isSceneFocused: Bool
    /// True while reclaiming focus; `ArrowKeyFocusFallback` steps in only then, to stop AppKit's unhandled-key beep.
    @State private var reclaimingSceneFocus = false
    @State private var hailDialogState: HailDialogState?
    @State private var showStoryGuide = false
    @State private var storyGuideFocusKey: String?
    @StateObject private var flightMissionServices = AppGameServices()
    @State private var flightMissionEngine: StoryEngine?
    /// Needed on accept for its deactivate/leave flags.
    @State private var flightMissionPersonID: Int?
    @State private var showMissionsPanel = false
    @State private var showPilotInfoPanel = false
    /// Shown for 0x1f4 raw calls in place of the launch line (UI-11, MS-18).
    @State private var stagedLaunchQuote: String?
    @State private var showEscortsPanel = false
    @State private var showShipInfoPanel = false
    @State private var escortRefresh = 0
    /// Story `M` (false) / `N` (true) fired while docked, applied at launch (MS-18).
    @State private var dockedStoryMove: Bool?
    @State private var boardManifest: World.BoardingManifest?
    /// EC-18.
    @State private var plunderPanic: World.PlunderPanic?
    @State private var boardRefresh = 0
    /// STR# 2002 #119.
    @State private var captureNamePrompt: (cap: (entityID: Int, shipType: Int, name: String), text: String)?
    /// Separate from `captureNamePrompt` so dismissing it can't drop the Take Command commit.
    @State private var captureNameCap: (entityID: Int, shipType: Int, name: String)?
    @State private var pendingCaptureChoice: (entityID: Int, shipType: Int, name: String)?
    private let assistanceCostNeutral = 300
    private let assistanceCostWary = 900
    private let backupHeartbeat = Timer.publish(every: 180, on: .main, in: .common).autoconnect()
    private let missionSightingHeartbeat = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    /// 30 Hz ticks (OS-08).
    @State private var bombFuse: Int?
    /// EC-25: approach timer 0x2ef. The next Land press waives `MinStatus` and consumes it; nearing within 250 px can end it (0x00459950).
    private var bribeWaiverStellar: Int? {
        get { host?.scene.bribeWaiverStellar }
        nonmutating set { host?.scene.bribeWaiverStellar = newValue }
    }
    /// Keeps the ladder from running twice (0x00457580 runs it once).
    private var ladderPassedStellar: Int? {
        get { host?.scene.ladderPassedStellar }
        nonmutating set { host?.scene.ladderPassedStellar = newValue }
    }
    /// `Rand(100)` at the first stellar hail after a jump; −1 until then (EC-25).
    @State private var bribeLatch = -1
    @State private var planetPayment: PaymentWindow?
    /// AI-42; payment window is DLOG 1008.
    @State private var shipComm: OriginalComms.Session?
    @State private var shipPayment: ShipPayment?
    /// STR# 3001: leaves when the window closes.
    @State private var pendingEscortRelease: Int?
    private let assistanceWaryAcceptChance = 0.5

    private var galaxyPlayerMarkers: [Int: [GalaxyMapView.PlayerMapMarker]] {
        guard model.session.isActive else { return [:] }
        var result: [Int: [GalaxyMapView.PlayerMapMarker]] = [:]
        for presence in model.session.presence.values
        where presence.playerID != model.session.localPlayerID {
            result[presence.currentSystemID, default: []]
                .append(.init(id: presence.playerID, name: presence.name))
        }
        return result
    }

    /// Split from `body` to avoid SwiftUI type-checker timeouts.
    @ViewBuilder private var gameStack: some View {
        ZStack {
            if let host {
                sceneLayer(host)
                    .focused($isSceneFocused)
                if let style = activeHUDStyle(host) {
                    // Same capped width as `sceneLayer` reserves, clipped, or the HUD overflows on extreme portrait.
                    GeometryReader { geo in
                        AuthenticHUDView(model: host.hud, style: style, showRadar: model.settings.showRadar,
                                         targetSprite: { host.targetSilhouette(shipType: $0) })
                            .frame(width: Self.sidebarWidth(in: geo.size, style: style), height: geo.size.height,
                                   alignment: .trailing)
                            .clipped()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    }
                    .opacity(model.settings.hudOpacity)
                } else {
                    GameHUDView(model: host.hud, showRadar: model.settings.showRadar,       // modern HUD (Nova Swift, or no ïntf in data)
                                largerHUD: model.settings.largerHUD,
                                highContrast: model.settings.highContrastHUD)
                        .opacity(model.settings.hudOpacity)
                }

                if sidebarEnabled {
                    topLeftMenuButton
                }

                if nav.showingMap && gateMapOrigin == nil {
                    GalaxyMapView(nav: nav, pilot: model.pilot, onJump: { _ = attemptJump() },
                                  onClose: { nav.showingMap = false },
                                  fullscreen: model.settings.fullscreenGalaxyMap,
                                  playerMarkers: galaxyPlayerMarkers)
                        .transition(.opacity)
                        .cursorModal()
                }

                if let gateID = gateMapOrigin, let game = host.game, let gate = game.spob(gateID) {
                    GalaxyMapView(nav: nav, pilot: model.pilot, onJump: {},
                                  onClose: { gateMapOrigin = nil },
                                  fullscreen: model.settings.fullscreenGalaxyMap,
                                  gateSelection: .init(
                                    originSystem: nav.currentSystemID,
                                    destinations: game.gateDestinations(from: gate, hidden: game.hiddenSystemIDs(for: model.pilot.state)),
                                    onSelect: { destGate, destSystem in
                                        performGateJump(toSystem: destSystem, arriveAtGate: destGate,
                                                        movieSelection: destSystem)
                                    }))
                        .transition(.opacity)
                        .cursorModal()
                }

                // `Stellar_EnterHypergate` / `Stellar_EnterWormhole` movie.
                DescMovieOverlay(playback: gateMovie)

                if let shown = routeMapShownAt, !nav.showingMap {
                    // 0x00439bb0: full 118 ticks, fades over 32 (60 Hz), gone at 150. Square of a quarter view width, min 200, top-left (0x004ab9d4).
                    GeometryReader { geo in
                        let side = max(200, (geo.size.width * 0.25).rounded())
                        TimelineView(.animation) { tl in
                            let ticks = tl.date.timeIntervalSince(shown) * 60
                            let alpha = ticks < 118 ? 1.0 : max(0, 1 - (ticks - 118) / 32)
                            GalaxyMapView(nav: nav, pilot: model.pilot, onJump: {}, onClose: {},
                                          fullscreen: false, miniMap: true,
                                          miniMapUnitsPerPixel: routeMapUnitsPerPixel)
                                .frame(width: side, height: side)
                                .opacity(alpha)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .task(id: shown) {
                        try? await Task.sleep(nanoseconds: 8_400_000_000)   // the flag lasts 500 ticks
                        if routeMapShownAt == shown { routeMapShownAt = nil }
                    }
                }

                GeometryReader { geo in
                    MessageLogView(hud: host.hud, rightInset: touchRightInset(host, in: geo.size),
                                   classicRect: activeHUDStyle(host) != nil,
                                   clusterInsets: touchClusterInsets(
                                       host, in: geo.size,
                                       band: MessageLogView.mobileBand - geo.safeAreaInsets.bottom))
                }

                EscortCommandPanelView(hud: host.hud,
                                       onGroup: touchEscortPanel ? { _ = host.scene.escortGroupKey($0) } : nil,
                                       onOrder: touchEscortPanel ? { host.scene.escortOrder($0) } : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 60).padding(.leading, 12)

                ActionWheelOverlay(isFlying: flightControlsVisible)

                if !nav.showingMap && gateMapOrigin == nil {
                    #if os(iOS)
                    MultiplayerChatCluster(session: model.session,
                                           touchControlsVisible: flightControlsVisible)
                    #else
                    MultiplayerChatCluster(session: model.session)
                    #endif
                }

                MultiplayerConnectionBanner(session: model.session)

                if model.session.trade != nil {
                    TradeView().transition(.opacity).cursorModal()
                } else if let invite = model.session.incomingTradeInvite {
                    ZStack {
                        Color.black.opacity(0.55).ignoresSafeArea()
                        TradeInvitePromptView(invite: invite)
                    }
                    .transition(.opacity)
                    .cursorModal()
                }

                if showFlightHints && landedSpobID == nil && !showMenu && !nav.showingMap {
                    flightHintsOverlay
                }

                #if os(iOS)
                if flightControlsVisible {
                    GeometryReader { geo in
                        TouchControlsOverlay(
                            input: host.input, hud: host.hud,
                            viewportSize: geo.size,
                            tapToFly: model.settings.controlScheme == .tapToTurn,
                            rightInset: touchRightInset(host, in: geo.size),
                            onDiscrete: handleDiscrete,
                            onOpenPanel: openMobilePanel)
                    }
                }
                #endif

                if flightControlsVisible && gateMapOrigin == nil {
                    GeometryReader { geo in
                        let pillBand = max(6, MessageLogView.mobileBand + 4 - geo.safeAreaInsets.bottom) + 44
                        ContextualActionsView(hud: host.hud, onAction: handleDiscrete,
                                              rightInset: touchRightInset(host, in: geo.size),
                                              clusterInsets: touchClusterInsets(host, in: geo.size, band: pillBand),
                                              bottomSafeInset: geo.safeAreaInsets.bottom)
                    }
                }

                if let state = hailDialogState {
                    HailDialogView(
                        state: state, portrait: hailPortrait(state), graphics: host.graphics,
                        showAssistButton: hailShowsAssistButton(state),
                        assistEnabled: hailAssistEnabled(state),
                        onGreetings: {
                            if case .planet = state.kind {
                                planetGreetings()
                            } else if let session = shipComm,
                                      case let .ship(entityID, _) = state.kind, session.entityID == entityID {
                                originalCommGreetings(session)
                            } else {
                                hailDialogState?.responseText = state.hostile
                                    ? "They don't seem interested in talking."
                                    : "Just a routine hail, nothing more."
                            }
                        },
                        onRequestAssistance: {
                            if case let .ship(entityID, _) = state.kind { requestAssistance(entityID: entityID) }
                        },
                        onRequestLanding: { requestPlanetLanding() },
                        onDemandTribute: { demandPlanetTribute() },
                        onClose: {
                            if let id = pendingEscortRelease { host.scene.originalReleaseEscort(entityID: id) }
                            pendingEscortRelease = nil
                            hailDialogState = nil
                        })
                }

                if let payment = planetPayment, let game = host.game {
                    NegotiationView(graphics: host.graphics,
                                    message: PaymentWindow.prompt(price: payment.price, game: game),
                                    primaryLabel: host.graphics?.buttonLabel(SpaceportLabel.acceptPrice, fallback: "Accept Price") ?? "Accept Price",
                                    secondaryLabel: host.graphics?.buttonLabel(SpaceportLabel.lowerPrice, fallback: "Lower Price") ?? "Lower Price",
                                    onPrimary: { pressPlanetPayment(.pay) },
                                    onSecondary: { pressPlanetPayment(.haggle) },
                                    onDismiss: {})
                }

                // DLOG 1008, AI-42.
                if let payment = shipPayment, let game = host.game {
                    NegotiationView(graphics: host.graphics,
                                    message: PaymentWindow.prompt(price: payment.window.price, game: game, hasShipTarget: true),
                                    primaryLabel: host.graphics?.buttonLabel(SpaceportLabel.acceptPrice, fallback: "Accept Price") ?? "Accept Price",
                                    secondaryLabel: host.graphics?.buttonLabel(SpaceportLabel.lowerPrice, fallback: "Lower Price") ?? "Lower Price",
                                    onPrimary: { pressShipPayment(.pay) },
                                    onSecondary: { pressShipPayment(.haggle) },
                                    onDismiss: {})
                }

                if let offer = flightMissionServices.pendingOffer, let graphics = host.graphics {
                    ZStack {
                        Color.black.opacity(0.5).ignoresSafeArea().transition(.opacity)
                        MissionSingleDialog(graphics: graphics, offer: offer, offered: [offer.mission],
                                            onPage: { _ in },
                                            onAccept: { acceptFlightMissionOffer(offer) },
                                            onDecline: { declineFlightMissionOffer(offer) },
                                            storylineTag: storylineTag(for: offer.mission.id, game: host.game),
                                            onOpenStoryline: storylineTag(for: offer.mission.id, game: host.game).map { t in { openStoryline(t.key) } })
                            .transition(.opacity)
                    }
                    .cursorCancel { declineFlightMissionOffer(offer) }
                    .cursorModal()
                    .environment(\.flightNav, nav)
                }

                if let game = host.game {
                    Color.clear
                        .storylineGuideSheet(isPresented: $showStoryGuide, game: game,
                                             player: { model.pilot.state }, storylineKey: storyGuideFocusKey)
                }

                mobilePanels
                    .environment(\.flightNav, nav)

                if showMenu {
                    GameMenuView(hud: host.hud,
                                 onResume: { showMenu = false },
                                 onOpenMap: { nav.showingMap = true },
                                 onSave: { saveGame(reason: $0) },
                                 showDebug: model.settings.debugModeEnabled,
                                 onOpenDebug: {
                                     showMenu = false
                                     console.tab = .tools
                                     console.isPresented = true
                                 })
                    .environment(\.flightNav, nav)
                }

                if model.settings.debugModeEnabled {
                    debugControls
                    if console.isPresented {
                        DevConsoleView(console: console, debug: debug, onClose: {
                            // Reached from inside a view update; see `setPresented`.
                            console.setPresented(false)
                        }, onSelectEntity: { ref in
                            switch ref {
                            case let .ship(id, _): console.submit("select ship \(id)")
                            case let .spob(id, _): console.submit("select spob \(id)")
                            }
                        })
                        .cursorCancel { console.setPresented(false) }
                        .cursorModal()
                        .zIndex(35)
                    }
                    if let request = debug.contextMenuRequest {
                        Color.black.opacity(0.001)
                            .ignoresSafeArea()
                            .onTapGesture { debug.contextMenuRequest = nil }
                            .zIndex(38)
                        DevContextMenu(ref: request.ref, console: console) {
                            debug.contextMenuRequest = nil
                        }
                        .position(request.screenPoint)
                        .zIndex(39)
                    }
                }

                // Width-limited so the status bar stays visible, as in the original.
                if let id = landedSpobID, let graphics = host.graphics,
                   let galaxy = host.galaxy, let spob = host.game?.spob(id) {
                    GeometryReader { geo in
                        let sidebarWidth = Self.sidebarWidth(in: geo.size, style: activeHUDStyle(host))
                        let playWidth = max(0, geo.size.width - sidebarWidth)
                        SpaceportView(graphics: graphics, galaxy: galaxy, spob: spob,
                                      pilot: model.pilot, onDepart: depart,
                                      onLiveSync: { syncHUDFromPilotState() },
                                      showHints: model.settings.tutorialHints, nav: nav)
                            .frame(width: playWidth, height: geo.size.height)
                            .position(x: playWidth / 2, y: geo.size.height / 2)
                    }
                    .transition(.opacity)
                }

                if let story = flightMissionServices.storyText {
                    ZStack {
                        Color.black.opacity(0.5).ignoresSafeArea().transition(.opacity)
                        DescTextDialog(title: story.title, text: story.text,
                                       graphicID: flightMissionServices.storyDescID
                                           .flatMap { host.game?.desc($0)?.pictureID },
                                       descID: flightMissionServices.storyDescID) {
                            flightMissionServices.storyText = nil
                        }
                        .transition(.opacity)
                    }
                    .cursorCancel { flightMissionServices.storyText = nil }
                    .cursorModal()
                }
            } else {
                GameLoadingView()
            }
        }
    }

    /// Split from `body` to avoid SwiftUI type-checker timeouts.
    private var gameStackWithEarlyLifecycle: some View {
        gameStack
        .animation(.easeInOut(duration: 0.2), value: nav.showingMap)
        .animation(.easeInOut(duration: 0.2), value: gateMapOrigin)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: showMenu)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: console.isPresented)
        .animation(.easeInOut(duration: 0.2), value: landedSpobID)
        .onChange(of: isSceneFocused) { _, focused in
            Log.input.debug("isSceneFocused -> \(focused, privacy: .public)")
        }
        .onChange(of: showMenu) { _, open in
            setMenuPaused(open, reason: "showMenu=\(open)")
            // Deferred a tick: setting `@FocusState` in the dismissing transaction can lose the race on macOS.
            if !open { grabSceneFocus(reason: "menu closed") }
        }
        .onChange(of: nav.currentSystemID) { _, _ in
            // The route map redraws on hop arrival while a route remains (0x0044f3d0).
            if !nav.route.isEmpty, landedSpobID == nil { routeMapShownAt = Date() }
        }
        .onChange(of: nav.showingMap) { _, open in
            setMenuPaused(open, reason: "showingMap=\(open)")
            // Closing the map in flight re-arms a plotted route (0x004a4fd0 → 0x004a8080).
            if !open, gateMapOrigin == nil, landedSpobID == nil { nav.rearmRoute() }
            if !open { grabSceneFocus(reason: "map closed") }
        }
        .onChange(of: gateMapOrigin) { _, id in
            setMenuPaused(id != nil, reason: "gateMap=\(id != nil)")
            if id == nil { grabSceneFocus(reason: "gate map closed") }
        }
        .onChange(of: nav.plan) { _, _ in
            syncNavCourseToHUD(host)
        }
        .onChange(of: model.pilot.state.setBits) { _, _ in refreshNavVisibility() }
        .onChange(of: model.pilot.state.currentSystem) { _, _ in refreshNavVisibility() }
        .onChange(of: hailDialogState != nil) { _, open in
            setMenuPaused(open, reason: "hailDialogState=\(open)")
            if !open { grabSceneFocus(reason: "hail dialog closed") }
        }
        .onChange(of: showEscortsPanel) { _, open in
            setMenuPaused(open, reason: "showEscortsPanel=\(open)")
            if !open { grabSceneFocus(reason: "escorts window closed") }
        }
        .onChange(of: showShipInfoPanel) { _, open in
            setMenuPaused(open, reason: "showShipInfoPanel=\(open)")
            if !open { grabSceneFocus(reason: "ship info closed") }
        }
        .onChange(of: flightMissionServices.pendingOffer != nil) { _, open in
            setMenuPaused(open, reason: "flightMissionOffer=\(open)")
            if !open { grabSceneFocus(reason: "flight mission offer closed") }
        }
        .onChange(of: sceneFreezingOverlayOpen) { _, open in
            setMenuPaused(open, reason: "flightOverlay=\(open)")
            if !open { grabSceneFocus(reason: "flight overlay closed") }
        }
        .onChange(of: scenePhase) { _, phase in
            // In flight, only save under `frequentAutosave`: the original rolls a quit back to the last launch.
            // ENet: keep the link through a quick app switch.
            if phase == .background { model.session.appDidEnterBackground() }
            else if phase == .active { model.session.appDidBecomeActive() }
            if phase != .active {
                syncCombatStanding()
                saveGame(reason: landedSpobID != nil ? .backgroundLanded : .background)
                // Autosaves write off-main; finish before suspend.
                if phase == .background { model.roster.flushPendingSaves() }
                if model.settings.pauseOnFocusLoss { setScenePaused(true, reason: "focus lost") }
            } else if model.settings.pauseOnFocusLoss,
                      landedSpobID == nil, !showMenu, !nav.showingMap,
                      hailDialogState == nil, flightMissionServices.pendingOffer == nil {
                setScenePaused(false, reason: "focus regained")
            }
        }
    }

    /// Split from `body` to avoid SwiftUI type-checker timeouts.
    private var gameStackWithMidLifecycle: some View {
        gameStackWithEarlyLifecycle
        .onReceive(backupHeartbeat) { _ in
            guard host != nil, landedSpobID == nil, !showMenu, !nav.showingMap,
                  hailDialogState == nil, flightMissionServices.pendingOffer == nil else { return }
            syncCombatStanding()
            saveGame(reason: .periodic)
        }
        .onReceive(missionSightingHeartbeat) { _ in
            guard let host, landedSpobID == nil, !showMenu, !nav.showingMap,
                  host.scene.playerShip?.isAlive == true else { return }
            checkMissionShipSightings(host)
        }
        .onChange(of: landedSpobID) { _, id in
            model.session.setLocalLanded(id != nil)   // co-op: a landed player isn't simulated by the authority
            setScenePaused(id != nil, reason: "landedSpobID=\(id.map(String.init) ?? "nil")")
            if id != nil { host?.scene.cancelCombatChatter() }   // 0x004313c0 on landing
            model.pilot.state.landedSpob = id
            if let id {
                // Landing costs no day; visit days run on departure (FL-05).
                model.pilot.visitDays = SpaceportVisitDays()
                handleStoryLanding(spobID: id)                  // finish deliveries / pick up cargo
                DispatchQueue.main.async {
                    repairOnLanding(spobID: id)
                    syncCombatStanding()
                    recordMunitions(atTouchdown: true)
                    saveGame(reason: .land)               // `frequentAutosave` only; the original saves on leaving
                }
                model.audio.startAmbient(soundID: host?.game?.spob(id)?.ambientSoundID)
            } else {
                grabSceneFocus(reason: "departed spaceport")   // departed the spaceport: back to flight
                model.audio.stopAmbient()
            }
        }
        .task {
            if host == nil {
                let startSystem = model.data.game?.system(model.pilot.state.currentSystem)?.id
                    ?? model.data.game?.startingSystem()?.id ?? 128
                nav.configure(game: model.data.game, startSystemID: startSystem)
                host = GameHost(model: model, systemID: nav.currentSystemID)
                hostSystemID = nav.currentSystemID
                model.pilot.state.landedSpob = nil
                debug.attach(host?.scene)                              // point the debug suite at the live scene
                setScenePaused(false, reason: "initial host build")   // never start frozen (nothing should set this true yet, but be sure)
                syncNav(host)
                navReady = true
                // Deferred a tick: the focusable view must exist first or keys never arrive.
                grabSceneFocus(reason: "initial host build")
                applyControlScheme()
                if model.settings.tutorialHints,
                   !UserDefaults.standard.bool(forKey: Self.seenHintsKey) {
                    showFlightHints = true
                }
            }
        }
        .novaAlert("Land here?",
                   isPresented: Binding(get: { landConfirmID != nil },
                                        set: { if !$0 { landConfirmID = nil } }),
                   buttons: landConfirmButtons)
        .novaAlert("Ship captured!",
                   isPresented: Binding(get: { pendingCaptureChoice != nil },
                                        set: { if !$0 { pendingCaptureChoice = nil } }),
                   message: model.data.game?.stringList(2002)?.string(at: 118)
                       ?? "Do you want to use this ship as an escort, or would you rather trade places with its captain and use it as your own ship?",
                   buttons: captureChoiceButtons)
    }

    var body: some View {
        gameStackWithMidLifecycle
        .classicTextPrompt(
            isPresented: Binding(get: { captureNamePrompt != nil },
                                 set: { if !$0 { captureNamePrompt = nil } }),
            prompt: model.data.game?.stringList(2002)?.string(at: 119) ?? "Name your new ship.",
            text: Binding(get: { captureNamePrompt?.text ?? "" },
                          set: { captureNamePrompt?.text = $0 }),
            onOK: { name in
                guard let cap = captureNameCap ?? captureNamePrompt?.cap else { return }
                captureNameCap = nil
                captureNamePrompt = nil
                takeCommandOfCapturedShip(cap, name: name)
            },
            onCancel: {
                captureNameCap = nil
                captureNamePrompt = nil
                pendingCaptureChoice = nil
                host?.hud.post(model.data.game?.stringList(2002)?.string(at: 122)
                               ?? "You decided not to capture this ship after all.")
            })
        .onDisappear { CursorTargets.shared.suppressed = false }
        // `wirePadController` only re-runs on scene or binding changes, so track overlay changes here.
        .onChange(of: flightControlsVisible) { _, flying in
            CursorTargets.shared.suppressed = flying
            // Flush held keys on dialog open/close (0x004b68d0).
            host?.input.flushKeyboard()
        }
        // Closures read `debug`/`model` live, so registering once is enough.
        .onAppear {
            registerConsoleCommands()
            if let notice = model.pendingLoadNotice {
                model.pendingLoadNotice = nil
                flightMissionServices.storyText = (title: "", text: notice)
            }
        }
        .onChange(of: model.settings.controlScheme) { _, _ in applyControlScheme() }
        .onChange(of: model.settings) { _, s in host?.scene.applyDisplaySettings(s) }
        .onChange(of: nav.currentSystemID) { _, newID in
            // The initial `nav.configure` can race this handler; see `hostSystemID`.
            guard navReady, newID != hostSystemID else { return }
            hostSystemID = newID
            bribeWaiverStellar = nil
            ladderPassedStellar = nil
            bribeLatch = -1
            planetPayment = nil
            // Deferred: rebuilding in this transaction trips "publishing changes from within view updates" and can drop it.
            DispatchQueue.main.async {
                // A jump never refuels.
                model.pilot.state.fuel = host?.scene.playerShip?.fuel
                storyArrival(in: newID)                       // follow the pilot to the new system
                model.session.updatePresence(systemID: newID, name: model.pilot.state.pilotName,
                                             shipTypeID: model.pilot.state.shipType)
                syncCombatStanding()   // the about-to-be-discarded Diplomacy is the source of truth
                model.pilot.save()
                saveGame(reason: .jump)                 // `frequentAutosave` only (UI-01)
                host = GameHost(model: model, systemID: newID, arrivedViaJump: true) // rebuild on jump
                debug.attach(host?.scene)                     // re-point the debug suite (a jump ends any stress test)
                setScenePaused(false, reason: "jump rebuild")
                syncNav(host)
                applyControlScheme()
                // Second deferred tick: the new `sceneLayer` must enter the tree before it can take focus.
                grabSceneFocus(reason: "jump rebuild")
            }
        }
    }

    /// `isPaused` freezes the whole sim; check here if nothing moves.
    private func setScenePaused(_ paused: Bool, reason: String) {
        // Co-op: with others in the system the sim keeps running; a menu only idles the controls.
        let keepRunning = paused && model.session.isActive && model.session.isSyncingSystem
        host?.scene.idleControls = keepRunning
        host?.scene.isPaused = paused && !keepRunning
        HangWatchdog.note("scene \(paused ? "paused" : "resumed") (\(reason))")
        Log.scene.debug("isPaused -> \(paused, privacy: .public) (\(reason, privacy: .public))")
    }

    /// Landing doesn't use this: the port keeps its ambience playing.
    private func setMenuPaused(_ paused: Bool, reason: String) {
        setScenePaused(paused, reason: reason)
        model.audio.setPaused(paused)
    }

    /// Confirms focus stuck and retries: a single async set can lose the race.
    private func grabSceneFocus(reason: String, attempt: Int = 0) {
        // 0x004b68d0: a key held through a dialog reads as up until pressed again.
        if attempt == 0 { host?.input.flushKeyboard() }
        reclaimingSceneFocus = true
        DispatchQueue.main.async {
            isSceneFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if isSceneFocused {
                    reclaimingSceneFocus = false
                    Log.input.debug("grabSceneFocus(\(reason, privacy: .public)) confirmed, attempt \(attempt)")
                } else if attempt < 5 {
                    Log.input.debug("grabSceneFocus(\(reason, privacy: .public)) attempt \(attempt) didn't stick — retrying")
                    grabSceneFocus(reason: reason, attempt: attempt + 1)
                } else {
                    reclaimingSceneFocus = false
                    Log.input.error("grabSceneFocus(\(reason, privacy: .public)) gave up after \(attempt) attempts — keyboard input will not reach the scene")
                }
            }
        }
    }

    private var flightHintsOverlay: some View {
        #if os(iOS)
        let tips = ["Drag to fly, or use the on-screen controls",
                    "Tap a ship to target it · tap a planet to set a course",
                    "Tap Land near a planet — or turn on Auto-landing in Settings",
                    "Open the map to plot a hyperspace jump"]
        #else
        let tips = ["Steer with WASD or the arrow keys · Space to fire",
                    "Click a ship to target it · click a planet to set a course",
                    "Press L to land · J for the galaxy map · Tab to cycle targets"]
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Getting started", systemImage: "lightbulb")
                    .novaFont(.body, weight: .bold).foregroundStyle(novaAmber)
                Spacer()
                Button {
                    UserDefaults.standard.set(true, forKey: Self.seenHintsKey)
                    withAnimation { showFlightHints = false }
                } label: {
                    Text("Got it").novaFont(.caption, weight: .semibold)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(novaAmber.opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder(novaAmber.opacity(0.5)))
                }.buttonStyle(.novaPlain)
            }
            ForEach(tips, id: \.self) { tip in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
                    Text(tip).novaFont(.caption).foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 340, alignment: .leading)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(novaAmber.opacity(0.3)))
        .padding(.top, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(.opacity)
    }

    /// `LandedServices.landingClearance` (EC-04/EC-05), in the original's order. Message from STR# 2002.
    private func landingRefusalReason(spob: SpobRes) -> String? {
        guard let game = host?.game else { return nil }
        // Flags 0x0080 is checked before every other gate.
        if spob.landableOnlyWhenDestroyed, !model.pilot.state.isStellarDestroyed(spob.id) {
            // The original's "unable to land" line (0x00457580).
            return OriginalText(game: game).unableToLand(body: OriginalText.Body(spob), stellar: spob.displayName)
        }
        let clearance = LandedServices.landingClearance(
            spob: spob, system: nav.currentSystemID, state: model.pilot.state, game: game,
            diplomacy: host?.galaxy?.makeDiplomacy(), contributedBits: game.contributedBits(pilot: model.pilot.state),
            bribed: bribeWaiverStellar != nil)
        return LandedServices.refusalMessage(clearance, spob: spob, game: game)
    }

    /// Two-press landing (0x00457580, UI-08): first requests clearance (#81-83 denied, #53 uninhabited), cleared within 250 px;
    /// second lands, or says why not (#73, #69-72, #65-68).
    private func pressLand(_ scene: GameScene) {
        guard let game = host?.game, let id = scene.selectedPlanetID, let spob = game.spob(id) else { return }
        let text = OriginalText(game: game)
        let body = OriginalText.Body(spob)
        // 0x00457580: snd 153 for unfixable refusals, snd 151 for the clearance exchange.
        if model.pilot.state.destroyedStellars?.contains(id) == true, !spob.landableOnlyWhenDestroyed {
            model.audio.play(.beep4)
            host?.hud.post(text.unableToLand(body: body, stellar: spob.displayName), rawCalls: OriginalText.Duration.landing)
            return
        }
        if scene.landingProblem(id) == .cloaked {
            model.audio.play(.beep4)
            host?.hud.post(text.misc(73), rawCalls: OriginalText.Duration.landing)
            return
        }
        // EC-25: a bribe paid here (timer >= 0x2ee) docks without the 250 px arm if slow and in reach (0x00457580).
        if bribeWaiverStellar == id, scene.landingRequestID != id {
            bribeWaiverStellar = nil
            ladderPassedStellar = id
            scene.requestLandingClearance(id, clearedNow: true)
        }
        guard scene.landingRequestID == id else {
            // 0x00459950: snd 150.
            if spob.isUninhabited && !spob.isGate {
                model.audio.play(.beep1)   // 0x00459950: the "No response." line sounds snd 150
                host?.hud.post(text.misc(53), rawCalls: OriginalText.Duration.landing)
                scene.requestLandingClearance(id, clearedNow: true)
                if let land = scene.attemptLand() { requestLanding(land) }
                return
            }
            // Fold in this session's crimes first: clearance reads per-system reputation (EC-02).
            syncCombatStanding()
            // Gates and wormholes run the same ladder and fee check (0x00457580).
            let refusal = landingRefusalReason(spob: spob)
            bribeWaiverStellar = nil   // EC-25: the press consumes the approach timer however it ends
            if let refusal {
                model.audio.play(.beep2)
                // #61-64 unpayable fee, else #81-83.
                host?.hud.post(refusal, rawCalls: OriginalText.Duration.landing)
                scene.clearTravelSelection()
                ladderPassedStellar = nil
                return
            }
            ladderPassedStellar = id
            if scene.isWithinClearanceRange(id) {
                scene.requestLandingClearance(id)        // the clearance line follows next frame
                return
            }
            model.audio.play(.beep2)
            host?.hud.post(text.landingRequest(body: body, stellar: spob.displayName,
                                               pilot: model.pilot.state.shipAddressName(game: game)) { Int.random(in: 0..<$0) },
                           rawCalls: OriginalText.Duration.landing)
            scene.requestLandingClearance(id)
            return
        }
        if let land = scene.attemptLand() {
            requestLanding(land)
            return
        }
        model.audio.play(.beep4)
        switch scene.landingProblem(id) {
        case .tooFast?:
            host?.hud.post(text.tooFast(body: body), rawCalls: OriginalText.Duration.approach)
        case .cloaked?:
            host?.hud.post(text.misc(73), rawCalls: OriginalText.Duration.landing)
        default:
            host?.hud.post(text.tooFar(body: body), rawCalls: OriginalText.Duration.approach)
        }
    }

    /// 0x00459950.
    private func postLandingClearance(_ id: Int) {
        guard let game = host?.game, let spob = game.spob(id), !spob.isUninhabited || spob.isGate else { return }
        let fee = model.pilot.state.hasDominated(id) ? 0 : spob.landingFee
        model.audio.play(.beep2)   // NovaUi_UpdateTravelEngagementProgress 0x00459950
        host?.hud.post(OriginalText(game: game).landingClearance(
            body: OriginalText.Body(spob), stellar: spob.displayName,
            pilot: model.pilot.state.shipAddressName(game: game), fee: fee) { Int.random(in: 0..<$0) },
                       rawCalls: OriginalText.Duration.landing)
    }

    private func requestLanding(_ id: Int) {
        if model.pilot.state.destroyedStellars?.contains(id) == true,
           host?.game?.spob(id)?.landableOnlyWhenDestroyed != true {
            // #84/#88/#90 (0x00457580).
            if let game = host?.game, let spob = game.spob(id) {
                host?.hud.post(OriginalText(game: game).unableToLand(body: OriginalText.Body(spob),
                                                                      stellar: spob.displayName),
                               rawCalls: OriginalText.Duration.landing)
            }
            return
        }
        // The autopilot's arrival hasn't run the ladder yet, so it runs here.
        let ladderDone = ladderPassedStellar == id
        ladderPassedStellar = nil
        if let game = host?.game, let spob = game.spob(id), spob.isGate {
            if !ladderDone, let reason = landingRefusalReason(spob: spob) {
                model.audio.play(.beep2)
                host?.hud.post(reason)
                return
            }
            handleGateLanding(spob)
            return
        }
        if !ladderDone, let spob = host?.game?.spob(id), let reason = landingRefusalReason(spob: spob) {
            host?.hud.post(reason)
            return
        }
        if model.settings.confirmLanding { landConfirmID = id }
        else { landedSpobID = id }
    }

    /// The gate fee is charged first, even if the hypergate then does nothing (0x00457580).
    private func handleGateLanding(_ spob: SpobRes) {
        guard let scene = host?.scene else { return }
        if LandedServices.chargeGateFee(spob: spob, state: &model.pilot.state) > 0 {
            host?.hud.credits = model.pilot.state.credits
        }
        if spob.isWormhole {
            beginWormholeTransport(from: spob)
        } else {
            // 0x00456480 returns -1 silently for a gate with no links.
            guard !(host?.game?.gateDestinations(from: spob) ?? []).isEmpty else { return }
            scene.activateGate(spob.id)     // light it even if the player never clicked it
            gateMapOrigin = spob.id
        }
    }

    /// `Stellar_EnterWormhole` 0x00456ca0 (OS-06): draws a raw HyperLink slot (duplicates weigh more), or a random other link-less hole.
    private func beginWormholeTransport(from wormhole: SpobRes) {
        guard let game = host?.game else { return }
        let story = StoryEngine(game: game, player: model.pilot.state)
        let outcome = game.wormholeExit(from: wormhole, currentSystem: nav.currentSystemID,
                                        isVisible: { story.isSystemVisible($0) },
                                        rand: { Int.random(in: 0..<max(1, $0)) })
        guard case let .exit(gateSpobID, systemID) = outcome else {
            if outcome == .unusable {
                // 0x00456ca0: STR# 2002 #84 + " " + #86, snd 153.
                model.audio.play(.beep4)
                let list = game.stringList(2002)
                if let a = list?.string(at: 84), let b = list?.string(at: 86) {
                    host?.hud.post(a + " " + b)
                }
            }
            return
        }
        // Movie keyed to the wormhole's spöb id (0x00456ca0).
        performGateJump(toSystem: systemID, arriveAtGate: gateSpobID, movieSelection: wormhole.id)
    }

    /// Gates cost no fuel or days (OS-06).
    /// `movieSelection`: entry movie `dësc` id (0x00456480 / 0x00456ca0 → `FUN_0049e3c0(selection + 0x80)`).
    private func performGateJump(toSystem destSystem: Int, arriveAtGate destGate: Int, movieSelection: Int? = nil) {
        guard let host, !host.scene.isJumping, !gateMovie.isPlaying else { return }
        let origin = gateMapOrigin
        gateMapOrigin = nil
        let go: () -> Void = {
            guard !host.scene.isJumping else { return }
            host.scene.gateTransitSpobID = origin
            self.startGateJump(host, toSystem: destSystem, arriveAtGate: destGate)
        }
        if let clip = DescMoviePlayback.gateClip(selection: movieSelection, data: model.data) {
            gateMovie.play(clip, then: go)
        } else {
            go()
        }
    }

    private func startGateJump(_ host: GameHost, toSystem destSystem: Int, arriveAtGate destGate: Int) {
        host.scene.beginGateJump(toSystem: destSystem, arriveAtGate: destGate) {
            host.scene.gateTransitSpobID = nil
            hostSystemID = destSystem                     // set first: suppress the host-rebuild onChange
            nav.arriveViaGate(at: destSystem)
            storyArrival(in: destSystem)
            runMissionFlightPass()
            model.pilot.save()
            saveGame(reason: .jump)
        }
    }

    private func depart() {
        let departedSpob = landedSpobID     // capture; we clear it last, below
        DispatchQueue.main.async {
            // Order: escort pass and payroll (0x004229d0, EC-22/EC-20), visit days (FL-05), then save while still docked (UI-01).
            if let departedSpob { runEscortFleetPass(spobID: departedSpob) }
            recomputeBombFuse()   // OS-08: launching recomputes derived state, which reseeds the fuse
            payEscorts(periods: 1)
            advanceGameDays(model.pilot.visitDays.departureDays)
            model.pilot.visitDays = SpaceportVisitDays()
            model.pilot.save()
            saveGame(reason: .launch)
            var launchMessage: String?
            if let game = model.data.game {
                let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
                launchMessage = engine.playerLaunched()
                model.pilot.state = engine.player
            }
            // Reload in place: a new `GameHost` swaps the SpriteView scene and flashes.
            // Reload while the spaceport still covers the view, so the stale pre-landing frame never shows.
            if let keepPosition = dockedStoryMove, let game = model.data.game {
                // MS-18: `M` launches at the first nav stellar, `N` at the docked stellar's coordinates.
                dockedStoryMove = nil
                let systemID = model.pilot.state.currentSystem
                let oldStellar = departedSpob.flatMap { game.spob($0) }.map { Vec2(Double($0.x), Double(-$0.y)) }
                landedSpobID = nil
                relocateFlightHost(to: systemID, reason: "depart (story move)")
                let at = keepPosition ? oldStellar : firstNavStellarPosition(systemID, game: game)
                if let at {
                    host?.scene.playerShip?.position = at
                    host?.scene.playerShip?.velocity = Vec2()
                }
                if let departedSpob { postLaunchLine(from: departedSpob) }
            } else if let host, let galaxy = host.galaxy, let game = host.game, let spob = departedSpob {
                let session = GameHost.buildPlayerShip(model: model, galaxy: galaxy, game: game)
                host.hud.shipName = session.shipName
                host.refreshHUDStyle(model: model)
                host.scene.reloadForDeparture(spobID: spob, player: session.ship,
                                              textures: session.textures,
                                              engineTextures: session.engineTextures,
                                              shieldTextures: session.shieldTextures,
                                              lightTextures: session.lightTextures,
                                              weaponGlowTextures: session.weaponGlowTextures,
                                              altTextures: session.altTextures,
                                              hullAnim: session.hullAnim)
                landedSpobID = nil            // now fade the port out over the ready scene
                setScenePaused(false, reason: "depart (in place)")
                syncNav(host)
                postLaunchLine(from: spob)
                grabSceneFocus(reason: "depart")
            } else {
                host = GameHost(model: model, systemID: nav.currentSystemID)
                hostSystemID = nav.currentSystemID
                debug.attach(host?.scene)
                landedSpobID = nil
                setScenePaused(false, reason: "depart (rebuild)")
                syncNav(host)
                grabSceneFocus(reason: "depart")
            }
            if let launchMessage, !launchMessage.isEmpty { host?.hud.post(launchMessage) }
        }
    }

    /// Arrival line (0x0044f3d0, UI-11): buoy (STR# 1000, 0x1e0 calls), else #43-48 or gate/wormhole variants, #49 if no stellars.
    private func postArrivalLine(systemID: Int, gateID: Int?) {
        model.travelHints.latch()   // hyperspace arrival re-latches the hint state (0x0044f83f)
        guard let game = model.data.game, let system = game.system(systemID) else { return }
        if let buoy = game.systemMessageText(system.message) {
            host?.hud.post(buoy, rawCalls: OriginalText.Duration.buoy)
            return
        }
        let gate = gateID.flatMap { game.spob($0) }
        let kind: OriginalText.GateKind? = gate.map { $0.isWormhole ? .wormhole : .hypergate }
        let hasStellars = system.spobs.contains { game.spob($0).map { !$0.isGate } ?? false }
        let line = OriginalText(game: game).arrival(system: system.displayName, player: model.pilot.state,
                                                    hasStellars: hasStellars, via: kind,
                                                    abandonedFighters: host?.scene.lastJumpAbandonedFighters ?? 0) {
            Int.random(in: 0..<$0)
        }
        host?.hud.post(line)
    }

    /// Launch line (0x00456134, UI-11): staged `Q` message (0x1f4 calls), else #55-60.
    private func postLaunchLine(from spobID: Int) {
        guard let game = model.data.game else { return }
        if let quote = stagedLaunchQuote {
            stagedLaunchQuote = nil
            if !quote.isEmpty {
                model.audio.play(.beep5)   // Frame_SpaceflightLoop 0x00417600, snd 154
                host?.hud.post(quote, rawCalls: OriginalText.Duration.missionQuote)
            }
            return
        }
        // Below hint state 3 the launch line is skipped and state resets to -1 (0x00456134).
        guard model.travelHints.launched() else { return }
        let name = game.spob(spobID)?.displayName ?? ""
        host?.hud.post(OriginalText(game: game).launch(stellar: name, player: model.pilot.state) { Int.random(in: 0..<$0) })
    }

    /// Run on every control-bit and system change (0x00432470).
    private func refreshNavVisibility() {
        guard let game = model.data.game else { return }
        nav.hiddenSystems = game.hiddenSystemIDs(for: model.pilot.state)
    }

    private func syncNav(_ host: GameHost?) {
        refreshNavVisibility()
        host?.scene.onSystemReloaded = { [weak host] systemID in
            guard let host, self.host === host, nav.currentSystemID == systemID else { return }
            syncNav(host)
            postArrivalLine(systemID: systemID, gateID: host.scene.lastArrivalGateID)
        }
        host?.scene.onAutoLandArrived = { id in requestLanding(id) }
        // UI-06.
        host?.scene.onTravelStellarSelected = { nav.disarmJump() }
        host?.scene.onLandingCleared = { id in postLandingClearance(id) }
        host?.scene.gateClearance = { spob in landingRefusalReason(spob: spob) == nil }
        host?.scene.persGrudgeProvider = { id in model.pilot.state.persHoldsGrudge(id) }
        host?.scene.persMissionAvailableProvider = { pers in
            guard let game = host?.game else { return true }
            let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
            return PersEncounter.offeredMission(pers, player: model.pilot.state, game: game, engine: engine,
                                                boarding: pers.offerMissionOnBoard) != nil
        }
        host?.scene.stellarIFFColorProvider = { id in
            guard let game = model.data.game, let spob = game.spob(id) else { return nil }
            let c = RadarIFF.stellarColor(spob, state: model.pilot.state, game: game, system: nav.currentSystemID)
            return Color(red: Double(c.r) / 65535, green: Double(c.g) / 65535, blue: Double(c.b) / 65535)
        }
        if let game = host?.game {
            host?.hud.expandText = { text in
                OriginalText(game: game).expandStatusText(text, player: model.pilot.state)
            }
            var patterns: [Int: CGImage] = [:]
            for id in 128..<138 { if let cg = game.pixPatSheet(id)?.makeCGImage() { patterns[id] = cg } }
            host?.hud.radarPatterns = patterns
        }
        host?.scene.onPersBoardingOffer = { personID, missionID in
            guard let game = host?.game else { return }
            let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
            presentPersMissionOffer(personID, missionID: missionID, engine: engine, game: game)
        }
        host?.scene.onMissionShipGoalReached = { missionID, goal, _ in
            handleMissionShipGoalReached(missionID: missionID, goal: goal)
        }
        host?.scene.onMissionAuxShipsArrived = { missionID, count in
            guard let m = model.data.game?.mission(missionID), !m.infiniteAuxShips,
                  let i = model.pilot.state.activeMissions.firstIndex(where: { $0.missionID == missionID }) else { return }
            let left = model.pilot.state.activeMissions[i].auxShipsRemaining ?? m.auxShipCount
            model.pilot.state.activeMissions[i].auxShipsRemaining = max(0, left - count)
        }
        host?.scene.onMissionShipLost = { missionID, goal in
            handleMissionShipLost(missionID: missionID, goal: goal)
        }
        host?.scene.onPlayerDisabled = {
            failActiveMissions(where: { $0.failIfPlayerDisabled })
        }
        // OS-02: a hull going down fails the same Flags2 0x0004 missions as a disable.
        host?.scene.onPlayerDying = {
            failActiveMissions(where: { $0.failIfPlayerDisabled })
        }
        host?.scene.onPlayerEjected = { previous, newClass, intoPod in
            guard let game = model.data.game else { return }
            EscapePodRespawn.eject(&model.pilot.state, from: previous, into: newClass, game: game)
            if intoPod { model.pilot.state.escorts = nil }
            model.pilot.save()
        }
        host?.scene.onEscapePodRespawn = { respawnFromEscapePod() }
        host?.scene.onPlayerBoarded = {
            // mïsn.Flags 0x8000: fails if boarded by pirates.
            failActiveMissions(where: { $0.flags1 & 0x8000 != 0 })
        }
        host?.scene.onPlayerBoardedBy = { boarderID, ratio in
            // AI-29 (0x00412550).
            guard let scene = host?.scene else { return }
            let loss = scene.resolvePlayerBoarding(byShipID: boarderID, ratio: ratio,
                                                   playerCargo: model.pilot.state.cargo,
                                                   playerCredits: model.pilot.state.credits)
            for (commodity, tons) in loss.cargo {
                let left = (model.pilot.state.cargo[commodity] ?? 0) - tons
                model.pilot.state.cargo[commodity] = left > 0 ? left : nil
            }
            model.pilot.state.credits = max(0, model.pilot.state.credits - loss.credits)
            scene.debugSyncCredits(model.pilot.state.credits)
            if let game = host?.game, let line = OriginalText(game: game).playerBoardedLine(tons: loss.cargo.values.reduce(0, +), credits: loss.credits) {
                host?.hud.post(line)
                model.audio.play(.beep2)   // Boarding_BoardShipAndTransferCargo 0x00412550, snd 151
            }
        }
        // The original prints nothing when defenders launch. Bomb fuses count sim ticks (OS-08).
        host?.scene.onPlayerTick = {
            if let host, landedSpobID == nil { checkHazardOutfits(host) }
        }
        host?.scene.onStellarDominated = { spobID in
            handleStellarDominated(spobID: spobID)
        }
        host?.scene.onStellarDestroyed = { spobID in
            handleStellarShotDown(spobID: spobID)
        }
        flightMissionServices.onLeaveStellar = { message in
            if landedSpobID != nil {
                stagedLaunchQuote = message
                depart()
            } else if let message, !message.isEmpty {
                host?.hud.post(message, rawCalls: OriginalText.Duration.missionQuote)
            }
        }
        flightMissionServices.onOverlayMessage = { message in
            // snd 151 lost mission ship (#284, 0x004192d0), snd 153 time limit (#285, 0x00443c60), snd 154 `Q` message (0x00417600).
            let list = model.data.game?.stringList(2002)
            if message == list?.string(at: 0x11c) { model.audio.play(.beep2) }
            else if message == list?.string(at: 0x11d) { model.audio.play(.beep4) }
            else { model.audio.play(.beep5) }
            host?.hud.post(message)
        }
        flightMissionServices.onSpawnMissionShips = { _, _ in spawnActiveMissionShips() }
        flightMissionServices.liveFlightShip = {
            guard landedSpobID == nil, let ship = host?.scene.playerShip, let game = host?.game else { return nil }
            return (ship, game)
        }
        flightMissionServices.onChangePlayerShip = { shipID, _ in
            guard landedSpobID == nil else { return }
            // The new hull is only in the engine's copy until the caller commits it, so rebuild next run loop.
            DispatchQueue.main.async {
                guard landedSpobID == nil else { return }
                // Keep hull damage; a disabled hull is repaired a point at a time until not disabled (0x00449932, MS-18).
                let damage = host?.scene.playerShip.map { (armor: $0.armor, shield: $0.shield) }
                rebuildFlightHost(reason: "story ship swap")
                if let damage, let ship = host?.scene.playerShip {
                    ship.armor = min(damage.armor, ship.maxArmor)
                    ship.shield = min(damage.shield, ship.maxShield)
                    while ship.disabled, ship.armor < ship.maxArmor { ship.armor += 1 }
                }
            }
        }
        flightMissionServices.onMovePlayer = { systemID, keepPosition in
            movePlayerToSystem(systemID, keepPosition: keepPosition)
        }
        flightMissionServices.onSetStellarDestroyed = { spobID, destroyed in
            // Keeps the renderer's mirror current for Flags2 0x0080. The original prints nothing.
            if destroyed { host?.scene.destroyedStellarIDs.insert(spobID) }
            else { host?.scene.destroyedStellarIDs.remove(spobID) }
        }
        // MS-07: docked, ships are removed outright.
        flightMissionServices.onReleaseMissionShips = { missionID in
            host?.scene.releaseMissionShips(missionID: missionID, despawn: landedSpobID != nil)
        }
        // EC-20; the payroll dialog (STR# 2002 #302/#303) tells the player.
        flightMissionServices.onEscortDeparted = { escortID, _ in
            host?.scene.despawnEscort(recordID: escortID)
        }
        host?.scene.onEscortLost = { recordID in
            // A destroyed non-mission freighter takes its cargo share with it (0x004192d0 → 0x00469810, EC-21).
            if let rec = model.pilot.state.escort(id: recordID), rec.missionID == nil, let game = model.data.game,
               let hull = game.ship(rec.shipType), hull.inherentAI < 3 {
                transferCargoToEscort(holds: hull.cargoSpace, game: game)
            }
            _ = model.pilot.state.removeEscort(id: recordID)
            model.pilot.save()
        }
        // AI-38: a disabled freighter escort carries its cargo share until repaired or lost (0x004192d0 → 0x00469810).
        host?.scene.onEscortDisabled = { recordID, entityID, freighter in
            guard freighter, let rec = model.pilot.state.escort(id: recordID), rec.missionID == nil,
                  let game = model.data.game, let hull = game.ship(rec.shipType) else { return }
            let moved = transferCargoToEscort(holds: hull.cargoSpace, game: game)
            host?.scene.setEscortCargo(entityID: entityID, cargo: moved)
            model.pilot.save()
        }
        host?.scene.onEscortAbandoned = { recordID, destroyed in
            _ = model.pilot.state.removeEscort(id: recordID)   // `destroyed` prints nothing in the original
            model.pilot.save()
        }
        // No hold check (0x0045a3d0).
        host?.scene.onEscortRepairedCargo = { cargo in
            for (type, tons) in cargo { model.pilot.state.cargo[type, default: 0] += tons }
            model.pilot.save()
        }
        spawnActiveMissionShips()
        host?.scene.respawnEscorts(model.pilot.state.escortWing.map { (recordID: $0.id, shipType: $0.shipType) })
        nav.attachShip(host?.scene.playerShip)
        nav.autoRoutePlotting = model.settings.enhancements.autoRoutePlotting
        if let galaxy = host?.galaxy {
            nav.maxJumpHops = model.pilot.maxJumpHops(galaxy: galaxy)
        }
        syncNavCourseToHUD(host)
    }

    private func syncNavCourseToHUD(_ host: GameHost?) {
        guard let hud = host?.hud else { return }
        if let destID = nav.destinationID, let name = nav.system(destID)?.displayName {
            hud.navCourseSystemName = name
            hud.navCourseJumps = nav.route.count
        } else {
            hud.navCourseSystemName = ""
            hud.navCourseJumps = 0
        }
        // #346 "Unexplored System" until visited (UI-10).
        hud.navJumpArmed = nav.jumpArmed
        hud.navHyperspaceMode = nav.plan.hyperspaceMode
        if let hop = nav.route.first, let system = nav.system(hop) {
            let visited = model.pilot.state.exploredSystems.contains(hop) || model.pilot.chartedSystems.contains(hop)
            hud.navNextHopName = visited ? system.displayName
                : (model.data.game?.stringList(2002)?.string(at: 346) ?? "")
        } else {
            hud.navNextHopName = ""
        }
    }

    /// Daily tick 0x00466cb0; the callers are the complete list of day costs (FL-05).
    private func advanceGameDays(_ days: Int) {
        guard days > 0, let game = model.data.game else { return }
        for _ in 0..<days {
            let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
            engine.advanceOneDay()
            model.pilot.state = engine.player
        }
    }

    /// Call before the day advances so a just-in-time delivery beats its deadline.
    private func handleStoryLanding(spobID: Int) {
        creditSurvivingAuxShips()
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.playerLanded(onSpob: spobID)
        model.pilot.state = engine.player

        // The original never force-shows news on landing; it's behind the bar's Holovid button.
    }

    private func handleMissionShipGoalReached(missionID: Int, goal: MissionShipGoal) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        FlightMissions.shipGoalReached(engine: engine, missionID: missionID, goal: goal)
        model.pilot.state = engine.player
        // Keep the live hold in sync before checkpointing.
        host?.scene.playerShip?.cargo = engine.player.cargo
        saveGame(reason: .event)
    }

    /// The scene dedupes, so re-entry or per-frame `syncNav` never stacks sets.
    private func spawnActiveMissionShips() {
        guard let scene = host?.scene, let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        if FlightMissions.spawnActiveShips(engine: engine, host: scene, currentSystem: nav.currentSystemID) {
            model.pilot.state = engine.player
        }
    }

    private func handleMissionShipLost(missionID: Int, goal: MissionShipGoal) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        FlightMissions.shipLost(engine: engine, missionID: missionID, goal: goal)
        model.pilot.state = engine.player
        saveGame(reason: .event)
    }

    /// `hops` also fire nebula events (UI-04, OS-14).
    private func storyArrival(in systemID: Int, via hops: [Int] = []) {
        creditSurvivingAuxShips()
        recomputeBombFuse()   // OS-08: a jump recomputes derived state and reseeds the fuse
        guard let game = model.data.game else {
            model.pilot.state.currentSystem = systemID
            model.pilot.state.exploredSystems.insert(systemID)
            return
        }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.playerJumped(toSystem: systemID, via: hops)
        model.pilot.state = engine.player
    }

    private func runMissionFlightPass() {
        guard let game = model.data.game, !model.pilot.state.activeMissions.isEmpty else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.missionFlightPass()
        model.pilot.state = engine.player
    }

    /// Escort counts once ships are present, observe once one is on screen uncloaked.
    private func checkMissionShipSightings(_ host: GameHost) {
        guard let game = model.data.game else { return }
        let due = FlightMissions.dueSightings(state: model.pilot.state, game: game, host: host.scene)
        guard !due.isEmpty else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        for id in due { engine.missionShipsSighted(missionID: id) }
        model.pilot.state = engine.player
    }

    /// Snapshot ids first: `failMission` mutates `activeMissions`.
    private func failActiveMissions(where predicate: (MissionRes) -> Bool) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        guard FlightMissions.failActive(engine: engine, where: predicate) else { return }
        model.pilot.state = engine.player
        // #284, once whatever the cause (0x004192d0, snd 151).
        host?.hud.post(OriginalText(game: game).missionFailedLine)
        model.audio.play(.beep2)   // mission failed: Ship_ApplyDamageToShip 0x004192d0, snd 151
        saveGame(reason: .event)
    }

    /// 0x004612c0.
    static func cargoPanel(_ state: PlayerState, game: NovaGame)
        -> (rows: [(name: String, tons: Int)], special: String, fleetCapacity: Int) {
        let mission = PilotEconomy.missionCargo(state, game: game)
        var rows: [(name: String, tons: Int)] = []
        for c in Commodity.allCases {
            let tons = (state.cargo[c.cargoID] ?? 0) - (mission[c.cargoID] ?? 0)
            if tons > 0 { rows.append((game.commodityName(c), tons)) }
        }
        let loaded = state.activeMissions.filter { am in
            am.isCarryingCargo && (am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1) != -1
        }
        let junk = state.cargo.filter { $0.key >= 128 && $0.value > 0 }.keys.sorted()
        var special = ""
        if !loaded.isEmpty || !junk.isEmpty {
            let misc = game.stringList(2002)
            if loaded.count == 1, let am = loaded.first {
                let type = am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1
                special = Commodity(rawValue: type).map { game.commodityName($0) }
                    ?? game.junk(type)?.name ?? (misc?.string(at: 21) ?? "")
            } else if loaded.isEmpty, junk.count == 1 {
                special = game.junk(junk[0])?.name ?? ""
            } else {
                special = misc?.string(at: 21) ?? "Multiple"
            }
        }
        return (rows, special, PilotEconomy.cargoCapacity(state, galaxy: Galaxy(game: game)))
    }

    /// 0x0041ad50, capped at AuxShipCount.
    private func creditSurvivingAuxShips() {
        guard let scene = host?.scene, let game = model.data.game else { return }
        FlightMissions.creditSurvivingAuxShips(scene.collectSurvivingAuxiliaryShips(), state: &model.pilot.state, game: game)
    }

    /// Escape pod (OS-02, 0x0044d490): aborts missions, resets to class 0 keeping persistent outfits, `rand(30) + 15` days pass,
    /// standings reset to InitialRec, dësc 13999. Only Strict Play saves.
    private func respawnFromEscapePod() {
        guard let game = model.data.game else { return }
        let deathSystem = nav.currentSystemID
        var engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        for id in model.pilot.state.activeMissions.map(\.missionID) { engine.abortMission(id) }
        model.pilot.state = engine.player
        EscapePodRespawn.resetToClassZero(&model.pilot.state, game: game)
        engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        let target = EscapePodRespawn.respawnStellar(from: deathSystem, state: model.pilot.state, game: game,
                                                     isVisible: { engine.isSystemVisible($0) })
        let systemID = target?.system ?? game.systems().first?.id ?? deathSystem
        model.pilot.state.currentSystem = systemID
        model.pilot.state.exploredSystems.insert(systemID)
        model.pilot.state.landedSpob = nil
        model.pilot.state.shipPositionX = 50
        model.pilot.state.shipPositionY = -50
        model.pilot.state.shipHeading = 0
        var rng = NovaRandom(seed: UInt64(model.pilot.state.date.julianDay) &* 2_654_435_761 &+ UInt64(systemID))
        advanceGameDays(EscapePodRespawn.driftDays(roll30: rng.range(30)))
        EscapePodRespawn.finishRespawn(&model.pilot.state, game: game, galaxy: Galaxy(game: game),
                                       registrationDigits: (0..<4).map { _ in rng.range(9) + 1 })
        model.pilot.save()
        saveGame(reason: .podRespawn)
        nav.configure(game: game, startSystemID: systemID)
        hostSystemID = systemID
        host = GameHost(model: model, systemID: systemID)
        debug.attach(host?.scene)
        setScenePaused(false, reason: "escape pod respawn")
        syncNav(host)
        grabSceneFocus(reason: "escape pod respawn")
        flightMissionServices.storyText = (title: "", text: game.descText(13999))
    }

    private func movePlayerToSystem(_ systemID: Int, keepPosition: Bool) {
        model.pilot.state.currentSystem = systemID
        model.pilot.state.exploredSystems.insert(systemID)
        guard let game = model.data.game, game.system(systemID) != nil else { return }
        // Hidden system swapped to its twin (0x00448090): only indexes are retagged, nothing rebuilt.
        if keepPosition, let group = game.reputationMap().groups[nav.currentSystemID], group.contains(systemID) {
            model.pilot.state.shareTwinDiscovery(game.reputationMap())
            hostSystemID = systemID
            nav.currentSystemID = systemID
            return
        }
        // Docked: stash the move for launch (MS-18); `N` keeps the old stellar's coordinates.
        guard landedSpobID == nil else { dockedStoryMove = keepPosition; return }
        // `N` keeps exact x/y, `M` places at the first nav stellar. Capture before rebuild.
        let keptPosition = keepPosition ? host?.scene.playerShip?.position : nil
        // Fold in munitions before the rebuild or they come back free (UI-02). Flight only.
        recordMunitions()
        relocateFlightHost(to: systemID, reason: "story relocate")
        if let keptPosition {
            host?.scene.playerShip?.position = keptPosition
        } else if let navPosition = firstNavStellarPosition(systemID, game: game) {
            host?.scene.playerShip?.position = navPosition
            host?.scene.playerShip?.velocity = Vec2()
        }
    }

    private func relocateFlightHost(to systemID: Int, reason: String) {
        guard let game = model.data.game else { return }
        nav.configure(game: game, startSystemID: systemID)
        hostSystemID = systemID
        host = GameHost(model: model, systemID: systemID)
        debug.attach(host?.scene)
        setScenePaused(false, reason: reason)
        syncNav(host)
        grabSceneFocus(reason: reason)
    }

    /// spöb y is +y down; world is +y up.
    private func firstNavStellarPosition(_ systemID: Int, game: NovaGame) -> Vec2? {
        guard let spob = game.system(systemID)?.spobs.lazy.compactMap({ game.spob($0) }).first else { return nil }
        return Vec2(Double(spob.x), Double(-spob.y))
    }

    private func rebuildFlightHost(reason: String) {
        guard landedSpobID == nil else { return }
        let sys = nav.currentSystemID
        hostSystemID = sys
        host = GameHost(model: model, systemID: sys)
        debug.attach(host?.scene)
        setScenePaused(false, reason: reason)
        syncNav(host)
        grabSceneFocus(reason: reason)
    }

    /// EC-05: waived at a dominated stellar.
    private func chargeLandingFee(spobID: Int) {
        guard let game = host?.game, let spob = game.spob(spobID) else { return }
        let fee = LandedServices.landingFee(spob: spob, state: model.pilot.state)
        guard fee > 0 else { return }
        model.pilot.state.credits = max(0, model.pilot.state.credits - fee)
        Log.spaceport.debug("Landing fee \(fee) cr charged at spob \(spobID, privacy: .public)")
    }

    /// The original refills shields and armor free on launch (EC-06); doing it at touchdown is equivalent.
    private func repairOnLanding(spobID: Int) {
        guard let ship = host?.scene.playerShip else { return }
        chargeLandingFee(spobID: spobID)
        ship.shield = ship.maxShield
        ship.armor = ship.maxArmor
        model.pilot.state.armor = ship.armor
        model.pilot.state.shield = ship.shield
    }

    /// EC-22: STR# 2002 #298-#301.
    private func runEscortFleetPass(spobID: Int) {
        guard let game = host?.game, let spob = game.spob(spobID) else { return }
        let pass = model.pilot.runEscortFleetPass(at: spob, game: game, disabled: disabledEscortRecordIDs())
        guard pass.transactions > 0 else { return }
        for id in pass.soldIDs { host?.scene.despawnEscort(recordID: id) }
        flightMissionServices.showStoryText(PilotEconomy.escortFleetPassText(pass, game: game), title: "")
        escortRefresh += 1
    }

    /// EC-20: one period per spaceport visit; travel days per jump.
    private func payEscorts(periods: Int) {
        guard periods > 0, let game = model.data.game, !model.pilot.state.hiredEscorts.isEmpty else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.processEscortPayroll(periods: periods, skipping: disabledEscortRecordIDs())
        model.pilot.state = engine.player
    }

    private func disabledEscortRecordIDs() -> Set<Int> {
        host?.scene.disabledEscortRecordIDs() ?? []
    }

    /// Saves only at the original's points unless `frequentAutosave`, which also records position and heading.
    private func saveGame(reason: AppModel.SaveReason) {
        if model.settings.enhancements.frequentAutosave, let ship = host?.scene.playerShip {
            model.pilot.state.shipPositionX = ship.position.x
            model.pilot.state.shipPositionY = ship.position.y
            model.pilot.state.shipHeading = ship.angle
        } else {
            // The original saves no position; reload is at the last launch stellar, random heading (UI-01).
            model.pilot.state.shipPositionX = nil
            model.pilot.state.shipPositionY = nil
            model.pilot.state.shipHeading = nil
        }
        recordMunitions()
        host?.scene.persistOutgoingDefenseState()   // AI-15 garrisons touched this visit
        model.autosave(reason: reason)
    }

    /// Fold in only the flying ship (UI-02). Docked, the scene holds stale landing counts and would undo purchases; landing passes `atTouchdown`.
    private func recordMunitions(atTouchdown: Bool = false) {
        guard atTouchdown || landedSpobID == nil else { return }
        guard let ship = host?.scene.playerShip, ship.isAlive, let game = host?.game else { return }
        Munitions.record(ship, into: &model.pilot.state, game: game)
    }

    private func syncCombatStanding() {
        guard let scene = host?.scene else { return }
        let persist = scene.persistSharedEncounter
        let reputation = scene.consumeReputationDelta()
        let crimes = scene.consumeCrimeEvents()
        let delta = scene.consumeCombatRatingDelta()
        // EC-02: a visitor whose shared fight doesn't persist drains deltas without writing them.
        if persist {
            model.pilot.state.applyReputationDelta(reputation)
            if let game = model.data.game {
                for crime in crimes {
                    model.pilot.state.revokeRanks(forCrime: crime.kind, against: crime.victim, game: game)
                }
            }
            if delta != 0 {
                model.pilot.state.combatRating = CombatRatingRule.fold(model.pilot.state.combatRating, adding: delta)
                scene.syncPlayerCombatRating(model.pilot.state.combatRating)
            }
        }
        let armor = scene.liveStellarStrength
        if !armor.isEmpty {
            var left = model.pilot.state.stellarStrengthLeft ?? [:]
            for (id, value) in armor where !model.pilot.state.isStellarDestroyed(id) && value >= 0 {
                left[id] = value
            }
            model.pilot.state.stellarStrengthLeft = left
        }
    }

    /// The scene swaps the world at the flash peak; `commit` runs there and is what advances the model.
    @discardableResult
    private func attemptJump() -> Bool {
        guard let host, !host.scene.isJumping else { return false }
        let hops = nav.nextJumpHopCount
        guard hops > 0, nav.canAfford(hops: hops) else { return false }
        // No-jump zone (1000 px, outfit-adjustable). Returns true so `J` doesn't reopen the map over the message.
        if let galaxy = host.galaxy {
            host.scene.hyperspaceNoJumpRadius = model.pilot.hyperspaceNoJumpRadius(galaxy: galaxy)
        }
        guard host.scene.canEnterHyperspace() else { nav.showingMap = false; return true }
        let destID = nav.route[hops - 1]
        // Toward the first hop, even on a multi-jump (A9).
        let outbound = outboundHeading(from: nav.currentSystemID, to: nav.route[0])
        let fastJump = host.galaxy.map { model.pilot.hasInstantJump(galaxy: $0) } ?? false
        let speed = host.galaxy.map { model.pilot.jumpSpeedFactor(galaxy: $0) } ?? 1
        nav.showingMap = false
        host.scene.beginJump(to: destID, outboundHeading: outbound, instant: fastJump, speed: speed) {
            // One jump's fuel however many hops (FL-06).
            hostSystemID = destID                              // set first: keeps onChange from also rebuilding the host
            // Days = max over this hull (with ModType 22) and attached escorts (FL-05).
            let days = max(host.galaxy.map { PilotEconomy.travelDays(model.pilot.state, galaxy: $0) } ?? 1,
                           host.scene.attachedShipsTravelDays())
            let passedThrough = Array(nav.route.prefix(max(0, hops - 1)))
            _ = nav.commitArrival(at: destID, hops: hops)
            model.pilot.state.fuel = host.scene.playerShip?.fuel
            // OS-14.
            storyArrival(in: destID, via: passedThrough)
            advanceGameDays(days)
            payEscorts(periods: days)                          // one period per travel day (EC-20)
            runMissionFlightPass()                             // a deadline that ran out fails now
            model.pilot.save()
            saveGame(reason: .jump)                            // `frequentAutosave` only (UI-01)
        }
        return true
    }

    /// World radians, 0 = up (`atan2(x, y)`). Map is +y down, world +y up.
    private func outboundHeading(from: Int, to: Int) -> Double {
        guard let g = model.data.game, let a = g.system(from), let b = g.system(to),
              a.x != b.x || a.y != b.y else { return 0 }
        return atan2(Double(b.x - a.x), Double(-(b.y - a.y)))
    }

    /// Capped to a window fraction so height scaling can't consume a portrait screen. Shared by `sceneLayer` and the HUD.
    private static func sidebarWidth(in size: CGSize, style: AuthenticHUDStyle?) -> CGFloat {
        guard let style, style.nativeSize.height > 0 else { return 0 }
        let scale = size.height / style.nativeSize.height
        let natural = style.nativeSize.width * scale
        return min(natural, size.width * 0.35)
    }

    /// Modern mode reserves no sidebar but `GameHUDView` still occupies the top-right.
    private func touchRightInset(_ host: GameHost, in size: CGSize) -> CGFloat {
        if let style = activeHUDStyle(host) {
            return Self.sidebarWidth(in: size, style: style)
        }
        return GameHUDView.reservedRightWidth(largerHUD: model.settings.largerHUD, viewportHeight: size.height)
    }

    /// `band` is the lowest points in safe-area space; zero without the touch cockpit.
    private func touchClusterInsets(_ host: GameHost, in size: CGSize,
                                    band: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        #if os(iOS)
        guard flightControlsVisible, band > 0 else { return (0, 0) }
        let right = touchRightInset(host, in: size)
        let area = CGSize(width: max(0, size.width - right), height: size.height)
        return model.touchLayout.bottomBandInsets(area: area, metric: TouchMetrics(size).s, band: band,
                                                  tapToFly: model.settings.controlScheme == .tapToTurn)
        #else
        return (0, 0)
        #endif
    }

    private func activeHUDStyle(_ host: GameHost) -> AuthenticHUDStyle? {
        model.settings.modernHUD ? nil : host.hudStyle
    }

    private var live3DOn: Bool {
        model.settings.hdGraphics && model.settings.hullPresentation == .live
    }

    private var chaseOverscan: CGSize {
        guard model.settings.cameraView.effective(live3D: live3DOn) == .chase else { return CGSize(width: 1, height: 1) }
        return CameraTilt(angle: model.settings.chaseTilt * .pi / 180).overscan
    }

    @ViewBuilder
    private func sceneLayer(_ host: GameHost) -> some View {
        GeometryReader { geo in
            let sidebarWidth = Self.sidebarWidth(in: geo.size, style: activeHUDStyle(host))
            let playWidth = max(0, geo.size.width - sidebarWidth)
            // Targeting is handled in `GameScene`; SwiftUI gestures on `SpriteView` are unreliable. Chase camera draws oversized and clips.
            let overscan = chaseOverscan
            SpriteView(scene: host.scene,
                       preferredFramesPerSecond: model.settings.frameRateCap.fps ?? 120,
                       options: [.ignoresSiblingOrder],
                       debugOptions: model.settings.showFPS ? [.showsFPS, .showsNodeCount] : [])
                .frame(width: playWidth * overscan.width, height: geo.size.height * overscan.height)
                .frame(width: playWidth, height: geo.size.height)
                .clipped()
                .position(x: playWidth / 2, y: geo.size.height / 2)
                // `SpriteView` doesn't re-present a new `scene:`; without this id the old scene keeps ticking with the old `InputController` after departure.
                .id(ObjectIdentifier(host.scene))
        }
        .ignoresSafeArea()
        .focusable()
        .focusEffectDisabled()
        .onAppear { wirePadController(host) }
        .onChange(of: ObjectIdentifier(host.scene)) { wirePadController(host) }
        .onChange(of: model.padBindings) { wirePadController(host) }
        .onChange(of: model.actionWheels) { wirePadController(host) }
        #if os(macOS)
        // macOS uses an AppKit key monitor: it sees bare modifiers and consumes keys.
        // Don't also apply `.onKeyPress`: both would fire and discrete toggles would cancel out.
        .background(FlightKeyboardMonitor(input: host.input, bindings: model.bindings,
                                          isActive: { flightControlsVisible },
                                          onDiscrete: handleDiscrete,
                                          onRawKey: escortGroupKey))
        #else
        .modifier(KeyboardControls(input: host.input, bindings: model.bindings,
                                   onDiscrete: handleDiscrete,
                                   onRawKey: escortGroupKey))
        #endif
    }

    private func wirePadController(_ host: GameHost) {
        host.controller.bindings = model.padBindings
        host.controller.wheels = model.actionWheels
        host.controller.onDiscrete = handleDiscrete
        host.controller.isActive = { flightControlsVisible }
        CursorTargets.shared.suppressed = flightControlsVisible
    }

    private var sceneFreezingOverlayOpen: Bool {
        landedSpobID == nil
            && (boardManifest != nil || showMissionsPanel || showPilotInfoPanel
                || showStoryGuide || flightMissionServices.storyText != nil
                || (actionWheel.openWheel != nil && model.settings.pauseOnActionWheel))
    }

    private var flightControlsVisible: Bool {
        landedSpobID == nil && !nav.showingMap && !showMenu && hailDialogState == nil
            && !showMissionsPanel && !showPilotInfoPanel && !showEscortsPanel
            && !showShipInfoPanel && boardManifest == nil && !console.isPresented
    }

    private func applyControlScheme() {
        host?.scene.tapToFlyEnabled = (model.settings.controlScheme == .tapToTurn)
    }

    /// Capture the id now: the alert clears `landConfirmID` before its action runs.
    private var landConfirmButtons: [NovaAlertButton] {
        guard let id = landConfirmID else { return [] }
        return [NovaAlertButton(title: "Land") { landConfirmID = nil; landedSpobID = id },
                .cancel { landConfirmID = nil }]
    }

    /// snd 151 (0x00497eb0). Use as Escort only under the wing cap.
    private var captureChoiceButtons: [NovaAlertButton] {
        guard let cap = pendingCaptureChoice else { return [] }
        var buttons = [NovaAlertButton(title: "Use As My Ship") {
            model.audio.play(.beep2); openCaptureNamePrompt(cap)
        }]
        if model.pilot.canAddEscort() {
            buttons.append(NovaAlertButton(title: "Use As Escort") {
                model.audio.play(.beep2); recruitCapturedShipAsEscort(cap)
            })
        }
        return buttons
    }

    @ViewBuilder private var mobilePanels: some View {
        if showMissionsPanel, let graphics = model.uiGraphics, let game = model.data.game {
            MissionInfoView(graphics: graphics, game: game, pilot: model.pilot,
                            onClose: { showMissionsPanel = false })
                .transition(.opacity)
        }
        if showPilotInfoPanel, let graphics = model.uiGraphics {
            ZStack {
                Color.black.opacity(0.5).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { showPilotInfoPanel = false }
                PlayerInfoView(graphics: graphics, pilot: model.pilot,
                               shipFigures: playerInfoFigures(),
                               onJettison: { jettisonHold() },
                               onDone: { showPilotInfoPanel = false },
                               closeToken: model.bindings.token(for: .playerInfo))
                    .transition(.opacity)
            }
            .cursorCancel { showPilotInfoPanel = false }
            .cursorModal()
        }
        if showEscortsPanel, let scene = host?.scene {
            let _ = escortRefresh   // re-read the roster after each order
            ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { showEscortsPanel = false }
            EscortsView(graphics: model.uiGraphics,
                        escorts: scene.escortRoster(),
                        records: model.pilot.state.escortWing,
                        game: model.data.game,
                        currentOrder: scene.escortOrder,
                        onCommand: { scene.commandEscorts($0); escortRefresh += 1 },
                        onGroupCommand: { category, command in
                            scene.commandEscortGroup(category: category, command: command)
                            escortRefresh += 1
                        },
                        strings: model.data.game?.stringList(2002),
                        onRelease: { releaseEscort($0) },
                        pilot: model.pilot.state,
                        onUpgrade: { upgradeEscort($0) },
                        onCancelUpgrade: { cancelEscortUpgrade($0) },
                        onSell: { sellEscort($0) },
                        onCancelSale: { cancelEscortSale($0) },
                        onClose: { showEscortsPanel = false })
                .shrinkToFitViewport()
                .transition(.opacity)
            }
            .cursorCancel { showEscortsPanel = false }
            .cursorModal()
        }
        if showShipInfoPanel, let graphics = model.uiGraphics, let game = model.data.game {
            let shipID = host?.hud.targetShipTypeID ?? model.pilot.state.shipType
            ZStack {
                Color.black.opacity(0.5).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { showShipInfoPanel = false }
                ShipInfoView(graphics: graphics, ship: game.ship(shipID),
                             onDone: { showShipInfoPanel = false })
                    .transition(.opacity)
            }
            .cursorCancel { showShipInfoPanel = false }
            .cursorModal()
        }
        if let m = boardManifest, let scene = host?.scene {
            let _ = boardRefresh   // re-read after taking loot
            PlunderView(
                graphics: host?.graphics,
                targetName: m.name,
                cargoLines: m.cargo.map { PlunderLine(label: commodityLabel($0.commodity),
                                                      amount: "\($0.tons)") },
                creditsAboard: m.credits,
                ammoAboard: scene.ammoAboard(m.shipID, freeMass: plunderFreeMass),
                energyAboard: Int(scene.fuelAboard(m.shipID).rounded()),
                captureChance: m.captureChance,
                onTakeCargo: { plunderPress(scene, m.shipID) { plunderTakeCargo(scene, shipID: m.shipID) } },
                onTakeCredits: { plunderPress(scene, m.shipID) { plunderTakeCredits(scene, shipID: m.shipID) } },
                onTakeAmmo: { plunderPress(scene, m.shipID) { plunderTakeAmmo(scene, shipID: m.shipID) } },
                onTakeEnergy: { plunderPress(scene, m.shipID) { plunderTakeFuel(scene, shipID: m.shipID) } },
                onCaptureShip: { plunderPress(scene, m.shipID) { plunderCapture(scene, shipID: m.shipID) } },
                onRefused: { model.audio.play(.beep4) },
                onDismiss: {
                    // EC-18; Abort sounds snd 152.
                    model.audio.play(.beep3)
                    scene.finishBoardingWithoutCapture(m.shipID)
                    plunderPanic = nil
                    boardManifest = nil
                })
                .transition(.opacity)
        }
    }

    private func commodityLabel(_ id: Int) -> String {
        if let c = Commodity(rawValue: id) { return host?.game?.commodityName(c) ?? "Cargo" }
        return "Cargo"
    }

    private func refreshBoard(_ scene: GameScene, shipID: Int) {
        boardManifest = scene.boardManifest(shipID)
        boardRefresh += 1
    }

    /// Bomb fuse (OS-08): `rand(100)` counting 30 Hz ticks to 300 (0x0044b3d4). ModType 47 is lethal; 50 ejects units,
    /// plays spöb effect `ModVal − 128`, deals armor `armor + rand(armor × 0.5 + 1)`. Reseeded by 0x0046d4b0.
    private func recomputeBombFuse() {
        guard let game = host?.game ?? model.data.game else { return }
        HazardOutfits.recompute(fuse: &bombFuse, pilot: model.pilot.state, game: game)
    }

    private func checkHazardOutfits(_ host: GameHost) {
        guard let game = host.game else { return }
        switch HazardOutfits.tick(fuse: &bombFuse, pilot: &model.pilot.state, ship: host.scene.playerShip, game: game) {
        case .none:
            break
        case let .detonated(line, outfitID):
            host.hud.post(line)
            Log.scene.notice("Bomb outfit \(outfitID, privacy: .public) detonated")
        case let .nonlethal(outfitID, boomID, line):
            host.hud.post(line, rawCalls: 400)   // "Your <outfit> has exploded!" (#39-41), 0x190 raw calls
            host.scene.triggerPlayerOutfitExplosion(radius: 24, boomID: boomID)
            Log.scene.notice("Nonlethal bomb outfit \(outfitID, privacy: .public) went off")
        }
    }

    /// `hud.*` are manually synced caches of `PlayerState`.
    private func syncHUDFromPilotState() {
        guard let host, let galaxy = host.galaxy, let game = host.game else { return }
        recomputeBombFuse()   // OS-08: a purchase/sale recomputes derived state
        let state = model.pilot.state
        host.hud.credits = state.credits
        let res = game.ship(state.shipType)
        host.hud.shipName = state.shipName.isEmpty ? (res?.displayName ?? "") : state.shipName
        guard let lo = PilotEconomy.loadout(state, galaxy: galaxy) else { return }
        let fuel = state.fuel.map { min($0, lo.maxFuel) } ?? lo.maxFuel
        let shield = state.shield.map { min($0, lo.maxShield) } ?? lo.maxShield
        let armor = state.armor.map { min($0, lo.maxArmor) } ?? lo.maxArmor
        host.scene.syncLiveHUDStats(fuel: fuel, maxFuel: lo.maxFuel,
                                    shield: shield, maxShield: lo.maxShield,
                                    armor: armor, maxArmor: lo.maxArmor)
        host.hud.cargoCapacity = PilotEconomy.cargoCapacity(state, galaxy: galaxy)   // the fleet's, for Free (0x004612c0)
        host.hud.cargoUsed = state.usedCargoSpace
        host.hud.maxSpeed = lo.speed
    }

    /// After a loot action the hulk may blow (`rand(100) ≤ panic`, STR# 2002 #113).
    private func plunderPress(_ scene: GameScene, _ shipID: Int, _ action: () -> Void) {
        // snd 152 (0x00482940).
        model.audio.play(.beep3)
        if var panic = plunderPanic {
            let blows = panic.rollsSelfDestruct(rand: { Int.random(in: 0..<$0) })
            plunderPanic = panic
            if blows {
                hulkSelfDestructs(scene, shipID)
                return
            }
        }
        action()
    }

    private func hulkSelfDestructs(_ scene: GameScene, _ shipID: Int) {
        scene.selfDestructHulk(shipID)
        host?.hud.post(host?.game?.stringList(2002)?.string(at: 113) ?? "The ship self-destructs!")
        plunderPanic = nil
        boardManifest = nil
    }

    private func plunderTakeCredits(_ scene: GameScene, shipID: Int) {
        let credits = scene.plunderCredits(shipID)
        guard credits > 0 else { return }
        plunderPanic?.looted(.credits)
        model.pilot.state.credits += credits
        model.pilot.save()
        host?.hud.credits = model.pilot.state.credits
        // #116 #33 #108 (0x00482940).
        if let game = host?.game { host?.hud.post(OriginalText(game: game).plunderedCredits) }
        refreshBoard(scene, shipID: shipID)
    }

    /// EC-18 (0x00482940): STR# 2002 #115/#391/#108, or #114 if nothing fits.
    private func plunderTakeCargo(_ scene: GameScene, shipID: Int) {
        guard let game = host?.game, let galaxy = host?.galaxy else { return }
        let room = PilotEconomy.cargoFree(model.pilot.state, galaxy: galaxy)
        let offered = scene.boardingManifest(shipID)?.cargo.first
        let taken = scene.plunderCargo(shipID, room: room)
        guard offered != nil else { return }
        plunderPanic?.looted(.cargo)
        let text = OriginalText(game: game)
        guard let (commodity, tons) = taken.first else {
            host?.hud.post(text.plunderCargoNoRoom)
            refreshBoard(scene, shipID: shipID)
            return
        }
        model.pilot.state.cargo[commodity, default: 0] += tons
        model.pilot.save()
        let name = Commodity(rawValue: commodity).map { game.commodityName($0) } ?? ""
        host?.hud.post(text.plunderedCargo(tons: tons, name: name))
        refreshBoard(scene, shipID: shipID)
    }

    private func plunderTakeFuel(_ scene: GameScene, shipID: Int) {
        let took = scene.plunderFuel(shipID)
        guard let game = host?.game else { return }
        let text = OriginalText(game: game)
        // 0x00482940 slot 6: #6 nothing fits, #5 tank short, #4 full.
        guard took >= 1 else {
            host?.hud.post(text.plunderedEnergy(tookAny: false, tankFull: false))
            refreshBoard(scene, shipID: shipID)
            return
        }
        plunderPanic?.looted(.fuel)
        model.pilot.state.fuel = scene.playerShip?.fuel
        model.pilot.save()
        let full = (scene.playerShip.map { $0.fuel >= $0.maxFuel }) ?? false
        host?.hud.post(text.plunderedEnergy(tookAny: true, tankFull: full))
        refreshBoard(scene, shipID: shipID)
    }

    private var plunderFreeMass: Int {
        guard let galaxy = host?.galaxy else { return .max }
        return model.pilot.freeMass(galaxy: galaxy)
    }

    private func plunderTakeAmmo(_ scene: GameScene, shipID: Int) {
        // Name the ammo outfit before the take; an emptied bank no longer qualifies.
        let ammoOutfit = scene.plunderAmmoOutfit(shipID)
        let rounds = scene.plunderAmmo(shipID, freeMass: plunderFreeMass)
        guard let game = host?.game else { return }
        let text = OriginalText(game: game)
        guard rounds > 0, let ammoOutfit else {
            host?.hud.post(text.misc(117))   // "You couldn't store any of the ammo…"
            refreshBoard(scene, shipID: shipID)
            return
        }
        plunderPanic?.looted(.ammo)
        host?.hud.post(text.plunderedAmmo(rounds: rounds, singular: ammoOutfit.lowercaseDisplayName,
                                          plural: ammoOutfit.lowercasePluralDisplayName))
        refreshBoard(scene, shipID: shipID)
    }

    private func grantBoardingLoot(_ m: World.BoardingManifest) {
        guard let scene = host?.scene else { return }
        let loot = scene.plunderOutfits(m.shipID)
        guard !loot.isEmpty else { return }
        for oid in loot { model.pilot.state.grantOutfit(oid) }
        model.pilot.save()
        // #106 / #108 (0x00482940): one outfit type per boarding.
        if let game = host?.game, let first = loot.first, let outfit = game.outfit(first) {
            host?.hud.post(OriginalText(game: game).retrievedOutfit(
                count: loot.filter { $0 == first }.count,
                singular: outfit.lowercaseDisplayName, plural: outfit.lowercasePluralDisplayName))
        }
    }

    private func presentPersMissionOffer(_ personID: Int, missionID: Int?, engine: StoryEngine, game: NovaGame) {
        guard let missionID, let mission = game.mission(missionID) else { return }
        flightMissionEngine = engine
        flightMissionPersonID = personID
        if !engine.present(mission) {
            model.pilot.state = engine.player
            model.pilot.save()
            flightMissionEngine = nil
            flightMissionPersonID = nil
            host?.scene.finishPersOffer(accepted: true)
        } else {
            model.audio.play(.beep5)   // Ship_HandlePlayerTargetActionCommand 0x00454910: the offer sounds snd 154
        }
    }

    private func acceptFlightMissionOffer(_ offer: MissionOffer) {
        guard let engine = flightMissionEngine else { return }
        host?.scene.finishPersOffer(accepted: engine.accept(offer.mission.id))
        model.pilot.state = engine.player
        if let pid = flightMissionPersonID, let pers = host?.game?.pers(pid) {
            // Flags 0x0100; reuses the defeated-pêrs gate.
            if pers.deactivateAfterMission {
                model.pilot.state.recordPersDefeated(pid)
            }
            if pers.leaveAfterMission {
                host?.scene.sendPersonDeparting(personID: pid)
            }
            // Flags 0x0040, one-ship missions (AI-39).
            if pers.replacedByMissionShip, offer.mission.shipCount == 1, offer.mission.shipDude >= 128,
               let am = engine.player.activeMission(offer.mission.id) {
                let hull = host?.scene.replacePersWithMissionShip(personID: pid, mission: offer.mission,
                                                                  name: engine.missionShipName(am, offer.mission),
                                                                  subtitle: engine.missionShipSubtitle(am, offer.mission))
                // Under Flags 0x0800 the replacement's hull becomes the slot's locked hull (0x0041cf40).
                if let hull, offer.mission.flags1 & 0x0800 != 0,
                   let i = model.pilot.state.activeMissions.firstIndex(where: { $0.missionID == offer.mission.id }) {
                    model.pilot.state.activeMissions[i].lockedShipType = hull
                }
            }
        }
        model.pilot.save()
        flightMissionServices.pendingOffer = nil
        flightMissionEngine = nil
        flightMissionPersonID = nil
    }

    private func declineFlightMissionOffer(_ offer: MissionOffer) {
        guard let engine = flightMissionEngine else { return }
        engine.decline(offer.mission.id)
        host?.scene.finishPersOffer(accepted: false)
        model.pilot.state = engine.player
        model.pilot.save()
        flightMissionServices.pendingOffer = nil
        flightMissionEngine = nil
        flightMissionPersonID = nil
    }

    private func storylineTag(for missionID: Int, game: NovaGame?) -> MissionStorylineTag? {
        guard model.settings.showMissionStorylineTags, game != nil else { return nil }
        return model.data.storylineTags[missionID]
    }

    private func openStoryline(_ key: String) {
        storyGuideFocusKey = key
        showStoryGuide = true
    }

    private func plunderCapture(_ scene: GameScene, shipID: Int) {
        let capturedPers = scene.personID(forEntity: shipID)
        guard let cap = scene.attemptCapture(shipID) else {
            host?.hud.post(host?.game?.stringList(2002)?.string(at: 125) ?? "Capture attempt failed.")
            refreshBoard(scene, shipID: shipID)
            return
        }
        // One capture in ten scuttles the ship.
        if scene.rollCaptureScuttle() {
            hulkSelfDestructs(scene, shipID)
            return
        }
        guard model.pilot.canAddEscort() else {
            host?.hud.post(host?.game?.stringList(2002)?.string(at: 124) ?? "You can't command any more escorts.")
            refreshBoard(scene, shipID: shipID)
            return
        }
        plunderPanic = nil
        boardManifest = nil
        // UI-17 (0x00423fa0).
        if let pid = capturedPers {
            model.pilot.state.recordPersDefeated(pid)
        }
        if scene.playerHullCrew < 1 {
            recruitCapturedShipAsEscort(cap)
        } else {
            pendingCaptureChoice = cap
        }
    }

    private func recruitCapturedShipAsEscort(_ cap: (entityID: Int, shipType: Int, name: String)) {
        guard let scene = host?.scene else { return }
        scene.recruitCapturedEscort(cap.entityID)
        let name = cap.name.isEmpty ? (model.data.game?.ship(cap.shipType)?.name ?? "Escort") : cap.name
        let record = model.pilot.state.registerEscort(shipType: cap.shipType, name: name, origin: .captured)
        scene.tagEscort(entityID: cap.entityID, recordID: record.id)
        applyOnCapture(shipType: cap.shipType)
        model.pilot.save()
        if let game = host?.game { host?.hud.post(OriginalText(game: game).capturedAsEscortLine) }   // #123
        pendingCaptureChoice = nil
    }

    /// Default name is class name plus three digits 1-9 (0x00482940).
    private func openCaptureNamePrompt(_ cap: (entityID: Int, shipType: Int, name: String)) {
        let cls = model.data.game?.ship(cap.shipType)?.name ?? cap.name
        let digits = host?.scene.rollCaptureNameDigits() ?? "111"
        pendingCaptureChoice = nil
        captureNameCap = cap
        captureNamePrompt = (cap, String("\(cls) \(digits)".prefix(63)))
    }

    private func takeCommandOfCapturedShip(_ cap: (entityID: Int, shipType: Int, name: String), name: String? = nil) {
        guard let game = model.data.game else { return }
        // 0x00423fa0: player takes the prize's pose and cargo; the old hull becomes an escort.
        recordMunitions()
        let live = host?.scene.playerShip
        let oldPosition = live?.position
        let oldVelocity = live?.velocity
        let oldAngle = live?.angle
        let prize = host?.scene.capturedHullState(cap.entityID)
        let oldType = model.pilot.state.shipType
        _ = PilotEconomy.takeCommandOfCapturedHull(&model.pilot.state, hull: cap.shipType, game: game,
                                                   prizeCargo: prize?.cargo)
        host?.hud.post(game.stringList(2002)?.string(at: 304)
                       ?? "You retained your old ship as an escort.")
        if let name, !name.isEmpty { model.pilot.state.shipName = name }
        model.pilot.save()
        pendingCaptureChoice = nil
        rebuildFlightHost(reason: "captured-ship command swap")
        if let ship = host?.scene.playerShip, let prize {
            ship.position = prize.position
            ship.velocity = prize.velocity
            ship.angle = prize.angle
        }
        if let escort = model.pilot.state.escortWing.last(where: { $0.shipType == oldType && $0.origin == .captured }),
           let oldPosition, let hull = host?.scene.liveEscort(recordID: escort.id) {
            hull.position = oldPosition
            if let oldVelocity { hull.velocity = oldVelocity }
            if let oldAngle { hull.angle = oldAngle }
        }
    }

    private func applyOnCapture(shipType: Int) {
        guard let game = model.data.game, let onCapture = game.ship(shipType)?.onCapture,
              !onCapture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state)
        engine.apply(set: onCapture,
                     source: "shïp \(shipType) \"\(game.ship(shipType)?.name ?? "")\" OnCapture")
        model.pilot.state = engine.player
    }

    /// 0x004853a0 (EC-22): takes its cargo share (EC-21) and stays in system as an ordinary NPC.
    private func releaseEscort(_ recordID: Int) {
        if let rec = model.pilot.state.escort(id: recordID), let game = model.data.game {
            transferCargoToEscort(holds: game.ship(rec.shipType)?.cargoSpace ?? 0, game: game)
        }
        _ = model.pilot.state.removeEscort(id: recordID)
        model.pilot.save()
        host?.scene.releaseEscort(recordID: recordID)
        escortRefresh += 1
    }

    @discardableResult
    private func transferCargoToEscort(holds: Int, game: NovaGame) -> [Int: Int] {
        let missionCargo = StoryEngine(game: game, player: model.pilot.state).carriedMissionCargo()
        return PilotEconomy.transferCargoToEscort(&model.pilot.state, recipientHolds: holds,
                                                 missionCargo: missionCargo, galaxy: Galaxy(game: game))
    }

    /// EC-22; STR# 2002 #292.
    private func upgradeEscort(_ recordID: Int) {
        guard let game = model.data.game else { return }
        if model.pilot.requestEscortUpgrade(recordID: recordID, game: game) != nil { escortRefresh += 1 }
    }

    private func cancelEscortUpgrade(_ recordID: Int) {
        model.pilot.cancelEscortUpgrade(recordID: recordID)
        escortRefresh += 1
    }

    /// EC-22; STR# 2002 #295.
    private func sellEscort(_ recordID: Int) {
        if model.pilot.requestEscortSale(recordID: recordID) { escortRefresh += 1 }
    }

    private func cancelEscortSale(_ recordID: Int) {
        model.pilot.cancelEscortSale(recordID: recordID)
        escortRefresh += 1
    }

    private func openMobilePanel(_ panel: MobilePanel) {
        switch panel {
        case .missions:  showMissionsPanel = true
        case .pilotInfo:
            // Sync first: standing otherwise flows only at landing, jump or the 3-minute heartbeat.
            syncCombatStanding()
            showPilotInfoPanel = true
        }
    }

    /// UI-13: original per-tick units.
    private func playerInfoFigures() -> PlayerInfoPages.ShipFigures? {
        guard let scene = host?.scene, let p = scene.playerShip, let speed = scene.playerEffectiveMaxSpeed else { return nil }
        let ticks = OriginalClock.ticksPerSecond
        return PlayerInfoPages.ShipFigures(
            turnDegPerTick: p.stats.playerTurnDegPerTick,
            thrustPerTick2: p.stats.acceleration / (ticks * ticks),
            maxSpeedPerTick: speed / ticks,
            shield: p.shield, maxShield: p.maxShield,
            armor: p.armor, maxArmor: p.maxArmor,
            destroyed: !p.isAlive, fuel: p.fuel)
    }

    /// 0x0041f330 jettison-all (UI-13): STR# 2002 #289. Docked, nothing shows.
    private func jettisonHold() {
        guard let game = model.data.game else { return }
        let docked = landedSpobID != nil
        let fleet = host?.galaxy.map { PilotEconomy.cargoCapacity(model.pilot.state, galaxy: $0) } ?? 0
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        let thrown = engine.jettisonCargo(docked: docked)
        model.pilot.state = engine.player
        model.pilot.save()
        host?.scene.playerShip?.cargo = model.pilot.state.cargo
        guard !docked, thrown.total > 0 else { return }
        host?.scene.spawnJettisonPods(total: thrown.total, ordinaryTotal: thrown.ordinaryTotal, fleetCapacity: fleet)
        if !thrown.missionFailedShown { host?.hud.post(game.stringList(2002)?.string(at: 289) ?? "") }
    }

    private func handleDiscrete(_ action: GameAction) {
        if host?.scene.isJumping == true {
            switch action { case .land, .hyperjump: return; default: break }
        }
        // With the map open, Tab / Backslash cycle the adjacent destination (0x004a74f0 / 0x004a7710; Shift reverses).
        if nav.showingMap, gateMapOrigin == nil, landedSpobID == nil {
            switch action {
            case .cycleHyperspaceLink, .targetNext, .targetPrevious:
                if nav.cycleHyperspaceLink(forward: action != .targetPrevious) { model.audio.play(.beep3) }
                return
            default: break
            }
        }
        switch action {
        case .land:
            guard landedSpobID == nil, gateMapOrigin == nil, let scene = host?.scene else { break }
            scene.selectNearestLandableIfNoneSelected()
            if model.settings.autoLanding {
                if scene.isAutoLanding { scene.cancelAutoLand() }
                else if scene.beginAutoLandOnSelected() { /* autopilot engaged */ }
                else if let id = scene.attemptLand() { requestLanding(id) }
            } else if model.settings.enhancements.forgivingLanding {
                if let id = scene.attemptLand() { requestLanding(id) }
            } else {
                pressLand(scene)
            }
        case .openMenu, .pauseGame:
            if landedSpobID != nil { return }
            if gateMapOrigin != nil { gateMapOrigin = nil; return }
            if nav.showingMap { nav.showingMap = false }
            else if sidebarEnabled { showMenu.toggle() }
            else {
                saveGame(reason: .manual)
                model.returnToMainMenu()
            }
        case .galaxyMap:
            nav.autoRoutePlotting = model.settings.enhancements.autoRoutePlotting
            nav.showingMap.toggle()
            // snd 152 open, snd 150 close (0x0044b120).
            model.audio.play(nav.showingMap ? .beep3 : .beep1)
        case .hyperjump:
            // STR# 2002 #29 no course, #10 no fuel. `autoRoutePlotting` opens the map instead.
            if !attemptJump() {
                if model.settings.enhancements.autoRoutePlotting {
                    nav.showingMap = true
                } else if let game = model.data.game {
                    let text = OriginalText(game: game)
                    model.audio.play(.beep4)   // 0x0044b120: the refused jump sounds snd 153
                    host?.hud.post(text.misc(nav.nextJumpHopCount > 0 ? 10 : 29))
                }
            }
        case .targetNearest:
            host?.scene.selectNearestTarget()
        case .nearestHostile:
            host?.scene.selectNearestHostile()
        case .targetNext:
            host?.scene.cycleTarget()
        case .targetPrevious:
            host?.scene.cycleTarget(reverse: true)
        case .targetEscortNext:
            host?.scene.cycleTarget(squad: true)
        case .clearTarget:
            model.audio.play(.beep1)   // 0x0044b120: N sounds snd 150
            if model.settings.enhancements.modernKeyBindings {
                host?.scene.clearTarget()
            } else {
                // Original N clears the travel selection (Alt-N the ship target).
                host?.scene.clearTravelSelection()
                nav.disarmJump()
            }
        case .clearShipTarget:
            host?.scene.clearShipTarget()
        case .selectNav1, .selectNav2, .selectNav3, .selectNav4:
            let index = [GameAction.selectNav1, .selectNav2, .selectNav3, .selectNav4].firstIndex(of: action) ?? 0
            host?.scene.selectNavStellar(index: index)
        case .routeMapZoomOut, .routeMapZoomIn:
            // ×4/3 out to 2.0, ×0.75 in to 0.5.
            guard let shown = routeMapShownAt, Date().timeIntervalSince(shown) * 60 <= 500 else { return }
            if action == .routeMapZoomOut, routeMapUnitsPerPixel <= 2.0 { routeMapUnitsPerPixel *= 4.0 / 3 }
            else if action == .routeMapZoomIn, routeMapUnitsPerPixel > 0.5 { routeMapUnitsPerPixel *= 0.75 }
            else { return }
            routeMapShownAt = Date()
            model.audio.play(.beep1)   // 0x0044b120, snd 150
        case .cycleCameraView:
            let views = CameraView.available(live3D: live3DOn)
            let current = model.settings.cameraView.effective(live3D: live3DOn)
            let next = views[((views.firstIndex(of: current) ?? 0) + 1) % views.count]
            model.settings.cameraView = next
            model.commitSettings()   // silent: the original has no camera views, so no status line
        case .cameraZoomIn, .cameraZoomOut:
            let z = model.settings.cameraZoom * (action == .cameraZoomIn ? 1 / 1.15 : 1.15)
            model.settings.cameraZoom = min(2.5, max(0.5, z))
            model.commitSettings()
        case .cycleHyperspaceLink:
            if nav.cycleHyperspaceLink() {
                routeMapShownAt = Date()
                model.audio.play(.beep3)   // 0x0044b120: a link was stepped, snd 152
            }
        case .hyperspaceArm:
            host?.scene.clearTravelSelection()
            nav.selectHyperspace()
            routeMapShownAt = Date()
        case .dismissMessage:
            host?.hud.dismissMessage()
        case .playerInfo:
            // snd 153 when blocked mid-jump (0x0044b120); opens silently.
            if host?.scene.isJumping == true && !showPilotInfoPanel { model.audio.play(.beep4) }
            syncCombatStanding()
            showPilotInfoPanel.toggle()
        case .missionInfo:
            // No missions: snd 153 and STR# 2002 #354 (0x0044b120).
            if showMissionsPanel { showMissionsPanel = false }
            else if model.pilot.state.activeMissions.isEmpty {
                model.audio.play(.beep4)
                host?.hud.post(model.data.game?.stringList(2002)?.string(at: 354) ?? "")
            } else { showMissionsPanel = true }
        case .clearSecondary:
            if host?.scene.playerShip?.selectedSecondaryID != nil {
                model.audio.play(.beep3)   // 0x0044b120, snd 152
            }
            host?.scene.playerShip?.clearSecondary()
        case .hailTarget:
            hail()
        case .hailStellar:
            hail(stellar: true)
        case .selectSecondaryNext:
            host?.scene.cycleSecondaryWeapon(forward: true)
        case .selectSecondaryPrev:
            host?.scene.cycleSecondaryWeapon(forward: false)
        case .toggleCloak:
            host?.scene.togglePlayerCloak()
        case .recallFighters:
            host?.scene.recallPlayerFighters()
        case .eject:
            host?.scene.requestEject()
        // Slots 0x30-0x33: to the picked group while the Escort Commands panel is up, else all.
        case .commandEscortAggressive:
            host?.scene.escortOrder(OriginalEscortCommand.attack)
        case .commandEscortDefensive:
            host?.scene.escortOrder(OriginalEscortCommand.defend)
        case .commandEscortEvasive, .commandEscortFormation:
            host?.scene.escortOrder(OriginalEscortCommand.formation)
        case .commandEscortHold:
            host?.scene.escortOrder(OriginalEscortCommand.hold)
        case .commandEscortReturnHangar:
            host?.scene.escortOrder(OriginalEscortCommand.returnToHangar)
        case .openEscorts:
            if model.settings.enhancements.modernKeyBindings {
                showEscortsPanel = true
            } else {
                host?.scene.escortPanelPressE()
            }
        case .shipInfo:
            showShipInfoPanel = true   // port-only card, silent
        case .board:
            if let m = host?.scene.attemptBoard() {
                boardManifest = m
                plunderPanic = World.PlunderPanic(rand: { Int.random(in: 0..<$0) })
                grantBoardingLoot(m)   // përs ItemClass loot is handed over on boarding
            }
        default:
            break
        }
    }

    private var touchEscortPanel: Bool {
        #if os(iOS) || os(tvOS)
        true
        #else
        false
        #endif
    }

    /// Keys 1-5 pick a group while the panel is up and fire no other command (0x00469ca0 / 0x00469cf0).
    private func escortGroupKey(_ token: String) -> Bool {
        guard let k = ["1", "2", "3", "4", "5"].firstIndex(of: token), let scene = host?.scene else { return false }
        return scene.escortGroupKey(k)
    }

    private func hail(stellar: Bool = false) {
        guard let scene = host?.scene, let result = scene.attemptHail(stellar: stellar) else {
            let debug = host?.scene.debugTargetState
            Log.input.debug("hail() — attemptHail() returned nil; currentTargetID=\(debug?.id?.description ?? "nil", privacy: .public) resolves=\(debug?.resolves ?? false, privacy: .public) selectedPlanetID=\(host?.scene.selectedPlanetID?.description ?? "nil", privacy: .public)")
            return
        }
        switch result {
        case let .ship(entityID, name, shipTypeID, govt, hostile):
            let isEscort = scene.isPlayerEscort(entityID)
            Log.input.debug("hail() -> ship entityID=\(entityID, privacy: .public) name=\(name, privacy: .public) isPlayerEscort=\(isEscort, privacy: .public)")
            if isEscort {
                model.audio.play(.beep5)   // NovaUi_RunEscortShipManagementWindow 0x004853a0
                showEscortsPanel = true
                return
            }
            let personID = host?.scene.personID(forEntity: entityID)
            // AI-44 (0x00454910): beep while cloaked or jumping; "No response." for disabled, Enforcer and Flags 0x0400 governments.
            let originalCheck = scene.originalHailCheck(entityID: entityID)
            switch originalCheck {
            case .beep?:
                model.audio.play(.beep4)   // Ship_HandlePlayerTargetActionCommand 0x00454910
                return
            case let .message(index)?:
                model.audio.play(.beep4)
                host?.hud.post(host?.game?.stringList(2002)?.string(at: index) ?? "")
                return
            case .escortWindow?:
                model.audio.play(.beep5)
                showEscortsPanel = true
                return
            case .open?, nil:
                break
            }
            // `gövt` Flags1 0x0400: no response, but a named pêrs is still reachable.
            if originalCheck == nil, personID == nil, govt?.cantBeHailed == true {
                model.audio.play(.beep4)
                host?.hud.post(host?.game?.stringList(2002)?.string(at: 53) ?? "")   // "No response."
                return
            }
            // Voice banks (snd 1000+) are only escort chatter (0x004311f0). Generic ships are named by `CommName`; Flags2 0x0001 govts say nothing.
            let commName = govt?.commName ?? "Independent"
            var displayName = commName
            var response: String
            if hostile {
                response = "They aren't interested in talking."
            } else if govt?.nonTalkative == true {
                response = "This is \(commName). They have nothing further to say."
            } else {
                response = "This is \(commName). Go ahead."
            }
            var customPictID: Int?
            var persCommQuote: String?
            if let pid = personID,
               let game = host?.game, let pers = game.pers(pid) {
                let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
                let disabled = host?.scene.isEntityDisabled(entityID) ?? false
                let attacking = host?.scene.isEntityAttackingPlayer(entityID) ?? false
                let enc = PersEncounter.hail(pers, player: model.pilot.state, game: game,
                                             engine: engine, disabled: disabled, attacking: attacking)
                displayName = enc.name
                customPictID = enc.hailPictID
                persCommQuote = enc.commQuote
                if originalCheck == nil, let quote = enc.commQuote ?? enc.hailQuote { response = quote }
                presentPersMissionOffer(pid, missionID: enc.offerMissionID, engine: engine, game: game)
                if pers.quoteOnce {
                    model.pilot.state.markPersQuoteShown(pid); model.pilot.save()
                }
            }
            // 0x0047fb70: STR# 2002 #195, #196, #174, #168, #166.
            let strs = host?.game?.stringList(2002)
            var classLine = (strs?.string(at: 195) ?? "Class:") + " "
            if let hull = host?.game?.ship(shipTypeID) {
                classLine += hull.name
                if !hull.subtitle.isEmpty { classLine += " (\(hull.subtitle))" }
            }
            var shipState = HailDialogState(
                kind: .ship(entityID: entityID, shipTypeID: shipTypeID),
                name: displayName, govtLabel: classLine, hostile: hostile,
                responseText: response, customPictID: customPictID)
            let statusLabel = strs?.string(at: 196) ?? "Status:"
            if scene.originalKeepsPressingPlayer(entityID: entityID) {
                shipState.statusText = statusLabel + " " + (strs?.string(at: 174) ?? "Hostile")
                shipState.statusHostile = true
            } else if let recordID = scene.escortRecordID(forEntity: entityID) {
                let hired = model.pilot.state.escort(id: recordID)?.origin == .hired
                shipState.statusText = statusLabel + " " + (hired ? (strs?.string(at: 166) ?? "Hired Escort")
                                                                  : (strs?.string(at: 168) ?? "Escort"))
            }
            // AI-42/43: one session of rolls per hail.
            shipComm = scene.openOriginalComm(entityID: entityID, playerCredits: model.pilot.state.credits,
                                              context: shipCommGreetingContext(persCommQuote: persCommQuote))
            shipPayment = nil
            pendingEscortRelease = nil
            if let session = shipComm {
                var line = shipCommLine(session.openingPrompt, session)
                if session.appendsPilotName { line += model.pilot.state.shipAddressName(game: host?.game) + "." }
                shipState.responseText = line
                if session.isPlayerEscort {
                    // STR# 150 #32.
                    shipState.assistTitle = host?.game?.stringList(150)?.string(at: 32) ?? "Release"
                } else if scene.originalKeepsPressingPlayer(entityID: entityID) {
                    // STR# 150 #25.
                    shipState.assistTitle = host?.game?.stringList(150)?.string(at: 25) ?? "Beg For Mercy"
                }
            }
            model.audio.play(.beep5)   // NovaUi_RunTargetShipCommWindow 0x0047e470 opens with snd 154
            hailDialogState = shipState
        case let .planet(spobID, name, _, landable):
            // UI-09 (0x00480030): uninhabited stellar or gate gets no window.
            guard let game = host?.game, let spob = game.spob(spobID) else { return }
            // EC-02.
            syncCombatStanding()
            var latch = bribeLatch
            guard let comm = StellarComm.open(spob: spob, system: nav.currentSystemID, state: model.pilot.state,
                                              game: game, diplomacy: host?.galaxy?.makeDiplomacy(),
                                              bribeLatch: &latch, rand: { Int.random(in: 0..<max(1, $0)) }) else {
                model.audio.play(.beep4)   // 0x00454910 / 0x00480030: no window, snd 153
                host?.hud.post(game.stringList(2002)?.string(at: 53) ?? "No response.")
                return
            }
            bribeLatch = latch
            host?.scene.noteStellarCommOpened()
            var state = HailDialogState(
                kind: .planet(spobID: spobID), name: name,
                govtLabel: StellarComm.classFragment(spob: spob, game: game), hostile: false,
                landable: landable && landingRefusalReason(spob: spob) == nil,
                responseText: comm.openingText(spob: spob, state: model.pilot.state, game: game))
            state.comm = comm
            refreshPlanetHail(&state, spob: spob, game: game)
            model.audio.play(.beep5)   // NovaUi_RunTravelDestinationInteractionWindow 0x00480030 opens with snd 154
            hailDialogState = state
        }
    }

    private func refreshPlanetHail(_ state: inout HailDialogState, spob: SpobRes, game: NovaGame) {
        guard let comm = state.comm else { return }
        let status = comm.status(spob: spob, system: nav.currentSystemID, state: model.pilot.state, game: game)
        state.statusText = status?.text
        state.statusHostile = status?.hostile ?? false
        let labels = host?.graphics
        func label(_ index: Int, _ fallback: String) -> String { labels?.buttonLabel(index, fallback: fallback) ?? fallback }
        if comm.denied {
            state.topButtonTitle = label(SpaceportLabel.offerBribe, "Offer Bribe")
        } else if model.settings.enhancements.forgivingLanding, landingRefusalReason(spob: spob) != nil {
            state.topButtonTitle = label(SpaceportLabel.requestLanding, "Request Landing")
        } else {
            state.topButtonTitle = label(SpaceportLabel.greetings, "Greetings")
        }
        if model.pilot.state.hasDominated(spob.id) {
            state.tributeTitle = label(SpaceportLabel.release, "Release")
            state.tributeEnabled = true
            state.tributeVisible = !spob.startsDominated
        } else {
            state.tributeTitle = label(SpaceportLabel.demandTribute, "Demand Tribute")
            state.tributeEnabled = true
            state.tributeVisible = true
        }
        state.landable = landingRefusalReason(spob: spob) == nil
    }

    /// EC-25.
    private func planetGreetings() {
        guard var state = hailDialogState, case let .planet(spobID) = state.kind, let comm = state.comm,
              let game = host?.game, let spob = game.spob(spobID) else { return }
        switch comm.greetings(spob: spob, state: model.pilot.state, game: game) {
        case let .reply(text):
            state.responseText = text
            hailDialogState = state
        case let .offerBribe(prompt, price):
            state.responseText = prompt
            hailDialogState = state
            planetPayment = PaymentWindow(price: price, rand: { Int.random(in: 0..<max(1, $0)) })
        }
    }

    private func pressPlanetPayment(_ press: PaymentWindow.Press) {
        guard var window = planetPayment else { return }
        switch window.press(press) {
        case .open:
            planetPayment = window
        case .paid:
            planetPayment = nil
            settlePlanetBribe(paid: true, price: window.price)
        case .refused:
            planetPayment = nil
            settlePlanetBribe(paid: false, price: window.price)
        }
    }

    private func settlePlanetBribe(paid: Bool, price: Int) {
        guard var state = hailDialogState, case let .planet(spobID) = state.kind, var comm = state.comm,
              let game = host?.game, let spob = game.spob(spobID) else { return }
        var latch = bribeLatch
        let outcome = comm.settleBribe(paid: paid, price: price, spob: spob, state: &model.pilot.state,
                                       game: game, bribeLatch: &latch)
        bribeLatch = latch
        state.comm = comm
        switch outcome {
        case let .cannotAfford(text), let .refused(text):
            state.responseText = text
            hailDialogState = state
        case let .paid(_, hudLine):
            bribeWaiverStellar = spobID   // one approach: the next Land press waives MinStatus (EC-25)
            host?.hud.post(hudLine)
            hailDialogState = nil
        }
    }

    private func assistanceCost(for tier: GameScene.AssistanceTier) -> Int? {
        switch tier {
        case .ally: return 0
        case .neutral: return assistanceCostNeutral
        case .wary: return assistanceCostWary
        case .unavailable: return nil
        }
    }

    private func requestAssistance(entityID: Int) {
        if let session = shipComm, session.entityID == entityID {
            originalCommAssistance(session)
            return
        }
        guard var state = hailDialogState,
              let tier = host?.scene.assistanceTier(entityID: entityID),
              let cost = assistanceCost(for: tier) else { return }
        guard model.pilot.state.credits >= cost else {
            state.responseText = "You don't have enough credits for that."
            hailDialogState = state
            return
        }
        if tier == .wary, Double.random(in: 0..<1) > assistanceWaryAcceptChance {
            state.responseText = "Not interested. Try hailing someone who actually likes you."
            hailDialogState = state
            return   // declined — no charge
        }
        model.pilot.state.credits -= cost
        host?.scene.requestAssistance(entityID: entityID)
        state.assistRequested = true
        state.responseText = cost == 0 ? "Of course — they're on their way." : "They're on their way."
        hailDialogState = state
    }

    /// STR# 3000 entry `prompt × 5 + variant + 1`.
    private func shipCommLine(_ prompt: Int, _ session: OriginalComms.Session) -> String {
        let entry = OriginalComms.promptEntry(prompt, variant: session.variant)
        return host?.game?.stringList(entry.list)?.string(at: entry.index) ?? ""
    }

    private func shipCommGreetingContext(persCommQuote: String?) -> OriginalComms.GreetingContext {
        let state = model.pilot.state
        var disasters: [OriginalComms.Disaster] = []
        if let game = host?.game {
            for (oopsID, expiry) in (state.activeDisasters ?? [:]).sorted(by: { $0.key < $1.key })
            where state.date.days(until: expiry) > 1 {
                guard let o = game.oops(oopsID) else { continue }
                let stellar = o.stellar == -1 ? (state.disasterStellars?[oopsID] ?? -1) : o.stellar
                guard stellar >= 128 else { continue }
                disasters.append(.init(stellarID: stellar, commodity: o.commodity, priceDelta: o.priceDelta))
            }
        }
        return OriginalComms.GreetingContext(disasters: disasters, persCommQuote: persCommQuote,
                                             pilotName: state.pilotName)
    }

    private func originalCommGreetings(_ session: OriginalComms.Session) {
        guard var state = hailDialogState, let answer = host?.scene.originalPressGreetings(session) else { return }
        switch answer {
        case .greeting: state.responseText = session.greeting
        case let .reply(prompt): state.responseText = shipCommLine(prompt, session)
        default: break
        }
        hailDialogState = state
    }

    /// AI-42 (0x0047e470).
    private func originalCommAssistance(_ session: OriginalComms.Session) {
        guard var state = hailDialogState, let scene = host?.scene,
              let answer = scene.originalPressAssistance(session) else { return }
        switch answer {
        case let .reply(prompt):
            state.responseText = shipCommLine(prompt, session)
            hailDialogState = state
        case .greeting, .nothing:
            break
        case let .releaseEscort(prompt):
            state.responseText = shipCommLine(prompt, session)
            state.assistRequested = true
            pendingEscortRelease = session.entityID
            hailDialogState = state
        case let .done(prompt, effect):
            var s = session
            _ = scene.originalSettle(&s, effect: effect, paid: true)
            shipComm = s
            state.responseText = shipCommLine(prompt, session)
            state.assistRequested = true
            hailDialogState = state
        case let .offer(prompt, price, free, effect):
            state.responseText = shipCommLine(prompt, session)
            hailDialogState = state
            if free {
                settleShipPayment(effect: effect, paid: true, price: 0)
            } else {
                shipPayment = ShipPayment(window: PaymentWindow(price: price, rand: { Int.random(in: 0..<max(1, $0)) }),
                                          effect: effect)
            }
        }
    }

    private func pressShipPayment(_ press: PaymentWindow.Press) {
        guard var payment = shipPayment else { return }
        switch payment.window.press(press) {
        case .open:
            shipPayment = payment
        case .paid:
            shipPayment = nil
            settleShipPayment(effect: payment.effect, paid: true, price: payment.window.price)
        case .refused:
            shipPayment = nil
            settleShipPayment(effect: payment.effect, paid: false, price: payment.window.price)
        }
    }

    private func settleShipPayment(effect: OriginalComms.Effect, paid: Bool, price: Int) {
        guard var session = shipComm, var state = hailDialogState, let scene = host?.scene else { return }
        if paid, model.pilot.state.credits < price {
            state.responseText = shipCommLine(OriginalComms.Prompt.cannotAfford, session)
            hailDialogState = state
            return
        }
        let prompt = scene.originalSettle(&session, effect: effect, paid: paid)
        shipComm = session
        if paid, price > 0 {
            model.pilot.state.credits -= price
            scene.debugSyncCredits(model.pilot.state.credits)
        }
        if paid, effect != .bribe { state.assistRequested = true }
        if let prompt { state.responseText = shipCommLine(prompt, session) }
        hailDialogState = state
    }

    private func requestPlanetLanding() {
        guard var state = hailDialogState, case let .planet(spobID) = state.kind else { return }
        let refusal = host?.game?.spob(spobID).flatMap { landingRefusalReason(spob: $0) }
        if let refusal {
            state.landable = false
            state.responseText = refusal
        } else {
            state.landable = true
            state.responseText = "Landing clearance granted. You are cleared to land."
        }
        hailDialogState = state
    }

    /// EC-16: every demand is a crime; laughed off below combat rating 12,800; a defenseless stellar submits at once.
    private func demandPlanetTribute() {
        guard var state = hailDialogState, case let .planet(spobID) = state.kind, var comm = state.comm,
              let game = host?.game, let spob = game.spob(spobID) else { return }
        if model.pilot.state.hasDominated(spobID) {
            guard !spob.startsDominated else { return }
            host?.scene.releaseStellar(spobID: spobID)
            let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
            engine.releaseStellar(spobID)
            model.pilot.state = engine.player
            syncCombatStanding()
            state.responseText = StellarComm.releaseReply(spob: spob, game: game)
            refreshPlanetHail(&state, spob: spob, game: game)
            hailDialogState = state
            return
        }
        guard let outcome = host?.scene.demandTribute(
                spobID: spobID,
                combatRating: model.pilot.state.combatRating,
                alreadyDominated: model.pilot.state.dominatedStellars ?? [],
                firstPressInWindow: !comm.tributePressed) else { return }
        comm.tributePressed = true
        state.comm = comm
        syncCombatStanding()
        let reply = comm.tributeReply(outcome, spob: spob, game: game)
        if !reply.isEmpty { state.responseText = reply }
        refreshPlanetHail(&state, spob: spob, game: game)
        hailDialogState = state
    }

    private func handleStellarDominated(spobID: Int) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.dominateStellar(spobID)
        model.pilot.state = engine.player
        saveGame(reason: .event)
        if var state = hailDialogState, case let .planet(id) = state.kind, id == spobID,
           let spob = game.spob(spobID) {
            state.hostile = false
            refreshPlanetHail(&state, spob: spob, game: game)
            hailDialogState = state
        }
    }

    private func handleStellarShotDown(spobID: Int) {
        guard let game = model.data.game else { return }
        let engine = StoryEngine(game: game, player: model.pilot.state, services: flightMissionServices)
        engine.stellarShotDown(spobID)
        model.pilot.state = engine.player
        saveGame(reason: .event)
    }

    private func hailShowsAssistButton(_ state: HailDialogState) -> Bool {
        // Flags2 0x0001 removes the middle button.
        if case let .ship(entityID, _) = state.kind {
            if let session = shipComm, session.entityID == entityID { return !session.noAssistance }
            return true
        }
        return false
    }

    private func hailAssistEnabled(_ state: HailDialogState) -> Bool {
        guard case let .ship(entityID, _) = state.kind, !state.assistRequested else { return false }
        if let session = shipComm, session.entityID == entityID { return !session.noAssistance }
        return (host?.scene.assistanceTier(entityID: entityID) ?? .unavailable) != .unavailable
    }

    private func hailPortrait(_ state: HailDialogState) -> CGImage? {
        if let pictID = state.customPictID, let custom = host?.graphics?.pict(pictID) {
            return custom
        }
        switch state.kind {
        case let .ship(_, shipTypeID):
            guard let res = host?.game?.ship(shipTypeID) else { return nil }
            return host?.graphics?.shipPicture(res)
        case let .planet(spobID):
            if let sheet = host?.game?.spobSprite(spobID),
               let sprite = HDGraphics.shared.frameImage(for: sheet, frame: 0) ?? sheet.frameCGImage(0) { return sprite }
            guard let spob = host?.game?.spob(spobID) else { return nil }
            return host?.graphics?.landscape(for: spob)
        }
    }

    /// ⌘` works because `FlightKeyboardMonitor` passes ⌘-chords through.
    private var debugControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        console.tab = .console
                        console.isPresented = true
                    } label: {
                        Image(systemName: "terminal.fill")
                            .font(.body.weight(.semibold))
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(devConsoleGreen.opacity(0.5)))
                            .foregroundStyle(devConsoleGreen)
                    }
                    .buttonStyle(.novaPlain)
                    DebugMetricsChip(debug: debug) {
                        console.tab = .tools
                        console.isPresented = true
                    }
                }
                Spacer()
            }
            Spacer()
        }
        .padding(.leading, 14)
        .padding(.top, 68)   // below the hamburger menu button
        .opacity(flightControlsVisible && host != nil ? 1 : 0)
        .allowsHitTesting(flightControlsVisible && host != nil)
        .animation(.easeOut(duration: 0.15), value: flightControlsVisible)
        .zIndex(15)
        #if !os(tvOS)
        .overlay {
            Button { console.setPresented(!console.isPresented) } label: { Color.clear }
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
                .keyboardShortcut("`", modifiers: [.command])
        }
        #endif
    }

    private func registerConsoleCommands() {
        func onOff(_ args: [String], current: Bool) throws -> Bool {
            guard let raw = args.first else { return !current }
            switch raw.lowercased() {
            case "on", "true", "1": return true
            case "off", "false", "0": return false
            default: throw ConsoleController.CommandError(message: "Expected on/off, got '\(raw)'")
            }
        }

        console.register(.init(name: "god", summary: "Toggle god mode (no damage).", usage: "god [on|off]") { args in
            debug.godMode = try onOff(args, current: debug.godMode)
            return "God mode: \(debug.godMode ? "on" : "off")"
        })

        console.register(.init(name: "fuel", summary: "Toggle infinite fuel.", usage: "fuel [on|off]") { args in
            debug.infiniteFuel = try onOff(args, current: debug.infiniteFuel)
            return "Infinite fuel: \(debug.infiniteFuel ? "on" : "off")"
        })

        console.register(.init(name: "ai", summary: "Toggle the AI state/paths overlay.", usage: "ai [on|off]") { args in
            debug.aiDebugEnabled = try onOff(args, current: debug.aiDebugEnabled)
            return "AI overlay: \(debug.aiDebugEnabled ? "on" : "off")"
        })

        console.register(.init(name: "uidebug", summary: "Toggle the UI measurement grid.", usage: "uidebug [on|off]") { args in
            model.settings.uiDebugOverlay = try onOff(args, current: model.settings.uiDebugOverlay)
            model.commitSettings()
            return "UI debug grid: \(model.settings.uiDebugOverlay ? "on" : "off")"
        })

        console.register(.init(name: "heal", summary: "Full shield + armor on the live ship.", usage: "heal") { _ in
            guard let ship = debug.scene?.playerShip else { throw ConsoleController.CommandError(message: "No live ship.") }
            ship.shield = ship.maxShield
            ship.armor = ship.maxArmor
            return "Healed."
        })

        console.register(.init(name: "refuel", summary: "Fill the live ship's fuel tank.", usage: "refuel") { _ in
            guard let ship = debug.scene?.playerShip else { throw ConsoleController.CommandError(message: "No live ship.") }
            ship.fuel = ship.maxFuel
            model.pilot.state.fuel = ship.maxFuel
            model.pilot.save()
            return "Refueled."
        })

        console.register(.init(name: "credits", summary: "Add or set the pilot's credits.", usage: "credits <add|set> <amount>") { args in
            guard args.count == 2, let amount = Int(args[1]) else {
                throw ConsoleController.CommandError(message: "Usage: credits <add|set> <amount>")
            }
            switch args[0].lowercased() {
            case "add": model.pilot.state.credits = max(0, model.pilot.state.credits + amount)
            case "set": model.pilot.state.credits = max(0, amount)
            default: throw ConsoleController.CommandError(message: "Expected add/set, got '\(args[0])'")
            }
            model.pilot.save()
            debug.scene?.debugSyncCredits(model.pilot.state.credits)
            return "Credits: \(model.pilot.state.credits)"
        })

        console.register(.init(name: "fps", summary: "Print the current performance snapshot.", usage: "fps") { _ in
            String(format: "%.0f fps · frame %.1fms (worst %.1fms) · %d ships, %d shots, %d roids, %d nodes",
                   debug.fps, debug.frameMsAvg, debug.frameMsMax,
                   debug.shipCount, debug.projectileCount, debug.asteroidCount, debug.nodeCount)
        })

        console.register(.init(name: "perf", summary: "Start/stop the performance stress test.", usage: "perf <start [count]|stop>") { args in
            guard let sub = args.first else { throw ConsoleController.CommandError(message: "Usage: perf <start [count]|stop>") }
            switch sub.lowercased() {
            case "start":
                if let count = args.dropFirst().first.flatMap(Int.init) { debug.perfTestShipCount = count }
                debug.startPerformanceTest()
                return "Stress test started with \(debug.perfTestShipCount) ships."
            case "stop":
                debug.stopPerformanceTest()
                return "Stress test stopped."
            default:
                throw ConsoleController.CommandError(message: "Expected start/stop, got '\(sub)'")
            }
        })

        #if os(macOS)
        console.register(.init(name: "winstress", summary: "Hammer the window with random resizes / zooms / full-screen toggles (layout crash hunt).", usage: "winstress [seconds|stop]") { args in
            if args.first?.lowercased() == "stop" {
                WindowStress.stop()
                return "Window stress stopped."
            }
            let seconds = args.first.flatMap(Double.init) ?? 30
            WindowStress.start(seconds: seconds)
            return "Window stress running for \(Int(seconds)) s. Use 'winstress stop' to end it."
        })
        #endif

        console.register(.init(name: "clearnpcs",summary: "Remove every NPC from the live system.", usage: "clearnpcs") { _ in
            let n = debug.scene?.debugClearAllNPCs() ?? 0
            return "Cleared \(n) ship\(n == 1 ? "" : "s")."
        })

        console.register(.init(name: "killhostiles", summary: "Destroy every hostile in the live system.", usage: "killhostiles") { _ in
            let n = debug.scene?.debugDestroyAllHostiles() ?? 0
            return "Destroyed \(n) ship\(n == 1 ? "" : "s")."
        })

        console.register(.init(name: "hd", summary: "HD / 3D graphics: status, on/off, detail, overlay, reload packs, clear bake cache, viewer.",
                               usage: "hd [status | on | off | detail <2|4> | overlay <on|off> | reload | clearcache | view]") { args in
            let sub = args.first?.lowercased() ?? "status"
            @MainActor func prepareAndRefresh(reload: Bool = false) {
                Task { @MainActor in
                    if reload { await model.data.reloadGraphicsPacks() } else { await model.data.prewarmHDGraphics() }
                    debug.scene?.debugRefreshGraphics()
                }
            }
            @MainActor func setting(_ change: (inout GameSettings) -> Void) {
                change(&model.settings)
                model.settings.save()
                HDGraphics.shared.update(settings: model.settings)
            }
            switch sub {
            case "status":
                let st = HDGraphics.shared.status()
                let ready = st.entries.filter { $0.state == .ready }.count
                var lines = [String(format: "HD %@ · %d× · %d/%d ready · %.1f MB", st.enabled ? "on" : "off",
                                    Int(st.maxScale), ready, st.entries.count, Double(st.totalBytes) / 1_048_576)]
                for e in st.entries {
                    lines.append("  sprite \(e.spriteID) \(e.kind.rawValue) \(e.state.rawValue) (\(e.origin))"
                                 + (e.layers.isEmpty ? "" : " layers: " + e.layers.joined(separator: ",")))
                }
                lines += st.problems.map { "  problem: \($0)" }
                if let search = HDGraphics.shared.lastSearch {
                    lines.append("  searched: " + search.dirs.map(\.path).joined(separator: " | "))
                    lines.append("  packs found: " + (search.packs.isEmpty ? "none" : search.packs.map(\.lastPathComponent).joined(separator: ", ")))
                } else {
                    lines.append("  no data set loaded yet (catalog builds when game data loads)")
                }
                return lines.joined(separator: "\n")
            case "on", "off":
                setting { $0.hdGraphics = sub == "on" }
                prepareAndRefresh()
                return "HD graphics \(sub). Rebuilding the live system's art…"
            case "detail":
                guard let d = args.dropFirst().first.flatMap(Int.init), [1, 2, 4].contains(d) else {
                    throw ConsoleController.CommandError(message: "Usage: hd detail <1|2|4>")
                }
                setting { $0.hdDetail = d }
                prepareAndRefresh()
                return "HD detail \(d)×. Re-preparing…"
            case "3d":
                guard let mode = args.dropFirst().first.flatMap({ GameSettings.HullPresentation(rawValue: $0.lowercased()) }) else {
                    let l = HDGraphics.shared.liveStatus()
                    return "Ships with 3D models: \(model.settings.hullPresentation.label). \(l.fitted) hull(s) fitted, \(l.loaded) model(s) loaded (cap \(HDGraphics.liveModelCap)), \(l.failed) failed; device ceiling \(HDGraphics.liveCeiling) live hull(s).\nUsage: hd 3d <sprites|live>"
                }
                setting { $0.hullPresentation = mode }
                prepareAndRefresh()
                return "Ships with 3D models: \(mode.label). Preparing…"
            case "overlay":
                let on = args.dropFirst().first.map { $0.lowercased() == "on" } ?? !debug.hdOverlay
                debug.hdOverlay = on
                debug.scene?.hdDebugOverlay = on
                return "HD overlay \(on ? "on" : "off") (green = HD, grey = classic; dots = weapon exit points)."
            case "reload":
                prepareAndRefresh(reload: true)
                return "Re-scanning graphics packs…"
            case "clearcache":
                HDGraphics.shared.reset(clearDiskCache: true)
                prepareAndRefresh()
                return "Bake cache cleared; re-rendering every model…"
            case "view":
                debug.showHDViewer = true
                return "Opening the HD / 3D viewer."
            default:
                throw ConsoleController.CommandError(message: "Usage: hd [status | on | off | detail <1|2|4> | 3d <sprites|live> | overlay <on|off> | reload | clearcache | view]")
            }
        })

        console.register(.init(name: "spawn", summary: "Spawn a ship by id, hostile/escort/neutral.", usage: "spawn <hostile|escort|neutral> <shipID> [count]") { args in
            guard args.count >= 2, let hull = Int(args[1]) else {
                throw ConsoleController.CommandError(message: "Usage: spawn <hostile|escort|neutral> <shipID> [count]")
            }
            let disposition: GameScene.DebugDisposition
            switch args[0].lowercased() {
            case "hostile": disposition = .hostile
            case "escort": disposition = .escort
            case "neutral": disposition = .neutral
            default: throw ConsoleController.CommandError(message: "Expected hostile/escort/neutral, got '\(args[0])'")
            }
            let count = args.dropFirst(2).first.flatMap(Int.init) ?? 1
            var spawned = 0
            for _ in 0..<max(1, count) where debug.scene?.debugSpawnShip(hull: hull, as: disposition) == true {
                spawned += 1
            }
            return spawned > 0 ? "Spawned \(spawned) × #\(hull) (\(args[0]))." : "Couldn't spawn #\(hull) — no live scene?"
        })

        console.register(.init(name: "ship", summary: "Set the pilot's current hull by id or name.", usage: "ship <id|name…>") { args in
            guard !args.isEmpty else { throw ConsoleController.CommandError(message: "Usage: ship <id|name…>") }
            guard let game = model.data.game else { throw ConsoleController.CommandError(message: "No game data loaded.") }
            let resolved: ShipRes?
            if args.count == 1, let id = Int(args[0]) {
                resolved = game.ship(id)
            } else {
                let query = args.joined(separator: " ")
                let matches = game.ships().filter { $0.displayName.localizedCaseInsensitiveContains(query) }
                if matches.count > 1 {
                    let names = matches.prefix(8).map { "#\($0.id) \($0.displayName)" }.joined(separator: ", ")
                    throw ConsoleController.CommandError(message: "Ambiguous — matches: \(names)")
                }
                resolved = matches.first
            }
            guard let ship = resolved else { throw ConsoleController.CommandError(message: "No ship matching '\(args.joined(separator: " "))'.") }
            model.pilot.state.shipType = ship.id
            model.pilot.state.shipName = ship.displayName
            model.pilot.save()
            return "Current ship set to #\(ship.id) \(ship.displayName) — applies on next takeoff/jump/landing."
        })

        console.register(.init(name: "outfit", summary: "Grant or remove an outfit.", usage: "outfit <add|remove> <outfitID> [count]") { args in
            guard args.count >= 2, let id = Int(args[1]) else {
                throw ConsoleController.CommandError(message: "Usage: outfit <add|remove> <outfitID> [count]")
            }
            let count = max(1, args.dropFirst(2).first.flatMap(Int.init) ?? 1)
            guard let outfit = model.data.game?.outfit(id) else {
                throw ConsoleController.CommandError(message: "No outfit #\(id).")
            }
            switch args[0].lowercased() {
            case "add": model.pilot.state.grantOutfit(id, count: count)
            case "remove": model.pilot.state.removeOutfit(id, count: count)
            default: throw ConsoleController.CommandError(message: "Expected add/remove, got '\(args[0])'")
            }
            model.pilot.save()
            let owned = model.pilot.state.outfits[id] ?? 0
            return "\(outfit.outfitterDisplayName): now ×\(owned) — applies on next ship rebuild."
        })

        console.register(.init(name: "relation", summary: "Set the legal record in the current system.", usage: "relation <value>") { args in
            guard args.count == 1, let value = Int(args[0]) else {
                throw ConsoleController.CommandError(message: "Usage: relation <value>")
            }
            let system = model.pilot.state.currentSystem
            let clamped = SystemReputation.clamp(value)
            model.pilot.state.systemReputation = (model.pilot.state.systemReputation ?? [:])
                .merging([system: clamped]) { _, new in new }
            model.pilot.save()
            debug.scene?.debugSetLiveReputation(clamped)
            return "Reputation in system #\(system) set to \(clamped)."
        })

        console.register(.init(name: "bit", summary: "Set/clear/toggle a control bit, or explain one.",
                               usage: "bit <set|clear|toggle|info> <n>") { args in
            guard args.count == 2, let n = Int(args[1]) else {
                throw ConsoleController.CommandError(message: "Usage: bit <set|clear|toggle|info> <n>")
            }
            switch args[0].lowercased() {
            case "set": model.pilot.state.setBit(n)
            case "clear": model.pilot.state.clearBit(n)
            case "toggle": model.pilot.state.toggleBit(n)
            case "info":
                let refs = console.ncbIndex.references(for: n)
                let state = model.pilot.state.setBits.contains(n) ? "SET" : "clear"
                guard !refs.isEmpty else {
                    return "Bit \(n) [\(state)] — no references in this data set."
                }
                let lines = refs.map { ref -> String in
                    var role: String
                    switch ref.role {
                    case .set: role = "sets"
                    case .clear: role = "clears"
                    case .toggle: role = "toggles"
                    case let .test(negated): role = negated ? "tests (needs clear)" : "tests (needs set)"
                    }
                    return "  \(role) — \(ref.kind) #\(ref.resourceID) \(ref.resourceName) · \(ref.field)"
                }
                return (["Bit \(n) [\(state)] — \(refs.count) reference(s):"] + lines)
                    .joined(separator: "\n")
            default:
                throw ConsoleController.CommandError(message: "Expected set/clear/toggle/info, got '\(args[0])'")
            }
            model.pilot.save()
            return "Bit \(n): \(model.pilot.state.setBits.contains(n) ? "set" : "clear")"
        })

        console.register(.init(name: "date", summary: "Advance the galaxy date.", usage: "date +<days>") { args in
            guard let arg = args.first, arg.hasPrefix("+"), let days = Int(arg.dropFirst()) else {
                throw ConsoleController.CommandError(message: "Usage: date +<days>")
            }
            model.pilot.state.date = model.pilot.state.date.adding(days: days)
            model.pilot.save()
            return "Date: \(model.pilot.state.date.description)"
        })

        console.register(.init(name: "select", summary: "Select a live ship or stellar by id.",
                               usage: "select <ship|spob> <id>") { args in
            guard args.count == 2, let id = Int(args[1]) else {
                throw ConsoleController.CommandError(message: "Usage: select <ship|spob> <id>")
            }
            guard let scene = debug.scene else { throw ConsoleController.CommandError(message: "No live scene.") }
            switch args[0].lowercased() {
            case "ship":
                guard let ship = scene.npc(id: id) else { throw ConsoleController.CommandError(message: "No live ship #\(id).") }
                scene.debugSelect(.ship(id: id, name: ship.name))
                return "Selected ship #\(id) \(ship.name)."
            case "spob":
                let name = model.data.game?.spob(id)?.name ?? ""
                scene.debugSelect(.spob(id: id, name: name))
                return "Selected stellar #\(id)\(name.isEmpty ? "" : " \(name)")."
            default:
                throw ConsoleController.CommandError(message: "Expected ship/spob, got '\(args[0])'")
            }
        })

        func resolveShipID(_ args: [String]) throws -> Int {
            if let raw = args.first, raw.lowercased() != "selected", let id = Int(raw) { return id }
            if case let .ship(id, _)? = debug.selection { return id }
            throw ConsoleController.CommandError(message: "No ship selected — pass an id or select one first.")
        }
        func resolveSpobID(_ args: [String]) throws -> Int {
            if let raw = args.first, raw.lowercased() != "selected", let id = Int(raw) { return id }
            if case let .spob(id, _)? = debug.selection { return id }
            throw ConsoleController.CommandError(message: "No stellar selected — pass an id or select one first.")
        }

        console.register(.init(name: "destroy", summary: "Dev-tools kill a ship.", usage: "destroy <id|selected>") { args in
            let id = try resolveShipID(args)
            guard debug.scene?.debugDestroyShip(entityID: id) == true else {
                throw ConsoleController.CommandError(message: "No live ship #\(id).")
            }
            return "Destroyed ship #\(id)."
        })

        console.register(.init(name: "disable", summary: "Dev-tools disable a ship.", usage: "disable <id|selected>") { args in
            let id = try resolveShipID(args)
            guard debug.scene?.debugDisableShip(entityID: id) == true else {
                throw ConsoleController.CommandError(message: "No live ship #\(id).")
            }
            return "Disabled ship #\(id)."
        })

        console.register(.init(name: "capture", summary: "Dev-tools cheat-capture a ship as an escort.",
                               usage: "capture <id|selected>") { args in
            let id = try resolveShipID(args)
            guard let cap = debug.scene?.debugCaptureShip(entityID: id) else {
                throw ConsoleController.CommandError(message: "No live ship #\(id).")
            }
            recruitCapturedShipAsEscort(cap)
            return "Captured \(cap.name.isEmpty ? "ship #\(id)" : cap.name) as an escort."
        })

        console.register(.init(name: "conquer", summary: "Dev-tools instantly dominate a stellar (skips the defense fight).",
                               usage: "conquer <id|selected>") { args in
            let id = try resolveSpobID(args)
            guard let scene = debug.scene else { throw ConsoleController.CommandError(message: "No live scene.") }
            let name = model.data.game?.spob(id)?.name ?? "#\(id)"
            guard scene.debugConquerStellar(spobID: id) else {
                return "\(name) is already dominated, or isn't a stellar in this system."
            }
            return "\(name) dominated."
        })

        console.register(.init(name: "cycle", summary: "Cycle the ship/planet selection.",
                               usage: "cycle <ships|planets> [next|prev]") { args in
            guard let kind = args.first else { throw ConsoleController.CommandError(message: "Usage: cycle <ships|planets> [next|prev]") }
            let reverse = args.dropFirst().first?.lowercased() == "prev"
            guard let scene = debug.scene else { throw ConsoleController.CommandError(message: "No live scene.") }
            switch kind.lowercased() {
            case "ships": scene.cycleTarget(reverse: reverse)
            case "planets": scene.cyclePlanet(reverse: reverse)
            default: throw ConsoleController.CommandError(message: "Expected ships/planets, got '\(kind)'")
            }
            guard let ref = debug.selection else { return "Nothing in range to select." }
            return "Selected \(ref.name.isEmpty ? "#\(ref.id)" : ref.name)."
        })
    }

    private var topLeftMenuButton: some View {
        VStack {
            HStack {
                Button { showMenu = true } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "line.3.horizontal")
                            .font(.title3.weight(.semibold))
                            .padding(11)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.15)))
                        Text("Menu")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.85), radius: 1.5, y: 0.5)
                    }
                }
                .buttonStyle(.novaPlain)
                .padding(.leading, 14)
                .padding(.top, 12)
                .opacity(showMenu ? 0 : 1)
                Spacer()
            }
            Spacer()
        }
    }
}

struct GameLoadingView: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            StarfieldBackground()

            VStack(spacing: 18) {
                AppLogo()
                    .frame(width: 88, height: 88)
                    .shadow(color: novaAmber.opacity(0.28), radius: 28)
                    .scaleEffect(pulse ? 1.03 : 1.0)

                Text("NOVA SWIFT")
                    .novaFont(.title, weight: .heavy, size: 34)
                    .tracking(8)
                    .foregroundStyle(.white)

                LinearGradient(colors: [.clear, novaAmber.opacity(0.55), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 260, height: 1)

                ProgressView()
                    .tint(novaAmber)
                    .scaleEffect(1.2)
                    .padding(.top, 8)

                Text("Entering the system…")
                    .novaFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

struct MessageLogView: View {
    @ObservedObject var hud: GameHUDModel
    var rightInset: CGFloat = 0
    /// Original rect: left + 25, right − sidebar − 50, 5 px above bottom, 30 px tall, 12 pt white, no shadow (0x0047e2d0, 0x004bcd30, 0x0087550b).
    var classicRect = false
    var clusterInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0)

    /// 0x0087550b.
    static let lineHeight: CGFloat = 26
    /// 0x0087550b.
    static let classicRectHeight: CGFloat = 30
    static let mobileBand: CGFloat = 20

    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    private var bottomPadding: CGFloat {
        #if os(iOS)
        6
        #else
        8
        #endif
    }

    @ViewBuilder var body: some View {
        #if os(iOS)
        mobileBody
        #else
        if classicRect { classicBody } else { modernBody }
        #endif
    }

    #if os(iOS)
    private var mobileBody: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack(alignment: .leading) {
                if let m = hud.message {
                    Text(plain(m.text))
                        .novaFont(.hud, weight: classicRect ? .regular : .semibold, size: 12)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .truncationMode(.tail)
                        .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                        .transition(.opacity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.leading, max(16, clusterInsets.leading + 6))
            .padding(.trailing, rightInset + max(16, clusterInsets.trailing + 6))
            .padding(.bottom, 2)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .novaResponsive()
        .allowsHitTesting(false)
    }
    #endif

    /// Clipped, no ellipsis, pen at top + ascent.
    private var classicBody: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ZStack(alignment: .topLeading) {
                if let m = hud.message {
                    Text(plain(m.text))
                        .novaFont(.hud, size: 12)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: Self.classicRectHeight,
                   maxHeight: Self.classicRectHeight, alignment: .topLeading)
            .clipped()
            .padding(.leading, 25).padding(.trailing, rightInset + 50).padding(.bottom, 5)
        }
        .allowsHitTesting(false)
    }

    private var modernBody: some View {
        VStack {
            Spacer()
            HStack {
                if let m = hud.message {
                    // Updated in place (no per-message identity) so a fading old line can't sit beside the new one.
                    Text(plain(m.text))
                        .novaFont(.hud, weight: .semibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                        // Without minWidth 0 the frame takes the text's full width and clips off-screen.
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .clipped()
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            // 0x0087550b.
            .padding(.leading, 16).padding(.trailing, rightInset + 50).padding(.bottom, bottomPadding)
        }
        .novaResponsive()
        .allowsHitTesting(false)
    }
}

/// Ship comm payment window: bribe or paid assistance (AI-42).
struct ShipPayment {
    var window: PaymentWindow
    let effect: OriginalComms.Effect
}

struct HailDialogState {
    enum Kind {
        case ship(entityID: Int, shipTypeID: Int)
        case planet(spobID: Int)
    }
    let kind: Kind
    let name: String
    let govtLabel: String
    var hostile: Bool
    var landable = true
    var responseText: String
    var assistRequested = false
    var customPictID: Int? = nil
    /// UI-09.
    var comm: StellarComm? = nil
    var statusText: String? = nil
    var statusHostile = false
    var topButtonTitle = "Greetings"
    var tributeTitle = "Demand Tribute"
    var tributeEnabled = true
    /// 0x004a0f90.
    var tributeVisible = true
    var assistTitle = "Request Assistance"
}

struct KeyboardControls: ViewModifier {
    let input: InputController
    let bindings: KeyBindings
    var onDiscrete: (GameAction) -> Void = { _ in }
    var onRawKey: (String) -> Bool = { _ in false }

    func body(content: Content) -> some View {
        content.onKeyPress(phases: [.down, .repeat, .up]) { press in
            // Claim repeats of bound keys or macOS beeps on each.
            if press.phase == .repeat {
                return bindings.action(for: KeyToken.from(press)) == nil ? .ignored : .handled
            }
            let pressed = press.phase == .down
            #if !os(macOS)
            CapsLockState.note(press.modifiers.contains(.capsLock))   // 2x mode reads the toggle state
            #endif
            let token = KeyToken.from(press)
            if pressed, onRawKey(token) { return .handled }
            // No log here on press means focus was never grabbed (see grabSceneFocus).
            guard let action = bindings.action(for: token) else {
                Log.input.debug("key \(String(describing: token), privacy: .public) -> no binding")
                return .ignored
            }
            Log.input.debug("key \(String(describing: token), privacy: .public) -> \(String(describing: action), privacy: .public) pressed=\(pressed, privacy: .public)")
            switch action.flightEffect {
            case .turnLeft: input.keyboard.turnLeft = pressed
            case .turnRight: input.keyboard.turnRight = pressed
            case .thrust: input.keyboard.thrust = pressed
            case .reverse: input.keyboard.reverse = pressed
            case .afterburner: input.keyboard.afterburner = pressed
            case .firePrimary: input.keyboard.firePrimary = pressed
            case .fireSecondary: input.keyboard.fireSecondary = pressed
            case .selfDestruct: input.keyboard.selfDestruct = pressed
            case .none:
                // Defer: mutating state during key dispatch corrupts SwiftUI's attribute graph and crashes.
                if pressed { DispatchQueue.main.async { onDiscrete(action) } }
            }
            // A different identity from `GameScene.update`'s heartbeat means two `InputController`s.
            if case .none = action.flightEffect {} else {
                Log.input.debug("  -> wrote to InputController#\(ObjectIdentifier(input).debugDescription, privacy: .public) keyboard.thrust=\(input.keyboard.thrust, privacy: .public) intent.thrust=\(input.intent.thrust, privacy: .public)")
            }
            return .handled
        }
    }
}
