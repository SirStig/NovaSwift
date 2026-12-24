import SpriteKit
import SwiftUI
import CoreImage
import GameController
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftHD
import NovaSwiftStory
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PlanetVisual {
    let id: Int
    let name: String
    let position: CGPoint     // in-system coordinates
    let texture: SKTexture?
    let radius: CGFloat
    let government: Int
    let isUninhabited: Bool
    var isHypergate: Bool = false
    var isWormhole: Bool = false
    var isGate: Bool { isHypergate || isWormhole }
    var frames: [SKTexture] = []
    var destroyedFrames: [SKTexture] = []
    var animator: StellarAnimator?
    /// `Flags2` 0x0080.
    var animatesOnlyWhenDestroyed = false
    var isAnimated: Bool { animator != nil }
}

final class GameScene: SKScene {
    private var world: World! {
        didSet {
            // Re-apply to every freshly built world so it survives jumps.
            world?.playerPersGrudges = persGrudges
            if let e = persSpawnEligible { world?.persSpawnEligible = e }
            if let e = shipSpawnEligible { world?.shipSpawnEligible = e }
            if let e = missionBoardStandsDown { world?.missionBoardStandsDown = e }
            if let e = missionBoardTransfersFuel { world?.missionBoardTransfersFuel = e }
            if let room = playerHoldHasRoom { world?.playerHoldHasRoom = room }
            if let left = stellarStrengthLeft { world?.stellarArmor = left() }
        }
    }
    /// The original keeps a stellar's Strength across visits (OS-13).
    var stellarStrengthLeft: (() -> [Int: Double])? {
        didSet { if let left = stellarStrengthLeft { world?.stellarArmor = left() } }
    }
    var liveStellarStrength: [Int: Double] { world?.stellarArmor ?? [:] }
    var playerHoldHasRoom: (() -> Bool)? {
        didSet { if let room = playerHoldHasRoom { world?.playerHoldHasRoom = room } }
    }
    /// oütf ModType 14. Without it radar contacts are one neutral colour.
    var playerHasIFF = false {
        didSet { hud?.hasIFF = playerHasIFF }
    }
    /// Varies the spawn seed per visit; stable within a day.
    var worldSeedDayProvider: (() -> Int)?
    /// AI-13 / AI-15 persisted system defense. AI-14: `lastArrivalBearing` survives takeoffs, nil until the first jump.
    var lastArrivalBearing: Double?
    var defenseStateProvider: (() -> (reinforcementDays: [Int: Int], garrisons: [Int: Int]))?
    var onReinforcementsCalled: ((_ systemID: Int, _ retriggerDays: Int) -> Void)?
    var onMissionAuxShipsArrived: ((_ missionID: Int, _ count: Int) -> Void)?
    var escortOrdersProvider: (() -> [Int]?)?
    var onEscortOrdersChanged: (([Int]) -> Void)?
    var onGarrisonSnapshot: (([Int: Int?]) -> Void)?

    /// AI-32.
    var broadcastContextProvider: (() -> (pilotName: String, shipName: String, missionCargoScanMask: UInt16))?

    private func applyDefenseState(_ w: World, systemID: Int) {
        if let ctx = broadcastContextProvider?() {
            w.pilotName = ctx.pilotName
            w.playerShipName = ctx.shipName
            w.missionCargoScanMask = ctx.missionCargoScanMask
        }
        if let saved = escortOrdersProvider?() { w.originalAI.restoreCategoryCommand(saved) }
        w.originalAI.onCategoryCommandChanged = { [weak self] in self?.onEscortOrdersChanged?($0) }
        guard let state = defenseStateProvider?() else { return }
        w.stellarGarrisons = state.garrisons
        w.spawner?.holdReinforcements(retriggerDaysLeft: state.reinforcementDays[systemID] ?? 0)
    }

    func persistOutgoingDefenseState() {
        guard world != nil else { return }
        let snapshot = world.garrisonSnapshot()
        if !snapshot.isEmpty { onGarrisonSnapshot?(snapshot) }
    }

    /// Attach mission ships and escorts here, not in the earlier commit: the old world is still live then.
    var onSystemReloaded: ((_ systemID: Int) -> Void)?
    private var radarStaticClock: Double = 0
    /// përs HailQuote Flags 0x0004 gate.
    var persGrudgeProvider: ((Int) -> Bool)?
    /// 0x00466030.
    var stellarIFFColorProvider: ((Int) -> Color?)?
    /// 0x00433050.
    private let quoteBroadcaster = PersQuoteBroadcaster()
    var persMissionAvailableProvider: ((PersRes) -> Bool)?

    private func broadcastHailQuotes(elapsed: Double) {
        guard let hud, let game = galaxy?.game else { return }
        let posted = quoteBroadcaster.step(
            world: world, game: game, elapsed: elapsed, barBusy: !hud.isMessageIdle,
            grudge: { [weak self] in self?.persGrudgeProvider?($0) == true },
            hostile: { [weak self] in self?.isEffectivelyHostileToPlayer($0) ?? false },
            missionAvailable: { [weak self] in self?.persMissionAvailableProvider?($0) ?? true },
            roll: { Double.random(in: 0..<1) })
        _ = posted   // each quote shows, and sounds snd 154, through the world's overlay-message event (0x00426d10)
    }
    /// nil for a hyperspace arrival (UI-11).
    private(set) var lastArrivalGateID: Int?
    private(set) var lastJumpAbandonedFighters = 0

    /// Wrapping arithmetic so it can't trap on overflow.
    static func worldSeed(systemID: Int, day: Int) -> UInt64 {
        GameSession.worldSeed(systemID: systemID, day: day)
    }

    private func currentWorldSeed(systemID: Int) -> UInt64 {
        Self.worldSeed(systemID: systemID, day: worldSeedDayProvider?() ?? 0)
    }

    /// Set before `configure`. Off, player and escorts fly at 1.5× top speed.
    var strictPlay = false
    var playerCombatRatingProvider: (() -> Int)?
    var persGrudges: Set<Int> = []
    /// Drives `spöb.Flags2` 0x0080.
    var destroyedStellarIDs: Set<Int> = []
    var gateTransitSpobID: Int?
    var persSpawnEligible: ((Int) -> Bool)?
    var shipSpawnEligible: ((Int) -> Bool)?
    /// 0x004612c0: trade-bin rows (no mission cargo), Special line, fleet capacity.
    var cargoPanelProvider: (() -> (rows: [(name: String, tons: Int)], special: String, fleetCapacity: Int))?
    private var cargoPanelTick = 0
    var missionBoardStandsDown: ((Int) -> Bool)?
    /// mïsn Flags 0x0008.
    var missionBoardTransfersFuel: ((Int) -> Bool)?
    var missionBoarding: ((Int) -> World.MissionBoarding)?
    var onAsteroidMined: ((Int, Int) -> (stowed: Int, name: String)?)?
    /// Every 250 of a 0…1024 raw-call counter (EC-24).
    var onJunkCargoEvent: (() -> Void)?
    /// 30 Hz; bomb fuses count these (OS-08).
    var onPlayerTick: (() -> Void)?
    private var junkCargoFrame = 0
    var onPersGrudge: ((Int) -> Void)?
    var onPersDefeated: ((Int) -> Void)?
    var onPlayerDestroyed: (() -> Void)?
    /// Co-op hooks around the sim step; no-ops with fewer than 2 players in the system.
    var syncPreStep: ((World) -> Void)?
    var syncPostStep: ((World) -> Void)?
    /// Co-op: the lobby's shared speed, so peers' sims don't drift. nil uses the local setting.
    var gameSpeedMultiplierOverride: (() -> Double?)?
    private var input: InputController!
    private var controllerInput: GameControllerInput?
    #if os(iOS)
    private var tiltInput: TiltInput?
    #endif

    /// Tap to Turn: a tap steers and no longer selects a target.
    var tapToFlyEnabled = false
    /// View points (x right, y down). nil holds the last heading.
    private var steerViewOffset: CGVector?
    private var hud: GameHUDModel?
    private var settings = GameSettings()
    private var spriteFilter: SKTextureFilteringMode { settings.smoothSprites ? .linear : .nearest }
    private func filterMode(for texture: SKTexture?) -> SKTextureFilteringMode {
        HDGraphics.shared.isHD(texture) ? .linear : spriteFilter
    }
    /// 3D hulls skip classic overlays they don't replace; those are pixel-matched to the classic art.
    private func hullHidesOverlay(_ shipTypeID: Int, _ overlay: (ShanRes) -> Int) -> Bool {
        Self.hullHidesOverlay(shipTypeID, overlay, game: galaxy?.game)
    }
    private static func hullHidesOverlay(_ shipTypeID: Int, _ overlay: (ShanRes) -> Int, game: NovaGame?) -> Bool {
        guard let shan = game?.shan(shipTypeID) else { return false }
        return HDGraphics.shared.hidesOverlay(baseSpriteID: shan.baseSpriteID, overlaySpriteID: overlay(shan))
    }
    private var audio: GameAudio?
    private var wasFiring = false
    // Hysteresis so hovering at the line doesn't retrigger.
    private var redAlert = RedAlertCue()
    private(set) var escortPanel = EscortCommandPanel()
    private var rawCallAccumulator: Double = 0
    private var klaxxonOn = false
    private var redAlertBlink: SKSpriteNode?

    private let cameraNode = SKCameraNode()
    private var shipNode: SKNode!
    private var playerDeathSequenceStarted = false
    /// Keyed by entityID: `.shipDying` is only guaranteed at least once.
    private var npcDeathSequenceStarted: Set<Int> = []
    private var shipSprite: SKSpriteNode?
    private var shipLive: LiveHull?
    private var shipLiveBase: Int?
    private var shipLiveRetry: Double = 0
    private var liveBudget = LiveHullBudget(ceiling: HDGraphics.liveCeiling)
    private var liveInUse = 0
    private var liveBuiltThisFrame = 0
    /// One SceneKit render per draw band, keyed by z × 100.
    private var liveLayers: [Int: LiveHullLayer] = [:]
    private var livePlacements: [(hull: LiveHull, sprite: SKSpriteNode, opacity: CGFloat)] = []
    private var seenHDRevision = -1
    private var hdRevisionWait: Double = 0
    private var debrisPodFrames: [SKTexture]?
    private var rotationTextures: [SKTexture] = []
    private var placeholder: SKShapeNode?
    private var thruster: SKNode!
    private var thrusterAlpha: CGFloat = 0.85
    private var thrusterFlameScale: CGFloat = 1.0
    /// shän engine layer; synthetic `thruster` when absent.
    private var engineGlowTextures: [SKTexture] = []
    private var engineGlowSprite: SKSpriteNode?
    /// shän shield layer, only from a "Shields" graphics plug-in. Single frame.
    private var shieldTextures: [SKTexture] = []
    private var shieldSprite: SKSpriteNode?
    private var shieldFlare: CGFloat = 0
    private var lastPlayerShield: Double = -1
    private var lightTextures: [SKTexture] = []
    private var lightNode: SKSpriteNode?
    private var altTextures: [SKTexture] = []
    private var altNode: SKSpriteNode?
    private var weaponGlowTextures: [SKTexture] = []
    private var weaponGlowNode: SKSpriteNode?
    private var weaponGlowFlare: CGFloat = 0
    private var hullAnim = HullAnim()
    private var animClock: Double = 0
    private var blinkClock: Double = 0
    private var playerBank = BankTracker()
    /// Cached for `syncNPCs`, which takes no dt.
    private var frameDT: TimeInterval = 1.0 / 60.0
    private var shipRadius: CGFloat = 16

    private var starLayers: [StarLayer] = []
    private var planetVisuals: [PlanetVisual] = []
    private var planetNodes: [SKNode] = []
    private let projectileLayer = SKNode()
    /// Sprites sharing a texture batch into one draw call.
    private var projectileNodes: [SKSpriteNode] = []
    private var beamNodes: [SKSpriteNode] = []
    private lazy var projectileTexture: SKTexture = GameScene.makeDotTexture()
    private lazy var beamTexture: SKTexture = GameScene.makeBeamTexture()

    private struct Flash {
        let node: SKSpriteNode
        var age: Double
        let duration: Double
        let startDiameter: CGFloat
        let endDiameter: CGFloat
    }
    private var activeFlashes: [Flash] = []
    private var flashPool: [SKSpriteNode] = []
    private var weaponGraphicCache: [Int: [SKTexture]] = [:]
    private var effectClock: Double = 0


    private struct Particle {
        let node: SKSpriteNode
        var vx: CGFloat
        var vy: CGFloat
        var age: Double
        let life: Double
        let startSize: CGFloat
        let endSize: CGFloat
        let startAlpha: CGFloat
        let drag: CGFloat
        /// SWParticles (0x0047bdd0): solid 1 px, no drag or resize, opaque until the last 32 ticks.
        var classic = false
    }
    private var activeParticles: [Particle] = []
    private var particlePool: [SKSpriteNode] = []
    private let maxParticles = 900

    private struct SpriteAnim {
        let node: SKSpriteNode
        let frames: [SKTexture]
        var age: Double
        let frameDuration: Double
    }
    private var activeAnims: [SpriteAnim] = []
    private var animPool: [SKSpriteNode] = []
    private var boomFrameCache: [Int: (frames: [SKTexture], frameDuration: Double)] = [:]
    private var lightningNodes: [SKShapeNode] = []
    private struct TrailInfo {
        let color: SKColor
        let smoke: Bool   // soft grey smoke (Flags 0x0200/0x0400) vs. a spark trail
        let big: Bool     // big smoke (0x0400): larger, slower, longer-lived puffs
    }
    private var weaponTrailCache: [Int: TrailInfo?] = [:]
    private var weaponLightningCache: [Int: (density: Int, amplitude: Int)?] = [:]
    private var weaponBeamGraphicCache: [Int: [SKTexture]?] = [:]
    /// Real beams have no sprite art: colour fields bake into this gradient.
    private var weaponCoronaTextureCache: [Int: SKTexture?] = [:]
    private var weaponUsesShipSpriteCache: [Int: Bool] = [:]
    private var systemName = ""
    private var arrivedViaJump = false

    /// `.engaged`: the engine's `PlayerHyperjump` flies it (FL-04). `.align`/`.accelerate`/`.flash`: `quickHyperjump` (flash also for gates).
    private enum JumpPhase { case none, engaged, align, accelerate, flash, arrive }
    private var jumpPhase: JumpPhase = .none
    private var jumpClock: Double = 0
    private var quickJump = QuickHyperjump(flashOnly: 0)
    private var jumpOutboundHeading: Double = 0
    private var jumpInstant = false
    private var jumpSpinUpStarted = false
    /// 1.5 s (Mac), one boom frame (Windows), or 0.35 s (quick jump).
    private var jumpArriveFade: Double = 0.35
    /// snd 128 length in 60 Hz ticks.
    private var hyperspaceCueTicks60: Double?
    private var jumpSpeed: Double = 1
    private var jumpDestSystemID = 0
    private var jumpCommit: (() -> Void)?
    private var jumpCommitted = false
    private var jumpArriveGateID: Int?

    var onPlayerScanned: ((Int, String) -> Void)?
    /// UI-11, STR# 2002 #22-31.
    var onTravelHintTick: ((Double) -> Void)?
    /// 0x00462db0: active landable body, gates excluded. nil while the player is dead.
    func travelHintInputs() -> (distanceSquared: Double, disabled: Bool, nearestSpobID: Int?)? {
        guard let world, world.player.isAlive else { return nil }
        let p = world.player.position
        let nearest = world.systemContext.bodies
            .filter { $0.isLandable && !$0.isGate && !destroyedStellarIDs.contains($0.id) }
            .min { ($0.position - p).length < ($1.position - p).length }
        return (p.x * p.x + p.y * p.y, world.player.disabled, nearest?.id)
    }
    var onPlayerFired: (() -> Void)?
    var isJumping: Bool { jumpPhase != .none }
    private var jumpFlash: SKSpriteNode?
    private var jumpStreaks: SKNode?
    private var murkFog: SKSpriteNode?
    private var currentMurk = 0
    private var projectileVisibleCount = 0
    private var debrisPuffNodes: [SKSpriteNode] = []
    private var murkOrigin = CGPoint.zero
    private static let defaultBackdrop = SKColor(red: 0.02, green: 0.02, blue: 0.06, alpha: 1)
    private var appliedBackdrop: NovaColor?

    var idleControls = false
    private var lastUpdate: TimeInterval = 0
    /// A paused scene gets no `update`; reset the clock so the pause isn't measured as one frame.
    override var isPaused: Bool {
        didSet { if oldValue && !isPaused { lastUpdate = 0 } }
    }
    private var simAccumulator: TimeInterval = 0
    /// EV Nova's native 30 Hz; all rate stats assume it.
    private static let simFixedStep: TimeInterval = 1.0 / 30.0
    /// Drops backlog after a hitch instead of spiralling.
    private static let simMaxCatchupTicks = 5
    /// Caps Lock 2× flag (`DAT_00596d34`).
    private var x2Flag = false
    private var effectiveSpeed: Double = 1
    /// cicn 20000 (0x0042cbb0).
    private var x2Indicator: SKSpriteNode?
    private var renderAlpha: Double = 0
    private var hudClock: TimeInterval = 0
    private var moveDiagClock: TimeInterval = 0
    /// Seconds. Stops the escort controls strobing between attack passes.
    private var underAttackHold: TimeInterval = 0
    // World units. Stellars sit within ~900 of the centre.
    private let radarRange: CGFloat = 4500
    // The original never scaled the camera (1 world px = 1 point; design canvas 1024×768, PICT #8000).
    private var cameraZoom: CGFloat { CGFloat(settings.cameraZoom) }


    private var cameraRig = CameraRig()
    private var cameraView: CameraView { settings.cameraView.effective(live3D: livePresentationOn) }
    /// Radians; heading `h` appears `h + viewRotation` clockwise from screen-up.
    private var viewRotation: Double { cameraRig.rotation }
    private var viewTilt: CameraTilt { CameraTilt(angle: cameraRig.tilt) }
    /// Undoes the chase tilt's foreshortening for live hulls.
    private var liveViewPitch: Double { 38 - cameraRig.tilt * 180 / .pi * 0.5 }
    private var liveViewStretch: CGFloat { CGFloat(1 / cos(cameraRig.tilt)) }

    /// While turned, the box uses the diagonal so it doesn't change with rotation.
    private var viewSpan: CGSize {
        let w = size.width * cameraZoom, h = size.height * cameraZoom
        guard viewRotation != 0 else { return CGSize(width: w, height: h) }
        let d = hypot(w, h)
        return CGSize(width: d, height: d)
    }

    private var visiblePlaySize: CGSize {
        let o = CameraTilt(angle: settings.cameraView.effective(live3D: livePresentationOn) == .chase
                           ? settings.chaseTilt * .pi / 180 : 0).overscan
        return CGSize(width: size.width * cameraZoom / o.width, height: size.height * cameraZoom / o.height)
    }

    @discardableResult
    private func updateCamera(shipAt scenePos: CGPoint, ship p: Ship, dt: Double) -> CGPoint {
        cameraRig.update(view: cameraView, heading: renderHeading(p),
                         velocity: CGVector(dx: p.velocity.x, dy: p.velocity.y), maxSpeed: p.stats.maxSpeed,
                         viewSize: visiblePlaySize, tiltAngle: settings.chaseTilt * .pi / 180, dt: dt)
        let base = CGPoint(x: scenePos.x + cameraRig.offset.dx, y: scenePos.y + cameraRig.offset.dy)
        cameraNode.position = shakenCameraPosition(base, dt: dt)
        cameraNode.zRotation = CGFloat(viewRotation)
        applyViewTilt()
        keepPlanetLabelsUpright()
        return base
    }

    private var planetLabelRotation: Double = 0

    private func keepPlanetLabelsUpright() {
        guard viewRotation != planetLabelRotation else { return }
        planetLabelRotation = viewRotation
        let a = CGFloat(viewRotation)
        for node in planetNodes {
            guard let label = node.childNode(withName: "planetLabel") else { continue }
            let d = hypot(label.position.x, label.position.y)
            label.position = CGPoint(x: d * sin(a), y: -d * cos(a))
            label.zRotation = a
        }
    }

    private func snapCamera(shipAt scenePos: CGPoint) {
        guard let p = playerShip else { cameraNode.position = scenePos; return }
        cameraRig.snap(view: cameraView, heading: p.angle, viewSize: visiblePlaySize,
                       tiltAngle: settings.chaseTilt * .pi / 180)
        cameraNode.position = CGPoint(x: scenePos.x + cameraRig.offset.dx, y: scenePos.y + cameraRig.offset.dy)
        cameraNode.zRotation = CGFloat(viewRotation)
        applyViewTilt()
    }

    /// Re-applied on mismatch: AppKit may reset a layer transform on layout.
    private func applyViewTilt() {
        guard let v = view else { return }
        #if os(macOS)
        guard let layer = v.layer else { return }
        let yUp = !layer.contentsAreFlipped()
        #else
        let layer = v.layer
        let yUp = false
        #endif
        let b = layer.bounds.size
        let anchor = layer.anchorPoint
        let t = viewTilt.layerTransform(bounds: b,
                                        anchorOffset: CGPoint(x: b.width * (0.5 - anchor.x), y: b.height * (0.5 - anchor.y)),
                                        yUp: yUp)
        if !CATransform3DEqualToTransform(layer.transform, t) { layer.transform = t }
    }

    private func scenePoint(fromSeenViewPoint q: CGPoint) -> CGPoint {
        guard let v = view else { return q }
        let b = v.bounds
        #if os(macOS)
        let yUp = !v.isFlipped
        #else
        let yUp = false
        #endif
        let rel = CGPoint(x: q.x - b.midX, y: yUp ? q.y - b.midY : b.midY - q.y)
        let src = viewTilt.unproject(rel, viewHeight: b.height)
        let vp = CGPoint(x: b.midX + src.x, y: yUp ? b.midY + src.y : b.midY - src.y)
        return convertPoint(fromView: vp)
    }

    private(set) var nearestLandableID: Int?
    private(set) var canLandNow = false

    /// Cached: UserDefaults and JSON decode are too slow per frame.
    private lazy var landKeyLabel = KeyToken.label(KeyBindings.load().token(for: .land))

    private func landControlLabel() -> String {
        if let ci = controllerInput, ci.isConnected,
           let button = ci.bindings.button(for: .land),
           let pad = GCController.active?.extendedGamepad {
            return button.displayName(on: pad)
        }
        return landKeyLabel
    }
    /// The original's travel-stellar channel, independent of the ship target (UI-06).
    private(set) var selectedPlanetID: Int? {
        didSet { if selectedPlanetID != nil, selectedPlanetID != oldValue { onTravelStellarSelected?() } }
    }
    /// The original shares this channel with the armed jump, so disarm it.
    var onTravelStellarSelected: (() -> Void)?
    /// 0x00459950: cleared by coming within ±250 px of the requested stellar.
    private var landingClearance: Set<Int> = []
    /// The original's `DAT_00597a10` (UI-08). `forgivingLanding` arms every body instead.
    private(set) var landingRequestID: Int?
    var onLandingCleared: ((Int) -> Void)?

    func requestLandingClearance(_ id: Int, clearedNow: Bool = false) {
        landingRequestID = id
        if clearedNow { landingClearance.insert(id) }
    }

    func isWithinClearanceRange(_ id: Int) -> Bool {
        guard let p = world?.player, let body = world.systemContext.bodies.first(where: { $0.id == id }) else { return false }
        let rel = body.position - p.position
        return abs(rel.x) < 250 && abs(rel.y) < 250
    }

    /// Too fast only when cleared and inside the envelope; too far otherwise (UI-08).
    enum LandingProblem { case cloaked, tooFast, tooFar }

    func landingProblem(_ id: Int) -> LandingProblem? {
        guard let p = world?.player, let body = world.systemContext.bodies.first(where: { $0.id == id }) else { return .tooFar }
        if p.isEffectivelyCloaked { return .cloaked }
        if canLand(on: body, p) { return nil }
        let d = body.position - p.position
        let reach = landingReach(body)
        let inside = abs(d.x) < reach && abs(d.y) < reach
        let slow = abs(p.velocity.x) <= landingSpeedLimit && abs(p.velocity.y) <= landingSpeedLimit
        let cleared = landingClearance.contains(id)
        if (!cleared || !slow) && inside && cleared { return .tooFast }
        return .tooFar
    }
    /// Forgiving: radius + 70 circle, 130 px/s. Original: square envelope, 0.75 px/tick per axis (FL-12).
    private var forgivingLanding: Bool { settings.enhancements.forgivingLanding }
    private var landingSpeedLimit: Double { landingRules.speedLimit }
    private var landingRules: LandingRules { LandingRules(forgiving: forgivingLanding) }

    /// 0x00457580: |dx| and |dy| within `round(spriteWidth × 1.75)`, 75 without a sprite.
    private func landingReach(_ body: StellarBody) -> Double {
        landingRules.reach(radius: body.radius)
    }

    private func isSlowEnoughToLand(_ p: Ship) -> Bool {
        landingRules.isSlowEnough(p.velocity)
    }

    private func canLand(on body: StellarBody, _ p: Ship) -> Bool {
        landingRules.canLand(offset: body.position - p.position, radius: body.radius, velocity: p.velocity,
                             cleared: landingClearance.contains(body.id), cloaked: p.isEffectivelyCloaked)
    }
    var playerShip: Ship? { world?.player }

    var playerEffectiveMaxSpeed: Double? { world.map { $0.effectiveMaxSpeed(of: $0.player) } }
    /// The selected stellar (UI-06); nearest only under `forgivingLanding`.
    func attemptLand() -> Int? {
        if forgivingLanding { return canLandNow ? nearestLandableID : nil }
        guard let id = selectedPlanetID, let p = world?.player,
              let body = world.systemContext.bodies.first(where: { $0.id == id }),
              isPlayerLandTarget(body), p.isAlive, canLand(on: body, p) else { return nil }
        return id
    }

    /// 0x004313c0.
    func cancelCombatChatter() { world?.cancelCombatChatter() }

    private var openGateIDs: Set<Int> = []
    private var planetNodeByID: [Int: SKNode] = [:]
    /// Unlike the AI's `canLand`, includes uninhabited bodies and gates.
    private func isPlayerLandTarget(_ body: StellarBody) -> Bool { body.isLandable || body.isGate }

    private(set) var autoLandTargetID: Int?
    var isAutoLanding: Bool { autoLandTargetID != nil }
    var onAutoLandArrived: ((Int) -> Void)?

    var onMissionShipGoalReached: ((_ missionID: Int, _ goal: MissionShipGoal, _ byPlayer: Bool) -> Void)?

    var onMissionShipLost: ((_ missionID: Int, _ goal: MissionShipGoal) -> Void)?

    /// `mïsn.Flags2` 0x0004.
    var onPlayerDisabled: (() -> Void)?
    var onPlayerDying: (() -> Void)?
    var onPlayerEjected: ((_ previous: Int, _ new: Int, _ intoPod: Bool) -> Void)?
    var onEscapePodRespawn: (() -> Void)?
    var onPlayerBoarded: (() -> Void)?
    var onPlayerBoardedBy: ((_ boarderID: Int, _ ratio: Int) -> Void)?

    var onStellarDefendersLaunched: ((_ spobID: Int, _ count: Int, _ remainingPool: Int) -> Void)?
    var onStellarDominated: ((_ spobID: Int) -> Void)?
    /// No base-game stellar is destroyable.
    var onStellarDestroyed: ((_ spobID: Int) -> Void)?

    func hasMissionShips(_ missionID: Int) -> Bool {
        guard let world else { return false }
        return world.npcs.contains { $0.missionID == missionID } || world.hasPendingMissionArrival(missionID: missionID)
    }

    func scheduleMissionArrival(missionID: Int, dudeID: Int, count: Int, goal: MissionShipGoal,
                                behavior: MissionShipBehavior, auxiliary: Bool,
                                preferredShipID: Int? = nil,
                                name: String = "", subtitle: String = "") {
        guard let world else { return }
        let delay = auxiliary ? world.missionAuxDelay() : world.missionRearmDelay(goal: goal, behavior: behavior)
        world.scheduleMissionArrival(missionID: missionID, dudeID: dudeID, count: count, goal: goal,
                                     behavior: behavior, auxiliary: auxiliary, delayCalls: delay,
                                     preferredShipID: preferredShipID,
                                     name: name, subtitle: subtitle)
    }

    /// 0x0041ad50.
    func collectSurvivingAuxiliaryShips() -> [Int: Int] {
        world?.collectSurvivingAuxiliaryShips() ?? [:]
    }

    /// In view and uncloaked counts as observed (0x00443c60).
    func missionShipInView(_ missionID: Int) -> Bool {
        guard let world, let player = playerShip else { return false }
        let halfW = Double(size.width) / 2, halfH = Double(size.height) / 2
        return world.npcs.contains {
            $0.missionID == missionID && $0.isAlive && !$0.isCloaked
                && abs($0.position.x - player.position.x) <= halfW
                && abs($0.position.y - player.position.y) <= halfH
        }
    }

    /// Syncs combat rating and dominated set into the world first; both gate the demand.
    func demandTribute(spobID: Int, combatRating: Int, alreadyDominated: Set<Int>,
                       firstPressInWindow: Bool) -> TributeOutcome? {
        guard let world else { return nil }
        world.playerCombatRating = combatRating
        world.dominatedStellars.formUnion(alreadyDominated)
        return world.demandTribute(spobID: spobID, firstPressInWindow: firstPressInWindow)
    }

    /// EC-16.
    func releaseStellar(spobID: Int) {
        world?.releaseStellar(spobID: spobID)
    }

    @discardableResult
    func spawnMissionShips(missionID: Int, dudeID: Int, count: Int,
                           goal: MissionShipGoal, behavior: MissionShipBehavior,
                           government: Int?,
                           arrival: World.ArrivalMode = .hyperspace,
                           navStellarIndex: Int? = nil,
                           startsCloaked: Bool = false,
                           preferredShipID: Int? = nil,
                           name: String = "", subtitle: String = "") -> [Int] {
        world?.spawnMissionShips(missionID: missionID, dudeID: dudeID, count: count,
                                 goal: goal, behavior: behavior, government: government,
                                 arrival: arrival, navStellarIndex: navStellarIndex,
                                 startsCloaked: startsCloaked, preferredShipID: preferredShipID,
                                 name: name, subtitle: subtitle) ?? []
    }

    /// 0x00440aa0: untagged, groups revert to class AI. Docked, the original removes them (`despawn`).
    func releaseMissionShips(missionID: Int, despawn: Bool) {
        guard let world else { return }
        if despawn {
            world.despawnMissionShips(missionID: missionID)
        } else {
            world.releaseMissionShips(missionID: missionID) { [galaxy] type in
                AIType(raw: galaxy?.game.ship(type)?.inherentAI ?? 0)
            }
        }
    }

    func beginAutoLandOnSelected() -> Bool {
        if let sel = selectedPlanetID, beginAutoLand(spobID: sel) { return true }
        if let near = nearestLandableID, beginAutoLand(spobID: near) { return true }
        return false
    }

    @discardableResult
    func beginAutoLand(spobID: Int) -> Bool {
        guard world?.systemContext.bodies.contains(where: { $0.id == spobID && isPlayerLandTarget($0) }) == true else { return false }
        autoLandTargetID = spobID
        selectedPlanetID = spobID
        // Request clearance too, or `canLand` never passes and the autopilot hovers.
        if !forgivingLanding, landingRequestID != spobID { requestLandingClearance(spobID) }
        return true
    }

    func cancelAutoLand() {
        guard autoLandTargetID != nil else { return }
        autoLandTargetID = nil
    }

    private func playerIntent(_ raw: ControlIntent) -> ControlIntent {
        var i = raw
        if settings.invertTurn { swap(&i.turnLeft, &i.turnRight) }   // "Invert turn direction"
        return i
    }

    private func stepAutoLand() -> ControlIntent {
        let manual = input?.intent ?? .init()
        if manual.turnLeft || manual.turnRight || manual.thrust || manual.reverse {
            cancelAutoLand()
            return playerIntent(manual)
        }
        guard let id = autoLandTargetID, let world,
              let body = world.systemContext.bodies.first(where: { $0.id == id && isPlayerLandTarget($0) }) else {
            cancelAutoLand(); return .init()
        }
        switch AutoLandPilot.step(player: world.player, body: body, rules: landingRules,
                                  cleared: landingClearance.contains(body.id)) {
        case .arrived:
            autoLandTargetID = nil
            onAutoLandArrived?(id)              // container opens the spaceport
            return .init()
        case .fly(let intent):
            return intent
        }
    }

    private var galaxy: Galaxy?
    private let npcLayer = SKNode()
    private let effectsLayer = SKNode()

    weak var debug: DebugController?
    private var systemID = 0
    // iOS long press: selection waits for release so a long hold can open the dev menu instead.
    private var pendingSelectPoint: CGPoint?
    private var pressTimer: Timer?
    private static let longPressDuration: TimeInterval = 0.45
    private static let longPressMoveTolerance: CGFloat = 12
    private var perfReportClock: TimeInterval = 0
    private var perfRawAccum: TimeInterval = 0
    private var perfWorstFrame: TimeInterval = 0
    private var perfFrames = 0
    private let profiler = FrameProfiler()
    // Flushed at ~2 Hz to avoid churning `@Published` per hitch.
    private var windowWorstSpike: (frameMs: Double, phases: [PerfPhase])?
    private let perfSpikeThresholdMs: Double = 33

    private let aiDebugLayer = SKNode()
    private var aiTargetLines: SKShapeNode?
    private var aiLeaderLines: SKShapeNode?
    private var aiLabelNodes: [Int: SKLabelNode] = [:]
    private var aiDebugBuilt = false

