import XCTest
@testable import NovaSwiftEngine
import NovaSwiftKit

final class HullBankTests: XCTestCase {
    private let tick = 1.0 / 30

    private func world() -> World {
        let p = Ship(name: "t", stats: ShipStats(speed: 300, acceleration: 300, turnRate: 1))
        p.maxArmor = 100; p.armor = 100
        p.fold.config.banks = true
        p.fold.configResolved = true
        return World(player: p)
    }
    private func run(_ w: World, _ steps: Int) { for _ in 0..<steps { w.step(tick) } }

    func testHeldTurnBanksTowardTheTurn() {
        let w = world()
        w.intent.turnRight = true
        run(w, 4)
        XCTAssertEqual(w.player.bankSign, 0, "a tap doesn't bank")
        run(w, 10)
        XCTAssertEqual(w.player.bankSign, -1, "right is set 2")
        w.intent.turnRight = false
        run(w, 1)
        XCTAssertEqual(w.player.bankSign, 0, "levels on release")
        run(w, 20)
        w.intent.turnLeft = true
        run(w, 14)
        XCTAssertEqual(w.player.bankSign, 1, "left is set 1")
    }

    func testReversingPassesThroughLevel() {
        let w = world()
        w.intent.turnRight = true
        run(w, 40)
        w.intent.turnRight = false
        w.intent.turnLeft = true
        var seen: [Int] = []
        for _ in 0..<40 { w.step(tick); if seen.last != w.player.bankSign { seen.append(w.player.bankSign) } }
        XCTAssertEqual(seen, [0, 1])
    }

    func testAssistedTurnReleasesWithTheRamp() {
        var b = HullBank()
        for _ in 0..<40 { b.tickPlayer(HullTurn(direction: 1, assisted: true)) }
        b.tickPlayer(HullTurn(direction: 0, assisted: true))
        XCTAssertEqual(b.direction, 1)
        for _ in 0..<20 { b.tickPlayer(HullTurn(direction: 0, assisted: true)) }
        XCTAssertEqual(b.direction, 0)
    }

    func testNPCBanksAtOnceUnderThrustAndRampsWhileCoasting() {
        func tick(_ g: inout EngineGlow, _ thrust: Double, _ dir: Int, holds: Bool = false) {
            g.tickNPC(calls: 1, thrustCommand: thrust, effectiveThrust: 1, holdsCourse: holds, jumping: false,
                      turn: HullTurn(direction: dir))
        }
        var burning = EngineGlow()
        tick(&burning, 1, -1)
        XCTAssertEqual(burning.bank.direction, -1)
        tick(&burning, 1, 0)
        XCTAssertEqual(burning.bank.direction, 0)
        var coasting = EngineGlow()
        for _ in 0..<6 { tick(&coasting, 0, 1) }
        XCTAssertEqual(coasting.bank.direction, 0)
        for _ in 0..<2 { tick(&coasting, 0, 1) }
        XCTAssertEqual(coasting.bank.direction, 1)
        for _ in 0..<10 { tick(&coasting, 0, 1, holds: true) }
        XCTAssertEqual(coasting.bank.direction, 0)
    }

    func testHullWithoutTheFlagNeverBanks() {
        let w = world()
        w.player.fold.config.banks = false
        w.intent.turnRight = true
        run(w, 40)
        XCTAssertEqual(w.player.bankSign, 0)
    }

    func testNetworkPosedShipBanksFromItsHeading() {
        let s = Ship(name: "m", stats: ShipStats(speed: 300, acceleration: 300, turnRate: 1))
        s.networkMirror = true
        s.fold.config.banks = true
        for _ in 0..<20 {
            s.angle += 0.05
            s.step(tick, intent: ControlIntent(), tuning: .default, rawCalls: 2)
            s.inferEngineGlow(calls: 2)
        }
        XCTAssertEqual(s.bankSign, -1)
    }
}
