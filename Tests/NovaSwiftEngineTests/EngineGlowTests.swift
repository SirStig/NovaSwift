import XCTest
@testable import NovaSwiftEngine
import NovaSwiftKit

final class EngineGlowTests: XCTestCase {
    private let tick = 1.0 / 30

    private func world(inertialess: Bool) -> World {
        let p = Ship(name: "t", stats: ShipStats(speed: 300, acceleration: 300, turnRate: 30))
        p.maxArmor = 100; p.armor = 100
        p.inertialess = inertialess
        return World(player: p)
    }
    private func run(_ w: World, _ steps: Int) { for _ in 0..<steps { w.step(tick) } }

    func testInertialessHullKeepsGlowingWhileItCoasts() {
        let w = world(inertialess: true)
        w.intent.thrust = true
        run(w, 90)
        XCTAssertGreaterThanOrEqual(w.player.engineGlow.level, 23)
        w.intent.thrust = false
        run(w, 150)
        XCTAssertGreaterThan(w.player.velocity.length, 0)
        XCTAssertGreaterThanOrEqual(w.player.engineGlow.level, 22, "glow follows speed, not the key")
        XCTAssertGreaterThan(w.player.engineGlow.brightness(steady: true), 0.5)
        w.intent.reverse = true
        run(w, 150)
        XCTAssertEqual(w.player.velocity.length, 0, accuracy: 1e-6)
        XCTAssertEqual(w.player.engineGlow.brightness(steady: true), 0, "dark once stopped")
    }

    func testOrdinaryHullFadesWhenThrustStops() {
        let w = world(inertialess: false)
        w.intent.thrust = true
        run(w, 60)
        XCTAssertEqual(w.player.engineGlow.level, 24)
        w.intent.thrust = false
        w.step(tick)
        XCTAssertGreaterThan(w.player.engineGlow.level, 20, "fades, not cut")
        run(w, 60)
        XCTAssertGreaterThan(w.player.velocity.length, 0)
        XCTAssertEqual(w.player.engineGlow.level, 0)
    }

    func testInertialessTargetTruncatesAndCaps() {
        XCTAssertEqual(EngineGlow.inertialessTarget(speed: 50, topSpeed: 100), 12)
        XCTAssertEqual(EngineGlow.inertialessTarget(speed: 49, topSpeed: 100), 11)
        XCTAssertEqual(EngineGlow.inertialessTarget(speed: 180, topSpeed: 100), 24)
        XCTAssertEqual(EngineGlow.inertialessTarget(speed: 10, topSpeed: 0), 0)
    }

    func testAfterburnerReachesFull() {
        var g = EngineGlow()
        g.tickPlayer(calls: 60, thrust: false, inertialessTarget: nil, disabled: false, afterburner: true)
        XCTAssertGreaterThanOrEqual(g.level, 31)
        XCTAssertLessThanOrEqual(g.level, 32)
    }

    func testNPCLevels() {
        var g = EngineGlow()
        func tick(_ n: Int, _ cmd: Double, holds: Bool = false, jump: Bool = false) {
            g.tickNPC(calls: n, thrustCommand: cmd, effectiveThrust: 1, holdsCourse: holds, jumping: jump)
        }
        tick(60, 1); XCTAssertEqual(g.level, 24)
        tick(60, 2.75); XCTAssertEqual(g.level, 32)
        tick(4, 1, holds: true); XCTAssertEqual(g.level, 28)
        tick(60, 0); XCTAssertEqual(g.level, 0)
        tick(60, 0, jump: true); XCTAssertGreaterThanOrEqual(g.level, 31)
    }

    func testTurnGlowNeedsBothShanFlagsAndAHeldTurn() {
        let w = world(inertialess: false)
        w.intent.turnRight = true
        run(w, 60)
        XCTAssertEqual(w.player.engineGlow.level, 0)
        w.player.fold.config.banks = true
        w.player.fold.config.glowsInTurns = true
        w.player.fold.configResolved = true
        run(w, 3)
        XCTAssertEqual(w.player.engineGlow.level, 0, "the bank ramp has to pass 6 ticks first")
        run(w, 60)
        XCTAssertGreaterThanOrEqual(w.player.engineGlow.level, 22)
        w.intent.turnRight = false
        run(w, 60)
        XCTAssertEqual(w.player.engineGlow.level, 0)
    }
}
