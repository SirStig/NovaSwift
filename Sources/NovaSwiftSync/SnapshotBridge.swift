import NovaSwiftEngine
import NovaSwiftKit
import NovaSwiftNet

extension WorldSnapshot {
    /// One snapshot for all clients: players tagged `.remote` with `playerID`, NPCs `.ai`. Clients ignore their own echoed state.
    public static func build(from world: World, localPlayerID: String,
                             tick: UInt32, ackInputSeq: UInt32) -> WorldSnapshot {
        var ships: [ShipNetState] = []
        ships.reserveCapacity(world.allShips.count)
        for ship in world.allShips {
            // Dead client copies stay as `destroyed` so the owner learns of it.
            guard ship.isAlive || ship.remotePlayer != nil else { continue }
            let dead = !ship.isAlive
            let playerID: String?
            let control: NetControlSource
            if ship.isPlayer {
                playerID = localPlayerID
                control = .remote           // "another player" from a client's view
            } else if let info = ship.remotePlayer {
                playerID = info.peerID
                control = .remote
            } else {
                playerID = nil
                control = .ai
            }
            ships.append(ShipNetState(
                id: ship.entityID, playerID: playerID, shipTypeID: ship.shipTypeID,
                government: ship.government, name: ship.name,
                x: ship.position.x, y: ship.position.y,
                vx: ship.velocity.x, vy: ship.velocity.y,
                angle: wireAngle(ship.angle),
                // Clients own their maxima.
                shield: dead ? 0 : (ship.remotePlayer != nil ? min(ship.shield, ship.maxShield) : ship.shield),
                armor: dead ? 0 : (ship.remotePlayer != nil ? min(ship.armor, ship.maxArmor) : ship.armor),
                control: control, destroyed: dead ? true : nil,
                aiType: playerID == nil ? ship.brain?.aiType.rawValue : nil,
                personID: playerID == nil ? ship.personID : nil,
                leaderID: playerID == nil ? ship.brain?.leaderID : nil,
                formationSlot: playerID == nil ? ship.brain?.formationSlot : nil,
                fleetID: playerID == nil ? ship.brain?.fleetID : nil,
                fleetMember: playerID == nil && ship.brain?.isFleetMember == true ? true : nil,
                escortOrder: playerID == nil ? ship.brain?.escortOrder.rawValue : nil,
                behavior: playerID == nil ? ship.brain?.behaviorOverride.rawValue : nil))
        }
        // Visual only; damage rides ship health.
        var shots: [ProjectileNetState] = []
        shots.reserveCapacity(world.projectiles.count)
        for p in world.projectiles where p.alive && !p.visualOnly {
            shots.append(ProjectileNetState(
                ownerID: p.ownerID, x: p.position.x, y: p.position.y,
                vx: p.velocity.x, vy: p.velocity.y, facing: p.facing, life: p.life,
                weaponID: p.weaponID, graphicSpinID: p.graphicSpinID,
                spinShots: p.spinShots, translucentShots: p.translucentShots))
        }
        var beams: [BeamNetState] = []
        beams.reserveCapacity(world.activeBeams.count)
        for b in world.activeBeams where !b.visualOnly {
            beams.append(BeamNetState(
                shooterID: b.shooterID, weaponID: b.weaponID,
                fromX: b.from.x, fromY: b.from.y, toX: b.to.x, toY: b.to.y,
                hit: b.hit, width: b.width,
                color: b.color.map { [$0.r, $0.g, $0.b] },
                coronaColor: b.coronaColor.map { [$0.r, $0.g, $0.b] },
                coronaFalloff: b.coronaFalloff))
        }
        // Read `world.events` before the scene drains them.
        var effects: [EffectNetState] = []
        for event in world.events {
            if case let .explosion(at, radius, _, boomID) = event {
                effects.append(EffectNetState(x: at.x, y: at.y, radius: radius, boomID: boomID))
            }
        }
        return WorldSnapshot(tick: tick, ackInputSeq: ackInputSeq, ships: ships,
                             shots: shots, beams: beams, effects: effects)
    }
}

/// Headings are unbounded; receivers drop beyond ±1000 rad, so wrap to (-π, π].
func wireAngle(_ a: Double) -> Double {
    guard a.isFinite else { return a }
    var r = a.truncatingRemainder(dividingBy: 2 * .pi)
    if r > .pi { r -= 2 * .pi } else if r <= -.pi { r += 2 * .pi }
    return r
}
