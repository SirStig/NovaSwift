import XCTest
@testable import NovaSwiftEngine

final class HullAnimatorTests: XCTestCase {
    func testBankSetsAndWrap() {
        var c = HullAnimConfig()
        c.setCount = 3; c.mode = .banking; c.framesPerSet = 36
        XCTAssertEqual(c.baseSet(turnSign: 1, animClock: 0, disabled: false), 1)
        XCTAssertEqual(c.baseSet(turnSign: -1, animClock: 0, disabled: false), 2)
        XCTAssertEqual(c.baseSet(turnSign: 1, animClock: 0, disabled: true), 0)
        XCTAssertEqual(c.frameIndex(set: 2, heading: 5, count: 36), 5)   // fewer sets than the base wraps
    }

    func testDisabledAnimatedHullPausesOnlyWithFlag0x10() {
        var c = HullAnimConfig()
        c.setCount = 4; c.mode = .animation; c.animDelaySec = 0.1
        XCTAssertEqual(c.baseSet(turnSign: 0, animClock: 0.25, disabled: true), 2)
        XCTAssertTrue(c.animClockAdvances(disabled: true))
        c.pausesAnimationWhenDisabled = true
        XCTAssertFalse(c.animClockAdvances(disabled: true))
        XCTAssertTrue(c.animClockAdvances(disabled: false))
        XCTAssertEqual(c.baseSet(turnSign: 0, animClock: 0.25, disabled: true), 2)
        c.mode = .banking
        XCTAssertEqual(c.baseSet(turnSign: 1, animClock: 0, disabled: true), 0)
    }

    func testAltFreezeFlag0x20() {
        var c = HullAnimConfig()
        XCTAssertTrue(c.altUpdates(disabled: true))
        c.freezesAltWhenDisabled = true
        XCTAssertFalse(c.altUpdates(disabled: true))
        XCTAssertTrue(c.altUpdates(disabled: false))
    }

    func testWeaponGlowDecayAndShieldFlare() {
        var c = HullAnimConfig(); c.weapDecay = 50
        XCTAssertEqual(c.weaponGlowAfter(1, dt: 10), 0)
        XCTAssertGreaterThan(c.weaponGlowAfter(1, dt: 0.01), 0.8)
        let f = ShieldFlare.advance(0, shieldNow: 90, shieldWas: 100, maxShield: 100, dt: 0.016)
        XCTAssertGreaterThanOrEqual(f, 0.4)
        XCTAssertEqual(ShieldFlare.advance(f, shieldNow: 90, shieldWas: 90, maxShield: 100, dt: 1), 0)
    }

    func testStellarAnimatorAdvances() {
        var a = StellarAnimator(frameCount: 4, delay: 2, bias: 0, flags2: 0, custPic: 0)
        var frames: [Int] = []
        for _ in 0..<8 { frames.append(a.step(ticks: 1, engaged: false) { _ in 0 }) }
        XCTAssertEqual(Set(frames), [0, 1, 2, 3])
    }

    /// Stock values (Shuttle): two short blips, then a pause.
    func testSquareBlinkUsesBForOnAndAForOff() {
        var c = HullAnimConfig()
        c.blinkMode = 1
        c.blink = (a: 4, b: 1, c: 2, d: 20)
        let lit = (0..<55).map { c.lightIntensity(clock: (Double($0) + 0.5) * 0.63 / 30) > 0 }
        let on = lit.indices.filter { lit[$0] }
        XCTAssertEqual(on, [0, 1, 2, 11, 12, 13], "3 calls on, 8 off, twice, then 33 dark")
        XCTAssertTrue(c.lightIntensity(clock: 55.5 * 0.63 / 30) > 0, "repeats")
    }
}
