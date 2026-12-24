import Foundation
import NovaSwiftEngine
import NovaSwiftKit
import NovaSwiftNet

/// Co-op per-system sync: elects the authority and runs both sides of `world.step`, shared by Apple and Godot.
public final class SystemSyncDriver {
    public let session: NetSession
    public let coordinator: SystemSyncCoordinator
    public var localPlayerID: String { session.localPlayerID }

    public private(set) var localSystemID: Int
    private var latestSnapshot: (snapshot: WorldSnapshot, from: String)?
    private var netTick: UInt32 = 0
    private var inputSeq: UInt32 = 0
    private var needsResync = true
    private var lastAuthorityID: String?
    private var wasAuthority = false
    /// A new `World` means every tracked entity id is stale.
    private weak var lastWorld: World?
    private var wasLanded = false
    /// Restored on system change when `carryEncounter` is false.
    private var sharedBaseline: (shield: Double, armor: Double)?
    private var sharedBaselineSystem: Int?

    /// The post-step hook must keep running while landed so the flag is sent.
    public var isLocalPlayerLanded = false

    public var onNotAuthority: (() -> Void)?
    public var onAuthorityPostStep: ((NetSession, [String]) -> Void)?

    public init(session: NetSession, localSystemID: Int) {
        self.session = session
        self.coordinator = SystemSyncCoordinator(localPlayerID: session.localPlayerID)
        self.localSystemID = localSystemID
    }


    public var onInvalidMessage: ((String, String) -> Void)?

    public func receiveInput(_ frame: InputFrame, from peer: String) {
        guard currentAuthorityID == localPlayerID, coLocatedIDs().contains(peer) else {
            onInvalidMessage?(peer, "input from a player not in this system"); return
        }
        guard NetValidation.valid(frame) else { onInvalidMessage?(peer, "bad input values"); return }
        coordinator.receiveInput(frame, from: peer)
    }

    public func receiveSnapshot(_ snapshot: WorldSnapshot, from peer: String) {
        // Only the authority's snapshot counts, or a griefer could overwrite it every frame.
        guard let authority = currentAuthorityID, authority != localPlayerID, peer == authority else {
            onInvalidMessage?(peer, "snapshot from a peer that is not this system's authority"); return
        }
        latestSnapshot = (snapshot, peer)
    }

    public func setLocalSystem(_ systemID: Int) {
        if systemID != localSystemID {
            localSystemID = systemID
            needsResync = true
        }
    }


    public func coLocatedIDs() -> [String] {
        guard localSystemID >= 0 else { return [] }
        return session.presence.values
            .filter { $0.currentSystemID == localSystemID && $0.playerID != localPlayerID }
            .map(\.playerID)
    }

    /// Smallest co-located player id; nil when alone.
    public var currentAuthorityID: String? {
        let others = coLocatedIDs()
        guard !others.isEmpty else { return nil }
        return ([localPlayerID] + others).min()
    }

    public var isSyncingSystem: Bool { currentAuthorityID != nil }

    private func fullClearMirrors(_ world: World) {
        let ids = world.npcs.filter { $0.remotePlayer != nil || $0.networkMirror }.map { $0.entityID }
        for id in ids { world.removeShip(entityID: id) }
        world.clearVisualProjectiles()
        world.clearVisualBeams()
        world.spawningPaused = false
        coordinator.reset()
        latestSnapshot = nil
    }

    private func promoteNPC(_ ship: Ship, in world: World) {
        ship.networkMirror = false
        if ship.brain != nil { return }
        let hullAI = world.galaxy?.game.ship(ship.shipTypeID)?.inherentAI ?? 0
        var raw = hullAI
        if let pid = ship.personID, let pers = world.galaxy?.game.pers(pid) {
            ship.personFlags = Int(pers.flags)
            if pers.aiType > 0 { raw = pers.aiType }
        }
        let resolved = AIType(raw: raw)
        let type: AIType = (1...4).contains(resolved.rawValue) ? resolved : .warship
        let brain = AIBrain(aiType: type, govt: ship.government)
        if let pid = ship.personID, let pers = world.galaxy?.game.pers(pid) {
            brain.personAggression = pers.aggression
            brain.personCoward = pers.coward
            brain.cadence = AIBrain.cadence(forAggress: pers.aggression)
        }
        ship.brain = brain
    }

    /// Persistence half of `deathReal`; the authority and solo players always keep what happened.
    private func applySharedEncounter(authority: String?, world: World) {
        let rules = session.sessionRules
        let visitor = authority != nil && authority != localPlayerID
        world.persistSharedEncounter = !visitor || rules.carryEncounter
        if let base = sharedBaseline, sharedBaselineSystem != localSystemID {
            if !rules.carryEncounter, world.player.isAlive {
                world.player.shield = min(world.player.maxShield, max(0, base.shield))
                let floor = rules.deathReal ? 0.0 : 1.0
                world.player.armor = min(world.player.maxArmor, max(floor, base.armor))
            }
            sharedBaseline = nil
            sharedBaselineSystem = nil
        }
        if visitor {
            if sharedBaseline == nil {
                sharedBaseline = (world.player.shield, world.player.armor)
                sharedBaselineSystem = localSystemID
            } else if world.player.shield >= world.player.maxShield - 0.5,
                      world.player.armor >= world.player.maxArmor - 0.5 {
                sharedBaseline = (world.player.shield, world.player.armor)
            }
        } else if rules.carryEncounter {
            sharedBaseline = nil
            sharedBaselineSystem = nil
        }
    }

