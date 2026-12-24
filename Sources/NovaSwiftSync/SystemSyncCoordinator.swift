import Foundation
import NovaSwiftEngine
import NovaSwiftKit
import NovaSwiftNet

/// Drives Layer-2 per-system simulation sync between one local `World` and the
/// co-located peers, on top of a `NetSession`. It is deliberately transport- and
/// loop-agnostic: the app calls the role-appropriate methods from its game loop
/// and does the actual `NetSession.sendInput`/`broadcastSnapshot` — this type only
/// maps engine state ⇄ wire types and owns the small amount of per-system state
/// (the client's authority-id → local-mirror-id map, and the authority's freshest
/// input per client).
///
/// Roles (a system's authority is chosen from presence app-side):
/// - **Authority** owns the live `World`. Each frame: `applyInputs(to:)` before
///   `world.step` so co-located friends' ships move under the inputs they sent,
///   then `snapshot(of:tick:)` after the step to broadcast.
/// - **Client** predicts its own ship locally and mirrors everyone else. Feed
///   received snapshots to `apply(_:to:authorityPeer:)`, and send
///   `input(from:tick:seq:)` each frame.
///
/// Scope of this slice: **player ships** (the "come help me" core). NPC/projectile
/// sync rides the same snapshot channel and is layered on next. See
/// `docs/development/MULTIPLAYER.md`.
public final class SystemSyncCoordinator {
    public let localPlayerID: String

    /// Keyed by playerID so mirrors survive an authority handoff.
    private var playerMirrorID: [String: Int] = [:]
    private var npcMirrorIDByAuthorityID: [Int: Int] = [:]
    /// Replayed after the world's step, which clears events.
    private var pendingEffects: [EffectNetState] = []
    public private(set) var rejectedEntries = 0
    public var deathReal = true

