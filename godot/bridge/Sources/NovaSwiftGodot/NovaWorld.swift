// NovaWorld — the Godot-visible façade over the NOVA Swift simulation.
//
// GDScript talks to exactly this class. It owns a `NovaSwiftEngine.World` and
// forwards a frame of Godot input into the engine's `ControlIntent`, ticks the
// sim with `step`, and hands entity state back out in packed arrays the scene
// can render cheaply. NO game logic lives here — anything past marshalling is a
// bug and belongs in the engine, where the Apple app inherits it too.
//
// Method names below are camelCase in Swift; every `@Callable` is declared
// `autoSnakeCase: true` so SwiftGodot exposes it to GDScript in snake_case
// (`loadGame` → `load_game`), matching what godot/Main.gd calls.
// Confirmed on-toolchain: SwiftGodot's default (no `autoSnakeCase`) registers
// the literal camelCase Swift name instead — GDScript does not snake_case
// GDExtension methods for you, unlike its own built-in classes.
//
// Packed arrays construct from their Swift element arrays in one bulk copy —
// `PackedFloat32Array([Float])`, `PackedInt32Array([Int32])`,
// `PackedByteArray([UInt8])`, `PackedStringArray([String])` — confirmed
// on-toolchain too.
//
// See godot/README.md.

import Foundation
import SwiftGodot
import NovaSwiftEngine
import NovaSwiftKit
import NovaSwiftNet
import NovaSwiftStory
#if canImport(NovaSwiftHD) && os(macOS)
import NovaSwiftHD
#endif

/// Raw ints mirrored as `SPRITE_*` in GDScript; do not reorder. `id` is shïp, spöb, spïn, bööm or röid by kind.
private enum SpriteKind: Int {
    case ship = 0            // the hull itself
    case engineGlow = 1      // exhaust overlay, drawn while thrusting
    case shield = 2          // shield-flare overlay
    case lights = 3          // running lights overlay
    case weaponGlow = 4      // muzzle-flash overlay
    case spob = 5            // planet / station
    case spobDestroyed = 6   // its wrecked state
    case weapon = 7          // a shot's own art, by `spïn` id
    case boom = 8            // a `bööm` explosion animation
    case asteroid = 9        // a `röid` rock's rotation sheet
    case starfield = 10      // the background star tile
    case shipAlt = 11        // the shän alternating-sprite overlay (plug-in hulls)
}

/// `animationRate` 0 = not timed.
private typealias DecodedSheet = (sheet: SpriteSheet, animationRate: Int)

@Godot
class NovaWorld: Node2D {


    private var world: World?
    private var netBridge: NetBridge?
    private var galaxy: Galaxy?
    private var game: NovaGame?
    private var hdCatalog = GraphicsEnhancementCatalog()
    private var hdSpritesOn = false
    private var hdLiveOn = false
    private var hdDetail = 1
    private var hdModelDetail = LiveModelDetail(index: 0)
    private var hdSimpleLighting = false
    private var hdDataDir: URL?
    #if canImport(NovaSwiftHD) && os(macOS)
    private let hdLiveModels = LiveModelStore()
    private var hdLayouts: SpriteLayouts?
    #endif
    private var intent = ControlIntent()
    private var plumbing = SettingsPlumbing()
    private var currentSystemID: Int?
    private var dockedSpobID: Int?
    /// Same schema as the Apple `PilotStore`, saved as `.evpilot`; transactions go through `PilotEconomy`.
    private var pilot = PlayerState()
    private var pilotStarted = false
    private var pilotArchive: PilotArchive?
    private var pilotSaveID: UUID?
    private var pendingImport: EVNovaPilotImportResult?
    private let asyncLoad = AsyncLoadState()
    private let dataImport = DataImportBridge()
    /// Saves on landing, jumping and every 180 s in flight, and keeps the in-flight position.
    private var frequentAutosave = false
    private var periodicClock = 0.0
    /// The real pilot waits here until `tutorialEnd`.
    private var training: TrainingSession?
    private var tutorialRun = TutorialProgression()
    private struct TrainingSession {
        var pilot: PlayerState
        var started: Bool
        var saveID: UUID?
        var landed = false
    }
    /// The real pilot waits here; a sandbox flies `base ⊕ document`, nothing written to the roster.
    private var editorBackup: EditorBackup?
    private struct EditorBackup {
        var game: NovaGame?
        var galaxy: Galaxy?
        var pilot: PlayerState
        var started: Bool
        var saveID: UUID?
    }

    // Fixed 30 Hz tick: `World.step` integrates per call, so a variable delta changes handling with frame rate.
    // Pose readbacks interpolate by `renderAlpha`.

    private static let fixedStep = 1.0 / 30.0
    /// As `GameScene.simMaxCatchupTicks`.
    private static let maxCatchupTicks = 5

    private var simAccumulator = 0.0
    private var interpolationAlpha = 0.0

    /// `World.events` clears each step, so accumulate here. Names and effects drain independently.
    private var pendingEventNames: [String] = []
    private var pendingEffects: [Float] = []
    private var sound = SoundState()
    private var statusLine = StatusLineState()
    private let flightVisuals = FlightVisuals()

    /// `[kind, x, y, p0, p1, r, g, b]`; kinds documented on `drainEffects`.
    private static let effectRowFloats = 8

    private func resetFrameState() {
        simAccumulator = 0
        interpolationAlpha = 0
        if let world {
            // After a rebuild the reused player ship's interpolation slots hold the old pose: re-seed, and lay out asteroids now.
            world.viewportHalfExtent = viewHalf
            world.prepareAsteroidField()
            world.snapshotRenderState()
        }
        pendingEventNames.removeAll(keepingCapacity: true)
        pendingEffects.removeAll(keepingCapacity: true)
        sound.resetForNewWorld()
        statusLine.resetForNewWorld()   // HailQuote latches are per world
        travel.resetForNewWorld()    // selected stellar, landing clearance, gate state
        interactionsWorldRebuilt()   // close hail/plunder windows, bring the escort wing back
        storyWorldRebuilt()          // attach the mission-ship host, drop active missions' ships in
        gaps.resetForNewWorld()      // përs offer, self-destruct, pod respawn latches
        // OS-08: launch or jump reseeds the bomb fuse.
        if let game { HazardOutfits.recompute(fuse: &gaps.bombFuse, pilot: pilot, game: game) }
        flightVisuals.reset()        // overlay clocks / stellar animators
    }


    @Callable(autoSnakeCase: true)
    func loadGame(baseDir: String) -> Bool {
        // Base plus enabled plug-ins, merged in load order as the Apple app does.
        PluginRuntime.shared.world = self   // fresh NovaPlugins handles (dësc movies, fonts) read the loaded game through it
        guard let collection = PluginRuntime.shared.loadMerged(baseDir: URL(fileURLWithPath: baseDir)) else { return false }
        let g = PerfSupport.makeGame(collection, baseDir: URL(fileURLWithPath: baseDir))   // + the decoded-sprite disk cache
        self.game = g
        self.hdDataDir = URL(fileURLWithPath: baseDir, isDirectory: true)
        rebuildHDCatalog()
        self.galaxy = Galaxy(game: g, flightTuning: plumbing.flightTuning)
        dataGen += 1
        return true
    }

    @Callable(autoSnakeCase: true)
    func makeWorld(systemID: Int) -> Bool {
        guard let game = self.game else { return false }
        let galaxy = self.galaxy ?? Galaxy(game: game, flightTuning: plumbing.flightTuning)
        self.galaxy = galaxy

        // Bootstrap from `chär` once; later calls reuse the live pilot.
        if !pilotStarted {
            pilot = PilotFactory.makeDefault(name: "Captain", isMale: true, game: game)
            pilotStarted = true
        }

        let sysID = systemID >= 0 ? systemID : pilot.currentSystem
        let player = galaxy.makeLoadedShip(pilot.shipType, extraOutfits: pilot.outfits, at: Vec2(),
                                            includeDefaultItems: false,
                                            includeHullWeapons: false)
            ?? Ship(name: "Player", stats: ShipStats(speed: 300, acceleration: 300, turnRate: 100))
        player.cargo = pilot.cargo
        // UI-02: bays carry owned fighters, not a free full load.
        Munitions.loadCarriedFighters(into: player, state: pilot, game: game)

        let (w, _) = makeConfiguredWorld(game: game, systemID: sysID, player: player, galaxy: galaxy)
        if let sid = pilot.landedSpob, let body = w.systemContext.bodies.first(where: { $0.id == sid }) {
            player.position = body.position
            player.angle = Double(Int.random(in: 0..<360)) * .pi / 180
            player.velocity = Vec2()
        } else if training != nil {
            player.position = w.systemContext.center + Vec2(0, -700)   // the sandbox flies, it doesn't launch
        } else if sysID == pilot.currentSystem, let x = pilot.shipPositionX, let y = pilot.shipPositionY {
            player.position = Vec2(x, y)
            player.angle = pilot.shipHeading ?? 0
            player.velocity = Vec2()
        }
        if training != nil { player.invulnerable = true }   // the trainee cannot die
        pilot.landedSpob = nil
        self.world = w
        self.intent = ControlIntent()
        self.currentSystemID = sysID
        self.dockedSpobID = nil
        pilot.currentSystem = sysID
        resetFrameState()
        return true
    }


    @Callable(autoSnakeCase: true)
    func setIntent(turnLeft: Bool, turnRight: Bool, thrust: Bool, reverse: Bool,
                   afterburner: Bool, firePrimary: Bool, fireSecondary: Bool) {
        var i = ControlIntent()
        i.turnLeft = turnLeft
        i.turnRight = turnRight
        i.thrust = thrust
        i.reverse = reverse
        i.afterburner = afterburner
        i.firePrimary = firePrimary
        i.fireSecondary = fireSecondary
        self.intent = i
    }

    @Callable(autoSnakeCase: true)
    func setAimHeading(active: Bool, heading: Double) {
        intent.desiredHeading = active ? heading : nil
    }


    /// Runs whole 30 Hz ticks from `dt`: zero, one or several per frame.
    @Callable(autoSnakeCase: true)
    func step(dt: Double) {
        guard let world = self.world else { return }
        syncNetLanded()
        world.viewportHalfExtent = viewHalf           // the asteroid field lives in the window's view (FL-16)
        var live = settingsPlayerIntent(self.intent)  // Settings: invert turn, mouse aim, auto-landing
        live.selfDestruct = gaps.selfDestructHeld     // Alt-−, held
        var quickFrame: QuickHyperjump.Frame?
        if var q = nav.quick, world.player.isAlive {
            let f = q.step(dt: max(0, min(dt, 0.1)), player: world.player)
            nav.quick = q
            if let flash = f.flash { nav.quickFlash = flash }
            if let streak = f.streakIntensity { nav.quickStreak = streak; nav.quickStretch = f.streakStretch }
            quickFrame = f
        }
        world.intent = world.playerJump == nil && nav.quick == nil ? live : (quickFrame?.intent ?? ControlIntent())
        settingsAutoTarget(world)                     // Settings: auto-target after firing

        let speed = settingsSpeed(world)
        let fixed = Self.fixedStep
        // Clamp before the loop so a stall drops the backlog.
        let cap = fixed * Double(GameSpeedRules.catchupTickCap(multiplier: speed, base: Self.maxCatchupTicks))
        simAccumulator = min(simAccumulator + max(0, dt) * speed, cap)
        netBridge?.prepare(world: world, systemID: currentSystemID, shipType: pilot.shipType)
        while simAccumulator >= fixed {
            netBridge?.preStep(world)     // multiplayer: inject/drive co-op ships, adopt the authority's snapshot
            world.snapshotRenderState()   // pre-tick pose for render interpolation
            world.step(fixed)
            netBridge?.postStep(world)    // multiplayer: authority broadcasts a snapshot, a client sends input
            plumbing.ticks += 1
            simAccumulator -= fixed
            collectEvents(from: world)    // World.events is cleared by the next step
            gapsAfterTick(world)          // tribbles breed / perishables rot (EC-24)
        }
        tickSoundAlarms(dt: dt)       // red alert / klaxxon / warp-up cue
        tickInteractions(dt: dt)      // Escort Commands panel clock
        tickHailQuotes(dt: dt)        // pêrs HailQuote broadcasts (0x00433050)
        tickTravelHints(dt: dt)       // the new-pilot travel hint chain (STR# 2002 #22-31)
        tickTravel()                  // the 250 px landing-clearance arm
        tickStory(dt: dt)             // sightings, queued world edits
        gapsTick()                    // the escape pod's respawn
        advanceQuickHyperjump(quickFrame)   // quickHyperjump: commit on the white-out frame
        advanceHyperjump()            // arrival once the engine's jump has fired
        advanceFlightVisuals(dt: dt)  // hull overlay clocks, animated stellars
        tickPeriodicAutosave(dt: dt)  // frequent autosave's in-flight heartbeat
        interpolationAlpha = fixed > 0 ? simAccumulator / fixed : 0
    }

    /// Docked in a shared system: tick only the shared world with idle controls. No-op outside a session.
    @Callable(autoSnakeCase: true)
    func netLandedStep(dt: Double) {
        guard let world = self.world, let net = netBridge else { return }
        syncNetLanded()
        world.intent = ControlIntent()
        let speed = settingsSpeed(world)
        let fixed = Self.fixedStep
        let cap = fixed * Double(GameSpeedRules.catchupTickCap(multiplier: speed, base: Self.maxCatchupTicks))
        simAccumulator = min(simAccumulator + max(0, dt) * speed, cap)
        net.prepare(world: world, systemID: currentSystemID, shipType: pilot.shipType)
        while simAccumulator >= fixed {
            net.preStep(world)
            world.snapshotRenderState()
            world.step(fixed)
            net.postStep(world)
            simAccumulator -= fixed
            collectEvents(from: world)
        }
    }

    //
    // The same NetSession + SystemSyncDriver the Apple app runs; GDScript owns the sockets (ENet)
    // and pumps bytes through net_receive / net_outgoing. Peer ids are Godot multiplayer peer ids
    // (server = 1) and double as player ids. See Net.swift and docs/development/MULTIPLAYER.md.

    /// `rulesJson` "" = default (host full-stakes, guest safe). Replaces any live session.
    @Callable(autoSnakeCase: true)
    func netBegin(localPeerId: Int, displayName: String, isHost: Bool, rulesJson: String) -> Bool {
        netBridge?.close()
        netBridge = nil
        guard localPeerId > 0 else { return false }
        var errs: [String] = []
        let base: SessionRules = isHost ? .fullStakes : .safe
        var rules = base
        if let r = NetBridge.parseRules(rulesJson, base: base) { rules = r } else { errs.append("net_begin: rules_json is not valid JSON; using defaults") }
        let nb = NetBridge(localPeerID: localPeerId, displayName: displayName, isHost: isHost,
                           rules: rules, manifest: NetBridge.currentManifest())
        installTradeHooks(on: nb)
        errs.forEach { nb.note($0) }
        if let w = world, let sys = currentSystemID { nb.prepare(world: w, systemID: sys, shipType: pilot.shipType) }
        netBridge = nb
        syncNetLanded()
        if isHost { nb.session.broadcastRules(rules) }
        return true
    }

    /// A final packet (e.g. a kick) stays drainable.
    @Callable(autoSnakeCase: true)
    func netEnd() { netBridge?.close() }

    @Callable(autoSnakeCase: true)
    func netPeerJoined(peerId: Int, name: String) { netBridge?.transport.peerConnected(id: peerId, name: name) }

    @Callable(autoSnakeCase: true)
    func netPeerLeft(peerId: Int) { netBridge?.transport.peerDisconnected(id: peerId) }

    @Callable(autoSnakeCase: true)
    func netReceive(peerId: Int, data: PackedByteArray) {
        guard let nb = netBridge, !nb.closed else { return }
        nb.transport.receive(from: peerId, data: data.asBytes())
    }

    /// `[{to (-1 = all), reliable, data}]`; call once per frame after `step`.
    @Callable(autoSnakeCase: true)
    func netOutgoing() -> VariantArray {
        let out = VariantArray()
        guard let nb = netBridge else { return out }
        for p in nb.outgoing() {
            let d = VariantDictionary()
            d[Variant("to")] = Variant(p.to)
            d[Variant("reliable")] = Variant(p.reliable)
            d[Variant("data")] = PackedByteArray(p.data).toVariant()
            out.append(d.toVariant())
        }
        if nb.closed { netBridge = nil }
        return out
    }

    /// {active,is_host,local_id,players,authority_id,syncing,rules,errors}; `errors` returned once.
    @Callable(autoSnakeCase: true)
    func netState() -> String {
        guard let nb = netBridge else { return NetBridge.json(NetBridge.inactiveState()) }
        return NetBridge.json(nb.stateObject(currentSystem: currentSystemID))
    }

    /// Drains events: player_joined/left, chat, rules_changed, trade, ncb_bits, kicked, version_mismatch, plugin_mismatch.
    @Callable(autoSnakeCase: true)
    func netEvents() -> String { NetBridge.json(netBridge?.drainEvents() ?? [] as [[String: Any]]) }

    @Callable(autoSnakeCase: true)
    func netChat(text: String) { netBridge?.session.sendChat(text) }

    @Callable(autoSnakeCase: true)
    func netSetRules(rulesJson: String) {
        guard let nb = netBridge, nb.isHost, !nb.closed else { return }
        guard let r = NetBridge.parseRules(rulesJson, base: nb.session.sessionRules) else {
            nb.note("net_set_rules: invalid JSON")
            return
        }
        nb.session.broadcastRules(r)
    }

    @Callable(autoSnakeCase: true)
    func netKick(peerId: Int, ban: Bool) {
        guard let nb = netBridge, nb.isHost, !nb.closed else { return }
        nb.session.kick(String(peerId), ban: ban)
    }


    private func tradeCargo() -> [Int: Int] {
        dockedSpobID == nil ? (world?.player.cargo ?? pilot.cargo) : pilot.cargo
    }

    private func tradeableCargo() -> [Int: Int] {
        var c = tradeCargo()
        if let game { for (id, t) in PilotEconomy.missionCargo(pilot, game: game) { c[id] = max(0, (c[id] ?? 0) - t) } }
        return c.filter { $0.value > 0 }
    }

    private func installTradeHooks(on nb: NetBridge) {
        nb.trade.offerCheck = { [weak self] o in
            guard let self else { return "Not in a game." }
            return TradeRules.covers(o, credits: self.pilot.credits, cargo: self.tradeableCargo(), outfits: self.pilot.outfits)
                ? nil : "You don't have everything in that offer."
        }
        nb.trade.swapCheck = { [weak self] give, receive in
            guard let self, let galaxy = self.galaxy else { return "Not in a game." }
            guard TradeRules.covers(give, credits: self.pilot.credits, cargo: self.tradeableCargo(), outfits: self.pilot.outfits)
            else { return "You no longer hold everything you offered." }
            let incoming = receive.cargo.values.reduce(0, +)
            let outgoing = give.cargo.values.reduce(0, +)
            var p = self.pilot
            p.cargo = self.tradeCargo()
            if incoming > 0, PilotEconomy.cargoUsed(p) - outgoing + incoming > PilotEconomy.cargoCapacity(p, galaxy: galaxy) {
                return "Not enough room in your hold for their cargo."
            }
            return nil
        }
        nb.trade.commit = { [weak self] give, receive in self?.applyTrade(give: give, receive: receive) }
    }

    private func applyTrade(give: TradeOffer, receive: TradeOffer) {
        if dockedSpobID == nil, let w = world { pilot.cargo = w.player.cargo }
        var credits = pilot.credits, cargo = pilot.cargo, outfits = pilot.outfits
        TradeRules.apply(give: give, receive: receive, credits: &credits, cargo: &cargo, outfits: &outfits)
        pilot.credits = credits; pilot.cargo = cargo; pilot.outfits = outfits
        if let galaxy { PilotEconomy.clampOwnedOutfitsToLimits(&pilot, galaxy: galaxy) }
        if dockedSpobID == nil { world?.player.cargo = pilot.cargo }
        post("Trade complete.")
        _ = autosave(.event)
    }

    private func tradeItemName(cargo id: Int) -> String {
        guard let game else { return "\(id)" }
        return Commodity.standard(cargoID: id).map { game.commodityName($0) } ?? game.junk(id)?.name ?? "Cargo \(id)"
    }

    private func tradeItemName(outfit id: Int) -> String {
        game?.outfit(id)?.outfitterDisplayName ?? "Outfit \(id)"
    }

    private func namedOffer(_ o: Any?) -> [String: Any] {
        var d = (o as? [String: Any]) ?? [:]
        d["cargo"] = ((d["cargo"] as? [[String: Any]]) ?? []).map { r -> [String: Any] in
            var r = r; r["name"] = tradeItemName(cargo: (r["id"] as? Int) ?? -1); return r }
        d["outfits"] = ((d["outfits"] as? [[String: Any]]) ?? []).map { r -> [String: Any] in
            var r = r; r["name"] = tradeItemName(outfit: (r["id"] as? Int) ?? -1); return r }
        return d
    }

    @Callable(autoSnakeCase: true)
    func netTradeInvite(peerId: Int) -> String {
        guard let nb = netBridge, !nb.closed else { return "Not in a game." }
        return nb.trade.invite(String(peerId)) ?? ""
    }

    @Callable(autoSnakeCase: true)
    func netTradeRespond(peerId: Int, accept: Bool) {
        guard let nb = netBridge, nb.trade.incoming?.id == String(peerId) else { return }
        nb.trade.respond(accept: accept)
    }

    @Callable(autoSnakeCase: true)
    func netTradeOffer(offerJson: String) -> String {
        guard let nb = netBridge, !nb.closed else { return "Not in a game." }
        guard let o = NetBridge.parseOffer(offerJson) else { return "Bad offer." }
        return nb.trade.setOffer(o) ?? ""
    }

    /// Both confirmed commits. "" = ok, else the reason.
    @Callable(autoSnakeCase: true)
    func netTradeAccept(accepted: Bool) -> String {
        guard let nb = netBridge, !nb.closed else { return "Not in a game." }
        return nb.trade.setAccepted(accepted) ?? ""
    }

    @Callable(autoSnakeCase: true)
    func netTradeCancel() { netBridge?.trade.cancel() }

    @Callable(autoSnakeCase: true)
    func netTradeState() -> String {
        guard let nb = netBridge else { return NetBridge.json(["open": false, "allowed": false, "invite": NSNull()] as [String: Any]) }
        var o = nb.tradeStateObject()
        o["my_offer"] = namedOffer(o["my_offer"])
        o["their_offer"] = namedOffer(o["their_offer"])
        return NetBridge.json(o)
    }

    /// {credits, cargo:[{id,name,tons}], outfits:[{id,name,count}]}.
    @Callable(autoSnakeCase: true)
    func netTradeInventory() -> String {
        let cargo = tradeableCargo().sorted { $0.key < $1.key }
            .map { ["id": $0.key, "name": tradeItemName(cargo: $0.key), "tons": $0.value] as [String: Any] }
        let outfits = pilot.outfits.filter { $0.value > 0 }.sorted { $0.key < $1.key }
            .map { ["id": $0.key, "name": tradeItemName(outfit: $0.key), "count": $0.value] as [String: Any] }
        return NetBridge.json(["credits": pilot.credits, "cargo": cargo, "outfits": outfits] as [String: Any])
    }

    /// {plugins:[{id,name,contentHash,tc}], tc, addons, sig, count} in load order.
    @Callable(autoSnakeCase: true)
    func netPluginInfo() -> String { NetBridge.json(NetBridge.pluginInfo()) }

    /// {plugins:[{id,name,contentHash}], signature, count}.
    @Callable(autoSnakeCase: true)
    func netReadyManifest() -> String { NetBridge.manifestJSON(NetBridge.currentManifest()) }

    @Callable(autoSnakeCase: true) func renderAlpha() -> Double { interpolationAlpha }


    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

    private func renderPosition(of s: Ship) -> Vec2 {
        Vec2(lerp(s.renderPrevPosition.x, s.position.x, interpolationAlpha),
             lerp(s.renderPrevPosition.y, s.position.y, interpolationAlpha))
    }

    private func renderAngle(of s: Ship) -> Double {
        s.renderPrevAngle + angleDelta(from: s.renderPrevAngle, to: s.angle) * interpolationAlpha
    }

    private func renderPosition(of p: Projectile) -> Vec2 {
        Vec2(lerp(p.renderPrevPosition.x, p.position.x, interpolationAlpha),
             lerp(p.renderPrevPosition.y, p.position.y, interpolationAlpha))
    }


    /// Effect rows are an explicit allow-list.
    private func collectEvents(from world: World) {
        for event in world.events {
            if case let .shipDying(entityID, at, boomID) = event {
                sound.deaths.begin(entityID: entityID, at: at, boomID: boomID, game: game)
            } else {
                sound.pending.append(contentsOf: SoundCues.cues(for: event, game: game))
                if case .playerDying = event, let w = self.world {
                    sound.playerDeaths += 1
                    sound.deaths.begin(entityID: -sound.playerDeaths, at: w.player.position,
                                       boomID: w.player.explosionBoomID, game: game)
                }
            }
            interactionsNote(event)       // tribute / lost escort -> pilot
            storyNote(event)              // mission ship goals / losses, fail-if-disabled
            gapsNote(event)               // scans, eject, pod respawn, game over
            polishNote(event)             // original STR# 2002 status lines
            flightVisuals.bodies = world.systemContext.bodies
            flightVisuals.note(event: event, game: game)   // weapon-glow flare on fire
            if case let .combatChatter(soundID) = event { sound.chatterSoundID = soundID }
            pendingEventNames.append(String(String(describing: event).prefix { $0 != "(" }))

            func push(_ kind: Float, _ at: Vec2, _ p0: Float, _ p1: Float = 0,
                      _ r: Float = 1, _ g: Float = 1, _ b: Float = 1) {
                self.pendingEffects.append(contentsOf: [kind, Float(at.x), Float(at.y), p0, p1, r, g, b])
            }

            switch event {
            case let .explosion(at, radius, _, boomID):
                push(0, at, Float(radius), Float(boomID ?? -1))
            case let .shieldHit(at, weaponID):
                push(1, at, Float(weaponID), 0, 0.45, 0.70, 1.0)
            case let .armorHit(at, weaponID):
                push(2, at, Float(weaponID), 0, 1.0, 0.65, 0.30)
            case let .asteroidDebris(at, color, count):
                push(3, at, Float(count), 0,
                     Float(color.r) / 255, Float(color.g) / 255, Float(color.b) / 255)
            case let .shipDying(_, at, boomID):
                push(4, at, Float(boomID ?? -1))
            case let .shipDestroyed(_, shipTypeID, at):
                push(5, at, Float(shipTypeID))
            case let .weaponFired(_, at, heading, _, weaponID):
                push(6, at, Float(heading), Float(weaponID))
            case let .shipDisabled(_, at):
                push(7, at, 0)
            case .playerDying:
                if let w = self.world { push(4, w.player.position, Float(w.player.explosionBoomID ?? -1), 1) }
            case let .areaBlast(at, blastRadius):
                push(8, at, Float(blastRadius))
            default:
                break   // everything else is narrative, not visual — names only
            }
        }
    }


    /// Interpolated, or the camera judders at 30 Hz.
    @Callable(autoSnakeCase: true) func playerPosition() -> Vector2 {
        guard let p = world?.player else { return Vector2(x: 0, y: 0) }
        let r = renderPosition(of: p)
        return Vector2(x: Float(r.x), y: Float(r.y))
    }

    @Callable(autoSnakeCase: true) func playerVelocity() -> Vector2 {
        guard let p = world?.player else { return Vector2(x: 0, y: 0) }
        return Vector2(x: Float(p.velocity.x), y: Float(p.velocity.y))
    }

    /// Radians, 0 = north, clockwise.
    @Callable(autoSnakeCase: true) func playerAngle() -> Double {
        guard let p = world?.player else { return 0 }
        return renderAngle(of: p)
    }

    /// While docked, `pilot` owns fuel and hull; nil in flight.
    private func dockedStats() -> (fuel: Double, maxFuel: Double, shield: Double, maxShield: Double,
                                   armor: Double, maxArmor: Double)? {
        guard dockedSpobID != nil, let galaxy, let lo = PilotEconomy.loadout(pilot, galaxy: galaxy) else { return nil }
        return (pilot.fuel.map { min($0, lo.maxFuel) } ?? lo.maxFuel, lo.maxFuel,
                pilot.shield.map { min($0, lo.maxShield) } ?? lo.maxShield, lo.maxShield,
                pilot.armor.map { min($0, lo.maxArmor) } ?? lo.maxArmor, lo.maxArmor)
    }

    @Callable(autoSnakeCase: true) func playerShieldFraction() -> Double {
        if let d = dockedStats() { return d.maxShield > 0 ? max(0, min(1, d.shield / d.maxShield)) : 0 }
        guard let p = world?.player, p.maxShield > 0 else { return 0 }
        return max(0, min(1, p.shield / p.maxShield))
    }

    @Callable(autoSnakeCase: true) func playerArmorFraction() -> Double {
        if let d = dockedStats() { return d.maxArmor > 0 ? max(0, min(1, d.armor / d.maxArmor)) : 0 }
        guard let p = world?.player, p.maxArmor > 0 else { return 0 }
        return max(0, min(1, p.armor / p.maxArmor))
    }

    @Callable(autoSnakeCase: true) func playerIsAlive() -> Bool {
        world?.player.isAlive ?? false
    }


    @Callable(autoSnakeCase: true) func shipCount() -> Int {
        guard let world = self.world else { return 0 }
        return 1 + world.npcs.filter { $0.isAlive }.count
    }

    /// `[x, y, angle, kind]` per ship, player first; kind 0 player, 1 NPC, 2 disabled.
    @Callable(autoSnakeCase: true) func shipTransforms() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []

        func push(_ x: Double, _ y: Double, _ a: Double, _ kind: Float) {
            flat.append(Float(x)); flat.append(Float(y)); flat.append(Float(a)); flat.append(kind)
        }

