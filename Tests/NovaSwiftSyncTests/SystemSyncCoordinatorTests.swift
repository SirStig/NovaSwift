import XCTest
@testable import NovaSwiftSync
import NovaSwiftEngine
import NovaSwiftNet

final class SystemSyncCoordinatorTests: XCTestCase {

    private func combatStats() -> ShipStats {
        ShipStats(maxSpeed: 100, acceleration: 50, turnRate: .pi)
    }

    func testTwoWorldsSyncPlayersEndToEnd() {
        let net = LoopbackNetwork()
        let tA = LoopbackTransport(peerID: "A", network: net)
        let tC = LoopbackTransport(peerID: "C", network: net)
        let sessionA = NetSession(transport: tA)   // authority
        let sessionC = NetSession(transport: tC)   // client
        tA.connect(); tC.connect()

        let coordA = SystemSyncCoordinator(localPlayerID: "A")
        let coordC = SystemSyncCoordinator(localPlayerID: "C")

        let authorityPlayer = Ship(name: "Authority", stats: combatStats())
        let worldA = World(player: authorityPlayer)
        let clientShipOnAuthority = Ship(name: "Client", stats: combatStats(),
                                         position: Vec2(500, 0))
        worldA.spawnRemotePlayer(clientShipOnAuthority,
                                 info: RemotePlayerInfo(peerID: "C", name: "Client"),
                                 arrival: .populate)

        let clientPlayer = Ship(name: "Client", stats: combatStats(), position: Vec2(500, 0))
        let worldC = World(player: clientPlayer)

        sessionA.onInput = { frame, peer in coordA.receiveInput(frame, from: peer) }
        sessionC.onSnapshot = { snap, peer in coordC.apply(snap, to: worldC, authorityPeer: peer) }

        var authorityIntent = ControlIntent(); authorityIntent.thrust = true
        var clientIntent = ControlIntent(); clientIntent.thrust = true
        worldA.intent = authorityIntent

        let dt = 1.0 / 30.0
        for t in 1...30 {
            let tick = UInt32(t)
            worldC.intent = clientIntent
            worldC.step(dt)
            sessionC.sendInput(coordC.input(from: clientIntent, tick: tick, seq: tick), to: "A")
            coordA.applyInputs(to: worldA)
            worldA.step(dt)
            sessionA.broadcastSnapshot(coordA.snapshot(of: worldA, tick: tick))
        }

        let mirrors = worldC.remotePlayerShips
        XCTAssertEqual(mirrors.count, 1, "the authority's player should appear once in the client's world")
        let authorityMirror = try! XCTUnwrap(mirrors.first)
        XCTAssertEqual(authorityMirror.name, "Authority")
        XCTAssertEqual(authorityMirror.remotePlayer?.peerID, "A")
        XCTAssertEqual(authorityMirror.position.x, authorityPlayer.position.x, accuracy: 1e-6)
        XCTAssertEqual(authorityMirror.position.y, authorityPlayer.position.y, accuracy: 1e-6)
        XCTAssertGreaterThan(authorityMirror.position.y, 0, "the authority thrusted; its mirror should have moved")

        XCTAssertGreaterThan(clientShipOnAuthority.position.y, 0,
                             "the client's inputs should have driven its ship on the authority")
        XCTAssertEqual(clientShipOnAuthority.position.y, clientPlayer.position.y, accuracy: 5.0,
                       "authoritative and predicted client tracks should stay close")
    }