    /// Drops stale unreliable frames by `seq`.
    private var latestInput: [String: NetIntent] = [:]
    private var highestSeq: [String: UInt32] = [:]
    private var pendingPose: [String: ShipPose] = [:]
    private var clientShipID: [String: Int] = [:]
    public var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }

    private var lastInputAt: [String: Double] = [:]
    /// After this, treat all controls as released.
    public static let staleInputSeconds = 0.5
    private var pendingLoadout: [String: ShipLoadoutNet] = [:]
    private var loadoutDirty: Set<String> = []
    private var appliedLoadoutKey: [String: [Double]] = [:]
    private var ackedLoadoutRev: [String: UInt32] = [:]
    private var typeRebuildFailed: [String: Int] = [:]
    private var clientLife: [String: UInt32] = [:]
    /// No re-injection until the client reports a new life.
    private struct DeathMark { var life: UInt32?; var at: Double; var lastType: Int; var name: String }
    private var deathPending: [String: DeathMark] = [:]
    private var landedClients: Set<String> = []
    private var pendingCredits: [String: [KillCreditNet]] = [:]
    private var creditSeq: [String: UInt32] = [:]
    private static let maxPendingCredits = 64

    private var lifeID: UInt32 = 1
    private var wasPlayerAlive = true
    private var loadoutRev: UInt32 = 0
    private var lastLoadoutKey: [Double]?
    private var lastLoadoutSentAt = -Double.infinity
    private var forceLoadout = true
    private var launchPending = false
    private var holdingHealth = false
    private var holdRev: UInt32?
    public static let loadoutRefreshSeconds = 2.0
    public var suspendHealthAdoption = false
    private var lastCreditSeq: UInt32 = 0
    private var pendingKillCredits: [KillCreditNet] = []

    public init(localPlayerID: String) {
        self.localPlayerID = localPlayerID
    }

    private func clearAuthorityState() {
        latestInput.removeAll()
        highestSeq.removeAll()
        pendingPose.removeAll()
        clientShipID.removeAll()
        lastInputAt.removeAll()
        pendingLoadout.removeAll()
        loadoutDirty.removeAll()
        appliedLoadoutKey.removeAll()
        ackedLoadoutRev.removeAll()
        typeRebuildFailed.removeAll()
        clientLife.removeAll()
        deathPending.removeAll()
        landedClients.removeAll()
        pendingCredits.removeAll()
        creditSeq.removeAll()
    }

    private func clearClientState() {
        pendingEffects.removeAll()
        pendingKillCredits.removeAll()
        lastCreditSeq = 0
        forceLoadout = true
        lastLoadoutKey = nil
        holdingHealth = false
        holdRev = nil
        launchPending = false
    }

    public func reset() {
        playerMirrorID.removeAll()
        npcMirrorIDByAuthorityID.removeAll()
        clearAuthorityState()
        clearClientState()
        lifeID &+= 1           // a fresh world is a fresh life: lets an authority re-create a destroyed copy
        wasPlayerAlive = true
    }

    /// NPC ids belong to the old authority; players are keyed by stable id.
    public func resetForAuthorityChange() {
        npcMirrorIDByAuthorityID.removeAll()
        clearAuthorityState()
        pendingEffects.removeAll()
        pendingKillCredits.removeAll()
        lastCreditSeq = 0
        forceLoadout = true     // the new authority has never seen our loadout
        lastLoadoutKey = nil
    }

    /// Blocks health adoption until the authority rebuilds our copy, or the stale copy undoes the landing repair.
    public func beginLaunchHold() {
        launchPending = true
        holdingHealth = true
        holdRev = nil
        forceLoadout = true
    }

    public func desiredShipType(for client: String) -> Int? {
        guard let t = pendingLoadout[client]?.shipTypeID, t >= 0 else { return nil }
        return t
    }

    public func flushEffects(into world: World) {
        if !pendingEffects.isEmpty {
            for e in pendingEffects {
                world.emitVisualExplosion(at: Vec2(e.x, e.y), radius: e.radius, boomID: e.boomID)
            }
            pendingEffects.removeAll(keepingCapacity: true)
        }
        if !pendingKillCredits.isEmpty {
            for c in pendingKillCredits {
                world.applyNetworkKillCredit(government: c.government, shipStrength: max(1, min(c.strength, 100_000)),
                                             missionID: c.missionID, disabled: c.disabled)
            }
            pendingKillCredits.removeAll(keepingCapacity: true)
        }
    }


    /// Client to authority handoff without respawn; use instead of `reset()`. Returns NPCs needing a brain and `networkMirror` cleared.
    @discardableResult
    public func promoteToAuthority(world: World) -> [Ship] {
        clientShipID.removeAll()
        for ship in world.remotePlayerShips {
            if let peer = ship.remotePlayer?.peerID { clientShipID[peer] = ship.entityID }
        }
        let npcs = world.npcs.filter { $0.networkMirror }
        playerMirrorID.removeAll()
        npcMirrorIDByAuthorityID.removeAll()
        pendingEffects.removeAll()
        return npcs
    }


    /// Population comes from presence, not snapshots.
    @discardableResult
    public func syncClients(_ clients: [(id: String, name: String)], into world: World,
                            makeShip: (String, String) -> Ship = SystemSyncCoordinator.defaultClientShip,
                            typeOf: (String) -> Int? = { _ in nil })
        -> (injected: [Int], removed: [Int])
    {
        var present = Set<String>()
        var injected: [Int] = []
        var removed: [Int] = []
        noteDeaths(in: world)
        for client in clients {
            let id = client.id
            present.insert(id)
            if landedClients.contains(id) {
                if let localID = clientShipID[id] {
                    world.removeShip(entityID: localID)
                    clientShipID[id] = nil
                    removed.append(localID)
                }
                continue
            }
            // Stay dead until a new life is reported (short cooldown for older builds).
            if let mark = deathPending[id] {
                let cleared: Bool
                if mark.life != nil || clientLife[id] != nil { cleared = clientLife[id] != mark.life }
                else { cleared = clock() - mark.at > 3 }
                guard cleared else {
                    if let localID = clientShipID[id], world.ship(id: localID) == nil { clientShipID[id] = nil }
                    continue
                }
                deathPending[id] = nil
            }
            let wanted = desiredShipType(for: id) ?? typeOf(id)
            if let localID = clientShipID[id], let existing = world.ship(id: localID) {
                // A living copy of the wrong hull is rebuilt in place.
                guard existing.isAlive, let wanted, wanted >= 0, existing.shipTypeID != wanted,
                      typeRebuildFailed[id] != wanted else { continue }
                let fresh = makeShip(id, client.name)
                guard fresh.shipTypeID == wanted else { typeRebuildFailed[id] = wanted; continue }
                fresh.position = existing.position
                fresh.velocity = existing.velocity
                fresh.angle = existing.angle
                world.removeShip(entityID: localID)
                removed.append(localID)
                let newID = world.spawnRemotePlayer(
                    fresh, info: RemotePlayerInfo(peerID: id, name: client.name), arrival: .populate)
                clientShipID[id] = newID
                injected.append(newID)
                configureCopy(fresh, for: id, world: world, fresh: false)
                continue
            }
            let ship = makeShip(id, client.name)
            let localID = world.spawnRemotePlayer(
                ship, info: RemotePlayerInfo(peerID: id, name: client.name),
                arrival: .populate)
            clientShipID[id] = localID
            injected.append(localID)
            configureCopy(ship, for: id, world: world, fresh: true)
        }
        for (clientID, localID) in clientShipID where !present.contains(clientID) {
            world.removeShip(entityID: localID)
            clientShipID[clientID] = nil
            removed.append(localID)
        }
        let known = Set(lastInputAt.keys).union(pendingLoadout.keys).union(deathPending.keys)
            .union(pendingCredits.keys).union(landedClients).union(latestInput.keys).union(pendingPose.keys)
        for clientID in known where !present.contains(clientID) {
            latestInput[clientID] = nil
            highestSeq[clientID] = nil
            pendingPose[clientID] = nil
            lastInputAt[clientID] = nil
            pendingLoadout[clientID] = nil
            loadoutDirty.remove(clientID)
            appliedLoadoutKey[clientID] = nil
            ackedLoadoutRev[clientID] = nil
            typeRebuildFailed[clientID] = nil
            clientLife[clientID] = nil
            deathPending[clientID] = nil
            landedClients.remove(clientID)
            pendingCredits[clientID] = nil
            creditSeq[clientID] = nil
        }
        return (injected, removed)
    }

    private func noteDeaths(in world: World) {
        for (client, localID) in clientShipID where deathPending[client] == nil {
            if let ship = world.ship(id: localID), !ship.isAlive {
                deathPending[client] = DeathMark(life: clientLife[client], at: clock(), lastType: ship.shipTypeID,
                                                 name: ship.remotePlayer?.name ?? client)
            }
        }
    }

    private func configureCopy(_ ship: Ship, for client: String, world: World, fresh: Bool) {
        guard let l = pendingLoadout[client] else { return }
        loadoutDirty.remove(client)
        ship.maxShield = l.maxShield
        ship.maxArmor = l.maxArmor
        ship.shieldRechargePerSec = l.shieldRegenPerSec
        ship.armorRechargePerSec = l.armorRegenPerSec
        if fresh {
            ship.shield = min(max(0, l.shield ?? l.maxShield), l.maxShield)
            ship.armor = min(max(1, l.armor ?? l.maxArmor), l.maxArmor)
        } else {
            ship.shield = min(ship.shield, l.maxShield)
            ship.armor = min(ship.armor, l.maxArmor)
        }
        // Rebuilding mounts resets cooldowns, so only on a changed set.
        let have = ship.weapons.flatMap { [Double($0.spec.id), Double($0.count)] }
        let want = l.weapons.flatMap { [Double($0.id), Double($0.count)] }
        if have != want, let galaxy = world.galaxy {
            ship.weapons = l.weapons.compactMap { w in
                guard let spec = galaxy.weaponSpec(w.id) else { return nil }
                return WeaponMount(spec: spec, ammo: spec.ammoPerShot > 0 ? max(0, w.ammo) : -1,
                                   count: max(1, min(w.count, 12)))
            }
        } else if have == want {
            for (mount, w) in zip(ship.weapons, l.weapons) where mount.ammo >= 0 && w.ammo >= 0 { mount.ammo = w.ammo }
        }
        appliedLoadoutKey[client] = l.stableKey
        if let rev = l.rev { ackedLoadoutRev[client] = rev }
    }

    public func receiveInput(_ frame: InputFrame, from client: String) {
        if let seen = highestSeq[client], frame.seq <= seen { return }
        highestSeq[client] = frame.seq
        latestInput[client] = frame.intent
        lastInputAt[client] = clock()
        if let pose = frame.pose, NetValidation.valid(pose) { pendingPose[client] = pose }
        if let life = frame.lifeID { clientLife[client] = life }
        if frame.landed == true { landedClients.insert(client) } else { landedClients.remove(client) }
        if let l = frame.loadout, NetValidation.valid(l) {
            pendingLoadout[client] = l
            loadoutDirty.insert(client)
        }
        if let ack = frame.ackCreditSeq, var list = pendingCredits[client] {
            list.removeAll { $0.seq <= ack }
            pendingCredits[client] = list
        }
    }

    /// Call before `world.step`. The client owns its movement: replaying relative keys alone keeps heading error forever.
    public func applyInputs(to world: World) {
        guard !latestInput.isEmpty || !pendingPose.isEmpty || !loadoutDirty.isEmpty else { return }
        let now = clock()
        for ship in world.remotePlayerShips {
            guard let peer = ship.remotePlayer?.peerID else { continue }
            if let pose = pendingPose.removeValue(forKey: peer) {
                ship.position = Vec2(pose.x, pose.y)
                ship.velocity = Vec2(pose.vx, pose.vy)
                ship.angle = pose.angle
            }
            if loadoutDirty.contains(peer), ship.isAlive { configureCopy(ship, for: peer, world: world, fresh: false) }
            if let intent = latestInput[peer] {
                if let at = lastInputAt[peer], now - at > Self.staleInputSeconds {
                    world.remoteIntents[ship.entityID] = nil     // silent client: coast, no fire
                } else {
                    world.remoteIntents[ship.entityID] = intent.engineIntent
                }
            }
        }
    }

    public func snapshot(of world: World, tick: UInt32, ackInputSeq: UInt32 = 0) -> WorldSnapshot {
        noteDeaths(in: world)
        var snap = WorldSnapshot.build(from: world, localPlayerID: localPlayerID,
                                       tick: tick, ackInputSeq: ackInputSeq)
        snap.clientPosesAuthoritative = true
        for i in snap.ships.indices where snap.ships[i].destroyed == true {
            if let owner = snap.ships[i].playerID { snap.ships[i].life = deathPending[owner]?.life }
        }
        for (client, mark) in deathPending where !snap.ships.contains(where: { $0.playerID == client }) {
            snap.ships.append(ShipNetState(
                id: -1, playerID: client, shipTypeID: mark.lastType, name: mark.name,
                x: 0, y: 0, vx: 0, vy: 0, angle: 0, shield: 0, armor: 0, control: .remote,
                destroyed: true, life: mark.life))
        }
        for credit in world.drainRemoteKillCredits() where clientShipID[credit.peerID] != nil {
            let seq = (creditSeq[credit.peerID] ?? 0) &+ 1
            creditSeq[credit.peerID] = seq
            var list = pendingCredits[credit.peerID] ?? []
            list.append(KillCreditNet(seq: seq, shipTypeID: credit.shipTypeID, government: credit.government,
                                      missionID: credit.missionID, strength: credit.strength, disabled: credit.disabled))
            if list.count > Self.maxPendingCredits { list.removeFirst(list.count - Self.maxPendingCredits) }
            pendingCredits[credit.peerID] = list
        }
        return snap
    }

    public func snapshot(for client: String, from base: WorldSnapshot) -> WorldSnapshot {
        var s = base
        s.ackInputSeq = highestSeq[client] ?? 0
        s.ackLoadoutRev = ackedLoadoutRev[client]
        if let c = pendingCredits[client], !c.isEmpty { s.credits = c }
        return s
    }


    public func input(from intent: ControlIntent, tick: UInt32, seq: UInt32, ship: Ship? = nil,
                      landed: Bool = false) -> InputFrame {
        let pose = ship.map {
            ShipPose(x: $0.position.x, y: $0.position.y, vx: $0.velocity.x, vy: $0.velocity.y, angle: wireAngle($0.angle))
        }
        var loadout: ShipLoadoutNet?
        if let ship, !landed {
            let alive = ship.isAlive
            if alive && !wasPlayerAlive { lifeID &+= 1; forceLoadout = true }
            wasPlayerAlive = alive
            if alive { loadout = nextLoadout(for: ship) }
        }
        return InputFrame(tick: tick, seq: seq, intent: NetIntent(intent), pose: pose, loadout: loadout,
                          landed: landed ? true : nil, lifeID: lifeID,
                          ackCreditSeq: lastCreditSeq > 0 ? lastCreditSeq : nil)
    }

    private func nextLoadout(for ship: Ship) -> ShipLoadoutNet? {
        var l = ShipLoadoutNet(
            shipTypeID: ship.shipTypeID, maxShield: ship.maxShield, maxArmor: ship.maxArmor,
            shieldRegenPerSec: ship.shieldRechargePerSec, armorRegenPerSec: ship.armorRechargePerSec,
            weapons: ship.weapons.compactMap { m in
                m.spec.id >= 0 ? WeaponMountNet(id: m.spec.id, count: max(1, min(m.count, 100)),
                                                ammo: max(-1, min(m.ammo, 1_000_000))) : nil
            },
            shield: max(0, ship.shield), armor: max(0, ship.armor))
        let now = clock()
        let key = l.stableKey
        let changed = key != lastLoadoutKey
        guard changed || forceLoadout || now - lastLoadoutSentAt >= Self.loadoutRefreshSeconds else { return nil }
        if changed || forceLoadout { loadoutRev &+= 1 }
        l.rev = loadoutRev
        lastLoadoutKey = key
        lastLoadoutSentAt = now
        forceLoadout = false
        if launchPending { holdRev = loadoutRev; launchPending = false }
        return l
    }

    /// Own ship: keep predicted position, adopt authority health and converge. Mirrors absent from the snapshot are removed.
    /// The client's spawner must be paused (`World.spawningPaused`).
    @discardableResult
    public func apply(_ rawSnapshot: WorldSnapshot, to world: World, authorityPeer: String,
                      shipTypeKnown: ((Int) -> Bool)? = nil,
                      makeMirror: (ShipNetState) -> Ship = SystemSyncCoordinator.defaultMirror,
                      makeNPCMirror: (ShipNetState) -> Ship = SystemSyncCoordinator.defaultMirror)
        -> (injected: [Int], removed: [Int])
    {
        // Never trust the wire.
        var snapshot = NetValidation.sanitized(rawSnapshot)
        if let shipTypeKnown {
            snapshot.ships = snapshot.ships.filter { $0.shipTypeID < 0 || shipTypeKnown($0.shipTypeID) }
        }
        rejectedEntries += (rawSnapshot.ships.count - snapshot.ships.count)
        var seenPlayerIDs = Set<String>()
        var seenNPCIDs = Set<Int>()
        var injected: [Int] = []
        var ownAuthorityID: Int?   // our ship's entity id in the authority's world

        for state in snapshot.ships {
            if state.playerID == localPlayerID {
                ownAuthorityID = state.id
                if state.destroyed == true {
                    // Ignore death notices from an earlier life or while landed.
                    if deathReal, state.life == nil || state.life == lifeID, !holdingHealth,
                       !suspendHealthAdoption, world.player.isAlive {
                        world.player.shield = 0
                        world.player.armor = 0
                    }
                    continue
                }
                // The authority's copy predates the repair until it confirms the rebuild.
                var adoptHealth = !suspendHealthAdoption
                if holdingHealth {
                    adoptHealth = false
                    if let need = holdRev {
                        if let ack = snapshot.ackLoadoutRev {
                            if ack >= need { holdingHealth = false; holdRev = nil; adoptHealth = !suspendHealthAdoption }
                        } else {
                            holdingHealth = false; holdRev = nil     // an authority that doesn't ack: resume next time
                        }
                    }
                }
                if adoptHealth {
                    world.player.shield = max(0, min(state.shield, world.player.maxShield))
                    world.player.armor = max(deathReal ? 0 : 1, min(state.armor, world.player.maxArmor))
                }
                // Authorities that adopt our pose echo it late; converging would drag us back.
                if snapshot.clientPosesAuthoritative != true {
                    reconcileOwnShip(world.player, authoritative: state)
                }
                continue
            }
            if let owner = state.playerID {
                if state.destroyed == true { continue }
                seenPlayerIDs.insert(owner)
                if let localID = playerMirrorID[owner], let ship = world.ship(id: localID) {
                    updateMirror(ship, from: state)
                } else {
                    let localID = world.spawnRemotePlayer(
                        makeMirror(state), info: RemotePlayerInfo(peerID: owner, name: state.name),
                        arrival: .populate)
                    playerMirrorID[owner] = localID
                    injected.append(localID)
                }
            } else {
                seenNPCIDs.insert(state.id)
                if let localID = npcMirrorIDByAuthorityID[state.id], let ship = world.ship(id: localID) {
                    updateMirror(ship, from: state)
                    adoptNPCIdentity(ship, from: state, world: world)
                } else {
                    let localID = world.spawnNetworkMirror(makeNPCMirror(state), arrival: .populate)
                    npcMirrorIDByAuthorityID[state.id] = localID
                    if let ship = world.ship(id: localID) { adoptNPCIdentity(ship, from: state, world: world) }
                    injected.append(localID)
                }
            }
        }

        var removed: [Int] = []
        for (owner, localID) in playerMirrorID where !seenPlayerIDs.contains(owner) {
            world.removeShip(entityID: localID)
            playerMirrorID[owner] = nil
            removed.append(localID)
        }
        for (authorityID, localID) in npcMirrorIDByAuthorityID where !seenNPCIDs.contains(authorityID) {
            world.removeShip(entityID: localID)
            npcMirrorIDByAuthorityID[authorityID] = nil
            removed.append(localID)
        }
        remapEscortLeaders(snapshot, world: world, ownAuthorityID: ownAuthorityID)

        world.clearVisualProjectiles()
        for shot in snapshot.shots where shot.ownerID != ownAuthorityID {
            world.spawnVisualProjectile(
                position: Vec2(shot.x, shot.y), velocity: Vec2(shot.vx, shot.vy),
                facing: shot.facing, life: shot.life, ownerID: shot.ownerID,
                weaponID: shot.weaponID, graphicSpinID: shot.graphicSpinID,
                spinShots: shot.spinShots, translucentShots: shot.translucentShots)
        }

        world.clearVisualBeams()
        for beam in snapshot.beams where beam.shooterID != ownAuthorityID {
            let color = beam.color.flatMap { c -> (r: Double, g: Double, b: Double)? in
                c.count == 3 ? (c[0], c[1], c[2]) : nil
            }
            let coronaColor = beam.coronaColor.flatMap { c -> (r: Double, g: Double, b: Double)? in
                c.count == 3 ? (c[0], c[1], c[2]) : nil
            }
            world.spawnVisualBeam(shooterID: beam.shooterID, weaponID: beam.weaponID,
                                  from: Vec2(beam.fromX, beam.fromY), to: Vec2(beam.toX, beam.toY),
                                  hit: beam.hit, width: beam.width, color: color,
                                  coronaColor: coronaColor, coronaFalloff: beam.coronaFalloff)
        }

        pendingEffects.append(contentsOf: snapshot.effects)
        // Resent until acked, so apply each seq once.
        if let credits = snapshot.credits {
            for c in credits.sorted(by: { $0.seq < $1.seq }) where c.seq > lastCreditSeq {
                pendingKillCredits.append(c)
                lastCreditSeq = c.seq
            }
        }
        return (injected, removed)
    }

    /// Older builds send none, so promotion falls back to the hull.
    private func adoptNPCIdentity(_ ship: Ship, from state: ShipNetState, world: World) {
        if let pid = state.personID, (1...100_000).contains(pid) { ship.personID = pid }
        let hasWire = state.aiType != nil || state.personID != nil || state.leaderID != nil
            || state.formationSlot != nil || state.fleetID != nil || state.fleetMember != nil
            || state.escortOrder != nil || state.behavior != nil
        let hullAI = world.galaxy?.game.ship(ship.shipTypeID)?.inherentAI ?? 0
        let pers = ship.personID.flatMap { world.galaxy?.game.pers($0) }
        guard hasWire || ship.brain != nil || hullAI >= 1 || pers != nil else { return }
        var raw = state.aiType ?? 0
        if raw < 1, let pers, pers.aiType > 0 { raw = pers.aiType }
        if raw < 1 { raw = hullAI }
        let resolved = AIType(raw: raw)
        let type: AIType = (1...4).contains(resolved.rawValue) ? resolved : .warship
        let brain = ship.brain ?? AIBrain(aiType: type, govt: ship.government)
        if (1...4).contains(resolved.rawValue) || ship.brain == nil { brain.aiType = type }
        brain.homeGovt = ship.government
        if let slot = state.formationSlot, (0...64).contains(slot) { brain.formationSlot = slot }
        if let fleet = state.fleetID { brain.fleetID = fleet }
        if state.fleetMember == true || state.fleetID != nil { brain.isFleetMember = true }
        if let order = state.escortOrder, let parsed = EscortOrder(rawValue: order) { brain.escortOrder = parsed }
        if let behavior = state.behavior, (-1...2).contains(behavior) {
            brain.behaviorOverride = MissionShipBehavior(raw: behavior)
        }
        if let pers {
            ship.personFlags = Int(pers.flags)
            brain.personAggression = pers.aggression
            brain.personCoward = pers.coward
            if state.aiType == nil { brain.cadence = AIBrain.cadence(forAggress: pers.aggression) }
        }
        ship.brain = brain
    }

    private func remapEscortLeaders(_ snapshot: WorldSnapshot, world: World, ownAuthorityID: Int?) {
        var authToLocal = npcMirrorIDByAuthorityID
        if let ownAuthorityID { authToLocal[ownAuthorityID] = World.playerEntityID }
        for state in snapshot.ships {
            if let owner = state.playerID, owner != localPlayerID, let local = playerMirrorID[owner] {
                authToLocal[state.id] = local
            }
        }
        for state in snapshot.ships where state.playerID == nil {
            guard let local = npcMirrorIDByAuthorityID[state.id],
                  let ship = world.ship(id: local) else { continue }
            ship.brain?.leaderID = state.leaderID.flatMap { authToLocal[$0] }
        }
    }

    private func updateMirror(_ ship: Ship, from state: ShipNetState) {
        ship.position = Vec2(state.x, state.y)
        ship.velocity = Vec2(state.vx, state.vy)
        ship.angle = state.angle
        ship.shield = state.shield
        ship.armor = state.armor
    }

    private static let ownShipBlendFactor = 0.15
    /// Beyond this the sims have desynced, so snap.
    private static let ownShipSnapDistance = 400.0
    private static let ownShipMaxCorrection = 60_000.0

    /// Correct our own predicted ship toward the authority's report of it. We don't
    /// keep an input-seq history to replay (no true client-side reconciliation
    /// yet — see docs/development/MULTIPLAYER.md), so this is a convergence correction: each
    /// snapshot nudges position/velocity a fraction of the way toward the
    /// authoritative value. Without this, the two sims run independent, unsynced
    /// physics steps (different `dt` sequences, possibly different per-device
    /// `gameSpeed`) with nothing ever pulling them back together, so any tiny
    /// per-frame difference compounds forever.
    private func reconcileOwnShip(_ ship: Ship, authoritative state: ShipNetState) {
        let authoritativePosition = Vec2(state.x, state.y)
        let authoritativeVelocity = Vec2(state.vx, state.vy)
        let error = (authoritativePosition - ship.position).length
        guard error > 0.01 else { return }
        guard error <= Self.ownShipMaxCorrection else { rejectedEntries += 1; return }
        if error > Self.ownShipSnapDistance {
            ship.position = authoritativePosition
            ship.velocity = authoritativeVelocity
            ship.angle = state.angle
        } else {
            ship.position = ship.position + (authoritativePosition - ship.position) * Self.ownShipBlendFactor
            ship.velocity = ship.velocity + (authoritativeVelocity - ship.velocity) * Self.ownShipBlendFactor
        }
    }

    /// Huge speed cap so dead reckoning isn't clamped.
    public static func defaultMirror(_ state: ShipNetState) -> Ship {
        let stats = ShipStats(maxSpeed: 1_000_000, acceleration: 0, turnRate: 0)
        let ship = Ship(name: state.name, stats: stats,
                        position: Vec2(state.x, state.y), angle: state.angle)
        ship.velocity = Vec2(state.vx, state.vy)
        ship.shield = state.shield
        ship.armor = state.armor
        return ship
    }

    public static func defaultClientShip(_ id: String, _ name: String) -> Ship {
        Ship(name: name, stats: ShipStats(maxSpeed: 300, acceleration: 200, turnRate: .pi))
    }
}