    // Positioned from sim data, not node lifecycle, so they can't desync.
    private let selectionLayer = SKNode()
    private let shipBracket = SKShapeNode()
    private let planetBracket = SKShapeNode()
    private var lockedShipBracketID: Int?
    private var lockedPlanetBracketID: Int?
    /// Classic reticles: cicn 10008+frame ship (0x0042ede0), 10000+frame stellar (0x0042eac0).
    private var cicnTextureCache: [Int: SKTexture?] = [:]
    /// 0x00735494 / 0x00735490: 256 px, shrinking 60 px a tick.
    private var npcNodes: [Int: NPCNode] = [:]
    private var asteroidNodes: [Int: AsteroidNode] = [:]
    private var asteroidTextureCache: [Int: [SKTexture]] = [:]
    private var npcTextureCache: [Int: [SKTexture]] = [:]
    private var npcEngineGlowCache: [Int: [SKTexture]] = [:]
    private var npcShieldCache: [Int: [SKTexture]] = [:]
    private var npcLightCache: [Int: [SKTexture]] = [:]
    private var npcWeaponGlowCache: [Int: [SKTexture]] = [:]
    private var npcAltCache: [Int: [SKTexture]] = [:]
    private enum EntranceFX { case warpIn, launch }
    private var pendingEntrance: [Int: EntranceFX] = [:]

    private final class StarLayer {
        let container = SKNode()
        var stars: [SKSpriteNode] = []
        var bases: [CGPoint] = []
        var factors: [CGFloat] = []
        let parallax: CGFloat
        let tile: CGFloat
        init(parallax: CGFloat, tile: CGFloat) { self.parallax = parallax; self.tile = tile }
    }

    private final class NPCNode {
        let container = SKNode()
        var sprite: SKSpriteNode?
        var live: LiveHull?
        var liveBase: Int?
        var liveRetry: Double = 0
        var placeholder: SKShapeNode?
        var thruster: SKNode?
        var engineGlow: SKSpriteNode?
        var engineGlowTextures: [SKTexture] = []
        var shield: SKSpriteNode?
        var shieldTextures: [SKTexture] = []
        var shieldFlare: CGFloat = 0
        var lastShield: Double = -1
        var light: SKSpriteNode?
        var lightTextures: [SKTexture] = []
        var weaponGlow: SKSpriteNode?
        var weaponGlowTextures: [SKTexture] = []
        var weaponGlowFlare: CGFloat = 0
        var alt: SKSpriteNode?
        var altTextures: [SKTexture] = []
        var hullAnim = HullAnim()
        var animClock: Double = 0
        /// Holds while disabled with shän Flags 0x0020.
        var altClock: Double = 0
        var blinkClock: Double = 0
        var bank = BankTracker()
        var shieldFill: SKSpriteNode?
        var shieldRow: SKNode?
        var armorFill: SKSpriteNode?
        var healthBar: SKNode?
        var nameplate: SKLabelNode?
        var textures: [SKTexture] = []
        var radius: CGFloat = 16
        /// Separate from `lastShield`, which the flare updates on its own schedule.
        var lastBarShield: Double = -1
        var lastBarArmor: Double = -1
        var thrusterAlpha: CGFloat = 0.8
        var thrusterFlameScale: CGFloat = 1.0
    }

    private final class AsteroidNode {
        let container = SKNode()
        var sprite: SKSpriteNode?
        var textures: [SKTexture] = []
    }
    private var freeflightNodes: [Int: AsteroidNode] = [:]
    private var freeflightTextureCache: [Int: [SKTexture]] = [:]


    func configure(player ship: Ship, textures: [SKTexture], engineTextures: [SKTexture] = [],
                   shieldTextures: [SKTexture] = [],
                   lightTextures: [SKTexture] = [], weaponGlowTextures: [SKTexture] = [],
                   altTextures: [SKTexture] = [],
                   hullAnim: HullAnim = HullAnim(),
                   settings: GameSettings,
                   input: InputController, controller: GameControllerInput?, hud: GameHUDModel?,
                   audio: GameAudio? = nil,
                   planets: [PlanetVisual] = [], systemName: String = "",
                   game: NovaGame? = nil, systemID: Int = 0, galaxy: Galaxy? = nil,
                   arrivedViaJump: Bool = false,
                   playerDamageScaleOverride: Double? = nil) {
        if let game, systemID != 0 {
            var tuning = CombatTuning.default
            // The tutorial passes 0 so practice can't hurt.
            tuning.playerDamageScale = playerDamageScaleOverride ?? settings.difficulty.playerDamageScale
            let (w, gx) = GameSession.makeWorld(game: game, systemID: systemID,
                                                player: ship, galaxy: galaxy, combatTuning: tuning,
                                                seed: currentWorldSeed(systemID: systemID),
                                                spawnModel: settings.systemAliveness.spawnModel,
                                                enhancements: settings.enhancements,
                                                configure: { [unowned self] in self.configureNewWorld($0, settings: settings) })
            applyDefenseState(w, systemID: systemID)
            self.world = w
            self.galaxy = gx
        } else {
            self.world = World(player: ship)
        }
        self.systemID = systemID
        self.rotationTextures = textures
        self.engineGlowTextures = engineTextures
        self.shieldTextures = shieldTextures
        self.lightTextures = lightTextures
        self.weaponGlowTextures = weaponGlowTextures
        self.altTextures = altTextures
        self.hullAnim = hullAnim
        self.lastPlayerShield = -1
        self.shieldFlare = 0
        self.weaponGlowFlare = 0
        self.animClock = 0
        self.blinkClock = 0
        self.playerBank = BankTracker()
        self.settings = settings
        self.input = input
        self.controllerInput = controller
        controller?.deadzone = Float(settings.stickDeadzone)   // "Stick dead zone" setting
        #if os(iOS)
        tiltInput = TiltInput(input: input)
        updateTiltActive()                                     // start motion updates if scheme == .tilt
        #endif
        Haptics.enabled = settings.hapticsEnabled
        applyColorblindFilter()
        self.hud = hud
        hud?.hasIFF = playerHasIFF         // the host may have set this before the HUD was attached
        self.audio = audio
        self.planetVisuals = planets
        self.systemName = systemName
        self.arrivedViaJump = arrivedViaJump
    }

    override func didMove(to view: SKView) {
        backgroundColor = settings.modernHUD ? Self.defaultBackdrop : .black
        scaleMode = .resizeFill
        #if os(macOS)
        // The window may not be attached yet, so set again next runloop.
        view.window?.acceptsMouseMovedEvents = true
        DispatchQueue.main.async { [weak view] in view?.window?.acceptsMouseMovedEvents = true }
        #endif
        camera = cameraNode
        cameraNode.setScale(cameraZoom)
        addChild(cameraNode)
        buildJumpOverlays()
        buildMurkFog()
        applySystemBackdrop()
        buildStarfield()
        buildPlanets()
        npcLayer.zPosition = 0          // ship z is banded per container (see syncNPCs)
        addChild(npcLayer)
        projectileLayer.zPosition = 8   // shots draw under ships (0x004ab9d4 layer chain)
        addChild(projectileLayer)
        effectsLayer.zPosition = 12
        addChild(effectsLayer)
        selectionLayer.zPosition = 40   // cursors on top
        for bracket in [shipBracket, planetBracket] {
            bracket.fillColor = .clear
            bracket.lineWidth = 1.5
            bracket.isHidden = true
            selectionLayer.addChild(bracket)
        }
        addChild(selectionLayer)
        aiDebugLayer.zPosition = 45
        addChild(aiDebugLayer)
        buildShip()
        if arrivedViaJump {
            let p = world.player
            let scenePos = CGPoint(x: p.position.x, y: p.position.y)
            shipNode.position = scenePos
            snapCamera(shipAt: scenePos)
            applyEntrance(.warpIn, to: shipNode, at: scenePos, heading: p.angle)
        }
        audio?.play(.hyperspaceArrive)
    }

