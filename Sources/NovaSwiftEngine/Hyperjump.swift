import Foundation
import NovaSwiftKit

/// The original's player jump (0x0044aa70, FL-04), in place of the flight model:
/// 1 brake, 2 turn and spin up until 30 ticks and snd 128 ends (cut at `350 / mult` 60 Hz ticks), 3 tunnel by position steps, 4 collapse if disabled.
public struct PlayerHyperjump: Sendable {
    public enum Phase: Sendable, Equatable { case brake, spinUp, fired, collapsed }

    public private(set) var phase: Phase = .brake
    /// Radians, 0 = up, clockwise; whole degrees.
    public let bearing: Double
    /// Class Flags2 0x0020 or ModType 37 (0x0046d080).
    public let fastJump: Bool
    /// Always 350 ticks at 60 Hz: the original's sound probe (0x004fc570) never recognises a Mac `snd ` (0x0046efb0).
    public let cueTicks60: Double = PlayerHyperjump.defaultCueTicks60
    /// 60 Hz ticks, 0 if none; only matters when shorter than 350.
    public let soundTicks60: Double
    public let soundTicks60X2: Double
    public let multiplier: Double

    /// 30 Hz ticks, seeded at 2.
    public private(set) var timer: Double = 0
    /// Wall clock (`TickCount`), 60 Hz: advances `1 / timeScale` per sim tick.
    public private(set) var elapsed60: Double = 0
    public private(set) var timeScale: Double = 1
    public private(set) var cueX2: Bool?
    /// Progress past 55 starts the 1.5 s white fade. Presentation only.
    public private(set) var fadeTriggered = false

    public static let defaultCueTicks60: Double = 350
    static let turnaroundDamp = 0.99203847          // 0x005755f0
    static let spinUpDamp = 0.98006866               // 0x005755f8
    static let spinUpSeed = 2.0                      // jump timer seed at spin-up
    static let minSpinUpTicks = 30.0                 // 0x005755a8
    static let progressOffset = 35.0                 // 0x00575568
    static let tunnelStepCap = 50.0                  // 0x005755d8, px/tick
    static let stoppedVelocity = 2.0                 // px/tick, per axis

    public init(bearing: Double, fastJump: Bool,
                soundTicks60: Double = PlayerHyperjump.defaultCueTicks60,
                soundTicks60X2: Double? = nil, multiplier: Double = 1.3) {
        let deg = (Int((bearing * 180 / .pi).rounded()) % 360 + 360) % 360
        self.bearing = Double(deg) * .pi / 180
        self.fastJump = fastJump
        self.soundTicks60 = max(0, soundTicks60)
        self.soundTicks60X2 = max(0, soundTicks60X2 ?? soundTicks60)
        self.multiplier = max(0.5, multiplier)
    }

    /// shïp Flags 0x0001/2/4 = 0.7/1.3/1.6, else 1.0, × 1.3, floor 0.5 (0x004bd3c0).
    public static func durationMultiplier(hullFlags: Int) -> Double {
        let scale = hullFlags & 0x1 != 0 ? 0.7 : hullFlags & 0x2 != 0 ? 1.3 : hullFlags & 0x4 != 0 ? 1.6 : 1.0
        return max(scale * 1.3, 0.5)
    }

    public static func soundTicks60(of sound: NovaSound?) -> Double {
        guard let sound, sound.sampleRate > 0, sound.frameCount > 0 else { return 0 }
        return Double(sound.frameCount) * 60 / sound.sampleRate
    }

    public var progress: Double {
        elapsed60 * multiplier / (cueTicks60 * 0.01)
            - GameSpeedRules.jumpProgressOffsetFactor(multiplier: timeScale) * Self.progressOffset / multiplier
    }

    /// Cut at `350 / multiplier` (0x0044f3d0).
    var cueDone: Bool {
        elapsed60 >= min(cueX2 == true ? soundTicks60X2 : soundTicks60, cueTicks60) / multiplier
    }

