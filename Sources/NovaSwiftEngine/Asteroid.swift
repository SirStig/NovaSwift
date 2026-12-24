import Foundation
import NovaSwiftKit

public final class Asteroid {
    public let id: Int
    public let roidTypeID: Int
    public var position: Vec2
    /// px/s; the original rolls ±2 px/tick per axis.
    public var velocity = Vec2()
    public var angle: Double
    /// From `spinRate` (100 = 30 frames/s of a 36-frame sheet, 10° per frame), with a 0.80-1.20 roll.
    public var angularVelocityDegPerSec: Double
    public var renderPrevPosition: Vec2
    public var hp: Double
    public let radius: Double
    public let mass: Double
    public let fragType1: Int
    public let fragType2: Int
    public let fragCount: Int
    public let explodeType: Int
    public let explosionBoomID: Int?
    public let partColor: NovaColor
    public let partCount: Int
    /// `YieldType`: cargo 0-5, -1 = nothing. `yieldQty` is the average box count, ±50%.
    public let yieldType: Int
    public let yieldQty: Int
    public var isAlive = true

    public init(id: Int, roidTypeID: Int, position: Vec2, angle: Double,
                roid: RoidRes, radius: Double, hpScale: Double) {
        self.id = id
        self.roidTypeID = roidTypeID
        self.position = position
        self.renderPrevPosition = position
        self.angle = angle
        self.angularVelocityDegPerSec = Double(roid.spinRate) / 100.0 * 30.0 * 10.0
        self.hp = max(1, Double(roid.strength) * hpScale)
        self.radius = radius
        self.mass = Double(roid.mass)
        self.fragType1 = roid.fragType1
        self.fragType2 = roid.fragType2
        self.fragCount = roid.fragCount
        self.explodeType = roid.explodeType
        self.explosionBoomID = roid.explosionBoomID
        self.partColor = roid.partColor
        self.partCount = roid.partCount
        self.yieldType = roid.yieldType
        self.yieldQty = roid.yieldQty
    }

    public var spriteFrame: Int {
        let n = 36
        let twoPi = 2 * Double.pi
        var a = angle.truncatingRemainder(dividingBy: twoPi)
        if a < 0 { a += twoPi }
        return Int((a / twoPi * Double(n)).rounded()) % n
    }
}

/// Original 64-slot drifting box pool (spawn 0x0041fb50, tick 0x0042c1b0); a scoop collects 1 t per box (OS-11).
public final class FreeflightObject {
    public let id: Int
    public var position: Vec2
    public var renderPrevPosition: Vec2
    public var velocity: Vec2
    /// Seconds; 300-499 ticks at spawn.
    public var lifeRemaining: Double
    public var frame: Double
    public let spin: Int
    /// Commodity 0-5 or junk 1000-1127.
    public let cargoType: Int
    /// `spïn` 500+n: 0 = jettisoned cargo, 1-4 = asteroid yield by rock size.
    public let spriteSet: Int

    init(id: Int, position: Vec2, velocity: Vec2, lifeRemaining: Double, frame: Double,
         spin: Int, cargoType: Int, spriteSet: Int) {
        self.id = id
        self.position = position
        self.renderPrevPosition = position
        self.velocity = velocity
        self.lifeRemaining = lifeRemaining
        self.frame = frame
        self.spin = spin
        self.cargoType = cargoType
        self.spriteSet = spriteSet
    }

    public var spriteFrame: Int { Int(frame.rounded(.down)) % 36 }
}