    // Handled here: a SwiftUI gesture over `SpriteView` competes with the native responder chain.
    #if os(macOS)
    private func scenePoint(_ event: NSEvent) -> CGPoint {
        guard let v = view else { return event.location(in: self) }
        return scenePoint(fromSeenViewPoint: v.convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        let p = scenePoint(event)
        Log.input.debug("mouseDown -> scenePoint=(\(p.x, privacy: .public),\(p.y, privacy: .public))")
        selectAt(scenePoint: p)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard debug != nil else { return }
        let p = scenePoint(event)
        guard let ref = entity(at: p) else { return }
        debug?.contextMenuRequest = (ref, convertPoint(toView: p))
    }

    override func mouseMoved(with event: NSEvent) { updateMouseAim(event) }
    override func mouseDragged(with event: NSEvent) { updateMouseAim(event) }

    /// Heading 0 = up, clockwise.
    private func updateMouseAim(_ event: NSEvent) {
        guard settings.mouseAiming, jumpPhase == .none, autoLandTargetID == nil else {
            input?.mouse.desiredHeading = nil; return
        }
        let p = scenePoint(event)
        let dx = p.x - shipNode.position.x
        let dy = p.y - shipNode.position.y
        guard hypot(dx, dy) > 10 else { return }        // ignore tiny jitter at centre
        input?.mouse.desiredHeading = atan2(Double(dx), Double(dy))
    }
    #else
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if tapToFlyEnabled {
            steerViewOffset = viewOffset(of: t)
        } else {
            let p = scenePoint(t)
            Log.input.debug("touchesBegan -> scenePoint=(\(p.x, privacy: .public),\(p.y, privacy: .public))")
            pendingSelectPoint = p
            pressTimer?.invalidate()
            pressTimer = Timer.scheduledTimer(withTimeInterval: Self.longPressDuration, repeats: false) { [weak self] _ in
                self?.firePendingLongPress()
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        if tapToFlyEnabled {
            steerViewOffset = viewOffset(of: t)
        } else if let start = pendingSelectPoint {
            let p = scenePoint(t)
            if hypot(p.x - start.x, p.y - start.y) > Self.longPressMoveTolerance {
                cancelPendingLongPress()
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        steerViewOffset = nil   // stop steering; the last heading is held
        if let p = pendingSelectPoint {
            cancelPendingLongPress()
            selectAt(scenePoint: p)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        steerViewOffset = nil
        cancelPendingLongPress()
    }

    private func firePendingLongPress() {
        pressTimer = nil
        guard let p = pendingSelectPoint else { return }
        pendingSelectPoint = nil
        guard debug != nil, let ref = entity(at: p) else { return }
        debug?.contextMenuRequest = (ref, convertPoint(toView: p))
    }

    private func cancelPendingLongPress() {
        pressTimer?.invalidate()
        pressTimer = nil
        pendingSelectPoint = nil
    }

    /// Measured in the superview so the tilt transform doesn't affect it.
    private func viewOffset(of t: UITouch) -> CGVector {
        guard let v = view else { return .zero }
        guard let sv = v.superview else {
            let loc = t.location(in: v)
            return CGVector(dx: loc.x - v.bounds.midX, dy: loc.y - v.bounds.midY)
        }
        let loc = t.location(in: sv)
        return CGVector(dx: loc.x - v.center.x, dy: loc.y - v.center.y)
    }

    private func scenePoint(_ t: UITouch) -> CGPoint {
        guard let v = view else { return t.location(in: self) }
        let o = viewOffset(of: t)
        return scenePoint(fromSeenViewPoint: CGPoint(x: v.bounds.midX + o.dx, y: v.bounds.midY + o.dy))
    }
    #endif

    private func buildPlanets() {
        for p in planetVisuals {
            let node: SKNode
            if let tex = p.texture {
                let sprite = SKSpriteNode(texture: tex)
                sprite.texture?.filteringMode = filterMode(for: sprite.texture)
                node = sprite
            } else {
                let disc = SKShapeNode(circleOfRadius: max(24, p.radius))
                disc.fillColor = SKColor(red: 0.25, green: 0.35, blue: 0.6, alpha: 1)
                disc.strokeColor = SKColor(white: 1, alpha: 0.3)
                node = disc
            }
            node.position = p.position
            node.zPosition = 5
            // The original showed no planet names in flight.
            let label = SKLabelNode(fontNamed: "Menlo")
            label.name = "planetLabel"
            label.text = p.name
            label.fontSize = 11
            label.fontColor = SKColor(white: 0.8, alpha: 0.8)
            label.verticalAlignmentMode = .top
            label.position = CGPoint(x: 0, y: -p.radius - 6)
            label.isHidden = !settings.showPlanetLabels
            planetLabelRotation = .nan   // turn it to the view on the next frame
            node.addChild(label)
            addChild(node)
            planetNodes.append(node)
            planetNodeByID[p.id] = node
            if p.isWormhole {
                setGateGlow(node: node, radius: p.radius, kind: .wormhole)
            } else if p.isHypergate && openGateIDs.contains(p.id) {
                setGateGlow(node: node, radius: p.radius, kind: .hypergate)
            }
        }
    }

    private var requiredStarTile: CGFloat {
        max(1600, max(viewSpan.width, viewSpan.height) * 1.3)
    }

    /// 0x0046ebf0: at most 20 spïn 700 stars at native size, speed (1 + rand(35)·0.01)× world scroll.
    private var usesOriginalStarfield: Bool { !settings.modernHUD }

    private func buildOriginalStarfield() {
        let frames = galaxy?.game.starfieldSprite().map { SpriteTextures.rotationFrames(from: $0, rotationCount: 16) } ?? []
        let count = OriginalRendering.starCount(viewHeight: Double(size.height * cameraZoom))
        let tile = requiredStarTile
        let layer = StarLayer(parallax: 1, tile: tile)
        layer.container.zPosition = -100
        for _ in 0..<count {
            let base = CGPoint(x: .random(in: -tile/2...tile/2), y: .random(in: -tile/2...tile/2))
            let star: SKSpriteNode
            if let tex = frames.randomElement() {
                tex.filteringMode = spriteFilter
                star = SKSpriteNode(texture: tex)
            } else {
                star = SKSpriteNode(color: .white, size: CGSize(width: 2, height: 2))
            }
            layer.stars.append(star)
            layer.bases.append(base)
            layer.factors.append(CGFloat(OriginalRendering.starFactor(random35: Int.random(in: 0..<35), parallax: settings.parallaxStarfield)))
            layer.container.addChild(star)
        }
        addChild(layer.container)
        starLayers.append(layer)
    }

    private func buildStarfield() {
        if usesOriginalStarfield { buildOriginalStarfield(); return }
        let density = max(0.2, settings.starfieldDensity)
        let specs: [(parallax: CGFloat, count: Int, size: CGFloat, brightness: CGFloat)] = [
            (0.5,  Int(90 * density), 1.5, 0.35),
            (0.75, Int(70 * density), 2.0, 0.55),
            (1.0,  Int(40 * density), 2.5, 0.85),
        ]
        // spïn 700: 4×4 grid of 5×5 px frames.
        let starFrames = galaxy?.game.starfieldSprite().map { SpriteTextures.rotationFrames(from: $0, rotationCount: 16) }
        let tile = requiredStarTile
        for spec in specs {
            let layer = StarLayer(parallax: spec.parallax, tile: tile)
            layer.container.zPosition = -100
            for _ in 0..<spec.count {
                let base = CGPoint(x: .random(in: -tile/2...tile/2), y: .random(in: -tile/2...tile/2))
                let star: SKSpriteNode
                if let frames = starFrames, !frames.isEmpty {
                    star = SKSpriteNode(texture: frames.randomElement())
                    star.texture?.filteringMode = filterMode(for: star.texture)
                    star.alpha = spec.brightness
                    star.setScale(spec.size / 3.0)
                } else {
                    star = SKSpriteNode(color: SKColor(white: spec.brightness, alpha: 1),
                                        size: CGSize(width: spec.size, height: spec.size))
                }
                star.position = base
                layer.container.addChild(star)
                layer.stars.append(star)
                layer.bases.append(base)
            }
            addChild(layer.container)
            starLayers.append(layer)
        }
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        guard !starLayers.isEmpty,
              requiredStarTile > starLayers[0].tile
                || (usesOriginalStarfield && starLayers[0].stars.count != OriginalRendering.starCount(viewHeight: Double(size.height * cameraZoom)))
        else { return }
        for layer in starLayers { layer.container.removeFromParent() }
        starLayers.removeAll()
        buildStarfield()
    }

    private func buildShip() {
        let node = SKNode()
        node.zPosition = 9.5   // same band as NPC ships, drawn last
        let hullType = world.player.shipTypeID

        if !hullHidesOverlay(hullType, \.engineSpriteID), let first = engineGlowTextures.first {
            let glow = SKSpriteNode(texture: first)
            glow.texture?.filteringMode = filterMode(for: glow.texture)
            glow.blendMode = .add
            glow.zPosition = 0.45   // glow sits above the hull and alt layers (0x004af020)
            glow.isHidden = true
            node.addChild(glow)
            engineGlowSprite = glow
        }

        if let first = rotationTextures.first {
            let sprite = SKSpriteNode(texture: first)
            sprite.texture?.filteringMode = filterMode(for: sprite.texture)
            // 0x0046e470: the player gets only the ModType 43 paint, never the gövt colour.
            applyShipTint(to: sprite, isPlayer: true, persColor: nil, government: world.player.government)
            node.addChild(sprite)
            shipSprite = sprite
            shipRadius = max(first.size().width, first.size().height) / 2
        } else {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 16))
            path.addLine(to: CGPoint(x: -11, y: -12))
            path.addLine(to: CGPoint(x: 0, y: -5))
            path.addLine(to: CGPoint(x: 11, y: -12))
            path.closeSubpath()
            let tri = SKShapeNode(path: path)
            tri.fillColor = SKColor(red: 0.6, green: 0.8, blue: 1.0, alpha: 1)
            tri.strokeColor = .white
            tri.lineWidth = 1
            node.addChild(tri)
            placeholder = tri
            shipRadius = 16
        }

        if !hullHidesOverlay(hullType, \.lightSpriteID), let first = lightTextures.first {
            let lights = SKSpriteNode(texture: first)
            lights.texture?.filteringMode = filterMode(for: lights.texture)
            lights.blendMode = .add
            lights.zPosition = 0.5
            lights.isHidden = true
            node.addChild(lights)
            lightNode = lights
        }
        if !hullHidesOverlay(hullType, \.weaponGlowSpriteID), let first = weaponGlowTextures.first {
            let wg = SKSpriteNode(texture: first)
            wg.texture?.filteringMode = filterMode(for: wg.texture)
            wg.blendMode = .add
            wg.zPosition = 0.5
            wg.isHidden = true
            node.addChild(wg)
            weaponGlowNode = wg
        }
        // Alt layer blends normally, not additively.
        if !hullHidesOverlay(hullType, \.altSpriteID), let first = altTextures.first {
            let alt = SKSpriteNode(texture: first)
            alt.texture?.filteringMode = filterMode(for: alt.texture)
            alt.zPosition = 0.4
            node.addChild(alt)
            altNode = alt
        }
        // `shän.BaseTransp`: 0 opaque, 32 invisible.
        if hullAnim.baseOpacity < 1 { shipSprite?.alpha = hullAnim.baseOpacity }

        thruster = makeThruster(scale: max(0.5, shipRadius / 16))
        thruster.isHidden = true
        node.addChild(thruster)

        if let first = shieldTextures.first {
            let shield = SKSpriteNode(texture: first)
            shield.texture?.filteringMode = filterMode(for: shield.texture)
            shield.zPosition = 1
            shield.blendMode = .add   // shield layer is additive in the original
            shield.isHidden = true
            node.addChild(shield)
            shieldSprite = shield
        }

        shipLive = nil
        shipLiveRetry = 0
        shipLiveBase = shipSprite == nil ? nil : galaxy?.game.shan(hullType)?.baseSpriteID

        addChild(node)
        shipNode = node
    }

    /// One batched sprite: per-ship `SKShapeNode`s don't batch. Anchored at top.
    private func makeThruster(scale: CGFloat = 1.0) -> SKNode {
        let flame = SKSpriteNode(texture: GameScene.flameTexture)
        flame.anchorPoint = CGPoint(x: 0.5, y: 1.0)     // top-centre = the nozzle
        flame.blendMode = .add
        flame.size = CGSize(width: 18 * scale, height: 34 * scale)
        return flame
    }

    private static let flameTexture: SKTexture = {
        let w = 32, h = 64
        return imageTexture(width: w, height: h) { ctx in
            // CG y is up: draw the wide end at the bitmap top.
            func teardrop(width: CGFloat, color: SKColor) {
                let cx = CGFloat(w) / 2
                let top = CGFloat(h) * 0.96, tip = CGFloat(h) * 0.06
                let p = CGMutablePath()
                p.move(to: CGPoint(x: cx, y: top))
                p.addQuadCurve(to: CGPoint(x: cx, y: tip), control: CGPoint(x: cx + width, y: CGFloat(h) * 0.55))
                p.addQuadCurve(to: CGPoint(x: cx, y: top), control: CGPoint(x: cx - width, y: CGFloat(h) * 0.55))
                ctx.addPath(p); ctx.setFillColor(color.cgColor); ctx.fillPath()
            }
            teardrop(width: CGFloat(w) * 0.42, color: SKColor(red: 1.0, green: 0.5, blue: 0.15, alpha: 0.9))
            teardrop(width: CGFloat(w) * 0.20, color: SKColor(red: 1.0, green: 0.95, blue: 0.8, alpha: 0.95))
        }
    }()


    override func didFinishUpdate() {
        PerfMonitor.shared.endWork()
    }

    override func update(_ currentTime: TimeInterval) {
        guard world != nil else { return }
        PerfMonitor.shared.beginWork()
        // Unclamped, for perf readout only.
        let rawFrame = lastUpdate == 0 ? 0 : currentTime - lastUpdate
        let dt = lastUpdate == 0 ? 1.0 / 60.0 : min(currentTime - lastUpdate, 1.0 / 20.0)
        lastUpdate = currentTime
        if debug != nil { samplePerformance(rawFrame: rawFrame, dt: dt) }
        PerfMonitor.shared.frame(seconds: rawFrame, at: currentTime)
        if livePresentationOn {
            liveBudget.frame(seconds: rawFrame, target: settings.frameRateCap.fps.map { 1 / Double($0) },
                             inUse: liveInUse)
        }
        liveInUse = 0; liveBuiltThisFrame = 0; livePlacements.removeAll(keepingCapacity: true)

        // Clamp the real delta before scaling so a multiplier can't blow up physics. Caps Lock x2 times Settings speed; co-op's shared multiplier replaces both.
        let coopSpeed = gameSpeedMultiplierOverride?()
        x2Flag = coopSpeed != nil ? false : evaluateX2Flag()
        let gameSpeedMultiplier = GameSpeedRules.effectiveMultiplier(
            setting: settings.gameSpeed.multiplier, x2Flag: x2Flag, coopOverride: coopSpeed)
        effectiveSpeed = gameSpeedMultiplier
        world.timeScale = gameSpeedMultiplier
        world.x2Mode = x2Flag
        updateX2Indicator()
        let simDT = dt * gameSpeedMultiplier
        frameDT = simDT

        controllerInput?.headingOffset = viewRotation   // the right stick aims on screen
        controllerInput?.poll()
        #if os(iOS)
        if settings.controlScheme == .tilt { tiltInput?.poll(sensitivity: settings.tiltSensitivity) }
        #endif

        if tapToFlyEnabled {
            if let off = steerViewOffset, jumpPhase == .none, let v = view {
                let at = scenePoint(fromSeenViewPoint: CGPoint(x: v.bounds.midX + off.dx, y: v.bounds.midY + off.dy))
                let ship = shipNode?.position ?? cameraNode.position
                input?.touch.desiredHeading = atan2(Double(at.x - ship.x), Double(at.y - ship.y))
            }
        } else {
            input?.touch.desiredHeading = nil
        }

        let intent: ControlIntent
        if jumpPhase == .arrive {
            // Presentation timers run on the wall clock; the original returns control on arrival.
            _ = stepJump(dt)   // presentation timers run on the wall clock, not sim time
            intent = playerIntent(input?.intent ?? .init())
        } else if jumpPhase != .none {
            intent = stepJump(dt)
        } else if autoLandTargetID != nil {
            intent = stepAutoLand()
        } else {
            intent = playerIntent(input?.intent ?? .init())
        }
        world.intent = idleControls ? ControlIntent() : intent

        let profiling = debug != nil
        if profiling {
            if world.profiler == nil {
                profiler.reset()
                windowWorstSpike = nil
                world.profiler = { [weak self] name, seconds in
                    self?.profiler.record(name, seconds: seconds)
                }
            }
        } else if world.profiler != nil {
            world.profiler = nil
        }
        var pmark = profiling ? profiler.now() : 0
        func lap(_ name: String) {
            guard profiling else { return }
            pmark = profiler.lap(name, since: pmark)
        }

        // Fixed 30 Hz steps; a variable dt changes every rate stat with refresh rate. Re-apply `intent` each tick: `World.step` may consume one-shot flags.
        simAccumulator += simDT
        let fixedStep = Self.simFixedStep
        let catchupCap = fixedStep * Double(GameSpeedRules.catchupTickCap(multiplier: gameSpeedMultiplier, base: Self.simMaxCatchupTicks))
        if simAccumulator > catchupCap { simAccumulator = catchupCap }
        // The asteroid field lives in the view (FL-16).
        world.viewportHalfExtent = Vec2(Double(viewSpan.width) / 2, Double(viewSpan.height) / 2)
        while simAccumulator >= fixedStep {
            world.intent = intent
            world.snapshotRenderState()   // capture each ship's pre-tick pose for render interpolation
            // Co-op sync rides the sim tick, not the display frame.
            syncPreStep?(world)
            world.step(fixedStep)         // sim sub-phases recorded via `world.profiler`
            syncPostStep?(world)
            simAccumulator -= fixedStep
            if world.player.isAlive {
                onPlayerTick?()
                for _ in 0..<world.rawCallsThisStep {
                    junkCargoFrame = (junkCargoFrame + 1) % 1025
                    if junkCargoFrame % 250 == 0 { onJunkCargoEvent?() }
                }
            }
        }
        // Blend factor between the last two ticks.
        renderAlpha = fixedStep > 0 ? simAccumulator / fixedStep : 0

        // Frozen while paused (UI-11).
        hud?.tickMessage(dt: simDT)

        let p = world.player

        if debug != nil { applyDebugCheats(to: p) }

        // Heartbeat: if absent, `update` isn't running; if `vel` stays 0 while thrusting, suspect `Ship.step`.
        moveDiagClock += dt
        if moveDiagClock >= 1.0 {
            moveDiagClock = 0
            // Compare with the id `KeyboardControls` logs, to catch a stale `InputController`.
            let inputID = self.input.map { ObjectIdentifier($0).debugDescription } ?? "nil"
            Log.scene.debug("""
                update heartbeat: dt=\(dt, privacy: .public) InputController#\(inputID, privacy: .public) \
                rawKeyboardThrust=\(self.input?.keyboard.thrust ?? false, privacy: .public) \
                thrust=\(intent.thrust, privacy: .public) \
                turnL=\(intent.turnLeft, privacy: .public) turnR=\(intent.turnRight, privacy: .public) \
                pos=(\(p.position.x, privacy: .public),\(p.position.y, privacy: .public)) \
                vel=(\(p.velocity.x, privacy: .public),\(p.velocity.y, privacy: .public)) \
                speed=\(p.velocity.length, privacy: .public) accel=\(p.stats.acceleration, privacy: .public) \
                maxSpeed=\(p.stats.maxSpeed, privacy: .public)
                """)
        }
        let scenePos = renderPoint(p)

        if profiling { pmark = profiler.now() }

        processWorldEvents(listener: scenePos)
        lap("events")
        if settings.autoTargetAfterFiring, intent.firePrimary, !wasFiring,
           world.player.currentTargetID == nil {
            selectNearestHostile()
        }
        if intent.firePrimary, !wasFiring { onPlayerFired?() }
        wasFiring = intent.firePrimary
        effectClock += dt
        updateFlashes(dt)
        updateParticles(dt)
        updateSmokePuffs(dt)
        updateSpriteAnims(dt)
        lap("effects")
        syncProjectiles()
        syncDebrisPuffs()
        lap("sync.projectiles")
        syncBeams()
        lap("sync.beams")
        if let node = shipNode {   // the player's hull claims its live slot before any NPC
            syncLiveHull(&shipLive, retry: &shipLiveRetry, base: shipLiveBase, sprite: shipSprite,
                         in: node, opacity: hullAnim.baseOpacity)
        }
        syncNPCs(visible: npcCullRect(around: CGPoint(x: scenePos.x + cameraRig.offset.dx,
                                                      y: scenePos.y + cameraRig.offset.dy)))
        lap("sync.npcs")
        syncAsteroids()
        lap("sync.asteroids")
        updateAnimatedStellars(dt)
        adoptLateHDArt()
        updateSelectionBrackets()
        updateAIDebug()
        shipNode.position = scenePos
        lap("overlays")

        // Bank reads the true sim angle, not the interpolated one.
        let heading = hullAnim.heading(forAngle: renderHeading(p))
        let turn = playerBank.update(angle: p.angle, dt: dt)
        animClock += dt
        blinkClock += dt
        let baseSet = hullAnim.baseSet(turnSign: turn, animClock: animClock, disabled: false,
                                       carriesKeyShip: p.carriesKeyShip, foldSet: p.fold.currentSet)
        let spin = hdSpin(renderHeading(p), framesPerSet: hullAnim.framesPerSet, texture: rotationTextures.first)
        shipSprite?.zRotation = spin; engineGlowSprite?.zRotation = spin; lightNode?.zRotation = spin
        altNode?.zRotation = spin; weaponGlowNode?.zRotation = spin
        if let sprite = shipSprite, !rotationTextures.isEmpty {
            sprite.texture = rotationTextures[hullAnim.frameIndex(set: baseSet, heading: heading, count: rotationTextures.count)]
        } else if let tri = placeholder {
            tri.zRotation = -CGFloat(renderHeading(p))
        }
        shipLive?.update(heading: renderHeading(p) + viewRotation, bank: liveBank(turn, hullAnim, disabled: false), dt: dt)
        if let hull = shipSprite { releaseIonize(hull); applyIonize(to: hull, ship: p) }
        if let glow = engineGlowSprite, !engineGlowTextures.isEmpty {
            glow.texture = engineGlowTextures[hullAnim.frameIndex(set: baseSet, heading: heading, count: engineGlowTextures.count)]
        }
        if let lights = lightNode, !lightTextures.isEmpty {
            lights.texture = lightTextures[hullAnim.frameIndex(set: baseSet, heading: heading, count: lightTextures.count)]
            let intensity = hullAnim.lightIntensity(clock: blinkClock)
            lights.isHidden = intensity <= 0.02
            lights.alpha = intensity
        }
        if let alt = altNode, !altTextures.isEmpty {
            let set = hullAnim.altSet(animClock: animClock)
            alt.texture = altTextures[hullAnim.frameIndex(set: set, heading: heading, count: altTextures.count)]
        }
        if let wg = weaponGlowNode, !weaponGlowTextures.isEmpty {
            weaponGlowFlare = hullAnim.weaponGlowAfter(weaponGlowFlare, dt: dt)
            wg.texture = weaponGlowTextures[hullAnim.frameIndex(set: baseSet, heading: heading, count: weaponGlowTextures.count)]
            wg.isHidden = weaponGlowFlare <= 0.02
            wg.alpha = weaponGlowFlare
        }
        if let shield = shieldSprite {
            shieldFlare = Self.advanceShieldFlare(shieldFlare, shieldNow: p.shield,
                                                  shieldWas: lastPlayerShield,
                                                  maxShield: p.maxShield, dt: dt)
            applyShieldFlare(shieldFlare, to: shield)
            if !shield.isHidden, shieldTextures.count > 1 {
                shield.texture = shieldTextures[hullAnim.frameIndex(set: 0, heading: heading, count: shieldTextures.count)]
            }
        }
        lastPlayerShield = p.shield

        updateThruster(active: intent.thrust || p.afterburnerActive, angle: renderHeading(p),
                       boosted: p.afterburnerActive)
        lap("player.sprite")

        let framed = updateCamera(shipAt: scenePos, ship: p, dt: dt)
        layoutLiveLayers()
        updateStarfield(cameraAt: framed)
        updateMurkFog()
        lap("camera+bg")
        updateLanding(player: p)
        updateHUD(dt: dt)
        lap("hud")

        if profiling, let spike = profiler.endFrame(spikeThresholdMs: perfSpikeThresholdMs) {
            if windowWorstSpike == nil || spike.frameMs > windowWorstSpike!.frameMs {
                windowWorstSpike = spike
            }
        }
    }

    private func updateLanding(player p: Ship) {
        var bestID: Int?
        var bestDist = Double.greatestFiniteMagnitude
        var bestBody: StellarBody?
        for body in world.systemContext.bodies where isPlayerLandTarget(body) {
            let rel = body.position - p.position
            if bribeWaiverStellar == body.id, abs(rel.x) < 250, abs(rel.y) < 250 {
                // Timer rewritten to 0x2ed: the waiver ends.
                bribeWaiverStellar = nil
                ladderPassedStellar = body.id
                landingRequestID = body.id
            }
            if abs(rel.x) < 250 && abs(rel.y) < 250, !landingClearance.contains(body.id),
               forgivingLanding || body.id == landingRequestID {
                landingClearance.insert(body.id)
                if !forgivingLanding { onLandingCleared?(body.id) }
            }
            let d = rel.length
            if d < bestDist { bestDist = d; bestID = body.id; bestBody = body }
        }
        nearestLandableID = bestID
        let inReach = bestBody.map { body in
            let rel = body.position - p.position
            return forgivingLanding ? rel.length <= landingReach(body)
                : abs(rel.x) < landingReach(body) && abs(rel.y) < landingReach(body)
        } ?? false
        canLandNow = p.isAlive && !world.playerInEscapePod && bestBody.map { canLand(on: $0, p) } ?? false
        if let id = bestID, let body = bestBody, inReach, p.isAlive {
            let name = planetVisuals.first { $0.id == id }?.name ?? "the spaceport"
            let prompt = PlayerLanding.prompt(canLandNow: canLandNow,
                                         slowEnough: isSlowEnoughToLand(p),
                                         needsRequest: !forgivingLanding && !landingClearance.contains(body.id),
                                         cloaked: p.isEffectivelyCloaked)
            switch prompt {
            case .land: hud?.landPrompt = "Press \(landControlLabel()) to land on \(name)"
            case .request: hud?.landPrompt = "Press \(landControlLabel()) to request landing on \(name)"
            case .slowDown: hud?.landPrompt = "Slow down to land on \(name)"
            case .none: hud?.landPrompt = ""
            }
            hud?.landName = name
            // Must stay pressable before clearance or the two-press flow can't start.
            hud?.landReady = prompt == .land || prompt == .request
        } else {
            hud?.landPrompt = ""
            hud?.landName = ""
            hud?.landReady = false
        }
    }

    /// snd 370 when the first ship threatens the squad (cicn 18000/18001 blink if volume < 2 of 7); snd 371 only while the death timer runs.
    private func updateWarnings(dt: Double) {
        rawCallAccumulator += dt * OriginalClock.rawCallsPerSecond
        let calls = Int(rawCallAccumulator)
        rawCallAccumulator -= Double(calls)
        tickEscortPanel(frames: calls)
        let volume = settings.muteAll ? 0 : settings.masterVolume * settings.sfxVolume
        guard let world = self.world else { return }
        if redAlert.advance(rawCalls: calls, lowVolume: volume * 7 < 2, inEscapePod: world.playerInEscapePod,
                            threat: { world.isAnyShipThreatToPlayerSquad }) {
            audio?.play(.redAlert)
        }
        if world.isPlayerDeathTimerRunning {
            // 0x0044b120.
            if audio?.isPlaying(371) != true {
                audio?.playSound(371, priority: OriginalAudio.Priority.klaxxon)
            }
        } else if klaxxonOn {
            audio?.stopSound(371)
        }
        klaxxonOn = world.isPlayerDeathTimerRunning
        updateRedAlertBlink()
    }


    private var tickCount60: Double { effectClock * 60 }

    func escortPanelPressE() {
        guard let world else { return }
        switch escortPanel.pressE(hasEscorts: world.playerEscortRoster().any, now: tickCount60) {
        case .opened:
            audio?.play(.beep1)   // 0x0044b120: snd 150
        case .noEscorts:
            if let line = galaxy?.game.stringList(2002)?.string(at: 51) { hud?.post(line) }
            audio?.play(.beep4)   // 0x0044b120: snd 153
        case .closed:
            audio?.play(.beep1)
        }
        publishEscortPanel()
    }

    func escortGroupKey(_ k: Int) -> Bool {
        guard escortPanel.isOpen, let world else { return false }
        let roster = world.playerEscortRoster()
        if escortPanel.pressGroupKey(k, hasCategory: { roster.perCategory[$0] > 0 }, now: tickCount60) {
            audio?.play(.beep3)   // 0x0044b120: snd 152
        }
        publishEscortPanel()
        return true
    }

    func escortOrder(_ code: Int) {
        let category = escortPanel.order(code)
        commandEscortGroup(category: category, command: code)
        if world?.lastEscortOrderChanged == true { escortPanel.orderTaken(now: tickCount60) }
        publishEscortPanel()
    }

    private func tickEscortPanel(frames: Int) {
        guard let world else { return }
        let roster = world.playerEscortRoster()
        let was = escortPanel
        escortPanel.tick(frames: frames, now: tickCount60, liveEscorts: roster.live,
                         fighterOut: { roster.fighterOut[$0] })
        if escortPanel != was || escortPanel.isOpen { publishEscortPanel(roster) }
    }

    private func publishEscortPanel(_ roster: World.EscortRoster? = nil) {
        guard let hud else { return }
        guard escortPanel.isOpen, let world else {
            if hud.escortPanel != nil { hud.escortPanel = nil }
            return
        }
        let roster = roster ?? world.playerEscortRoster()
        let list = galaxy?.game.stringList(2002)
        func s(_ i: Int) -> String { list?.string(at: i) ?? "" }
        func orderText(_ o: Int) -> String {
            switch o {
            case 1: return s(145)
            case 2: return s(146)
            case 3: return s(148)
            case 4: return s(147)
            default: return s(149)
            }
        }
        var rows = [EscortPanelDisplay.Row(label: s(144), order: "", enabled: roster.any,
                                           selected: escortPanel.group == -1)]
        for c in 0..<4 {
            let live = roster.perCategory[c] > 0
            rows.append(.init(label: s(140 + c), order: live ? orderText(escortPanel.orders[c]) : "",
                              enabled: live, selected: escortPanel.group == c))
        }
        let display = EscortPanelDisplay(title: s(133), rows: rows, level: escortPanel.level)
        if hud.escortPanel != display { hud.escortPanel = display }
    }

    /// `FUN_0042cc30`: cicn 18000 + parity.
    private func updateRedAlertBlink() {
        guard let frame = redAlert.blinkFrame, let tex = cicnTexture(18000 + frame) else {
            redAlertBlink?.isHidden = true
            return
        }
        if redAlertBlink == nil {
            let n = SKSpriteNode()
            n.zPosition = 50
            cameraNode.addChild(n)
            redAlertBlink = n
        }
        guard let n = redAlertBlink else { return }
        n.texture = tex
        n.size = tex.size()
        n.position = CGPoint(x: size.width / 2 - tex.size().width / 2, y: size.height / 2 - tex.size().height / 2)
        n.isHidden = false
    }

    // MARK: Hailing + target-lock

    enum HailResult {
        case ship(entityID: Int, name: String, shipTypeID: Int, govt: GovtRes?, hostile: Bool)
        case planet(spobID: Int, name: String, govt: GovtRes?, landable: Bool)
    }

    /// `stellar` = Alt+Y: hail the stellar even with a ship targeted (0x00454910).
    func attemptHail(stellar: Bool = false) -> HailResult? {
        if !stellar, let tid = world.player.currentTargetID, let ship = world.ship(id: tid) {
            // `govt` may be nil (independent, -1, e.g. an Independent pilot's escorts); don't require it here.
            let govt = galaxy?.game.govt(ship.government)
            return .ship(entityID: ship.entityID, name: ship.name, shipTypeID: ship.shipTypeID,
                        govt: govt, hostile: world.diplomacy?.isHostileToPlayer(ship.government) == true)
        }
        if let pid = selectedPlanetID, let pv = planetVisuals.first(where: { $0.id == pid }) {
            let landable = world.systemContext.bodies.first { $0.id == pid }?.canLand ?? false
            return .planet(spobID: pid, name: pv.name, govt: galaxy?.game.govt(pv.government), landable: landable)
        }
        return nil
    }

    enum AssistanceTier { case ally, neutral, wary, unavailable }

    func assistanceTier(entityID: Int) -> AssistanceTier {
        guard let ship = world.ship(id: entityID), ship.isAlive, !ship.disabled,
              world.diplomacy?.isHostileToPlayer(ship.government) != true,
              let govt = galaxy?.game.govt(ship.government), !govt.nonTalkative,
              let brain = ship.brain,
              ![.attacking, .fleeing, .departing, .landing, .assisting].contains(brain.state)
        else { return .unavailable }
        if world.diplomacy?.areAllied(ship.government, world.player.government) == true { return .ally }
        let record = world.diplomacy?.reputationHere ?? 0
        return record < 0 ? .wary : .neutral
    }

    func requestAssistance(entityID: Int) {
        world.ship(id: entityID)?.brain?.beginAssisting()
    }

    private func selectShip(_ id: Int) {
        let locked = world.selectTarget(id: id)
        debug?.selection = locked.map { .ship(id: $0.entityID, name: $0.name) }
        Log.input.debug("selectShip(\(id, privacy: .public)) -> selectTarget returned \(locked?.entityID.description ?? "nil", privacy: .public), player.currentTargetID now \(self.world.player.currentTargetID?.description ?? "nil", privacy: .public)")
    }

    private func selectPlanet(_ id: Int) {
        selectedPlanetID = id
        debug?.selection = .spob(id: id, name: planetVisuals.first { $0.id == id }?.name ?? "")
    }

    @discardableResult
    func selectNearestLandableIfNoneSelected() -> Int? {
        guard selectedPlanetID == nil else { return selectedPlanetID }
        guard let id = nearestTravelStellarID() else { return nil }
        selectPlanet(id)
        return id
    }

    /// 0x00462db0 (UI-06): first 16 nav slots, not destroyed, Flags 0x0001, gates only within 500 px.
    private func nearestTravelStellarID() -> Int? {
        if forgivingLanding { return nearestLandableID }
        guard let world, let game = galaxy?.game, let sys = game.system(systemID) else { return nearestLandableID }
        let slots: [PlayerLanding.TravelSlot] = sys.spobs.prefix(16).compactMap { id in
            guard let spob = game.spob(id),
                  let body = world.systemContext.bodies.first(where: { $0.id == id }) else { return nil }
            return PlayerLanding.TravelSlot(id: id, position: body.position, canLand: spob.canLand, isGate: spob.isGate,
                                            available: destroyedStellarIDs.contains(id) == spob.landsOnlyWhenDestroyed)
        }
        return PlayerLanding.nearestTravelStellar(from: world.player.position, slots: slots)
    }

    private var nearestFirstTargeting: Bool { settings.enhancements.nearestFirstTargeting }

    /// 0x00462850: no range limit (enhancement: 3000 px).
    func selectNearestTarget() {
        let was = world.player.currentTargetID
        let found = nearestFirstTargeting ? world.selectNearestTarget(hostileOnly: false)
                                          : world.selectNearestEngaged()
        beepForNearestTarget(found, was: was)
    }

    /// 0x0044b120: snd 152 new, 153 none, silent if unchanged.
    private func beepForNearestTarget(_ found: Ship?, was: Int?) {
        if found == nil { audio?.play(.beep4) }
        else if found?.entityID != was { audio?.play(.beep3) }
    }

    /// 0x00462bd0: no range limit.
    func selectNearestHostile() {
        let was = world.player.currentTargetID
        let found = nearestFirstTargeting ? world.selectNearestTarget(hostileOnly: true)
                                          : world.selectNearestHostileThreat()
        beepForNearestTarget(found, was: was)
    }

    func requestEject() { world?.requestEject() }

    private func adoptPlayerHull() {
        guard let game = galaxy?.game, let p = world?.player else { return }
        let id = p.shipTypeID
        rotationTextures = game.shipSprite(id).map { SpriteTextures.allFrames(from: $0) } ?? []
        engineGlowTextures = game.engineGlowSprite(id).map { SpriteTextures.allFrames(from: $0) } ?? []
        // The original skips these layers at ship build (0x004b4ee0).
        lightTextures = !settings.runningLights ? [] : game.lightSprite(id).map { SpriteTextures.allFrames(from: $0) } ?? []
        weaponGlowTextures = !settings.weaponEffects ? [] : game.weaponGlowSprite(id).map { SpriteTextures.allFrames(from: $0) } ?? []
        altTextures = game.altSprite(id).map { SpriteTextures.allFrames(from: $0) } ?? []
        shieldTextures = game.shieldSprite(id).map { SpriteTextures.rotationFrames(from: $0) }
            ?? game.shan(id).flatMap { HDGraphics.shared.shieldFrames(baseSpriteID: $0.baseSpriteID) } ?? []
        hullAnim = game.shan(id).map(HullAnim.init) ?? HullAnim()
        lastPlayerShield = -1
        playerBank = BankTracker()
        shipNode?.removeFromParent()
        buildShip()
        shipNode.position = CGPoint(x: p.position.x, y: p.position.y)
        hud?.shipName = game.ship(id)?.displayName ?? ""
    }

    func togglePlayerCloak() {
        // Refusal is snd 153 (0x0044b120); the original prints nothing for cloak toggles.
        if !world.player.hasCloak { audio?.play(.beep4) }
        world.togglePlayerCloak()
    }

    func recallPlayerFighters() {
        guard !world.player.fighterBays.isEmpty else { return }
        world.playerRecallFighters()
    }

    /// UI-07: arrival order, no wrap, clears past the last; no range limit.
    func cycleTarget(reverse: Bool = false, squad: Bool = false) {
        guard nearestFirstTargeting else {
            let next = world.cyclePlayerTarget(forward: !reverse, squad: squad)
            debug?.selection = next.map { .ship(id: $0.entityID, name: $0.name) }
            audio?.play(.beep3)   // the cycle sounds snd 152 whatever it lands on (0x0044b120)
            return
        }
        audio?.play(.beep3)   // 0x0044b120
        let candidates = world.nearestFirstCycleCandidates()
        guard !candidates.isEmpty else { return }
        let currentIdx = candidates.firstIndex { $0 == world.player.currentTargetID }
        let step = reverse ? -1 : 1
        let next = ((currentIdx.map { $0 + step } ?? 0) % candidates.count + candidates.count) % candidates.count
        selectShip(candidates[next])
    }

    func clearTarget() {
        world.clearPlayerTarget()
        selectedPlanetID = nil
        debug?.selection = nil
    }

    func clearTravelSelection() { selectedPlanetID = nil }
    func clearShipTarget() {
        if world.player.currentTargetID != nil { audio?.play(.beep1) }   // Alt-N: 0x0044b120, snd 150
        world.clearPlayerTarget()
    }

    func selectNavStellar(index: Int) {
        guard let ids = galaxy?.game.system(systemID)?.spobs,
              index < ids.count, planetVisuals.contains(where: { $0.id == ids[index] }) else { return }
        audio?.play(.beep1)   // 0x0044b120: a nav stellar picked in this system, snd 150
        selectPlanet(ids[index])
    }

    @discardableResult
    func cycleSecondaryWeapon(forward: Bool) -> String? {
        guard let player = world?.player, !player.secondaryWeaponIDs.isEmpty else { return nil }
        player.cycleSecondary(forward: forward)
        if let mount = player.effectiveSecondaryMount {
            hud?.weaponName = mount.spec.name.novaDisplayName
            hud?.weaponAmmo = mount.ammo
            return mount.spec.name.novaDisplayName
        }
        return nil
    }


    struct EscortInfo: Identifiable {
        let id: Int
        /// nil for untracked escorts and all fighters.
        let recordID: Int?
        let name: String
        let shipType: Int
        let shieldFraction: Double
        let armorFraction: Double
        /// Gate fighter actions on this, not on nil `recordID`.
        let isFighter: Bool
    }

    func escortRoster() -> [EscortInfo] {
        (world?.playerEscorts ?? []).map {
            EscortInfo(id: $0.entityID, recordID: $0.escortRecordID, name: $0.name,
                       shipType: $0.shipTypeID,
                       shieldFraction: $0.shieldFraction, armorFraction: $0.armorFraction,
                       isFighter: $0.carrierID != nil)
        }
    }

    func isPlayerEscort(_ entityID: Int) -> Bool {
        world?.playerEscorts.contains { $0.entityID == entityID } ?? false
    }

    var debugTargetState: (id: Int?, resolves: Bool) {
        let id = world?.player.currentTargetID
        return (id, id.flatMap { world?.ship(id: $0) } != nil)
    }

    var escortOrder: EscortOrder? { world?.playerEscortOrder }

    func commandEscorts(_ order: EscortOrder) { world?.setPlayerEscortOrder(order) }
    func commandEscortGroup(category: Int?, command: Int) {
        guard let world else { return }
        world.lastEscortOrderChanged =
            world.originalAI.commandPlayerEscortGroup(category: category, command: command, world: world) != nil
    }


    /// Lets a destroyed escort be removed from the save after its `Ship` is gone.
    private var escortRecordByEntity: [Int: Int] = [:]

    var onEscortLost: ((Int) -> Void)?

    /// AI-38: the record stays until repaired, destroyed or left behind.
    var onEscortDisabled: ((Int, Int, Bool) -> Void)?
    var onEscortAbandoned: ((Int, Bool) -> Void)?
    var onEscortRepairedCargo: (([Int: Int]) -> Void)?
    private var droppedEscortRecords: Set<Int> = []

    func setEscortCargo(entityID: Int, cargo: [Int: Int]) {
        world?.ship(id: entityID)?.cargo = cargo
    }

    func tagEscort(entityID: Int, recordID: Int) {
        world?.ship(id: entityID)?.escortRecordID = recordID
        escortRecordByEntity[entityID] = recordID
    }

    /// AI-38: 0x0041af90 resets without refilling; only launch or shipyard refills.
    private struct CarriedEscort {
        let shield: Double, armor: Double, fuel: Double
        let ammo: [Int]
        let docked: [Int]
    }
    private var carriedEscorts: [Int: CarriedEscort] = [:]
    private var escortsArriveByJump = false

    private func carryEscortsThroughJump() {
        carriedEscorts = [:]
        for ship in world.npcs {
            guard let recordID = escortRecordByEntity[ship.entityID],
                  droppedEscortRecords.contains(recordID) else { continue }
            escortRecordByEntity[ship.entityID] = nil
            droppedEscortRecords.remove(recordID)
            onEscortAbandoned?(recordID, false)
        }
        for ship in world.npcs where ship.isAlive && ship.brain?.leaderID == World.playerEntityID {
            guard let recordID = escortRecordByEntity[ship.entityID] else { continue }
            if ship.disabled {
                escortRecordByEntity[ship.entityID] = nil
                onEscortLost?(recordID)
                continue
            }
            carriedEscorts[recordID] = CarriedEscort(shield: ship.shield, armor: ship.armor, fuel: ship.fuel,
                                                     ammo: ship.weapons.map(\.ammo),
                                                     docked: ship.fighterBays.map(\.docked))
        }
        escortsArriveByJump = true
    }

    /// Appears on station, no warp-in; after a jump (AI-38) drops in behind its slot with its carried state.
    @discardableResult
    func spawnRosterEscort(shipType: Int, recordID: Int) -> Bool {
        guard let galaxy, world != nil else { return false }
        let player = world.player
        // The slot `recruitEscort` will assign; needed before the ship exists.
        let slot = world.playerEscorts.count
        let heading = AIBrain.wingHeading(for: player)
        guard let ship = galaxy.makeLoadedShip(shipType, government: independentGovt,
                                               at: player.position, angle: heading,
                                               skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng)) else { return false }
        ship.position = AIBrain.formationStation(leaderPosition: player.position, leaderRadius: player.radius,
                                                 heading: heading, slot: slot, escortRadius: ship.radius)
        ship.angle = heading
        ship.velocity = player.velocity
        if escortsArriveByJump {
            // AI-38: ~892 px behind the slot, 50 px/tick.
            ship.angle = player.angle
            if lastArrivalGateID == nil {
                ship.position += Vec2.heading(ship.angle + .pi) * OriginalSpawnRules.escortJumpLag
            }
            if let carried = carriedEscorts[recordID] {
                ship.shield = min(ship.maxShield, carried.shield)
                ship.armor = min(ship.maxArmor, carried.armor)
                ship.fuel = min(ship.maxFuel, carried.fuel)
                if carried.ammo.count == ship.weapons.count {
                    for (mount, ammo) in zip(ship.weapons, carried.ammo) { mount.ammo = ammo }
                }
                if carried.docked.count == ship.fighterBays.count {
                    for (bay, docked) in zip(ship.fighterBays, carried.docked) { bay.docked = docked }
                }
            }
            if let gateID = lastArrivalGateID {
                // AI-12: emerges from the same gate after `Rand(20) + 15` ticks.
                world.addEscortEmergingWithPlayer(ship, gateID: gateID)
            } else {
                world.addNPC(ship, arrival: .hyperspace)
            }
        } else {
            // 0x00422400 from a pilot load: `Rand(50) + 50` px at `Rand(360)`, player's heading.
            let bearing = Double(world.rng.range(360)) * .pi / 180
            let dist = Double(world.rng.range(50) + 50)
            ship.position = player.position + Vec2.heading(bearing) * dist
            ship.angle = player.angle
            world.addNPC(ship, arrival: .populate)
        }
        world.recruitEscort(ship)
        tagEscort(entityID: ship.entityID, recordID: recordID)
        Log.input.debug("spawnRosterEscort: YOUR escort entityID=\(ship.entityID, privacy: .public) name=\(ship.name, privacy: .public) recordID=\(recordID, privacy: .public)")
        return true
    }

    /// Idempotent by record id; safe on every `syncNav`.
    func respawnEscorts(_ records: [(recordID: Int, shipType: Int)]) {
        guard let world else { return }
        let live = Set(world.playerEscorts.compactMap { $0.escortRecordID })
        for r in records where !live.contains(r.recordID) {
            spawnRosterEscort(shipType: r.shipType, recordID: r.recordID)
        }
        escortsArriveByJump = false
        carriedEscorts = [:]
    }

    func despawnEscort(recordID: Int) {
        guard let world else { return }
        for ship in world.playerEscorts where ship.escortRecordID == recordID {
            ship.brain?.leaderID = nil
            world.removeShip(entityID: ship.entityID)
            escortRecordByEntity[ship.entityID] = nil
        }
    }

    func liveEscort(recordID: Int) -> Ship? {
        world?.playerEscorts.first { $0.escortRecordID == recordID }
    }

    /// 0x0041f330 (UI-13): `clamp(trunc(total/5), 1, 12)` pods; freighter escorts (InherentAI < 3) drop `ordinaryTotal × holds / fleetCapacity`.
    func spawnJettisonPods(total: Int, ordinaryTotal: Int, fleetCapacity: Int) {
        guard let world, let galaxy else { return }
        func pods(_ tons: Double) -> Int { tons > 0 ? min(12, max(1, Int(tons / 5))) : 0 }
        world.spawnJettisonedPods(from: world.player, count: pods(Double(total)))
        guard fleetCapacity > 0 else { return }
        for escort in world.playerEscorts where escort.missionID == nil && escort.escortRecordID != nil {
            guard let hull = galaxy.game.ship(escort.shipTypeID), hull.inherentAI < 3 else { continue }
            let share = Double(ordinaryTotal) * Double(hull.cargoSpace) / Double(fleetCapacity)
            world.spawnJettisonedPods(from: escort, count: pods(share))
        }
    }

    /// EC-20 / EC-22.
    func disabledEscortRecordIDs() -> Set<Int> {
        Set(world?.playerEscorts.filter(\.disabled).compactMap(\.escortRecordID) ?? [])
    }

    /// 0x004853a0: stays in system as an ordinary NPC.
    func releaseEscort(recordID: Int) {
        guard let world, let galaxy else { return }
        for ship in world.playerEscorts where ship.escortRecordID == recordID {
            escortRecordByEntity[ship.entityID] = nil
            ship.escortRecordID = nil
            let inherent = galaxy.game.ship(ship.shipTypeID)?.inherentAI ?? 0
            world.releaseFromPlayerCommand(ship, aiType: AIType(raw: inherent))
        }
    }

    /// Also call right after boarding: the paused sheet would lose the queued mission event.
    private func processWorldEvents(listener scenePos: CGPoint) {
        guard let world else { return }
        for event in world.drainEvents() {
            switch event {
            case let .debrisPuffSound(at):
                audio?.play(372, at: CGPoint(x: at.x, y: at.y), listener: scenePos)
            case let .areaBlast(at, blastRadius):
                spawnAreaBlast(at: CGPoint(x: at.x, y: at.y), blastRadius: blastRadius)
            case let .playerCloakChanged(engaging):
                // 0x004680d0 / 0x00468190: priority 8, player only.
                audio?.playSound(engaging ? 381 : 380, priority: OriginalAudio.Priority.airlock)
            case let .combatChatter(soundID):
                let length = audio?.playChatter(soundID) ?? 0
                if length > 0 {
                    run(.sequence([.wait(forDuration: length),
                                   .run { [weak self] in self?.world?.combatChatterPlaying = false }]))
                } else {
                    world.combatChatterPlaying = false
                }
            case let .weaponFired(shooterID, at, _, soundID, weaponID):
                if let soundID {
                    audio?.playWeaponFire(soundID: soundID, weaponID: weaponID, isPlayer: shooterID == 0,
                                          at: CGPoint(x: at.x, y: at.y), listener: scenePos)
                }
                // Only `Flags2` 0x0200 weapons flash the overlay. Player is entityID 0.
                if weaponUsesShipSprite(weaponID) {
                    if shooterID == 0 {
                        if weaponGlowNode != nil { weaponGlowFlare = 1 }
                    } else if let node = npcNodes[shooterID], node.weaponGlow != nil {
                        node.weaponGlowFlare = 1
                    }
                }
            case let .beam(shooterID, _, from, _, _, soundID, weaponID):
                // Pulse-beam fire sound only; `loopSound` beams use `.beamLoopStart`/`.beamLoopStop`.
                if let soundID {
                    audio?.playWeaponFire(soundID: soundID, weaponID: weaponID, isPlayer: shooterID == 0,
                                          at: CGPoint(x: from.x, y: from.y), listener: scenePos)
                }
                // Beams never emit `.weaponFired`, so flash the weapon glow here too.
                if weaponUsesShipSprite(weaponID) {
                    if shooterID == 0 {
                        if weaponGlowNode != nil { weaponGlowFlare = 1 }
                    } else if let node = npcNodes[shooterID], node.weaponGlow != nil {
                        node.weaponGlowFlare = 1
                    }
                }
            case .beamLoopStart, .beamLoopStop:
                // wëap Flags 0x0010: retrigger only when the snd has ended.
                break
            case let .explosion(at, radius, soundID, boomID):
                spawnExplosion(at: CGPoint(x: at.x, y: at.y), radius: CGFloat(radius), boomID: boomID)
                if let soundID { audio?.play(soundID, at: CGPoint(x: at.x, y: at.y), listener: scenePos) }
                addShake(at: CGPoint(x: at.x, y: at.y), radius: CGFloat(radius))
            case let .shieldHit(at, weaponID):
                spawnHitSpray(at: CGPoint(x: at.x, y: at.y), weaponID: weaponID, onShield: true)
            case let .armorHit(at, weaponID):
                spawnHitSpray(at: CGPoint(x: at.x, y: at.y), weaponID: weaponID, onShield: false)
            case let .asteroidDebris(at, color, count):
                spawnParticles(at: CGPoint(x: at.x, y: at.y), count: min(count, 20),
                               color: SKColor(red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                                              blue: CGFloat(color.b) / 255, alpha: 1),
                               speed: 70, life: 0.7, size: 4, additive: false, grow: false, drag: 2.0)
            case let .asteroidMined(cargoType, quantity, _):
                _ = onAsteroidMined?(cargoType, quantity)
            case .targetAcquired:
                // The original has no click-to-target; target keys beep on their own.
                Haptics.play(.selection)
            case let .shipArrived(entityID, _, fromHyperspace):
                if fromHyperspace { pendingEntrance[entityID] = .warpIn }
            case let .shipLaunched(entityID, _):
                pendingEntrance[entityID] = .launch
            case .shipEmergedFromGate:
                break
            case let .shipDeparted(entityID, at, heading):
                warpOutNode(id: entityID, at: CGPoint(x: at.x, y: at.y), heading: heading)
            case let .shipDepartedViaGate(entityID, _, _):
                detachNPCNode(entityID)?.removeFromParent()
            case let .shipLanded(entityID, spobID, at):
                landNode(id: entityID, spobID: spobID, at: CGPoint(x: at.x, y: at.y))
                if entityID == 0 { audio?.play(.docking); Haptics.play(.medium) }
            case let .shipDisabled(entityID, at):
                spawnDisableFlash(at: CGPoint(x: at.x, y: at.y))
                if entityID == 0 {
                    // STR# 2002 #287; snd 151 (0x004192d0).
                    if let line = galaxy?.game.stringList(2002)?.string(at: 287) { hud?.post(line) }
                    audio?.play(.beep2)   // Ship_ApplyDamageToShip 0x004192d0, snd 151
                    onPlayerDisabled?()
                }
            case let .escortLeftWingDisabled(entityID, freighter):
                if let recordID = escortRecordByEntity[entityID] {
                    droppedEscortRecords.insert(recordID)
                    onEscortDisabled?(recordID, entityID, freighter)
                }
            case let .escortRejoined(entityID, fighter):
                if let recordID = escortRecordByEntity[entityID] { droppedEscortRecords.remove(recordID) }
                if let line = galaxy?.game.stringList(2002)?.string(at: fighter ? 128 : 127) { hud?.post(line) }
                audio?.play(.beep5)   // Player_HandleBoardTargetCommand 0x0045a3d0, snd 154
            case let .fighterRecoveredToBay(entityID, captured):
                if let recordID = escortRecordByEntity[entityID] {
                    escortRecordByEntity[entityID] = nil
                    droppedEscortRecords.remove(recordID)
                    onEscortAbandoned?(recordID, false)
                }
                if let line = galaxy?.game.stringList(2002)?.string(at: captured ? 129 : 128) { hud?.post(line) }
                audio?.play(.beep5)   // Player_HandleBoardTargetCommand 0x0045a3d0, snd 154
            case let .repairSystemEngaged(entityID):
                // STR# 2002 #37 (OS-07).
                if entityID == 0, let line = galaxy?.game.stringList(2002)?.string(at: 37) {
                    hud?.post(line)
                    audio?.play(.beep5)   // Ship_HandlePlayerShip 0x0044b120, snd 154
                }
            case let .shipDying(entityID, at, boomID):
                beginNPCDeathSequence(entityID: entityID, at: CGPoint(x: at.x, y: at.y), boomID: boomID)
            case let .shipBoarded(entityID, _):
                if entityID == 0 { onPlayerBoarded?() }
            case let .playerBoarded(boarderID, ratio):
                onPlayerBoardedBy?(boarderID, ratio)
            case let .shipCapturedByNPC(entityID, _, stolenLine):
                if let recordID = escortRecordByEntity[entityID] {
                    escortRecordByEntity[entityID] = nil
                    if droppedEscortRecords.remove(recordID) != nil { onEscortAbandoned?(recordID, false) }
                    else { onEscortLost?(recordID) }
                }
                if let stolenLine, let list = galaxy?.game.stringList(2002),
                   let what = list.string(at: stolenLine), let tail = list.string(at: 374) {
                    hud?.post(what + " " + tail)
                    audio?.play(.beep2)   // Boarding_BoardShipAndTransferCargo 0x00412550, snd 151
                }
            case let .reinforcementsCalled(systemID, days):
                onReinforcementsCalled?(systemID, days)
            case let .missionAuxShipsArrived(missionID, count):
                onMissionAuxShipsArrived?(missionID, count)
            case let .shipScanned(scannerID, targetID, _):
                // The original prints nothing at scan start: the taunt is the AI's (0x00403de0), the result the host's (0x00401800).
                if targetID == 0 {
                    if let scanner = world.ship(id: scannerID), scanner.government >= 0, let game = galaxy?.game {
                        onPlayerScanned?(scanner.government, world.broadcastLabel(of: scanner, game: game))
                    }
                }
            case let .assistanceDelivered(entityID, refuel):
                // STR# 2002 #384 (0x00408150) or #3 (0x00405590).
                if let game = galaxy?.game, let helper = world.ship(id: entityID) {
                    let text = OriginalText(game: game)
                    let shipClass = game.ship(helper.shipTypeID)?.name ?? helper.name
                    let name = world.playerShipName.isEmpty ? world.pilotName : world.playerShipName
                    hud?.post(refuel ? text.fuelTransferComplete(shipClass: shipClass, pilot: name)
                                     : text.repairsComplete(shipClass: shipClass, pilot: name))
                }
                audio?.play(.beep2)   // 0x00408150 / 0x00405590, snd 151
                audio?.play(.docking)
            case let .personGrudge(pid):
                persGrudges.insert(pid)
                onPersGrudge?(pid)
            case let .personDefeated(pid):
                onPersDefeated?(pid)
            case .playerDying:
                // STR# 2002 #288; the player may still eject (OS-02).
                audio?.stopAllLoops()
                if let line = galaxy?.game.stringList(2002)?.string(at: 288) { hud?.post(line) }
                audio?.play(.beep2)   // Ship_ApplyDamageToShip 0x004192d0, snd 151
                beginPlayerDeathSequence()
                onPlayerDying?()
            case let .playerEjected(previous, newClass, intoPod, _):
                adoptPlayerHull()
                // Nothing for a pod; a bay fighter shows #52 (0x0044aa70).
                if !intoPod, let line = galaxy?.game.stringList(2002)?.string(at: 52) {
                    hud?.post("\(line) \(galaxy?.game.ship(newClass)?.displayName ?? "").", rawCalls: 0x200)
                }
                onPlayerEjected?(previous, newClass, intoPod)
            case .escapePodRespawn:
                onEscapePodRespawn?()
            case .playerDestroyed:
                audio?.stopAllLoops()
                // #288 was already posted at `.playerDying` (0x004192d0).
                hud?.landPrompt = ""
                hud?.landName = ""
                hud?.landReady = false
                beginPlayerDeathSequence()
                onPlayerDestroyed?()
            case let .missionShipGoalReached(missionID, _, goal, byPlayer):
                onMissionShipGoalReached?(missionID, goal, byPlayer)
            case let .missionShipLost(missionID, goal):
                onMissionShipLost?(missionID, goal)
            case let .overlayMessage(text, frames):
                hud?.post(text, rawCalls: frames)
            case let .interfaceBeep(soundID):
                if let beep = GameAudio.GameEvent.beep(soundID: soundID) { audio?.play(beep) }
            case let .stellarDefendersLaunched(spobID, count, remaining):
                onStellarDefendersLaunched?(spobID, count, remaining)
            case let .stellarDominated(spobID):
                onStellarDominated?(spobID)
            case let .stellarDestroyed(spobID, at, boomID, sparks):
                let point = CGPoint(x: at.x, y: at.y)
                let radius = CGFloat(world.systemContext.bodies.first { $0.id == spobID }?.radius ?? 64)
                spawnExplosion(at: point, radius: max(48, radius), boomID: boomID)
                if let sound = boomID.flatMap({ galaxy?.game.boom($0)?.soundID }) {
                    audio?.play(sound, at: point, listener: scenePos)
                }
                addShake(at: point, radius: max(48, radius))
                // `Explosion` 1000-1063 adds sparks.
                if sparks {
                    spawnParticles(at: point, count: 90, color: SKColor(red: 1.0, green: 0.78, blue: 0.47, alpha: 1),
                                   speed: 260, life: 1.1, size: 3, additive: true, grow: false)
                }
                onStellarDestroyed?(spobID)
            case let .shipDestroyed(entityID, _, _):
                if let recordID = escortRecordByEntity[entityID] {
                    escortRecordByEntity[entityID] = nil
                    if droppedEscortRecords.remove(recordID) != nil { onEscortAbandoned?(recordID, true) }
                    else { onEscortLost?(recordID) }
                }
                npcDeathSequenceStarted.remove(entityID)
            default:
                break
            }
        }
    }


    private let boardingRange: Double = 280

    func attemptBoard() -> World.BoardingManifest? {
        guard let w = world, w.player.isAlive else { return nil }
        let pos = w.player.position
        func boardable(_ s: Ship) -> Bool {
            s.isAlive && s.disabled && s !== w.player && (s.position - pos).length <= boardingRange
        }
        // Drain once so resuming can't count the event twice.
        func board(_ ship: Ship) -> World.BoardingManifest? {
            if let mission = ship.missionID, let boarding = missionBoarding?(mission),
               w.boardMissionShip(shipID: ship.entityID, as: boarding) {
                processWorldEvents(listener: renderPoint(w.player))
                return nil
            }
            guard let manifest = w.board(shipID: ship.entityID) else { return nil }
            // AI-38 / AI-41: no plunder window (0x0045a3d0).
            if let recovery = w.recoverOnBoarding(shipID: ship.entityID) {
                if case let .escortRepaired(cargo) = recovery, !cargo.isEmpty { onEscortRepairedCargo?(cargo) }
                processWorldEvents(listener: renderPoint(w.player))
                return nil
            }
            processWorldEvents(listener: renderPoint(w.player))
            return manifest
        }
        if let tid = w.player.currentTargetID, let s = w.ship(id: tid), boardable(s) {
            return board(s)
        }
        let nearest = w.npcs.filter(boardable)
            .min { ($0.position - pos).length < ($1.position - pos).length }
        // snd 153 (0x0045a3d0).
        guard let hulk = nearest else { audio?.play(.beep4); return nil }
        world?.selectTarget(id: hulk.entityID)   // lock it so the plunder targets it
        return board(hulk)
    }

    func boardManifest(_ id: Int) -> World.BoardingManifest? { world?.boardingManifest(for: id) }

    /// Read before the swap deactivates the hull (0x00423fa0).
    func capturedHullState(_ id: Int) -> (position: Vec2, velocity: Vec2, angle: Double, cargo: [Int: Int])? {
        guard let s = world?.ship(id: id) else { return nil }
        return (s.position, s.velocity, s.angle, s.cargo)
    }

    func personID(forEntity id: Int) -> Int? { world?.ship(id: id)?.personID }
    func isEntityDisabled(_ id: Int) -> Bool { world?.ship(id: id)?.disabled ?? false }
    /// `pêrs.HailQuote` flag 0x0010.
    func isEntityAttackingPlayer(_ id: Int) -> Bool {
        guard let brain = world?.ship(id: id)?.brain else { return false }
        return brain.state == .attacking && brain.targetID == World.playerEntityID
    }
    /// `pêrs.Flags` 0x0800. AI-39: returns the replacement's hull, or nil.
    @discardableResult
    func replacePersWithMissionShip(personID: Int, mission: MissionRes, name: String, subtitle: String) -> Int? {
        guard let world, let ship = world.npcs.first(where: { $0.personID == personID }) else { return nil }
        guard let id = world.replaceWithMissionShip(entityID: ship.entityID, missionID: mission.id,
                                                    dudeID: mission.shipDude,
                                                    goal: mission.shipGoal, behavior: mission.shipBehaviorMode,
                                                    name: name, subtitle: subtitle) else { return nil }
        return world.ship(id: id)?.shipTypeID
    }

    func sendPersonDeparting(personID: Int) {
        world?.npcs.first { $0.personID == personID }?.brain?.state = .departing
    }
    func addLiveGrudge(_ personID: Int) { world?.playerPersGrudges.insert(personID) }

    /// Runs before initial population, so gating, Strict Play, rating and population scale apply to the first fill.
    private func configureNewWorld(_ w: World, settings: GameSettings) {
        w.spawner?.model = settings.systemAliveness.spawnModel
        w.spawner?.populationScale = settings.systemAliveness.populationScale
        w.enhancements = settings.enhancements
        w.shipAnimations = settings.shipAnimations   // folding hulls need the extra sprite sets
        w.strictPlay = strictPlay
        w.playerCombatRating = playerCombatRatingProvider?() ?? 0
        w.playerPersGrudges = persGrudges
        if let e = persSpawnEligible { w.persSpawnEligible = e }
        if let e = shipSpawnEligible { w.shipSpawnEligible = e }
        if let e = missionBoardStandsDown { w.missionBoardStandsDown = e }
        if let e = missionBoardTransfersFuel { w.missionBoardTransfersFuel = e }
        if let room = playerHoldHasRoom { w.playerHoldHasRoom = room }
        if let left = stellarStrengthLeft { w.stellarArmor = left() }
    }

    func syncPersStateToWorld() {
        world?.playerPersGrudges = persGrudges
        if let e = persSpawnEligible { world?.persSpawnEligible = e }
        if let e = shipSpawnEligible { world?.shipSpawnEligible = e }
        if let e = missionBoardStandsDown { world?.missionBoardStandsDown = e }
        if let e = missionBoardTransfersFuel { world?.missionBoardTransfersFuel = e }
    }

    func plunderCredits(_ id: Int) -> Int { world?.takePlunderCredits(from: id) ?? 0 }

    func plunderCargo(_ id: Int, room: Int) -> [(commodity: Int, tons: Int)] {
        world?.takePlunderCargo(from: id, room: room) ?? []
    }
    func boardingManifest(_ id: Int) -> World.BoardingManifest? { world?.boardingManifest(for: id) }

    func plunderOutfits(_ id: Int) -> [Int] { world?.takePlunderOutfits(from: id) ?? [] }

    func fuelAboard(_ id: Int) -> Double { world?.fuelAboard(id) ?? 0 }
    func plunderFuel(_ id: Int) -> Double { world?.takePlunderFuel(from: id) ?? 0 }
    func ammoAboard(_ id: Int, freeMass: Int = .max) -> Int { world?.ammoAboard(id, freeMass: freeMass) ?? 0 }
    func plunderAmmo(_ id: Int, freeMass: Int = .max) -> Int { world?.takePlunderAmmo(from: id, freeMass: freeMass) ?? 0 }
    /// Call before `plunderAmmo`.
    func plunderAmmoOutfit(_ id: Int) -> OutfRes? { world?.ammoPlunderOutfit(of: id) }

    /// Doesn't commit; follow with `recruitCapturedEscort` or a flagship swap.
    func attemptCapture(_ id: Int) -> (entityID: Int, shipType: Int, name: String)? {
        guard let world, let cap = world.attemptCapture(shipID: id, roll: world.rng.range(100)) else { return nil }
        return (id, cap.shipTypeID, cap.name)
    }

    /// One in ten (0x00482940).
    func rollCaptureScuttle() -> Bool { world.rng.range(10) == 0 }

    func escortRecordID(forEntity id: Int) -> Int? { world?.ship(id: id)?.escortRecordID }

    func rollCaptureNameDigits() -> String { (0..<3).map { _ in String(world.rng.range(9) + 1) }.joined() }

    var playerHullCrew: Int { world.player.crew }

    func recruitCapturedEscort(_ id: Int) { world?.recruitCapturedEscort(shipID: id) }

    func finishBoardingWithoutCapture(_ id: Int) { world?.finishBoardingWithoutCapture(shipID: id) }

    func selfDestructHulk(_ id: Int) { world?.selfDestructHulk(id) }

    /// Side-effect free, unlike `selectAt`, so right-click doesn't trigger gate clicks or clearing.
    func entity(at scenePoint: CGPoint) -> DevEntityRef? {
        let p = Vec2(Double(scenePoint.x), Double(scenePoint.y))
        if let ship = pickableShip(at: p) {
            return .ship(id: ship.entityID, name: ship.name)
        }
        if let planet = planetVisuals.filter({ pv in
            let dx = Double(pv.position.x) - p.x, dy = Double(pv.position.y) - p.y
            return (dx * dx + dy * dy).squareRoot() <= Double(pv.radius) + 15
        }).min(by: { a, b in
            let da = Double(a.position.x) - p.x, db = Double(a.position.y) - p.y
            let ea = Double(b.position.x) - p.x, eb = Double(b.position.y) - p.y
            return (da * da + db * db) < (ea * ea + eb * eb)
        }) {
            return .spob(id: planet.id, name: planet.name)
        }
        return nil
    }

    func npc(id: Int) -> Ship? { world?.npcs.first { $0.entityID == id } }

    func debugSelect(_ ref: DevEntityRef) {
        switch ref {
        case let .ship(id, _): selectShip(id)
        case let .spob(id, _): selectPlanet(id)
        }
    }

    /// 0x00438fc7: first targetable ship in slot order; rect grows 16 px per side when under 48 px.
    private func pickableShip(at p: Vec2) -> Ship? {
        world.npcs.first { npc in
            guard npc.isAlive, world.canTarget(npc, by: world.player) else { return false }
            let half = npc.radius * 2 < 48 ? npc.radius + 16 : npc.radius
            let d = npc.position - p
            return abs(d.x) <= half && abs(d.y) <= half
        }
    }

    @discardableResult
    func selectAt(scenePoint: CGPoint) -> Bool {
        let p = Vec2(Double(scenePoint.x), Double(scenePoint.y))
        var nearestShipDist = -1.0
        for npc in world.npcs { nearestShipDist = min(nearestShipDist < 0 ? .greatestFiniteMagnitude : nearestShipDist, (npc.position - p).length) }
        var nearestPlanetDist = -1.0
        for pv in planetVisuals {
            let dx = Double(pv.position.x) - p.x, dy = Double(pv.position.y) - p.y
            let d = (dx * dx + dy * dy).squareRoot()
            nearestPlanetDist = min(nearestPlanetDist < 0 ? .greatestFiniteMagnitude : nearestPlanetDist, d)
        }
        let playerPos = world.player.position
        Log.input.debug("selectAt scenePoint=(\(p.x, privacy: .public),\(p.y, privacy: .public)) playerPos=(\(playerPos.x, privacy: .public),\(playerPos.y, privacy: .public)) nearestShipDist=\(nearestShipDist, privacy: .public) nearestPlanetDist=\(nearestPlanetDist, privacy: .public)")
        let hitTolerance = 24.0
        if let ship = pickableShip(at: p) {
            Log.input.debug("selectAt hit ship entityID=\(ship.entityID, privacy: .public) name=\(ship.name, privacy: .public) dist=\((ship.position - p).length, privacy: .public) radius=\(ship.radius, privacy: .public)")
            selectShip(ship.entityID)
            return true
        }
        if let planet = planetVisuals.filter({ pv in
            let dx = Double(pv.position.x) - p.x, dy = Double(pv.position.y) - p.y
            return (dx * dx + dy * dy).squareRoot() <= Double(pv.radius) + 15
        }).min(by: { a, b in
            let da = Double(a.position.x) - p.x, db = Double(a.position.y) - p.y
            let ea = Double(b.position.x) - p.x, eb = Double(b.position.y) - p.y
            return (da * da + db * db) < (ea * ea + eb * eb)
        }) {
            selectPlanet(planet.id)
            if planet.isGate { handleGateClick(planet.id) }
            return true
        }
        // UI-06.
        if (world.player.position - p).length <= world.player.radius + hitTolerance {
            world.clearPlayerTarget()
            return true
        }
        Log.input.debug("selectAt missed everything (nearestShipDist=\(nearestShipDist, privacy: .public) > its radius+\(hitTolerance, privacy: .public)) — clearing selection")
        selectedPlanetID = nil
        return false
    }


    private enum GateGlowKind { case hypergate, wormhole }

    /// EC-25: paid bribe (timer 0x2ef) waives `MinStatus` on the next Land; within 250 px it ends.
    var bribeWaiverStellar: Int?
    var ladderPassedStellar: Int?

    /// EC-04/EC-05.
    var gateClearance: ((SpobRes) -> Bool)?

    /// No gate-specific rule (EC-04).
    func playerMayUseGate(_ spobID: Int) -> Bool {
        guard let spob = galaxy?.game.spob(spobID) else { return false }
        return gateClearance?(spob) ?? false
    }

    private func handleGateClick(_ spobID: Int) {
        guard let spob = galaxy?.game.spob(spobID) else { return }
        // The original has no status line for a wormhole.
        if spob.isWormhole { return }
        guard spob.isHypergate else { return }
        if playerMayUseGate(spobID) {
            if openGateIDs.insert(spobID).inserted {
                if let node = planetNodeByID[spobID] {
                    setGateGlow(node: node, radius: planetVisuals.first { $0.id == spobID }?.radius ?? 40,
                                kind: .hypergate)
                }
                audio?.play(.hyperspaceCharge)
            }
        } else {
            audio?.play(.beep2)   // landing refused: Stellar_HandleStellarEntryAndExit 0x00457580, snd 151
            // STR# 2002 #81 (0x00457580).
            if let line = galaxy?.game.stringList(2002)?.string(at: 81) { hud?.post(line) }
        }
    }

    func activateGate(_ spobID: Int) {
        guard let spob = galaxy?.game.spob(spobID), spob.isHypergate, openGateIDs.insert(spobID).inserted else { return }
        if let node = planetNodeByID[spobID] {
            setGateGlow(node: node, radius: planetVisuals.first { $0.id == spobID }?.radius ?? 40, kind: .hypergate)
        }
    }

    private func setGateGlow(node: SKNode, radius: CGFloat, kind: GateGlowKind) {
        let glowName = "gateGlow"
        node.childNode(withName: glowName)?.removeFromParent()
        let color: SKColor = kind == .wormhole
            ? SKColor(red: 0.78, green: 0.45, blue: 1.0, alpha: 1)
            : SKColor(red: 0.30, green: 0.85, blue: 0.98, alpha: 1)
        let glow = SKShapeNode(circleOfRadius: max(20, radius) * 1.2)
        glow.name = glowName
        glow.lineWidth = 3
        glow.glowWidth = 7
        glow.strokeColor = color
        glow.fillColor = color.withAlphaComponent(0.12)
        glow.zPosition = -1
        glow.blendMode = .add
        glow.run(.repeatForever(.sequence([
            .fadeAlpha(to: 0.5, duration: 0.7), .fadeAlpha(to: 1.0, duration: 0.7)])))
        node.addChild(glow)
    }

    private func clearGateGlow(_ spobID: Int) {
        planetNodeByID[spobID]?.childNode(withName: "gateGlow")?.removeFromParent()
    }

    private func updateTargetHUD(_ target: Ship?) {
        guard let hud else { return }
        guard let target else {
            hud.targetName = ""; hud.targetShield = 0; hud.targetArmor = 0
            hud.targetHostile = false; hud.targetDisabled = false; hud.targetGovtLabel = ""
            hud.targetSubtitle = ""
            hud.targetShipTypeID = nil
            hud.targetHidesShieldArmorLine = false
            hud.targetCargo = []
            return
        }
        hud.targetName = target.displayName ?? target.name
        hud.targetSubtitle = target.displaySubtitle ?? ""
        hud.targetShipTypeID = target.shipTypeID >= 128 ? target.shipTypeID : nil
        hud.targetShield = target.shieldFraction
        hud.targetArmor = target.maxArmor > 0 ? target.armorFraction : 1
        hud.targetHostile = isEffectivelyHostileToPlayer(target)
        hud.targetDisabled = target.disabled
        hud.targetGovtLabel = galaxy?.game.govt(target.government)?.targetCode ?? ""
        hud.targetHidesShieldArmorLine = galaxy?.game.ship(target.shipTypeID)?
            .hidesShieldArmorOnStatusDisplay ?? false
        // The original's density scanner never reveals target cargo (OS-05).
        hud.targetCargo = []
        updateOriginalTargetText(target)
    }

    private func misc(_ n: Int) -> String { galaxy?.game.stringList(2002)?.string(at: n) ?? "" }

    /// 0x0045f530 (UI-10). Armor is shown with shields down only for shïp Flags 0x0100. "Fighter" is under 100 t.
    private func updateOriginalTargetText(_ target: Ship) {
        guard let hud, let game = galaxy?.game else { return }
        let hull = game.ship(target.shipTypeID)
        let pers = target.personID.flatMap { game.pers($0) }
        if target.displayName == nil, let pers, !pers.name.isEmpty { hud.targetName = pers.name.novaDisplayName }
        if target.displaySubtitle == nil, let hull { hud.targetSubtitle = hull.subtitle }
        let rowHidden = (hull?.hidesShieldArmorOnStatusDisplay ?? false) || (pers?.shieldMod ?? 0) < 0
        hud.targetHidesShieldArmorLine = rowHidden
        if target.disabled {
            let threshold = target.hullFlags & 0x10 != 0 ? 10.0 : 33.333
            let waiting = target.missionShipGoal == .rescue && target.armorFraction * 100 >= threshold
            hud.targetStatusLabel = ""
            hud.targetStatusValue = misc(waiting ? 348 : 347)
        } else if target.shield > 0 {
            hud.targetStatusLabel = misc(13)
            hud.targetStatusValue = "\(Int(target.shieldFraction * 100))%"
        } else if hull?.showArmorOnTargetDisplay == true {
            hud.targetStatusLabel = misc(16)
            hud.targetStatusValue = "\(Int(target.armorFraction * 100))%"
        } else {
            hud.targetStatusLabel = ""
            hud.targetStatusValue = misc((hull?.shield ?? 0) < 1 ? 14 : 15)
        }
        if let code = game.govt(target.government)?.targetCode, !code.isEmpty, !world.isPlayerEscort(target) {
            hud.targetCode = code
        } else if world.isPlayerEscort(target) {
            hud.targetCode = misc((hull?.mass ?? 100) < 100 ? 169 : 168)
        } else {
            hud.targetCode = game.govt(target.government)?.targetCode ?? ""
        }
        hud.noTargetText = misc(349)
    }

    /// 0x0045e400 (UI-10): STR# 2002 #342-345.
    private func updateOriginalNavText() {
        guard let hud else { return }
        hud.noTargetText = misc(349)
        if hud.navJumpArmed, selectedPlanetID == nil, !hud.navNextHopName.isEmpty {
            hud.navTitle = misc(345)
            hud.navName = hud.navNextHopName
            hud.navNameDim = !(isClearOfNoJumpZone && world.player.fuel >= ShipFuel.perJump) && !isJumping
        } else if hud.navHyperspaceMode, selectedPlanetID == nil {
            hud.navTitle = misc(345)
            hud.navName = misc(344)
            hud.navNameDim = false
        } else if let id = selectedPlanetID {
            hud.navTitle = misc(343)
            hud.navName = planetVisuals.first { $0.id == id }?.name ?? misc(344)
            hud.navNameDim = false
        } else {
            hud.navTitle = misc(342)
            hud.navName = ""
            hud.navNameDim = false
        }
    }

    private func updateNavTargetHUD() {
        guard let hud else { return }
        updateOriginalNavText()
        guard let id = selectedPlanetID, let pv = planetVisuals.first(where: { $0.id == id }) else {
            hud.navTargetName = ""; hud.navTargetLandable = false
            return
        }
        hud.navTargetName = pv.name
        hud.navTargetLandable = world.systemContext.bodies.first { $0.id == id }.map(isPlayerLandTarget) ?? false
    }


    private var shakeTime: CGFloat = 0
    private var shakeMag: CGFloat = 0
    private let shakeDuration: CGFloat = 0.3

    private func addShake(at world: CGPoint, radius: CGFloat) {
        guard let player = playerShip else { return }
        let d = hypot(world.x - CGFloat(player.position.x), world.y - CGFloat(player.position.y))
        let falloff = max(0, 1 - d / 900)           // felt within ~900px
        guard falloff > 0 else { return }
        if falloff > 0.35 { Haptics.play(.light) }
        guard settings.enhancements.screenShake, !settings.reduceFlashing else { return }
        shakeMag = min(8, max(shakeMag, (2 + radius * 0.12) * falloff))
        shakeTime = shakeDuration
    }

    private func shakenCameraPosition(_ base: CGPoint, dt: Double) -> CGPoint {
        guard shakeTime > 0 else { return base }
        shakeTime -= CGFloat(dt)
        guard shakeTime > 0 else { shakeMag = 0; return base }
        let m = shakeMag * (shakeTime / shakeDuration)      // ease out
        return CGPoint(x: base.x + .random(in: -m...m), y: base.y + .random(in: -m...m))
    }

    private static let shieldFlareDecay: CGFloat = 0.45
    private static let shieldFlareMaxAlpha: CGFloat = 0.85

    /// Flares only on shield drops. `shieldWas < 0` = no prior sample.
    private static func advanceShieldFlare(_ current: CGFloat, shieldNow: Double,
                                           shieldWas: Double, maxShield: Double,
                                           dt: TimeInterval) -> CGFloat {
        var flare = max(0, current - CGFloat(dt) / shieldFlareDecay)
        if shieldWas >= 0, maxShield > 0 {
            let dropFrac = (shieldWas - shieldNow) / maxShield
            if dropFrac > 0.0001 {
                flare = max(flare, min(1, 0.4 + CGFloat(dropFrac) * 6))
            }
        }
        return flare
    }

    private func applyShieldFlare(_ flare: CGFloat, to node: SKSpriteNode) {
        if flare <= 0.02 { node.isHidden = true; return }
        node.isHidden = false
        node.alpha = flare * Self.shieldFlareMaxAlpha
    }

    private func updateThruster(active: Bool, angle: Double, boosted: Bool = false) {
        guard settings.engineGlow else {
            engineGlowSprite?.isHidden = true
            thruster.isHidden = true
            return
        }
        if let glow = engineGlowSprite {
            glow.isHidden = !active
            if active {
                let targetAlpha: CGFloat = settings.reduceFlashing ? (boosted ? 0.95 : 0.75)
                    : (boosted ? .random(in: 0.85...1.0) : .random(in: 0.6...0.85))
                thrusterAlpha = thrusterAlpha * 0.85 + targetAlpha * 0.15
                glow.alpha = thrusterAlpha
            }
            thruster.isHidden = true
            return
        }
        // The original draws no plume when a hull has no glow art (Classic).
        thruster.isHidden = !active || !settings.modernHUD
        guard active, settings.modernHUD else { return }
        let back = -angle
        let tail = CGPoint(x: sin(angle) * -shipRadius * 0.7, y: cos(angle) * -shipRadius * 0.7)
        thruster.position = tail
        thruster.zRotation = CGFloat(back)
        let boostMul: CGFloat = boosted ? 1.5 : 1.0
        thrusterFlameScale = thrusterFlameScale * 0.85 + CGFloat.random(in: 0.85...1.15) * 0.15
        thruster.setScale(boostMul * thrusterFlameScale)
        let targetAlpha: CGFloat = boosted ? .random(in: 0.9...1.0) : .random(in: 0.75...1.0)
        thrusterAlpha = thrusterAlpha * 0.85 + targetAlpha * 0.15
        thruster.alpha = thrusterAlpha
    }

    /// 32 debris-puff slots (0x0043b170), fading over the last 32 ticks.
    private func syncDebrisPuffs() {
        if debrisPodFrames == nil {
            debrisPodFrames = galaxy?.game.shipSprite(Ship.escapePodShipID).map { SpriteTextures.allFrames(from: $0) } ?? []
        }
        let frames = debrisPodFrames ?? []
        while debrisPuffNodes.count < world.debrisPuffs.count {
            let node = SKSpriteNode(texture: frames.first ?? projectileTexture)
            node.zPosition = 13
            effectsLayer.addChild(node)
            debrisPuffNodes.append(node)
        }
        for (node, puff) in zip(debrisPuffNodes, world.debrisPuffs) {
            guard puff.life > 0 else { node.isHidden = true; continue }
            node.isHidden = false
            node.position = CGPoint(x: puff.position.x, y: puff.position.y)
            node.alpha = CGFloat(puff.opacity)
            // Sprite_SetCurrentFrame: frame follows velocity bearing.
            if !frames.isEmpty {
                let bearing = OriginalMath.bearingRadians(of: puff.velocity) * 180 / .pi
                node.texture = frames[max(0, min(frames.count - 1, Int(Double(frames.count) * bearing / 360)))]
            }
        }
    }

    private static let boltColor = SKColor(red: 1.0, green: 0.85, blue: 0.4, alpha: 1)

    /// SKNode setters dirty the node even for equal values, so write only on change.
    private func syncProjectiles() {
        let shots = world.projectiles
        while projectileNodes.count < shots.count {
            let dot = SKSpriteNode(texture: projectileTexture)
            projectileLayer.addChild(dot)
            projectileNodes.append(dot)
        }
        let shown = min(projectileVisibleCount, projectileNodes.count)
        if shown > shots.count {
            for i in shots.count..<shown { projectileNodes[i].isHidden = true }
        }
        projectileVisibleCount = shots.count
        for i in 0..<shots.count {
            let node = projectileNodes[i]
            let s = shots[i]
            node.position = renderLerp(s.renderPrevPosition, s.position)
            if node.isHidden { node.isHidden = false }

            let frames = s.graphicSpinID.map { weaponGraphicTextures($0) } ?? []
            if !frames.isEmpty {
                // 16+ frames without spin = rotation sheet. Frames come from the engine so sprite matches collision (WP-17).
                let asRotation = frames.count >= 16 && !s.spinShots
                let texture = asRotation
                    ? frames[SpriteFrames.headingFrame(degrees: s.headingDegrees, frames: frames.count)]
                    : frames[s.spinShots ? s.animFrame % frames.count : 0]
                if node.texture !== texture { node.texture = texture; node.size = texture.size() }
                let rotation: CGFloat = asRotation ? 0 : -CGFloat(s.facing)
                if node.zRotation != rotation { node.zRotation = rotation }
                if node.blendMode != .alpha { node.blendMode = .alpha }
                if node.colorBlendFactor != 0, node.userData?["murk"] == nil { node.colorBlendFactor = 0 }
                applyMurk(to: node, at: node.position)
            } else if node.texture !== projectileTexture || node.blendMode != .add {
                node.texture = projectileTexture
                node.size = CGSize(width: 9, height: 9)
                node.color = Self.boltColor
                node.colorBlendFactor = 1
                node.blendMode = .add
                node.zRotation = 0
            }
            // wëap.Flags3 0x0002.
            let alpha: CGFloat = s.translucentShots ? 0.45 : 1.0
            if node.alpha != alpha { node.alpha = alpha }

            if s.weaponID >= 128, let trail = trailInfo(for: s.weaponID), settings.smokeTrails || !trail.smoke {
                let tail = CGPoint(x: node.position.x - CGFloat(cos(s.facing)) * 4,
                                   y: node.position.y - CGFloat(sin(s.facing)) * 4)
                if trail.smoke, !settings.modernHUD,
                   spawnSmokePuff(at: tail, weaponID: s.weaponID, big: trail.big) {
                } else if trail.smoke {
                    spawnParticles(at: tail, count: 1, color: trail.color,
                                   speed: trail.big ? 12 : 8, life: trail.big ? 0.9 : 0.55,
                                   size: trail.big ? 10 : 6, additive: false, grow: true, drag: 2.5)
                } else {
                    spawnParticles(at: tail, count: 1, color: trail.color,
                                   speed: 10, life: 0.4, size: 4, additive: true, grow: false, drag: 2.5)
                }
            }
        }
    }

    /// `Flags` 0x0200/0x0400 = smoke; else `Trail` sparks.
    private func trailInfo(for weaponID: Int) -> TrailInfo? {
        if let cached = weaponTrailCache[weaponID] { return cached }
        var info: TrailInfo?
        if let w = galaxy?.game.weapon(weaponID) {
            let smoke = w.generatesSmallSmoke || w.generatesBigSmoke
            if smoke {
                info = TrailInfo(color: SKColor(white: 0.7, alpha: 1), smoke: true, big: w.generatesBigSmoke)
            } else if w.trailParticles.isActive {
                let c = w.trailParticles.color
                info = TrailInfo(color: SKColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                                                blue: CGFloat(c.b) / 255, alpha: 1), smoke: false, big: false)
            }
        }
        weaponTrailCache[weaponID] = info
        return info
    }

    private func weaponGraphicTextures(_ spinID: Int) -> [SKTexture] {
        if let cached = weaponGraphicCache[spinID] { return cached }
        var textures: [SKTexture] = []
        if let sheet = galaxy?.game.weaponSprite(spinID: spinID) {
            textures = SpriteTextures.rotationFrames(from: sheet, rotationCount: sheet.frameCount)
        }
        weaponGraphicCache[spinID] = textures
        return textures
    }

    private func syncBeams() {
        let beams = world.activeBeams
        while beamNodes.count < beams.count {
            let node = SKSpriteNode(texture: beamTexture)
            node.anchorPoint = CGPoint(x: 0, y: 0.5)   // pivot at the muzzle end
            node.colorBlendFactor = 1
            node.blendMode = .add
            node.zPosition = 20   // beams draw above explosions
            effectsLayer.addChild(node)
            beamNodes.append(node)
        }
        for (i, node) in beamNodes.enumerated() {
            guard i < beams.count else {
                node.isHidden = true
                if i < lightningNodes.count { lightningNodes[i].isHidden = true }
                continue
            }
            let b = beams[i]
            // Re-arm every frame or continuous beams strobe between reload ticks; also covers co-op `visualOnly` echoes, which emit no events.
            if (b.continuous || b.visualOnly) && weaponUsesShipSprite(b.weaponID) {
                if b.shooterID == 0 {
                    if weaponGlowNode != nil { weaponGlowFlare = 1 }
                } else if let node = npcNodes[b.shooterID], node.weaponGlow != nil {
                    node.weaponGlowFlare = 1
                }
            }
            // Shift by the shooter's render interpolation so the muzzle stays on the barrel.
            var bx = CGFloat(0), by = CGFloat(0)
            if let shooter = world.ship(id: b.shooterID) {
                let interp = renderPoint(shooter)
                bx = interp.x - CGFloat(shooter.position.x)
                by = interp.y - CGFloat(shooter.position.y)
            }
            let from = CGPoint(x: CGFloat(b.from.x) + bx, y: CGFloat(b.from.y) + by)
            let to = CGPoint(x: CGFloat(b.to.x) + bx, y: CGFloat(b.to.y) + by)
            let dx = b.to.x - b.from.x, dy = b.to.y - b.from.y
            let length = max(1, CGFloat((dx * dx + dy * dy).squareRoot()))
            // BeamWidth 0 means corona only, no center beam.
            let isCoronaOnly = b.width <= 0
            let width = CGFloat(isCoronaOnly ? 8 : b.width)
            let color: SKColor
            if let c = b.color {
                color = SKColor(red: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)
            } else {
                color = b.hit ? SKColor(red: 1, green: 0.6, blue: 0.3, alpha: 1)
                              : SKColor(white: 0.85, alpha: 1)
            }
            // Pulse beams fade over `maxLife`. Infinite life (co-op echo) would give NaN.
            let alpha = (b.continuous || !b.life.isFinite) ? 0.95
                        : max(0.1, CGFloat(b.life / max(b.maxLife, 0.001)))

            if let li = lightningParams(for: b.weaponID) {
                // `LiDensity` zig-zags per 100 px, `LiAmplitude` px each.
                node.isHidden = true
                let shape = lightningShape(at: i)
                shape.path = lightningPath(from: from, to: to, length: length,
                                           density: li.density, amplitude: CGFloat(max(1, li.amplitude)))
                shape.strokeColor = color
                shape.lineWidth = max(1, width)
                shape.glowWidth = max(1, width) * 1.5
                shape.alpha = alpha
                shape.isHidden = false
            } else {
                if i < lightningNodes.count { lightningNodes[i].isHidden = true }
                node.position = from
                node.zRotation = atan2(CGFloat(dy), CGFloat(dx))
                node.size = CGSize(width: length, height: max(2, width))
                if let frames = beamGraphicTextures(for: b.weaponID), !frames.isEmpty {
                    let idx = frames.count > 1 ? Int(effectClock * 15) % frames.count : 0
                    node.texture = frames[idx]
                    node.colorBlendFactor = 0
                    node.blendMode = .alpha
                    node.alpha = alpha
                } else if let corona = beamCoronaTexture(for: b, coreless: isCoronaOnly) {
                    // Baked into the texture: one tint can't express both `beamColor` and `coronaColor`.
                    node.texture = corona
                    node.size = CGSize(width: length,
                                       height: beamEnvelope(coreWidth: width, falloff: b.coronaFalloff,
                                                            coreless: isCoronaOnly).height)
                    node.colorBlendFactor = 0
                    node.blendMode = .add
                    node.alpha = alpha
                } else {
                    node.texture = beamTexture
                    node.color = color
                    node.colorBlendFactor = 1
                    node.blendMode = .add
                    node.alpha = alpha
                }
                node.isHidden = false
            }
        }
        if lightningNodes.count > beams.count {
            for j in beams.count..<lightningNodes.count { lightningNodes[j].isHidden = true }
        }
    }

    private func lightningShape(at index: Int) -> SKShapeNode {
        while lightningNodes.count <= index {
            let s = SKShapeNode()
            s.fillColor = .clear
            s.lineCap = .round
            s.blendMode = .add
            s.zPosition = 20
            s.isAntialiased = true
            effectsLayer.addChild(s)
            lightningNodes.append(s)
        }
        return lightningNodes[index]
    }

    /// `density` zig-zags per 100 px, up to `amplitude` px; endpoints pinned.
    private func lightningPath(from: CGPoint, to: CGPoint, length: CGFloat,
                              density: Int, amplitude: CGFloat) -> CGPath {
        let segments = max(2, Int((length / 100) * CGFloat(density)))
        let path = CGMutablePath()
        path.move(to: from)
        let ux = (to.x - from.x) / length, uy = (to.y - from.y) / length
        let px = -uy, py = ux   // unit perpendicular
        for s in 1..<segments {
            let t = CGFloat(s) / CGFloat(segments)
            let bx = from.x + (to.x - from.x) * t, by = from.y + (to.y - from.y) * t
            let off = CGFloat.random(in: -amplitude...amplitude)
            path.addLine(to: CGPoint(x: bx + px * off, y: by + py * off))
        }
        path.addLine(to: to)
        return path
    }

    private func lightningParams(for weaponID: Int) -> (density: Int, amplitude: Int)? {
        if weaponID < 128 { return nil }
        if let cached = weaponLightningCache[weaponID] { return cached }
        var params: (density: Int, amplitude: Int)?
        if let w = galaxy?.game.weapon(weaponID), w.isLightningBeam {
            params = (w.lightningDensity, w.lightningAmplitude)
        }
        weaponLightningCache[weaponID] = params
        return params
    }

    /// `graphicSpinID` serves as both shot art and beam strip art.
    private func beamGraphicTextures(for weaponID: Int) -> [SKTexture]? {
        if weaponID < 128 { return nil }
        if let cached = weaponBeamGraphicCache[weaponID] { return cached }
        var frames: [SKTexture]?
        if let w = galaxy?.game.weapon(weaponID), let spinID = w.graphicSpinID {
            let f = weaponGraphicTextures(spinID)
            frames = f.isEmpty ? nil : f
        }
        weaponBeamGraphicCache[weaponID] = frames
        return frames
    }

    private func weaponUsesShipSprite(_ weaponID: Int) -> Bool {
        if weaponID < 128 { return false }
        if let cached = weaponUsesShipSpriteCache[weaponID] { return cached }
        let uses = galaxy?.game.weapon(weaponID)?.usesShipWeaponSprite ?? false
        weaponUsesShipSpriteCache[weaponID] = uses
        return uses
    }

    private func beamCoronaTexture(for beam: ActiveBeam, coreless: Bool) -> SKTexture? {
        let weaponID = beam.weaponID
        if weaponID < 128 { return nil }
        let cacheKey = coreless ? -weaponID : weaponID   // weaponID is always > 0 here
        if let cached = weaponCoronaTextureCache[cacheKey] { return cached }
        var texture: SKTexture?
        if let core = beam.color, let corona = beam.coronaColor {
            let coreColor = SKColor(red: CGFloat(core.r), green: CGFloat(core.g), blue: CGFloat(core.b), alpha: 1)
            let coronaColor = SKColor(red: CGFloat(corona.r), green: CGFloat(corona.g), blue: CGFloat(corona.b), alpha: 1)
            let cw: CGFloat = coreless ? 8 : CGFloat(beam.width)
            let coreStart = beamEnvelope(coreWidth: cw, falloff: beam.coronaFalloff, coreless: coreless).coreStart
            texture = GameScene.makeCoronaTexture(core: coreColor, corona: coronaColor,
                                                  coreStart: coreStart, coreless: coreless)
        }
        // Don't cache a miss: colour data may arrive late (co-op echo).
        if let texture { weaponCoronaTextureCache[cacheKey] = texture }
        return texture
    }

    /// Higher `coronaFalloff` = tighter glow.
    private func beamEnvelope(coreWidth: CGFloat, falloff: Double,
                              coreless: Bool) -> (height: CGFloat, coreStart: CGFloat) {
        let cw = max(1, coreWidth)
        let f = CGFloat(max(2, min(16, falloff)))
        let glowHalf = cw * (0.25 + 2.0 / f)
        let height = cw + glowHalf * 2
        let coreFraction = coreless ? 0.12 : cw / height
        return (height, max(0.03, 0.5 - coreFraction / 2))
    }

    /// `coreStart`: fraction of the half-width the glow occupies.
    private static func makeCoronaTexture(core: SKColor, corona: SKColor, coreStart: CGFloat,
                                          coreless: Bool = false, thickness: Int = 32) -> SKTexture {
        let h = max(4, thickness)
        return imageTexture(width: 4, height: h) { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            // Bible: CoronaColor is translucent, so peak at half alpha.
            let coronaClear = corona.withAlphaComponent(0)
            let coronaGlow = corona.withAlphaComponent(0.5)
            let center = coreless ? corona.withAlphaComponent(0.5) : core
            let colors = [coronaClear.cgColor, coronaGlow.cgColor, center.cgColor,
                          coronaGlow.cgColor, coronaClear.cgColor] as CFArray
            let locations: [CGFloat] = [0, coreStart, 0.5, 1 - coreStart, 1]
            guard let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locations) else { return }
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: Double(h)), options: [])
        }
    }

    private static func makeDotTexture(diameter: Int = 16) -> SKTexture {
        let d = max(4, diameter)
        return imageTexture(width: d, height: d) { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors = [SKColor.white.cgColor,
                          SKColor(white: 1, alpha: 0).cgColor] as CFArray
            guard let grad = CGGradient(colorsSpace: cs, colors: colors,
                                        locations: [0, 1]) else { return }
            let c = CGPoint(x: Double(d) / 2, y: Double(d) / 2)
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0,
                                   endCenter: c, endRadius: Double(d) / 2,
                                   options: [])
        }
    }

    private static func makeBeamTexture(thickness: Int = 32) -> SKTexture {
        let h = max(4, thickness)
        return imageTexture(width: 4, height: h) { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors = [SKColor(white: 1, alpha: 0).cgColor,
                          SKColor.white.cgColor,
                          SKColor(white: 1, alpha: 0).cgColor] as CFArray
            guard let grad = CGGradient(colorsSpace: cs, colors: colors,
                                        locations: [0, 0.5, 1]) else { return }
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0),
                                   end: CGPoint(x: 0, y: Double(h)), options: [])
        }
    }

    private static func imageTexture(width: Int, height: Int, _ draw: (CGContext) -> Void) -> SKTexture {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &px, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return SKTexture()
        }
        draw(ctx)
        guard let img = ctx.makeImage() else { return SKTexture() }
        return SKTexture(cgImage: img)
    }


    private func syncAsteroids() {
        var seen = Set<Int>()
        for rock in world.asteroids where rock.isAlive {
            seen.insert(rock.id)
            let node = asteroidNodes[rock.id] ?? makeAsteroidNode(for: rock)
            node.container.position = renderLerp(rock.renderPrevPosition, rock.position)
            if let sprite = node.sprite, !node.textures.isEmpty {
                sprite.texture = node.textures[min(rock.spriteFrame, node.textures.count - 1)]
            }
        }
        for (id, node) in asteroidNodes where !seen.contains(id) {
            node.container.removeFromParent()
            asteroidNodes[id] = nil
        }

        var seenBoxes = Set<Int>()
        for box in world.freeflightObjects {
            seenBoxes.insert(box.id)
            let node = freeflightNodes[box.id] ?? makeFreeflightNode(for: box)
            node.container.position = renderLerp(box.renderPrevPosition, box.position)
            if let sprite = node.sprite, !node.textures.isEmpty {
                sprite.texture = node.textures[box.spriteFrame % node.textures.count]
            }
        }
        for (id, node) in freeflightNodes where !seenBoxes.contains(id) {
            node.container.removeFromParent()
            freeflightNodes[id] = nil
        }
    }

    private func makeFreeflightNode(for box: FreeflightObject) -> AsteroidNode {
        let n = AsteroidNode()
        n.container.position = CGPoint(x: box.position.x, y: box.position.y)
        n.container.zPosition = 6
        let spinID = 500 + box.spriteSet
        let textures = freeflightTextureCache[spinID] ?? {
            let t = galaxy?.game.weaponSprite(spinID: spinID)
                .map { SpriteTextures.rotationFrames(from: $0, rotationCount: $0.frameCount) } ?? []
            freeflightTextureCache[spinID] = t
            return t
        }()
        n.textures = textures
        if let first = textures.first {
            let sprite = SKSpriteNode(texture: first)
            sprite.texture?.filteringMode = filterMode(for: sprite.texture)
            n.container.addChild(sprite)
            n.sprite = sprite
        } else {
            let dot = SKSpriteNode(color: SKColor(white: 0.7, alpha: 1), size: CGSize(width: 6, height: 6))
            n.container.addChild(dot)
        }
        addChild(n.container)
        freeflightNodes[box.id] = n
        return n
    }

    private func makeAsteroidNode(for rock: Asteroid) -> AsteroidNode {
        let n = AsteroidNode()
        n.container.position = CGPoint(x: rock.position.x, y: rock.position.y)
        n.container.zPosition = 6
        let textures = asteroidTextures(for: rock.roidTypeID)
        n.textures = textures
        if let first = textures.first {
            let sprite = SKSpriteNode(texture: first)
            sprite.texture?.filteringMode = filterMode(for: sprite.texture)
            n.container.addChild(sprite)
            n.sprite = sprite
        }
        addChild(n.container)
        asteroidNodes[rock.id] = n
        return n
    }

    private func renderLerp(_ prev: Vec2, _ curr: Vec2) -> CGPoint {
        let a = CGFloat(renderAlpha)
        let px = CGFloat(prev.x), py = CGFloat(prev.y)
        return CGPoint(x: px + (CGFloat(curr.x) - px) * a,
                       y: py + (CGFloat(curr.y) - py) * a)
    }

    private var livePresentationOn: Bool { settings.hdGraphics && settings.hullPresentation == .live }

    /// Caps model clones per frame; a full system phases in over several.
    private static let liveBuildsPerFrame = 2

    /// Ships keep hulls in visit order (player first), so a full budget doesn't trade them each frame.
    @discardableResult
    private func syncLiveHull(_ live: inout LiveHull?, retry: inout Double, base: Int?, sprite: SKSpriteNode?,
                              in container: SKNode, opacity: CGFloat) -> LiveHull? {
        let room = livePresentationOn && liveInUse < liveBudget.allowed
        if let current = live {
            guard room else { dropLiveHull(&live, sprite: sprite); return nil }
            liveInUse += 1
            if current.isShared, let sprite { livePlacements.append((current, sprite, opacity)) }
            else if !current.isShared { faceCamera(current.node) }
            return current
        }
        guard room, let base, let sprite, liveBuiltThisFrame < Self.liveBuildsPerFrame else { return nil }
        retry -= frameDT
        guard retry <= 0 else { return nil }
        guard let made = HDGraphics.shared.makeLiveHull(baseSpriteID: base) else { retry = 0.5; return nil }
        if made.isShared {
            livePlacements.append((made, sprite, opacity))   // its layer is picked in `layoutLiveLayers`
        } else {
            made.node.zPosition = sprite.zPosition
            made.node.alpha = opacity
            faceCamera(made.node)
            container.addChild(made.node)
        }
        sprite.isHidden = true
        live = made
        liveInUse += 1
        liveBuiltThisFrame += 1
        return made
    }

    private func faceCamera(_ node: SKNode) {
        node.zRotation = CGFloat(viewRotation)
        node.yScale = liveViewStretch
    }

    private func dropLiveHull(_ live: inout LiveHull?, sprite: SKSpriteNode?) {
        guard let current = live else { return }
        if current.isShared { current.detach() } else { current.node.removeFromParent() }
        live = nil
        sprite?.isHidden = false
    }

    private func dropAllLiveHulls() {
        dropLiveHull(&shipLive, sprite: shipSprite)
        for (_, n) in npcNodes { dropLiveHull(&n.live, sprite: n.sprite) }
        for layer in liveLayers.values { layer.removeAll(); layer.node.removeFromParent() }
        liveLayers = [:]   // rebuilt with the current lighting setting as hulls return
    }

    /// One layer per draw band, one render each. Layers are square to the screen (turned with the camera, stretched against tilt).
    private func layoutLiveLayers() {
        guard !liveLayers.isEmpty || !livePlacements.isEmpty else { return }
        let cam = cameraNode.position
        let rot = CGFloat(viewRotation), c = cos(rot), sn = sin(rot)
        func toView(_ p: CGPoint) -> CGPoint {
            let d = CGPoint(x: p.x - cam.x, y: p.y - cam.y)
            return CGPoint(x: d.x * c + d.y * sn, y: -d.x * sn + d.y * c)
        }
        func toWorld(_ v: CGPoint) -> CGPoint {
            CGPoint(x: cam.x + v.x * c - v.y * sn, y: cam.y + v.x * sn + v.y * c)
        }
        let stretch = liveViewStretch
        let visible = CGRect(x: -size.width * cameraZoom / 2, y: -size.height * cameraZoom / 2,
                             width: size.width * cameraZoom, height: size.height * cameraZoom)
        struct Entry { let hull: LiveHull; let at: CGPoint; let alpha: CGFloat; let slot: Int }
        var bands: [Int: [Entry]] = [:]
        var boxes: [Int: CGRect] = [:]
        for p in livePlacements {
            var z = p.sprite.zPosition, alpha = p.opacity, hidden = false
            var n: SKNode? = p.sprite.parent
            while let cur = n, cur !== self {
                z += cur.zPosition; alpha *= cur.alpha; hidden = hidden || cur.isHidden
                n = cur.parent
            }
            guard n === self, !hidden, alpha > 0.001 else { continue }   // gone, or not drawn
            let band = Int((z * 100).rounded())
            let at = toView(p.sprite.convert(CGPoint.zero, to: self))
            // Banking sweeps past the frame: pad by a quarter.
            let half = max(p.hull.size.width, p.hull.size.height) * 0.625
            let rect = CGRect(x: at.x - half, y: at.y - half * stretch, width: half * 2, height: half * 2 * stretch)
            guard rect.intersects(visible) else { continue }
            boxes[band] = boxes[band].map { $0.union(rect) } ?? rect
            bands[band, default: []].append(Entry(hull: p.hull, at: at, alpha: alpha, slot: bands[band]?.count ?? 0))
        }
        for layer in liveLayers.values { layer.beginFrame() }
        for (band, entries) in bands {
            guard let box = boxes[band]?.intersection(visible), !box.isNull, box.width >= 1, box.height >= 1 else { continue }
            let layer = liveLayers[band] ?? {
                let made = LiveHullLayer(simpleLighting: settings.liveLighting == .simple)
                made.node.zPosition = CGFloat(band) / 100
                addChild(made.node)
                liveLayers[band] = made
                return made
            }()
            layer.node.position = toWorld(CGPoint(x: box.midX, y: box.midY))
            layer.node.zRotation = rot
            layer.node.yScale = stretch
            layer.viewPitch = liveViewPitch
            layer.setViewport(CGSize(width: box.width, height: box.height / stretch))
            for e in entries {
                layer.add(e.hull)
                layer.place(e.hull, at: CGPoint(x: e.at.x - box.midX, y: (e.at.y - box.midY) / stretch),
                            opacity: e.alpha, depth: LiveHullLayer.maxDepthSlots - e.slot)
            }
        }
        for layer in liveLayers.values {
            layer.endFrame()
            layer.node.isHidden = layer.isEmpty
        }
    }

    private func liveBank(_ turn: Int, _ anim: HullAnim, disabled: Bool) -> Double {
        guard !disabled, anim.mode == .banking, anim.setCount > 1 else { return 0 }
        return Double(max(-1, min(1, turn)))
    }

    private func renderPoint(_ s: Ship) -> CGPoint { renderLerp(s.renderPrevPosition, s.position) }
    /// HD only: rotate by the remainder the truncated frame pick drops. Frame and hit-box stay the original's.
    private func hdSpin(_ angle: Double, framesPerSet: Int, texture: SKTexture?) -> CGFloat {
        guard framesPerSet > 1, HDGraphics.shared.isHD(texture) else { return 0 }
        var deg = (angle * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if deg < 0 { deg += 360 }
        let step = 360 / Double(framesPerSet)
        let frameDeg = Double(SpriteFrames.headingFrame(degrees: deg, frames: framesPerSet)) * step
        return -CGFloat((deg - frameDeg) * .pi / 180)
    }

    private func renderHeading(_ s: Ship) -> Double {
        var d = (s.angle - s.renderPrevAngle).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return s.renderPrevAngle + d * renderAlpha
    }

    private func npcCullRect(around center: CGPoint) -> CGRect {
        let halfW = viewSpan.width / 2 + Self.npcCullMargin
        let halfH = viewSpan.height / 2 + Self.npcCullMargin
        return CGRect(x: center.x - halfW, y: center.y - halfH, width: halfW * 2, height: halfH * 2)
    }

    /// Largest sprite half-extent plus shake and closing speed.
    private static let npcCullMargin: CGFloat = 600

    private func syncNPCs(visible: CGRect) {
        defer { if hdDebugOverlay { updateHDDebugOverlay() } }
        var seen = Set<Int>()
        // Cloak scanner 0x0002 keeps cloaked hulls visible.
        let screenRevealsCloaked = world.player.cloakScannerFlags & 0x0002 != 0
        var unbuilt: [Int] = []
        for npc in world.npcs where npcNodes[npc.entityID] == nil && npcTextureCache[npc.shipTypeID] == nil
            && !unbuilt.contains(npc.shipTypeID) {
            unbuilt.append(npc.shipTypeID)
        }
        warmNPCArt(for: unbuilt)
        for npc in world.npcs {
            seen.insert(npc.entityID)
            let node = npcNodes[npc.entityID] ?? makeNPCNode(for: npc)
            node.container.position = renderPoint(npc)
            // z bands: hulks under shots (8), escorts under other ships (9).
            node.container.zPosition = npc.disabled ? 6.5 : (npc.escortRecordID != nil ? 8.5 : 9)
            node.container.alpha = screenRevealsCloaked ? 1.0 : CGFloat(1 - npc.effectiveCloakLevel)
            // shän Flags 0x0010 / 0x0020.
            if node.hullAnim.animClockAdvances(disabled: npc.disabled) { node.animClock += frameDT }
            if node.hullAnim.altUpdates(disabled: npc.disabled) { node.altClock += frameDT }
            node.blinkClock += frameDT
            let turn = node.bank.update(angle: npc.angle, dt: frameDT)
            // Off-screen: advance only stateful values.
            if !visible.contains(node.container.position) {
                node.weaponGlowFlare = node.hullAnim.weaponGlowAfter(node.weaponGlowFlare, dt: frameDT)
                if npc.disabled {
                    node.shieldFlare = 0
                } else {
                    node.shieldFlare = Self.advanceShieldFlare(node.shieldFlare, shieldNow: npc.shield,
                                                               shieldWas: node.lastShield,
                                                               maxShield: npc.maxShield, dt: frameDT)
                }
                node.lastShield = npc.shield
                applyGateFade(to: node, entityID: npc.entityID)
                dropLiveHull(&node.live, sprite: node.sprite)   // its budget goes to a ship on screen
                continue
            }
            let heading = node.hullAnim.heading(forAngle: renderHeading(npc))
            let set = node.hullAnim.baseSet(turnSign: turn, animClock: node.animClock,
                                            disabled: npc.disabled, carriesKeyShip: npc.carriesKeyShip,
                                            foldSet: npc.fold.currentSet)
            let spin = hdSpin(renderHeading(npc), framesPerSet: node.hullAnim.framesPerSet, texture: node.textures.first)
            node.sprite?.zRotation = spin; node.engineGlow?.zRotation = spin; node.light?.zRotation = spin
            node.alt?.zRotation = spin; node.weaponGlow?.zRotation = spin
            if let sprite = node.sprite, !node.textures.isEmpty {
                sprite.texture = node.textures[node.hullAnim.frameIndex(set: set, heading: heading, count: node.textures.count)]
            } else if let tri = node.placeholder {
                tri.zRotation = -CGFloat(renderHeading(npc))
            }
            if let live = syncLiveHull(&node.live, retry: &node.liveRetry, base: node.liveBase, sprite: node.sprite,
                                       in: node.container, opacity: node.hullAnim.baseOpacity) {
                live.update(heading: renderHeading(npc) + viewRotation, bank: liveBank(turn, node.hullAnim, disabled: npc.disabled),
                            dt: frameDT)
            }
            // One fog slot per sprite (0x00428340): ionization overrides murk only if higher (or murk < 8).
            if let hull = node.sprite {
                releaseIonize(hull)
                applyMurk(to: hull, at: node.container.position)
                applyIonize(to: hull, ship: npc)
            }
            applyGateFade(to: node, entityID: npc.entityID)
            if let glow = node.engineGlow, !node.engineGlowTextures.isEmpty {
                glow.texture = node.engineGlowTextures[node.hullAnim.frameIndex(set: set, heading: heading, count: node.engineGlowTextures.count)]
            }
            if let lights = node.light, !node.lightTextures.isEmpty {
                if npc.disabled && node.hullAnim.hidesLightsWhenDisabled {
                    lights.isHidden = true
                } else {
                    lights.texture = node.lightTextures[node.hullAnim.frameIndex(set: set, heading: heading, count: node.lightTextures.count)]
                    let intensity = node.hullAnim.lightIntensity(clock: node.blinkClock)
                    lights.isHidden = intensity <= 0.02
                    // 0x0042954c, 0x00428340.
                    let lightFog = Int(Double(npcHullFog(node)) * 0.333)
                    let capped = min(intensity, CGFloat(Int(32 - Double(lightFog) * 1.5)) / 32)
                    lights.alpha = max(0, capped) * (1 - CGFloat(lightFog) / 32)
                }
            }
            if let alt = node.alt, !node.altTextures.isEmpty {
                // Flags 0x0020 + disabled: the alt overlay keeps its last frame, not hidden.
                if node.hullAnim.altUpdates(disabled: npc.disabled) {
                    let altSet = node.hullAnim.altSet(animClock: node.altClock)
                    alt.texture = node.altTextures[node.hullAnim.frameIndex(set: altSet, heading: heading, count: node.altTextures.count)]
                }
            }
            if let wg = node.weaponGlow, !node.weaponGlowTextures.isEmpty {
                node.weaponGlowFlare = node.hullAnim.weaponGlowAfter(node.weaponGlowFlare, dt: frameDT)
                wg.texture = node.weaponGlowTextures[node.hullAnim.frameIndex(set: set, heading: heading, count: node.weaponGlowTextures.count)]
                wg.isHidden = node.weaponGlowFlare <= 0.02
                wg.alpha = node.weaponGlowFlare
            }
            if let shield = node.shield {
                if npc.disabled {
                    shield.isHidden = true
                    node.shieldFlare = 0
                } else {
                    node.shieldFlare = Self.advanceShieldFlare(node.shieldFlare, shieldNow: npc.shield,
                                                               shieldWas: node.lastShield,
                                                               maxShield: npc.maxShield, dt: frameDT)
                    applyShieldFlare(node.shieldFlare, to: shield)
                    if !shield.isHidden, node.shieldTextures.count > 1 {
                        shield.texture = node.shieldTextures[node.hullAnim.frameIndex(set: 0, heading: heading, count: node.shieldTextures.count)]
                    }
                }
            }
            node.lastShield = npc.shield
            if npc.disabled {
                // The original doesn't dim or tint a disabled hull.
                node.thruster?.isHidden = true
                node.engineGlow?.isHidden = true
                node.healthBar?.isHidden = true
            } else {
                updateNPCThruster(node, npc: npc)
                updateNPCHealth(node, npc: npc)
            }
        }
        for (id, node) in npcNodes where !seen.contains(id) {
            node.container.removeFromParent()
            npcNodes[id] = nil
        }
    }

    private func makeNPCNode(for npc: Ship) -> NPCNode {
        let n = NPCNode()
        n.container.zPosition = 9

        let glowTextures = npcEngineGlowTextures(for: npc.shipTypeID)
        n.engineGlowTextures = glowTextures
        if let first = glowTextures.first {
            let glow = SKSpriteNode(texture: first)
            glow.texture?.filteringMode = filterMode(for: glow.texture)
            glow.blendMode = .add
            glow.zPosition = 0.45
            glow.isHidden = true
            n.container.addChild(glow)
            n.engineGlow = glow
        }

        let textures = npcTextures(for: npc.shipTypeID)
        n.textures = textures
        if let first = textures.first {
            let sprite = SKSpriteNode(texture: first)
            sprite.texture?.filteringMode = filterMode(for: sprite.texture)
            applyShipTint(to: sprite, isPlayer: false,
                          persColor: npc.personID.flatMap { galaxy?.game.pers($0) }?.color,
                          government: npc.government)
            n.container.addChild(sprite)
            n.sprite = sprite
            n.radius = max(first.size().width, first.size().height) / 2
            n.liveBase = galaxy?.game.shan(npc.shipTypeID)?.baseSpriteID   // live 3D candidate
        } else {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 14))
            path.addLine(to: CGPoint(x: -10, y: -11))
            path.addLine(to: CGPoint(x: 0, y: -4))
            path.addLine(to: CGPoint(x: 10, y: -11))
            path.closeSubpath()
            let tri = SKShapeNode(path: path)
            tri.fillColor = factionColor(for: npc)
            tri.strokeColor = SKColor(white: 1, alpha: 0.5)
            tri.lineWidth = 1
            n.container.addChild(tri)
            n.placeholder = tri
            n.radius = CGFloat(npc.radius)
        }

        let thruster = makeThruster(scale: max(0.5, n.radius / 16) * 0.8)
        thruster.isHidden = true
        n.container.addChild(thruster)
        n.thruster = thruster

        if let shan = galaxy?.game.shan(npc.shipTypeID) { n.hullAnim = HullAnim(shan) }

        let lightTex = npcLightTextures(for: npc.shipTypeID)
        n.lightTextures = lightTex
        if let first = lightTex.first {
            let lights = SKSpriteNode(texture: first)
            lights.texture?.filteringMode = filterMode(for: lights.texture)
            lights.blendMode = .add
            lights.zPosition = 0.5
            lights.isHidden = true
            n.container.addChild(lights)
            n.light = lights
        }
        let wgTex = npcWeaponGlowTextures(for: npc.shipTypeID)
        n.weaponGlowTextures = wgTex
        if let first = wgTex.first {
            let wg = SKSpriteNode(texture: first)
            wg.texture?.filteringMode = filterMode(for: wg.texture)
            wg.blendMode = .add
            wg.zPosition = 0.5
            wg.isHidden = true
            n.container.addChild(wg)
            n.weaponGlow = wg
        }
        let altTex = npcAltTextures(for: npc.shipTypeID)
        n.altTextures = altTex
        if let first = altTex.first {
            let alt = SKSpriteNode(texture: first)
            alt.texture?.filteringMode = filterMode(for: alt.texture)
            alt.zPosition = 0.4
            n.container.addChild(alt)
            n.alt = alt
        }
        if n.hullAnim.baseOpacity < 1 { n.sprite?.alpha = n.hullAnim.baseOpacity }

        let shieldTex = npcShieldTextures(for: npc.shipTypeID)
        n.shieldTextures = shieldTex
        if let first = shieldTex.first {
            let shield = SKSpriteNode(texture: first)
            shield.texture?.filteringMode = filterMode(for: shield.texture)
            shield.zPosition = 1
            shield.blendMode = .add
            shield.isHidden = true
            n.container.addChild(shield)
            n.shield = shield
        }

        let barWidth: CGFloat = max(20, n.radius * 1.6)
        func makeRow(color: SKColor, y: CGFloat) -> (row: SKNode, fill: SKSpriteNode) {
            let track = SKSpriteNode(color: SKColor(white: 0, alpha: 0.5),
                                     size: CGSize(width: barWidth, height: Self.barRowHeight))
            let fill = SKSpriteNode(color: color, size: CGSize(width: barWidth, height: Self.barRowHeight))
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            fill.position = CGPoint(x: -barWidth / 2, y: 0)
            let row = SKNode()
            row.position = CGPoint(x: 0, y: y)
            row.addChild(track)
            row.addChild(fill)
            return (row, fill)
        }
        let rowStep = Self.barRowHeight + 1
        let shieldRow = makeRow(color: SKColor(red: 0.3, green: 0.75, blue: 0.95, alpha: 1), y: rowStep / 2)
        let armorRow = makeRow(color: SKColor(red: 0.3, green: 0.9, blue: 0.4, alpha: 1), y: -rowStep / 2)
        let barHolder = SKNode()
        // The original has no ship bars; `off` is faithful.
        barHolder.position = CGPoint(x: 0, y: barOffsetY(radius: n.radius))
        barHolder.addChild(shieldRow.row)
        barHolder.addChild(armorRow.row)
        barHolder.isHidden = true
        n.container.addChild(barHolder)
        n.healthBar = barHolder
        n.shieldRow = shieldRow.row
        n.shieldFill = shieldRow.fill
        n.armorFill = armorRow.fill

        if let info = npc.remotePlayer {
            let label = SKLabelNode(fontNamed: "Menlo-Bold")
            label.text = info.name
            label.fontSize = 9
            label.fontColor = SKColor(GalaxyMapView.playerColor(for: info.peerID))
            label.horizontalAlignmentMode = .center
            label.verticalAlignmentMode = .center
            label.position = CGPoint(x: 0, y: -(n.radius + 9))
            label.zPosition = 3
            n.container.addChild(label)
            n.nameplate = label
        }

        npcLayer.addChild(n.container)
        npcNodes[npc.entityID] = n
        if let fx = pendingEntrance.removeValue(forKey: npc.entityID) {
            applyEntrance(fx, to: n.container,
                          at: CGPoint(x: npc.position.x, y: npc.position.y), heading: npc.angle)
        }
        return n
    }


    private func buildJumpOverlays() {
        let flash = SKSpriteNode(color: .white, size: CGSize(width: 8000, height: 8000))
        flash.zPosition = 500
        flash.alpha = 0
        flash.isHidden = true
        cameraNode.addChild(flash)
        jumpFlash = flash

        let streaks = SKNode()
        streaks.zPosition = 490
        streaks.alpha = 0
        streaks.isHidden = true
        for _ in 0..<28 {
            let len = CGFloat.random(in: 300...900)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: -len / 2))
            path.addLine(to: CGPoint(x: 0, y: len / 2))
            let line = SKShapeNode(path: path)
            line.strokeColor = SKColor(red: 0.8, green: 0.9, blue: 1.0, alpha: 0.9)
            line.lineWidth = CGFloat.random(in: 1...2.5)
            line.blendMode = .add
            line.position = CGPoint(x: .random(in: -1400...1400), y: .random(in: -1400...1400))
            streaks.addChild(line)
        }
        cameraNode.addChild(streaks)
        jumpStreaks = streaks
    }

    private func buildMurkFog() {
        let fog = SKSpriteNode(color: .black, size: CGSize(width: 8000, height: 8000))
        fog.zPosition = 480       // above the starfield/planets/ships, below jump overlays
        fog.alpha = 0
        fog.isHidden = true
        cameraNode.addChild(fog)
        murkFog = fog
    }

    /// `sÿst.BkgndColor`; zero = black.
    private func applySystemBackdrop() {
        let c = world.systemBackgroundColor
        guard c != appliedBackdrop else { return }
        appliedBackdrop = c
        if c == NovaColor(r: 0, g: 0, b: 0) {
            backgroundColor = settings.modernHUD ? Self.defaultBackdrop : .black
            murkFog?.color = .black
        } else {
            let tint = SKColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                               blue: CGFloat(c.b) / 255, alpha: 1)
            backgroundColor = tint
            murkFog?.color = tint
        }
    }

    /// Murk is per-sprite distance fog (0x00438db0), level/32. Negative murk hides the starfield.
    private func updateMurkFog() {
        applySystemBackdrop()   // re-tints after an in-place jump world swap
        let murk = world.effectiveMurk(for: world.player)
        currentMurk = murk
        murkOrigin = renderPoint(world.player)
        // 0x0042e590 / 0x0046ede0: uses raw, unclamped system murk.
        let starLevel = MurkFog.backgroundLevel(murk: max(0, world.systemMurk))
        let starAlpha = starLevel == 0 ? 1 : CGFloat(starLevel) / 32
        for layer in starLayers {
            layer.container.isHidden = world.systemMurk < 0
            layer.container.alpha = starAlpha
        }
        murkFog?.isHidden = true
        for node in planetNodes {
            if let sprite = node as? SKSpriteNode { applyMurk(to: sprite, at: node.position) }
        }
    }

    private func applyMurk(to sprite: SKSpriteNode, at point: CGPoint) {
        let level = MurkFog.level(murk: currentMurk, dx: Double(point.x - murkOrigin.x),
                                  dy: Double(point.y - murkOrigin.y))
        if level == 0 {
            if sprite.userData?["murk"] != nil { sprite.colorBlendFactor = 0; sprite.userData?["murk"] = nil }
            return
        }
        guard sprite.colorBlendFactor == 0 || sprite.userData?["murk"] != nil else { return }
        let c = world.systemBackgroundColor
        sprite.color = SKColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                               blue: CGFloat(c.b) / 255, alpha: 1)
        sprite.colorBlendFactor = CGFloat(level) / 32
        if sprite.userData == nil { sprite.userData = NSMutableDictionary() }
        sprite.userData?["murk"] = true
    }

    /// Swaps the world in place so scene and keyboard focus survive; `commit` runs once. `fastJump`: class Flags2 0x0020 or ModType 37. `speed` (ModType 22) only affects `quickHyperjump`.
    func beginJump(to destSystemID: Int, outboundHeading: Double, instant fastJump: Bool,
                   speed: Double = 1, commit: @escaping () -> Void) {
        guard jumpPhase == .none, world != nil else { return }
        cancelAutoLand()                       // a jump overrides any landing autopilot
        jumpDestSystemID = destSystemID
        jumpArriveGateID = nil                 // ordinary hyperjump: arrive from hyperspace
        jumpOutboundHeading = outboundHeading
        jumpInstant = fastJump
        jumpSpeed = max(1, speed)
        jumpCommit = commit
        jumpCommitted = false
        jumpClock = 0
        jumpStreaks?.zRotation = -CGFloat(outboundHeading + viewRotation)   // camera space
        if settings.enhancements.quickHyperjump {
            quickJump = QuickHyperjump(outboundHeading: outboundHeading, instant: fastJump, speed: speed)
            jumpPhase = fastJump ? .accelerate : .align
            jumpArriveFade = QuickHyperjump.arriveFadeSeconds
            // A loop so it can be cut at commit.
            audio?.startHyperspaceCharge()
        } else {
            if hyperspaceCueTicks60 == nil { hyperspaceCueTicks60 = galaxy?.hyperspaceWarpUpSoundTicks60 }
            let multiplier = galaxy?.jumpDurationMultiplier(hull: world.player.shipTypeID) ?? 1.3
            world.playerJump = PlayerHyperjump(bearing: outboundHeading, fastJump: fastJump,
                                               soundTicks60: hyperspaceCueTicks60 ?? 0,
                                               soundTicks60X2: galaxy?.hyperspaceWarpUp2xSoundTicks60,
                                               multiplier: multiplier)
            jumpPhase = .engaged
            jumpSpinUpStarted = false
            jumpArriveFade = (settings.ceHyperspaceLook || settings.noHyperspaceEffects) ? 0.1 : 1.5
            warnStrandedFighters()
        }
        Log.scene.debug("beginJump -> system \(destSystemID) heading \(outboundHeading, format: .fixed(precision: 2)) fastJump=\(fastJump)")
    }

    func attachedShipsTravelDays() -> Int {
        guard let galaxy, world != nil else { return 0 }
        return world.attachedShipsTravelDays(galaxy: galaxy)
    }

    /// STR# 2002 #160-163 (FL-23); class Flags2 0x0010 exempts.
    private func warnStrandedFighters() {
        guard let game = galaxy?.game, let line = world.strandedFighterWarning(game: game) else { return }
        hud?.post(line)
    }

    func beginGateJump(toSystem systemID: Int, arriveAtGate destGateID: Int, commit: @escaping () -> Void) {
        guard jumpPhase == .none, world != nil else { return }
        cancelAutoLand()
        jumpDestSystemID = systemID
        jumpArriveGateID = destGateID
        jumpOutboundHeading = world.player.angle
        jumpInstant = true
        jumpSpeed = 1
        jumpArriveFade = 0.35
        jumpCommit = commit
        jumpCommitted = false
        jumpClock = 0
        world.player.velocity = Vec2()      // you're sitting on the gate — no run-up
        quickJump = QuickHyperjump(flashOnly: jumpOutboundHeading)
        jumpPhase = .flash                   // straight to the white-out; no maneuver
        // The original plays only Warp out for gates (0x00456480).
        Log.scene.debug("beginGateJump -> system \(systemID), emerge at gate \(destGateID)")
    }

    private func stepJump(_ dt: Double) -> ControlIntent {
        defer {
            // The fill is still painted, in black (0x00872384).
            jumpFlash?.color = settings.noHyperspaceEffects ? .black : .white
        }
        jumpClock += dt
        let p = world.player
        var intent = ControlIntent()

        switch jumpPhase {
        case .none:
            break

        case .engaged:
            guard let jump = world.playerJump else { jumpPhase = .none; break }
            clearCannotJumpOverlays()                  // every tick the jump timer runs (FL-23)
            if jump.phase == .spinUp, !jumpSpinUpStarted {
                jumpSpinUpStarted = true
                audio?.startWarpUp(multiplier: jump.multiplier, x2: jump.cueX2 == true)   // the hull's multiplier; snd 129 under the x2 flag
            }
            if jump.phase == .spinUp, jump.warpUpCut {
                audio?.stopWarpUp()                    // cut at 350 / multiplier (FL-04)
            }
            // The original draws no streaks: just the ship's step (min(progress, 50) px/tick, 0x0044d371) and parallax dust (0x0042e590). Mac fade to white past progress 55.
            if !settings.ceHyperspaceLook, !settings.noHyperspaceEffects, jump.fadeTriggered {
                jumpFlash?.isHidden = false
                let cap: CGFloat = settings.reduceFlashing ? 0.45 : 1.0
                jumpFlash?.alpha = min(cap, (jumpFlash?.alpha ?? 0) + CGFloat(dt / 1.5) * cap)
            }
            switch jump.phase {
            case .fired:
                jumpCommitted = true
                audio?.stopWarpUp()
                // UI-11.
                lastJumpAbandonedFighters = world.returnJumpingFighters()
                jumpCommit?()                          // app model: fuel, route, days, pilot
                reloadSystem(to: jumpDestSystemID, outboundHeading: jumpOutboundHeading,
                             arriveAtGate: jumpArriveGateID)
                lastJumpAbandonedFighters = 0
                jumpFlash?.isHidden = false
                jumpFlash?.alpha = settings.reduceFlashing ? 0.45 : 1.0   // the boom frame
                enterJumpPhase(.arrive)
            case .collapsed:
                // STR# 2002 #35.
                world.playerJump = nil
                audio?.stopWarpUp()
                audio?.play(.hyperspaceArrive)
                hud?.post(galaxy?.game.stringList(2002)?.string(at: 35)
                          ?? "Ship disabled - hyperspace field collapsed.")
                jumpFlash?.isHidden = false
                jumpFlash?.alpha = settings.reduceFlashing ? 0.45 : 1.0
                jumpArriveFade = 0.1
                jumpCommit = nil
                enterJumpPhase(.arrive)
            case .brake, .spinUp:
                break
            }

        case .align, .accelerate, .flash:
            let frame = quickJump.step(dt: dt, player: p)
            intent = frame.intent
            switch quickJump.phase {
            case .align: jumpPhase = .align
            case .accelerate: jumpPhase = .accelerate
            case .flash: jumpPhase = .flash
            }
            if let intensity = frame.streakIntensity {
                showJumpStreaks(intensity: CGFloat(intensity), stretch: CGFloat(frame.streakStretch))
            }
            if let t = frame.flash {
                jumpFlash?.isHidden = false
                jumpFlash?.alpha = CGFloat(t) * (settings.reduceFlashing ? 0.45 : 1.0)
            }
            if frame.commit {
                jumpCommitted = true
                audio?.stopHyperspaceCharge()          // jump commits here — the charge sound stops with it
                jumpCommit?()                          // app model: spend fuel, advance route, follow pilot, save
                reloadSystem(to: jumpDestSystemID, outboundHeading: jumpOutboundHeading,
                             arriveAtGate: jumpArriveGateID)
                enterJumpPhase(.arrive)
            }

        case .arrive:
            let fade = max(jumpArriveFade, 0.001)
            let t = min(1, jumpClock / fade)
            jumpFlash?.alpha = CGFloat(1 - t) * (settings.reduceFlashing ? 0.45 : 1.0)
            jumpStreaks?.alpha = CGFloat((1 - t) * 0.6)
            if jumpClock > fade {
                jumpFlash?.isHidden = true
                jumpFlash?.alpha = 0
                jumpStreaks?.isHidden = true
                jumpStreaks?.alpha = 0
                jumpPhase = .none
                jumpCommit = nil
            }
        }
        return intent
    }

    private func enterJumpPhase(_ phase: JumpPhase) {
        jumpPhase = phase
        jumpClock = 0
    }

    private func showJumpStreaks(intensity: CGFloat, stretch: CGFloat) {
        guard let streaks = jumpStreaks else { return }
        if settings.noHyperspaceEffects { streaks.isHidden = true; return }
        streaks.isHidden = false
        streaks.alpha = intensity * 0.7
        streaks.yScale = stretch
    }

    /// In place, no host rebuild, so scene and keyboard focus survive. FL-13 / OS-06 placement.
    private func reloadSystem(to systemID: Int, outboundHeading: Double, arriveAtGate gateID: Int? = nil) {
        guard let galaxy else {
            Log.scene.error("reloadSystem(\(systemID)): no galaxy — cannot load the destination system")
            return
        }
        let game = galaxy.game
        let player = world.player
        var tuning = CombatTuning.default; tuning.playerDamageScale = settings.difficulty.playerDamageScale
        let (w, gx) = GameSession.makeWorld(game: game, systemID: systemID, player: player, galaxy: galaxy, combatTuning: tuning,
                                            seed: currentWorldSeed(systemID: systemID),
                                            spawnModel: settings.systemAliveness.spawnModel,
                                            enhancements: settings.enhancements,
                                            configure: { [unowned self] in self.configureNewWorld($0, settings: settings) })
        persistOutgoingDefenseState()
        carryEscortsThroughJump()
        applyDefenseState(w, systemID: systemID)
        // AI-14: player +0x94.
        lastArrivalBearing = outboundHeading + .pi
        w.previousSystemBearing = lastArrivalBearing

        let ctx = w.systemContext
        var arrivalGate: StellarBody?
        lastArrivalGateID = gateID
        if let gateID, let gate = ctx.bodies.first(where: { $0.id == gateID }) {
            // OS-06: at the gate, facing its emergence angle (else random), half top speed.
            arrivalGate = gate
            let ang = gate.gateEmergeAngle ?? Double(w.rng.range(360)) * .pi / 180
            player.position = gate.position
            player.angle = ang
            player.velocity = Vec2.heading(ang) * (w.effectiveMaxSpeed(of: player) * 0.5)
            player.entryOverspeed = 0
            player.entryOverspeedDecayPerSec = 0
        } else {
            w.placePlayerAtHyperspaceArrival(bearing: outboundHeading)
        }
        player.currentTargetID = nil
        player.wantsToDepart = false

        self.world = w
        self.galaxy = gx
        self.systemID = systemID

        self.planetVisuals = makePlanetVisuals(systemID: systemID, game: game)
        clearSystemNodes()
        // Open before `buildPlanets`, which reads `openGateIDs`.
        if let arrivalGate { openGateIDs.insert(arrivalGate.id) }
        buildPlanets()
        if let arrivalGate { closeGateAfterArrival(arrivalGate.id) }

        let scenePos = CGPoint(x: player.position.x, y: player.position.y)
        shipNode.position = scenePos
        snapCamera(shipAt: scenePos)
        systemName = game.system(systemID)?.displayName ?? ""
        hud?.systemName = systemName
        audio?.play(.hyperspaceArrive)
        jumpArriveGateID = nil
        Log.scene.debug("reloadSystem: now in \(self.systemName) [\(systemID)], \(w.npcs.count) NPCs")
        onSystemReloaded?(systemID)
    }

    #if os(macOS)

    var editorWorld: World? { world }
    var editorGalaxy: Galaxy? { galaxy }
    var editorSystemID: Int { systemID }
    func editorSetPlayerVisible(_ visible: Bool) { shipNode?.isHidden = !visible }
    func editorReloadSystem(to destSystemID: Int) {
        reloadSystem(to: destSystemID, outboundHeading: 0)
    }
    /// Drops id-keyed texture caches. Player ship isn't rebuilt; rebuild the host if it changed.
    func editorAdoptGalaxy(_ newGalaxy: Galaxy) {
        galaxy = newGalaxy
        debrisPodFrames = nil
        weaponGraphicCache = [:]; boomFrameCache = [:]; weaponTrailCache = [:]; weaponLightningCache = [:]
        weaponBeamGraphicCache = [:]; weaponCoronaTextureCache = [:]; weaponUsesShipSpriteCache = [:]
        cicnTextureCache = [:]; asteroidTextureCache = [:]; freeflightTextureCache = [:]
        npcTextureCache = [:]; npcEngineGlowCache = [:]; npcShieldCache = [:]
        npcLightCache = [:]; npcWeaponGlowCache = [:]; npcAltCache = [:]
        smokeFrameCache = [:]; smokeSetCache = [:]
    }
    #endif

    private func closeGateAfterArrival(_ gateID: Int) {
        guard let node = planetNodeByID[gateID] else { return }
        let isWormhole = planetVisuals.first { $0.id == gateID }?.isWormhole ?? false
        if !isWormhole {
            node.run(.sequence([.wait(forDuration: 1.5), .run { [weak self] in
                self?.openGateIDs.remove(gateID)
                self?.clearGateGlow(gateID)
            }]))
        }
    }

    /// A takeoff may follow a shipyard visit, so `player` and textures are rebuilt. No host teardown.
    func reloadForDeparture(spobID: Int, player: Ship, textures: [SKTexture], engineTextures: [SKTexture],
                            shieldTextures: [SKTexture] = [],
                            lightTextures: [SKTexture] = [], weaponGlowTextures: [SKTexture] = [],
                            altTextures: [SKTexture] = [],
                            hullAnim: HullAnim = HullAnim()) {
        guard let galaxy else {
            Log.scene.error("reloadForDeparture(\(spobID)): no galaxy — cannot reload the system")
            return
        }
        let game = galaxy.game
        var tuning = CombatTuning.default; tuning.playerDamageScale = settings.difficulty.playerDamageScale
        let (w, gx) = GameSession.makeWorld(game: game, systemID: systemID, player: player, galaxy: galaxy, combatTuning: tuning,
                                            seed: currentWorldSeed(systemID: systemID),
                                            spawnModel: settings.systemAliveness.spawnModel,
                                            enhancements: settings.enhancements,
                                            configure: { [unowned self] in self.configureNewWorld($0, settings: settings) })
        persistOutgoingDefenseState()
        applyDefenseState(w, systemID: systemID)
        w.previousSystemBearing = lastArrivalBearing

        // 0x00455e10: at the stellar centre, at rest, random heading, shields and armor refilled.
        let ctx = w.systemContext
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
        player.wantsToDepart = false

        self.world = w
        self.galaxy = gx

        self.rotationTextures = textures
        self.engineGlowTextures = engineTextures
        self.shieldTextures = shieldTextures
        self.lightTextures = lightTextures
        self.weaponGlowTextures = weaponGlowTextures
        self.altTextures = altTextures
        self.hullAnim = hullAnim
        self.lastPlayerShield = -1
        self.shieldFlare = 0
        self.weaponGlowFlare = 0
        self.animClock = 0
        self.blinkClock = 0
        self.playerBank = BankTracker()
        shipNode?.removeFromParent()
        buildShip()
        self.planetVisuals = makePlanetVisuals(systemID: systemID, game: game)
        clearSystemNodes()
        buildPlanets()

        // Leaving a planet is silent in the original.
        let scenePos = CGPoint(x: player.position.x, y: player.position.y)
        shipNode.position = scenePos
        snapCamera(shipAt: scenePos)
        applyEntrance(.launch, to: shipNode, at: scenePos, heading: player.angle)
        Log.scene.debug("reloadForDeparture: launched from spob \(spobID) in \(self.systemName) [\(self.systemID)], \(w.npcs.count) NPCs")
    }

    private func updateAnimatedStellars(_ dt: TimeInterval) {
        guard planetVisuals.contains(where: \.isAnimated) else { return }
        let ticks = dt * 30
        for i in planetVisuals.indices where planetVisuals[i].animator != nil {
            let p = planetVisuals[i]
            guard let sprite = planetNodeByID[p.id] as? SKSpriteNode else { continue }
            let destroyed = destroyedStellarIDs.contains(p.id)
            let sheet = destroyed && !p.destroyedFrames.isEmpty ? p.destroyedFrames : p.frames
            // Animate iff destroyed == Flags2 0x0080.
            guard destroyed == p.animatesOnlyWhenDestroyed, sheet.count > 1 else {
                if let first = sheet.first { sprite.texture = first }
                world.stellarFrames[p.id] = 0
                continue
            }
            let engaged = p.animator?.isGate == true && gateIsEngaged(p)
            let frame = planetVisuals[i].animator!.step(ticks: ticks, engaged: engaged) { Int.random(in: 0..<max(1, $0)) }
            world.stellarFrames[p.id] = frame
            if frame < sheet.count { sprite.texture = sheet[frame] }
        }
    }

    /// Engaged: player transiting, a ship leaving (AI state 0x15), or one inbound (0x01/0x14) within 2× sheet width (1.1× that past the transition frame).
    private func gateIsEngaged(_ p: PlanetVisual) -> Bool {
        if gateTransitSpobID == p.id { return true }
        guard let world, let a = p.animator else { return false }
        let past = a.current >= a.transitionFrame
        let reach = Double(p.radius * 4) * (past ? 1.1 : 1)
        for npc in world.npcs where npc.isAlive && !npc.disabled {
            guard let rec = world.originalAI.record(for: npc.entityID) else { continue }
            if rec.state == OriginalAIState.gateEmerge, rec.secondary.stellarID == p.id { return true }
            if rec.state == OriginalAIState.travel || rec.state == OriginalAIState.gateEntry,
               rec.secondary.stellarID == p.id,
               abs(npc.position.x - Double(p.position.x)) < reach,
               abs(npc.position.y - Double(p.position.y)) < reach { return true }
        }
        return false
    }

    static func stellarAnimation(spob: SpobRes, sheet: SpriteSheet?, destroyed: SpriteSheet?)
        -> (frames: [SKTexture], destroyedFrames: [SKTexture], animator: StellarAnimator?) {
        func textures(_ s: SpriteSheet?) -> [SKTexture] {
            guard let s, s.frameCount > 1 else { return [] }
            return SpriteTextures.allFrames(from: s)
        }
        let frames = textures(sheet), wreck = textures(destroyed)
        let count = max(frames.count, wreck.count)
        guard count > 1 else { return ([], [], nil) }
        let animator = StellarAnimator(frameCount: count, delay: max(0, spob.animationDelay),
                                       bias: spob.frame0Bias, flags2: spob.flags2, custPic: spob.landingPictID)
        return (frames, wreck, animator)
    }

    private func makePlanetVisuals(systemID: Int, game: NovaGame) -> [PlanetVisual] {
        game.stellarObjects(in: systemID).map { entry in
            let tex = entry.sprite.flatMap { SpriteTextures.rotationFrames(from: $0, rotationCount: 1).first }
            let radius = CGFloat(entry.sprite?.frameWidth ?? 48) / 2
            // spöb Y is +y down; flip.
            let anim = Self.stellarAnimation(spob: entry.spob, sheet: entry.sprite, destroyed: game.spobDestroyedSprite(entry.spob.id))
            var v = PlanetVisual(id: entry.spob.id, name: entry.spob.name,
                                 position: CGPoint(x: entry.spob.x, y: -entry.spob.y),
                                 texture: tex, radius: radius,
                                 government: entry.spob.government,
                                 isUninhabited: entry.spob.isUninhabited,
                                 isHypergate: entry.spob.isHypergate,
                                 isWormhole: entry.spob.isWormhole)
            v.frames = anim.frames
            v.destroyedFrames = anim.destroyedFrames
            v.animator = anim.animator
            v.animatesOnlyWhenDestroyed = entry.spob.animatesOnlyWhenDestroyed
            return v
        }
    }

    private func clearSystemNodes() {
        landingClearance.removeAll()
        landingRequestID = nil
        quoteBroadcaster.reset()
        for n in planetNodes { n.removeFromParent() }
        planetNodes.removeAll()
        planetNodeByID.removeAll()
        openGateIDs.removeAll()
        for (_, n) in npcNodes { n.container.removeFromParent() }
        npcNodes.removeAll()
        for n in projectileNodes { n.removeFromParent() }
        projectileNodes.removeAll()
        // Must reset with the pool, or the next hide loop runs out of bounds.
        projectileVisibleCount = 0
        for (_, n) in asteroidNodes { n.container.removeFromParent() }
        asteroidNodes.removeAll()
        for (_, n) in freeflightNodes { n.container.removeFromParent() }
        freeflightNodes.removeAll()
        effectsLayer.removeAllChildren()
        beamNodes.removeAll()
        lightningNodes.removeAll()
        activeFlashes.removeAll()
        flashPool.removeAll()
        activeParticles.removeAll()
        particlePool.removeAll()
        for p in smokePuffs { p.node.removeFromParent() }
        smokePuffs.removeAll()
        activeAnims.removeAll()
        animPool.removeAll()
        for (_, n) in aiLabelNodes { n.removeFromParent() }
        aiLabelNodes.removeAll()
        pendingEntrance.removeAll()
        // Entity ids restart with each World.
        escortRecordByEntity.removeAll()
        selectedPlanetID = nil
        shipBracket.isHidden = true
        planetBracket.isHidden = true
    }

    /// For memory pressure only; normal jumps keep these warm.
    func evictTextureCaches() {
        npcTextureCache.removeAll()
        npcEngineGlowCache.removeAll()
        npcShieldCache.removeAll()
        asteroidTextureCache.removeAll()
        freeflightTextureCache.removeAll()
        weaponGraphicCache.removeAll()
        weaponBeamGraphicCache.removeAll()
        weaponCoronaTextureCache.removeAll()
    }


    private func applyEntrance(_ fx: EntranceFX, to container: SKNode, at point: CGPoint, heading: Double) {
        switch fx {
        case .warpIn:
            // The original draws nothing on hyperspace arrival (0x0041c710).
            break
        case .launch:
            container.alpha = 0
            container.setScale(0.08)
            container.run(.group([.fadeIn(withDuration: 0.4),
                                  .scale(to: 1.0, duration: 0.5)]))
        }
    }

    /// The original just deactivates the ship, no effect (0x00433050, mode 0x04).
    private func warpOutNode(id: Int, at point: CGPoint, heading: Double) {
        detachNPCNode(id)?.removeFromParent()
    }

    private func landNode(id: Int, spobID: Int, at point: CGPoint) {
        guard let container = detachNPCNode(id) else { return }
        let target = planetVisuals.first { $0.id == spobID }.map { $0.position } ?? point
        effectsLayer.addChild(container)
        container.run(.sequence([.group([.move(to: target, duration: 0.5),
                                         .scale(to: 0.05, duration: 0.5),
                                         .fadeOut(withDuration: 0.5)]),
                                 .removeFromParent()]))
    }

    /// 0x00428340: emerging (state 0x15) invisible until its 60-tick timer hits 16, then white fades over 16; entering (mode 0x17) whitens over 16. Run after `applyMurk`.
    private func applyGateFade(to n: NPCNode, entityID: Int) {
        guard let fade = world.originalAI.record(for: entityID)?.gateFade else {
            if n.container.isHidden { n.container.isHidden = false }
            return
        }
        n.container.isHidden = fade.hidden
        guard !fade.hidden, fade.white > 0, let hull = n.sprite else { return }
        hull.color = .white
        hull.colorBlendFactor = CGFloat(fade.white)
        if hull.userData == nil { hull.userData = NSMutableDictionary() }
        hull.userData?["murk"] = true
    }

    private func spawnDisableFlash(at point: CGPoint) {
        let ring = SKShapeNode(circleOfRadius: 14)
        ring.position = point
        ring.strokeColor = SKColor(red: 0.6, green: 0.8, blue: 1.0, alpha: 0.9)
        ring.fillColor = .clear
        ring.lineWidth = 2
        ring.blendMode = .add
        ring.zPosition = 13
        effectsLayer.addChild(ring)
        ring.run(.sequence([.group([.scale(to: 2.0, duration: 0.3),
                                    .fadeOut(withDuration: 0.3)]),
                            .removeFromParent()]))
    }

    private func detachNPCNode(_ id: Int) -> SKNode? {
        guard let n = npcNodes.removeValue(forKey: id) else { return nil }
        n.thruster?.isHidden = true
        n.engineGlow?.isHidden = true
        n.healthBar?.isHidden = true
        n.container.removeFromParent()
        return n.container
    }

    private func npcHullFog(_ n: NPCNode) -> Int {
        MurkFog.level(murk: currentMurk, dx: Double(n.container.position.x - murkOrigin.x),
                      dy: Double(n.container.position.y - murkOrigin.y))
    }

    private func updateNPCThruster(_ n: NPCNode, npc: Ship) {
        // NPC intent isn't visible, so infer thrust from forward speed.
        let heading = (sin(npc.angle), cos(npc.angle))
        let forward = npc.velocity.x * heading.0 + npc.velocity.y * heading.1
        let active = npc.velocity.length > npc.stats.maxSpeed * 0.25 && forward > 0

        if let glow = n.engineGlow {
            glow.isHidden = !active
            if active {
                let target: CGFloat = .random(in: 0.55...0.8)
                n.thrusterAlpha = n.thrusterAlpha * 0.85 + target * 0.15
                // 0x00428340.
                let fog = npcHullFog(n)
                let cap = CGFloat(Int(32 - Double(fog) * 1.5)) / 32
                glow.alpha = max(0, min(n.thrusterAlpha, cap)) * (1 - CGFloat(fog) / 32)
            }
            n.thruster?.isHidden = true
            return
        }
        guard let thruster = n.thruster else { return }
        thruster.isHidden = !active || !settings.modernHUD
        guard active, settings.modernHUD else { return }
        let tail = CGPoint(x: sin(npc.angle) * -Double(n.radius) * 0.7,
                           y: cos(npc.angle) * -Double(n.radius) * 0.7)
        thruster.position = tail
        thruster.zRotation = -CGFloat(npc.angle)
        let target: CGFloat = .random(in: 0.6...0.9)
        n.thrusterAlpha = n.thrusterAlpha * 0.85 + target * 0.15
        thruster.alpha = n.thrusterAlpha
    }

    private func updateNPCHealth(_ n: NPCNode, npc: Ship) {
        guard let holder = n.healthBar, let shieldFill = n.shieldFill, let armorFill = n.armorFill else { return }
        // Check both, or pure shield damage never redraws.
        if npc.shield == n.lastBarShield && npc.armor == n.lastBarArmor { return }
        n.lastBarShield = npc.shield
        n.lastBarArmor = npc.armor
        holder.isHidden = settings.shipBarPosition == .off
        n.shieldRow?.isHidden = npc.maxShield <= 0
        shieldFill.xScale = CGFloat(max(0.001, min(1, npc.shieldFraction)))
        let armorFrac = max(0, min(1, npc.armorFraction))
        armorFill.xScale = CGFloat(max(0.001, armorFrac))
        armorFill.color = SKColor(red: CGFloat(1 - armorFrac) * 0.9 + 0.1,
                                  green: CGFloat(armorFrac) * 0.9,
                                  blue: 0.25, alpha: 1)
    }

    private static let barRowHeight: CGFloat = 3

    private func barOffsetY(radius: CGFloat) -> CGFloat {
        let clearance = radius + 8 + (Self.barRowHeight + 1) / 2
        switch settings.shipBarPosition {
        case .above, .off: return clearance
        case .below:       return -clearance
        }
    }

    func applyDisplaySettings(_ newSettings: GameSettings) {
        let filterChanged = newSettings.smoothSprites != settings.smoothSprites
        let zoomChanged = newSettings.cameraZoom != settings.cameraZoom
        let liveChanged = newSettings.hdGraphics != settings.hdGraphics
            || newSettings.hullPresentation != settings.hullPresentation
            || newSettings.modelDetail != settings.modelDetail
            || newSettings.liveLighting != settings.liveLighting
        settings = newSettings
        HDGraphics.shared.update(settings: newSettings)   // HD art applies to ships/planets built from now on
        if liveChanged {   // live hulls rebuild next frame with the new settings
            dropAllLiveHulls()
            liveBudget = LiveHullBudget(ceiling: HDGraphics.liveCeiling)
        }
        if zoomChanged { cameraNode.setScale(cameraZoom) }
        controllerInput?.deadzone = Float(settings.stickDeadzone)   // live "Stick dead zone"
        Haptics.enabled = settings.hapticsEnabled
        applyColorblindFilter()
        #if os(macOS)
        if !settings.mouseAiming { input?.mouse.desiredHeading = nil }   // clear stale mouse-aim
        #endif
        #if os(iOS)
        updateTiltActive()
        #endif
        for node in planetNodes {
            node.childNode(withName: "planetLabel")?.isHidden = !settings.showPlanetLabels
        }
        for (_, n) in npcNodes {
            guard let holder = n.healthBar else { continue }
            holder.position = CGPoint(x: 0, y: barOffsetY(radius: n.radius))
            if settings.shipBarPosition == .off {
                holder.isHidden = true
            } else {
                n.lastBarArmor = -1   // force updateNPCHealth to re-evaluate visibility
            }
        }
        if filterChanged { applySpriteFiltering(to: self) }
    }

    /// `SKScene` is an `SKEffectNode`, so one `filter` covers the frame. Each mode moves the confused colour difference onto a visible channel.
    #if os(iOS)
    private func updateTiltActive() {
        if settings.controlScheme == .tilt { tiltInput?.start() }
        else { tiltInput?.stop() }
    }
    #endif

    private func applyColorblindFilter() {
        guard settings.colorblindMode != .none else {
            shouldEnableEffects = false
            filter = nil
            return
        }
        let f = CIFilter(name: "CIColorMatrix")
        let keys = ["inputRVector", "inputGVector", "inputBVector", "inputAVector"]
        if let rows = ColorblindFilter(rawValue: settings.colorblindMode.rawValue)?.matrixRows {
            for (row, key) in zip(rows, keys) {
                f?.setValue(CIVector(x: CGFloat(row[0]), y: CGFloat(row[1]), z: CGFloat(row[2]), w: CGFloat(row[3])), forKey: key)
            }
        }
        filter = f
        shouldEnableEffects = true
    }

    private func applySpriteFiltering(to node: SKNode) {
        if let sprite = node as? SKSpriteNode { sprite.texture?.filteringMode = filterMode(for: sprite.texture) }
        for child in node.children { applySpriteFiltering(to: child) }
    }


    /// px. No-jump radius, changed by the hyperspace dist mod outfit (ModType 23).
    var hyperspaceNoJumpRadius: Double = 1000

    var isClearOfNoJumpZone: Bool {
        world?.isClearOfNoJumpZone(radius: hyperspaceNoJumpRadius) ?? true
    }

    func canEnterHyperspace() -> Bool {
        guard let w = world else { return false }
        switch w.hyperspaceRefusal(noJumpRadius: hyperspaceNoJumpRadius) {
        case nil:
            clearCannotJumpOverlays()
            return true
        case .silent?:
            return false     // wreck, escape pod, disabled ship or tractor lock (FL-04)
        case .tooCloseToCentre?:
            break
        }
        // STR# 2002 #42.
        hud?.post(galaxy?.game.stringList(2002)?.string(at: 42) ?? "")
        return false
    }

    /// FL-23 (0x0044aa70): clears #42, #36, #30, #31.
    func clearCannotJumpOverlays() {
        guard let strings = galaxy?.game.stringList(2002) else { return }
        hud?.dismissMessage(ifAnyOf: [42, 36, 30, 31].compactMap { strings.string(at: $0) })
    }

    private func asteroidTextures(for roidTypeID: Int) -> [SKTexture] {
        if let cached = asteroidTextureCache[roidTypeID] { return cached }
        var textures: [SKTexture] = []
        if let sheet = galaxy?.game.asteroidSprite(roidTypeID) {
            textures = SpriteTextures.rotationFrames(from: sheet)
        }
        asteroidTextureCache[roidTypeID] = textures
        return textures
    }

    private func npcTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcTextureCache[shipTypeID] { return cached }
        let textures = Self.npcHullFrames(shipTypeID, game: galaxy?.game)
        npcTextureCache[shipTypeID] = textures
        return textures
    }

    // Static and thread-safe so `warmNPCArt` can run these off main.

    private static func npcHullFrames(_ shipTypeID: Int, game: NovaGame?) -> [SKTexture] {
        guard shipTypeID >= 128, let sheet = game?.shipSprite(shipTypeID) else { return [] }
        return SpriteTextures.allFrames(from: sheet)
    }

    private static func npcEngineGlowFrames(_ shipTypeID: Int, game: NovaGame?) -> [SKTexture] {
        guard shipTypeID >= 128, !hullHidesOverlay(shipTypeID, \.engineSpriteID, game: game),
              let sheet = game?.engineGlowSprite(shipTypeID) else { return [] }
        return SpriteTextures.allFrames(from: sheet)
    }

    private static func npcLightFrames(_ shipTypeID: Int, game: NovaGame?, runningLights: Bool) -> [SKTexture] {
        guard shipTypeID >= 128, runningLights, !hullHidesOverlay(shipTypeID, \.lightSpriteID, game: game),
              let sheet = game?.lightSprite(shipTypeID) else { return [] }
        return SpriteTextures.allFrames(from: sheet)
    }

    private static func npcAltFrames(_ shipTypeID: Int, game: NovaGame?) -> [SKTexture] {
        guard shipTypeID >= 128, !hullHidesOverlay(shipTypeID, \.altSpriteID, game: game),
              let sheet = game?.altSprite(shipTypeID) else { return [] }
        return SpriteTextures.allFrames(from: sheet)
    }

    private static func npcWeaponGlowFrames(_ shipTypeID: Int, game: NovaGame?, weaponEffects: Bool) -> [SKTexture] {
        guard shipTypeID >= 128, weaponEffects, !hullHidesOverlay(shipTypeID, \.weaponGlowSpriteID, game: game),
              let sheet = game?.weaponGlowSprite(shipTypeID) else { return [] }
        return SpriteTextures.allFrames(from: sheet)
    }

    private static func npcShieldFrames(_ shipTypeID: Int, game: NovaGame?) -> [SKTexture] {
        guard shipTypeID >= 128 else { return [] }
        if let sheet = game?.shieldSprite(shipTypeID) { return SpriteTextures.rotationFrames(from: sheet) }
        if let base = game?.shan(shipTypeID)?.baseSpriteID,
           let hd = HDGraphics.shared.shieldFrames(baseSpriteID: base) { return hd }
        return []
    }

    /// Builds new hulls' art in parallel; serial builds stalled the first frame.
    private func warmNPCArt(for shipTypeIDs: [Int]) {
        guard shipTypeIDs.count > 1 else { return }   // one hull gains nothing from fanning out
        let game = galaxy?.game
        let runningLights = settings.runningLights, weaponEffects = settings.weaponEffects
        typealias Art = (hull: [SKTexture], glow: [SKTexture], light: [SKTexture],
                         alt: [SKTexture], weaponGlow: [SKTexture], shield: [SKTexture])
        var built = [Art?](repeating: nil, count: shipTypeIDs.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: shipTypeIDs.count) { i in
            let id = shipTypeIDs[i]
            let art: Art = (Self.npcHullFrames(id, game: game),
                            Self.npcEngineGlowFrames(id, game: game),
                            Self.npcLightFrames(id, game: game, runningLights: runningLights),
                            Self.npcAltFrames(id, game: game),
                            Self.npcWeaponGlowFrames(id, game: game, weaponEffects: weaponEffects),
                            Self.npcShieldFrames(id, game: game))
            lock.lock(); built[i] = art; lock.unlock()
        }
        for (i, id) in shipTypeIDs.enumerated() {
            guard let art = built[i] else { continue }
            if npcTextureCache[id] == nil { npcTextureCache[id] = art.hull }
            if npcEngineGlowCache[id] == nil { npcEngineGlowCache[id] = art.glow }
            if npcLightCache[id] == nil { npcLightCache[id] = art.light }
            if npcAltCache[id] == nil { npcAltCache[id] = art.alt }
            if npcWeaponGlowCache[id] == nil { npcWeaponGlowCache[id] = art.weaponGlow }
            if npcShieldCache[id] == nil { npcShieldCache[id] = art.shield }
        }
    }

    private func npcEngineGlowTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcEngineGlowCache[shipTypeID] { return cached }
        let textures = Self.npcEngineGlowFrames(shipTypeID, game: galaxy?.game)
        npcEngineGlowCache[shipTypeID] = textures
        return textures
    }

    private func npcLightTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcLightCache[shipTypeID] { return cached }
        let textures = Self.npcLightFrames(shipTypeID, game: galaxy?.game, runningLights: settings.runningLights)
        npcLightCache[shipTypeID] = textures
        return textures
    }

    private func npcAltTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcAltCache[shipTypeID] { return cached }
        let textures = Self.npcAltFrames(shipTypeID, game: galaxy?.game)
        npcAltCache[shipTypeID] = textures
        return textures
    }

    private func npcWeaponGlowTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcWeaponGlowCache[shipTypeID] { return cached }
        let textures = Self.npcWeaponGlowFrames(shipTypeID, game: galaxy?.game, weaponEffects: settings.weaponEffects)
        npcWeaponGlowCache[shipTypeID] = textures
        return textures
    }

    private func npcShieldTextures(for shipTypeID: Int) -> [SKTexture] {
        if let cached = npcShieldCache[shipTypeID] { return cached }
        let textures = Self.npcShieldFrames(shipTypeID, game: galaxy?.game)
        npcShieldCache[shipTypeID] = textures
        return textures
    }

    /// Broader than `isHostileToPlayer`: anything attacking reads hostile. Uses the engine's test so radar and target-hostile agree.
    private func isEffectivelyHostileToPlayer(_ npc: Ship) -> Bool {
        if isEntityAttackingPlayer(npc.entityID) { return true }
        return world.isEffectivelyHostileToPlayer(npc)
    }

    /// 0x00465f00.
    static func iffColor(_ c: World.IFFClass) -> Color {
        switch c {
        case .disabled: return Color(red: 0.25, green: 0.25, blue: 0.25)
        case .threat:   return Color(red: 1, green: 0, blue: 0)
        case .squad:    return Color(red: 0, green: 1, blue: 0)
        case .other:    return Color(red: 0, green: 0, blue: 1)
        }
    }

    private func relationship(for npc: Ship) -> RadarRelationship {
        if npc.disabled { return .disabled }
        // Own escorts and their fighters are friendly; check before hostility.
        if world.isPlayerEscort(npc) { return .friendlyOrOwned }
        if isEffectivelyHostileToPlayer(npc) { return .hostile }
        if npc.government == world.player.government
            || world.diplomacy?.areAllied(npc.government, world.player.government) == true {
            return .friendlyOrOwned
        }
        return .neutral
    }

    private func relationship(forPlanet pv: PlanetVisual) -> RadarRelationship {
        if pv.isUninhabited { return .disabled }
        if world.diplomacy?.isHostileToPlayer(pv.government) == true { return .hostile }
        if pv.government == world.player.government
            || world.diplomacy?.areAllied(pv.government, world.player.government) == true {
            return .friendlyOrOwned
        }
        return .neutral
    }

    /// `gövt.ShipColor`: -1 (white) and 0 (black) both mean no colour.
    private func applyShipTint(to sprite: SKSpriteNode, isPlayer: Bool, persColor: Int?, government: Int) {
        var paint555: Int?
        if isPlayer, let p = world.player.paintColor {
            func c5(_ v: Double) -> Int { max(0, min(31, Int((v * 31).rounded()))) }
            paint555 = (c5(Double(p.r)) << 10) | (c5(Double(p.g)) << 5) | c5(Double(p.b))
        }
        let tint = OriginalRendering.shipTint(isPlayer: isPlayer, paint555: paint555,
                                              persColor555: persColor, govtShipColor: nil)
        if !tint.isNeutral {
            // Per-channel multiply by v/32.
            let m = tint.multipliers
            sprite.color = SKColor(red: m.r, green: m.g, blue: m.b, alpha: 1)
            sprite.colorBlendFactor = 1
        } else if !isPlayer, settings.modernHUD {
            applyGovernmentShipColor(to: sprite, government: government)   // Nova Swift keeps its fleet tint
        }
    }

    private func applyGovernmentShipColor(to sprite: SKSpriteNode, government: Int) {
        guard let sc = galaxy?.game.govt(government)?.shipColor,
              !(sc.r == 255 && sc.g == 255 && sc.b == 255),
              !(sc.r == 0 && sc.g == 0 && sc.b == 0) else { return }
        sprite.color = SKColor(red: CGFloat(sc.r) / 255, green: CGFloat(sc.g) / 255,
                               blue: CGFloat(sc.b) / 255, alpha: 1)
        sprite.colorBlendFactor = 0.3
    }

    /// Murk, tint and ionization share one colour slot.
    private func releaseIonize(_ sprite: SKSpriteNode) {
        guard let saved = sprite.userData?["ionSaved"] as? [Any],
              let color = saved[0] as? SKColor, let factor = saved[1] as? CGFloat else { return }
        sprite.color = color
        sprite.colorBlendFactor = factor
        sprite.userData?["ionSaved"] = nil
    }

    /// 0x00428340: from 0.33 charge, level = clamp(round(intensity × 0.24), 16, 24) + rand(5) - 2 each frame, blend level/32. Overrides fog only if murk is lower (or under 8).
    private func applyIonize(to sprite: SKSpriteNode, ship: Ship) {
        guard ship.ionizeMax > 0 else { return }
        let intensity = ship.ionCharge / ship.ionizeMax
        guard intensity >= 0.33 else { return }
        let level = min(24, max(16, Int((intensity * 0.24).rounded()))) + Int.random(in: 0..<5) - 2
        let murkLevel = sprite.userData?["murk"] != nil ? Int((sprite.colorBlendFactor * 32).rounded()) : 0
        if sprite.userData == nil { sprite.userData = NSMutableDictionary() }
        sprite.userData?["ionSaved"] = [sprite.color, sprite.colorBlendFactor] as [Any]
        guard murkLevel < level || murkLevel < 8 else {
            // 0x0042a0c5: under heavy murk the original stores `0x20 - fog` as RGB555, only blue, keeping the fog's blend factor.
            let blue = CGFloat(max(0, 32 - murkLevel)) / 31
            sprite.color = SKColor(red: 0, green: 0, blue: blue, alpha: 1)
            return
        }
        let c = ship.ionizeColor ?? (r: 0.4, g: 0.6, b: 1.0)
        sprite.color = SKColor(red: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)
        sprite.colorBlendFactor = CGFloat(level) / 32
    }

    private func factionColor(for npc: Ship) -> SKColor {
        switch relationship(for: npc) {
        case .hostile: return SKColor(red: 0.95, green: 0.3, blue: 0.25, alpha: 1)
        case .neutral: return SKColor(red: 0.95, green: 0.85, blue: 0.25, alpha: 1)
        case .friendlyOrOwned: return SKColor(red: 0.4, green: 0.9, blue: 0.4, alpha: 1)
        case .disabled: return SKColor(white: 0.55, alpha: 1)
        }
    }


    private func bracketPath(size: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let half = size / 2
        let arm = max(4, size * 0.22)
        let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (-half, half, 1, -1), (half, half, -1, -1),
            (-half, -half, 1, 1), (half, -half, -1, 1),
        ]
        for (x, y, dx, dy) in corners {
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x + arm * dx, y: y))
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x, y: y + arm * dy))
        }
        return path
    }

    private func restartPulse(_ node: SKShapeNode) {
        node.removeAllActions()
        node.setScale(1.0)
        let pulse = SKAction.sequence([.scale(to: 1.08, duration: 0.55), .scale(to: 1.0, duration: 0.55)])
        pulse.timingMode = .easeInEaseOut
        node.run(.repeatForever(pulse))
    }

    /// 0x0042ede0: cicn 10008-10023 (4 categories × 4 corners), Classic/Enhanced.
    private lazy var reticleTextures: [SKTexture] = {
        guard let res = galaxy?.game.resources else { return [] }
        var out: [SKTexture] = []
        for id in 10008..<10024 {
            guard let r = res.resource(NovaType.cicn, id), let sheet = try? CICN.decode(r.data),
                  let cg = sheet.makeCGImage() else { return [] }
            let t = SKTexture(cgImage: cg)
            t.filteringMode = spriteFilter
            out.append(t)
        }
        return out
    }()
    /// cicn 10000-10007 (0x0042eac0): frames 0-3, or 4-7 (see `updateSelection`).
    private lazy var navCursorTextures: [SKTexture] = {
        guard let res = galaxy?.game.resources else { return [] }
        var out: [SKTexture] = []
        for id in 10000..<10008 {
            guard let r = res.resource(NovaType.cicn, id), let sheet = try? CICN.decode(r.data),
                  let cg = sheet.makeCGImage() else { return [] }
            let t = SKTexture(cgImage: cg)
            t.filteringMode = spriteFilter
            out.append(t)
        }
        return out
    }()
    private var navCursorCorners: [SKSpriteNode] = []
    private var navCursorZoom: CGFloat = 0
    private var reticleCorners: [SKSpriteNode] = []
    /// 256 at pick, shrinking ~60 per 30 Hz tick.
    private var reticleZoom: CGFloat = 0

    /// `Frame_SpaceflightLoop` 0x00417600: Caps Lock 2×, held off for a jump begun at normal speed.
    private func evaluateX2Flag() -> Bool {
        var withinTen = false
        var x2Cue = false, normalCue = false
        if let jump = world.playerJump {
            let off = abs(angleDelta(from: world.player.angle, to: jump.bearing)) * 180 / .pi
            withinTen = off < 11
            x2Cue = jump.cueSounding && jump.cueX2 == true
            normalCue = jump.cueSounding && jump.cueX2 == false
        }
        return GameSpeedRules.x2Flag(capsLockOn: CapsLockState.isOn, x2CueSounding: x2Cue,
                                     normalCueSounding: normalCue, headingWithinTenOfJump: withinTen)
    }

    /// cicn 20000 (0x0042cbb0); shown only at exactly 2×.
    private func updateX2Indicator() {
        let show = abs(effectiveSpeed - 2) < 1e-6
        guard show, let tex = cicnTexture(20000) else {
            x2Indicator?.isHidden = true
            return
        }
        if x2Indicator == nil {
            let n = SKSpriteNode()
            n.zPosition = 50
            cameraNode.addChild(n)
            x2Indicator = n
        }
        guard let n = x2Indicator else { return }
        n.texture = tex
        n.size = tex.size()
        n.setScale(1)
        let z = cameraZoom
        n.setScale(z)
        n.position = CGPoint(x: -size.width * z / 2 + tex.size().width * z / 2,
                             y: size.height * z / 2 - tex.size().height * z / 2)
        n.isHidden = false
    }

    private func cicnTexture(_ id: Int) -> SKTexture? {
        if let cached = cicnTextureCache[id] { return cached }
        var tex: SKTexture?
        if let res = galaxy?.game.resources.resource(NovaType.cicn, id),
           let sheet = try? CICN.decode(res.data), let cg = sheet.makeCGImage() {
            tex = SKTexture(cgImage: cg)
            tex?.filteringMode = .nearest
        }
        cicnTextureCache[id] = tex
        return tex
    }

    private func updateShipReticle(ship: Ship, radius: CGFloat, newTarget: Bool) {
        if reticleCorners.isEmpty {
            for _ in 0..<4 {
                let n = SKSpriteNode(texture: reticleTextures[0])
                selectionLayer.addChild(n)
                reticleCorners.append(n)
            }
        }
        if newTarget { reticleZoom = 256 } else { reticleZoom = max(0, reticleZoom - 1800 * CGFloat(frameDT)) }
        let base: Int
        switch world.reticleClass(of: ship) {   // squad / threat / disabled as in 0x0042ede0
        case .threat: base = 0
        case .other: base = 4
        case .squad: base = 8
        case .disabled: base = 12
        }
        let off = radius.rounded(.up) + reticleZoom + 16
        let sp = renderPoint(ship), cx = sp.x, cy = sp.y
        let corners = [(-off, off), (off, off), (off, -off), (-off, -off)]
        for (i, n) in reticleCorners.enumerated() {
            n.texture = reticleTextures[base + i]
            n.size = n.texture!.size()
            n.position = CGPoint(x: cx + corners[i].0, y: cy + corners[i].1)
            n.isHidden = false
        }
    }

    private func updateNavCursor(pv: PlanetVisual, newTarget: Bool) {
        if navCursorCorners.isEmpty {
            for _ in 0..<4 {
                let n = SKSpriteNode(texture: navCursorTextures[0])
                selectionLayer.addChild(n)
                navCursorCorners.append(n)
            }
        }
        if newTarget { navCursorZoom = 256 } else { navCursorZoom = max(0, navCursorZoom - 1800 * CGFloat(frameDT)) }
        // Frames 4-7 are for dominated (tribute, stellar byte +0x46), not destroyed, stellars (0x0042eac0).
        let base = world.dominatedStellars.contains(pv.id) ? 4 : 0
        let half = pv.texture.map { max($0.size().width, $0.size().height) / 2 } ?? 64
        let off = half.rounded(.up) + navCursorZoom + 16
        let corners = [(-off, off), (off, off), (off, -off), (-off, -off)]
        for (i, n) in navCursorCorners.enumerated() {
            n.texture = navCursorTextures[base + i]
            n.size = n.texture!.size()
            n.position = CGPoint(x: pv.position.x + corners[i].0, y: pv.position.y + corners[i].1)
            n.isHidden = false
        }
    }

    private func updateSelectionBrackets() {
        let useNavCursor = !settings.modernHUD && navCursorTextures.count == 8
        if selectedPlanetID == nil || !useNavCursor { for n in navCursorCorners { n.isHidden = true } }
        let useReticle = !settings.modernHUD && reticleTextures.count == 16
        if !(world.player.currentTargetID != nil) || !useReticle { for n in reticleCorners { n.isHidden = true } }
        if let tid = world.player.currentTargetID, let ship = world.ship(id: tid) {
            let radius = npcNodes[tid]?.radius ?? CGFloat(ship.radius)
            if useReticle {
                shipBracket.isHidden = true
                let isNew = lockedShipBracketID != tid
                lockedShipBracketID = tid
                updateShipReticle(ship: ship, radius: radius, newTarget: isNew)
            } else {
            shipBracket.position = renderPoint(ship)   // interpolated like the ship it brackets
            shipBracket.isHidden = false
            shipBracket.strokeColor = factionColor(for: ship)
            if lockedShipBracketID != tid {
                lockedShipBracketID = tid
                shipBracket.path = bracketPath(size: radius * 2 + 14)
                restartPulse(shipBracket)
            }
            }
        } else if lockedShipBracketID != nil {
            lockedShipBracketID = nil
            shipBracket.isHidden = true
            shipBracket.removeAllActions()
        }

        if let pid = selectedPlanetID, let pv = planetVisuals.first(where: { $0.id == pid }), useNavCursor {
            planetBracket.isHidden = true
            let isNew = lockedPlanetBracketID != pid
            lockedPlanetBracketID = pid
            updateNavCursor(pv: pv, newTarget: isNew)
        } else if let pid = selectedPlanetID, let pv = planetVisuals.first(where: { $0.id == pid }) {
            let landable = world.systemContext.bodies.first { $0.id == pid }?.canLand ?? false
            planetBracket.position = pv.position
            planetBracket.isHidden = false
            planetBracket.strokeColor = landable ? SKColor(red: 0.35, green: 0.6, blue: 1.0, alpha: 1)
                                                  : SKColor(red: 0.95, green: 0.3, blue: 0.25, alpha: 1)
            if lockedPlanetBracketID != pid {
                lockedPlanetBracketID = pid
                planetBracket.path = bracketPath(size: pv.radius * 2 + 18)
                restartPulse(planetBracket)
            }
        } else if lockedPlanetBracketID != nil {
            lockedPlanetBracketID = nil
            planetBracket.isHidden = true
            planetBracket.removeAllActions()
        }
    }


    private func spawnExplosion(at point: CGPoint, radius: CGFloat, boomID: Int? = nil) {
        var playedSprite = false
        if let boomID, let boom = boomTextures(boomID) {
            // Opaque art reads much larger than the soft flash, hence the small multiplier.
            spawnSpriteAnim(frames: boom.frames, frameDuration: boom.frameDuration,
                            at: point, diameter: max(radius * 0.3, 5))
            playedSprite = true
        }
        spawnParticles(at: point, count: playedSprite ? 10 : 6,
                       color: SKColor(red: 1.0, green: 0.85, blue: 0.5, alpha: 1),
                       speed: max(60, radius * 6), life: 0.5, size: max(3, radius * 0.18),
                       additive: true, grow: false)
        let glow = max(10, radius * 0.6)
        if playedSprite {
            spawnFlash(at: point, startRadius: glow * 0.7, endRadius: glow * 1.4,
                       color: SKColor(red: 1.0, green: 0.8, blue: 0.45, alpha: 1), duration: 0.18)
        } else {
            spawnFlash(at: point, startRadius: glow, endRadius: glow * 2.2,
                       color: SKColor(red: 1.0, green: 0.75, blue: 0.35, alpha: 1), duration: 0.35)
        }
    }

    /// wëap @76-84 hit particles; else blue on shields, orange on armor.
    private func spawnHitSpray(at point: CGPoint, weaponID: Int, onShield: Bool) {
        if let w = galaxy?.game.weapon(weaponID), w.hitParticles.isActive {
            // WP-24 (0x004274d0): `HitPartCount` 1-px particles, HitPartVel × 0.01 px per raw call, life up to 1.25×.
            let hp = w.hitParticles
            let c = hp.color
            let perCall = OriginalClock.rawCallSeconds
            spawnParticles(at: point, count: hp.count,
                           color: SKColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255,
                                          blue: CGFloat(c.b) / 255, alpha: 1),
                           speed: CGFloat(Double(hp.velocity) * 0.01 / perCall),
                           life: Double(hp.lifeMax) * 1.125 * perCall,
                           size: 1, additive: true, grow: false)
            return
        }
        let color = onShield ? SKColor(red: 0.5, green: 0.75, blue: 1.0, alpha: 1)
                             : SKColor(red: 1.0, green: 0.7, blue: 0.35, alpha: 1)
        spawnParticles(at: point, count: onShield ? 5 : 7, color: color,
                       speed: 90, life: 0.3, size: 3, additive: true, grow: false)
    }

    /// 0x004211d0: trunc(B×0.04) bööm 1 at rand(B×0.5) − B×0.25, delay rand(8)+4; trunc(B×0.16) bööm 0 at rand(B) − B×0.5, delay rand(16)+8.
    private func spawnAreaBlast(at point: CGPoint, blastRadius b: Int) {
        let bd = Double(b)
        func puff(boom: Int, spread: Int, shift: Double, delayRange: Int, delayBase: Int) {
            guard let tex = boomTextures(boom) else { return }
            let dx = Double(world.rng.range(max(1, spread))) - shift
            let dy = Double(world.rng.range(max(1, spread))) - shift
            let delay = Double(world.rng.range(delayRange) + delayBase) / OriginalClock.ticksPerSecond
            let p = CGPoint(x: point.x + CGFloat(dx), y: point.y + CGFloat(dy))
            run(.sequence([.wait(forDuration: delay),
                           .run { [weak self] in
                               self?.spawnSpriteAnim(frames: tex.frames, frameDuration: tex.frameDuration,
                                                     at: p, diameter: max(bd * 0.3, 5))
                           }]))
        }
        for _ in 0..<Int(bd * 0.04) { puff(boom: 129, spread: Int(bd * 0.5), shift: bd * 0.25, delayRange: 8, delayBase: 4) }
        for _ in 0..<Int(bd * 0.16) { puff(boom: 128, spread: b, shift: bd * 0.5, delayRange: 16, delayBase: 8) }
    }

    private func boomTextures(_ boomID: Int) -> (frames: [SKTexture], frameDuration: Double)? {
        if let cached = boomFrameCache[boomID] { return cached.frames.isEmpty ? nil : cached }
        guard let game = galaxy?.game, let boom = game.boomSprite(boomID) else {
            boomFrameCache[boomID] = ([], 0)   // negative cache
            return nil
        }
        let frames = SpriteTextures.rotationFrames(from: boom.sheet, rotationCount: boom.sheet.frameCount)
        // FrameAdvance R: fps = R/100 × 30.
        let rate = boom.animationRate
        let frameDuration = rate > 0 ? 100.0 / (30.0 * Double(rate)) : 1.0 / 30.0
        let entry = (frames, frameDuration)
        boomFrameCache[boomID] = entry
        return frames.isEmpty ? nil : entry
    }

    private func spawnSpriteAnim(frames: [SKTexture], frameDuration: Double,
                                 at point: CGPoint, diameter: CGFloat) {
        // Pool of 32 (0x004af020); a 33rd isn't drawn.
        guard !frames.isEmpty, activeAnims.count < OriginalRendering.explosionPoolSize else { return }
        let node = animPool.popLast() ?? {
            let s = SKSpriteNode(texture: frames[0])
            s.zPosition = 14
            effectsLayer.addChild(s)
            return s
        }()
        node.texture = frames[0]
        node.blendMode = .add             // bööm layers are additive (rlëD black ground)
        node.colorBlendFactor = 0
        node.alpha = 1
        node.isHidden = false
        node.position = point
        let base = frames[0].size()
        node.setScale(max(0.2, diameter / max(base.width, base.height, 1)))
        node.zRotation = CGFloat(effectClock).truncatingRemainder(dividingBy: 2 * .pi)
        activeAnims.append(SpriteAnim(node: node, frames: frames, age: 0, frameDuration: max(0.01, frameDuration)))
    }

    private func updateSpriteAnims(_ dt: Double) {
        guard !activeAnims.isEmpty else { return }
        var i = 0
        while i < activeAnims.count {
            activeAnims[i].age += dt
            let a = activeAnims[i]
            let idx = Int(a.age / a.frameDuration)
            if idx >= a.frames.count {
                a.node.isHidden = true
                animPool.append(a.node)
                activeAnims.swapAt(i, activeAnims.count - 1); activeAnims.removeLast()
                continue
            }
            a.node.texture = a.frames[idx]
            i += 1
        }
    }

    /// `speed` px/s, `life` s, all randomized downward. Off under reduce flashing.
    private func spawnParticles(at point: CGPoint, count: Int, color: SKColor,
                                speed: CGFloat, life: Double, size: CGFloat,
                                additive: Bool, grow: Bool, drag: CGFloat = 1.5,
                                cone: (angle: CGFloat, spread: CGFloat)? = nil) {
        guard count > 0, !settings.reduceFlashing else { return }
        let classic = !settings.modernHUD
        let wanted = settings.particleDensity == .full ? count
            : max(1, Int((Double(count) * settings.particleDensity.share).rounded()))
        let n = min(wanted, (classic ? OriginalRendering.particlePoolSize : maxParticles) - activeParticles.count)
        guard n > 0 else { return }
        for _ in 0..<n {
            let node = particlePool.popLast() ?? {
                let s = SKSpriteNode(texture: projectileTexture)
                s.zPosition = 13
                s.colorBlendFactor = 1
                effectsLayer.addChild(s)
                return s
            }()
            let dir: CGFloat = cone.map { $0.angle + .random(in: -$0.spread...$0.spread) }
                ?? .random(in: 0...(2 * .pi))
            let spd = classic ? speed : speed * CGFloat.random(in: 0.4...1.0)
            let startSize = classic ? 1 : size * CGFloat.random(in: 0.7...1.2)
            node.blendMode = (additive && !classic) ? .add : .alpha
            node.colorBlendFactor = 1
            node.color = color
            node.isHidden = false
            node.alpha = 1
            node.position = point
            node.size = CGSize(width: startSize, height: startSize)
            activeParticles.append(Particle(
                node: node, vx: cos(dir) * spd, vy: sin(dir) * spd,
                age: 0, life: classic ? life : life * Double.random(in: 0.6...1.0),
                startSize: startSize, endSize: classic ? startSize : (grow ? startSize * 2.4 : startSize * 0.4),
                startAlpha: classic ? 1 : (additive ? 1.0 : 0.85), drag: classic ? 0 : drag,
                classic: classic))
        }
    }


    private struct SmokePuff { let node: SKSpriteNode; var age: Double; let life: Double; let frames: [SKTexture] }
    private var smokePuffs: [SmokePuff] = []
    private var smokeFrameCache: [Int: [SKTexture]] = [:]
    private var smokeSetCache: [Int: Int] = [:]

    private func smokeFrames(base: Int) -> [SKTexture] {
        if let hit = smokeFrameCache[base] { return hit }
        var out: [SKTexture] = []
        if let res = galaxy?.game.resources {
            for id in base..<(base + 8) {
                guard let r = res.resource(NovaType.cicn, id), let sheet = try? CICN.decode(r.data),
                      let cg = sheet.makeCGImage() else { out = []; break }
                let t = SKTexture(cgImage: cg); t.filteringMode = spriteFilter
                out.append(t)
            }
        }
        smokeFrameCache[base] = out
        return out
    }

    /// Pool of 64, only if cicn 1000 exists. SmokeSet picks cicn 1000 + 8n; flag default 1000 small, 1008 big.
    private func spawnSmokePuff(at point: CGPoint, weaponID: Int, big: Bool) -> Bool {
        guard smokePuffs.count < OriginalRendering.smokePoolSize else { return true }
        let set: Int
        if let c = smokeSetCache[weaponID] { set = c } else {
            set = galaxy?.game.weapon(weaponID)?.smokeSet ?? -1
            smokeSetCache[weaponID] = set
        }
        let frames = smokeFrames(base: set >= 0 ? 1000 + 8 * set : (big ? 1008 : 1000))
        guard frames.count == 8 else { return false }
        let node = SKSpriteNode(texture: frames[0])
        node.position = point
        node.zPosition = 7
        effectsLayer.addChild(node)
        smokePuffs.append(SmokePuff(node: node, age: 0, life: big ? 0.9 : 0.55, frames: frames))
        return true
    }

    private func updateSmokePuffs(_ dt: Double) {
        guard !smokePuffs.isEmpty else { return }
        var i = 0
        while i < smokePuffs.count {
            smokePuffs[i].age += dt
            let p = smokePuffs[i]
            if p.age >= p.life { p.node.removeFromParent(); smokePuffs.swapAt(i, smokePuffs.count - 1); smokePuffs.removeLast(); continue }
            let idx = min(7, Int(p.age / p.life * 8))
            if p.node.texture !== p.frames[idx] { p.node.texture = p.frames[idx]; p.node.size = p.frames[idx].size() }
            i += 1
        }
    }

    /// Swap-remove: order doesn't matter and shifting was quadratic.
    private func updateParticles(_ dt: Double) {
        guard !activeParticles.isEmpty else { return }
        let fdt = CGFloat(dt)
        var i = 0
        while i < activeParticles.count {
            activeParticles[i].age += dt
            let p = activeParticles[i]
            let t = min(1, p.age / p.life)
            if t >= 1 {
                p.node.isHidden = true
                particlePool.append(p.node)
                activeParticles.swapAt(i, activeParticles.count - 1); activeParticles.removeLast()
                continue
            }
            if p.classic {
                let ticksLeft = Int(((p.life - p.age) * 30).rounded(.up))
                p.node.alpha = CGFloat(OriginalRendering.particleAlpha(life: ticksLeft))
                p.node.position.x += activeParticles[i].vx * fdt
                p.node.position.y += activeParticles[i].vy * fdt
                i += 1
                continue
            }
            let d = max(0, 1 - p.drag * fdt)
            activeParticles[i].vx *= d
            activeParticles[i].vy *= d
            p.node.position.x += activeParticles[i].vx * fdt
            p.node.position.y += activeParticles[i].vy * fdt
            let sz = p.startSize + (p.endSize - p.startSize) * CGFloat(t)
            p.node.size = CGSize(width: sz, height: sz)
            p.node.alpha = p.startAlpha * CGFloat(1 - t)
            i += 1
        }
    }

    func beginPlayerDeathSequence() {
        guard !playerDeathSequenceStarted else { return }
        playerDeathSequenceStarted = true
        audio?.stopAllLoops()
        // Bursts follow this hull even if the pilot ejects (OS-02).
        let deathBoom = playerShip?.explosionBoomID
        weak let hull = playerShip

        let bursts = 9
        let step = 0.2
        for i in 0..<bursts {
            run(.sequence([
                .wait(forDuration: Double(i) * step),
                .run { [weak self] in
                    guard let self, let p = hull?.position else { return }
                    let at = CGPoint(x: CGFloat(p.x) + .random(in: -22...22),
                                     y: CGFloat(p.y) + .random(in: -22...22))
                    self.spawnExplosion(at: at, radius: 32 + CGFloat(i) * 4, boomID: deathBoom)
                    self.playBoomSound(deathBoom, at: at)
                    self.addShake(at: at, radius: 60)
                }
            ]))
        }
        run(.sequence([
            .wait(forDuration: Double(bursts) * step),
            .run { [weak self] in
                guard let self else { return }
                if let p = hull?.position {
                    let at = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
                    self.spawnExplosion(at: at, radius: 96, boomID: deathBoom)
                    self.playBoomSound(deathBoom, at: at)
                    self.addShake(at: at, radius: 110)
                }
                if self.playerShip === hull { self.shipNode?.isHidden = true }
            }
        ]))
    }

    /// Heard from the player's position; silent if the bööm has no snd.
    private func playBoomSound(_ boomID: Int?, at point: CGPoint) {
        guard let sound = boomID.flatMap({ galaxy?.game.boom($0)?.soundID }) else { return }
        let p = world.player.position
        audio?.play(sound, at: point, listener: CGPoint(x: p.x, y: p.y))
    }

    private func beginNPCDeathSequence(entityID: Int, at point: CGPoint, boomID: Int?) {
        guard npcDeathSequenceStarted.insert(entityID).inserted else { return }
        let bursts = 9
        let step = 0.2
        for i in 0..<bursts {
            run(.sequence([
                .wait(forDuration: Double(i) * step),
                .run { [weak self] in
                    guard let self else { return }
                    let at = CGPoint(x: point.x + .random(in: -22...22),
                                     y: point.y + .random(in: -22...22))
                    self.spawnExplosion(at: at, radius: 32 + CGFloat(i) * 4, boomID: boomID)
                    self.playBoomSound(boomID, at: at)
                    self.addShake(at: at, radius: 60)
                }
            ]))
        }
        run(.sequence([
            .wait(forDuration: Double(bursts) * step),
            .run { [weak self] in
                guard let self else { return }
                self.spawnExplosion(at: point, radius: 96, boomID: boomID)
                self.playBoomSound(boomID, at: point)
                self.addShake(at: point, radius: 110)
            }
        ]))
    }

    private func spawnFlash(at point: CGPoint, startRadius: CGFloat, endRadius: CGFloat,
                            color: SKColor, duration: Double) {
        let node = flashPool.popLast() ?? {
            let n = SKSpriteNode(texture: projectileTexture)
            n.blendMode = .add
            n.zPosition = 13
            n.colorBlendFactor = 1
            effectsLayer.addChild(n)
            return n
        }()
        node.color = color
        node.position = point
        node.isHidden = false
        node.alpha = 1
        activeFlashes.append(Flash(node: node, age: 0, duration: duration,
                                   startDiameter: startRadius * 2, endDiameter: endRadius * 2))
    }

    private func updateFlashes(_ dt: Double) {
        guard !activeFlashes.isEmpty else { return }
        var i = 0
        while i < activeFlashes.count {
            activeFlashes[i].age += dt
            let f = activeFlashes[i]
            let t = min(1, f.age / f.duration)
            if t >= 1 {
                f.node.isHidden = true
                flashPool.append(f.node)
                activeFlashes.swapAt(i, activeFlashes.count - 1); activeFlashes.removeLast()
                continue
            }
            let d = f.startDiameter + (f.endDiameter - f.startDiameter) * CGFloat(t)
            f.node.size = CGSize(width: d, height: d)
            f.node.alpha = CGFloat(1 - t)
            i += 1
        }
    }

    private func updateStarfield(cameraAt cam: CGPoint) {
        func wrap(_ v: CGFloat, _ t: CGFloat) -> CGFloat {
            var r = v.truncatingRemainder(dividingBy: t)
            if r > t / 2 { r -= t }
            if r < -t / 2 { r += t }
            return r
        }
        for layer in starLayers {
            layer.container.position = cam
            if !layer.factors.isEmpty {
                // Wraps across the view plus 2 star widths a side, as the original.
                let w = viewSpan.width + 12, h = viewSpan.height + 12
                func wrapSpan(_ v: CGFloat, _ span: CGFloat) -> CGFloat {
                    var r = (v + span / 2).truncatingRemainder(dividingBy: span)
                    if r < 0 { r += span }
                    return r - span / 2
                }
                for (i, star) in layer.stars.enumerated() {
                    let p = 1 + layer.factors[i]
                    star.position = CGPoint(x: wrapSpan(layer.bases[i].x - cam.x * p, w),
                                            y: wrapSpan(layer.bases[i].y - cam.y * p, h))
                }
                continue
            }
            for (i, star) in layer.stars.enumerated() {
                let base = layer.bases[i]
                star.position = CGPoint(x: wrap(base.x - cam.x * layer.parallax, layer.tile),
                                        y: wrap(base.y - cam.y * layer.parallax, layer.tile))
            }
        }
    }

    private func updateHUD(dt: TimeInterval) {
        guard let hud else { return }
        hudClock += dt
        guard hudClock >= 0.08 else { return } // ~12 Hz
        let hudElapsed = hudClock
        hudClock = 0
        broadcastHailQuotes(elapsed: hudElapsed)
        onTravelHintTick?(hudElapsed)
        let p = world.player
        hud.speed = Int(p.velocity.length)
        hud.maxSpeed = max(1, Int(p.stats.maxSpeed))
        hud.thrusting = world.intent.thrust
        hud.afterburning = p.afterburnerActive
        hud.controllerConnected = controllerInput?.isConnected ?? false
        hud.systemName = systemName

        hud.shield = p.shieldFraction
        // 0x0045ebe8.
        hud.armor = p.maxArmor > 0 ? p.armorFraction : (p.armor > 0 ? 1 : 0)
        // 0x0045f086.
        hud.fuel = p.maxFuel > 0 && !p.disabled ? p.fuel / p.maxFuel : 0
        hud.maxFuel = p.maxFuel
        hud.jumps = Int((p.fuel / 100).rounded(.down))
        hud.ionization = p.ionizeMax > 0 ? min(1, p.ionCharge / p.ionizeMax) : 0
        hud.ionized = p.isIonized
        // 0x0044aa70 (UI-11): leaving the no-jump radius armed posts #30; a legal jump clears #42.
        if isClearOfNoJumpZone != hud.canJumpNow, isClearOfNoJumpZone, !isJumping {
            if hud.message?.text == misc(42) { hud.dismissMessage() }
            if hud.navJumpArmed { hud.post(misc(30)) }
        }
        hud.canJumpNow = isClearOfNoJumpZone
        updateWarnings(dt: dt)
        updateTargetHUD(p.currentTargetID.flatMap { world.ship(id: $0) })
        updateNavTargetHUD()
        hud.cargoUsed = p.cargoUsed
        cargoPanelTick += 1
        if let provider = cargoPanelProvider, cargoPanelTick % 10 == 1 {
            let panel = provider()
            hud.cargoByCommodity = panel.rows
            hud.cargoSpecial = panel.special
            hud.cargoCapacity = panel.fleetCapacity
        } else if cargoPanelProvider == nil {
            hud.cargoCapacity = p.cargoCapacity
        }
        // Shows the secondary only, never the primary.
        if let mount = p.effectiveSecondaryMount {
            hud.weaponName = mount.spec.name.novaDisplayName
            // `wëap.Flags2` 0x0040; -1 = unlimited.
            hud.weaponAmmo = mount.spec.hidesAmmoCount ? -1 : mount.ammo   // -1 = unlimited
        } else {
            // STR# 2002 #350 (0x00460ec0).
            hud.weaponName = galaxy?.game.stringList(2002)?.string(at: 350) ?? ""
            hud.weaponAmmo = -1
        }
        hud.hasSecondary = !p.secondaryWeaponIDs.isEmpty
        hud.hasCloak = p.hasCloak
        hud.cloakEngaged = p.cloakEngaged
        hud.hasFighterBays = !p.fighterBays.isEmpty
        hud.canEject = world.canPlayerEject
        hud.hasEscorts = !world.playerEscorts.isEmpty
        if world.npcs.contains(where: { !$0.disabled && isEntityAttackingPlayer($0.entityID) }) {
            underAttackHold = 6
        } else {
            underAttackHold = max(0, underAttackHold - 0.08)
        }
        hud.underAttack = underAttackHold > 0
        var deg = p.angle * 180 / .pi
        deg = deg.truncatingRemainder(dividingBy: 360)
        if deg < 0 { deg += 360 }
        hud.headingDegrees = deg

        // World +y up maps to radar −y.
        let shipPos = p.position
        hud.planetBlips = planetVisuals.compactMap { pv in
            let dx = (Double(pv.position.x) - shipPos.x) / Double(radarRange)
            let dy = -(Double(pv.position.y) - shipPos.y) / Double(radarRange)
            guard dx * dx + dy * dy <= 1 else { return nil }
            return RadarContact(x: dx, y: dy, relationship: relationship(forPlanet: pv),
                                isTarget: pv.id == selectedPlanetID, worldRadius: pv.radius,
                                iffColor: playerHasIFF ? stellarIFFColorProvider?(pv.id) : nil)
        }
        // Cloaked ships are hidden unless oütf ModType 17 0x0002 or scanner ModType 30 0x0001.
        let radarRevealsCloaked = p.cloakScannerFlags & 0x0001 != 0
        // Stellars aren't affected by sÿst.Interference.
        let shipRadarRange = max(1, world.effectiveSensorRange(Double(radarRange), for: p))
        // OS-05: at most every 250 ms.
        radarStaticClock += 0.08
        if radarStaticClock >= 0.25 {
            radarStaticClock = 0
            hud.radarStatic = Int.random(in: 0..<100) < world.radarStaticChance(for: p)   // a display roll, kept off the sim RNG
        }
        // 0x0045d600.
        let homeDistSq = shipPos.x * shipPos.x + shipPos.y * shipPos.y
        if homeDistSq > 7_000_000, !isJumping, !world.systemContext.bodies.isEmpty {
            var bearing = atan2(-shipPos.x, -shipPos.y) * 180 / .pi   // world +y is screen-up
            if bearing < 0 { bearing += 360 }
            hud.radarHomeBearing = bearing
        } else if hud.radarHomeBearing != nil {
            hud.radarHomeBearing = nil
        }
        let largeHulls = p.hasDensityScanner
        hud.blips = world.npcs.compactMap { npc in
            if npc.isEffectivelyCloaked, !npc.cloakVisibleOnRadar, !radarRevealsCloaked { return nil }
            let dx = (npc.position.x - shipPos.x) / shipRadarRange
            let dy = -(npc.position.y - shipPos.y) / shipRadarRange
            guard dx * dx + dy * dy <= 1 else { return nil }
            let isTarget = npc.entityID == p.currentTargetID
            if let info = npc.remotePlayer {
                return RadarContact(x: dx, y: dy, relationship: .friendlyOrOwned,
                                    playerColor: GalaxyMapView.playerColor(for: info.peerID),
                                    playerName: info.name, isTarget: isTarget)
            }
            // The HUD decides whether to colour: Nova Swift always, authentic only with an IFF.
            let rel = relationship(for: npc)
            let large = largeHulls && (galaxy?.game.ship(npc.shipTypeID)?.mass ?? 0) >= 100
            return RadarContact(x: dx, y: dy, relationship: rel, isTarget: isTarget, large: large,
                                iffColor: playerHasIFF ? Self.iffColor(world.radarIFFClass(of: npc)) : nil)
        }
    }


    /// Throttled to ~2 Hz: `@Published` updates every frame would skew the numbers.
    private func samplePerformance(rawFrame: TimeInterval, dt: TimeInterval) {
        if rawFrame > 0 {
            perfRawAccum += rawFrame
            perfWorstFrame = max(perfWorstFrame, rawFrame)
            perfFrames += 1
        }
        perfReportClock += dt
        guard perfReportClock >= 0.5, perfFrames > 0 else { return }

        let avg = perfRawAccum / Double(perfFrames)
        let fps = avg > 0 ? 1.0 / avg : 0
        let frameMsAvg = avg * 1000
        let nodes = totalNodeCount()

        let phases = profiler.snapshot()
        let cpuMs = phases.reduce(0) { $0 + $1.avgMs }
        let renderMs = max(0, frameMsAvg - cpuMs)
        let memMB = residentMemoryMB()

        debug?.report(fps: fps, frameMsAvg: frameMsAvg, frameMsMax: perfWorstFrame * 1000,
                      cpuMsAvg: cpuMs, renderMsAvg: renderMs, memoryMB: memMB,
                      ships: world.npcs.count, projectiles: world.projectiles.count,
                      asteroids: world.asteroids.count, nodes: nodes, phases: phases)

        if let spike = windowWorstSpike {
            debug?.reportSpike(frameMs: spike.frameMs, phases: spike.phases)
            let top = spike.phases.prefix(4)
                .map { "\($0.name) \(String(format: "%.1f", $0.avgMs))ms" }
                .joined(separator: ", ")
            Log.perf.error("""
                FRAME SPIKE \(String(format: "%.1f", spike.frameMs), privacy: .public)ms \
                ships=\(self.world.npcs.count, privacy: .public) \
                shots=\(self.world.projectiles.count, privacy: .public) \
                nodes=\(nodes, privacy: .public) — top: \(top, privacy: .public)
                """)
            windowWorstSpike = nil
        } else {
            debug?.reportSpike(frameMs: 0, phases: [])
        }

        let breakdown = phases.prefix(4)
            .map { "\($0.name)=\(String(format: "%.1f", $0.avgMs))/\(String(format: "%.1f", $0.worstMs))" }
            .joined(separator: " ")
        Log.perf.debug("""
            perf fps=\(String(format: "%.0f", fps), privacy: .public) \
            frame=\(String(format: "%.1f", frameMsAvg), privacy: .public)ms \
            worst=\(String(format: "%.1f", self.perfWorstFrame * 1000), privacy: .public)ms \
            cpu=\(String(format: "%.1f", cpuMs), privacy: .public)ms \
            render=\(String(format: "%.1f", renderMs), privacy: .public)ms \
            mem=\(String(format: "%.0f", memMB), privacy: .public)MB \
            ships=\(self.world.npcs.count, privacy: .public) \
            shots=\(self.world.projectiles.count, privacy: .public) \
            roids=\(self.world.asteroids.count, privacy: .public) \
            nodes=\(nodes, privacy: .public) | \(breakdown, privacy: .public)
            """)

        perfReportClock = 0
        perfRawAccum = 0
        perfWorstFrame = 0
        perfFrames = 0
    }

    private func totalNodeCount() -> Int {
        func count(_ node: SKNode) -> Int {
            node.children.reduce(1) { $0 + count($1) }
        }
        return count(self)
    }


    func startPerformanceTest(shipCount: Int) {
        guard let galaxy, world != nil else {
            Log.scene.error("startPerformanceTest: no galaxy/world (game data not loaded) — nothing to spawn")
            return
        }
        world.spawner = nil
        world.removeAllNPCs()

        let (govtA, govtB) = pickBattleGovernments()
        let hulls = pickCombatHulls(galaxy: galaxy)
        guard !hulls.isEmpty else {
            Log.scene.error("startPerformanceTest: no ship hulls resolvable in the data — cannot spawn a fleet")
            return
        }

        let center = world.systemContext.center
        let cloudRadius = max(700.0, 90.0 * Double(shipCount).squareRoot())
        for i in 0..<max(0, shipCount) {
            let team = i % 2 == 0 ? govtA : govtB
            let hull = hulls[i % hulls.count]
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let dist = world.rng.double(in: 0...cloudRadius)
            let pos = center + Vec2(sin(bearing), cos(bearing)) * dist
            let ang = world.rng.double(in: 0...(2 * .pi))
            guard let ship = galaxy.makeLoadedShip(hull, government: team, at: pos, angle: ang,
                                                   skillScale: galaxy.skillVarianceScale(classOf: hull, rng: &world.rng)) else { continue }
            ship.brain = AIBrain(aiType: .warship, govt: team)
            world.addNPC(ship, arrival: .populate)
        }
        Log.scene.debug("startPerformanceTest: spawned \(shipCount) combatants (govts \(govtA) vs \(govtB), \(hulls.count) hull types)")
    }

    func stopPerformanceTest() {
        guard let galaxy, world != nil else { return }
        world.removeAllNPCs()
        if let sys = galaxy.game.system(systemID) {
            let spawner = Spawner(galaxy: galaxy, table: SpawnTable(system: sys))
            spawner.model = settings.systemAliveness.spawnModel
            spawner.populationScale = settings.systemAliveness.populationScale
            world.spawner = spawner
            spawner.populate(world)
        }
        Log.scene.debug("stopPerformanceTest: fleet cleared, ambient spawner restored")
    }

    private func pickBattleGovernments() -> (Int, Int) {
        guard let dip = world.diplomacy else { return (independentGovt, independentGovt) }
        let ids = Array(dip.govts.keys)
        for a in ids {
            for b in ids where b != a && dip.areEnemies(a, b) {
                return (a, b)
            }
        }
        if ids.count >= 2 { return (ids[0], ids[1]) }
        return (ids.first ?? independentGovt, independentGovt)
    }

    private func pickCombatHulls(galaxy: Galaxy) -> [Int] {
        let cap = 16
        let allIDs = galaxy.game.ships().map { $0.id }
        let armed = allIDs.filter { (galaxy.shipSpec($0)?.mounts.isEmpty == false) }
        let chosen = armed.isEmpty ? allIDs : armed
        return Array(chosen.prefix(cap))
    }


    var hdDebugOverlay = false {
        didSet { if !hdDebugOverlay { removeHDDebugOverlay() } }
    }

    func debugRefreshGraphics() {
        evictTextureCaches()
        npcLightCache.removeAll(); npcWeaponGlowCache.removeAll(); npcAltCache.removeAll()
        npcEngineGlowCache.removeAll(); npcShieldCache.removeAll()
        for (_, n) in npcNodes { n.container.removeFromParent() }
        npcNodes.removeAll()                       // rebuilt by the next syncNPCs
        if world != nil { adoptPlayerHull() }
        if let game = galaxy?.game {
            let fresh = makePlanetVisuals(systemID: systemID, game: game)
            for v in fresh {
                guard let sprite = planetNodeByID[v.id] as? SKSpriteNode, let t = v.texture else { continue }
                sprite.texture = t
                sprite.texture?.filteringMode = filterMode(for: t)
            }
            planetVisuals = fresh
        }
    }

    private func adoptLateHDArt() {
        hdRevisionWait -= frameDT
        guard hdRevisionWait <= 0 else { return }
        hdRevisionWait = 0.5
        let hd = HDGraphics.shared
        guard settings.hdGraphics, hd.isActive else { return }
        let revision = hd.revision
        guard revision != seenHDRevision, world != nil, let game = galaxy?.game else { return }
        seenHDRevision = revision
        if planetVisuals.contains(where: { v in
            (planetNodeByID[v.id] as? SKSpriteNode).map { !hd.isHD($0.texture) } ?? false
        }) {
            let fresh = Dictionary(makePlanetVisuals(systemID: systemID, game: game).map { ($0.id, $0) },
                                   uniquingKeysWith: { a, _ in a })
            for i in planetVisuals.indices {
                let old = planetVisuals[i]
                guard let sprite = planetNodeByID[old.id] as? SKSpriteNode, !hd.isHD(sprite.texture),
                      var v = fresh[old.id], let t = v.texture, hd.isHD(t) else { continue }
                v.animator = old.animator   // keep its place in the animation
                if v.frames.isEmpty || !v.isAnimated {
                    sprite.texture = t
                } else if let a = v.animator, a.current < v.frames.count {
                    sprite.texture = v.frames[a.current]
                }
                sprite.texture?.filteringMode = filterMode(for: sprite.texture)
                planetVisuals[i] = v
            }
        }
        for npc in world.npcs {
            guard let node = npcNodes[npc.entityID], let first = node.textures.first, !hd.isHD(first) else { continue }
            npcTextureCache[npc.shipTypeID] = nil
            let textures = npcTextures(for: npc.shipTypeID)
            if let t = textures.first, hd.isHD(t), textures.count == node.textures.count { node.textures = textures }
        }
        if let first = rotationTextures.first, !hd.isHD(first),
           let base = game.shan(world.player.shipTypeID)?.baseSpriteID, hd.isReady(base) {
            adoptPlayerHull()
        }
    }

    private static let hdOverlayName = "hdDebugOverlay"

    private func removeHDDebugOverlay() {
        shipNode?.childNode(withName: Self.hdOverlayName)?.removeFromParent()
        for (_, n) in npcNodes { n.container.childNode(withName: Self.hdOverlayName)?.removeFromParent() }
        for node in planetNodes { node.childNode(withName: Self.hdOverlayName)?.removeFromParent() }
    }

    private func updateHDDebugOverlay() {
        guard let game = galaxy?.game else { return }
        func overlay(on container: SKNode, ship: Ship, radius: CGFloat) {
            let hd = game.shan(ship.shipTypeID).map { HDGraphics.shared.isReady($0.baseSpriteID) } ?? false
            let root: SKNode
            if let existing = container.childNode(withName: Self.hdOverlayName) { root = existing } else {
                root = SKNode(); root.name = Self.hdOverlayName; root.zPosition = 40
                container.addChild(root)
                let ring = SKShapeNode(circleOfRadius: radius)
                ring.name = "ring"; ring.lineWidth = 1; ring.glowWidth = 0
                root.addChild(ring)
                let label = SKLabelNode(fontNamed: "Menlo-Bold")
                label.name = "label"; label.fontSize = 9; label.verticalAlignmentMode = .bottom
                label.position = CGPoint(x: 0, y: radius + 3)
                root.addChild(label)
                let points = SKShapeNode()
                points.name = "points"; points.lineWidth = 1
                points.strokeColor = .clear
                root.addChild(points)
            }
            let color: SKColor = hd ? SKColor(red: 0.3, green: 1, blue: 0.55, alpha: 0.9) : SKColor(white: 0.8, alpha: 0.6)
            (root.childNode(withName: "ring") as? SKShapeNode)?.strokeColor = color
            if let label = root.childNode(withName: "label") as? SKLabelNode {
                let base = game.shan(ship.shipTypeID)?.baseSpriteID ?? 0
                label.text = "\(hd ? "HD" : "classic") · ship \(ship.shipTypeID) · sprite \(base)"
                label.fontColor = color
            }
            guard let pointsNode = root.childNode(withName: "points") as? SKShapeNode else { return }
            pointsNode.removeAllChildren()
            guard let exits = ship.exitPoints else { return }
            let kinds: [(WeaponExitType, SKColor)] = [(.gun, .yellow), (.turret, .cyan), (.guided, .magenta), (.beam, .red)]
            for (type, c) in kinds {
                for i in 0..<4 {
                    let o = exits.muzzleOffset(type: type, index: i, angle: ship.angle, nose: 0)
                    guard o.x != 0 || o.y != 0 else { continue }
                    let dot = SKShapeNode(circleOfRadius: 1.6)
                    dot.fillColor = c; dot.strokeColor = .black; dot.lineWidth = 0.5
                    dot.position = CGPoint(x: o.x, y: o.y)
                    pointsNode.addChild(dot)
                }
            }
        }
        if let p = world?.player, let node = shipNode { overlay(on: node, ship: p, radius: shipRadius) }
        for npc in world.npcs {
            guard let n = npcNodes[npc.entityID] else { continue }
            overlay(on: n.container, ship: npc, radius: n.radius)
        }
        for v in planetVisuals {
            guard let node = planetNodeByID[v.id], node.childNode(withName: Self.hdOverlayName) == nil else { continue }
            let label = SKLabelNode(fontNamed: "Menlo-Bold")
            label.name = Self.hdOverlayName; label.fontSize = 9; label.zPosition = 40
            let sprite = game.spob(v.id).flatMap { game.spin($0.graphicSpinID) }?.spriteID ?? 0
            let hd = HDGraphics.shared.isReady(sprite)
            label.text = "\(hd ? "HD" : "classic") · spöb \(v.id) · sprite \(sprite)"
            label.fontColor = hd ? SKColor(red: 0.3, green: 1, blue: 0.55, alpha: 0.9) : SKColor(white: 0.8, alpha: 0.6)
            label.position = CGPoint(x: 0, y: v.radius + 4)
            node.addChild(label)
        }
    }


    @discardableResult
    func debugSpawnHostiles(count: Int) -> Int {
        guard let galaxy, world != nil else {
            Log.scene.error("debugSpawnHostiles: no galaxy/world (game data not loaded)")
            return 0
        }
        let hulls = pickCombatHulls(galaxy: galaxy)
        guard !hulls.isEmpty else { return 0 }
        let player = world.player
        var spawned = 0
        for i in 0..<max(0, count) {
            let hull = hulls[i % hulls.count]
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let dist = world.rng.double(in: 400...900)
            let pos = player.position + Vec2(sin(bearing), cos(bearing)) * dist
            let ang = (player.position - pos).angle
            guard let ship = galaxy.makeLoadedShip(hull, at: pos, angle: ang,
                                                   skillScale: galaxy.skillVarianceScale(classOf: hull, rng: &world.rng)) else { continue }
            let brain = AIBrain(aiType: .interceptor, govt: ship.government)
            brain.provokedByPlayer = true          // hostile to the player regardless of diplomacy
            brain.targetID = player.entityID
            ship.brain = brain
            world.addNPC(ship, arrival: .hyperspace)
            spawned += 1
        }
        Log.scene.debug("debugSpawnHostiles: spawned \(spawned) attackers on the player")
        return spawned
    }

    /// Live only; the caller persists `systemReputation`.
    func debugSetLiveReputation(_ value: Int) {
        world.diplomacy?.setReputationHere(value)
    }

    func recordSmuggling(against govt: Int) {
        world.diplomacy?.recordSmuggling(against: govt)
    }

    // MARK: Original comm window (AI-42)

    /// AI-44 (0x00454910).
    func originalHailCheck(entityID: Int) -> OriginalComms.HailCheck? {
        guard let ship = world.ship(id: entityID), !ship.isPlayer else { return nil }
        return world.originalAI.hailCheck(ship, world: world)
    }

    func openOriginalComm(entityID: Int, playerCredits: Int,
                          context: OriginalComms.GreetingContext) -> OriginalComms.Session? {
        guard let ship = world.ship(id: entityID), !ship.isPlayer else { return nil }
        return world.originalAI.openComm(with: ship, world: world, playerCredits: playerCredits, context: context)
    }

    func originalKeepsPressingPlayer(entityID: Int) -> Bool {
        guard let ship = world.ship(id: entityID) else { return false }
        return world.originalAI.keepsPressingPlayer(ship, world: world)
    }

    func originalPressGreetings(_ session: OriginalComms.Session) -> OriginalComms.Answer? {
        guard let ship = world.ship(id: session.entityID) else { return nil }
        return world.originalAI.pressGreetings(session, ship: ship, world: world)
    }

    func originalPressAssistance(_ session: OriginalComms.Session) -> OriginalComms.Answer? {
        guard let ship = world.ship(id: session.entityID) else { return nil }
        return world.originalAI.pressAssistance(session, ship: ship, world: world)
    }

    func originalSettle(_ session: inout OriginalComms.Session, effect: OriginalComms.Effect, paid: Bool) -> Int? {
        guard let ship = world.ship(id: session.entityID) else { return nil }
        return world.originalAI.settle(&session, effect: effect, paid: paid, ship: ship, world: world)
    }

    func originalReleaseEscort(entityID: Int) {
        guard let ship = world.ship(id: entityID) else { return }
        world.originalAI.releaseEscort(ship, world: world)
    }

    /// 0x00480098.
    func noteStellarCommOpened() {
        world.commQuoteRoll = -1
    }

    /// AI-29.
    func resolvePlayerBoarding(byShipID boarderID: Int, ratio: Int, playerCargo: [Int: Int],
                               playerCredits: Int) -> (cargo: [Int: Int], credits: Int) {
        world.resolvePlayerBoarding(byShipID: boarderID, ratio: ratio, playerCargo: playerCargo,
                                    playerCargoCapacity: world.player.cargoCapacity,
                                    playerCredits: playerCredits)
    }

    /// `hud.credits` is a cached copy: call after any edit to `pilot.state.credits` while a scene is up.
    func debugSyncCredits(_ credits: Int) {
        hud?.credits = credits
    }

    func syncLiveHUDStats(fuel: Double, maxFuel: Double, shield: Double, maxShield: Double,
                          armor: Double, maxArmor: Double) {
        hud?.fuel = maxFuel > 0 ? fuel / maxFuel : 0
        hud?.maxFuel = maxFuel
        hud?.jumps = Int((fuel / 100).rounded(.down))
        hud?.shield = maxShield > 0 ? max(0, shield) / maxShield : 0
        hud?.armor = maxArmor > 0 ? max(0, armor) / maxArmor : 1
    }

    /// For outfit bombs (oütf ModType 47/50), which bypass the hit pipeline.
    func triggerPlayerOutfitExplosion(radius: Double = 32, boomID: Int? = nil) {
        guard let world, let player = playerShip else { return }
        world.emitExplosion(at: player.position, radius: radius, boomID: boomID)
    }


    private func applyDebugCheats(to player: Ship) {
        guard let debug else { return }
        if player.invulnerable != debug.godMode { player.invulnerable = debug.godMode }
        if debug.godMode {
            player.shield = player.maxShield
            player.armor = player.maxArmor
            player.ionCharge = 0
        }
        if debug.infiniteFuel, player.maxFuel > 0 {
            player.fuel = player.maxFuel
        }
    }


    @discardableResult
    func debugSpawnEscorts(count: Int, hull: Int? = nil) -> Int {
        guard let galaxy, world != nil else {
            Log.scene.error("debugSpawnEscorts: no galaxy/world (game data not loaded)")
            return 0
        }
        let hulls = hull.map { [$0] } ?? pickCombatHulls(galaxy: galaxy)
        guard !hulls.isEmpty else { return 0 }
        let player = world.player
        var spawned = 0
        for i in 0..<max(0, count) {
            let h = hulls[i % hulls.count]
            let bearing = world.rng.double(in: 0...(2 * .pi))
            let dist = world.rng.double(in: 300...600)
            let pos = player.position + Vec2(sin(bearing), cos(bearing)) * dist
            guard let ship = galaxy.makeLoadedShip(h, government: player.government,
                                                   at: pos, angle: player.angle,
                                                   skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng)) else { continue }
            world.addNPC(ship, arrival: .hyperspace)
            world.recruitEscort(ship)      // wire the AI into the player's wing
            spawned += 1
        }
        Log.scene.debug("debugSpawnEscorts: recruited \(spawned) escorts (hull \(hull.map(String.init) ?? "varied"))")
        return spawned
    }

    enum DebugDisposition { case hostile, escort, neutral }
    @discardableResult
    func debugSpawnShip(hull: Int, govt: Int? = nil, as disposition: DebugDisposition) -> Bool {
        guard let galaxy, world != nil else { return false }
        let player = world.player
        let bearing = world.rng.double(in: 0...(2 * .pi))
        let dist = world.rng.double(in: 400...800)
        let pos = player.position + Vec2(sin(bearing), cos(bearing)) * dist
        let ang = (player.position - pos).angle
        let team = disposition == .escort ? player.government : govt
        guard let ship = galaxy.makeLoadedShip(hull, government: team, at: pos, angle: ang,
                                               skillScale: galaxy.skillVarianceScale(classOf: hull, rng: &world.rng)) else { return false }
        switch disposition {
        case .hostile:
            let brain = AIBrain(aiType: .interceptor, govt: ship.government)
            brain.provokedByPlayer = true
            brain.targetID = player.entityID
            ship.brain = brain
            world.addNPC(ship, arrival: .hyperspace)
        case .escort:
            world.addNPC(ship, arrival: .hyperspace)
            world.recruitEscort(ship)
        case .neutral:
            ship.brain = AIBrain(aiType: .braveTrader, govt: ship.government)
            world.addNPC(ship, arrival: .hyperspace)
        }
        return true
    }

    @discardableResult
    func debugDisableAllHostiles() -> Int {
        guard world != nil else { return 0 }
        var n = 0
        for s in world.npcs where s.isAlive && !s.disabled && isHostileToPlayer(s) {
            s.shield = 0
            s.armor = max(1, s.maxArmor * 0.05)
            s.disabled = true
            n += 1
        }
        Log.scene.debug("debugDisableAllHostiles: disabled \(n) ships")
        return n
    }

    @discardableResult
    func debugDestroyAllHostiles() -> Int {
        guard world != nil else { return 0 }
        var n = 0
        for s in world.npcs where s.isAlive && isHostileToPlayer(s) {
            s.shield = 0
            s.armor = 0                 // next despawn sweep clears it as a kill
            n += 1
        }
        Log.scene.debug("debugDestroyAllHostiles: killed \(n) ships")
        return n
    }

    @discardableResult
    func debugClearAllNPCs() -> Int {
        guard world != nil else { return 0 }
        let n = world.npcs.count
        world.removeAllNPCs()
        return n
    }

    @discardableResult
    func debugDestroyShip(entityID: Int) -> Bool {
        guard let s = npc(id: entityID), s.isAlive else { return false }
        s.shield = 0
        s.armor = 0
        Log.scene.notice("debugDestroyShip: killed \(LogTag.ship(id: entityID, name: s.name), privacy: .public)")
        return true
    }

    @discardableResult
    func debugDisableShip(entityID: Int) -> Bool {
        guard let s = npc(id: entityID), s.isAlive else { return false }
        s.disabled = true
        Log.scene.notice("debugDisableShip: disabled \(LogTag.ship(id: entityID, name: s.name), privacy: .public)")
        return true
    }

    func debugCaptureShip(entityID: Int) -> (entityID: Int, shipType: Int, name: String)? {
        guard let s = npc(id: entityID), s.isAlive else { return nil }
        return (entityID, s.shipTypeID, s.name)
    }

    @discardableResult
    func debugConquerStellar(spobID: Int) -> Bool {
        guard let world, let spob = galaxy?.game.spob(spobID) else { return false }
        let already = world.dominatedStellars.contains(spobID)
        world.debugForceDominate(spobID: spobID)
        guard !already else { return false }
        Log.scene.notice("debugConquerStellar: dominated \(LogTag.spob(id: spobID, name: spob.name), privacy: .public)")
        return true
    }

    func cyclePlanet(reverse: Bool = false) {
        guard !planetVisuals.isEmpty else { return }
        let ids = planetVisuals.map(\.id)
        let currentIdx = selectedPlanetID.flatMap { id in ids.firstIndex(of: id) }
        let step = reverse ? -1 : 1
        let next = ((currentIdx.map { $0 + step } ?? 0) % ids.count + ids.count) % ids.count
        selectPlanet(ids[next])
    }

    private func isHostileToPlayer(_ s: Ship) -> Bool {
        if s.brain?.provokedByPlayer == true { return true }
        return world.diplomacy?.areEnemies(s.government, world.player.government) ?? false
    }

    var liveHostileCount: Int {
        guard world != nil else { return 0 }
        return world.npcs.filter { $0.isAlive && isHostileToPlayer($0) }.count
    }
    var liveEscortCount: Int { world?.playerEscorts.count ?? 0 }

    /// Drains; a fresh `Diplomacy` is built every jump. `persistSharedEncounter` false: co-op visitor, don't persist.
    var persistSharedEncounter: Bool { world?.persistSharedEncounter ?? true }

    func consumeReputationDelta() -> [Int: Int] { world.diplomacy?.consumeReputationDelta() ?? [:] }

    func consumeCrimeEvents() -> [(kind: CrimeKind, victim: Int)] { world.diplomacy?.consumeCrimeEvents() ?? [] }

    /// Drains; safe from multiple sync points.
    func consumeCombatRatingDelta() -> Int {
        world.diplomacy?.consumeCombatRatingDelta() ?? 0
    }

    func syncPlayerCombatRating(_ rating: Int) {
        world?.playerCombatRating = rating
    }


    private func updateAIDebug() {
        guard debug?.aiDebugEnabled == true else {
            if aiDebugBuilt { clearAIDebug() }
            return
        }
        ensureAIDebugNodes()

        let targetPath = CGMutablePath()
        let leaderPath = CGMutablePath()
        var seen = Set<Int>()

        for npc in world.npcs where npc.isAlive {
            guard let brain = npc.brain else { continue }
            seen.insert(npc.entityID)
            let from = CGPoint(x: npc.position.x, y: npc.position.y)

            if let tid = brain.targetID ?? npc.currentTargetID, let t = world.ship(id: tid) {
                targetPath.move(to: from)
                targetPath.addLine(to: CGPoint(x: t.position.x, y: t.position.y))
            }
            if let lid = brain.leaderID, let leader = world.ship(id: lid) {
                leaderPath.move(to: from)
                leaderPath.addLine(to: CGPoint(x: leader.position.x, y: leader.position.y))
            }

            let label = aiLabelNodes[npc.entityID] ?? makeAILabel(for: npc.entityID)
            label.position = CGPoint(x: from.x, y: from.y + CGFloat(npc.radius) + 18)
            label.text = aiLabelText(npc, brain)
            label.fontColor = aiStateColor(brain.state)
        }

        aiTargetLines?.path = targetPath
        aiLeaderLines?.path = leaderPath

        for (id, node) in aiLabelNodes where !seen.contains(id) {
            node.removeFromParent()
            aiLabelNodes[id] = nil
        }
    }

    private func ensureAIDebugNodes() {
        guard !aiDebugBuilt else { return }
        func lineNode(_ color: SKColor) -> SKShapeNode {
            let n = SKShapeNode()
            n.strokeColor = color
            n.lineWidth = 1
            n.alpha = 0.7
            aiDebugLayer.addChild(n)
            return n
        }
        aiTargetLines = lineNode(SKColor(red: 0.95, green: 0.3, blue: 0.25, alpha: 1))  // combat target
        aiLeaderLines = lineNode(SKColor(red: 0.4, green: 0.9, blue: 0.45, alpha: 1))   // formation link
        aiDebugBuilt = true
    }

    private func clearAIDebug() {
        aiDebugLayer.removeAllChildren()
        aiTargetLines = nil
        aiLeaderLines = nil
        aiLabelNodes.removeAll()
        aiDebugBuilt = false
    }

    private func makeAILabel(for id: Int) -> SKLabelNode {
        let label = SKLabelNode(fontNamed: "Menlo-Bold")
        label.fontSize = 8
        label.verticalAlignmentMode = .bottom
        label.horizontalAlignmentMode = .center
        aiDebugLayer.addChild(label)
        aiLabelNodes[id] = label
        return label
    }

    private func aiLabelText(_ npc: Ship, _ brain: AIBrain) -> String {
        var text = aiStateAbbrev(brain.state)
        if let tid = brain.targetID { text += "→\(tid)" }
        if brain.leaderID != nil { text += " E\(brain.formationSlot)" }
        return text
    }

    private func aiStateAbbrev(_ state: AIState) -> String {
        switch state {
        case .spawning:   return "SPAWN"
        case .traveling:  return "TRVL"
        case .landing:    return "LAND"
        case .docked:     return "DOCK"
        case .patrolling: return "PATRL"
        case .orbiting:   return "ORBIT"
        case .attacking:  return "ATK"
        case .fleeing:    return "FLEE"
        case .departing:  return "DEPRT"
        case .escorting:  return "ESCRT"
        case .assisting:  return "ASSIST"
        case .scanning:   return "SCAN"
        }
    }

    private func aiStateColor(_ state: AIState) -> SKColor {
        switch state {
        case .attacking:
            return SKColor(red: 0.95, green: 0.35, blue: 0.3, alpha: 1)
        case .fleeing, .departing:
            return SKColor(red: 1.0, green: 0.7, blue: 0.3, alpha: 1)
        case .traveling, .landing, .docked:
            return SKColor(red: 0.4, green: 0.8, blue: 1.0, alpha: 1)
        case .escorting, .assisting, .scanning:
            return SKColor(red: 0.45, green: 0.9, blue: 0.5, alpha: 1)
        case .patrolling, .orbiting, .spawning:
            return SKColor(white: 0.85, alpha: 1)
        }
    }
}