    func testDepartedPlayerMirrorIsRemoved() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))

        let present = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 7, playerID: "friend", name: "Friend", x: 10, y: 20,
                         vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        let r1 = coord.apply(present, to: world, authorityPeer: "friend")
        XCTAssertEqual(r1.injected.count, 1)
        XCTAssertEqual(world.remotePlayerShips.count, 1)
        XCTAssertEqual(world.remotePlayerShips.first?.position.x, 10)

        let moved = WorldSnapshot(tick: 2, ackInputSeq: 0, ships: [
            ShipNetState(id: 7, playerID: "friend", name: "Friend", x: 99, y: 20,
                         vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        let r2 = coord.apply(moved, to: world, authorityPeer: "friend")
        XCTAssertTrue(r2.injected.isEmpty)
        XCTAssertEqual(world.remotePlayerShips.first?.position.x, 99)

        let gone = WorldSnapshot(tick: 3, ackInputSeq: 0, ships: [])
        let r3 = coord.apply(gone, to: world, authorityPeer: "friend")
        XCTAssertEqual(r3.removed.count, 1)
        XCTAssertTrue(world.remotePlayerShips.isEmpty)
    }

    func testOwnShipInSnapshotIsNotMirrored() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", name: "Me", x: 1, y: 2, vx: 0, vy: 0,
                         angle: 0, shield: 100, armor: 100, control: .remote),
            ShipNetState(id: 3, playerID: nil, name: "Pirate", x: 5, y: 5, vx: 0, vy: 0,
                         angle: 0, shield: 100, armor: 100, control: .ai),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")
        XCTAssertTrue(world.remotePlayerShips.isEmpty, "neither our own ship nor an NPC should mirror as a remote player")
    }

    func testAuthorityInjectsAndRemovesClientMirrorsFromPresence() {
        let coord = SystemSyncCoordinator(localPlayerID: "A")
        let world = World(player: Ship(name: "A", stats: combatStats()))

        let r1 = coord.syncClients([(id: "B", name: "Bo"), (id: "C", name: "Cy")], into: world)
        XCTAssertEqual(r1.injected.count, 2)
        XCTAssertEqual(Set(world.remotePlayerShips.map { $0.remotePlayer!.peerID }), ["B", "C"])

        let r2 = coord.syncClients([(id: "B", name: "Bo"), (id: "C", name: "Cy")], into: world)
        XCTAssertTrue(r2.injected.isEmpty && r2.removed.isEmpty)

        var thrust = NetIntent(); thrust.thrust = true
        coord.receiveInput(InputFrame(tick: 1, seq: 1, intent: thrust), from: "B")
        coord.applyInputs(to: world)
        let boShip = world.remotePlayerShips.first { $0.remotePlayer?.peerID == "B" }!
        XCTAssertEqual(world.remoteIntents[boShip.entityID]?.thrust, true)

        let r3 = coord.syncClients([(id: "B", name: "Bo")], into: world)
        XCTAssertEqual(r3.removed.count, 1)
        XCTAssertEqual(world.remotePlayerShips.map { $0.remotePlayer!.peerID }, ["B"])
    }

    func testClientMirrorsNPCsAndAdoptsAuthoritativeOwnHealth() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        world.player.shield = 100; world.player.armor = 100

        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                         x: 999, y: 999, vx: 0, vy: 0, angle: 0, shield: 40, armor: 55, control: .remote),
            ShipNetState(id: 5, playerID: "friend", shipTypeID: 129, name: "Bo",
                         x: 10, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
            ShipNetState(id: 9, playerID: nil, shipTypeID: 130, name: "Pirate",
                         x: 20, y: 5, vx: 1, vy: 2, angle: 0.5, shield: 80, armor: 90, control: .ai),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")

        // The 999 gap is past the snap threshold, so it corrects at once.
        XCTAssertEqual(world.player.shield, 40, accuracy: 1e-9)
        XCTAssertEqual(world.player.armor, 55, accuracy: 1e-9)
        XCTAssertEqual(world.player.position.x, 999, accuracy: 1e-9)

        XCTAssertEqual(world.remotePlayerShips.map { $0.remotePlayer!.peerID }, ["friend"])
        let npcMirror = world.npcs.first { $0.networkMirror }
        XCTAssertNotNil(npcMirror)
        XCTAssertEqual(npcMirror?.name, "Pirate")
        XCTAssertEqual(npcMirror?.position.x, 20)
        XCTAssertEqual(npcMirror?.armor, 90)
        XCTAssertNil(npcMirror?.remotePlayer)   // an NPC, not a player

        let snap2 = WorldSnapshot(tick: 2, ackInputSeq: 0, ships: [
            ShipNetState(id: 5, playerID: "friend", shipTypeID: 129, name: "Bo",
                         x: 12, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        coord.apply(snap2, to: world, authorityPeer: "auth")
        XCTAssertFalse(world.npcs.contains { $0.networkMirror })
        XCTAssertEqual(world.remotePlayerShips.count, 1)
    }

    func testOwnShipSmallDriftBlendsRatherThanSnapping() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        world.player.position = Vec2(100, 100)

        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                         x: 106, y: 100, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")

        XCTAssertGreaterThan(world.player.position.x, 100)
        XCTAssertLessThan(world.player.position.x, 106)

        for _ in 0..<40 {
            coord.apply(snap, to: world, authorityPeer: "auth")
        }
        XCTAssertEqual(world.player.position.x, 106, accuracy: 0.1)
    }

    func testClientEchoesAuthorityShotsSkippingItsOwn() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))

        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                         x: 0, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ], shots: [
            ProjectileNetState(ownerID: 0, x: 1, y: 1, vx: 10, vy: 0, facing: 0, life: 2,
                               weaponID: 128, graphicSpinID: nil, spinShots: false, translucentShots: false),
            ProjectileNetState(ownerID: 9, x: 5, y: 5, vx: -8, vy: 0, facing: .pi, life: 3,
                               weaponID: 130, graphicSpinID: 500, spinShots: true, translucentShots: false),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")

        let visual = world.projectiles.filter { $0.visualOnly }
        XCTAssertEqual(visual.count, 1, "only the enemy shot echoes; our own is skipped")
        XCTAssertEqual(visual.first?.ownerID, 9)
        XCTAssertEqual(visual.first?.position.x, 5)
        XCTAssertEqual(visual.first?.weaponID, 130)

        let snap2 = WorldSnapshot(tick: 2, ackInputSeq: 0, ships: snap.ships, shots: [])
        coord.apply(snap2, to: world, authorityPeer: "auth")
        XCTAssertTrue(world.projectiles.filter { $0.visualOnly }.isEmpty)
    }

    func testClientEchoesAuthorityBeamsSkippingItsOwn() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))

        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                         x: 0, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ], beams: [
            BeamNetState(shooterID: 0, weaponID: 200, fromX: 0, fromY: 0, toX: 10, toY: 0,
                         hit: false, width: 2, color: nil),
            BeamNetState(shooterID: 9, weaponID: 201, fromX: 5, fromY: 5, toX: 25, toY: 5,
                         hit: true, width: 3, color: [1, 0, 0]),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")

        let echoes = world.activeBeams.filter { $0.visualOnly }
        XCTAssertEqual(echoes.count, 1)
        XCTAssertEqual(echoes.first?.shooterID, 9)
        XCTAssertEqual(echoes.first?.to.x, 25)
        XCTAssertEqual(echoes.first?.color?.r, 1)
        XCTAssertEqual(echoes.first?.color?.g, 0)

        world.step(0.1)
        XCTAssertEqual(world.activeBeams.filter { $0.visualOnly }.count, 1)

        coord.apply(WorldSnapshot(tick: 2, ackInputSeq: 0, ships: snap.ships), to: world, authorityPeer: "auth")
        XCTAssertTrue(world.activeBeams.filter { $0.visualOnly }.isEmpty)
    }

    func testVisualProjectileFliesAndExpiresWithoutDamage() {
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        let target = Ship(name: "T", stats: combatStats(), position: Vec2(10, 0))
        world.addNPC(target, arrival: .populate)
        let armorBefore = target.armor

        world.spawnVisualProjectile(position: Vec2(0, 0), velocity: Vec2(100, 0), facing: 0,
                                    life: 0.05, ownerID: 999, weaponID: 128,
                                    graphicSpinID: nil, spinShots: false, translucentShots: false)
        XCTAssertEqual(world.projectiles.count, 1)

        world.step(0.02)                       // flies through the target's position…
        XCTAssertEqual(target.armor, armorBefore, "a visual shot deals no damage")
        world.step(0.1)                        // …then its life runs out
        XCTAssertTrue(world.projectiles.isEmpty, "expired visual shot is removed")
    }

    func testEffectsBufferedThenFlushedIntoWorld() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))

        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                         x: 0, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ], effects: [
            EffectNetState(x: 10, y: 20, radius: 40, boomID: 300),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")

        world.step(1.0 / 30.0)
        XCTAssertFalse(world.events.contains {
            if case .explosion = $0 { return true } else { return false }
        }, "no explosion yet — buffered until flush")

        coord.flushEffects(into: world)
        let boom = world.events.first { if case .explosion = $0 { return true } else { return false } }
        XCTAssertNotNil(boom)
        if case let .explosion(at, radius, _, boomID) = boom {
            XCTAssertEqual(at.x, 10); XCTAssertEqual(at.y, 20)
            XCTAssertEqual(radius, 40); XCTAssertEqual(boomID, 300)
        }

        world.step(1.0 / 30.0)
        coord.flushEffects(into: world)
        XCTAssertFalse(world.events.contains {
            if case .explosion = $0 { return true } else { return false }
        })
    }

    func testPlayerMirrorSurvivesAuthorityHandoff() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))

        let fromAuth1 = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 5, playerID: "friend", shipTypeID: 128, name: "Bo",
                         x: 10, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        coord.apply(fromAuth1, to: world, authorityPeer: "auth1")
        XCTAssertEqual(world.remotePlayerShips.count, 1)
        let localID = world.remotePlayerShips.first!.entityID

        coord.resetForAuthorityChange()

        let fromAuth2 = WorldSnapshot(tick: 2, ackInputSeq: 0, ships: [
            ShipNetState(id: 99, playerID: "friend", shipTypeID: 128, name: "Bo",
                         x: 40, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
        ])
        coord.apply(fromAuth2, to: world, authorityPeer: "auth2")

        XCTAssertEqual(world.remotePlayerShips.count, 1, "still one friend — no blink")
        XCTAssertEqual(world.remotePlayerShips.first?.entityID, localID, "same local ship, updated in place")
        XCTAssertEqual(world.remotePlayerShips.first?.position.x, 40, "updated to the new authority's state")
    }

    func testPromoteToAuthorityAdoptsMirrors() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        let snap = WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [
            ShipNetState(id: 5, playerID: "friend", shipTypeID: 128, name: "Bo",
                         x: 0, y: 0, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .remote),
            ShipNetState(id: 9, playerID: nil, shipTypeID: 130, name: "Pirate",
                         x: 5, y: 5, vx: 0, vy: 0, angle: 0, shield: 100, armor: 100, control: .ai),
        ])
        coord.apply(snap, to: world, authorityPeer: "auth")
        XCTAssertEqual(world.remotePlayerShips.count, 1)
        XCTAssertEqual(world.npcs.filter { $0.networkMirror }.count, 1)

        let toPromote = coord.promoteToAuthority(world: world)
        XCTAssertEqual(toPromote.count, 1, "the NPC mirror is handed back for re-braining")
        XCTAssertEqual(toPromote.first?.name, "Pirate")

        var thrust = NetIntent(); thrust.thrust = true
        coord.receiveInput(InputFrame(tick: 1, seq: 1, intent: thrust), from: "friend")
        coord.applyInputs(to: world)
        let friend = world.remotePlayerShips.first { $0.remotePlayer?.peerID == "friend" }!
        XCTAssertEqual(world.remoteIntents[friend.entityID]?.thrust, true)
    }

    func testStaleInputIsDropped() {
        let coord = SystemSyncCoordinator(localPlayerID: "A")
        let world = World(player: Ship(name: "A", stats: combatStats()))
        world.spawnRemotePlayer(Ship(name: "C", stats: combatStats()),
                                info: RemotePlayerInfo(peerID: "C", name: "C"), arrival: .populate)

        var thrust = NetIntent(); thrust.thrust = true
        coord.receiveInput(InputFrame(tick: 5, seq: 5, intent: thrust), from: "C")
        coord.receiveInput(InputFrame(tick: 3, seq: 3, intent: NetIntent()), from: "C")

        coord.applyInputs(to: world)
        let mirror = world.remotePlayerShips.first!
        XCTAssertEqual(world.remoteIntents[mirror.entityID]?.thrust, true)
    }

    func testAuthorityAdoptsClientPoseSoHeadingCannotDesync() {
        // The client's pose must override the guessed spawn heading.
        let coord = SystemSyncCoordinator(localPlayerID: "A")
        let world = World(player: Ship(name: "A", stats: combatStats()))
        coord.syncClients([(id: "B", name: "Bo")], into: world)
        let pose = ShipPose(x: 120, y: -40, vx: 3, vy: 4, angle: 2.5)
        coord.receiveInput(InputFrame(tick: 1, seq: 1, intent: NetIntent(), pose: pose), from: "B")
        coord.applyInputs(to: world)
        let bo = world.remotePlayerShips.first { $0.remotePlayer?.peerID == "B" }!
        XCTAssertEqual(bo.angle, 2.5)
        XCTAssertEqual(bo.position.x, 120); XCTAssertEqual(bo.position.y, -40)
        XCTAssertEqual(bo.velocity.x, 3); XCTAssertEqual(bo.velocity.y, 4)
        XCTAssertEqual(coord.snapshot(of: world, tick: 1).clientPosesAuthoritative, true)

        let bad = ShipPose(x: .nan, y: 0, vx: 0, vy: 0, angle: 0)
        coord.receiveInput(InputFrame(tick: 2, seq: 2, intent: NetIntent(), pose: bad), from: "B")
        coord.applyInputs(to: world)
        XCTAssertEqual(bo.angle, 2.5)
    }

    func testClientSkipsOwnShipCorrectionWhenAuthorityAdoptsPoses() {
        let coord = SystemSyncCoordinator(localPlayerID: "me")
        let world = World(player: Ship(name: "Me", stats: combatStats()))
        world.player.position = Vec2(0, 0)
        let own = ShipNetState(id: 0, playerID: "me", shipTypeID: 128, name: "Me",
                               x: 100, y: 0, vx: 0, vy: 0, angle: 1, shield: 10, armor: 10, control: .remote)
        coord.apply(WorldSnapshot(tick: 1, ackInputSeq: 0, ships: [own], clientPosesAuthoritative: true),
                    to: world, authorityPeer: "A")
        XCTAssertEqual(world.player.position.x, 0)

        coord.apply(WorldSnapshot(tick: 2, ackInputSeq: 0, ships: [own]), to: world, authorityPeer: "A")
        XCTAssertGreaterThan(world.player.position.x, 0)
    }

    func testInputFrameWithoutPoseStillDecodes() throws {
        let json = #"{"tick":1,"seq":2,"intent":{"turnLeft":true,"turnRight":false,"thrust":false,"reverse":false,"afterburner":false,"firePrimary":false,"fireSecondary":false,"turnScale":1}}"#
        let frame = try JSONDecoder().decode(InputFrame.self, from: Data(json.utf8))
        XCTAssertNil(frame.pose)
        XCTAssertTrue(frame.intent.turnLeft)
    }

    func testWireAngleWrapsUnboundedHeadings() {
        let world = World(player: Ship(name: "A", stats: combatStats()))
        world.player.angle = 2_000.25
        let snap = WorldSnapshot.build(from: world, localPlayerID: "A", tick: 1, ackInputSeq: 0)
        let a = snap.ships[0].angle
        XCTAssertLessThanOrEqual(abs(a), .pi)
        XCTAssertEqual(cos(a), cos(2_000.25), accuracy: 1e-9)
        XCTAssertTrue(NetValidation.valid(snap.ships[0]))
        let pose = SystemSyncCoordinator(localPlayerID: "A").input(from: ControlIntent(), tick: 1, seq: 1, ship: world.player).pose!
        XCTAssertTrue(NetValidation.valid(pose))
    }
}