    private func handleAuthorityChange(to authority: String?, iAmAuthority: Bool, world: World) {
        latestSnapshot = nil
        if authority == nil {
            fullClearMirrors(world)                              // dropped back to solo
        } else if iAmAuthority && !wasAuthority {
            let toPromote = coordinator.promoteToAuthority(world: world)
            for npc in toPromote { promoteNPC(npc, in: world) }
            world.clearVisualProjectiles(); world.clearVisualBeams()
            world.spawningPaused = false
        } else if !iAmAuthority && wasAuthority {
            // A smaller id joined.
            fullClearMirrors(world)
        } else {
            let npcIDs = world.npcs.filter { $0.networkMirror }.map { $0.entityID }
            for id in npcIDs { world.removeShip(entityID: id) }
            world.clearVisualProjectiles(); world.clearVisualBeams()
            coordinator.resetForAuthorityChange()
        }
    }

    public func syncPreStep(world: World) {
        let rules = session.sessionRules
        world.pvpAllowed = rules.allowPvP
        world.friendlyFireAllowed = rules.friendlyFire
        world.pvpDamageReal = rules.pvpDamageReal
        world.playerDeathReal = rules.deathReal
        coordinator.deathReal = rules.deathReal

        let authority = currentAuthorityID
        let iAmAuthority = (authority == localPlayerID)
        if !iAmAuthority { onNotAuthority?() }

        if lastWorld !== world {
            lastWorld = world
            needsResync = true      // a new World instance: same as `forceResync()`, no caller help needed
        }

        if needsResync {
            fullClearMirrors(world)
            needsResync = false
            wasAuthority = iAmAuthority
            lastAuthorityID = authority
        } else if authority != lastAuthorityID {
            handleAuthorityChange(to: authority, iAmAuthority: iAmAuthority, world: world)
            wasAuthority = iAmAuthority
            lastAuthorityID = authority
        }
        coordinator.suspendHealthAdoption = isLocalPlayerLanded
        if wasLanded && !isLocalPlayerLanded { coordinator.beginLaunchHold() }
        wasLanded = isLocalPlayerLanded
        applySharedEncounter(authority: authority, world: world)
        guard let authority else { return }

        if authority == localPlayerID {
            let presence = session.presence
            let clients = coLocatedIDs().map { (id: $0, name: presence[$0]?.name ?? $0) }
            coordinator.syncClients(clients, into: world, makeShip: { [weak self] id, name in
                // The loadout hull beats the older presence hint.
                self?.buildMirror(shipTypeID: self?.coordinator.desiredShipType(for: id) ?? presence[id]?.shipTypeHint ?? -1,
                                  government: world.player.government, name: name,
                                  world: world, at: world.player.position + Vec2(220, 0))
                    ?? SystemSyncCoordinator.defaultClientShip(id, name)
            }, typeOf: { presence[$0]?.shipTypeHint })
            coordinator.applyInputs(to: world)
        } else if let (snapshot, from) = latestSnapshot, from == authority {
            if !world.spawningPaused {
                world.spawningPaused = true
                world.removeAINPCs()
            }
            let rejectedBefore = coordinator.rejectedEntries
            coordinator.apply(
                snapshot, to: world, authorityPeer: from,
                shipTypeKnown: world.galaxy.map { g in { g.shipSpec($0) != nil } },
                makeMirror: { [weak self] state in
                    self?.buildMirror(shipTypeID: state.shipTypeID, government: world.player.government,
                                      name: state.name, world: world,
                                      at: Vec2(state.x, state.y), angle: state.angle)
                        ?? SystemSyncCoordinator.defaultMirror(state)
                },
                makeNPCMirror: { [weak self] state in
                    self?.buildMirror(shipTypeID: state.shipTypeID, government: state.government,
                                      name: state.name, world: world,
                                      at: Vec2(state.x, state.y), angle: state.angle)
                        ?? SystemSyncCoordinator.defaultMirror(state)
                })
            latestSnapshot = nil
            if coordinator.rejectedEntries > rejectedBefore { onInvalidMessage?(from, "snapshot with impossible ships") }
        }
    }

    public func syncPostStep(world: World) {
        guard let authority = currentAuthorityID else { return }
        netTick &+= 1
        if authority == localPlayerID {
            let base = coordinator.snapshot(of: world, tick: netTick)
            let others = coLocatedIDs()
            for id in others {
                session.sendSnapshot(coordinator.snapshot(for: id, from: base), to: id)
            }
            onAuthorityPostStep?(session, others)
        } else {
            inputSeq &+= 1
            session.sendInput(coordinator.input(from: world.intent, tick: netTick, seq: inputSeq,
                                                 ship: world.player, landed: isLocalPlayerLanded), to: authority)
            coordinator.flushEffects(into: world)
        }
    }

    public func forceResync() { needsResync = true }

    public func reset() {
        latestSnapshot = nil
        lastAuthorityID = nil
        wasAuthority = false
        needsResync = false
        netTick = 0
        inputSeq = 0
        wasLanded = false
        sharedBaseline = nil
        sharedBaselineSystem = nil
    }

    private func buildMirror(shipTypeID: Int, government: Int, name: String, world: World,
                             at position: Vec2, angle: Double = 0) -> Ship? {
        guard shipTypeID >= 0,
              let ship = world.galaxy?.makeShip(shipTypeID, government: government,
                                                at: position, angle: angle)
        else { return nil }
        return ship
    }
}