    public var cueSounding: Bool { phase == .spinUp && !cueDone && !warpUpCut }

    public var warpUpCut: Bool { elapsed60 > cueTicks60 / multiplier }

    /// The caller skips the player's normal flight model while this runs.
    mutating func tick(_ player: Ship, dt: Double, timeScale scale: Double = 1, x2Mode: Bool = false, rawCalls: Int = 1) {
        timeScale = max(scale, GameSpeedRules.minimumMultiplier)
        let ticks = dt * OriginalClock.ticksPerSecond
        let turnDeg = Double(max(1, player.stats.playerTurnDegPerTick))
        let thrust = player.effectiveAcceleration
        var burning = false, ramping = false
        let spinUp = phase == .spinUp
        player.turnDirection = 0
        player.turnAssisted = true
        defer {
            player.engineGlow.tickJump(calls: rawCalls, burning: burning, spinUp: spinUp, ramping: ramping,
                                       inertialessTarget: player.inertialessGlowTarget, turn: player.bankInput,
                                       resetsBank: spinUp && timer > 30)
        }

        if player.disabled, phase == .brake || phase == .spinUp {
            // STR# 2002 #35.
            if phase == .spinUp, progress > 0 {
                let speed = min(OriginalClock.perSecond(progress), player.effectiveMaxSpeed)
                player.velocity = Vec2.heading(player.angle) * speed
                player.throttleSpeed = speed
            }
            phase = .collapsed
            return
        }

        switch phase {
        case .brake:
            let vx = OriginalClock.perTick(player.velocity.x).rounded(.towardZero)
            let vy = OriginalClock.perTick(player.velocity.y).rounded(.towardZero)
            let stopped = fastJump || (abs(vx) < Self.stoppedVelocity && abs(vy) < Self.stoppedVelocity)
            guard !stopped else {
                phase = .spinUp
                timer = Self.spinUpSeed
                elapsed60 = 0
                cueX2 = x2Mode      // snd 129 at 2x, snd 128 otherwise (0x0044c4e9)
                return
            }
            if player.inertialess {
                player.throttleSpeed = max(0, player.throttleSpeed - thrust * dt)
                steerInertialess(player, thrust: thrust, dt: dt)
            } else {
                let reverse = OriginalMath.bearingRadians(of: player.velocity) + .pi
                turn(player, toward: reverse, stepDeg: turnDeg * ticks)
                let off = abs(angleDelta(from: player.angle, to: reverse)) * 180 / .pi
                if off < max(turnDeg + 1, 20) {
                    player.velocity += Vec2.heading(player.angle) * (thrust * dt)
                    burning = true
                }
                player.velocity = player.velocity * pow(Self.turnaroundDamp, ticks)
            }
            player.position += player.velocity * dt

        case .spinUp:
            if !fastJump {
                player.velocity = player.velocity * pow(Self.spinUpDamp, ticks)
            }
            turn(player, toward: bearing, stepDeg: turnDeg * ticks)
            if player.inertialess { steerInertialess(player, thrust: thrust, dt: dt) }
            player.position += player.velocity * dt

            timer += ticks
            elapsed60 += dt * 60 / timeScale   // wall clock, not game time
            if progress > 55 { fadeTriggered = true }
            if timer >= Self.minSpinUpTicks, cueDone {
                phase = .fired
                return
            }
            // Direct position step, not thrust.
            let off = abs(angleDelta(from: player.angle, to: bearing)) * 180 / .pi
            if off <= max(turnDeg, 30), progress > 0 {
                ramping = true
                player.position += Vec2.heading(player.angle) * (min(progress, Self.tunnelStepCap) * ticks)
            }

        case .fired, .collapsed:
            break
        }
    }