        let p = world.player
        let pr = renderPosition(of: p)
        push(pr.x, pr.y, renderAngle(of: p), 0)
        for npc in world.npcs where npc.isAlive {
            let r = renderPosition(of: npc)
            push(r.x, r.y, renderAngle(of: npc), npc.disabled ? 2 : 1)
        }
        return PackedFloat32Array(flat)
    }

    /// Same order as `shipTransforms()`. autoSnakeCase would mangle "IDs" into "i_ds".
    @Callable(explicitName: "ship_ids") func shipIDs() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = [Int32(world.player.entityID)]
        for npc in world.npcs where npc.isAlive { flat.append(Int32(npc.entityID)) }
        return PackedInt32Array(flat)
    }

    /// Same order as `shipTransforms()`: 0 hostile, 1 neutral, 2 friendly/escort, 3 disabled, 4 self.
    @Callable(autoSnakeCase: true) func shipRelationships() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = [4]
        for npc in world.npcs where npc.isAlive {
            flat.append(relationship(of: npc, in: world))
        }
        return PackedInt32Array(flat)
    }

    private func relationship(of npc: Ship, in world: World) -> Int32 {
        if npc.disabled { return 3 }
        if world.isPlayerEscort(npc) { return 2 }
        if world.isEffectivelyHostileToPlayer(npc) { return 0 }
        return 1
    }


    @Callable(autoSnakeCase: true) func selectNearestTarget(hostileOnly: Bool) -> Int {
        world?.selectNearestTarget(hostileOnly: hostileOnly)?.entityID ?? -1
    }

    @Callable(autoSnakeCase: true) func selectTarget(id: Int) -> Bool {
        world?.selectTarget(id: id) != nil
    }

    @Callable(autoSnakeCase: true) func clearPlayerTarget() {
        world?.clearPlayerTarget()
    }

    @Callable(autoSnakeCase: true) func playerTargetID() -> Int {
        guard let world = self.world, let tid = world.player.currentTargetID,
              let t = world.ship(id: tid), t.isAlive else { return -1 }
        return tid
    }

    private var lockedTarget: Ship? {
        guard let world = self.world, let tid = world.player.currentTargetID,
              let t = world.ship(id: tid), t.isAlive else { return nil }
        return t
    }

    @Callable(autoSnakeCase: true) func targetName() -> String { lockedTarget?.name ?? "" }

    @Callable(autoSnakeCase: true) func targetShieldFraction() -> Double {
        guard let t = lockedTarget, t.maxShield > 0 else { return 0 }
        return max(0, min(1, t.shield / t.maxShield))
    }

    @Callable(autoSnakeCase: true) func targetArmorFraction() -> Double {
        guard let t = lockedTarget, t.maxArmor > 0 else { return 0 }
        return max(0, min(1, t.armor / t.maxArmor))
    }

    @Callable(autoSnakeCase: true) func targetIsHostile() -> Bool {
        guard let world = self.world, let t = lockedTarget else { return false }
        return world.isEffectivelyHostileToPlayer(t)
    }

    @Callable(autoSnakeCase: true) func targetDistance() -> Double {
        guard let world = self.world, let t = lockedTarget else { return 0 }
        return (t.position - world.player.position).length
    }


    @Callable(autoSnakeCase: true) func hasSecondaryWeapon() -> Bool {
        !(world?.player.secondaryWeaponIDs.isEmpty ?? true)
    }

    @Callable(autoSnakeCase: true) func secondaryWeaponName() -> String {
        world?.player.effectiveSecondaryMount?.spec.name ?? ""
    }

    @Callable(autoSnakeCase: true) func secondaryWeaponAmmo() -> Int {
        world?.player.effectiveSecondaryMount?.ammo ?? 0
    }

    @Callable(autoSnakeCase: true) func secondaryWeaponCooldownFraction() -> Double {
        guard let mount = world?.player.effectiveSecondaryMount, mount.spec.reloadSeconds > 0 else { return 0 }
        return max(0, min(1, mount.cooldown / mount.spec.reloadSeconds))
    }

    @Callable(autoSnakeCase: true) func cycleSecondaryWeapon(forward: Bool) -> String {
        guard let player = world?.player, !player.secondaryWeaponIDs.isEmpty else { return "" }
        player.cycleSecondary(forward: forward)
        return player.effectiveSecondaryMount?.spec.name ?? ""
    }


    @Callable(autoSnakeCase: true) func effectiveSensorRange(baseRange: Double) -> Double {
        guard let world = self.world else { return baseRange }
        return world.effectiveSensorRange(baseRange, for: world.player)
    }


    @Callable(autoSnakeCase: true) func playerFuelFraction() -> Double {
        guard let p = world?.player, p.maxFuel > 0 else { return 0 }
        return max(0, min(1, p.fuel / p.maxFuel))
    }

    @Callable(autoSnakeCase: true) func playerJumpsRemaining() -> Int {
        guard let p = world?.player else { return 0 }
        return Int((p.fuel / ShipFuel.perJump).rounded(.down))
    }


    /// The nearest body the player could conceivably land on right now, in
    /// reach regardless of speed — mirrors `GameScene.updateLanding`'s
    /// distance/reach test (`body.radius + 70`, not `+55`: matches where
    /// takeoff/dock-load placement actually sets the ship down). Only
    /// `isLandable` bodies count, not hypergates/wormholes — gate travel is a
    /// separate flow (see the hypergate code).
    private func nearestReachableLandTarget() -> (id: Int, name: String)? {
        guard let world = self.world else { return nil }
        var bestID: Int?
        var bestDist = Double.greatestFiniteMagnitude
        var bestReach = 0.0
        for body in world.systemContext.bodies where body.isLandable {
            let d = (body.position - world.player.position).length
            if d < bestDist { bestDist = d; bestID = body.id; bestReach = body.radius + 70 }
        }
        guard let id = bestID, bestDist <= bestReach else { return nil }
        return (id, game?.spob(id)?.name ?? "")
    }

    /// Speed limit 130 u/s.
    @Callable(autoSnakeCase: true) func canLandNow() -> Bool {
        guard let world = self.world, nearestReachableLandTarget() != nil else { return false }
        return world.player.velocity.length <= 130
    }

    @Callable(autoSnakeCase: true) func nearestLandableSpobID() -> Int {
        nearestReachableLandTarget()?.id ?? -1
    }

    @Callable(autoSnakeCase: true) func nearestLandableName() -> String {
        nearestReachableLandTarget()?.name ?? ""
    }

    @Callable(autoSnakeCase: true) func isLanded() -> Bool { dockedSpobID != nil }

    @Callable(autoSnakeCase: true) func landedSpobID() -> Int { dockedSpobID ?? -1 }

    @Callable(autoSnakeCase: true) func attemptLand() -> Bool {
        guard canLandNow(), let target = nearestReachableLandTarget() else { return false }
        touchDown(spobID: target.id, chargeFee: false)
        return true
    }

    private func touchDown(spobID: Int, chargeFee: Bool) {
        if training != nil {
            training?.landed = true
            post("Docking clamps engaged — nicely done, Captain.")
            return
        }
        // Hand cargo and fuel back to the pilot before the spaceport reads it, or flight takings are lost at `launch()`.
        if let ship = world?.player { pilot.cargo = ship.cargo; pilot.fuel = ship.fuel }
        if let ship = world?.player, let game { Munitions.record(ship, into: &pilot, game: game) }
        syncLiveStanding()
        // EC-05: full fee, waived when dominated.
        if chargeFee, let spob = game?.spob(spobID) {
            let fee = LandedServices.landingFee(spob: spob, state: pilot)
            if fee > 0 { pilot.credits = max(0, pilot.credits - fee) }
        }
        storyLeavingSystem()                      // surviving aux ships go back to their budgets
        dockedSpobID = spobID
        syncNetLanded()
        sound.pending.append(SoundCues.docking)   // .shipLanded for entity 0: snd 390
        // 0x00455e10: uninhabited landing also plays snd 151.
        if let spob = game?.spob(spobID), spob.isUninhabited { beep(2) }
        pilot.landedSpob = spobID
        // 0x00443780.
        if let engine = storyEngine() {
            engine.playerLanded(onSpob: spobID)
            storyCommit(engine)
        }
        visitDays = SpaceportVisitDays()
        outfitterOwnedAtOpen = nil
        // oütf ModType 19, skipped at uninhabited stellars.
        if let galaxy, let spob = game?.spob(spobID) {
            SpaceportShops.autoRecharge(&pilot, spob: spob, galaxy: galaxy)
        }
        _ = autosave(.land)           // `frequentAutosave` only; the original saves on leaving
    }

    @Callable(autoSnakeCase: true) func launch() -> Bool {
        guard let spobID = dockedSpobID, let game = self.game, let galaxy = self.galaxy,
              let sysID = currentSystemID else { return false }
        // UI-01: the launch save, still docked here, is the restore point.
        pilot.landedSpob = spobID
        // FL-05: dock-and-launch tick, +1 outfitter, +4 ship purchase.
        gapsDeparting(from: spobID)   // escort sales / upgrades, one payroll period (EC-22, EC-20)
        let days = visitDays.departureDays
        visitDays = SpaceportVisitDays()
        storyBindHooks()
        let story = StoryEngine(game: game, player: pilot, services: storyState.services)
        story.advanceDays(days)
        pilot = story.player
        autosave(.launch)
        // Deadlines that ran out while docked fail now; a staged `Q` is handed back.
        var launchMessage: String?
        if let engine = storyEngine() {
            launchMessage = engine.playerLaunched()
            pilot = engine.player
        }
        // Rebuild from `pilot`, since docked transactions only change it.
        let player = galaxy.makeLoadedShip(pilot.shipType, extraOutfits: pilot.outfits, at: Vec2(),
                                            includeDefaultItems: false,
                                            includeHullWeapons: false)
            ?? world?.player ?? Ship(name: "Player", stats: ShipStats(speed: 300, acceleration: 300, turnRate: 100))
        player.cargo = pilot.cargo
        // UI-02: owned fighters, not a free full load.
        Munitions.loadCarriedFighters(into: player, state: pilot, game: game)
        player.fuel = pilot.fuel.map { min($0, player.maxFuel) } ?? player.maxFuel
        // A `M`/`N` op fired while docked moves the takeoff.
        let (w, _) = makeConfiguredWorld(game: game, systemID: currentSystemID ?? sysID, player: player, galaxy: galaxy)
        let ctx = w.systemContext
        // As 0x00455e10: the stellar's centre, at rest, random whole-degree heading, shields and armor refilled.
        if let body = ctx.bodies.first(where: { $0.id == spobID }) {
            player.position = body.position
            player.angle = Double(w.rng.range(360)) * .pi / 180
            player.velocity = Vec2()
            player.shield = player.maxShield
            player.armor = player.maxArmor
        } else {
            player.position = ctx.center + Vec2(0, -700)
        }
        player.currentTargetID = nil
        self.world = w
        dockedSpobID = nil
        syncNetLanded()
        pilot.landedSpob = nil
        resetFrameState()
        // 0x00456134, UI-11: a staged `Q` replaces it (snd 154, 0x1f4 calls), else #55-60.
        if let launchMessage {
            if !launchMessage.isEmpty {
                beep(5)
                post(launchMessage, rawCalls: OriginalText.Duration.missionQuote)
            }
        } else if travelHints.launched() {
            // 0x00456134: below hint state 3 the line is skipped and state resets to -1, so a fresh pilot sees the hint at every launch.
            post(StatusLineBackend.launch(game: game, pilot: pilot, spobID: spobID))
        }
        return true
    }

    private var dockedSpob: SpobRes? {
        guard let id = dockedSpobID else { return nil }
        return game?.spob(id)
    }

    private func market() -> [(commodity: Commodity, level: PriceLevel, price: Int)] {
        guard let game = self.game, let spob = dockedSpob else { return [] }
        return game.commodityMarket(at: spob)
    }

    @Callable(autoSnakeCase: true) func playerCredits() -> Int { pilot.credits }
    @Callable(autoSnakeCase: true) func cargoFreeTons() -> Int {
        guard let galaxy = self.galaxy else { return 0 }
        return PilotEconomy.cargoFree(pilot, galaxy: galaxy)
    }
    @Callable(autoSnakeCase: true) func cargoCapacityTons() -> Int {
        guard let galaxy = self.galaxy else { return 0 }
        return PilotEconomy.cargoCapacity(pilot, galaxy: galaxy)
    }

    @Callable(autoSnakeCase: true) func commodityCount() -> Int { market().count }

    @Callable(autoSnakeCase: true) func commodityName(index: Int) -> String {
        let m = market()
        guard index >= 0, index < m.count else { return "" }
        return game?.commodityName(m[index].commodity) ?? m[index].commodity.fallbackName
    }

    @Callable(autoSnakeCase: true) func commodityPrice(index: Int) -> Int {
        let m = market()
        guard index >= 0, index < m.count else { return 0 }
        return m[index].price
    }

    @Callable(autoSnakeCase: true) func commodityHeld(index: Int) -> Int {
        guard let galaxy = self.galaxy else { return 0 }
        let m = market()
        guard index >= 0, index < m.count else { return 0 }
        return PilotEconomy.held(pilot, cargo: m[index].commodity.cargoID, game: galaxy.game)
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func buyCommodity(index: Int, tons: Int) -> Int {
        guard let galaxy = self.galaxy else { return 0 }
        let m = market()
        guard index >= 0, index < m.count else { return 0 }
        let free = PilotEconomy.cargoFree(pilot, galaxy: galaxy)
        return PilotEconomy.buyCommodity(&pilot, m[index].commodity, tons: tons, unitPrice: m[index].price, cargoFree: free)
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func sellCommodity(index: Int, tons: Int) -> Int {
        guard let galaxy = self.galaxy else { return 0 }
        let m = market()
        guard index >= 0, index < m.count else { return 0 }
        return PilotEconomy.sellCommodity(&pilot, m[index].commodity, tons: tons, unitPrice: m[index].price,
                                          game: galaxy.game)
    }

    // Map and jump are shared code; `World.playerJump` flies it, `advanceHyperjump` completes it.

    private var nav = NavState()

    private func navigator() -> StarMapNavigator? {
        guard let game else { return nil }
        return StarMapNavigator(game: game, hidden: nav.hidden, visibilityKnown: true)
    }

    /// 0x00432470: drops or replaces hidden route hops.
    private func refreshNavVisibility() {
        guard let game else { return }
        let hidden = game.hiddenSystemIDs(for: pilot)
        nav.hidden = hidden
        let nv = StarMapNavigator(game: game, hidden: hidden, visibilityKnown: true)
        nav.route.revalidate(isVisible: { !hidden.contains($0) }, resolveVisible: { nv.resolveVisible($0) })
    }

    private func knownSets() -> (explored: Set<Int>, charted: Set<Int>) {
        (pilot.exploredSystems, pilot.chartedSystems ?? [])
    }

    @Callable(autoSnakeCase: true) func navRefresh() { refreshNavVisibility() }

    @Callable(autoSnakeCase: true) func navCurrentSystem() -> Int { currentSystemID ?? -1 }

    @Callable(autoSnakeCase: true) func navStride() -> Int { 8 }

    /// `[id, x, y, visibility, r, g, b, govt]`; +y down. visibility 1 adjacent (unnamed), 2 charted, 3 explored.
    @Callable(autoSnakeCase: true) func navSystems() -> PackedFloat32Array {
        guard let game, let nv = navigator() else { return PackedFloat32Array() }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        let palette = GovernmentMapPalette(game: game)
        var flat: [Float] = []
        for s in game.systems() where !nav.hidden.contains(s.id) {
            let vis: Float
            switch StarMapNavigator.visibility(of: s.id, explored: known.explored, adjacent: adjacent, charted: known.charted) {
            case .unknown: continue
            case .adjacent: vis = 1
            case .chartered: vis = 2
            case .explored: vis = 3
            }
            let c = palette.color(for: s.government)
            flat += [Float(s.id), Float(s.x), Float(s.y), vis, Float(c[0]), Float(c[1]), Float(c[2]), Float(s.government)]
        }
        return PackedFloat32Array(flat)
    }

    @Callable(autoSnakeCase: true) func navLinks() -> PackedInt32Array {
        guard let game, let nv = navigator() else { return PackedInt32Array() }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        func drawn(_ id: Int) -> Bool {
            !nav.hidden.contains(id) && StarMapNavigator.visibility(
                of: id, explored: known.explored, adjacent: adjacent, charted: known.charted) != .unknown
        }
        var flat: [Int32] = []
        for s in game.systems() where drawn(s.id) {
            for link in nv.visibleNeighbors(s.id) where link > s.id && drawn(link) {
                flat += [Int32(s.id), Int32(link)]
            }
        }
        return PackedInt32Array(flat)
    }

    @Callable(autoSnakeCase: true) func navSystemName(id: Int) -> String {
        guard let game, let s = game.system(id) else { return "" }
        let known = knownSets()
        return known.explored.contains(id) || known.charted.contains(id) ? s.displayName : ""
    }

    @Callable(autoSnakeCase: true) func navSystemGovernment(id: Int) -> String {
        guard let game, let s = game.system(id), s.government >= 0 else { return "" }
        let known = knownSets()
        guard known.explored.contains(id) || known.charted.contains(id) else { return "" }
        return game.govt(s.government)?.name ?? ""
    }

    @Callable(autoSnakeCase: true) func navMaxJumpHops() -> Int {
        guard let galaxy else { return 1 }
        return PilotEconomy.maxJumpHops(pilot, galaxy: galaxy)
    }

    // UI-05: click arms a linked system, Shift+click extends; `nav_plot_course` is the enhancement.

    @Callable(autoSnakeCase: true) func navClick(id: Int) -> Bool {
        guard let nv = navigator(), let cur = currentSystemID else { return false }
        refreshNavVisibility()
        nav.selected = id
        return nav.route.click(id, current: cur, linked: nv.isLinked)
    }

    @Callable(autoSnakeCase: true) func navShiftClick(id: Int) -> Bool {
        guard let nv = navigator(), let cur = currentSystemID else { return false }
        refreshNavVisibility()
        nav.selected = id
        nav.route.shiftClick(id, current: cur, linked: nv.isLinked)
        return nav.route.armed
    }

    @Callable(autoSnakeCase: true) func navPlotCourse(id: Int) -> Bool {
        guard let cur = currentSystemID else { return false }
        refreshNavVisibility()
        nav.selected = id
        guard id != cur else { nav.route.clear(); return true }
        guard let path = navigator()?.shortestPath(from: cur, to: id) else { return false }
        nav.route.set(path, cap: false)
        return true
    }

    @Callable(autoSnakeCase: true) func navClearRoute() { nav.route.clear() }

    @Callable(autoSnakeCase: true) func navRoute() -> PackedInt32Array {
        PackedInt32Array(nav.route.hops.map { Int32($0) })
    }

    @Callable(autoSnakeCase: true) func navRouteArmed() -> Bool { nav.route.armed }

    @Callable(autoSnakeCase: true) func navSelected() -> Int { nav.selected ?? -1 }

    @Callable(autoSnakeCase: true) func navNextJumpHops() -> Int {
        nav.route.armed ? min(navMaxJumpHops(), nav.route.hops.count) : 0
    }


    /// Returns the refusal text (STR# 2002 #29 no course, #10 no fuel, #42 too close), "" if engaged or silent: check `hyperjump_active`.
    @Callable(autoSnakeCase: true) func beginHyperjump() -> String {
        guard let world, let game, let galaxy, let cur = currentSystemID,
              dockedSpobID == nil, world.playerJump == nil, nav.quick == nil else { return "" }
        refreshNavVisibility()
        let text = OriginalText(game: game)
        let hops = navNextJumpHops()
        guard hops > 0 else { return text.misc(29) }
        let p = world.player
        guard p.fuel >= ShipFuel.perJump else { return text.misc(10) }
        let radius = PilotEconomy.hyperspaceNoJumpRadius(pilot, galaxy: galaxy)
        switch world.hyperspaceRefusal(noJumpRadius: radius) {
        case nil: break
        case .silent?: return ""
        case .tooCloseToCentre?: return text.misc(42)
        }
        let route = nav.route.hops
        // A9: turns toward the first hop even on a multi-jump.
        let bearing = StarMapNavigator.outboundHeading(game: game, from: cur, to: route[0])
        let fastJump = PilotEconomy.hasInstantJump(pilot, galaxy: galaxy)
        if plumbing.enhancements.quickHyperjump {
            nav.quick = QuickHyperjump(outboundHeading: bearing, instant: fastJump,
                                       speed: PilotEconomy.jumpSpeedFactor(pilot, galaxy: galaxy))
            nav.quickFlash = 0; nav.quickStreak = 0; nav.quickStretch = 1
        } else {
            world.playerJump = PlayerHyperjump(
                bearing: bearing, fastJump: fastJump,
                soundTicks60: galaxy.hyperspaceWarpUpSoundTicks60,
                soundTicks60X2: galaxy.hyperspaceWarpUp2xSoundTicks60,
                multiplier: galaxy.jumpDurationMultiplier(hull: p.shipTypeID))
            if let line = world.strandedFighterWarning(game: game) { nav.messages.append(line) }   // "Wait for me!" (FL-23)
        }
        nav.pending = PendingHyperjump(destination: route[hops - 1], hops: hops,
                                       passedThrough: Array(route.prefix(max(0, hops - 1))), bearing: bearing)
        return ""
    }

    @Callable(autoSnakeCase: true) func hyperjumpActive() -> Bool { world?.playerJump != nil || nav.quick != nil }

    /// [phase, progress, fadeTriggered, bearing]; phase 0 none, 1 braking, 2 spin-up, 3 fired (fade past progress 55).
    /// Quick jump: 4 align, 5 accelerate, 6 flash, plus flash, streak opacity, stretch.
    @Callable(autoSnakeCase: true) func hyperjumpState() -> PackedFloat32Array {
        if let q = nav.quick {
            let phase: Float
            switch q.phase {
            case .align: phase = 4
            case .accelerate: phase = 5
            case .flash: phase = 6
            }
            return PackedFloat32Array([phase, 0, 0, Float(q.outboundHeading),
                                       Float(nav.quickFlash), Float(nav.quickStreak), Float(nav.quickStretch)])
        }
        guard let jump = world?.playerJump else { return PackedFloat32Array([0, 0, 0, 0]) }
        let phase: Float
        switch jump.phase {
        case .brake: phase = 1
        case .spinUp: phase = 2
        case .fired, .collapsed: phase = 3
        }
        return PackedFloat32Array([phase, Float(jump.progress), jump.fadeTriggered ? 1 : 0, Float(jump.bearing)])
    }

    @Callable(autoSnakeCase: true) func takeJumpArrival() -> String {
        defer { nav.arrivedIn = nil }
        return nav.arrivedIn ?? ""
    }

    /// 0.35 after a quick jump, 0 = original fade.
    @Callable(autoSnakeCase: true) func jumpArrivalFade() -> Double { nav.arrivalFade }

    /// -1 unless the quick-jump charge loop is sounding.
    @Callable(autoSnakeCase: true) func hyperspaceChargeLoopSound() -> Int {
        nav.quick?.chargeLoopSounding == true ? SoundCues.hyperspaceChargeID : -1
    }

    @Callable(autoSnakeCase: true) func drainNavMessages() -> PackedStringArray {
        defer { nav.messages.removeAll() }
        return PackedStringArray(nav.messages)
    }

    /// The quick jump fires as its white-out peaks.
    private func advanceQuickHyperjump(_ frame: QuickHyperjump.Frame?) {
        guard nav.quick != nil else { return }
        guard let world, world.player.isAlive, let plan = nav.pending else {
            nav.quick = nil; nav.pending = nil; return
        }
        guard frame?.commit == true else { return }
        nav.quick = nil                                         // the charge loop is cut with it
        nav.arrivalFade = QuickHyperjump.arriveFadeSeconds
        completeHyperjump(plan)
    }

    private func advanceHyperjump() {
        guard let world, let jump = world.playerJump else { return }
        guard world.player.isAlive, let plan = nav.pending else {
            world.playerJump = nil; nav.pending = nil; return
        }
        switch jump.phase {
        case .fired:
            nav.arrivalFade = 0
            completeHyperjump(plan)
        case .collapsed:
            // STR# 2002 #35: no system change.
            world.playerJump = nil
            nav.pending = nil
            sound.board.stop(soundID: SoundCues.hyperspaceChargeID)
            sound.board.stop(soundID: SoundCues.warpUp2xID)
            sound.pending.append(SoundCues.hyperspaceArrive)
            if let game { nav.messages.append(OriginalText(game: game).misc(35)) }
        case .brake, .spinUp: break
        }
    }

    /// Reuses the player ship (fuel, damage, cargo carry), placed per FL-13.
    private func completeHyperjump(_ plan: PendingHyperjump) {
        guard let world, let game, let galaxy, let nv = navigator() else { return }
        let ship = world.player
        syncLiveStanding()                           // the about-to-be-discarded world holds the legal record
        storyLeavingSystem()                         // surviving aux ships go back to their budgets
        let abandonedFighters = world.returnJumpingFighters()   // rides on the arrival line (UI-11)
        // AI-38: disabled escorts are lost; `respawn` consumes the rest on rebuild.
        interact.messages += interact.escorts.carryThroughJump(world: world, pilot: &pilot, game: game, via: .jump)
        let escortDays = world.attachedShipsTravelDays(galaxy: galaxy)
        ship.consumeJumpFuel()                       // one jump, however many hops (FL-06)
        nav.route.arrive(at: plan.destination, crossing: plan.hops, linked: nv.isLinked)
        nav.selected = nil
        pilot.cargo = ship.cargo
        let jumpDays = HyperjumpCommit.apply(&pilot, game: game, galaxy: galaxy, destination: plan.destination,
                              passedThrough: plan.passedThrough, shipFuel: ship.fuel, extraDays: escortDays,
                              services: storyState.services)
        gapsPayEscorts(periods: jumpDays)            // one payroll period per travel day (EC-20)
        // After the jump's days, so expired deadlines fail now.
        storyBindHooks()
        if !pilot.activeMissions.isEmpty, let engine = storyEngine() {
            engine.missionFlightPass()
            pilot = engine.player
        }

        let (w, _) = makeConfiguredWorld(game: game, systemID: plan.destination, player: ship, galaxy: galaxy)
        w.previousSystemBearing = plan.bearing + .pi   // AI-14: mission ships jump in from where we came
        w.placePlayerAtHyperspaceArrival(bearing: plan.bearing)
        ship.currentTargetID = nil
        ship.wantsToDepart = false
        self.world = w
        self.intent = ControlIntent()
        currentSystemID = plan.destination
        pilot.currentSystem = plan.destination
        nav.pending = nil
        refreshNavVisibility()
        if let nv = navigator() { nav.route.sync(current: plan.destination, linked: nv.isLinked) }
        nav.arrivedIn = game.system(plan.destination)?.displayName ?? ""
        resetFrameState()
        postArrivalLine(systemID: plan.destination, gateID: nil, abandonedFighters: abandonedFighters)
        sound.board.stop(soundID: SoundCues.hyperspaceChargeID)   // the jump cut its Warp up
        sound.board.stop(soundID: SoundCues.warpUp2xID)
        sound.pending.append(SoundCues.hyperspaceArrive)           // arriving: Warp out
        _ = autosave(.jump)                                        // `frequentAutosave` only (UI-01)
    }

    /// World px, half the visible area.
    private var viewHalf = Vec2(320, 300)
    private var dataGen = 0
    private let prewarmer = SpritePrewarmer()

    @Callable(autoSnakeCase: true) func setViewSpan(width: Double, height: Double) {
        viewHalf = Vec2(max(width, 64) / 2, max(height, 64) / 2)
        world?.viewportHalfExtent = viewHalf
    }

    @Callable(autoSnakeCase: true) func dataGeneration() -> Int { dataGen }

    /// Flat `[kind, id, ...]`; `background` decodes on a worker, see `prewarmProgress`.
    @Callable(autoSnakeCase: true) func spriteManifest(systemID: Int, background: Bool) -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        let m = PerfSupport.manifest(game: game, systemID: systemID, playerShip: pilotStarted ? pilot.shipType : nil)
        if background { prewarmer.start(game: game, manifest: m) }
        return PackedInt32Array(m)
    }

    @Callable(autoSnakeCase: true) func prewarmTarget() -> Int {
        if dockedSpobID != nil { return currentSystemID ?? -1 }
        if world?.playerJump != nil || nav.quick != nil, let plan = nav.pending { return plan.destination }
        return -1
    }

    @Callable(autoSnakeCase: true) func prewarmProgress() -> Int { prewarmer.progress }

    // Landed screens: rules are shared Swift; lists cross as JSON.

    /// EC-07: bought this visit sells at full price, the rest at half.
    private var outfitterOwnedAtOpen: [Int: Int]?
    /// Outfitter +1, ship purchase +4.
    private var visitDays = SpaceportVisitDays()

    private func shopContext() -> (game: NovaGame, galaxy: Galaxy, spob: SpobRes)? {
        guard let game, let galaxy, let spob = dockedSpob else { return nil }
        return (game, galaxy, spob)
    }

    private func buttonLabel(_ index: Int, _ fallback: String) -> String {
        let s = game?.stringList(150)?.string(at: index) ?? ""
        return s.isEmpty ? fallback : s
    }

    @Callable(autoSnakeCase: true) func spaceportInfo() -> String {
        guard let c = shopContext() else { return "{}" }
        let s = c.spob
        let maxFuel = SpaceportShops.maxFuel(pilot, galaxy: c.galaxy) ?? 0
        return Self.json([
            "id": s.id, "name": s.name, "description": c.game.descText(s.id),
            "shipyard": s.hasShipyard, "outfitter": s.hasOutfitter, "trade": s.hasCommodityExchange,
            "bar": s.hasBar, "uninhabited": s.isUninhabited,
            "needsRecharge": SpaceportShops.needsRecharge(pilot, spob: s, galaxy: c.galaxy),
            "fuel": SpaceportShops.currentFuel(pilot, galaxy: c.galaxy) / 100, "maxFuel": maxFuel / 100,
            "credits": pilot.credits,
            "labels": [
                "leave": buttonLabel(1, "Leave"), "buy": buttonLabel(2, "Buy"), "sell": buttonLabel(3, "Sell"),
                "buyShip": buttonLabel(4, "Buy Ship"), "done": buttonLabel(5, "Done"),
                "recharge": buttonLabel(6, "Recharge"), "trade": buttonLabel(7, "Trade Center"),
                "outfitter": buttonLabel(8, "Outfitter"), "shipyard": buttonLabel(9, "Shipyard"),
                "bar": buttonLabel(10, "Bar"), "info": buttonLabel(48, "Info"),
            ] as [String: String],
        ] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func spaceportRecharge() -> Int {
        guard let c = shopContext() else { return -1 }
        return SpaceportShops.recharge(&pilot, spob: c.spob, galaxy: c.galaxy) ?? -1
    }

    // kind 0 PICT id, 1 spöb landing, 2 oütf, 3 shïp. -1 = none.

    @Callable(autoSnakeCase: true) func spaceportPictureID(kind: Int, id: Int) -> Int {
        guard let game else { return -1 }
        let pict: Int?
        switch kind {
        case 0: pict = id
        case 1: pict = game.spob(id).map { game.landscapePictID(for: $0) }
        case 2: pict = game.outfit(id).map { game.outfitPictID($0) }
        case 3: pict = game.ship(id).flatMap { game.shipPictID(for: $0) }
        default: pict = nil
        }
        guard let p = pict, game.hasPICT(p) else { return -1 }
        return p
    }

    @Callable(autoSnakeCase: true) func pictInfo(pictID: Int) -> PackedInt32Array {
        guard let s = game?.pictSheet(pictID) else { return PackedInt32Array() }
        return PackedInt32Array([Int32(s.surfaceWidth), Int32(s.surfaceHeight)])
    }

    @Callable(autoSnakeCase: true) func pictRGBA(pictID: Int) -> PackedByteArray {
        guard let s = game?.pictSheet(pictID) else { return PackedByteArray() }
        return PackedByteArray(s.rgba)
    }

    private func tradeRowList() -> [LandedServices.TradeRow] {
        guard let c = shopContext() else { return [] }
        return LandedServices.tradeRows(at: c.spob, state: pilot, game: c.game)
    }

    @Callable(autoSnakeCase: true) func tradeView() -> String {
        guard let c = shopContext() else { return "{}" }
        let rows = tradeRowList()
        let text = OriginalText(game: c.game)
        func misc(_ n: Int, _ fallback: String) -> String { let s = text.misc(n); return s.isEmpty ? fallback : s }
        let shipCap = PilotEconomy.shipCargoCapacity(pilot, galaxy: c.galaxy)
        let fleetCap = PilotEconomy.cargoCapacity(pilot, galaxy: c.galaxy)
        let out: [[String: Any]] = rows.map { r in
            let name = Commodity.standard(cargoID: r.cargoID).map { c.game.commodityName($0) }
                ?? c.game.junk(r.cargoID)?.name ?? "\(r.cargoID)"
            var label = r.level.label
            if r.disaster, let up = LandedServices.disasterRaised(cargoID: r.cargoID, at: c.spob.id, state: pilot, game: c.game) {
                label = misc(up ? 204 : 205, label)
            }
            return ["name": name, "level": r.level.rawValue, "label": label, "price": r.price,
                    "held": PilotEconomy.held(pilot, cargo: r.cargoID, game: c.game)]
        }
        let status = LandedServices.tradeStatus(state: pilot, game: c.game, shipCapacity: shipCap,
                                                fleetCapacity: fleetCap,
                                                junkRows: Set(rows.map(\.cargoID).filter { $0 >= 128 }))
            .replacingOccurrences(of: "\r", with: "\n")
        return Self.json([
            "rows": out, "status": status,
            "disaster": LandedServices.tradeDisasterLine(at: c.spob.id, state: pilot, game: c.game) ?? "",
            "headers": [misc(197, "Commodity"), misc(200, "Price"), misc(shipCap < fleetCap ? 198 : 199, "Hold")],
            "credits": pilot.credits,
        ] as [String: Any])
    }

    /// `prompted` -1 = plain click (10 max), else the typed amount; 32000 gives the ceiling.
    @Callable(autoSnakeCase: true) func tradeQuantity(row: Int, buying: Bool, prompted: Int) -> Int {
        guard let c = shopContext() else { return 0 }
        let rows = tradeRowList()
        guard row >= 0, row < rows.count else { return 0 }
        return LandedServices.tradeQuantity(buying: buying, prompted: prompted < 0 ? nil : prompted,
                                            credits: pilot.credits, price: rows[row].price,
                                            cargoFree: PilotEconomy.cargoFree(pilot, galaxy: c.galaxy),
                                            held: PilotEconomy.held(pilot, cargo: rows[row].cargoID, game: c.game))
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func tradeBuy(row: Int, tons: Int) -> Int {
        guard let c = shopContext() else { return 0 }
        let rows = tradeRowList()
        guard row >= 0, row < rows.count else { return 0 }
        return PilotEconomy.buyCargo(&pilot, id: rows[row].cargoID, tons: min(tons, 32000), unitPrice: rows[row].price,
                                     cargoFree: PilotEconomy.cargoFree(pilot, galaxy: c.galaxy))
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func tradeSell(row: Int, tons: Int) -> Int {
        guard let c = shopContext() else { return 0 }
        let rows = tradeRowList()
        guard row >= 0, row < rows.count else { return 0 }
        return PilotEconomy.sellCargo(&pilot, id: rows[row].cargoID, tons: min(tons, 32000),
                                      unitPrice: rows[row].price, game: c.game)
    }


    /// EC-09: the stock weapon bank becomes owned.
    @Callable(autoSnakeCase: true) func outfitterOpen() {
        PilotEconomy.openOutfitter(&pilot)          // EC-09: the stock weapon bank becomes owned
        outfitterOwnedAtOpen = pilot.outfits
    }

    @Callable(autoSnakeCase: true) func stockBankSize() -> Int {
        guard let bank = pilot.stockBank else { return 0 }
        return bank.keys.reduce(0) { $0 + pilot.bankedCount($1) }
    }

    @Callable(autoSnakeCase: true) func outfitterClose() {
        guard let game else { return }
        PilotEconomy.closeOutfitter(&pilot, game: game)
    }

    private func outfitterOwned(_ id: Int) -> Int? { outfitterOwnedAtOpen.map { $0[id] ?? 0 } }

    @Callable(autoSnakeCase: true) func outfitterState() -> String {
        guard let c = shopContext() else { return "{}" }
        return Self.json(["credits": pilot.credits, "freeMass": PilotEconomy.freeMass(pilot, galaxy: c.galaxy),
                          "cargoUsed": PilotEconomy.cargoUsed(pilot),
                          "cargoCapacity": PilotEconomy.cargoCapacity(pilot, galaxy: c.galaxy)] as [String: Any])
    }

    /// `[{id,name,price,owned,mass,locked,canBuy,canSell,salePrice,plural}]` in display order.
    @Callable(autoSnakeCase: true) func outfitterList() -> String {
        guard let c = shopContext() else { return "[]" }
        let diplomacy = c.galaxy.makeDiplomacy()
        let stock = SpaceportShops.outfitList(game: c.game, spob: c.spob, state: pilot, diplomacy: diplomacy,
                                              owned: pilot.outfits)
        let sellOnly = SpaceportShops.outfitSellOnlyIDs(game: c.game, spob: c.spob, state: pilot, diplomacy: diplomacy)
        let rows: [[String: Any]] = stock.map { o in
            let lock = c.game.lockState(for: o, pilot: pilot, at: c.spob, diplomacy: diplomacy)
            return [
                "id": o.id, "name": o.outfitterDisplayName, "price": PilotEconomy.effectiveCost(pilot, o, galaxy: c.galaxy),
                "owned": PilotEconomy.owned(pilot, outfit: o.id), "mass": o.mass,
                "locked": lock == .locked, "sellOnly": sellOnly.contains(o.id),
                "canBuy": SpaceportShops.canBuyOutfit(o, game: c.game, galaxy: c.galaxy, spob: c.spob, state: pilot,
                                                      diplomacy: diplomacy, sellOnly: sellOnly),
                "canSell": PilotEconomy.canSellOutfit(pilot, o),
                "salePrice": PilotEconomy.outfitSalePrice(pilot, o, galaxy: c.galaxy, ownedAtOpen: outfitterOwned(o.id)),
                "plural": o.lowercasePluralDisplayName,
            ]
        }
        return Self.json(rows)
    }

    @Callable(autoSnakeCase: true) func outfitterDescription(id: Int) -> String {
        game?.descText(id - 128 + 3000) ?? ""
    }

    @Callable(autoSnakeCase: true) func outfitterMax(id: Int, buying: Bool) -> Int {
        guard let c = shopContext(), let o = c.game.outfit(id) else { return 0 }
        if !buying { return PilotEconomy.owned(pilot, outfit: id) }
        guard PilotEconomy.canBuyOutfit(pilot, o, galaxy: c.galaxy) else { return 1 }
        let cost = PilotEconomy.effectiveCost(pilot, o, galaxy: c.galaxy)
        let affordable = cost > 0 ? pilot.credits / cost : Int.max
        let cap = PilotEconomy.maxInstallable(pilot, o, galaxy: c.galaxy)
        return cap > 0 ? min(affordable, max(0, cap - PilotEconomy.owned(pilot, outfit: id))) : affordable
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func outfitterBuy(id: Int, count: Int) -> Int {
        guard let c = shopContext(), let o = c.game.outfit(id) else { return 0 }
        let sellOnly = SpaceportShops.outfitSellOnlyIDs(game: c.game, spob: c.spob, state: pilot,
                                                        diplomacy: c.galaxy.makeDiplomacy())
        guard !sellOnly.contains(id),
              c.game.lockState(for: o, pilot: pilot, at: c.spob, diplomacy: c.galaxy.makeDiplomacy()) == .available
        else { return 0 }
        let n = PilotEconomy.buyOutfit(&pilot, o, count: count, galaxy: c.galaxy)
        if n > 0 { visitDays.outfitTransaction = true }
        return n
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func outfitterSell(id: Int, count: Int) -> Int {
        guard let c = shopContext(), let o = c.game.outfit(id) else { return 0 }
        let n = PilotEconomy.sellOutfit(&pilot, o, count: count, galaxy: c.galaxy, ownedAtOpen: outfitterOwned(id))
        if n > 0 { visitDays.outfitTransaction = true }
        return n
    }


    @Callable(autoSnakeCase: true) func shipyardState() -> String {
        guard let c = shopContext() else { return "{}" }
        return Self.json(["credits": pilot.credits,
                          "tradeIn": SpaceportShops.tradeInValue(pilot, at: c.spob, galaxy: c.galaxy)] as [String: Any])
    }

    /// `price` is net of trade-in.
    @Callable(autoSnakeCase: true) func shipyardList() -> String {
        guard let c = shopContext() else { return "[]" }
        let rows: [[String: Any]] = SpaceportShops.shipyardList(game: c.game, spob: c.spob, state: pilot).map { s in
            ["id": s.id, "name": s.displayName,
             "price": SpaceportShops.netPrice(pilot, of: s, at: c.spob, galaxy: c.galaxy),
             "locked": c.game.lockState(for: s, pilot: pilot) == .locked,
             "canBuy": SpaceportShops.canBuyShip(s, game: c.game, galaxy: c.galaxy, spob: c.spob, state: pilot),
             "current": s.id == pilot.shipType]
        }
        return Self.json(rows)
    }

    @Callable(autoSnakeCase: true) func shipyardInfo(id: Int) -> String {
        guard let c = shopContext(), let s = c.game.ship(id) else { return "{}" }
        let stats: [[String]] = [
            ["Speed", "\(s.speed)"], ["Accel", "\(s.acceleration)"], ["Turn", "\(s.turnRate)"],
            ["Mass", "\(s.mass)"], ["Cargo", "\(s.cargoSpace) t"], ["Free mass", "\(s.freeMass) t"],
            ["Fuel", "\(s.fuelCapacity / 100) jumps"], ["Shield", "\(s.shield)"], ["Armor", "\(s.armor)"],
            ["Guns", "\(s.maxGuns)"], ["Turrets", "\(s.maxTurrets)"], ["Crew", "\(s.crew)"],
        ]
        return Self.json([
            "name": s.displayName, "subtitle": s.subtitle.novaDisplayName,
            "description": SpaceportShops.classDescription(s, game: c.game), "stats": stats,
            "weapons": SpaceportShops.standardWeapons(s, game: c.game),
            "outfits": SpaceportShops.standardOutfits(s, game: c.game),
            "price": SpaceportShops.netPrice(pilot, of: s, at: c.spob, galaxy: c.galaxy),
        ] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func shipyardBuy(id: Int) -> Bool {
        guard let c = shopContext(), let s = c.game.ship(id),
              SpaceportShops.shipyardList(game: c.game, spob: c.spob, state: pilot).contains(where: { $0.id == id })
        else { return false }
        // 0x00492f30, EC-11: starting a purchase redraws that class's roll.
        PilotEconomy.beginShipPurchase(&pilot, s)
        guard SpaceportShops.canBuyShip(s, game: c.game, galaxy: c.galaxy, spob: c.spob, state: pilot)
        else { return false }
        let ok = SpaceportShops.buyShip(&pilot, s, at: c.spob, galaxy: c.galaxy, rolled: true)
        if ok { visitDays.shipPurchase = true }
        return ok
    }

    /// 0x00492f30. {prompt, default}, or "" if unbuyable. The roll redraws only when the prompt closes.
    @Callable(autoSnakeCase: true) func shipyardNamePrompt(id: Int) -> String {
        guard let c = shopContext(), let s = c.game.ship(id),
              SpaceportShops.shipyardList(game: c.game, spob: c.spob, state: pilot).contains(where: { $0.id == id }),
              SpaceportShops.canBuyShip(s, game: c.game, galaxy: c.galaxy, spob: c.spob, state: pilot)
        else { return "" }
        return Self.json(["prompt": PilotFactory.purchasePrompt(s, game: c.game),
                           "default": PilotFactory.purchaseSuggestedName(s)] as [String: Any])
    }

    /// 0x00492f30: the roll redraws even if the purchase fails.
    @Callable(autoSnakeCase: true) func shipyardCommit(id: Int, name: String) -> Bool {
        guard let c = shopContext(), let s = c.game.ship(id) else { return false }
        PilotEconomy.beginShipPurchase(&pilot, s)
        guard SpaceportShops.canBuyShip(s, game: c.game, galaxy: c.galaxy, spob: c.spob, state: pilot)
        else { return false }
        let ok = SpaceportShops.buyShip(&pilot, s, at: c.spob, galaxy: c.galaxy, shipName: name, rolled: true)
        if ok { visitDays.shipPurchase = true }
        return ok
    }

    @Callable(autoSnakeCase: true) func shipyardCancelPurchase(id: Int) {
        guard let s = shopContext()?.game.ship(id) else { return }
        PilotEconomy.beginShipPurchase(&pilot, s)
    }

    // Draining: reading `World.events` directly re-reports events on every unstepped frame (all docked frames).

    /// Case names, so new engine events surface without a bridge change.
    @Callable(autoSnakeCase: true) func drainEvents() -> PackedStringArray {
        let names = pendingEventNames
        pendingEventNames.removeAll(keepingCapacity: true)
        return PackedStringArray(names)
    }

    /// 8 floats: [kind, x, y, p0, p1, r, g, b]; world space, rgb 0-1.
    /// 0 explosion (radius, bööm), 1 shield hit, 2 armor hit (wëap), 3 debris (count, partColor), 4 dying (bööm), 5 destroyed (shïp), 6 fired (heading, wëap), 7 disabled, 8 area blast (radius), 9 launched (id), 10 landed (shïp, frame; r/g = stellar x/y).
    @Callable(autoSnakeCase: true) func drainEffects() -> PackedFloat32Array {
        let rows = pendingEffects + flightVisuals.extraEffects
        pendingEffects.removeAll(keepingCapacity: true)
        flightVisuals.extraEffects.removeAll(keepingCapacity: true)
        return PackedFloat32Array(rows)
    }

    @Callable(autoSnakeCase: true) func effectStride() -> Int { Self.effectRowFloats }


    @Callable(autoSnakeCase: true) func projectileTransforms() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []
        flat.reserveCapacity(world.projectiles.count * 3)
        for shot in world.projectiles {
            let r = renderPosition(of: shot)
            flat.append(Float(r.x)); flat.append(Float(r.y)); flat.append(Float(shot.facing))
        }
        return PackedFloat32Array(flat)
    }

    /// [graphicSpinID, spins, translucent]; -1 = generic bolt; translucent is Flags3 0x0002.
    @Callable(autoSnakeCase: true) func projectileStyles() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = []
        flat.reserveCapacity(world.projectiles.count * 3)
        for shot in world.projectiles {
            flat.append(Int32(shot.graphicSpinID ?? -1))
            flat.append(shot.spinShots ? 1 : 0)
            flat.append(shot.translucentShots ? 1 : 0)
        }
        return PackedInt32Array(flat)
    }


    /// 13 floats: [x0,y0,x1,y1,width,alpha,r,g,b,coronaR,coronaG,coronaB,falloff]. Width 0 = corona only.
    /// Endpoints follow the shooter's interpolation.
    @Callable(autoSnakeCase: true) func beamSegments() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []
        flat.reserveCapacity(world.activeBeams.count * 13)
        for b in world.activeBeams {
            var dx = 0.0, dy = 0.0
            if let shooter = world.ship(id: b.shooterID) {
                let interp = renderPosition(of: shooter)
                dx = interp.x - shooter.position.x
                dy = interp.y - shooter.position.y
            }
            let alpha: Double = (b.continuous || !b.life.isFinite)
                ? 0.95
                : max(0.1, min(1.0, b.life / max(b.maxLife, 0.001)))
            let core: (r: Double, g: Double, b: Double)
            if let authored = b.color {
                core = authored
            } else if b.hit {
                core = (r: 1.0, g: 0.6, b: 0.3)
            } else {
                core = (r: 0.85, g: 0.85, b: 0.85)
            }
            let corona: (r: Double, g: Double, b: Double) = b.coronaColor ?? core
            flat.append(contentsOf: [
                Float(b.from.x + dx), Float(b.from.y + dy),
                Float(b.to.x + dx), Float(b.to.y + dy),
                Float(b.width), Float(alpha),
                Float(core.r), Float(core.g), Float(core.b),
                Float(corona.r), Float(corona.g), Float(corona.b),
                Float(b.coronaFalloff),
            ])
        }
        return PackedFloat32Array(flat)
    }


    /// [x, y, radius, angle].
    @Callable(autoSnakeCase: true) func asteroidTransforms() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []
        for rock in world.asteroids where rock.isAlive {
            // Interpolated, or rocks judder against the camera.
            let r = Vec2(lerp(rock.renderPrevPosition.x, rock.position.x, interpolationAlpha),
                         lerp(rock.renderPrevPosition.y, rock.position.y, interpolationAlpha))
            flat.append(contentsOf: [Float(r.x), Float(r.y), Float(rock.radius), Float(rock.angle)])
        }
        return PackedFloat32Array(flat)
    }

    /// [roidTypeID, spriteFrame].
    @Callable(autoSnakeCase: true) func asteroidStyles() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = []
        for rock in world.asteroids where rock.isAlive {
            flat.append(Int32(rock.roidTypeID)); flat.append(Int32(rock.spriteFrame))
        }
        return PackedInt32Array(flat)
    }


    /// [cloak, ionize, thrusting] per ship. Cloaked ships are only faded; `canDetect` culling is still open.
    @Callable(autoSnakeCase: true) func shipVisuals() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []

        func push(_ ship: Ship, thrusting: Bool) {
            let ionize = ship.ionizeMax > 0 ? min(1, max(0, ship.ionCharge / ship.ionizeMax)) : 0
            flat.append(contentsOf: [Float(ship.effectiveCloakLevel), Float(ionize),
                                     thrusting ? 1 : 0])
        }

        push(world.player, thrusting: world.player.engineGlow.level > 0)
        for npc in world.npcs where npc.isAlive {
            push(npc, thrusting: npc.engineGlow.level > 0)
        }
        return PackedFloat32Array(flat)
    }

    /// `sÿst.BkgndColor`, 0-1.
    @Callable(autoSnakeCase: true) func systemBackgroundColor() -> PackedFloat32Array {
        let c = world?.systemBackgroundColor ?? NovaColor(r: 0, g: 0, b: 0)
        return PackedFloat32Array([Float(c.r) / 255, Float(c.g) / 255, Float(c.b) / 255])
    }

    @Callable(autoSnakeCase: true) func hasGame() -> Bool { game != nil }

    @Callable(autoSnakeCase: true) func playerShipType() -> Int {
        dockedSpobID != nil ? pilot.shipType : (world?.player.shipTypeID ?? -1)
    }

    @Callable(autoSnakeCase: true) func shipTypeName(shipType: Int) -> String {
        game?.ship(shipType)?.name ?? ""
    }

    @Callable(autoSnakeCase: true) func shipSpriteFrames() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = [Int32(world.player.shipTypeID), Int32(world.player.spriteFrame)]
        for npc in world.npcs where npc.isAlive {
            flat.append(Int32(npc.shipTypeID)); flat.append(Int32(npc.spriteFrame))
        }
        return PackedInt32Array(flat)
    }


    /// [shipType, spriteFrame]; -1 = no sprite.
    @Callable(autoSnakeCase: true) func jumpRadius() -> Double { world?.systemContext.jumpRadius ?? 0 }

    @Callable(autoSnakeCase: true) func bodyTransforms() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []
        for b in world.systemContext.bodies {
            flat.append(Float(b.position.x))
            flat.append(Float(b.position.y))
            flat.append(Float(b.radius))
            var kind: Float = 1
            if b.isDeadly { kind = 4 }
            else if b.isWormhole { kind = 3 }
            else if b.isHypergate { kind = 2 }
            else if b.isLandable { kind = 0 }
            flat.append(kind)
        }
        return PackedFloat32Array(flat)
    }

    @Callable(explicitName: "body_spob_ids") func bodySpobIDs() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        return PackedInt32Array(world.systemContext.bodies.map { Int32($0.id) })
    }

    // autoSnakeCase would mangle "IDs" into "i_ds".

    private func decodedSheet(kind: Int, id: Int) -> DecodedSheet? {
        guard let game = self.game, let which = SpriteKind(rawValue: kind) else { return nil }

        func untimed(_ sheet: SpriteSheet?) -> DecodedSheet? {
            guard let sheet = sheet else { return nil }
            return (sheet, 0)
        }

        switch which {
        case .ship:          return untimed(game.shipSprite(id))
        case .engineGlow:    return untimed(game.engineGlowSprite(id))
        case .shield:        return untimed(game.shieldSprite(id))
        case .lights:        return untimed(game.lightSprite(id))
        case .weaponGlow:    return untimed(game.weaponGlowSprite(id))
        case .spob:          return untimed(game.spobSprite(id))
        case .spobDestroyed: return untimed(game.spobDestroyedSprite(id))
        case .weapon:        return untimed(game.weaponSprite(spinID: id))
        case .boom:          return game.boomSprite(id)
        case .asteroid:      return untimed(game.asteroidSprite(id))
        case .starfield:     return untimed(game.starfieldSprite())
        case .shipAlt:       return untimed(game.altSprite(id))
        }
    }

    @Callable(autoSnakeCase: true) func spriteInfo(kind: Int, id: Int) -> PackedInt32Array {
        guard let found = decodedSheet(kind: kind, id: id) else { return PackedInt32Array() }
        let s = found.sheet
        return PackedInt32Array([
            s.frameWidth, s.frameHeight, s.frameCount,
            s.columns, s.rows, s.surfaceWidth, s.surfaceHeight, found.animationRate,
        ].map { Int32($0) })
    }

    /// [frameWidth, frameHeight, frameCount, columns, rows, surfaceWidth, surfaceHeight, animationRate]; rate is 0 except for `bööm`.
    @Callable(autoSnakeCase: true) func spriteRGBA(kind: Int, id: Int) -> PackedByteArray {
        guard let found = decodedSheet(kind: kind, id: id) else { return PackedByteArray() }
        // Copies megabytes: call once per resource and cache.
        return PackedByteArray(found.sheet.rgba)
    }

    @Callable(autoSnakeCase: true)
    func setHdOptions(sprites: Bool, live: Bool, detail: Int, modelDetail: Int, simpleLighting: Bool) {
        hdSpritesOn = sprites
        hdLiveOn = live
        hdDetail = detail
        hdModelDetail = LiveModelDetail(index: modelDetail)
        hdSimpleLighting = simpleLighting
    }

    /// detail 0/1/2 = 1x/2x/4x cap, not an off switch; modelDetail 0 Full to 3 Low.
    @Callable(autoSnakeCase: true)
    func hdSpritePNG(kind: Int, id: Int) -> PackedByteArray {
        guard let e = hdSprite(kind: kind, id: id), let bytes = HDFlight.pngBytes(e.source) else {
            return PackedByteArray()
        }
        return PackedByteArray(bytes)
    }

    /// Drawn at classic frame size, only sharper. Empty if HD is off.
    @Callable(autoSnakeCase: true)
    func hdSpriteMeta(kind: Int, id: Int) -> PackedInt32Array {
        guard let e = hdSprite(kind: kind, id: id) else { return PackedInt32Array() }
        return PackedInt32Array([
            Int32(e.descriptor.effectiveColumns),
            e.descriptor.hidesClassicOverlays ? 1 : 0,
            Int32([1, 2, 4][max(0, min(2, hdDetail))]),
        ])
    }

    /// [columns, hideClassicOverlays, maxScale].
    @Callable(autoSnakeCase: true)
    func shipModelJSON(shipType: Int) -> String {
        guard let game, let e = hdModel(shipType: shipType) else { return "" }
        let anim = game.shan(shipType).map { HullAnimConfig($0, animations: flightVisuals.shipAnimations) }
            ?? HullAnimConfig()
        let banks = anim.mode == .banking && anim.setCount > 1
        var overlays: [String] = []
        if let shan = game.shan(shipType) {
            if shan.engineSpriteID > 0 { overlays.append("engine") }
            if shan.lightSpriteID > 0 { overlays.append("lights") }
            if shan.weaponGlowSpriteID > 0 { overlays.append("weapons") }
        }
        let base = HDFlight.baseDescription(e, banks: banks, framesPerSet: anim.framesPerSet, overlayLayers: overlays)
        if let file = HDFlight.gltfFile(e.source, spriteID: e.spriteID) {
            var obj = base
            obj["ext"] = file.ext
            obj["path"] = file.url.path
            return HDFlight.json(obj)
        }
        #if canImport(NovaSwiftHD) && os(macOS)
        guard HDFlight.isSceneKitModel(e.source), let sheet = game.shipSprite(shipType) else { return "" }
        if hdLayouts == nil { hdLayouts = SpriteLayouts(game: game) }
        guard let layout = hdLayouts?.layout(for: sheet) else { return "" }
        switch hdLiveModels.state(e, classic: sheet, layout: layout, detail: hdModelDetail,
                                  simple: hdSimpleLighting, base: base) {
        case .ready(let r): return HDFlight.json(r.json)
        case .pending: return #"{"pending":true}"#
        case .unavailable: return ""
        }
        #else
        return ""
        #endif
    }

    /// `{"pending":true}` while preparing, "" if the ship stays a sprite. glTF: ext, path; SceneKit: ext "nvm", geometry via `shipModelMesh`.
    @Callable(autoSnakeCase: true)
    func shipClassicTones(shipType: Int) -> PackedFloat32Array {
        guard let game, hdModel(shipType: shipType) != nil, let sheet = game.shipSprite(shipType) else {
            return PackedFloat32Array()
        }
        let anim = game.shan(shipType).map { HullAnimConfig($0, animations: flightVisuals.shipAnimations) }
            ?? HullAnimConfig()
        let n = max(1, anim.framesPerSet)
        let samples = Array(Set((0..<8).map { $0 * n / 8 })).filter { $0 < sheet.frameCount }.sorted()
        guard let t = HDFlight.tones(of: sheet, frames: samples), t.mid > 0.02 else { return PackedFloat32Array() }
        return PackedFloat32Array([Float(t.mid), Float(t.high), Float(n)] + samples.map { Float($0) })
    }

    /// Returns mid, high, frames per set, sampled frame indices; empty if too dark or no model. The frontend matches its hull light to them.
    @Callable(autoSnakeCase: true)
    func shipModelMesh(shipType: Int) -> PackedByteArray {
        #if canImport(NovaSwiftHD) && os(macOS)
        guard let game, let e = hdModel(shipType: shipType), HDFlight.isSceneKitModel(e.source),
              let sheet = game.shipSprite(shipType) else { return PackedByteArray() }
        if hdLayouts == nil { hdLayouts = SpriteLayouts(game: game) }
        guard let layout = hdLayouts?.layout(for: sheet) else { return PackedByteArray() }
        if case .ready(let r) = hdLiveModels.state(e, classic: sheet, layout: layout, detail: hdModelDetail,
                                                   simple: hdSimpleLighting, base: [:]) {
            return PackedByteArray(r.mesh)
        }
        #endif
        return PackedByteArray()
    }

    /// NVM2; empty for glTF, on Linux, or while preparing.
    @Callable(autoSnakeCase: true)
    func liveHullCeiling() -> Int {
        #if os(macOS)
        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        #if arch(arm64)
        return LiveHullBudget.ceiling(mobile: false, appleGPU: true, lowPowerGPU: false, memoryGB: memoryGB)
        #else
        return LiveHullBudget.ceiling(mobile: false, appleGPU: false, lowPowerGPU: true, memoryGB: memoryGB)
        #endif
        #else
        return -1
        #endif
    }

    /// As `HDGraphics.liveCeiling`; the frontend does the adaptive part.
    @Callable(autoSnakeCase: true)
    func liveModelProbeWrite(path: String) -> Bool {
        #if canImport(NovaSwiftHD) && os(macOS)
        return LiveModelExport.writeProbe(to: URL(fileURLWithPath: path))
        #else
        return false
        #endif
    }

    @Callable(autoSnakeCase: true)
    func liveModelProbe(path: String, modelDetail: Int, simpleLighting: Bool) -> PackedByteArray {
        #if canImport(NovaSwiftHD) && os(macOS)
        guard let node = try? ModelLoader.load(.file(URL(fileURLWithPath: path))) else { return PackedByteArray() }
        let d = LiveModelDetail(index: modelDetail)
        if let cells = d.cells { MeshSimplifier.simplify(node, cells: cells) }
        LiveModelCache.capTextures(node, maxPixels: d.texturePixels)
        guard let dump = LiveModelExport.dump(node, descriptor: GraphicsEnhancement(kind: .model),
                                              simple: simpleLighting) else { return PackedByteArray() }
        return PackedByteArray(dump.bytes)
        #else
        return PackedByteArray()
        #endif
    }

    private func rebuildHDCatalog() {
        #if canImport(NovaSwiftHD) && os(macOS)
        hdLiveModels.reset()
        hdLayouts = nil
        #endif
        guard let game else { hdCatalog = GraphicsEnhancementCatalog(); return }
        let base = hdDataDir ?? URL(fileURLWithPath: "/", isDirectory: true)
        hdCatalog = PluginRuntime.shared.graphicsCatalog(resources: game.resources, base: base)
    }

    private func hdSprite(kind: Int, id: Int) -> ResolvedGraphicsEnhancement? {
        guard hdSpritesOn, let found = decodedSheet(kind: kind, id: id),
              let sid = found.sheet.sourceSpriteID, let e = hdCatalog[sid],
              e.descriptor.kind == .sprite else { return nil }
        if let n = e.descriptor.frameCount, n != found.sheet.frameCount { return nil }
        return e
    }

    /// Only when the atlas frame count matches the classic sheet.
    private func hdModel(shipType: Int) -> ResolvedGraphicsEnhancement? {
        guard hdLiveOn, let sheet = game?.shipSprite(shipType), let sid = sheet.sourceSpriteID,
              let e = hdCatalog[sid], e.descriptor.allowsLive else { return nil }
        return e
    }

    /// Same `.evpilot` files as the Apple app; Godot passes the directory.
    private func archive(at dir: String) -> PilotArchive {
        if let a = pilotArchive, a.root.path == URL(fileURLWithPath: dir).path { return a }
        let a = PilotArchive(location: .local(URL(fileURLWithPath: dir, isDirectory: true)))
        pilotArchive = a
        return a
    }

    private static func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    @Callable(autoSnakeCase: true) func pilotScenarios() -> String {
        guard let game else { return "[]" }
        return Self.json(game.selectableScenarios().map { ch -> [String: Any] in
            ["id": ch.id, "name": ch.displayName,
             "ship": game.ship(ch.shipID)?.name ?? "", "cash": ch.cash]
        })
    }

    @Callable(autoSnakeCase: true) func pilotList(dir: String) -> String {
        let saves = archive(at: dir).list()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        var best: [UUID: PilotSave] = [:]
        for s in saves where (best[s.pilotGroupID]?.updatedAt ?? .distantPast) < s.updatedAt {
            best[s.pilotGroupID] = s
        }
        let rows = best.values.sorted { $0.updatedAt > $1.updatedAt }.map { s -> [String: Any] in
            ["id": s.id.uuidString, "name": s.displayName, "ship": s.snapshot.shipName,
             "system": s.snapshot.systemName, "credits": s.snapshot.credits,
             "rating": s.snapshot.ratingTitle, "scenario": s.scenarioName,
             "updated": fmt.string(from: s.updatedAt)]
        }
        return Self.json(rows)
    }

    /// One row per pilot (most recent slot), newest first.
    @Callable(autoSnakeCase: true) func pilotRandomName() -> String { PilotNames.random() }

    @Callable(autoSnakeCase: true) func pilotDefaultName(field: Int) -> String {
        guard let game else { return "" }
        let f: PilotFactory.NameField = field == 1 ? .nickname : (field == 2 ? .ship : .pilot)
        return PilotFactory.defaultName(f, game: game)
    }

    /// STR# 128: 0 pilot name, 1 nickname, 2 ship name.
    @Callable(autoSnakeCase: true) func pilotMaxNameLength() -> Int { PilotFactory.maxNameLength }

    @Callable(autoSnakeCase: true)
    func pilotCreate(dir: String, scenarioID: Int, name: String, isMale: Bool,
                     nickname: String, shipName: String) -> String {
        guard let game, let scenario = game.selectableScenarios().first(where: { $0.id == scenarioID }),
              name.count <= PilotFactory.maxNameLength else { return "" }
        let a = archive(at: dir)
        var save = PilotSaves.makeNew(name: name, isMale: isMale, scenario: scenario, game: game,
                                      nickname: nickname, shipName: shipName.isEmpty ? nil : shipName)
        save.player.rosterID = save.id
        guard let written = try? a.save(save, backup: false) else { return "" }
        var state = written.player
        PilotSaves.migrate(&state, game: game)
        adoptPilot(state, saveID: written.id)
        travelHints.beginNewPilot()   // new_pilot_flow end: hint state -3 (STR# 2002 #22-31)
        return written.id.uuidString
    }

    @Callable(autoSnakeCase: true) func pilotLoad(dir: String, id: String) -> Bool {
        guard let game, let uuid = UUID(uuidString: id),
              let save = try? archive(at: dir).load(id: uuid) else { return false }
        let prepared = PilotSaves.prepareForPlay(save, game: game)
        adoptPilot(prepared.state, saveID: uuid)
        return true
    }

    @Callable(autoSnakeCase: true) func pilotDelete(dir: String, id: String) -> Bool {
        guard let uuid = UUID(uuidString: id) else { return false }
        let a = archive(at: dir)
        let group = a.list().first { $0.id == uuid }?.pilotGroupID
        let ids = group.map { g in a.list().filter { $0.pilotGroupID == g }.map(\.id) } ?? [uuid]
        for slot in ids { try? a.delete(id: slot) }
        if let live = pilotSaveID, ids.contains(live) { pilotSaveID = nil }
        return true
    }

    @Callable(autoSnakeCase: true) func pilotSaveNow() -> Bool { writePilot(backup: true) }

    @Callable(autoSnakeCase: true) func pilotAutosave(reason: String) -> Bool {
        guard let r = Self.saveReason(reason) else { return false }
        return autosave(r)
    }

    /// Writes only if the original would (new pilot, launch, quit landed), else only under `frequentAutosave`. `reason` is a `PilotSaveReason` case name.
    @Callable(autoSnakeCase: true) func hasPilotSave() -> Bool { pilotSaveID != nil }

    @Callable(autoSnakeCase: true) func pilotName() -> String { pilot.pilotName }

    @Callable(autoSnakeCase: true) func pilotShipLabel() -> String {
        if !pilot.shipName.isEmpty { return pilot.shipName }
        return game?.ship(pilot.shipType)?.displayName ?? ""
    }
    @Callable(autoSnakeCase: true) func currentSystemName() -> String {
        guard let game, let id = currentSystemID else { return "" }
        return game.system(id)?.displayName ?? ""
    }

    /// `{slides:[{pict,duration}], text}`, seconds; empty if none.
    @Callable(autoSnakeCase: true) func pilotIntro(scenarioID: Int) -> String {
        guard let game, let sc = game.selectableScenarios().first(where: { $0.id == scenarioID }) else {
            return "{\"slides\":[],\"text\":\"\",\"desc\":-1}"
        }
        let text = sc.introTextID.map { game.descText($0) } ?? ""
        return Self.json(["slides": sc.introSlides.map { ["pict": $0.pictID, "duration": $0.duration] as [String: Any] },
                          "text": text, "desc": sc.introTextID ?? -1] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func setFrequentAutosave(on: Bool) { frequentAutosave = on }
    @Callable(autoSnakeCase: true) func frequentAutosaveOn() -> Bool { frequentAutosave }

    /// `[{group,name,scenario,most_recent,can_add,max_slots,slots}]`, newest first.
    @Callable(autoSnakeCase: true) func pilotGroups(dir: String) -> String {
        let a = archive(at: dir)
        let rows = PilotGroups.groups(a.list()).map { g -> [String: Any] in
            ["group": g.id.uuidString, "name": g.mostRecent.displayName, "scenario": g.mostRecent.scenarioName,
             "most_recent": g.mostRecent.id.uuidString, "can_add": g.canAddSlot,
             "max_slots": PilotGroups.maxSlotsPerPilot,
             "slots": g.slots.enumerated().map { i, s -> [String: Any] in
                var row = PilotFiles.row(s)
                row["slot"] = i + 1
                row["backups"] = a.backups(for: s.id).count
                return row
             }]
        }
        return Self.json(rows)
    }

    /// `[{slot_id,slot,path,system,credits,updated}]`, newest first.
    @Callable(autoSnakeCase: true) func pilotGroupHistory(dir: String, groupID: String) -> String {
        let a = archive(at: dir)
        guard let gid = UUID(uuidString: groupID),
              let group = PilotGroups.groups(a.list()).first(where: { $0.id == gid }) else { return "[]" }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return Self.json(PilotGroups.history(of: group, in: a).map { h -> [String: Any] in
            ["slot_id": h.slotID.uuidString, "slot": h.slotIndex + 1, "path": h.url.path,
             "system": h.save.snapshot.systemName, "ship": h.save.snapshot.shipName,
             "credits": h.save.snapshot.credits, "updated": fmt.string(from: h.save.updatedAt)]
        })
    }

    @Callable(autoSnakeCase: true) func pilotRestore(dir: String, slotID: String, path: String) -> Bool {
        let a = archive(at: dir)
        guard let id = UUID(uuidString: slotID), a.exists(id: id) else { return false }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.path.hasPrefix(a.backupsRoot.standardizedFileURL.path),
              (try? a.restore(id: id, from: url)) != nil else { return false }
        return true
    }

    /// Cloned from the most recent slot, capped at 3; "" on failure.
    @Callable(autoSnakeCase: true) func pilotAddSlot(dir: String, groupID: String) -> String {
        let a = archive(at: dir)
        guard let gid = UUID(uuidString: groupID),
              let group = PilotGroups.groups(a.list()).first(where: { $0.id == gid }), group.canAddSlot,
              let created = try? a.createSlot(from: group.mostRecent.id) else { return "" }
        return created.id.uuidString
    }

    @Callable(autoSnakeCase: true) func pilotEditor(dir: String, id: String) -> String {
        guard let game, let uuid = UUID(uuidString: id),
              let save = try? archive(at: dir).load(id: uuid) else { return "{}" }
        let edit = PilotEdit(save: save)
        let hulls = game.ships().sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        var ships: [[String: Any]] = hulls.map { ["id": $0.id, "name": $0.displayName] }
        if !hulls.contains(where: { $0.id == edit.shipType }) {
            ships.insert(["id": edit.shipType, "name": "Ship \(edit.shipType)"], at: 0)
        }
        return Self.json(["name": edit.name, "nickname": edit.nickname, "is_male": edit.isMale,
                          "strict_play": edit.strictPlay, "ship_type": edit.shipType,
                          "ship_name": edit.shipName, "credits": edit.credits,
                          "combat_rating": edit.combatRating,
                          "max_name": PilotFactory.maxNameLength,
                          "max_ship_name": PilotEdit.maxShipNameUTF8,
                          "ships": ships] as [String: Any])
    }

    @Callable(autoSnakeCase: true)
    func pilotApplyEdit(dir: String, id: String, name: String, nickname: String, isMale: Bool,
                        strictPlay: Bool, shipType: Int, shipName: String, credits: Int,
                        combatRating: Int) -> String {
        guard let game, let uuid = UUID(uuidString: id) else { return "Could not open that pilot." }
        let edit = PilotEdit(name: name, nickname: nickname, isMale: isMale, strictPlay: strictPlay,
                             shipType: shipType, shipName: shipName, credits: credits,
                             combatRating: combatRating)
        let a = archive(at: dir)
        let message = PilotSaves.write(edit, slot: uuid, archive: a, game: game)
        if message.isEmpty, training == nil, pilotStarted, let live = pilotSaveID,
           let written = try? a.load(id: live) {
            if live == uuid {
                var s = written
                s.player = pilot
                if PilotSaves.apply(edit, to: &s, game: game).isEmpty { pilot = s.player }
                pilot.rosterID = live
            } else {
                pilot.pilotName = written.player.pilotName
            }
        }
        return message
    }

    @Callable(autoSnakeCase: true) func pilotRenameGroup(dir: String, groupID: String, name: String) -> Bool {
        let a = archive(at: dir)
        guard let gid = UUID(uuidString: groupID), !name.isEmpty, name.count <= PilotFactory.maxNameLength,
              let group = PilotGroups.groups(a.list()).first(where: { $0.id == gid }) else { return false }
        for slot in group.slots {
            var s = slot
            s.displayName = name
            _ = try? a.save(s, backup: false)
        }
        return true
    }

    @Callable(autoSnakeCase: true) func pilotDeleteSlot(dir: String, id: String) -> Bool {
        guard let uuid = UUID(uuidString: id) else { return false }
        try? archive(at: dir).delete(id: uuid)
        if pilotSaveID == uuid { pilotSaveID = nil }
        return true
    }

    /// FL-03: Strict Play deletes the pilot, otherwise marked killed. {result: deleted|killed|none, id, name}.
    @Callable(autoSnakeCase: true) func pilotKilled() -> String {
        guard training == nil, pilotStarted, let id = pilotSaveID, let a = pilotArchive else {
            return Self.json(["result": "none", "id": "", "name": ""])
        }
        let name = pilot.pilotName
        if pilot.strictPlayDeathDeletesPilot {
            PilotGroups.deleteGroupAfterStrictPlayDeath(id: id, in: a)
            pilotSaveID = nil          // nothing left to resume or autosave
            pilotStarted = false
            pilot = PlayerState()
            return Self.json(["result": "deleted", "id": id.uuidString, "name": name])
        }
        return Self.json(["result": "killed", "id": id.uuidString, "name": name])
    }

    @Callable(autoSnakeCase: true) func tutorialBegin() -> Bool {
        guard let game, training == nil else { return false }
        syncLiveStanding()   // the real pilot keeps what it earned; the trainee starts clean
        training = TrainingSession(pilot: pilot, started: pilotStarted, saveID: pilotSaveID)
        var p = PilotFactory.makeDefault(name: "Trainee", isMale: true, game: game)
        p.landedSpob = nil
        pilot = p
        pilotStarted = true
        pilotSaveID = nil
        dockedSpobID = nil
        return true
    }

    @Callable(autoSnakeCase: true) func tutorialEnd() {
        guard let t = training else { return }
        syncLiveStanding()   // the trainee's accrued standing is thrown away with it
        pilot = t.pilot
        pilotStarted = t.started
        pilotSaveID = t.saveID
        training = nil
        dockedSpobID = nil
    }

    @Callable(autoSnakeCase: true) func tutorialActive() -> Bool { training != nil }

    @Callable(autoSnakeCase: true) func tutorialTakeLanded() -> Bool {
        defer { training?.landed = false }
        return training?.landed ?? false
    }

    @Callable(autoSnakeCase: true) func tutorialCapabilities() -> String {
        let p = world?.player
        return Self.json(["afterburner": p?.afterburner != nil, "secondary": !(p?.secondaryWeaponIDs.isEmpty ?? true)])
    }

    @Callable(autoSnakeCase: true) func tutorialAfterburnerActive() -> Bool { world?.player.afterburnerActive ?? false }

    /// `style` "keyboard" | "pad"; `labels` = {action: label}, `TutorialAction` raw values.
    @Callable(autoSnakeCase: true)
    func tutorialStart(style: String, labels: String, hasAfterburner: Bool, hasSecondary: Bool) {
        let names = (try? JSONSerialization.jsonObject(with: Data(labels.utf8))) as? [String: String] ?? [:]
        tutorialRun.configure(TutorialCurriculum.build(
            style: style == "pad" ? .pad : .keyboard,
            label: { names[$0.rawValue] ?? $0.rawValue },
            hasAfterburner: hasAfterburner, hasSecondary: hasSecondary))
    }

    /// {index,count,number,finished,is_last,steps}; `goal` "" = manual card.
    @Callable(autoSnakeCase: true) func tutorialState() -> String {
        let r = tutorialRun
        return Self.json(["index": r.index, "count": r.stepCount, "number": r.stepNumber,
                          "finished": r.finished, "is_last": r.isLast,
                          "steps": r.steps.map { ["id": $0.id, "title": $0.title, "icon": $0.systemImage,
                                                  "body": $0.body, "goal": $0.goal?.rawValue ?? ""] as [String: Any] }])
    }

    @Callable(autoSnakeCase: true) func tutorialAdvance() { tutorialRun.advance() }

    @Callable(autoSnakeCase: true) func tutorialComplete(goal: String) {
        if let g = TutorialGoal(rawValue: goal) { tutorialRun.complete(g) }
    }

    @Callable(autoSnakeCase: true) func gameHintForScreen(screen: String) -> String {
        guard let h = NovaHints.hint(forSpaceportScreen: screen) else { return "" }
        return Self.json(["id": h.id, "title": h.title, "message": h.message, "key": NovaHints.storageKey(h.id)])
    }

    @Callable(autoSnakeCase: true) func gameHints() -> String {
        Self.json(NovaHints.all.map { ["id": $0.id, "title": $0.title, "message": $0.message,
                                       "key": NovaHints.storageKey($0.id)] as [String: Any] })
    }

    // Pilots are `<uuid>.evpilot` files; also imports original EV Nova pilots.

    @Callable(autoSnakeCase: true) func pilotFilePath(dir: String, id: String) -> String {
        guard let uuid = UUID(uuidString: id) else { return "" }
        return archive(at: dir).fileURL(for: uuid).path
    }

    /// {kind: evpilot|original|unknown, ...}; changes nothing.
    @Callable(autoSnakeCase: true) func pilotInspectFile(path: String) -> String {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return Self.json(["kind": "unknown", "error": "File not found."]) }
        if let save = PilotFiles.decodeNative(url) { return Self.json(PilotFiles.row(save)) }
        if let blocks = try? EVNovaPilotFile.load(url: url) {
            return Self.json(["kind": "original", "format": blocks.format.rawValue,
                              "name": blocks.containerName ?? url.deletingPathExtension().lastPathComponent])
        }
        return Self.json(["kind": "unknown", "error": "This is not an EV Nova or NovaSwift pilot file."])
    }

    /// A file outside `dir` is copied in (replaces only an older copy), then loaded. "" if unreadable.
    @Callable(autoSnakeCase: true) func pilotOpenFile(dir: String, path: String) -> String {
        guard game != nil, var save = PilotFiles.decodeNative(URL(fileURLWithPath: path)) else { return "" }
        let a = archive(at: dir)
        let inside = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
            == a.root.standardizedFileURL.path
        if !inside {
            if a.exists(id: save.id), let have = try? a.load(id: save.id), have.updatedAt >= save.updatedAt {
            } else {
                guard let written = try? a.save(save, backup: a.exists(id: save.id)) else { return "" }
                save = written
            }
        }
        return pilotLoad(dir: dir, id: save.id.uuidString) ? save.id.uuidString : ""
    }

    /// Step 1: converts and holds; returns a summary or {error}. Source is only read.
    @Callable(autoSnakeCase: true) func pilotImportPreview(path: String) -> String {
        pendingImport = nil
        guard let game else { return Self.json(["error": "Load the game data first."]) }
        do {
            let result = try EVNovaPilotImporter.importPilot(from: URL(fileURLWithPath: path), game: game)
            pendingImport = result
            return Self.json(PilotFiles.summaryJSON(result.summary, date: result.player.date.description))
        } catch {
            return Self.json(["error": error.localizedDescription])
        }
    }

    /// Step 2: writes the held conversion and makes it live.
    @Callable(autoSnakeCase: true) func pilotImportCommit(dir: String) -> String {
        guard let game, let result = pendingImport else { return "" }
        let name = result.summary.pilotName
        var save = PilotSave(displayName: name.isEmpty ? "Captain" : name,
                             scenarioName: "Imported from EV Nova",
                             player: result.player, game: game,
                             dataFingerprint: PilotSaves.fingerprint(for: game))
        save.player.rosterID = save.id
        guard let written = try? archive(at: dir).save(save, backup: false) else { return "" }
        pendingImport = nil
        var state = written.player
        PilotSaves.migrate(&state, game: game)
        adoptPilot(state, saveID: written.id)
        return written.id.uuidString
    }

    // Logic is `GameDataImport`; these only plumb. JSON keys are snake_case.

    /// Synchronous; a zip is extracted first.
    @Callable(autoSnakeCase: true) func dataImportInspect(path: String, deep: Bool) -> String { dataImport.inspect(path: path, deep: deep) }
    @Callable(autoSnakeCase: true) func dataImportInspectStart(path: String) -> Bool { dataImport.inspectStart(path: path) }
    @Callable(autoSnakeCase: true) func dataImportInspectStatus() -> String { dataImport.inspectStatus() }
    @Callable(autoSnakeCase: true) func dataImportInspectCancel() { dataImport.inspectCancelNow() }
    /// Atomic (temp, validate, rename); false if already running.
    @Callable(autoSnakeCase: true) func dataImportStart(path: String, destination: String, includePlugins: Bool) -> Bool {
        dataImport.start(path: path, destination: destination, includePlugins: includePlugins)
    }
    /// {running,done,ok,cancelled,phase,fraction,files_done,files_total,bytes_done,bytes_total,error,failed,warnings,...}.
    @Callable(autoSnakeCase: true) func dataImportStatus() -> String { dataImport.status() }
    @Callable(autoSnakeCase: true) func dataImportCancel() { dataImport.cancel() }
    @Callable(autoSnakeCase: true) func dataImportDiscard() { dataImport.discard() }

    // Poll `load_status`; the result is installed on the main thread there, so no other bridge call may overlap.

    @Callable(autoSnakeCase: true) func loadGameAsync(baseDir: String) -> Bool {
        guard asyncLoad.begin() else { return false }
        let state = asyncLoad
        let flightTuning = plumbing.flightTuning   // formationFlying is baked into the galaxy's ships
        Thread.detachNewThread {
            state.report("Finding resource files", 0.04)
            state.report("Reading game data and plug-ins", 0.12)
            guard let collection = PluginRuntime.shared.loadMerged(baseDir: URL(fileURLWithPath: baseDir)) else { state.finish(nil); return }
            state.report("Indexing the galaxy", 0.85)
            let g = PerfSupport.makeGame(collection, baseDir: URL(fileURLWithPath: baseDir))
            let galaxy = Galaxy(game: g, flightTuning: flightTuning)
            state.finish((g, galaxy))
        }
        return true
    }

    /// {running,done,ok,phase,fraction}; first seeing `done` installs the result.
    @Callable(autoSnakeCase: true) func loadStatus() -> String {
        var snap = asyncLoad.snapshot()
        if snap["done"] as? Bool == true, snap["ok"] as? Bool == true, let (g, galaxy) = asyncLoad.take() {
            self.game = g
            self.galaxy = galaxy
            dataGen += 1
        }
        snap["installed"] = game != nil
        return Self.json(snap)
    }

    private static func saveReason(_ name: String) -> PilotSaveReason? {
        switch name {
        case "newPilot": return .newPilot
        case "launch": return .launch
        case "podRespawn": return .podRespawn
        case "manual": return .manual
        case "land": return .land
        case "jump": return .jump
        case "event": return .event
        case "periodic": return .periodic
        case "background": return .background
        case "backgroundLanded": return .backgroundLanded
        default: return nil
        }
    }

    private func adoptPilot(_ state: PlayerState, saveID: UUID) {
        syncLiveStanding()   // the outgoing pilot takes its own accrued standing, not the next one's
        pilot = state
        pilot.rosterID = saveID
        pilotSaveID = saveID
        pilotStarted = true
        travelHints.latch()   // a loaded pilot has no hints (pilot_file.cpp:1602)
    }

    @discardableResult
    private func autosave(_ reason: PilotSaveReason) -> Bool {
        guard pilotSaveID != nil,
              reason.shouldSave(frequentAutosave: frequentAutosave, strictPlay: pilot.isStrictPlay) else { return false }
        return writePilot(backup: reason.wantsBackup)
    }

    /// Every 180 s unpaused, under `frequentAutosave`.
    private func tickPeriodicAutosave(dt: Double) {
        guard frequentAutosave, training == nil, dockedSpobID == nil else { return }
        periodicClock += dt
        if periodicClock >= 180 {
            periodicClock = 0
            _ = autosave(.periodic)
        }
    }

    private func writePilot(backup: Bool) -> Bool {
        guard let a = pilotArchive, let id = pilotSaveID else { return false }
        // UI-01: otherwise no in-flight position is kept.
        if frequentAutosave, let ship = world?.player {
            pilot.shipPositionX = ship.position.x
            pilot.shipPositionY = ship.position.y
            pilot.shipHeading = ship.angle
        } else {
            pilot.shipPositionX = nil
            pilot.shipPositionY = nil
            pilot.shipHeading = nil
        }
        // Flight only: docked, the ship was already folded in, and redoing it would clamp this visit's purchases.
        if dockedSpobID == nil, let ship = world?.player, let game { Munitions.record(ship, into: &pilot, game: game) }
        syncLiveStanding()   // legal record, rating, garrisons, stellar armor
        return PilotSaves.persist(archive: a, id: id, state: pilot, game: game, backup: backup)
    }

    // In-flight dialogs; rules are shared Swift. The frontend pauses the sim while one is up.

    private var interact = InteractionState()

    private func interactionJSON(_ result: String, message: String? = nil, beep: Int = 0,
                                 extra: [String: Any] = [:]) -> String {
        var d = extra
        d["result"] = result
        d["message"] = message ?? ""
        d["beep"] = beep
        return Self.json(d)
    }

    /// {result: nothing|refused|escorts|window, message, beep}; `stellar` or no ship target hails the selected stellar.
    @Callable(autoSnakeCase: true) func hailOpen(stellar: Bool) -> String {
        guard let world, let game, dockedSpobID == nil, world.player.isAlive else {
            return interactionJSON("nothing")
        }
        let opening: FlightComm.Opening
        if !stellar, let tid = world.player.currentTargetID, let ship = world.ship(id: tid), ship.isAlive {
            opening = interact.comm.openShip(entityID: tid, world: world, game: game, pilot: &pilot)
        } else if let spobID = travel.selectedSpob, world.systemContext.bodies.contains(where: { $0.id == spobID }) {
            opening = interact.comm.openPlanet(spobID: spobID, world: world, game: game, pilot: &pilot,
                                               systemID: currentSystemID ?? -1)
        } else {
            opening = .nothing
        }
        switch opening {
        case .nothing: return interactionJSON("nothing")
        case let .refused(message): return interactionJSON("refused", message: message, beep: 4)
        case .escortWindow: return interactionJSON("escorts", beep: 5)
        case .window:
            // Flags 0x0200 = offered on boarding instead.
            if let offer = interact.comm.persOffer { gapsPresentPersOffer(personID: offer.personID, missionID: offer.missionID) }
            return interactionJSON("window", beep: 5)
        }
    }

    @Callable(autoSnakeCase: true) func hailState() -> String {
        guard let game, let h = interact.comm.hail else { return "{}" }
        var d: [String: Any] = [
            "name": h.name, "classLine": h.classLine, "status": h.statusText ?? "",
            "statusHostile": h.statusHostile, "text": h.responseText, "top": h.topTitle,
            "middle": h.middleTitle, "middleVisible": h.middleVisible, "middleEnabled": h.middleEnabled,
            "close": h.closeTitle, "pict": -1, "typeId": -1,
        ]
        switch h.kind {
        case let .ship(entityID, shipTypeID):
            d["kind"] = "ship"; d["id"] = entityID; d["typeId"] = shipTypeID
            if let custom = h.customPictID, game.hasPICT(custom) {
                d["pict"] = custom
            } else if let p = game.ship(shipTypeID).flatMap({ game.shipPictID(for: $0) }), game.hasPICT(p) {
                d["pict"] = p
            }
        case let .planet(spobID):
            d["kind"] = "planet"; d["id"] = spobID
        }
        if let p = h.payment {
            d["payment"] = ["message": p.message, "accept": p.acceptTitle, "lower": p.lowerTitle, "price": p.price] as [String: Any]
        }
        return Self.json(d)
    }

    @Callable(autoSnakeCase: true) func hailPressTop() {
        guard let world, let game else { return }
        interact.comm.pressTop(world: world, game: game, pilot: &pilot)
    }

    @Callable(autoSnakeCase: true) func hailPressMiddle() {
        guard let world, let game else { return }
        interact.comm.pressMiddle(world: world, game: game, pilot: &pilot, systemID: currentSystemID ?? -1)
    }

    @Callable(autoSnakeCase: true) func hailPressPayment(accept: Bool) {
        guard let world, let game else { return }
        interact.comm.pressPayment(accept ? .pay : .haggle, world: world, game: game, pilot: &pilot,
                                   systemID: currentSystemID ?? -1)
    }

    @Callable(autoSnakeCase: true) func hailClose() { interact.comm.close(world: world) }

    @Callable(autoSnakeCase: true) func hailIsOpen() -> Bool { interact.comm.isOpen }

    @Callable(autoSnakeCase: true) func debugMakeHulk(id: Int, credits: Int) -> Bool {
        guard let world, let ship = world.ship(id: id), ship !== world.player else { return false }
        ship.heldDisabled = true
        ship.plunderCredits = credits
        ship.position = world.player.position + Vec2(60, 0)
        ship.velocity = Vec2()
        return true
    }

    /// {result: nothing|recovered|mission|refused|window, message, beep}.
    @Callable(autoSnakeCase: true) func boardAttempt() -> String {
        guard let world, let game, dockedSpobID == nil else { return interactionJSON("nothing") }
        let r = interact.plunder.board(world: world, game: game, pilot: &pilot)
        collectEvents(from: world)   // the boarding crime / escort rejoin sounds
        interact.messages += interact.plunder.drainMessages()
        switch r {
        case .nothing: return interactionJSON("nothing", beep: 4)     // snd 153 (0x0045a3d0)
        case let .recovered(line): return interactionJSON("recovered", message: line)
        case .missionShip: return interactionJSON("mission")
        case let .persOffer(personID, missionID):
            sound.pending.append(SoundCues.docking)
            gapsPresentPersOffer(personID: personID, missionID: missionID)
            return interactionJSON("mission")
        case .refused: return interactionJSON("refused")
        case .window:
            sound.pending.append(SoundCues.docking)   // 0x0045a3d0, snd 390
            return interactionJSON("window")
        }
    }

    @Callable(autoSnakeCase: true) func plunderIsOpen() -> Bool { interact.plunder.isOpen }

    /// {name,cargo,cargoTons,credits,ammo,energy,capture}; capture percent, -1 = can't.
    @Callable(autoSnakeCase: true) func plunderState() -> String {
        guard let world, let game, let galaxy,
              let v = interact.plunder.view(world: world, game: game, pilot: pilot, galaxy: galaxy) else { return "{}" }
        return Self.json([
            "name": v.name, "cargo": v.cargo.map { ["name": $0.name, "tons": $0.tons] as [String: Any] },
            "cargoTons": v.cargoTons, "credits": v.credits, "ammo": v.ammo, "energy": v.energy,
            "capture": v.captureChance ?? -1,
        ] as [String: Any])
    }

    /// 0 Energy, 1 Cargo, 2 Credits, 3 Ammo, 4 Capture. `choice` true means call `capture_resolve`.
    @Callable(autoSnakeCase: true) func plunderPress(action: Int) -> String {
        guard let world, let game, let galaxy, let act = FlightPlunder.Action(rawValue: action) else { return "{}" }
        let r = interact.plunder.press(act, world: world, game: game, galaxy: galaxy, pilot: &pilot)
        if let c = r.choice { interact.captureChoice = c }
        collectEvents(from: world)
        return Self.json(["messages": r.messages, "closed": r.closed, "refused": r.refused,
                          "choice": r.choice != nil] as [String: Any])
    }

    /// snd 152 is the caller's.
    @Callable(autoSnakeCase: true) func plunderAbort() { interact.plunder.abort(world: world) }

    /// DLOG 1018, STR# 2002 #118/#119/#122; Use as Escort only under the wing cap.
    @Callable(autoSnakeCase: true) func captureQuestion() -> String {
        guard let world, let game, let c = interact.captureChoice else { return "{}" }
        if interact.captureName == nil {
            interact.captureName = String(world.capturedShipDefaultName(shipTypeID: c.shipTypeID).prefix(63))
        }
        let s = game.stringList(2002)
        return Self.json([
            "name": c.name, "shipType": c.shipTypeID,
            "message": s?.string(at: 118) ?? "Do you want to use this ship as an escort, or would you rather trade places with its captain and use it as your own ship?",
            "prompt": s?.string(at: 119) ?? "Name your new ship.",
            "cancelled": s?.string(at: 122) ?? "You decided not to capture this ship after all.",
            "defaultName": interact.captureName ?? "", "canEscort": PilotEconomy.canAddEscort(pilot),
        ] as [String: Any])
    }

    /// Take Command makes the prize the flagship and rebuilds the world. Returns status lines.
    @Callable(autoSnakeCase: true) func captureResolve(takeCommand: Bool, name: String) -> PackedStringArray {
        guard let world, let game, let choice = interact.captureChoice else { return PackedStringArray() }
        interact.captureChoice = nil
        interact.captureName = nil
        let lines: [String]
        if takeCommand {
            let prize = world.ship(id: choice.shipID)
            let prizePose = prize.map { (position: $0.position, velocity: $0.velocity, angle: $0.angle) }
            let oldPose = (position: world.player.position, velocity: world.player.velocity, angle: world.player.angle)
            let oldType = pilot.shipType
            lines = FlightPlunder.takeCommand(choice, name: name.isEmpty ? nil : name, world: world, game: game,
                                              pilot: &pilot)
            rebuildAfterShipSwap(playerPose: prizePose, oldEscortPose: oldPose, oldEscortType: oldType)
        } else {
            lines = FlightPlunder.useAsEscort(choice, world: world, game: game, pilot: &pilot)
        }
        return PackedStringArray(lines)
    }

    /// The hulk stays adrift.
    @Callable(autoSnakeCase: true) func captureCancel() {
        interact.captureChoice = nil
        interact.captureName = nil
    }

    /// 0x00423fa0: the old hull, now an escort, keeps the player's pose.
    private func rebuildAfterShipSwap(playerPose: (position: Vec2, velocity: Vec2, angle: Double)?,
                                      oldEscortPose: (position: Vec2, velocity: Vec2, angle: Double),
                                      oldEscortType: Int) {
        guard let old = world?.player, let game, let galaxy, let sysID = currentSystemID else { return }
        let at = playerPose?.position ?? old.position
        let ship = galaxy.makeLoadedShip(pilot.shipType, extraOutfits: pilot.outfits, at: at,
                                         includeDefaultItems: false, includeHullWeapons: false) ?? old
        ship.cargo = pilot.cargo
        if ship !== old { Munitions.loadCarriedFighters(into: ship, state: pilot, game: game) }
        ship.fuel = pilot.fuel.map { min($0, ship.maxFuel) } ?? ship.maxFuel
        ship.shield = pilot.shield ?? 0
        if let armor = pilot.armor { ship.armor = min(armor, ship.maxArmor) }
        let (w, _) = makeConfiguredWorld(game: game, systemID: sysID, player: ship, galaxy: galaxy)
        ship.position = at
        ship.velocity = playerPose?.velocity ?? old.velocity
        ship.angle = playerPose?.angle ?? old.angle
        self.world = w
        resetFrameState()
        if let escort = pilot.escortWing.last(where: { $0.shipType == oldEscortType && $0.origin == .captured }),
           let hull = w.playerEscorts.first(where: { $0.escortRecordID == escort.id }) {
            hull.position = oldEscortPose.position
            hull.velocity = oldEscortPose.velocity
            hull.angle = oldEscortPose.angle
        }
    }

    /// {result: opened|closed|none, message}.
    @Callable(autoSnakeCase: true) func escortPressE() -> String {
        guard let world, let game else { return interactionJSON("none") }
        switch interact.escorts.pressE(world: world, game: game) {
        case .opened: return interactionJSON("opened", beep: 1)
        case .closed: return interactionJSON("closed", beep: 1)
        case let .noEscorts(line): return interactionJSON("none", message: line, beep: 4)
        }
    }

    @Callable(autoSnakeCase: true) func escortPanelOpen() -> Bool { interact.escorts.panel.isOpen }

    /// k 0-4 = keys 1-5; 3 = picked (snd 152), else 0.
    @Callable(autoSnakeCase: true) func escortGroupKey(k: Int) -> Int {
        guard let world else { return -1 }
        let r = interact.escorts.pressGroupKey(k, world: world)
        return r.consumed ? (r.picked ? 3 : 0) : -1
    }

    @Callable(autoSnakeCase: true) func escortOrder(code: Int) -> String {
        guard let world else { return "" }
        return interact.escorts.order(code, world: world) ?? ""
    }

    /// {title, level, rows} or {} while hidden.
    @Callable(autoSnakeCase: true) func escortPanelState() -> String {
        guard let world, let game, let d = interact.escorts.display(world: world, game: game) else { return "{}" }
        return Self.json(["title": d.title, "level": d.level,
                          "rows": d.rows.map { ["label": $0.label, "order": $0.order,
                                                "enabled": $0.enabled, "selected": $0.selected] as [String: Any] }] as [String: Any])
    }

    /// `[{entity,record,name,shield,armor,fighter,disabled,origin,canRelease}]`.
    @Callable(autoSnakeCase: true) func escortRoster() -> String {
        guard let world else { return "[]" }
        let strs = game?.stringList(2002)
        return Self.json(interact.escorts.members(world: world, pilot: pilot).map { m in
            // Toggle marks processed on leaving a shipyard (0x004853a0, EC-22; STR# 2002 #292/#295).
            let rec = m.recordID.flatMap { pilot.escort(id: $0) }
            let hull = game?.ship(m.shipTypeID)
            let target = (m.recordID != nil && game != nil)
                ? PilotEconomy.escortUpgradeTarget(pilot, recordID: m.recordID!, game: game!) : nil
            let status = rec?.pendingUpgradeTo != nil ? (strs?.string(at: 292) ?? "")
                : (rec?.pendingSale == true ? (strs?.string(at: 295) ?? "") : "")
            return ["entity": m.entityID, "record": m.recordID ?? -1, "name": m.name, "shield": m.shieldFraction,
                    "armor": m.armorFraction, "fighter": m.isFighter, "disabled": m.disabled,
                    "origin": m.originLabel, "canRelease": m.canRelease,
                    "canUpgrade": target != nil, "upgradeName": target?.displayName ?? "",
                    "upgradeCost": hull?.escortUpgradeCost ?? 0, "pendingUpgrade": rec?.pendingUpgradeTo != nil,
                    "canSell": m.recordID.map { PilotEconomy.canSellEscort(pilot, recordID: $0) } ?? false,
                    "sellValue": hull.map { PilotEconomy.escortSellValue(for: $0) } ?? 0,
                    "pendingSale": rec?.pendingSale == true, "status": status] as [String: Any]
        })
    }

    @Callable(autoSnakeCase: true) func escortLabels() -> String {
        guard let game else { return "{}" }
        let l = FlightEscorts.windowLabels(game: game)
        return Self.json(["title": l.title, "groups": l.groups,
                          "orders": Dictionary(uniqueKeysWithValues: l.orders.map { (String($0.key), $0.value) })] as [String: Any])
    }

    /// category -1 = all, else EscortType 0-3.
    @Callable(autoSnakeCase: true) func escortOrderGroup(category: Int, code: Int) -> String {
        guard let world else { return "" }
        return interact.escorts.orderGroup(category: category < 0 ? nil : category, command: code, world: world) ?? ""
    }

    /// 0x004853a0.
    @Callable(autoSnakeCase: true) func escortRelease(record: Int) {
        guard let world, let game else { return }
        FlightEscorts.release(recordID: record, world: world, game: game, pilot: &pilot)
    }

    @Callable(autoSnakeCase: true) func drainInteractionMessages() -> PackedStringArray {
        let lines = interact.messages + interact.comm.drainMessages() + travel.messages
        interact.messages.removeAll()
        travel.messages.removeAll()
        return PackedStringArray(lines)
    }

    private func tickInteractions(dt: Double) {
        guard let world else { return }
        interact.escorts.tick(dt: dt, world: world)
        interact.escorts.track(world: world)
    }

    private func interactionsNote(_ event: WorldEvent) {
        guard let world, let game else { return }
        if let line = interact.comm.apply(event: event, game: game, pilot: &pilot,
                                          systemID: currentSystemID ?? -1, world: world) {
            interact.messages.append(line)
        }
        if let line = interact.escorts.note(event: event, pilot: &pilot, world: world, game: game) {
            interact.messages.append(line)
        }
    }

    private func interactionsWorldRebuilt() {
        interact.resetForNewWorld(system: currentSystemID)
        if let world, game != nil { interact.escorts.respawn(world: world, pilot: pilot) }
    }

    // Target keys, stellar selection, two-press landing and gate travel (no fuel, no days); rules are shared Swift.

    private var travel = TravelState()

    private func beep(_ n: Int) {
        if let cue = SoundCues.beep(n) { sound.pending.append(cue) }
    }

    private func post(_ line: String, rawCalls: Int = 0) {
        if line.isEmpty { return }
        // 0x0044a4d0 / 0x004444f0: every status line gets wildcard expansion.
        let shown = game.map { OriginalText(game: $0).expandStatusText(line, player: pilot) } ?? line
        travel.messages.append(shown)
        statusLine.note(shown, rawCalls: rawCalls)   // a non-default display length (the buoy, a quote)
    }

    private func landTargets() -> [StellarBody] {
        world?.systemContext.bodies.filter { $0.isLandable || $0.isGate } ?? []
    }

    private func stellarBody(_ id: Int) -> StellarBody? {
        world?.systemContext.bodies.first { $0.id == id }
    }

    /// 0x00462db0, UI-06: first 16 nav slots, undestroyed with Flags 0x0001, gates only within 500 px.
    private func nearestTravelStellar() -> StellarBody? {
        if plumbing.enhancements.forgivingLanding { return nearestLandTarget() }
        guard let world, let game, let sys = game.system(currentSystemID ?? -1) else { return nearestLandTarget() }
        let slots: [PlayerLanding.TravelSlot] = sys.spobs.prefix(16).compactMap { id in
            guard let spob = game.spob(id), let body = stellarBody(id) else { return nil }
            return PlayerLanding.TravelSlot(id: id, position: body.position, canLand: spob.canLand, isGate: spob.isGate,
                                            available: pilot.isStellarDestroyed(id) == spob.landsOnlyWhenDestroyed)
        }
        guard let id = PlayerLanding.nearestTravelStellar(from: world.player.position, slots: slots) else { return nil }
        return stellarBody(id)
    }

    private func nearestLandTarget() -> StellarBody? {
        guard let world else { return nil }
        let p = world.player.position
        return landTargets().min { ($0.position - p).length < ($1.position - p).length }
    }

    /// The original shares the travel channel with the armed jump, so this disarms it.
    private func selectStellar(_ id: Int) {
        if travel.selectedSpob != id { nav.route.disarm() }
        travel.selectedSpob = id
    }


    private func beepForNearestTarget(found: Ship?, was: Int?) {
        if found == nil { beep(4) } else if found?.entityID != was { beep(3) }   // 0x0044b120
    }

    /// UI-07: arrival order, no wrap (past last = no target), no range limit; snd 152 regardless. Returns id or -1.
    @Callable(autoSnakeCase: true) func cycleTarget(reverse: Bool, squad: Bool) -> Int {
        beep(3)
        if plumbing.enhancements.nearestFirstTargeting {   // the port's nearest-first, wrapping, 3000 px cycle
            return world?.cycleNearestFirst(reverse: reverse)?.entityID ?? -1
        }
        return world?.cyclePlayerTarget(forward: !reverse, squad: squad)?.entityID ?? -1
    }

    @Callable(autoSnakeCase: true) func debugCycleCandidates() -> String {
        guard let world else { return "[]" }
        let on = Set(world.playerCycleCandidates(squad: false).map { $0.entityID })
        return Self.json(world.npcs.filter { $0.isAlive }.map {
            ["id": $0.entityID, "name": $0.name, "onCycle": on.contains($0.entityID),
             "squad": world.isInPlayerSquad($0), "cloaked": $0.isEffectivelyCloaked,
             "hullFlags2": $0.hullFlags2] as [String: Any]
        })
    }

    /// 0x00462850: excludes the squad, no range limit.
    @Callable(autoSnakeCase: true) func selectNearestEngaged() -> Int {
        let was = world?.player.currentTargetID
        let found = plumbing.enhancements.nearestFirstTargeting ? world?.selectNearestTarget(hostileOnly: false)
                                                                : world?.selectNearestEngaged()
        beepForNearestTarget(found: found, was: was)
        return found?.entityID ?? -1
    }

    /// 0x00462bd0: nearest ship attacking the squad, not disabled.
    @Callable(autoSnakeCase: true) func selectNearestHostileThreat() -> Int {
        let was = world?.player.currentTargetID
        let found = plumbing.enhancements.nearestFirstTargeting ? world?.selectNearestTarget(hostileOnly: true)
                                                                : world?.selectNearestHostileThreat()
        beepForNearestTarget(found: found, was: was)
        return found?.entityID ?? -1
    }

    /// Alt-N, snd 150.
    @Callable(autoSnakeCase: true) func clearShipTarget() {
        if world?.player.currentTargetID != nil { beep(1) }
        world?.clearPlayerTarget()
    }

    /// N, snd 150.
    @Callable(autoSnakeCase: true) func clearTravelSelection() {
        beep(1)
        travel.selectedSpob = nil
        nav.route.disarm()
    }

    /// S, snd 152.
    @Callable(autoSnakeCase: true) func clearSecondaryWeapon() {
        guard let player = world?.player else { return }
        if player.selectedSecondaryID != nil { beep(3) }
        player.clearSecondary()
    }

    @Callable(autoSnakeCase: true) func selectNavStellar(index: Int) -> Bool {
        guard let game, let sys = game.system(currentSystemID ?? -1), index >= 0, index < sys.spobs.count,
              stellarBody(sys.spobs[index]) != nil else { return false }
        beep(1)
        selectStellar(sys.spobs[index])
        return true
    }

    @Callable(autoSnakeCase: true) func selectedStellarID() -> Int { travel.selectedSpob ?? -1 }

    @Callable(autoSnakeCase: true) func debugSelectStellar(id: Int) -> Bool {
        guard stellarBody(id) != nil else { return false }
        selectStellar(id)
        return true
    }

    @Callable(autoSnakeCase: true) func hyperspaceArm() {
        travel.selectedSpob = nil
        guard let cur = currentSystemID, let nv = navigator() else { return }
        refreshNavVisibility()
        nav.route.selectHyperspace(current: cur, linked: nv.isLinked)
    }

    /// 0x0044b120, slot 0x0d: wraps, snd 152.
    @Callable(autoSnakeCase: true) func cycleHyperspaceLink(forward: Bool) -> Bool {
        guard let cur = currentSystemID, let nv = navigator() else { return false }
        refreshNavVisibility()
        guard nav.route.cycleLink(links: nv.visibleNeighbors(cur), current: cur, forward: forward,
                                  linked: nv.isLinked) else { return false }
        beep(3)
        return true
    }

    /// 0x004a4fd0 -> 0x004a8080.
    @Callable(autoSnakeCase: true) func navMapClosed() {
        guard let cur = currentSystemID, let nv = navigator() else { return }
        nav.route.sync(current: cur, linked: nv.isLinked)
    }

    /// 0x0045e400, UI-10: [title, name, dim "1"/"0"]; STR# 2002 #342-346.
    @Callable(autoSnakeCase: true) func navReadout() -> PackedStringArray {
        guard let game, let world else { return PackedStringArray() }
        let text = OriginalText(game: game)
        var hopName = ""
        if let hop = nav.route.hops.first, let sys = game.system(hop) {
            let known = pilot.exploredSystems.contains(hop) || (pilot.chartedSystems ?? []).contains(hop)
            hopName = known ? sys.displayName : text.misc(346)
        }
        if nav.route.armed, travel.selectedSpob == nil, !hopName.isEmpty {
            let radius = galaxy.map { PilotEconomy.hyperspaceNoJumpRadius(pilot, galaxy: $0) } ?? 1000
            let ready = world.isClearOfNoJumpZone(radius: radius) && world.player.fuel >= ShipFuel.perJump
            return PackedStringArray([text.misc(345), hopName, (!ready && world.playerJump == nil && nav.quick == nil) ? "1" : "0"])
        } else if nav.route.hyperspaceMode, travel.selectedSpob == nil {
            return PackedStringArray([text.misc(345), text.misc(344), "0"])
        } else if let id = travel.selectedSpob {
            return PackedStringArray([text.misc(343), game.spob(id)?.displayName ?? text.misc(344), "0"])
        }
        return PackedStringArray([text.misc(342), "", "0"])
    }

    // MARK: Landing (the original's two presses)

    /// UI-08: too fast only if cleared and inside the envelope, else too far.
    private enum LandingProblem { case cloaked, tooFast, tooFar }

    private func landingProblem(_ id: Int) -> LandingProblem? {
        guard let p = world?.player, let body = stellarBody(id) else { return .tooFar }
        if p.isEffectivelyCloaked { return .cloaked }
        if canLand(on: body, p) { return nil }
        let d = body.position - p.position
        let rules = plumbing.landingRules
        let reach = rules.reach(radius: body.radius)
        let inside = abs(d.x) < reach && abs(d.y) < reach
        let slow = abs(p.velocity.x) <= rules.speedLimit && abs(p.velocity.y) <= rules.speedLimit
        let cleared = travel.cleared.contains(id)
        if (!cleared || !slow) && inside && cleared { return .tooFast }
        return .tooFar
    }

    /// Envelope is square, speed limit per axis.
    private func canLand(on body: StellarBody, _ p: Ship) -> Bool {
        plumbing.landingRules.canLand(offset: body.position - p.position, radius: body.radius, velocity: p.velocity,
                                      cleared: travel.cleared.contains(body.id), cloaked: p.isEffectivelyCloaked)
    }

    private func attemptLandSelected() -> Int? {
        guard let id = travel.selectedSpob, let p = world?.player, p.isAlive, let body = stellarBody(id),
              body.isLandable || body.isGate, canLand(on: body, p) else { return nil }
        return id
    }

    private func landingRefusalReason(_ spob: SpobRes) -> String? {
        guard let game, let galaxy else { return nil }
        // spöb Flags 0x0080 (land only when destroyed), checked first.
        if spob.landableOnlyWhenDestroyed, !pilot.isStellarDestroyed(spob.id) {
            return OriginalText(game: game).unableToLand(body: OriginalText.Body(spob), stellar: spob.displayName)
        }
        let clearance = LandedServices.landingClearance(
            spob: spob, system: currentSystemID ?? -1, state: pilot, game: game,
            diplomacy: galaxy.makeDiplomacy(), contributedBits: game.contributedBits(pilot: pilot),
            bribed: interact.comm.hasBribeWaiver)
        return LandedServices.refusalMessage(clearance, spob: spob, game: game)
    }

    /// EC-04/EC-05: gates and wormholes share the planet ladder.
    private func playerMayUseGate(_ id: Int) -> Bool {
        guard let spob = game?.spob(id) else { return false }
        return landingRefusalReason(spob) == nil
    }

    /// 0x00459950: ±250 px of the requested stellar grants clearance.
    private func tickTravel() {
        guard let world, dockedSpobID == nil, world.player.isAlive else { return }
        if plumbing.enhancements.forgivingLanding {
            // Enhancement: every body arms silently.
            for body in landTargets() where PlayerLanding.inClearanceRange(offset: body.position - world.player.position) {
                travel.cleared.insert(body.id)
            }
            return
        }
        // EC-25: within 250 px of the bribed stellar the waiver ends (timer 0x2ed, 0x00459950).
        if let paid = interact.comm.bribeWaiverStellar, let body = stellarBody(paid),
           PlayerLanding.inClearanceRange(offset: body.position - world.player.position) {
            interact.comm.consumeBribeWaiver()
            travel.ladderPassed = paid
            travel.landingRequest = paid
        }
        guard let request = travel.landingRequest, !travel.cleared.contains(request),
              let body = stellarBody(request) else { return }
        if PlayerLanding.inClearanceRange(offset: body.position - world.player.position) {
            travel.cleared.insert(request)
            postLandingClearance(request)
        }
    }

    private func postLandingClearance(_ id: Int) {
        guard let game, let spob = game.spob(id), !spob.isUninhabited || spob.isGate else { return }
        let fee = pilot.hasDominated(id) ? 0 : spob.landingFee
        beep(2)   // NovaUi_UpdateTravelEngagementProgress 0x00459950
        post(OriginalText(game: game).landingClearance(
            body: OriginalText.Body(spob), stellar: spob.displayName, pilot: pilot.shipAddressName(game: game), fee: fee) { Int.random(in: 0..<$0) },
             rawCalls: OriginalText.Duration.landing)
    }

    @Callable(autoSnakeCase: true) func landPrompt() -> PackedStringArray {
        guard let world, let game, dockedSpobID == nil, world.player.isAlive, let near = nearestLandTarget(),
              plumbing.landingRules.inReach(offset: near.position - world.player.position, radius: near.radius)
        else { return PackedStringArray(["none", ""]) }
        let p = world.player
        let canNow = !world.playerInEscapePod && canLand(on: near, p)
        let forgiving = plumbing.enhancements.forgivingLanding
        let prompt = PlayerLanding.prompt(canLandNow: canNow, slowEnough: plumbing.landingRules.isSlowEnough(p.velocity),
                                          needsRequest: !forgiving && !travel.cleared.contains(near.id), cloaked: p.isEffectivelyCloaked)
        let name = game.spob(near.id)?.displayName ?? ""
        switch prompt {
        case .land: return PackedStringArray(["land", name])
        case .request: return PackedStringArray(["request", name])
        case .slowDown: return PackedStringArray(["slowDown", name])
        case .none: return PackedStringArray(["none", ""])
        }
    }

    /// 0x00457580, UI-08: first press requests clearance (#81-83, #61-64 fee; uninhabited #53, cleared at once); second lands or says why (#73, #69-72, #65-68).
    /// JSON {result: none|messages|landed|gate|transported, spob, name}.
    @Callable(autoSnakeCase: true) func pressLand() -> String {
        guard let world, let game, dockedSpobID == nil, world.playerJump == nil, nav.quick == nil, travel.gatePicker == nil,
              world.player.isAlive else { return landJSON("none") }
        if travel.selectedSpob == nil, let near = nearestTravelStellar() { selectStellar(near.id) }
        if plumbing.autoLanding || plumbing.enhancements.forgivingLanding {
            return settingsPressLand(world)   // Settings: auto-landing / forgiving landing replace the two presses
        }
        guard let id = travel.selectedSpob, let spob = game.spob(id) else { return landJSON("none") }
        let text = OriginalText(game: game)
        let kind = OriginalText.Body(spob)
        if pilot.destroyedStellars?.contains(id) == true, !spob.landableOnlyWhenDestroyed {
            beep(4)
            post(text.unableToLand(body: kind, stellar: spob.displayName), rawCalls: OriginalText.Duration.landing)
            return landJSON("messages")
        }
        if landingProblem(id) == .cloaked {
            beep(4)
            post(text.misc(73), rawCalls: OriginalText.Duration.landing)
            return landJSON("messages")
        }
        // EC-25: a bribe paid here (timer >= 0x2ee, still selected) docks without the ±250 arm (0x00457580).
        if interact.comm.bribeWaiverStellar == id, travel.landingRequest != id {
            interact.comm.consumeBribeWaiver()
            travel.ladderPassed = id
            travel.landingRequest = id
            travel.cleared.insert(id)
        }
        guard travel.landingRequest == id else {
            // 0x00459950: "No response." sounds snd 150.
            if spob.isUninhabited && !spob.isGate {
                beep(1)   // 0x00459950: the "No response." line sounds snd 150
                post(text.misc(53), rawCalls: OriginalText.Duration.landing)
                travel.landingRequest = id
                travel.cleared.insert(id)
                if let land = attemptLandSelected() { return requestLanding(land) }
                return landJSON("messages")
            }
            // EC-02: clearance reads reputation, so fold in this session's crimes first.
            syncLiveStanding()
            // EC-25: the press consumes the approach timer either way.
            let refusal = landingRefusalReason(spob)
            interact.comm.consumeBribeWaiver()   // EC-25: the press consumes the approach timer however it ends
            if let refusal {
                beep(2)
                post(refusal, rawCalls: OriginalText.Duration.landing)
                travel.selectedSpob = nil
                travel.ladderPassed = nil
                return landJSON("messages")
            }
            travel.ladderPassed = id
            travel.landingRequest = id
            if let body = stellarBody(id), PlayerLanding.inClearanceRange(offset: body.position - world.player.position) {
                return landJSON("messages")   // the clearance line follows on the next tick
            }
            beep(2)
            post(text.landingRequest(body: kind, stellar: spob.displayName, pilot: pilot.shipAddressName(game: game)) { Int.random(in: 0..<$0) }, rawCalls: OriginalText.Duration.landing)
            return landJSON("messages")
        }
        if let land = attemptLandSelected() { return requestLanding(land) }
        beep(4)
        switch landingProblem(id) {
        case .tooFast?: post(text.tooFast(body: kind), rawCalls: OriginalText.Duration.approach)
        case .cloaked?: post(text.misc(73), rawCalls: OriginalText.Duration.landing)
        default: post(text.tooFar(body: kind), rawCalls: OriginalText.Duration.approach)
        }
        return landJSON("messages")
    }

    private func landJSON(_ result: String, spob: Int = -1) -> String {
        Self.json(["result": result, "spob": spob, "name": game?.spob(spob)?.displayName ?? ""] as [String: Any])
    }

    private func requestLanding(_ id: Int, confirmed: Bool = false) -> String {
        guard let game, let spob = game.spob(id) else { return landJSON("none") }
        if pilot.destroyedStellars?.contains(id) == true, !spob.landableOnlyWhenDestroyed {
            // 0x00457580: inactive sprite set.
            post(OriginalText(game: game).unableToLand(body: OriginalText.Body(spob), stellar: spob.displayName),
                 rawCalls: OriginalText.Duration.landing)
            return landJSON("messages")
        }
        // The autopilot arrives without a Land press, so run the refusal ladder here.
        let ladderDone = travel.ladderPassed == id
        travel.ladderPassed = nil
        if spob.isGate {
            if !ladderDone, let reason = landingRefusalReason(spob) {
                beep(2)
                post(reason)
                return landJSON("messages")
            }
            return handleGateLanding(spob)
        }
        if !ladderDone, let reason = landingRefusalReason(spob) {
            post(reason)
            return landJSON("messages")
        }
        if plumbing.confirmLanding, !confirmed {
            plumbing.pendingLandConfirm = id   // Settings > Confirm landing: "Land here?" first
            return landJSON("confirm", spob: id)
        }
        plumbing.pendingLandConfirm = nil
        touchDown(spobID: id, chargeFee: true)
        return landJSON("landed", spob: id)
    }


    /// 0x00457580: the gate fee is charged first, even if the hypergate then does nothing.
    private func handleGateLanding(_ spob: SpobRes) -> String {
        guard let game else { return landJSON("none") }
        LandedServices.chargeGateFee(spob: spob, state: &pilot)
        if spob.isWormhole { return beginWormholeTransport(from: spob) }
        // 0x00456480: a gate with no links does nothing, silently.
        guard !game.gateDestinations(from: spob).isEmpty else { return landJSON("none") }
        travel.openGates.insert(spob.id)
        travel.gatePicker = spob.id
        return landJSON("gate", spob: spob.id)
    }

    /// OS-06.
    private func beginWormholeTransport(from wormhole: SpobRes) -> String {
        guard let game else { return landJSON("none") }
        let story = StoryEngine(game: game, player: pilot)
        // OS-06: raw HyperLink slots (hidden systems possible, duplicates weigh more), else a random link-less wormhole; a refused draw leaves the ship put.
        let outcome = game.wormholeExit(from: wormhole, currentSystem: currentSystemID,
                                        isVisible: { story.isSystemVisible($0) },
                                        rand: { Int.random(in: 0..<max(1, $0)) })
        guard case let .exit(gateSpobID, systemID) = outcome else {
            if outcome == .unusable {
                beep(4)   // Stellar_EnterWormhole 0x00456ca0
                post(OriginalText(game: game).misc(84) + " " + OriginalText(game: game).misc(86))
            }
            return landJSON("messages")
        }
        let dest = (gateSpobID: gateSpobID, systemID: systemID)
        travel.openGates.insert(wormhole.id)
        if travel.deferGateTransport {
            // 0x00456ca0: entry movie (dësc = spöb id) first, then the frontend calls `wormholeEnterPending()`.
            travel.pendingWormhole = (dest.systemID, dest.gateSpobID)
            return Self.json(["result": "wormhole", "spob": dest.gateSpobID, "name": "",
                              "movie_desc": wormhole.id] as [String: Any])
        }
        return transportThroughGate(destSystem: dest.systemID, destGate: dest.gateSpobID)
            ? landJSON("transported", spob: dest.gateSpobID) : landJSON("none")
    }

    /// Default off: the wormhole transports inside `pressLand`.
    @Callable(autoSnakeCase: true) func setGateTransportDeferred(on: Bool) {
        travel.deferGateTransport = on
        if !on { travel.pendingWormhole = nil }
    }

    @Callable(autoSnakeCase: true) func wormholeEnterPending() -> Bool {
        guard let p = travel.pendingWormhole else { return false }
        travel.pendingWormhole = nil
        return transportThroughGate(destSystem: p.system, destGate: p.gate)
    }

    /// {gate, name, here, destinations} or {}; gates bypass fog of war.
    @Callable(autoSnakeCase: true) func gatePickerState() -> String {
        guard let game, let gateID = travel.gatePicker, let gate = game.spob(gateID) else { return "{}" }
        let dests = game.gateDestinations(from: gate, hidden: game.hiddenSystemIDs(for: pilot)).compactMap { d -> [String: Any]? in
            guard let s = game.system(d.systemID) else { return nil }
            return ["gate": d.gateSpobID, "system": d.systemID, "name": s.displayName, "x": s.x, "y": s.y]
        }
        let here = game.system(currentSystemID ?? -1)
        return Self.json(["gate": gateID, "name": gate.displayName, "here": currentSystemID ?? -1,
                          "prompt": OriginalText(game: game).misc(340),
                          "hereX": here?.x ?? 0, "hereY": here?.y ?? 0, "destinations": dests] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func gatePickerOpen() -> Bool { travel.gatePicker != nil }

    @Callable(autoSnakeCase: true) func gatePickerCancel() { travel.gatePicker = nil }

    /// False if the picker is closed or the gate isn't a destination.
    @Callable(autoSnakeCase: true) func gatePickerChoose(destGate: Int) -> Bool {
        guard let game, let gateID = travel.gatePicker, let gate = game.spob(gateID),
              let dest = game.gateDestinations(from: gate, hidden: game.hiddenSystemIDs(for: pilot))
                  .first(where: { $0.gateSpobID == destGate }) else { return false }
        travel.gatePicker = nil
        return transportThroughGate(destSystem: dest.systemID, destGate: dest.gateSpobID)
    }

    /// [a, b, wormhole] from spöb HyperLink1-8, undirected; random-only wormholes add nothing. Map drawing is an enhancement.
    @Callable(autoSnakeCase: true) func navGateLinks() -> PackedInt32Array {
        guard let game, let nv = navigator() else { return PackedInt32Array() }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        func shown(_ id: Int) -> Bool {
            StarMapNavigator.visibility(of: id, explored: known.explored, adjacent: adjacent, charted: known.charted) != .unknown
        }
        var spobSystem: [Int: Int] = [:]
        let systems = game.systems()
        for s in systems { for sp in s.spobs { spobSystem[sp] = s.id } }
        var seen = Set<Int>()
        var flat: [Int32] = []
        for s in systems where !nav.hidden.contains(s.id) {
            for sp in s.spobs {
                guard let gate = game.spob(sp), gate.isGate else { continue }
                for target in gate.hyperLinks {
                    guard let other = spobSystem[target], other != s.id, !nav.hidden.contains(other) else { continue }
                    let a = s.id, b = other
                    guard shown(a), shown(b) else { continue }
                    if seen.insert(min(a, b) * 100_000 + max(a, b)).inserted {
                        flat += [Int32(a), Int32(b), gate.isWormhole ? 1 : 0]
                    }
                }
            }
        }
        return PackedInt32Array(flat)
    }

    /// 0x004a51f0: [{id,x,y,w,h,picts}]; `all` is the enhancement. `picts` are seven zoom PICTs then the full-size fallback.
    @Callable(autoSnakeCase: true) func navNebulae(all: Bool) -> String {
        guard let game else { return "[]" }
        let drawn = all ? nil : storyEngine()?.exploredActiveNebulaIDs()
        let rows = game.nebulae().compactMap { neb -> [String: Any]? in
            if let drawn, !drawn.contains(neb.id) { return nil }
            let base = 9500 + 7 * (neb.id - 128)
            let variants = (0..<7).map { base + $0 }.filter { game.hasPICT($0) }
            let full = [game.nebulaImageID(index: neb.id - 128), game.nebulaImageID(index: neb.id - 128) - 1,
                        game.nebulaImageID(index: neb.id - 128) - 2].first { game.hasPICT($0) }
            guard !variants.isEmpty || full != nil else { return nil }
            return ["id": neb.id, "x": neb.x, "y": neb.y, "w": neb.width, "h": neb.height,
                    "picts": variants, "full": full ?? -1]
        }
        return Self.json(rows)
    }

    /// 0x004aab30: longest prefix among known systems, -1 if none. Selects only; snd 154 hit, 153 miss.
    @Callable(autoSnakeCase: true) func navFind(query: String) -> Int {
        guard let game else { return -1 }
        let known = game.systems().filter { !nav.hidden.contains($0.id) && pilot.isSystemExplored($0.id) }
        if let id = StarMapFind.find(query, in: known.map { ($0.id, $0.displayName) }) {
            nav.selected = id
            beep(5)
            return id
        }
        beep(4)
        return -1
    }

    @Callable(autoSnakeCase: true) func gateIsOpen(id: Int) -> Bool { travel.openGates.contains(id) }

    /// OS-06: no fuel or days; arrives on the far gate's emergence angle at half top speed, escorts with it, Warp out sound. Seen via `take_jump_arrival`.
    private func transportThroughGate(destSystem: Int, destGate: Int) -> Bool {
        guard let world, let game, let galaxy, dockedSpobID == nil, world.playerJump == nil, nav.quick == nil else { return false }
        let ship = world.player
        storyLeavingSystem()
        let abandonedFighters = world.returnJumpingFighters()
        interact.messages += interact.escorts.carryThroughJump(world: world, pilot: &pilot, game: game, via: .gate(destGate))
        pilot.cargo = ship.cargo
        pilot.fuel = ship.fuel
        storyBindHooks()
        let engine = StoryEngine(game: game, player: pilot, services: storyState.services)
        engine.playerJumped(toSystem: destSystem, via: [])
        if !engine.player.activeMissions.isEmpty { engine.missionFlightPass() }
        pilot = engine.player

        let (w, _) = makeConfiguredWorld(game: game, systemID: destSystem, player: ship, galaxy: galaxy)
        if let gate = w.systemContext.bodies.first(where: { $0.id == destGate }) {
            w.placePlayerEmergingFromGate(gate)
        } else {
            w.placePlayerAtHyperspaceArrival(bearing: ship.angle)
        }
        ship.currentTargetID = nil
        ship.wantsToDepart = false
        self.world = w
        self.intent = ControlIntent()
        currentSystemID = destSystem
        pilot.currentSystem = destSystem
        nav.pending = nil
        nav.selected = nil
        refreshNavVisibility()
        if let nv = navigator() { nav.route.arriveViaGate(at: destSystem, linked: nv.isLinked) }
        nav.arrivedIn = game.system(destSystem)?.displayName ?? ""
        resetFrameState()
        postArrivalLine(systemID: destSystem, gateID: destGate, abandonedFighters: abandonedFighters)
        travel.openGates.insert(destGate)          // the arrival gate glows as you pop out
        sound.pending.append(SoundCues.hyperspaceArrive)   // gate travel plays only Warp out
        return true
    }

    @Callable(autoSnakeCase: true) func debugDeathCuesEmitted() -> Int { sound.deathCuesEmitted }
    @Callable(autoSnakeCase: true) func debugBeginDeathBursts(entityID: Int, boomID: Int) {
        sound.deaths.begin(entityID: entityID, at: world?.player.position ?? Vec2(), boomID: boomID, game: game)
    }
    @Callable(autoSnakeCase: true) func debugBoomWithSound() -> Int {
        (128...1100).first { game?.boom($0)?.soundID != nil } ?? -1
    }

    /// Test seam: armor and shield as fractions.
    @Callable(autoSnakeCase: true) func debugEscortStates() -> String {
        guard let world else { return "[]" }
        return Self.json(world.playerEscorts.map {
            ["record": $0.escortRecordID ?? -1, "entity": $0.entityID,
             "shield": $0.shieldFraction, "armor": $0.armorFraction] as [String: Any]
        })
    }

    @Callable(autoSnakeCase: true) func debugAddEscort(shipType: Int) -> Int {
        guard let world, game?.ship(shipType) != nil else { return -1 }
        let rec = pilot.registerEscort(shipType: shipType, name: "Test escort", origin: .hired, hireFee: 0, dailyFee: 0)
        interact.escorts.respawn(world: world, pilot: pilot)
        return rec.id
    }

    /// Test seam: (system, stellar) pairs with positive `MinStatus`.
    @Callable(autoSnakeCase: true) func debugRefusedStellars() -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        var flat: [Int32] = []
        for spob in game.spobs() where spob.isLandable && !spob.isUninhabited && !spob.isGate
            && spob.government >= 128 && spob.minStatus > 0 && spob.minStatus < 32767 && spob.landingFee == 0 {
            if let sys = game.systemContaining(spob: spob.id) { flat += [Int32(sys), Int32(spob.id)] }
            if flat.count >= 80 { break }
        }
        return PackedInt32Array(flat)
    }

    /// Test seam: stock hypergates need positive standing.
    @Callable(autoSnakeCase: true) func debugSetReputation(value: Int) {
        world?.diplomacy?.setReputationHere(value)
    }

    @Callable(autoSnakeCase: true) func debugGates(wormhole: Bool) -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        var flat: [Int32] = []
        for spob in game.spobs() where spob.isGate && spob.isWormhole == wormhole {
            guard let sys = game.systemContaining(spob: spob.id) else { continue }
            var wormholeDest: [(gateSpobID: Int, systemID: Int)] = []
            if wormhole {
                var draw = 0
                if case let .exit(g, s) = game.wormholeExit(from: spob, currentSystem: sys, rand: { n in draw += 1; return (draw * 7919) % max(1, n) }) {
                    wormholeDest = [(g, s)]
                }
            }
            let dests = wormhole ? wormholeDest : game.gateDestinations(from: spob)
            if let d = dests.first { flat += [Int32(sys), Int32(spob.id), Int32(d.systemID), Int32(d.gateSpobID)] }
            if flat.count >= 40 { break }
        }
        return PackedInt32Array(flat)
    }

    @Callable(autoSnakeCase: true) func debugDamageEscorts(fraction: Double) {
        for s in world?.playerEscorts ?? [] {
            s.armor = s.maxArmor * (1 - fraction)
            s.shield = s.maxShield * (1 - fraction)
        }
    }

    // Missions, crons and story text: rules are shared `StoryEngine`; JSON across. GDScript side: StoryScreens.gd, Spaceport.gd.

    private var storyState = StoryState()

    private func storyBindHooks() {
        guard !storyState.hooksBound else { return }
        storyState.hooksBound = true
        let s = storyState.services
        s.isLanded = { [weak self] in self?.dockedSpobID != nil }
        s.stellarName = { [weak self] id in self?.game?.spob(id)?.name ?? "A stellar object" }
        s.onPlaySound = { [weak self] id in
            self?.sound.pending.append(SoundCue(soundID: id, priority: OriginalAudio.Priority.beep))
        }
        s.onSpawnShips = { [weak self] in self?.storyState.spawnRequested = true }
        s.liveFlightShip = { [weak self] in
            guard let self, self.dockedSpobID == nil, let world = self.world, let game = self.game else { return nil }
            return (world.player, game)
        }
        s.onChangeShip = { [weak self] _, _ in
            // In flight the swap is applied between ticks.
            if self?.dockedSpobID == nil { self?.storyState.deferred.swapShip = true }
        }
        s.onMovePlayer = { [weak self] systemID, _ in
            guard let self else { return }
            self.currentSystemID = systemID
            if self.dockedSpobID == nil { self.storyState.deferred.moveToSystem = systemID }
        }
        s.onStellarDestroyed = { [weak self] id, destroyed in
            guard let self else { return }
            let name = self.game?.spob(id)?.name ?? "A stellar object"
            _ = (name, destroyed)   // the original prints no line for a story Y/Z stellar op
        }
        s.onReleaseShips = { [weak self] id in
            guard let self, let world = self.world, let galaxy = self.galaxy else { return }
            if self.dockedSpobID != nil {
                _ = world.despawnMissionShips(missionID: id)
            } else {
                _ = world.releaseMissionShips(missionID: id) { type in
                    AIType(raw: galaxy.game.ship(type)?.inherentAI ?? 0)
                }
            }
        }
        // EC-20.
        s.onEscortDeparted = { [weak self] recordID in
            guard let world = self?.world else { return }
            for ship in world.playerEscorts where ship.escortRecordID == recordID {
                ship.brain?.leaderID = nil
                world.removeShip(entityID: ship.entityID)
            }
        }
        // snd 151 (#284), 153 (#285), 154 (`Q`).
        s.onOverlay = { [weak self] text in
            guard let self else { return }
            let list = self.game?.stringList(2002)
            let beep = text == list?.string(at: 0x11c) ? 2 : (text == list?.string(at: 0x11d) ? 4 : 5)
            if let cue = SoundCues.beep(beep) { self.sound.pending.append(cue) }
            self.storyState.services.messages.append(text)
        }
    }

    /// Seeded per landing, stable within a visit.
    private func storyEngine() -> StoryEngine? {
        guard let game else { return nil }
        storyBindHooks()
        let seed = dockedSpobID.map { StoryEngine.landingSeed(player: pilot, spobID: $0) } ?? 0xE7CA11
        return StoryEngine(game: game, player: pilot, services: storyState.services, seed: seed)
    }

    private func storyCommit(_ engine: StoryEngine) {
        pilot = engine.player
        if storyState.spawnRequested {
            storyState.spawnRequested = false
            storySpawnShips()
        }
    }

    /// No-op while docked; the takeoff rebuild does it.
    private func storySpawnShips() {
        guard dockedSpobID == nil, let host = storyState.host, let engine = storyEngine() else { return }
        if FlightMissions.spawnActiveShips(engine: engine, host: host,
                                           currentSystem: currentSystemID ?? pilot.currentSystem) {
            pilot = engine.player
        }
    }

    private func storyWorldRebuilt() {
        guard game != nil, let world else { return }
        storyState.host = WorldMissionShipHost(world: world, viewHalfExtent: storyState.viewHalfExtent)
        storyState.sightingClock = 0
        storyState.spawnRequested = false
        storySpawnShips()
    }

    /// 0x0041ad50.
    private func storyLeavingSystem() {
        guard let game, let world else { return }
        FlightMissions.creditSurvivingAuxShips(world.collectSurvivingAuxiliaryShips(), state: &pilot, game: game)
    }

    /// Also mission failures: `Flags2` 0x0004 disabled/destroyed, `Flags` 0x8000 boarded.
    private func storyNote(_ event: WorldEvent) {
        guard game != nil else { return }
        switch event {
        case let .missionShipGoalReached(missionID, _, goal, _):
            guard let engine = storyEngine() else { return }
            FlightMissions.shipGoalReached(engine: engine, missionID: missionID, goal: goal)
            storyCommit(engine)
            world?.player.cargo = pilot.cargo
            autosave(.event)
        case let .missionShipLost(missionID, goal):
            guard let engine = storyEngine() else { return }
            FlightMissions.shipLost(engine: engine, missionID: missionID, goal: goal)
            storyCommit(engine)
            autosave(.event)
        case let .missionAuxShipsArrived(missionID, count):
            guard let m = game?.mission(missionID), !m.infiniteAuxShips,
                  let i = pilot.activeMissions.firstIndex(where: { $0.missionID == missionID }) else { return }
            let left = pilot.activeMissions[i].auxShipsRemaining ?? m.auxShipCount
            pilot.activeMissions[i].auxShipsRemaining = max(0, left - count)
        case let .shipDisabled(entityID, _) where entityID == World.playerEntityID:
            storyFailActive { $0.failIfPlayerDisabled }
        case .playerDying:
            storyFailActive { $0.failIfPlayerDisabled }
        case let .shipBoarded(entityID, _) where entityID == World.playerEntityID:
            storyFailActive { $0.flags1 & 0x8000 != 0 }
        default:
            break
        }
    }

    private func storyFailActive(where predicate: (MissionRes) -> Bool) {
        guard let engine = storyEngine(), FlightMissions.failActive(engine: engine, where: predicate) else { return }
        storyCommit(engine)
        // #284, once (0x004192d0).
        if let game { storyState.services.messages.append(OriginalText(game: game).missionFailedLine) }
        if let cue = SoundCues.beep(2) { sound.pending.append(cue) }   // snd 151
        autosave(.event)
    }

    /// Sighting pass every 3 s of flight.
    private func tickStory(dt: Double) {
        guard let game, let world else { return }
        storyState.sightingClock += dt
        if storyState.sightingClock >= 3 {
            storyState.sightingClock = 0
            if dockedSpobID == nil, world.player.isAlive, let host = storyState.host,
               !pilot.activeMissions.isEmpty {
                host.viewHalfExtent = storyState.viewHalfExtent
                let due = FlightMissions.dueSightings(state: pilot, game: game, host: host)
                if !due.isEmpty, let engine = storyEngine() {
                    for id in due { engine.missionShipsSighted(missionID: id) }
                    storyCommit(engine)
                }
            }
        }
        storyApplyDeferred()
    }

    /// A hull swap keeps damage and position.
    private func storyApplyDeferred() {
        let ops = storyState.deferred
        storyState.deferred = StoryWorldOps()
        guard dockedSpobID == nil, let world, let game, let galaxy, let sysID = currentSystemID else { return }
        if let target = ops.moveToSystem {
            let ship = world.player
            let (w, _) = makeConfiguredWorld(game: game, systemID: target, player: ship, galaxy: galaxy)
            ship.currentTargetID = nil
            self.world = w
            self.intent = ControlIntent()
            currentSystemID = target
            pilot.currentSystem = target
            pilot.exploredSystems.insert(target)
            refreshNavVisibility()
            resetFrameState()
        } else if ops.swapShip {
            let old = world.player
            guard let player = galaxy.makeLoadedShip(pilot.shipType, extraOutfits: pilot.outfits, at: old.position,
                                                      includeDefaultItems: false, includeHullWeapons: false)
            else { return }
            player.angle = old.angle
            player.velocity = old.velocity
            player.cargo = pilot.cargo
            Munitions.loadCarriedFighters(into: player, state: pilot, game: game)
            player.fuel = pilot.fuel.map { min($0, player.maxFuel) } ?? player.maxFuel
            // MS-18: a disabled hull is repaired a point at a time until no longer disabled.
            player.armor = min(old.armor, player.maxArmor)
            player.shield = min(old.shield, player.maxShield)
            while player.disabled, player.armor < player.maxArmor { player.armor += 1 }
            let (w, _) = makeConfiguredWorld(game: game, systemID: sysID, player: player, galaxy: galaxy)
            player.position = old.position
            player.currentTargetID = nil
            self.world = w
            self.intent = ControlIntent()
            resetFrameState()
        }
    }


    @Callable(autoSnakeCase: true) func storyTextPending() -> Bool { !storyState.services.texts.isEmpty }

    /// {title, text, pict, desc}; -1 = none.
    @Callable(autoSnakeCase: true) func storyTextInfo() -> String {
        guard let t = storyState.services.texts.first else { return "{}" }
        let pict = t.descID.flatMap { game?.desc($0)?.pictureID }.flatMap { game?.hasPICT($0) == true ? $0 : nil } ?? -1
        return Self.json(["title": t.title, "text": t.text, "pict": pict, "desc": t.descID ?? -1] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func storyTextDismiss() {
        if !storyState.services.texts.isEmpty { storyState.services.texts.removeFirst() }
    }

    @Callable(autoSnakeCase: true) func storyBlocksFlight() -> Bool {
        !storyState.services.texts.isEmpty || offerModalPending()
    }

    private func offerModalPending() -> Bool {
        storyState.services.pendingOffer != nil && !storyState.inlineOffer
    }

    @Callable(autoSnakeCase: true) func offerPending() -> Bool { offerModalPending() }

    @Callable(autoSnakeCase: true) func offerState() -> String {
        guard let o = storyState.services.pendingOffer else { return "{}" }
        var dest = ""
        if let engine = storyEngine(), let d = engine.offerDestination(for: o.mission) {
            dest = "\(d.stellar), \(d.system)"
        }
        let pict = o.pictureID.flatMap { game?.hasPICT($0) == true ? $0 : nil } ?? -1
        return Self.json(["id": o.mission.id, "title": o.title, "text": o.briefingText, "pict": pict,
                          "accept": o.acceptButton, "refuse": o.refuseButton, "canRefuse": o.canRefuse,
                          "canAccept": o.canAccept, "destination": dest] as [String: Any])
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func offerAccept() -> Bool {
        guard let offer = storyState.services.pendingOffer, let engine = storyEngine() else { return false }
        let ok = engine.accept(offer.mission.id)
        storyCommit(engine)
        gapsSettlePersOffer(offer.mission, accepted: ok, engine: engine)
        autosave(.event)
        storyState.services.pendingOffer = nil
        storyState.inlineOffer = false
        return ok
    }

    @Callable(autoSnakeCase: true) func offerDecline() {
        guard let offer = storyState.services.pendingOffer, let engine = storyEngine() else { return }
        engine.decline(offer.mission.id)
        storyCommit(engine)
        gapsSettlePersOffer(offer.mission, accepted: false, engine: engine)
        autosave(.event)
        storyState.services.pendingOffer = nil
        storyState.inlineOffer = false
    }

    /// 0x00448670: `at` spaceport|trade|shipyard|outfitter|bar. 0 none, 1 window up, 2 activated silently.
    @Callable(autoSnakeCase: true) func offerRoll(at: String) -> Int {
        guard storyState.services.pendingOffer == nil, let spobID = dockedSpobID, let engine = storyEngine() else { return 0 }
        let location: MissionOfferLocation
        switch at {
        case "spaceport": location = .mainSpaceport
        case "trade": location = .tradeCenter
        case "shipyard": location = .shipyard
        case "outfitter": location = .outfitter
        case "bar": location = .bar
        default: return 0
        }
        let mission = engine.nextLaneOffer(at: location, spob: spobID)
        pilot = engine.player                        // the offer context latch
        guard let mission else { return 0 }
        storyState.inlineOffer = false
        if !engine.present(mission) {
            storyCommit(engine)
            autosave(.event)
            return 2
        }
        return 1
    }

    /// 0x00448660.
    @Callable(autoSnakeCase: true) func offerClearContext() {
        guard let engine = storyEngine() else { return }
        engine.clearLaneOfferContext()
        pilot = engine.player
    }


    /// 0x0043c470: {open, text, date}; `announce` also queues the refusal text.
    @Callable(autoSnakeCase: true) func bbsOpen(announce: Bool) -> String {
        guard let engine = storyEngine(), let spobID = dockedSpobID else { return Self.json(["open": false, "text": ""] as [String: Any]) }
        let refusal = engine.missionBBSRefusal(spob: spobID)
        pilot = engine.player
        storyState.services.pendingOffer = nil
        storyState.inlineOffer = false
        if announce, let refusal, !refusal.isEmpty { storyState.services.showStoryText(refusal, title: "") }
        return Self.json(["open": refusal == nil, "text": refusal ?? "", "date": game.map { OriginalText(game: $0).date(for: pilot) } ?? ""] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func bbsList() -> String {
        guard let engine = storyEngine(), let spobID = dockedSpobID else { return "[]" }
        let rows = engine.missionComputerList(spob: spobID).map { ["id": $0.id, "name": engine.resolvedName(for: $0)] as [String: Any] }
        pilot = engine.player
        return Self.json(rows)
    }

    /// 1 = shown, 2 = activated at once.
    @Callable(autoSnakeCase: true) func bbsSelect(id: Int) -> Int {
        guard let engine = storyEngine(), let m = game?.mission(id) else { return 0 }
        storyState.inlineOffer = true
        if !engine.present(m) {
            storyCommit(engine)
            autosave(.event)
            storyState.services.pendingOffer = nil
            storyState.inlineOffer = false
            return 2
        }
        return 1
    }

    /// A failed activation keeps the board open.
    @discardableResult
    @Callable(autoSnakeCase: true) func bbsAccept() -> Bool {
        guard let offer = storyState.services.pendingOffer, let engine = storyEngine() else { return false }
        let ok = engine.accept(offer.mission.id)
        storyCommit(engine)
        autosave(.event)
        if ok { storyState.services.pendingOffer = nil; storyState.inlineOffer = false }
        return ok
    }

    /// 0x0043c470 action 6, 0x00442510 action 4; mïsn Flags 0x0100, else -1.
    @Callable(autoSnakeCase: true) func missionMapPreselect() -> Int {
        guard let offer = storyState.services.pendingOffer, let engine = storyEngine() else { return -1 }
        return engine.offerHighlightSystem(for: offer.mission) ?? -1
    }

    @Callable(autoSnakeCase: true) func bbsClose() {
        storyState.services.pendingOffer = nil
        storyState.inlineOffer = false
        if let engine = storyEngine() { engine.clearLaneOfferContext(); pilot = engine.player }
    }


    /// 0x0047c8e0, EC-26: resets the previous race winner.
    @Callable(autoSnakeCase: true) func barOpened() { gaps.race = RaceSession() }

    /// `dësc` spöb + 9872.
    @Callable(autoSnakeCase: true) func barInfo() -> String {
        guard let game, let spob = dockedSpob else { return "{}" }
        let pict = SpaceportStory.barPictureID(game: game, spob: spob).flatMap { game.hasPICT($0) ? $0 : nil } ?? -1
        return Self.json(["text": SpaceportStory.barText(game: game, spob: spob), "pict": pict,
                          "gamble": buttonLabel(11, "Gamble"), "holovid": buttonLabel(12, "Holovid"),
                          "hire": buttonLabel(13, "Hire Escort"), "canHire": PilotEconomy.canAddEscort(pilot),
                          "leave": buttonLabel(1, "Leave")] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func holovidInfo() -> String {
        guard let game, let spob = dockedSpob else { return "{}" }
        let h = SpaceportStory.holovid(game: game, player: pilot, spob: spob)
        return Self.json(["pict": game.hasPICT(h.pict) ? h.pict : -1, "text": h.text] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func storyLabels() -> String {
        Self.json(["missionBBS": buttonLabel(16, "Mission BBS"), "accept": buttonLabel(26, "Accept"),
                   "abort": buttonLabel(35, "Abort"), "done": buttonLabel(5, "Done"), "leave": buttonLabel(1, "Leave"),
                   "general": buttonLabel(36, "General"), "cargo": buttonLabel(37, "Cargo"),
                   "extras": buttonLabel(38, "Extras"), "honors": buttonLabel(39, "Honors"),
                   "jettison": buttonLabel(61, "Jettison Cargo")] as [String: String])
    }


    /// UI-13: rows are [label, value].
    @Callable(autoSnakeCase: true) func playerInfo() -> String {
        guard let game, let galaxy else { return "{}" }
        syncLiveStanding()   // a kill a moment ago must show in the rating
        let pages = PlayerInfoPages(game: game, player: pilot)
        var figures: PlayerInfoPages.ShipFigures?
        if dockedSpobID == nil, let world, world.player.isAlive {
            let p = world.player
            let ticks = OriginalClock.ticksPerSecond
            figures = PlayerInfoPages.ShipFigures(
                turnDegPerTick: p.stats.playerTurnDegPerTick,
                thrustPerTick2: p.stats.acceleration / (ticks * ticks),
                maxSpeedPerTick: world.effectiveMaxSpeed(of: p) / ticks,
                shield: p.shield, maxShield: p.maxShield, armor: p.armor, maxArmor: p.maxArmor,
                destroyed: !p.isAlive, fuel: p.fuel)
        }
        func rows(_ r: [PlayerInfoPages.Row]) -> [[String]] { r.map { [$0.label, $0.value] } }
        return Self.json([
            "general": ["left": rows(pages.leftColumn(figures)), "right": rows(pages.rightColumn(figures)),
                        "economy": pages.dailyEconomy()] as [String: Any],
            "cargo": pages.cargo(shipCapacity: PilotEconomy.shipCargoCapacity(pilot, galaxy: galaxy),
                                 fleetCapacity: PilotEconomy.cargoCapacity(pilot, galaxy: galaxy)),
            "extras": pages.extras(tradeInValue: PilotEconomy.tradeInValue(pilot, game: game)),
            "honors": pages.honors(), "canJettison": pages.canJettison,
            "date": OriginalText(game: game).date(for: pilot),
        ] as [String: Any])
    }

    /// 0x0041f330, UI-13: dumps the hold and abortable mission cargo; returns STR# 2002 #289 or "". Pods: `freeflight_transforms`.
    @Callable(autoSnakeCase: true) func jettisonCargo() -> String {
        guard let game, let engine = storyEngine() else { return "" }
        let docked = dockedSpobID != nil
        let thrown = engine.jettisonCargo(docked: docked)
        storyCommit(engine)
        world?.player.cargo = pilot.cargo
        autosave(.event)
        if !docked, thrown.total > 0 { gapsSpawnJettisonPods(total: thrown.total, ordinaryTotal: thrown.ordinaryTotal) }
        guard !docked, thrown.total > 0, !thrown.missionFailedShown else { return "" }
        return game.stringList(2002)?.string(at: 289) ?? ""
    }

    @Callable(autoSnakeCase: true) func missionList() -> String {
        guard let engine = storyEngine() else { return "[]" }
        let rows = engine.activeMissionSummaries().map { m -> [String: Any] in
            ["id": m.id, "name": m.name, "brief": m.payload, "objective": m.objective,
             "destination": m.destinationSpob, "system": m.destinationSystem,
             "destinationId": m.destinationSpobID ?? -1, "systemId": m.destinationSystemID ?? -1,
             "canAbort": m.canAbort, "failed": m.failed]
        }
        return Self.json(rows)
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func missionAbort(id: Int) -> Bool {
        guard let m = game?.mission(id), m.canAbort, pilot.activeMission(id) != nil, let engine = storyEngine() else { return false }
        engine.abortMission(id)
        storyCommit(engine)
        autosave(.event)
        return true
    }


    @Callable(autoSnakeCase: true) func drainStoryMessages() -> PackedStringArray {
        defer { storyState.services.messages.removeAll() }
        return PackedStringArray(storyState.services.messages)
    }

    @Callable(autoSnakeCase: true) func takeCloseSpaceportScreen() -> Bool {
        defer { storyState.services.closeScreenRequested = false }
        return storyState.services.closeScreenRequested
    }

    @Callable(autoSnakeCase: true) func takeForcedLaunch() -> Bool {
        defer { storyState.services.forcedLaunch = false }
        return storyState.services.forcedLaunch
    }

    /// World units, for the observe goal.
    @Callable(autoSnakeCase: true) func setStoryViewSize(width: Double, height: Double) {
        storyState.viewHalfExtent = Vec2(width / 2, height / 2)
        storyState.host?.viewHalfExtent = storyState.viewHalfExtent
    }

    @Callable(autoSnakeCase: true) func pilotDateText() -> String {
        game.map { OriginalText(game: $0).date(for: pilot) } ?? ""
    }

    @Callable(autoSnakeCase: true) func pilotDayNumber() -> Int { pilot.date.julianDay }

    @Callable(autoSnakeCase: true) func debugPlacePlayerAtSpob(spobID: Int) -> Bool {
        guard let world, let body = world.systemContext.bodies.first(where: { $0.id == spobID }) else { return false }
        world.player.position = body.position
        world.player.velocity = Vec2()
        return true
    }

    /// Test seam (EC-04): dominated waives `MinStatus`.
    @Callable(autoSnakeCase: true) func debugDominateStellar(spobID: Int) {
        pilot.dominate(spobID)
    }

    /// Test seam (UI-06); -1 = none.
    @Callable(autoSnakeCase: true) func debugNearestTravelStellar() -> Int {
        nearestTravelStellar()?.id ?? -1
    }

    /// Test seam (OS-08); -1 = none aboard.
    @Callable(autoSnakeCase: true) func debugBombFuse() -> Int { gaps.bombFuse ?? -1 }

    // Story Guide data, built in the background; poll `story_map_ready()` after `story_map_begin()`. Old map stays readable during rebuilds.

    private var storyMapState = StoryMapState()

    @discardableResult
    @Callable(autoSnakeCase: true) func storyMapBegin() -> Bool {
        guard let game else { return false }
        storyMapState.begin(game: game, player: pilot)
        return true
    }

    @Callable(autoSnakeCase: true) func storyMapReady() -> Bool {
        storyMapState.hasMap && !storyMapState.isBuilding
    }

    /// {lanes:[{key,title,done,total,complete,govt,govtName,color,plugin,current,currentName,currentStatus}], untagged}.
    @Callable(autoSnakeCase: true) func storyMapLanes() -> String {
        guard let game else { return "{\"lanes\":[],\"untagged\":0}" }
        return Self.json(storyMapState.lanesJSON(game: game))
    }

    /// [{id,name,step,status,depth,connector,current,objective,reward,offeredAt,synopsis,govt,govtName,blockers,jumps,cross,deadEnds,canAbort}].
    @Callable(autoSnakeCase: true) func storyFlow(key: String) -> String {
        guard let game else { return "[]" }
        return Self.json(storyMapState.flowJSON(key: key, game: game, player: pilot))
    }

    /// {key,title}, or "" (untagged or still prewarming; the first call starts it).
    @Callable(autoSnakeCase: true) func storyTag(missionId: Int) -> String {
        guard let game, let t = storyMapState.tag(forMission: missionId, game: game) else { return "" }
        return Self.json(["key": t.key, "title": t.title])
    }

    @Callable(autoSnakeCase: true) func storyTagsReady() -> Bool { storyMapState.tagsReady }

    @Callable(autoSnakeCase: true) func debugSetBit(bit: Int, on: Bool) {
        if on { pilot.setBit(bit) } else { pilot.clearBit(bit) }
    }

    @Callable(autoSnakeCase: true) func debugCompleteMission(id: Int) -> Bool {
        guard let engine = storyEngine() else { return false }
        engine.startMission(id)
        engine.completeMission(id)
        storyCommit(engine)
        return pilot.completedMissions.contains(id)
    }

    // Flight visuals: rules in FlightVisuals.swift; GDScript only draws.

    private func advanceFlightVisuals(dt: Double) {
        guard let world = self.world else { return }
        flightVisuals.advance(world: world, game: game, dt: dt,
                              renderAngle: { self.renderAngle(of: $0) }, renderPosition: { self.renderPosition(of: $0) })
        flightVisuals.advanceStellars(world: world, game: game, systemID: currentSystemID, dt: dt,
                                      destroyed: pilot.destroyedStellars ?? [])
    }

    /// Test seam: mode 0 jump-in, 1 gate emergence; id or -1.
    @Callable(autoSnakeCase: true) func debugSpawnArrival(shipType: Int, mode: Int) -> Int {
        guard let world, let galaxy else { return -1 }
        let p = world.player
        let pos = Vec2(p.position.x + 500 * sin(p.angle), p.position.y + 500 * cos(p.angle))
        guard let ship = galaxy.makeShip(shipType, at: pos, angle: p.angle + .pi) else { return -1 }
        _ = mode
        return world.addNPC(ship, arrival: .hyperspace)
    }

    @Callable(autoSnakeCase: true) func shipLayerStride() -> Int { FlightVisuals.layerStride }

    /// `shipLayerStride()` floats per ship: 0 base set, 1 heading frame, 2 framesPerSet, 3 alt set, 4 running lights, 5 weapon glow, 6 shield flare, 7 engine glow alpha, 8 disabled, 9 bank (+1 left), 10 opacity, 11-13 tint, 14 fog 0-31, 15 blend, 16-18 blend rgb, 19 gate-hidden, 20 gate-white, 21 ion, 22 thrust 0/1/2, 23 raw flare, 24 over-speed px/s, 25 gate emergence.
    /// Overlay frame = (set * framesPerSet + heading) % sheetFrameCount.
    @Callable(autoSnakeCase: true) func shipLayers() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        return PackedFloat32Array(flightVisuals.shipLayerRows(world: world))
    }

    /// [frame, destroyed 0/1, fog], same order as `bodyTransforms()`.
    @Callable(autoSnakeCase: true) func stellarStates() -> PackedFloat32Array {
        PackedFloat32Array(flightVisuals.stellarRows)
    }

    /// [wëap id, animFrame, heading degrees].
    @Callable(autoSnakeCase: true) func projectileExtra() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        var flat: [Float] = []
        flat.reserveCapacity(world.projectiles.count * 3)
        for shot in world.projectiles {
            flat.append(Float(shot.weaponID)); flat.append(Float(shot.animFrame)); flat.append(Float(shot.headingDegrees))
        }
        return PackedFloat32Array(flat)
    }

    /// 0-31; empty without murk.
    @Callable(autoSnakeCase: true) func projectileFog() -> PackedFloat32Array {
        guard let world = self.world else { return PackedFloat32Array() }
        let murk = world.effectiveMurk(for: world.player)
        guard murk > 0 else { return PackedFloat32Array() }
        let o = renderPosition(of: world.player)
        var flat: [Float] = []
        flat.reserveCapacity(world.projectiles.count)
        for shot in world.projectiles {
            let r = renderPosition(of: shot)
            flat.append(Float(MurkFog.level(murk: murk, dx: r.x - o.x, dy: r.y - o.y)))
        }
        return PackedFloat32Array(flat)
    }

    @Callable(autoSnakeCase: true) func beamWeapons() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        return PackedInt32Array(world.activeBeams.map { Int32($0.weaponID) })
    }

    @Callable(autoSnakeCase: true) func weaponVisual(weaponID: Int) -> PackedFloat32Array {
        PackedFloat32Array(flightVisuals.weaponVisual(weaponID, game: game))
    }

    /// Ship Animations off = no banking or anim sets; Reduce flashing = steady exhaust.
    @Callable(autoSnakeCase: true) func setFlightOptions(shipAnimations: Bool, reduceFlashing: Bool) {
        flightVisuals.setShipAnimations(shipAnimations)
        flightVisuals.reduceFlashing = reduceFlashing
    }

    /// [x, y, hullRadius, class]; class 0 threat, 1 other, 2 squad, 3 disabled; cicn 10008 + 4*class + corner.
    @Callable(autoSnakeCase: true) func targetReticle() -> PackedFloat32Array {
        guard let world = self.world, let tid = world.player.currentTargetID, let ship = world.ship(id: tid)
        else { return PackedFloat32Array() }
        let r = renderPosition(of: ship)
        let cls: Float
        switch world.reticleClass(of: ship) {
        case .threat: cls = 0
        case .other: cls = 1
        case .squad: cls = 2
        case .disabled: cls = 3
        }
        return PackedFloat32Array([Float(r.x), Float(r.y), Float(ship.radius), cls])
    }

    /// Dominated nav cursor uses cicn 10004-10007.
    @Callable(autoSnakeCase: true) func stellarDominatedVisual(id: Int) -> Bool {
        world?.dominatedStellars.contains(id) ?? false
    }

    @Callable(autoSnakeCase: true) func playerMaxSpeed() -> Double {
        guard let w = world else { return 0 }
        return w.player.stats.maxSpeed
    }

    /// `[w, h]`; used for reticle (10008-10023), nav cursor (10000-10007), smoke puffs (1000 + 8n).
    @Callable(autoSnakeCase: true) func cicnInfo(id: Int) -> PackedInt32Array {
        guard let d = flightVisuals.cicn(id, game: game) else { return PackedInt32Array() }
        return PackedInt32Array([Int32(d.surfaceWidth), Int32(d.surfaceHeight)])
    }

    @Callable(autoSnakeCase: true) func cicnRgba(id: Int) -> PackedByteArray {
        guard let d = flightVisuals.cicn(id, game: game) else { return PackedByteArray() }
        return PackedByteArray(d.rgba)
    }

    // Hire, escorts, gambling, scans, përs offers, eject/cloak/self-destruct, click-select. Rules are shared NovaSwiftStory.

    private var gaps = GapsState()


    @Callable(autoSnakeCase: true) func hireList() -> String {
        guard let c = shopContext() else { return "{}" }
        let rows: [[String: Any]] = EscortHire.stock(game: c.game, spob: c.spob, state: pilot).map { s in
            let pict = c.game.shipPictID(for: s).flatMap { c.game.hasPICT($0) ? $0 : nil } ?? -1
            return ["id": s.id, "name": s.displayName, "category": EscortHire.categoryLabel(s.escortCategory),
                    "shield": s.shield, "armor": s.armor, "guns": s.maxGuns, "turrets": s.maxTurrets,
                    "price": EscortHire.price(s, state: pilot, spob: c.spob, galaxy: c.galaxy),
                    "perDay": s.escortDailyFee, "description": EscortHire.pilotDescription(s, game: c.game),
                    "pict": pict, "locked": !NCBTest(s.availBits).evaluate(pilot),
                    "canHire": EscortHire.canHire(s, state: pilot, spob: c.spob, galaxy: c.galaxy)]
        }
        return Self.json(["ships": rows, "credits": pilot.credits, "hasRoom": PilotEconomy.canAddEscort(pilot),
                          "labels": ["hire": buttonLabel(13, "Hire Escort"), "done": buttonLabel(5, "Done")]]
                         as [String: Any])
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func hireEscort(id: Int) -> Bool {
        guard let c = shopContext(), let ship = c.game.ship(id),
              EscortHire.stock(game: c.game, spob: c.spob, state: pilot).contains(where: { $0.id == id })
        else { return false }
        return EscortHire.hire(&pilot, ship, spob: c.spob, galaxy: c.galaxy)
    }


    @discardableResult
    @Callable(autoSnakeCase: true) func escortRequestUpgrade(record: Int) -> Bool {
        guard let game else { return false }
        return PilotEconomy.requestEscortUpgrade(&pilot, recordID: record, game: game) != nil
    }

    @Callable(autoSnakeCase: true) func escortCancelUpgrade(record: Int) {
        PilotEconomy.cancelEscortUpgrade(&pilot, recordID: record)
    }

    @discardableResult
    @Callable(autoSnakeCase: true) func escortRequestSale(record: Int) -> Bool {
        PilotEconomy.requestEscortSale(&pilot, recordID: record)
    }

    @Callable(autoSnakeCase: true) func escortCancelSale(record: Int) {
        PilotEconomy.cancelEscortSale(&pilot, recordID: record)
    }

    /// 0x004229d0: marked sales and upgrades (EC-22), then one payroll period (EC-20).
    private func gapsDeparting(from spobID: Int) {
        guard let game, let spob = game.spob(spobID) else { return }
        let disabled = Set(world?.playerEscorts.filter(\.disabled).compactMap(\.escortRecordID) ?? [])
        let pass = PilotEconomy.processEscortFleetAtStellar(&pilot, spob: spob, game: game, disabled: disabled)
        if pass.transactions > 0 {
            visitDays.escortsSoldOrUpgraded += pass.transactions
            storyState.services.showStoryText(PilotEconomy.escortFleetPassText(pass, game: game), title: "")
        }
        gapsPayEscorts(periods: 1)
    }

    /// EC-20: one period per spaceport visit, travel days per jump; unpaid escorts defect.
    private func gapsPayEscorts(periods: Int) {
        guard periods > 0, !pilot.hiredEscorts.isEmpty, let engine = storyEngine() else { return }
        let disabled = Set(world?.playerEscorts.filter(\.disabled).compactMap(\.escortRecordID) ?? [])
        engine.processEscortPayroll(periods: periods, skipping: disabled)
        pilot = engine.player
    }


    /// {colors:[{name,idle,chosen,win,lose}] (PICT ids, -1 none), chooser, credits, standard, max, prompt, winLabel, labels}.
    @Callable(autoSnakeCase: true) func gambleInfo() -> String {
        guard let game else { return "{}" }
        func pict(_ id: Int) -> Int { game.hasPICT(id) ? id : -1 }
        let s = game.stringList(2002)
        let colors: [[String: Any]] = RaceColor.allCases.map {
            ["name": $0.name, "idle": pict($0.idlePictID), "chosen": pict($0.chosenPictID),
             "win": pict($0.winPictID), "lose": pict($0.losePictID)]
        }
        return Self.json([
            "colors": colors, "chooser": pict(RaceColor.chooserPictID), "credits": pilot.credits,
            "standard": LandedServices.RaceBet.standardWager(credits: pilot.credits),
            "max": LandedServices.RaceBet.maxPromptedWager(credits: pilot.credits),
            "prompt": s?.string(at: 372) ?? "Amount to bet:", "winLabel": s?.string(at: 370) ?? "Your winnings",
            "labels": ["bet1000": buttonLabel(14, "Bet 1000"), "bet": buttonLabel(59, "Bet"),
                       "leave": buttonLabel(1, "Leave")],
        ] as [String: Any])
    }

    /// pick 0 blue to 3 red; a win pays 4x. `ok` false charges nothing.
    @Callable(autoSnakeCase: true) func gambleBet(pick: Int, wager: Int) -> String {
        guard let color = RaceColor(index: pick) else { return Self.json(["ok": false] as [String: Any]) }
        var credits = pilot.credits
        guard let o = gaps.race.place(pick: color, amount: wager, credits: &credits,
                                      rand: { Int.random(in: 0..<$0) }) else {
            return Self.json(["ok": false, "credits": pilot.credits] as [String: Any])
        }
        pilot.credits = credits
        let text = game.map { OriginalText(game: $0) }
        let unit = text?.misc(o.stake < 2 ? 32 : 33) ?? "credits"
        let line: String
        if o.won {
            line = "\(game?.stringList(2002)?.string(at: 370) ?? "Your winnings"): \(OriginalText.grouped(o.payout)) \(unit)"
        } else {
            line = "\(o.winner.name) wins — you lose \(OriginalText.grouped(o.stake)) \(unit)."
        }
        return Self.json(["ok": true, "winner": o.winner.index, "pick": pick, "stake": o.stake, "payout": o.payout,
                          "net": o.net, "credits": pilot.credits, "text": line] as [String: Any])
    }


    @discardableResult
    private func gapsPlayerScanned(by govt: Int, scannerLabel: String? = nil) -> PlayerScanOutcome? {
        guard let game, let world, govt >= 0 else { return nil }
        pilot.cargo = world.player.cargo             // pickups made in flight
        let out = ContrabandScan.scanPlayer(state: &pilot, game: game, scannerGovt: govt, services: storyState.services,
                                            scannerLabel: scannerLabel)
        if !out.failedMissionIDs.isEmpty { beep(2) } // Ship_ScanPlayerForContraband 0x00401800, snd 151
        if let r = out.result, r.foundContraband {
            if r.smugglingPenalty > 0 { world.diplomacy?.recordSmuggling(against: govt) }
            beep(5)                                  // the scan result line sounds snd 154
        }
        for line in out.messages { post(line) }
        world.player.cargo = pilot.cargo
        if !out.failedMissionIDs.isEmpty || out.result != nil { _ = autosave(.event) }
        return out
    }

    /// EC-24: 0-1024 frame counter, once per sim tick in flight.
    private func gapsAfterTick(_ world: World) {
        guard world.player.isAlive, let galaxy else { return }
        for _ in 0..<world.rawCallsThisStep {
            gaps.junkFrame = (gaps.junkFrame + 1) % PilotEconomy.junkCargoFramePeriod
            guard PilotEconomy.junkCargoEventDue(frame: gaps.junkFrame) else { continue }
            var held = pilot
            held.cargo = world.player.cargo
            if PilotEconomy.runJunkCargoEvent(&held, galaxy: galaxy) {
                world.player.cargo = held.cargo
                pilot.cargo = held.cargo
            }
        }
        gapsHazardTick(world)
    }

    /// OS-08: fuse counts 30 Hz flight ticks.
    private func gapsHazardTick(_ world: World) {
        guard dockedSpobID == nil, let game, !pilot.outfits.isEmpty else { gaps.bombFuse = nil; return }
        switch HazardOutfits.tick(fuse: &gaps.bombFuse, pilot: &pilot, ship: world.player, game: game) {
        case .none:
            break
        case let .detonated(line, _):
            post(line)
        case let .nonlethal(_, boomID, line):
            post(line, rawCalls: 400)   // "Your <outfit> has exploded!" (#39-41), 0x190 raw calls
            world.emitExplosion(at: world.player.position, radius: 24, boomID: boomID)
        }
    }

    private func gapsMined(cargoType: Int, quantity: Int) {
        guard let world, let galaxy else { return }
        var held = pilot
        held.cargo = world.player.cargo
        guard WorldPilotLink.collectMined(cargoType: cargoType, quantity: quantity, pilot: &held, galaxy: galaxy) != nil
        else { return }
        world.player.cargo = held.cargo
        pilot.cargo = held.cargo
    }

    /// AI-29: snd 151.
    private func gapsPlayerBoarded(by boarderID: Int, ratio: Int) {
        guard let world, let game else { return }
        var cargo = world.player.cargo
        var credits = pilot.credits
        let line = WorldPilotLink.resolveBoarding(world: world, game: game, boarderID: boarderID, ratio: ratio,
                                                  cargo: &cargo, credits: &credits)
        world.player.cargo = cargo
        pilot.cargo = cargo
        pilot.credits = credits
        if let line, !line.isEmpty {
            post(line)
            beep(2)   // Boarding_BoardShipAndTransferCargo 0x00412550, snd 151
        }
    }


    private func gapsNote(_ event: WorldEvent) {
        guard let game else { return }
        switch event {
        case let .shipScanned(scannerID, targetID, _) where targetID == World.playerEntityID:
            // 0x00401800: nothing is printed when a scan starts, only the result.
            if let world, let scanner = world.ship(id: scannerID) {
                _ = gapsPlayerScanned(by: scanner.government, scannerLabel: world.broadcastLabel(of: scanner, game: game))
            }
        case let .playerEjected(previous, newClass, intoPod, _):
            // OS-02: a pod can't lead, so escorts are released.
            EscapePodRespawn.eject(&pilot, from: previous, into: newClass, game: game)
            if intoPod { pilot.escorts = nil }
            let strs = game.stringList(2002)
            if !intoPod { post("\(strs?.string(at: 52) ?? "") \(game.ship(newClass)?.displayName ?? "").", rawCalls: 0x200) }
            _ = autosave(.event)
        case let .asteroidMined(cargoType, quantity, _):
            gapsMined(cargoType: cargoType, quantity: quantity)
        case let .playerBoarded(boarderID, ratio):
            gapsPlayerBoarded(by: boarderID, ratio: ratio)
        case .personGrudge, .personDefeated, .reinforcementsCalled:
            if WorldPilotLink.note(event: event, pilot: &pilot) { _ = autosave(.event) }
        case .escapePodRespawn:
            gaps.podRespawnPending = true
        case .playerDestroyed:
            gaps.playerDestroyed = true
        default:
            break
        }
    }

    /// Outside the tick loop: the respawn rebuilds the world.
    private func gapsTick() {
        if gaps.podRespawnPending {
            gaps.podRespawnPending = false
            gapsRespawnFromPod()
        }
    }

    /// OS-02: missions abandoned, class-zero ship at a nearby friendly shipyard, 15-44 days pass.
    private func gapsRespawnFromPod() {
        guard let game, let galaxy, var engine = storyEngine() else { return }
        let deathSystem = currentSystemID ?? pilot.currentSystem
        for id in pilot.activeMissions.map(\.missionID) { engine.abortMission(id) }
        pilot = engine.player
        EscapePodRespawn.resetToClassZero(&pilot, game: game)
        engine = storyEngine() ?? engine
        let target = EscapePodRespawn.respawnStellar(from: deathSystem, state: pilot, game: game,
                                                     isVisible: { engine.isSystemVisible($0) })
        let systemID = target?.system ?? game.systems().first?.id ?? deathSystem
        pilot.currentSystem = systemID
        pilot.exploredSystems.insert(systemID)
        pilot.landedSpob = nil
        var rng = NovaRandom(seed: UInt64(pilot.date.julianDay) &* 2_654_435_761 &+ UInt64(systemID))
        if let days = storyEngine() {
            days.advanceDays(EscapePodRespawn.driftDays(roll30: rng.range(30)))
            pilot = days.player
        }
        EscapePodRespawn.finishRespawn(&pilot, game: game, galaxy: galaxy,
                                       registrationDigits: (0..<4).map { _ in rng.range(9) + 1 })
        _ = autosave(.podRespawn)
        _ = makeWorld(systemID: systemID)
        world?.player.position = Vec2(50, -50)
        world?.player.angle = 0
        storyState.services.showStoryText(game.descText(13999), title: "")
    }

    @Callable(autoSnakeCase: true) func takePlayerDestroyed() -> Bool {
        defer { gaps.playerDestroyed = false }
        return gaps.playerDestroyed
    }

    private func gapsPresentPersOffer(personID: Int, missionID: Int) {
        guard let game, let engine = storyEngine(), let mission = game.mission(missionID) else { return }
        gaps.persOfferPerson = personID
        if FlightPersOffer.present(missionID: missionID, engine: engine, game: game) {
            storyState.inlineOffer = false
            if game.pers(personID)?.offerMissionOnBoard != true {
                beep(5)    // Ship_HandlePlayerTargetActionCommand 0x00454910: the offer sounds snd 154
            }
        } else {
            storyCommit(engine)    // a can't-refuse offer with no text activated silently
            gapsSettlePersOffer(mission, accepted: engine.player.activeMission(missionID) != nil, engine: engine)
        }
    }

    private func gapsSettlePersOffer(_ mission: MissionRes, accepted: Bool, engine: StoryEngine) {
        world?.finishPersOffer(accepted: accepted)
        guard let game, let pid = gaps.persOfferPerson else { return }
        gaps.persOfferPerson = nil
        var state = pilot
        FlightPersOffer.settle(personID: pid, mission: mission, accepted: accepted, engine: engine,
                               state: &state, world: world, game: game)
        pilot = state
    }


    /// UI-15: counts down while held.
    @Callable(autoSnakeCase: true) func setSelfDestruct(held: Bool) { gaps.selfDestructHeld = held }

    /// oütf ModType 17; snd 153 if none.
    @Callable(autoSnakeCase: true) func toggleCloak() {
        guard let world else { return }
        if !world.player.hasCloak { beep(4) }   // 0x0044b120
        world.togglePlayerCloak()   // the original prints nothing for a cloak toggle (only snd 380/381)
    }

    /// OS-02: needs a pod or ejectable bay; works while disabled.
    @Callable(autoSnakeCase: true) func requestEject() { world?.requestEject() }

    @Callable(autoSnakeCase: true) func canEject() -> Bool { world?.canPlayerEject ?? false }

    @Callable(autoSnakeCase: true) func recallFighters() {
        guard let world, !world.player.fighterBays.isEmpty else { return }
        world.playerRecallFighters()
    }


    @Callable(autoSnakeCase: true) func freeflightTransforms() -> PackedFloat32Array {
        guard let world else { return PackedFloat32Array() }
        var flat: [Float] = []
        for box in world.freeflightObjects {
            flat.append(Float(lerp(box.renderPrevPosition.x, box.position.x, interpolationAlpha)))
            flat.append(Float(lerp(box.renderPrevPosition.y, box.position.y, interpolationAlpha)))
        }
        return PackedFloat32Array(flat)
    }

    /// [spïn id (500 + set), rotation frame]; sprite kind 7.
    @Callable(autoSnakeCase: true) func freeflightStyles() -> PackedInt32Array {
        guard let world else { return PackedInt32Array() }
        var flat: [Int32] = []
        for box in world.freeflightObjects { flat.append(Int32(500 + box.spriteSet)); flat.append(Int32(box.spriteFrame)) }
        return PackedInt32Array(flat)
    }

    /// 0x0041f330, UI-13: player throws clamp(trunc(total / 5), 1, 12) pods; freighter escorts (InherentAI < 3) their share.
    private func gapsSpawnJettisonPods(total: Int, ordinaryTotal: Int) {
        guard let world, let galaxy else { return }
        func pods(_ tons: Double) -> Int { tons > 0 ? min(12, max(1, Int(tons / 5))) : 0 }
        world.spawnJettisonedPods(from: world.player, count: pods(Double(total)))
        let fleet = PilotEconomy.cargoCapacity(pilot, galaxy: galaxy)
        guard fleet > 0 else { return }
        for escort in world.playerEscorts where escort.missionID == nil && escort.escortRecordID != nil {
            guard let hull = galaxy.game.ship(escort.shipTypeID), hull.inherentAI < 3 else { continue }
            let share = Double(ordinaryTotal) * Double(hull.cargoSpace) / Double(fleet)
            world.spawnJettisonedPods(from: escort, count: pods(share))
        }
    }


    /// Ship, else stellar within radius + 15, own ship clears target, empty clears stellar. {kind: ship|stellar|player|none, id}.
    @Callable(autoSnakeCase: true) func clickSelect(x: Double, y: Double) -> String {
        guard let world, let game, dockedSpobID == nil, world.player.isAlive else {
            return Self.json(["kind": "none", "id": -1] as [String: Any])
        }
        let p = Vec2(x, y)
        // 0x00438fc7: sprite rect, grown 16 per side when under 48 px.
        if let npc = world.npcs.first(where: { npc in
            guard npc.isAlive, world.canTarget(npc, by: world.player) else { return false }
            let half = npc.radius * 2 < 48 ? npc.radius + 16 : npc.radius
            let d = npc.position - p
            return abs(d.x) <= half && abs(d.y) <= half
        }) {
            _ = world.selectTarget(id: npc.entityID)
            return Self.json(["kind": "ship", "id": npc.entityID] as [String: Any])
        }
        let hit = world.systemContext.bodies
            .filter { (($0.position - p).length) <= $0.radius + 15 }
            .min { ($0.position - p).length < ($1.position - p).length }
        if let body = hit {
            selectStellar(body.id)
            if let spob = game.spob(body.id) { gapsGateClicked(spob) }
            return Self.json(["kind": "stellar", "id": body.id] as [String: Any])
        }
        if (world.player.position - p).length <= world.player.radius + 24 {
            world.clearPlayerTarget()
            return Self.json(["kind": "player", "id": 0] as [String: Any])
        }
        travel.selectedSpob = nil
        return Self.json(["kind": "none", "id": -1] as [String: Any])
    }

    private func gapsGateClicked(_ spob: SpobRes) {
        guard let game else { return }
        if spob.isWormhole {
            return   // no status line in the original (the Land key's request line is all it shows)
        } else if spob.isHypergate {
            if playerMayUseGate(spob.id) {
                travel.openGates.insert(spob.id)
            } else {
                beep(2)     // 0x00457580: snd 151 + STR# 2002 #81
                post(OriginalText(game: game).misc(81))
            }
        }
    }


    @Callable(autoSnakeCase: true) func debugSetCredits(amount: Int) { pilot.credits = amount }

    @Callable(autoSnakeCase: true) func debugGiveCargo(id: Int, tons: Int) {
        pilot.cargo[id, default: 0] += tons
        world?.player.cargo = pilot.cargo
    }

    @Callable(autoSnakeCase: true) func debugDockAt(spobID: Int) -> Bool {
        guard game?.spob(spobID) != nil else { return false }
        touchDown(spobID: spobID, chargeFee: false)
        return true
    }

    @Callable(autoSnakeCase: true) func debugJunkSpots() -> String {
        guard let game else { return "[]" }
        return Self.json(game.junks().map {
            ["junk": $0.id, "name": $0.name, "boughtAt": $0.highs, "soldAt": $0.lows, "flags": Int($0.flags),
             "scanMask": Int($0.scanMask)] as [String: Any]
        })
    }

    @Callable(autoSnakeCase: true) func debugScanPlayer(govt: Int) -> String {
        guard let out = gapsPlayerScanned(by: govt) else { return "{}" }
        return Self.json(["fine": out.result?.fine ?? 0, "found": out.result?.foundContraband ?? false,
                          "warning": out.result?.warningOnly ?? false, "cargo": out.result?.contrabandCargo ?? [],
                          "failed": out.failedMissionIDs, "credits": pilot.credits, "messages": out.messages] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func debugPolicingGovts() -> String {
        guard let game else { return "[]" }
        return Self.json(game.govts().filter { $0.scanMask != 0 && $0.smugglePenalty != 0 }.map {
            ["id": $0.id, "scanMask": Int($0.scanMask), "scanFine": $0.scanFine, "smugPenalty": $0.smugglePenalty] as [String: Any]
        })
    }

    @Callable(autoSnakeCase: true) func debugRunJunkEvent() -> Bool {
        guard let world, let galaxy else { return false }
        var held = pilot
        held.cargo = world.player.cargo
        let changed = PilotEconomy.runJunkCargoEvent(&held, galaxy: galaxy)
        world.player.cargo = held.cargo
        pilot.cargo = held.cargo
        return changed
    }

    @Callable(autoSnakeCase: true) func debugPrepareEject() {
        world?.player.hasEscapePod = true
        world?.player.heldDisabled = true
    }

    @Callable(autoSnakeCase: true) func debugPlayerShipType() -> Int { world?.player.shipTypeID ?? -1 }

    @Callable(autoSnakeCase: true) func debugEscortRecords() -> String {
        Self.json(pilot.escortWing.map { ["record": $0.id, "ship": $0.shipType, "origin": "\($0.origin)",
                                          "pendingSale": $0.pendingSale == true, "pendingUpgrade": $0.pendingUpgradeTo ?? -1,
                                          "dailyFee": $0.dailyFee,
                                          "sellValue": game?.ship($0.shipType).map { PilotEconomy.escortSellValue(for: $0) } ?? 0,
                                          "upgradeCost": game?.ship($0.shipType)?.escortUpgradeCost ?? 0] as [String: Any] })
    }

    @Callable(autoSnakeCase: true) func debugAddCapturedEscort(shipType: Int) -> Int {
        guard let game, let ship = game.ship(shipType) else { return -1 }
        return pilot.registerEscort(shipType: shipType, name: ship.name, origin: .captured).id
    }

    @Callable(autoSnakeCase: true) func debugUpgradableShip() -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        for s in game.ships() where s.escortUpgradesTo >= 128 && s.escortUpgradeCost > 0 {
            guard let t = game.ship(s.escortUpgradesTo), NCBTest(t.availBits).evaluate(pilot) else { continue }
            return PackedInt32Array([Int32(s.id), Int32(t.id), Int32(s.escortUpgradeCost)])
        }
        return PackedInt32Array()
    }

    @Callable(autoSnakeCase: true) func debugClearEscorts() {
        for e in pilot.escortWing { pilot.removeEscort(id: e.id) }
    }

    @Callable(autoSnakeCase: true) func debugMovePlayer(x: Double, y: Double) {
        world?.player.position = Vec2(x, y)
        world?.player.velocity = Vec2()
    }

    @Callable(autoSnakeCase: true) func debugCargoHeld(id: Int) -> Int { world?.player.cargo[id] ?? 0 }

    @Callable(autoSnakeCase: true) func debugPilotShipType() -> Int { pilot.shipType }

    @Callable(autoSnakeCase: true) func debugEquipCloak() -> Bool {
        guard let game, let o = game.outfits().first(where: { $0.has(.cloak) }) else { return false }
        pilot.grantOutfit(o.id)
        return makeWorld(systemID: currentSystemID ?? -1)
    }

    @Callable(autoSnakeCase: true) func debugGiveIff() -> Bool {
        guard let game, let o = game.outfits().first(where: { $0.has(.iff) }) else { return false }
        pilot.grantOutfit(o.id)
        return makeWorld(systemID: currentSystemID ?? -1)
    }

    @Callable(autoSnakeCase: true) func debugPersOffers() -> String {
        guard let game else { return "[]" }
        return Self.json(game.perses().filter { $0.linkMission >= 128 && game.mission($0.linkMission) != nil }.map {
            ["pers": $0.id, "mission": $0.linkMission, "onBoard": $0.offerMissionOnBoard,
             "deactivate": $0.deactivateAfterMission, "leave": $0.leaveAfterMission] as [String: Any]
        })
    }

    @Callable(autoSnakeCase: true) func debugPresentPersOffer(personID: Int, missionID: Int) -> Bool {
        gapsPresentPersOffer(personID: personID, missionID: missionID)
        return storyState.services.pendingOffer != nil
    }


    @Callable(autoSnakeCase: true) func debugStanding() -> String {
        syncLiveStanding()
        let here = world?.diplomacy?.reputationHere ?? 0
        return Self.json(["rating": pilot.combatRating, "worldRating": world?.playerCombatRating ?? -1,
                          "legalHere": here, "pilotLegal": pilot.systemReputation?[currentSystemID ?? -1] ?? 0,
                          "strictWorld": world?.strictPlay ?? false, "strictPilot": pilot.isStrictPlay,
                          "system": currentSystemID ?? -1, "sysGovt": world?.diplomacy?.currentSystemGovernment ?? -1,
                          "credits": pilot.credits, "ranks": Array(pilot.activeRanks).sorted()] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func debugSystemIds() -> PackedInt32Array {
        PackedInt32Array((game?.systems().prefix(8) ?? []).map { Int32($0.id) })
    }

    @Callable(autoSnakeCase: true) func debugCommitCrime(kind: String, govt: Int, strength: Int) {
        guard let dip = world?.diplomacy else { return }
        switch kind {
        case "kill": dip.recordKill(of: govt, shipStrength: strength)
        case "disable": dip.recordDisable(of: govt)
        case "board": dip.recordBoard(of: govt)
        default: dip.recordSmuggling(against: govt)
        }
    }

    @Callable(autoSnakeCase: true) func debugKillNpc() -> String {
        guard let world, let npc = world.npcs.first(where: { $0.isAlive && $0.missionID == nil }) else { return "{}" }
        npc.killedByPlayer = true
        npc.killCredited = true
        npc.armor = 0
        let out: [String: Any] = ["govt": npc.government, "strength": Int(npc.combatStrength), "person": npc.personID ?? -1]
        step(dt: Self.fixedStep * 2)
        return Self.json(out)
    }

    @Callable(autoSnakeCase: true) func debugEquipScoop() -> Bool {
        guard let game, let o = game.outfits().first(where: { $0.has(.miningScoop) }) else { return false }
        pilot.grantOutfit(o.id)
        return makeWorld(systemID: currentSystemID ?? -1)
    }

    @Callable(autoSnakeCase: true) func debugMineBoxes(cargoType: Int, count: Int, ticks: Int) -> Int {
        guard let world else { return 0 }
        let before = world.player.cargo[cargoType] ?? 0
        for _ in 0..<count { world.spawnFreeflightObject(at: world.player.position, cargoType: cargoType, spriteSet: 0) }
        for _ in 0..<ticks { step(dt: Self.fixedStep) }
        return (world.player.cargo[cargoType] ?? 0) - before
    }

    @Callable(autoSnakeCase: true) func debugHoldHasRoom() -> Bool { world?.playerHoldHasRoom() ?? false }

    @Callable(autoSnakeCase: true) func debugPersGate(id: Int) -> PackedInt32Array {
        guard let world else { return PackedInt32Array() }
        return PackedInt32Array([world.persSpawnEligible(id) ? 1 : 0, world.playerPersGrudges.contains(id) ? 1 : 0])
    }

    @Callable(autoSnakeCase: true) func debugPersEvent(id: Int, defeated: Bool) {
        let e: WorldEvent = defeated ? .personDefeated(personID: id) : .personGrudge(personID: id)
        gapsNote(e)
    }

    @Callable(autoSnakeCase: true) func debugGatedPers() -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        if let p = game.perses().first(where: { !$0.activeOn.isEmpty }) { return PackedInt32Array([Int32(p.id), 1]) }
        if let p = game.perses().first { return PackedInt32Array([Int32(p.id), 0]) }
        return PackedInt32Array()
    }

    @Callable(autoSnakeCase: true) func debugBoardPlayer(ratio: Int) -> String {
        guard let world, let boarder = world.npcs.first(where: { $0.isAlive }) else { return "{}" }
        let c0 = world.player.cargo.values.reduce(0, +), cr0 = pilot.credits
        gapsNote(.playerBoarded(byShipID: boarder.entityID, ratio: ratio))
        return Self.json(["cargoLost": c0 - world.player.cargo.values.reduce(0, +),
                          "creditsLost": cr0 - pilot.credits] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func debugDefenseState() -> String {
        syncLiveStanding()
        func keyed<V>(_ m: [Int: V]?) -> [String: Any] { Dictionary(uniqueKeysWithValues: (m ?? [:]).map { (String($0.key), $0.value as Any) }) }
        return Self.json(["garrisons": keyed(pilot.stellarGarrisons), "reinforce": keyed(pilot.reinforcementRetriggerDays),
                          "armor": keyed(pilot.stellarStrengthLeft),
                          "worldGarrisons": keyed(world?.stellarGarrisons),
                          "worldArmor": keyed(world?.stellarArmor)] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func debugSetGarrison(spobID: Int, count: Int) {
        world?.debugSetGarrison(spobID: spobID, count: count)
    }

    @Callable(autoSnakeCase: true) func debugDefendedStellar() -> Int {
        guard let world, let game else { return -1 }
        return world.systemContext.bodies.first { game.spob($0.id)?.hasDefenseFleet == true }?.id ?? -1
    }

    @Callable(autoSnakeCase: true) func debugDemandTribute(spobID: Int) -> String {
        guard let world else { return "" }
        world.playerCombatRating = 20_000
        return "\(world.demandTribute(spobID: spobID))"
    }

    @Callable(autoSnakeCase: true) func debugReinforcementsCalled(days: Int) {
        gapsNote(.reinforcementsCalled(systemID: currentSystemID ?? -1, retriggerDays: days))
    }

    @Callable(autoSnakeCase: true) func debugSpawnSeed() -> String {
        Self.json(["seed": String(GameSession.worldSeed(systemID: currentSystemID ?? 0, day: pilot.date.julianDay)),
                   "day": pilot.date.julianDay] as [String: Any])
    }

    @Callable(autoSnakeCase: true) func debugAdvanceDays(days: Int) {
        guard let engine = storyEngine() else { return }
        engine.advanceDays(days)
        pilot = engine.player
    }

    @Callable(autoSnakeCase: true) func debugGatedShip() -> Int {
        game?.ships().first { !$0.appearOn.isEmpty }?.id ?? -1
    }

    @Callable(autoSnakeCase: true) func debugShipAppearOn(id: Int) -> String { game?.ship(id)?.appearOn ?? "" }

    @Callable(autoSnakeCase: true) func debugShipGate(id: Int) -> Bool { world?.shipSpawnEligible(id) ?? true }

    @Callable(autoSnakeCase: true) func debugSystemWithDefendedStellar() -> PackedInt32Array {
        guard let game else { return PackedInt32Array() }
        for spob in game.spobs() where spob.hasDefenseFleet {
            if let sys = game.systemContaining(spob: spob.id) { return PackedInt32Array([Int32(sys), Int32(spob.id)]) }
        }
        return PackedInt32Array()
    }

    @Callable(autoSnakeCase: true) func debugSetStellarArmor(spobID: Int, value: Double) {
        world?.stellarArmor[spobID] = value
    }

    @Callable(autoSnakeCase: true) func debugGiveBomb(lethal: Bool) -> Bool {
        guard let game, let o = game.outfits().first(where: { $0.modifiers.contains { $0.0 == (lethal ? .bomb : .nonlethalBomb) } })
        else { return false }
        pilot.grantOutfit(o.id)
        gaps.bombFuse = 300
        return true
    }

    @Callable(autoSnakeCase: true) func debugPersDefeated(id: Int) -> Bool { pilot.isPersDefeated(id) }

    // Settings: frontend sends Apple `GameSettings` names and raw values as JSON to `apply_settings`; rules are shared. Applies to the live and later worlds.

    private func makeConfiguredWorld(game: NovaGame, systemID: Int, player: Ship,
                                     galaxy: Galaxy) -> (world: World, galaxy: Galaxy) {
        // A1/A3/A5/A7: fold in the outgoing world first (diplomacy is cached per galaxy and the seed overwrites it), then seed before the initial fill.
        syncLiveStanding()
        WorldPilotLink.seedDiplomacy(galaxy.makeDiplomacy(), pilot: pilot, game: game, systemID: systemID)
        let built = GameSession.makeWorld(game: game, systemID: systemID, player: player, galaxy: galaxy,
                                          combatTuning: plumbing.combatTuning,
                                          seed: GameSession.worldSeed(systemID: systemID, day: pilot.date.julianDay),
                                          spawnModel: plumbing.traffic.spawnModel,
                                          enhancements: plumbing.enhancements,
                                          configure: { [weak self] w in
            guard let self else { return }
            WorldPilotLink.configure(world: w, game: game, pilot: { [weak self] in self?.pilot ?? PlayerState() })
            WorldPilotLink.applyDefenseState(world: w, game: game, pilot: self.pilot, systemID: systemID,
                                             escortOrdersChanged: { [weak self] in self?.pilot.escortCategoryOrders = $0 })
        })
        plumbing.configure(built.world)
        plumbing.resetForNewWorld()
        return built
    }

    /// A1/A5: call wherever the world might be discarded or read.
    private func syncLiveStanding() {
        guard let game else { return }
        if let world {
            WorldPilotLink.syncLive(world: world, game: game, pilot: &pilot)
        } else if let galaxy {
            WorldPilotLink.foldStanding(galaxy.makeDiplomacy(), game: game, pilot: &pilot)
        }
    }

    @Callable(autoSnakeCase: true) func applySettings(json: String) -> Bool {
        let formation = plumbing.enhancements.formationFlying
        guard plumbing.apply(json: json) else { return false }
        if let game, plumbing.enhancements.formationFlying != formation {
            // The galaxy bakes in the flight model, so formation changes need a fresh one.
            galaxy = Galaxy(game: game, flightTuning: plumbing.flightTuning)
        }
        if let world { plumbing.configure(world) }
        return true
    }

    @Callable(autoSnakeCase: true) func settingsState() -> String { plumbing.stateJSON(world: world) }

    /// Godot can't query Caps Lock, so the frontend pushes it.
    @Callable(autoSnakeCase: true) func setCapsLock(on: Bool) { plumbing.capsLock = on }

    /// Compass radians, 0 = up, clockwise. Stick aim and turn keys win.
    @Callable(autoSnakeCase: true) func setMouseAim(active: Bool, heading: Double) {
        plumbing.mouseAimHeading = active ? heading : nil
    }

    /// 16 floats, row-major RGBA (CIColorMatrix rows); empty for none or unknown.
    @Callable(autoSnakeCase: true) func colorblindMatrix(mode: String) -> PackedFloat32Array {
        guard let rows = ColorblindFilter(rawValue: mode)?.matrixRows else { return PackedFloat32Array() }
        return PackedFloat32Array(rows.flatMap { $0 }.map { Float($0) })
    }

    @Callable(autoSnakeCase: true) func debugLandTargets() -> PackedInt32Array {
        PackedInt32Array(landTargets().map { Int32($0.id) })
    }
    @Callable(autoSnakeCase: true) func debugStellarPosition(id: Int) -> Vector2 {
        stellarBody(id).map { Vector2(x: Float($0.position.x), y: Float($0.position.y)) } ?? Vector2()
    }
    @Callable(autoSnakeCase: true) func debugTeleportPlayer(x: Double, y: Double) {
        world?.player.position = Vec2(x, y)
        world?.player.velocity = Vec2()
    }

    @Callable(autoSnakeCase: true) func speedMultiplier() -> Double { plumbing.multiplier }

    @Callable(autoSnakeCase: true) func x2Active() -> Bool { abs(plumbing.multiplier - 2) < 1e-9 }

    @Callable(autoSnakeCase: true) func isAutoLanding() -> Bool { plumbing.autoLandTarget != nil }

    @Callable(autoSnakeCase: true) func cancelAutoLand() { plumbing.autoLandTarget = nil }

    @Callable(autoSnakeCase: true) func pendingLandConfirm() -> Int { plumbing.pendingLandConfirm ?? -1 }

    @Callable(autoSnakeCase: true) func confirmLanding(accept: Bool) -> String {
        guard let id = plumbing.pendingLandConfirm else { return landJSON("none") }
        plumbing.pendingLandConfirm = nil
        guard accept, dockedSpobID == nil, world?.player.isAlive == true else { return landJSON("none") }
        return requestLanding(id, confirmed: true)
    }

    /// Invert turn, then autopilot (manual input cancels it), else mouse aim.
    private func settingsPlayerIntent(_ raw: ControlIntent) -> ControlIntent {
        func inverted(_ r: ControlIntent) -> ControlIntent {
            var i = r
            if plumbing.invertTurn { swap(&i.turnLeft, &i.turnRight) }   // "Invert turn direction"
            return i
        }
        if let id = plumbing.autoLandTarget {
            if raw.turnLeft || raw.turnRight || raw.thrust || raw.reverse {
                plumbing.autoLandTarget = nil
                return inverted(raw)
            }
            guard let world, dockedSpobID == nil, let body = stellarBody(id), body.isLandable || body.isGate else {
                plumbing.autoLandTarget = nil
                return ControlIntent()
            }
            switch AutoLandPilot.step(player: world.player, body: body, rules: plumbing.landingRules,
                                      cleared: travel.cleared.contains(id)) {
            case .arrived:
                plumbing.autoLandTarget = nil
                _ = requestLanding(id)   // the Apple container's `onAutoLandArrived`
                return ControlIntent()
            case .fly(let flying):
                return flying
            }
        }
        var i = inverted(raw)
        if i.desiredHeading == nil, let heading = plumbing.mouseAimHeading, world?.playerJump == nil {
            i.desiredHeading = heading
        }
        return i
    }

    /// A docked player isn't simulated, so tell the sync driver.
    private func syncNetLanded() {
        guard let nb = netBridge, !nb.closed else { return }
        nb.driver.isLocalPlayerLanded = dockedSpobID != nil
    }

    private func settingsSpeed(_ world: World) -> Double {
        var coopSpeed: Double?
        if let nb = netBridge, !nb.closed { coopSpeed = nb.session.sessionRules.gameSpeedMultiplier }
        plumbing.x2Flag = coopSpeed != nil ? false : plumbing.evaluateX2Flag(world)
        let m = GameSpeedRules.effectiveMultiplier(setting: plumbing.gameSpeed.multiplier, x2Flag: plumbing.x2Flag,
                                                   coopOverride: coopSpeed)
        plumbing.multiplier = m
        world.timeScale = m
        world.x2Mode = plumbing.x2Flag
        return m
    }

    private func settingsAutoTarget(_ world: World) {
        let firing = intent.firePrimary
        if plumbing.autoTargetAfterFiring, firing, !plumbing.wasFiring, world.player.currentTargetID == nil {
            let found = plumbing.enhancements.nearestFirstTargeting ? world.selectNearestTarget(hostileOnly: true)
                                                                    : world.selectNearestHostileThreat()
            beepForNearestTarget(found: found, was: nil)
        }
        plumbing.wasFiring = firing
    }

    /// Auto-landing flies to the body (second press cancels); forgiving lands in one press without clearance.
    private func settingsPressLand(_ world: World) -> String {
        if plumbing.autoLanding {
            if plumbing.autoLandTarget != nil {
                plumbing.autoLandTarget = nil
                return landJSON("none")
            }
            for id in [travel.selectedSpob, nearestLandTarget()?.id].compactMap({ $0 }) {
                guard let body = stellarBody(id), body.isLandable || body.isGate else { continue }
                plumbing.autoLandTarget = id
                selectStellar(id)
                // So the 250 px arm runs for this body.
                if !plumbing.enhancements.forgivingLanding, travel.landingRequest != id { travel.landingRequest = id }
                return landJSON("autoland", spob: id)
            }
        }
        let p = world.player
        if plumbing.enhancements.forgivingLanding {
            if let near = nearestLandTarget(), canLand(on: near, p) { return requestLanding(near.id) }
        } else if let id = attemptLandSelected() {
            return requestLanding(id)
        }
        return landJSON("none")
    }

    // Sound: PCM per `snd ` id, cues from shared `SoundCues`, voices from `SoundVoiceBoard` (16). No mixing rules in GDScript.

    @Callable(autoSnakeCase: true) func soundInfo(id: Int) -> PackedInt32Array {
        guard let s = game?.sound(id), !s.samples.isEmpty else { return PackedInt32Array() }
        return PackedInt32Array([Int32(s.sampleRate.rounded()), 1, 16, Int32(s.frameCount)])
    }

    /// Signed 16-bit LE mono; cache per id.
    @Callable(autoSnakeCase: true) func soundPcm(id: Int) -> PackedByteArray {
        guard let s = game?.sound(id), !s.samples.isEmpty else { return PackedByteArray() }
        return PackedByteArray(s.pcm16LE())
    }

    @Callable(autoSnakeCase: true) func soundIds() -> PackedInt32Array {
        PackedInt32Array((game?.soundIDs() ?? []).map { Int32($0) })
    }

    /// n 1-5 = snd 150-154, priority 1.
    @Callable(autoSnakeCase: true) func soundBeep(n: Int) {
        if let cue = SoundCues.beep(n) { sound.pending.append(cue) }
    }

    @Callable(autoSnakeCase: true) func soundStop(id: Int) { sound.board.stop(soundID: id) }

    @Callable(autoSnakeCase: true) func soundStride() -> Int { 6 }
    @Callable(autoSnakeCase: true) func soundVoiceCount() -> Int { OriginalAudio.slotCount }

    /// 6 floats: [node, soundID, gain, action, rate, interface]; action 1 start, 0 re-level, 2 stop; gain 0 past the 8 heard; interface 1 adds that slider.
    /// Mono, 200 px / 850²/d². Call once per frame.
    @Callable(autoSnakeCase: true) func drainSoundCues() -> PackedFloat32Array {
        let now = ProcessInfo.processInfo.systemUptime
        let listener = world?.player.position ?? Vec2()
        let cues = sound.pending
        sound.pending.removeAll(keepingCapacity: true)
        for cue in cues {
            let length = soundLength(cue.soundID)
            let played = length > 0
                && sound.board.play(cue, listener: listener, duration: length, now: now)
            if cue.soundID == sound.chatterSoundID {
                // `DAT_00591a8c`: hold the next chatter line until this one ends.
                sound.chatterSoundID = nil
                if played { sound.chatterEnd = now + length } else { world?.combatChatterPlaying = false }
            }
        }
        var rows: [Float] = []
        for c in sound.board.commands(now: now) {
            rows.append(contentsOf: [Float(c.node), Float(c.soundID), c.gain, Float(c.action.rawValue),
                                     Float(c.rate), c.interfaceVolume ? 1 : 0])
        }
        return PackedFloat32Array(rows)
    }

    private func soundLength(_ id: Int) -> Double {
        if let hit = sound.durations[id] { return hit }
        let length = game?.sound(id).map { $0.samples.isEmpty ? 0 : $0.duration } ?? 0
        sound.durations[id] = length
        return length
    }

    /// Red Alert snd 370, Klaxxon snd 371, Warp up (cut at 350 / multiplier), chatter hold.
    private func tickSoundAlarms(dt: Double) {
        guard let world else { return }
        let bursts = sound.deaths.advance(dt: dt)
        sound.deathCuesEmitted += bursts.count
        sound.pending.append(contentsOf: bursts)
        sound.rawCallAccumulator += max(0, dt) * OriginalClock.rawCallsPerSecond
        let calls = Int(sound.rawCallAccumulator)
        sound.rawCallAccumulator -= Double(calls)
        if sound.redAlert.advance(rawCalls: calls, lowVolume: statusLine.lowVolume, inEscapePod: world.playerInEscapePod,
                                  threat: { world.isAnyShipThreatToPlayerSquad }) {
            sound.pending.append(SoundCues.redAlert)
        }
        if world.isPlayerDeathTimerRunning {
            sound.pending.append(SoundCues.klaxxon)      // only when none is sounding
        } else if sound.klaxxonOn {
            sound.board.stop(soundID: SoundCues.klaxxonID)
        }
        sound.klaxxonOn = world.isPlayerDeathTimerRunning

        if let jump = world.playerJump {
            if jump.phase == .spinUp, !sound.warpUpStarted {
                sound.warpUpStarted = true
                sound.pending.append(SoundCues.warpUp(multiplier: jump.multiplier, x2: jump.cueX2 == true))
            }
            if jump.phase == .spinUp, jump.warpUpCut, !sound.warpUpCut {
                sound.warpUpCut = true
                sound.board.stop(soundID: SoundCues.hyperspaceChargeID)
                sound.board.stop(soundID: SoundCues.warpUp2xID)
            }
        } else {
            sound.warpUpStarted = false
            sound.warpUpCut = false
        }

        if let end = sound.chatterEnd, ProcessInfo.processInfo.systemUptime >= end {
            sound.chatterEnd = nil
            world.combatChatterPlaying = false
        }
    }

    // Data for godot/ui/classic/; empty without a game.

    @Callable(autoSnakeCase: true) func classicDialog(id: Int) -> String {
        game.map { ClassicUIBackend.dialog($0, id) } ?? "{}"
    }

    /// `[up, down, left, right]`, -1 none; input flat [l,t,r,b, ...].
    @Callable(autoSnakeCase: true) func classicFocusNeighbours(rects: PackedInt32Array) -> PackedInt32Array {
        PackedInt32Array(ClassicUIBackend.focusNeighbours(rects.map { $0 }))
    }

    /// >= 1 in 0.5 steps so nearest-filtered art stays even.
    @Callable(autoSnakeCase: true) func classicCrispScale(frameW: Int, frameH: Int, viewW: Double, viewH: Double) -> Double {
        ClassicUIBackend.crispScale(frameW: frameW, frameH: frameH, viewW: viewW, viewH: viewH)
    }

    @Callable(autoSnakeCase: true) func classicButtonHeight() -> Int {
        game.map { ClassicUIBackend.buttonHeight($0) } ?? 25
    }

    /// state 0 normal, 1 pressed, 2 grey; no label.
    @Callable(autoSnakeCase: true) func classicButtonRGBA(width: Int, state: Int) -> PackedByteArray {
        guard let game else { return PackedByteArray() }
        return PackedByteArray(ClassicUIBackend.buttonRGBA(game, width: width, state: state))
    }

    @Callable(autoSnakeCase: true) func classicColors() -> String {
        game.map { ClassicUIBackend.colors($0) } ?? "{}"
    }

    @Callable(autoSnakeCase: true) func classicInterfaceID(shipType: Int) -> Int {
        game.map { ClassicUIBackend.interfaceID($0, shipType: shipType) } ?? 128
    }

    @Callable(autoSnakeCase: true) func classicInterface(id: Int) -> String {
        game.map { ClassicUIBackend.interface($0, id) } ?? "{}"
    }

    @Callable(autoSnakeCase: true) func classicStrings(id: Int) -> PackedStringArray {
        PackedStringArray(game.map { ClassicUIBackend.strings($0, id) } ?? [])
    }

    @Callable(autoSnakeCase: true) func classicHasPict(id: Int) -> Bool {
        game?.hasPICT(id) ?? false
    }

    /// Wide bars fill from the left, tall ones from the bottom.
    @Callable(autoSnakeCase: true) func classicBarSegment(l: Int, t: Int, w: Int, h: Int, a: Double, b: Double) -> PackedInt32Array {
        let r = ClassicUIGeometry.barSegment(left: l, top: t, width: w, height: h, from: a, to: b)
        return PackedInt32Array([Int32(r.x), Int32(r.y), Int32(r.w), Int32(r.h)])
    }

    /// [full, partial] fractions: whole jumps then remainder; [0, 0] with no world.
    @Callable(autoSnakeCase: true) func classicFuelBar() -> PackedFloat64Array {
        let fuel: Double, maxFuel: Double
        if let d = dockedStats() { (fuel, maxFuel) = (d.fuel, d.maxFuel) }   // refuelling shows while docked
        else if let p = world?.player { (fuel, maxFuel) = (p.fuel, p.maxFuel) }
        else { return PackedFloat64Array([0, 0]) }
        guard maxFuel > 0 else { return PackedFloat64Array([0, 0]) }
        let jumps = Int((fuel / ShipFuel.perJump).rounded(.down))
        let s = ClassicUIGeometry.fuelSplit(fuelFraction: max(0, min(1, fuel / maxFuel)),
                                            jumps: jumps, maxFuelUnits: maxFuel)
        return PackedFloat64Array([s.full, s.partial])
    }

    @Callable(autoSnakeCase: true) func classicMainMenu() -> String {
        game.map { ClassicUIBackend.mainMenu($0) } ?? "{}"
    }

    /// mode 0 = sheet, 1 = rlëD / stacked-PICT tiles.
    @Callable(autoSnakeCase: true) func classicSpinInfo(spin: Int, mode: Int) -> PackedInt32Array {
        PackedInt32Array(game.map { ClassicUIBackend.spinInfo($0, spin: spin, mode: mode) } ?? [])
    }

    @Callable(autoSnakeCase: true) func classicSpinTileRgba(spin: Int, frame: Int, mode: Int) -> PackedByteArray {
        guard let game, let t = ClassicUIBackend.spinTile(game, spin: spin, frame: frame, mode: mode) else { return PackedByteArray() }
        return PackedByteArray(t.rgba)
    }

    @Callable(autoSnakeCase: true) func classicMenuReadoutState(dir: String, id: String, state: String) -> String {
        guard let game else { return "{}" }
        let save = UUID(uuidString: id).flatMap { try? archive(at: dir).load(id: $0) }
        return ClassicUIBackend.menuReadout(game, save: save, state: state)
    }

    @Callable(autoSnakeCase: true) func classicMenuReadout(dir: String, id: String) -> String {
        guard let game else { return "{}" }
        let save = UUID(uuidString: id).flatMap { try? archive(at: dir).load(id: $0) }
        return ClassicUIBackend.menuReadout(game, save: save)
    }

    /// STR# 2002 #121 + hull name.
    @Callable(autoSnakeCase: true) func pilotShipNamePrompt(scenarioID: Int) -> String {
        guard let game, let sc = game.selectableScenarios().first(where: { $0.id == scenarioID }) else { return "" }
        return PilotFactory.shipNamePrompt(scenario: sc, game: game)
    }

    @Callable(autoSnakeCase: true)
    func pilotCreateStrict(dir: String, scenarioID: Int, name: String, isMale: Bool, nickname: String,
                           shipName: String, strictPlay: Bool) -> String {
        guard let game, let scenario = game.selectableScenarios().first(where: { $0.id == scenarioID }),
              name.count <= PilotFactory.maxNameLength else { return "" }
        let a = archive(at: dir)
        var save = PilotSaves.makeNew(name: name, isMale: isMale, strictPlay: strictPlay, scenario: scenario, game: game,
                                      nickname: nickname, shipName: shipName.isEmpty ? nil : shipName)
        save.player.rosterID = save.id
        guard let written = try? a.save(save, backup: false) else { return "" }
        var state = written.player
        PilotSaves.migrate(&state, game: game)
        adoptPilot(state, saveID: written.id)
        travelHints.beginNewPilot()   // new_pilot_flow end: hint state -3 (STR# 2002 #22-31)
        return written.id.uuidString
    }

    /// About Nova = 32767, Acknowledgements = 32766.
    @Callable(autoSnakeCase: true) func classicDescText(id: Int) -> String { game?.descText(id) ?? "" }

    @Callable(autoSnakeCase: true) func classicDescGraphic(id: Int) -> Int {
        guard let pict = game?.desc(id)?.pictureID, game?.hasPICT(pict) == true else { return -1 }
        return pict
    }

    /// Priorities: 600/601 at 10 (`FUN_0048bc20`), 602/603 shutters at 0x32.
    @Callable(autoSnakeCase: true) func soundMenu(id: Int) {
        let slide = id == 602 || id == 603
        sound.pending.append(SoundCue(soundID: id, priority: slide ? OriginalAudio.Priority.warpOut
                                                                   : OriginalAudio.Priority.menuTransition))
    }

    @Callable(autoSnakeCase: true) func landedAmbientSound() -> Int {
        // 0x00491f30: CustSndID only when >= 128.
        guard let id = dockedSpobID, let s = game?.spob(id)?.ambientSoundID, s >= 128 else { return -1 }
        return s
    }

    @Callable(autoSnakeCase: true) func debugPendingSounds() -> String {
        Self.json(sound.pending.map { cue -> [String: Any] in
            var row: [String: Any] = ["id": cue.soundID, "priority": cue.priority,
                                      "onlyWhenSilent": cue.onlyWhenSilent, "interface": cue.interfaceVolume,
                                      "rate": cue.rate]
            if let at = cue.position { row["x"] = at.x; row["y"] = at.y }
            return row
        })
    }

    @Callable(autoSnakeCase: true) func debugDrainSounds() -> String {
        let out = debugPendingSounds()
        sound.pending.removeAll(keepingCapacity: true)
        return out
    }

    @Callable(autoSnakeCase: true) func classicMapInfo(systemID: Int) -> String {
        game.map { ClassicUIBackend.mapInfo($0, pilot: pilot, system: systemID) } ?? "{}"
    }

    @Callable(autoSnakeCase: true) func systemMurk() -> Int {
        guard let game, let id = currentSystemID else { return 0 }
        return game.system(id)?.murk ?? 0
    }

    @Callable(autoSnakeCase: true) func starCount(viewHeight: Double) -> Int { OriginalRendering.starCount(viewHeight: viewHeight) }

    @Callable(autoSnakeCase: true) func starFactor(random35: Int, parallax: Bool) -> Double {
        OriginalRendering.starFactor(random35: random35, parallax: parallax)
    }

    /// 5-bit, 32 = neutral.
    @Callable(autoSnakeCase: true) func starTint(rawMurk: Int) -> Int { OriginalRendering.starTint(rawMurk: rawMurk) }

    /// {name,subtitle,shipType,hidesLine,statusLabel,statusValue,code,noTarget} or {}.
    @Callable(autoSnakeCase: true) func hudTargetInfo() -> String {
        guard let world, let game, let target = lockedTarget else { return "{}" }
        let misc = { (n: Int) -> String in game.stringList(2002)?.string(at: n) ?? "" }
        let hull = game.ship(target.shipTypeID)
        let pers = target.personID.flatMap { game.pers($0) }
        var name = target.displayName ?? target.name
        if target.displayName == nil, let pers, !pers.name.isEmpty { name = pers.name.novaDisplayName }
        var subtitle = target.displaySubtitle ?? ""
        if target.displaySubtitle == nil, let hull { subtitle = hull.subtitle }
        let hides = (hull?.hidesShieldArmorOnStatusDisplay ?? false) || (pers?.shieldMod ?? 0) < 0
        var label = "", value = ""
        if target.disabled {
            let threshold = target.hullFlags & 0x10 != 0 ? 10.0 : 33.333
            let waiting = target.missionShipGoal == .rescue && target.armorFraction * 100 >= threshold
            value = misc(waiting ? 348 : 347)
        } else if target.shield > 0 {
            label = misc(13); value = "\(Int(target.shieldFraction * 100))%"
        } else if hull?.showArmorOnTargetDisplay == true {
            label = misc(16); value = "\(Int(target.armorFraction * 100))%"
        } else {
            value = misc((hull?.shield ?? 0) < 1 ? 14 : 15)
        }
        var code = game.govt(target.government)?.targetCode ?? ""
        if world.isPlayerEscort(target) { code = misc((hull?.mass ?? 100) < 100 ? 169 : 168) }
        return Self.json(["name": name, "subtitle": subtitle, "shipType": target.shipTypeID >= 128 ? target.shipTypeID : -1,
                          "hidesLine": hides, "statusLabel": label, "statusValue": value, "code": code])
    }

    /// {rows:[{name,tons}], special, free}.
    @Callable(autoSnakeCase: true) func hudCargoPanel() -> String {
        guard let game, let galaxy else { return "{}" }
        let mission = PilotEconomy.missionCargo(pilot, game: game)
        var rows: [[String: Any]] = []
        for c in Commodity.allCases {
            let tons = (pilot.cargo[c.cargoID] ?? 0) - (mission[c.cargoID] ?? 0)
            if tons > 0 { rows.append(["name": game.commodityName(c), "tons": tons]) }
        }
        let loaded = pilot.activeMissions.filter { am in
            am.isCarryingCargo && (am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1) != -1
        }
        let junk = pilot.cargo.filter { $0.key >= 128 && $0.value > 0 }.keys.sorted()
        var special = ""
        if !loaded.isEmpty || !junk.isEmpty {
            let misc = game.stringList(2002)
            if loaded.count == 1, let am = loaded.first {
                let type = am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1
                special = Commodity(rawValue: type).map { game.commodityName($0) } ?? game.junk(type)?.name ?? (misc?.string(at: 21) ?? "")
            } else if loaded.isEmpty, junk.count == 1 {
                special = game.junk(junk[0])?.name ?? ""
            } else {
                special = misc?.string(at: 21) ?? "Multiple"
            }
        }
        return Self.json(["rows": rows, "special": special, "free": PilotEconomy.cargoFree(pilot, galaxy: galaxy)])
    }

    /// oütf ModType 14.
    @Callable(autoSnakeCase: true) func hudHasIff() -> Bool {
        guard let game, let galaxy else { return false }
        return PilotEconomy.loadout(pilot, galaxy: galaxy)?.outfits.keys.contains { game.outfit($0)?.has(.iff) == true } ?? false
    }

    /// 0 disabled, 1 threat, 2 squad, 3 other, 4 player.
    @Callable(autoSnakeCase: true) func shipIffClasses() -> PackedInt32Array {
        guard let world = self.world else { return PackedInt32Array() }
        var flat: [Int32] = [4]
        for npc in world.npcs where npc.isAlive {
            switch world.radarIFFClass(of: npc) {
            case .disabled: flat.append(0)
            case .threat: flat.append(1)
            case .squad: flat.append(2)
            case .other: flat.append(3)
            }
        }
        return PackedInt32Array(flat)
    }

    /// Percent (OS-05).
    @Callable(autoSnakeCase: true) func radarStaticChance() -> Int {
        guard let world else { return 0 }
        return world.radarStaticChance(for: world.player)
    }


    /// STR# 130 #2 (`FUN_004ab5d0`), or "".
    @Callable(autoSnakeCase: true) func titleMusicName() -> String {
        game?.stringList(130)?.string(at: 2) ?? ""
    }

    // Original status lines (STR# 2002 or GameScene literals) on the travel message channel; one line, replaced by the next.

    private func polishNote(_ event: WorldEvent) {
        guard let game else { return }
        let strs = game.stringList(2002)
        switch event {
        case let .shipDisabled(entityID, _) where entityID == World.playerEntityID:
            post(strs?.string(at: 287) ?? "")                 // WP-03
        case .playerDying:
            post(strs?.string(at: 288) ?? "")                 // "Ship destroyed"
        case .playerDestroyed:
            break   // "Ship destroyed." (#288) was posted at .playerDying; the original adds no line here
        case let .repairSystemEngaged(entityID) where entityID == World.playerEntityID:
            post(strs?.string(at: 37) ?? "")                  // OS-07
        case let .assistanceDelivered(entityID, refuel):
            // #384 (0x00408150) and #3 (0x00405590), 0xf0.
            if let helper = world?.ship(id: entityID) {
                let text = OriginalText(game: game)
                let shipClass = game.ship(helper.shipTypeID)?.name ?? helper.name
                let name = pilot.shipAddressName(game: game)
                post(refuel ? text.fuelTransferComplete(shipClass: shipClass, pilot: name)
                            : text.repairsComplete(shipClass: shipClass, pilot: name))
            }
        case let .escortRejoined(_, fighter):
            post(strs?.string(at: fighter ? 128 : 127) ?? "")
        case let .fighterRecoveredToBay(_, captured):
            post(strs?.string(at: captured ? 129 : 128) ?? "")
        case let .shipCapturedByNPC(_, _, stolenLine):
            if let stolenLine, let what = strs?.string(at: stolenLine), let tail = strs?.string(at: 374) {
                post(what + " " + tail)
            }
        case let .overlayMessage(text, frames):
            post(text, rawCalls: frames)   // a HailQuote runs 0x1a4 raw calls
        default:
            break
        }
    }

    /// The buoy, else the "Arriving in..." line.
    private func postArrivalLine(systemID: Int, gateID: Int?, abandonedFighters: Int) {
        travelHints.latch()   // hyperspace arrival re-latches the hint state (0x0044f83f)
        guard let game, let line = StatusLineBackend.arrival(game: game, pilot: pilot, systemID: systemID,
                                                             gateID: gateID, abandonedFighters: abandonedFighters) else { return }
        post(line.text, rawCalls: line.rawCalls)
    }

    // MARK: Travel hint chain (UI-11)

    /// `DAT_007cab1c`, STR# 2002 #22-31; a fresh pilot starts at -3.
    private var travelHints = TravelHintTracker()
    private var hintKeyNames = TravelHintTracker.Keys(land: "", map: "", jump: "")

    @Callable(autoSnakeCase: true) func setHintKeyNames(land: String, map: String, jump: String) {
        hintKeyNames = TravelHintTracker.Keys(land: land, map: map, jump: jump)
    }

    private func tickTravelHints(dt: Double) {
        guard let world, let game, dockedSpobID == nil, world.player.isAlive, dt > 0 else { return }
        if world.playerJump != nil { travelHints.latch(); return }   // the spin-up latches it (0x0044c561)
        let p = world.player.position
        let nearest = world.systemContext.bodies
            .filter { $0.isLandable && !$0.isGate && pilot.destroyedStellars?.contains($0.id) != true }
            .min { ($0.position - p).length < ($1.position - p).length }
            .flatMap { game.spob($0.id) }
            .map { TravelHintTracker.Stellar(name: $0.displayName, isStation: $0.isStation) }
        if let hint = travelHints.tick(rawCalls: dt / OriginalClock.rawCallSeconds,
                                       distanceSquared: p.x * p.x + p.y * p.y, disabled: world.player.disabled,
                                       nearest: nearest, keys: hintKeyNames, text: OriginalText(game: game)) {
            post(hint.text, rawCalls: hint.rawCalls)
            beep(hint.beep)   // DAT_00591570: snd 154, priority 1
        }
    }

    @Callable(autoSnakeCase: true) func debugTravelHintState() -> Int { travelHints.state }
    @Callable(autoSnakeCase: true) func debugTravelHintBegin() { travelHints.beginNewPilot() }
    @Callable(autoSnakeCase: true) func debugTravelHintLatch() { travelHints.latch() }
    /// True when state >= 3, else resets to -1.
    @Callable(autoSnakeCase: true) func debugTravelHintLaunch() -> Bool { travelHints.launched() }
    @Callable(autoSnakeCase: true) func debugTravelHintEval(distanceSquared: Double, disabled: Bool) -> String {
        guard let game else { return "" }
        let earth = TravelHintTracker.Stellar(name: "Earth", isStation: false)
        return travelHints.evaluate(distanceSquared: distanceSquared, disabled: disabled, nearest: earth,
                                    keys: hintKeyNames, text: OriginalText(game: game))?.text ?? ""
    }

    /// 0x00433050: 1 in 140 raw calls after a 45 s rest, gated by pêrs flags.
    private func tickHailQuotes(dt: Double) {
        guard let world, let game, dockedSpobID == nil, world.player.isAlive, dt > 0 else { return }
        let engine = storyEngine()
        let force = statusLine.forceRoll
        let quotes = statusLine.quotes.step(
            world: world, game: game, elapsed: dt, barBusy: statusLine.busy,
            grudge: { [pilot] in pilot.persHoldsGrudge($0) },
            hostile: { world.isEffectivelyHostileToPlayer($0) },
            missionAvailable: { [pilot] pers in
                guard let engine else { return true }
                return PersEncounter.offeredMission(pers, player: pilot, game: game, engine: engine,
                                                    boarding: pers.offerMissionOnBoard) != nil
            },
            roll: { force ? 0 : Double.random(in: 0..<1) })
        // The next step clears the event uncollected, so post here.
        for q in quotes {
            post(q, rawCalls: PersQuoteBroadcaster.overlayFrames)
            beep(5)   // Mission_ShowMissionShipAnnouncement 0x00426d10: snd 154, priority 1
        }
    }

    @Callable(autoSnakeCase: true) func debugArmHailQuote() -> String {
        guard let world, let game, let npc = world.npcs.first(where: { $0.isAlive }) else { return "" }
        let gates: UInt16 = 0x0020 | 0x0010 | 0x0004 | 0x0008 | 0x0400 | 0x0800 | 0x0080
        for id in 128..<1000 {
            guard let pers = game.pers(id), pers.hailQuote >= 1, pers.flags & gates == 0, !pers.hailQuoteWhenDisabled,
                  let quote = game.singleString(pers.hailQuote + 4999) ?? game.stringList(7101)?.string(at: pers.hailQuote),
                  !quote.isEmpty else { continue }
            npc.personID = id
            npc.disabled = false
            npc.position = world.player.position + Vec2(150, 0)
            statusLine.forceRoll = true
            statusLine.quotes.reset()
            return quote.replacingOccurrences(of: "<OSN>", with: pers.name)
        }
        return ""
    }

    @Callable(autoSnakeCase: true) func debugRedAlertBlink() {
        _ = sound.redAlert.advance(rawCalls: 61, lowVolume: true, inEscapePod: false, threat: { true })
    }

    /// Popped once; 0 = default 0xf0.
    @Callable(autoSnakeCase: true) func statusLineRawCalls(text: String) -> Int {
        statusLine.pop(text)
    }

    /// HailQuotes wait while busy.
    @Callable(autoSnakeCase: true) func setStatusLineBusy(busy: Bool) { statusLine.busy = busy }

    /// Below 2 of 7, Red Alert blinks its cicn.
    @Callable(autoSnakeCase: true) func setAlertLowVolume(low: Bool) { statusLine.lowVolume = low }

    /// cicn 18000 + this, or -1.
    @Callable(autoSnakeCase: true) func redAlertBlinkFrame() -> Int { sound.redAlert.blinkFrame ?? -1 }

    @Callable(autoSnakeCase: true) func bodyIds() -> PackedInt32Array {
        PackedInt32Array((world?.systemContext.bodies ?? []).map { Int32($0.id) })
    }

    /// 0x00466030: [r,g,b] 0-1; empty without IFF.
    @Callable(autoSnakeCase: true) func radarStellarColors() -> PackedFloat32Array {
        guard let world, let game, hudHasIff() else { return PackedFloat32Array() }
        var flat: [Float] = []
        let system = currentSystemID ?? -1
        for b in world.systemContext.bodies {
            guard let spob = game.spob(b.id) else { flat += [0.5, 0.5, 0.5]; continue }
            let c = RadarIFF.stellarColor(spob, state: pilot, game: game, system: system)
            flat += [Float(c.r) / 65535, Float(c.g) / 65535, Float(c.b) / 65535]
        }
        return PackedFloat32Array(flat)
    }

    /// 0xf0 = default, about 5 s.
    @Callable(autoSnakeCase: true) func hudMessageSeconds(rawCalls: Int) -> Double {
        Double(rawCalls <= 0 ? 0xf0 : rawCalls) * OriginalClock.rawCallSeconds
    }

    /// Rows [id, r, g, b]; rule shared with `GalaxyMapView`.
    @Callable(autoSnakeCase: true) func navMarkerColors() -> PackedFloat32Array {
        guard let game, let nv = navigator() else { return PackedFloat32Array() }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        var flat: [Float] = []
        for s in game.systems() where !nav.hidden.contains(s.id) {
            let vis = StarMapNavigator.visibility(of: s.id, explored: known.explored, adjacent: adjacent, charted: known.charted)
            if vis == .unknown { continue }
            let kind = OriginalMapMarker.kind(system: s, state: pilot, game: game, visited: vis == .explored || vis == .chartered)
            let c = OriginalMapMarker.rgb(kind)
            flat += [Float(s.id), Float(c.r), Float(c.g), Float(c.b)]
        }
        return PackedFloat32Array(flat)
    }

    /// STR# 150 #56/#57 overlay: RGBA8 of 2 px cells (`cellsW = canvasW / 2`); empty without game or discs.
    @Callable(autoSnakeCase: true) func navBorders(canvasW: Int, canvasH: Int, pxPerUnit: Double,
                                                    centerX: Double, centerY: Double) -> PackedByteArray {
        guard let game, let nv = navigator(), canvasW >= 2, canvasH >= 2, pxPerUnit > 0 else { return PackedByteArray() }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        let w = canvasW / PoliticalOverlay.cellSize, h = canvasH / PoliticalOverlay.cellSize
        func plot(_ x: Int, _ y: Int) -> (x: Double, y: Double) {
            (Double(canvasW) / 2 + (Double(x) - centerX) * pxPerUnit, Double(canvasH) / 2 + (Double(y) - centerY) * pxPerUnit)
        }
        let discs = PoliticalOverlay.discs(
            game: game, systems: game.systems(),
            isKnown: { s in
                guard !nav.hidden.contains(s.id), pilot.isSystemExplored(s.id),
                      StarMapNavigator.visibility(of: s.id, explored: known.explored, adjacent: adjacent,
                                                  charted: known.charted) != .unknown else { return false }
                let p = plot(s.x, s.y)   // far off the canvas: no cell of its disc is visible
                return p.x > -200 && p.y > -200 && p.x < Double(canvasW) + 200 && p.y < Double(canvasH) + 200
            },
            hasUsableStellar: { s in
                s.spobs.compactMap { game.spob($0) }.contains {
                    !$0.isUninhabited && $0.usableForTravel(destroyed: pilot.isStellarDestroyed($0.id))
                }
            },
            plot: plot)
        guard !discs.isEmpty else { return PackedByteArray() }
        let grid = PoliticalOverlay.build(width: w, height: h, unitsPerPixel: 1 / pxPerUnit, discs: discs, game: game)
        return PackedByteArray(grid.rgba(game: game))
    }

    /// vis 0 = fogged (targets still marked, 0x004a8100), 1-3 as `nav_systems`; hidden systems skipped.
    @Callable(autoSnakeCase: true) func navMissionTargets() -> String {
        guard let game, let nv = navigator(), let engine = storyEngine() else { return "[]" }
        let known = knownSets()
        let adjacent = nv.adjacentToKnown(explored: known.explored, charted: known.charted)
        let rows = engine.missionDestinations().compactMap { dest -> [String: Any]? in
            guard let s = game.system(dest.systemID), !nav.hidden.contains(s.id) else { return nil }
            let vis: Int
            switch StarMapNavigator.visibility(of: s.id, explored: known.explored, adjacent: adjacent, charted: known.charted) {
            case .unknown: vis = 0
            case .adjacent: vis = 1
            case .chartered: vis = 2
            case .explored: vis = 3
            }
            return ["system": s.id, "x": s.x, "y": s.y, "vis": vis, "names": dest.names]
        }
        return Self.json(rows)
    }

    /// 0x004a74f0 / 0x004a7710: returns the armed system or -1.
    @Callable(autoSnakeCase: true) func navCycleLink(forward: Bool) -> Int {
        guard cycleHyperspaceLink(forward: forward), let id = nav.route.hops.first else { return -1 }
        nav.selected = id
        return id
    }

    /// `dësc` 32767 under the NovaSwift header, `<REG>` = "EV Nova Community".
    @Callable(autoSnakeCase: true) func aboutNovaText(version: String) -> String {
        UIPolishBackend.aboutText(descText: game?.descText(32767) ?? "", version: version)
    }

    @Callable(autoSnakeCase: true) func descDialogText(text: String) -> String {
        UIPolishBackend.descText(text)
    }

    /// {textDialog,pictDialog,top,body,bottom,backdrop,minText}.
    @Callable(autoSnakeCase: true) func descDialogInfo() -> String {
        UIPolishBackend.descInfo()
    }

    @Callable(autoSnakeCase: true) func descDialogShrink(textHeight: Int, textItemHeight: Int) -> Int {
        DescDialogLayout.shrink(textHeight: textHeight, textItemHeight: textItemHeight)
    }

    // A test run swaps in the merged plug-in view and a throwaway pilot; ending restores both without saving. `dbg_pick` doesn't mutate.

    @Callable(autoSnakeCase: true) func editorTesting() -> Bool { editorBackup != nil }

    @Callable(autoSnakeCase: true) func editorEndTest() -> Bool {
        guard let b = editorBackup else { return false }
        game = b.game
        galaxy = b.galaxy
        pilot = b.pilot
        pilotStarted = b.started
        pilotSaveID = b.saveID
        editorBackup = nil
        world = nil
        dockedSpobID = nil
        currentSystemID = nil
        dataGen += 1
        return true
    }

    /// {kind: ship|stellar|player|none, id, name}; selection unchanged.
    @Callable(autoSnakeCase: true) func dbgPick(x: Double, y: Double) -> String {
        guard let world, dockedSpobID == nil, world.player.isAlive else {
            return Self.json(["kind": "none", "id": -1, "name": ""] as [String: Any])
        }
        let p = Vec2(x, y)
        if let npc = world.npcs.first(where: { npc in
            guard npc.isAlive, world.canTarget(npc, by: world.player) else { return false }
            let half = npc.radius * 2 < 48 ? npc.radius + 16 : npc.radius
            let d = npc.position - p
            return abs(d.x) <= half && abs(d.y) <= half
        }) {
            return Self.json(["kind": "ship", "id": npc.entityID, "name": npc.name, "ship": npc.shipTypeID] as [String: Any])
        }
        let hit = world.systemContext.bodies
            .filter { (($0.position - p).length) <= $0.radius + 15 }
            .min { ($0.position - p).length < ($1.position - p).length }
        if let body = hit {
            let name = game?.spob(body.id)?.name ?? ""
            return Self.json(["kind": "stellar", "id": body.id, "name": name] as [String: Any])
        }
        if (world.player.position - p).length <= world.player.radius + 24 {
            return Self.json(["kind": "player", "id": 0, "name": world.player.name] as [String: Any])
        }
        return Self.json(["kind": "none", "id": -1, "name": ""] as [String: Any])
    }

    func editorBeginTest(resources: ResourceCollection, baseDir: String, systemID: Int, shipType: Int) -> Bool {
        guard editorBackup == nil, training == nil else { return false }
        editorBackup = EditorBackup(game: game, galaxy: galaxy, pilot: pilot, started: pilotStarted, saveID: pilotSaveID)
        let g = PerfSupport.makeGame(resources, baseDir: URL(fileURLWithPath: baseDir))
        game = g
        hdDataDir = URL(fileURLWithPath: baseDir, isDirectory: true)
        rebuildHDCatalog()
        galaxy = Galaxy(game: g, flightTuning: plumbing.flightTuning)
        var p = PilotFactory.makeDefault(name: "Editor", isMale: true, game: g)
        if shipType >= 128 { p.shipType = shipType }
        if systemID >= 0 { p.currentSystem = systemID }
        p.landedSpob = nil
        pilot = p
        pilotStarted = true
        pilotSaveID = nil
        dockedSpobID = nil
        world = nil
        currentSystemID = nil
        dataGen += 1
        return true
    }
}

extension NovaWorld {
    var dbgWorld: World? { world }
    var dbgGame: NovaGame? { game }
    var dbgGalaxy: Galaxy? { galaxy }
    var dbgPilot: PlayerState {
        get { pilot }
        set { pilot = newValue }
    }
    var dbgSystemID: Int? { currentSystemID }
    var dbgDockedSpob: Int? { dockedSpobID }
    var dbgSelectedStellar: Int? { travel.selectedSpob }

    func dbgSelectStellar(_ id: Int) -> Bool {
        guard stellarBody(id) != nil else { return false }
        selectStellar(id)
        return true
    }

    @discardableResult
    func dbgPersistPilot() -> Bool { writePilot(backup: false) }

    func dbgRebuildShip() {
        guard let old = world?.player else { return }
        rebuildAfterShipSwap(playerPose: (old.position, old.velocity, old.angle),
                             oldEscortPose: (old.position, old.velocity, old.angle),
                             oldEscortType: pilot.shipType)
    }

    func dbgPost(_ line: String) { post(line) }
}