    /// Whole-degree steps that stop within one step of target (FL-10).
    private func turn(_ player: Ship, toward target: Double, stepDeg: Double) {
        let step = stepDeg * .pi / 180
        let delta = angleDelta(from: player.angle, to: target)
        if abs(delta) > step {
            player.angle += delta > 0 ? step : -step
            player.turnDirection = delta > 0 ? 1 : -1
        }
    }

    /// 0x0043b020: at most 4 × thrust per tick per axis.
    private func steerInertialess(_ player: Ship, thrust: Double, dt: Double) {
        let target = Vec2.heading(player.angle) * player.throttleSpeed
        let maxDv = 4 * thrust * dt
        player.velocity = Vec2(player.velocity.x + max(-maxDv, min(maxDv, target.x - player.velocity.x)),
                               player.velocity.y + max(-maxDv, min(maxDv, target.y - player.velocity.y)))
    }
}

extension World {
    /// FL-13: 1350 px from origin on the far side of the bearing, at effective top speed. Shields and armor untouched (OQ A4).
    public func placePlayerAtHyperspaceArrival(bearing: Double) {
        let p = player
        p.position = Vec2.heading(bearing) * -1350
        p.velocity = Vec2()
        let speed = effectiveMaxSpeed(of: p)
        if p.inertialess {
            p.throttleSpeed = speed
        } else {
            p.velocity = Vec2.heading(p.wholeDegreeHeading) * speed
        }
        p.entryOverspeed = 0
        p.entryOverspeedDecayPerSec = 0
        beginPlayerHullLaunch()   // the hull unfolds on arrival (0x0044aa70 jump-fire block)
    }
}

extension World {
    /// FL-05 (0x0044f8d6): most days any attached, non-disabled ship costs; 0 if none.
    public func attachedShipsTravelDays(galaxy: Galaxy) -> Int {
        npcs.filter { s in
            s.isAlive && !s.disabled && s.brain?.leaderID == World.playerEntityID
                && (s.carrierID == nil || s.fuel >= ShipFuel.perJump)
        }
        .compactMap { $0.shipTypeID }
        .map { galaxy.hyperspaceTravelDays(hull: $0, ownedOutfits: nil) }
        .max() ?? 0
    }

    @discardableResult
    public func returnJumpingFighters() -> Int {
        var abandoned = 0
        for bay in player.fighterBays {
            for id in bay.deployed {
                guard let f = ship(id: id), f.isAlive, !f.disabled else { continue }
                if f.fuel >= ShipFuel.perJump {
                    bay.docked = min(bay.spec.capacity, bay.docked + 1)
                } else {
                    abandoned += 1
                }
            }
            bay.deployed.removeAll()
        }
        return abandoned
    }
}

extension Galaxy {
    /// 0x00465550 (FL-05): mass <= 99: 1 day, 100-199: 2, else 3; player adds `count × ModVal` of ModType 22 (signed 16-bit), min 1. nil = NPC.
    public func hyperspaceTravelDays(hull shipID: Int, ownedOutfits: [Int: Int]?) -> Int {
        let mass = game.ship(shipID)?.mass ?? 0
        var days = 1
        if mass > 99 { days = 2 }
        if mass > 199 { days += 1 }
        for (oid, count) in ownedOutfits ?? [:] where count > 0 {
            guard let o = game.outfit(oid) else { continue }
            for (type, value) in o.modifiers where type == .hyperspaceSpeed {
                days += Int(UInt16(truncatingIfNeeded: count * value))
            }
        }
        let short = Int(Int16(truncatingIfNeeded: days))
        return short < 1 ? 1 : short
    }

    public var hyperspaceWarpUpSoundTicks60: Double { PlayerHyperjump.soundTicks60(of: game.sound(128)) }

    public var hyperspaceWarpUp2xSoundTicks60: Double { PlayerHyperjump.soundTicks60(of: game.sound(129)) }

    public func jumpDurationMultiplier(hull shipID: Int) -> Double {
        PlayerHyperjump.durationMultiplier(hullFlags: Int(game.ship(shipID)?.flags ?? 0))
    }
}
