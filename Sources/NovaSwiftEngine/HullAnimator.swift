import Foundation
import NovaSwiftKit

/// Renderer-free port of the Apple app's `HullAnim` math for Godot.
/// Sheet frame = set × framesPerSet + heading; engine, light and weapon overlays share the layout.
public struct HullAnimConfig: Sendable {
    public var framesPerSet = 36
    public var setCount = 1
    public var mode: ShanRes.ExtraFrames = .none
    public var animDelaySec: Double = 1.0 / 30
    public var weapDecay = 50
    public var blinkMode = 0
    public var blink: (a: Int, b: Int, c: Int, d: Int) = (0, 0, 0, 0)
    public var hidesLightsWhenDisabled = false
    /// shän Flags 0x0020
    public var freezesAltWhenDisabled = false
    public var pausesAnimationWhenDisabled = false
    public var altSetCount = 0
    public var baseOpacity: Double = 1

    public init() {}

    /// Off, the original loads every hull with one set (0x004b4ee0).
    public init(_ shan: ShanRes, animations: Bool = true) {
        framesPerSet = max(1, shan.framesPerSet)
        setCount = animations ? max(1, shan.baseSetCount) : 1
        mode = shan.extraFrames
        animDelaySec = Double(max(1, shan.animDelay)) / 30.0
        weapDecay = shan.weapDecay
        blinkMode = shan.blinkMode
        blink = shan.blinkValues
        hidesLightsWhenDisabled = shan.hidesLightsWhenDisabled
        freezesAltWhenDisabled = shan.freezesAltWhenDisabled
        pausesAnimationWhenDisabled = shan.pausesAnimationWhenDisabled
        altSetCount = shan.hasAltLayer ? (animations ? shan.altSetCount : 1) : 0
        baseOpacity = shan.baseOpacity
    }

    public func altSet(animClock: Double) -> Int {
        guard altSetCount > 1 else { return 0 }
        return Int(animClock / animDelaySec) % altSetCount
    }

    public func heading(forAngle angle: Double) -> Int {
        SpriteFrames.headingFrame(angle: angle, frames: framesPerSet)
    }

    /// `turnSign`: +1 left, -1 right. Folding ignores `disabled`, as the original (0x00428340).
    public func baseSet(turnSign: Int, animClock: Double, disabled: Bool, carriesKeyShip: Bool = false,
                        foldSet: Int = 0) -> Int {
        guard setCount > 1 else { return 0 }
        if mode == .folding { return max(0, min(foldSet, setCount - 1)) }
        // A hulk shows the level set, but animation keeps cycling unless shän Flags 0x0010.
        if disabled && mode != .animation { return 0 }
        switch mode {
        case .banking:
            if turnSign > 0 { return min(1, setCount - 1) }
            if turnSign < 0 { return min(2, setCount - 1) }
            return 0
        case .animation:
            return Int(animClock / animDelaySec) % setCount
        case .keyCarried:
            return carriesKeyShip ? min(1, setCount - 1) : 0
        case .none, .folding:
            return 0   // .folding returned above
        }
    }

    public func animClockAdvances(disabled: Bool) -> Bool {
        !(disabled && pausesAnimationWhenDisabled)
    }

    public func altUpdates(disabled: Bool) -> Bool {
        !(disabled && freezesAltWhenDisabled)
    }

    /// Wraps like 0x00475830.
    public func frameIndex(set: Int, heading: Int, count: Int) -> Int {
        OriginalRendering.wrappedFrame(set * framesPerSet + heading, count: count)
    }

    public func lightIntensity(clock: Double) -> Double {
        let t = clock * 30.0
        switch blinkMode {
        case 1:
            let a = Double(max(1, blink.a)), b = Double(max(0, blink.b))
            let c = Double(max(1, blink.c)), d = Double(max(0, blink.d))
            let blinkLen = a + b
            let groupLen = c * blinkLen + d
            guard groupLen > 0 else { return 1 }
            let phase = t.truncatingRemainder(dividingBy: groupLen)
            if phase >= c * blinkLen { return 0 }
            return phase.truncatingRemainder(dividingBy: blinkLen) < a ? 1 : 0
        case 2:
            let mn = Double(max(1, min(blink.a, blink.c)))
            let mx = Double(max(mn + 1, Double(max(blink.a, blink.c))))
            let rise = max(0.01, Double(blink.b) / 100.0)
            let fall = max(0.01, Double(blink.d) / 100.0)
            let upT = (mx - mn) / rise, downT = (mx - mn) / fall
            let period = upT + downT
            guard period > 0 else { return mx / 32.0 }
            let ph = t.truncatingRemainder(dividingBy: period)
            let inten = ph < upT ? mn + rise * ph : mx - fall * (ph - upT)
            return min(32, max(1, inten)) / 32.0
        case 3:
            let mn = Double(max(1, blink.a)), mx = Double(max(blink.a + 1, blink.b))
            let step = Double(max(1, blink.c))
            let bucket = Int(t / step)
            var x = UInt64(bitPattern: Int64(bucket &* 2654435761 &+ 1013904223))
            x ^= x >> 13; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
            let r = Double(x % 100_000) / 100_000.0
            return min(32, max(1, mn + r * (mx - mn))) / 32.0
        default:
            return 1
        }
    }

    /// Loses `WeapDecay × 0.333` of 0-32 per 30 Hz tick (0x00428340, C-4).
    public func weaponGlowAfter(_ flare: Double, dt: Double) -> Double {
        let perTick = Double(max(0, weapDecay)) * 0.333 / 32.0
        return max(0.0, flare - perTick * dt * 30.0)
    }
}

public func hullTurnSign(fromAngle last: Double, toAngle now: Double, dt: Double) -> Int {
    guard dt > 0, last.isFinite else { return 0 }
    var delta = (now - last).truncatingRemainder(dividingBy: 2 * .pi)
    if delta > .pi { delta -= 2 * .pi }
    if delta < -.pi { delta += 2 * .pi }
    let rate = delta / dt
    if rate > 0.2 { return 1 }
    if rate < -0.2 { return -1 }
    return 0
}

/// Held across display frames because the sim turns at a fixed 30 Hz.
public struct HullBankTracker: Sendable {
    private var lastAngle: Double = .nan
    private var age: Double = 0
    private var sign = 0
    private static let holdSeconds = 0.05
    public init() {}

    public mutating func update(angle: Double, dt: Double) -> Int {
        age += dt
        if angle != lastAngle {
            if lastAngle.isFinite { sign = hullTurnSign(fromAngle: lastAngle, toAngle: angle, dt: age) }
            lastAngle = angle
            age = 0
        } else if age > Self.holdSeconds {
            sign = 0
        }
        return sign
    }
}

public enum ShieldFlare {
    public static let decaySeconds = 0.45
    public static let maxAlpha = 0.85

    /// `shieldWas < 0` = no prior sample.
    public static func advance(_ current: Double, shieldNow: Double, shieldWas: Double,
                               maxShield: Double, dt: Double) -> Double {
        var flare = max(0, current - dt / decaySeconds)
        if shieldWas >= 0, maxShield > 0 {
            let dropFrac = (shieldWas - shieldNow) / maxShield
            if dropFrac > 0.0001 { flare = max(flare, min(1, 0.4 + dropFrac * 6)) }
        }
        return flare
    }
}

public struct ShipLayerState: Sendable {
    public var bank = HullBankTracker()
    public var animClock = 0.0
    public var altClock = 0.0
    public var blinkClock = 0.0
    public var weaponGlowFlare = 0.0
    public var shieldFlare = 0.0
    public var lastShield = -1.0
    public init() {}
}

// MARK: - Folding hulls (shän Flags 0x0002)

/// 0x004b4ee0. Fold frames are the sheet's sets: 0 folded, last unfolded; with Flags 0x0080 set 0 is the firing pose.
public struct HullFoldConfig: Sendable, Equatable {
    public var folds = false
    public var weaponsFold = false
    public var setCount = 1
    /// 1/30 s ticks per fold step.
    public var delayTicks: Double = 0
    /// Both 0x0001 and 0x0002 (0x0044cb7f).
    public var glowsInTurns = false

    public static let none = HullFoldConfig()
    public init() {}

    public init(_ shan: ShanRes, animations: Bool = true) {
        let sets = animations ? max(1, shan.baseSetCount) : 1
        setCount = sets
        folds = shan.extraFrameFlags & 0x0002 != 0 && sets > 1
        weaponsFold = shan.extraFrameFlags & 0x0080 != 0
        delayTicks = Double(shan.animDelay)
        glowsInTurns = shan.extraFrameFlags & 0x0003 == 0x0003
    }
}

/// `ship+0xc8fc` set, `+0xc8fa` direction, `+0xe4e4` timer, `+0xa8` last fire; stepped as 0x00428340.
public struct HullFoldState: Sendable {
    public var config = HullFoldConfig.none
    public var configResolved = false
    /// Negative = never set, meaning fully extended (0x004254b0).
    public var set = -1
    public var direction = 0
    public var timer: Double = 0
    /// 60 Hz, standing in for `TickCount` (0x004d5e10).
    public var clock60: Double = 0
    /// `+0xa8`
    public var lastFire60: Double = 0

    public static let idleTicks60: Double = 45

    public init() {}

    private var lastSet: Int { max(0, config.setCount - 1) }

    public var currentSet: Int {
        guard config.folds else { return 0 }
        return set < 0 ? lastSet : min(set, lastSet)
    }

    private mutating func resolve() {
        if set < 0 { set = lastSet }
    }

    /// 0x00428340, Flags 0x0002 branch; `ticks` in 1/30 s. The extra period at the end of an unfold is original.
    public mutating func step(ticks: Double) {
        clock60 += ticks * 2
        guard config.folds else { return }
        resolve()
        if direction > 0 {
            timer += ticks
            if config.delayTicks < timer {
                timer = 0
                set += 1
                if config.setCount <= set {
                    set = config.setCount - 1
                    direction = 0
                }
            }
        } else if direction < 0 {
            timer += ticks
            if config.delayTicks < timer {
                timer = 0
                set -= 1
                if set < 1 {
                    set = 0
                    direction = 0
                }
            }
        } else {
            timer = 0
        }
        if config.weaponsFold, direction < 1, set < config.setCount - 1,
           clock60 >= lastFire60 + Self.idleTicks60 {
            direction = 1
        }
    }

    /// 0x00457580, 0x0044aa70, 0x004b3350: normal hulls unfold from folded; weapons-fold hulls stay at the last set.
    public mutating func beginLaunch() {
        timer = 0
        if config.weaponsFold {
            set = lastSet
            direction = 0
        } else {
            set = 0
            direction = 1
        }
    }

    /// NPC hyperspace arrival (0x00410e20): set 0 unfolding, whatever the flags.
    public mutating func beginArrival() {
        set = 0
        direction = 1
        timer = 0
    }

    /// 0x00401000 and jump engage. Weapons-fold hulls don't fold.
    public mutating func foldForJump() {
        guard config.folds, !config.weaponsFold else { return }
        resolve()
        if set > 0, direction == 0 { direction = -1 }
    }

    /// Unlike NPCs, doesn't wait for the direction to be idle (0x0044c4e9).
    public mutating func foldForPlayerJump() {
        guard config.folds, !config.weaponsFold else { return }
        resolve()
        if set > 0 { direction = -1 }
    }

    /// 0x00405590: folds once inside the stop box, weapons-fold hulls included.
    public mutating func foldAtStellar() {
        guard config.folds else { return }
        resolve()
        if set > 0 { direction = -1 }
    }

    /// 0x00401000: weapons-fold hulls unfold only after the 45-tick idle.
    public mutating func unfoldIfIdle() {
        guard config.folds else { return }
        resolve()
        guard direction == 0, set < config.setCount - 1 else { return }
        if !config.weaponsFold || clock60 >= lastFire60 + Self.idleTicks60 { direction = 1 }
    }

    /// 0x00414550 / 0x00455150: a weapons-fold hull not at set 0 starts folding and refuses the shot (returns true).
    public mutating func noteFireAttempt() -> Bool {
        lastFire60 = clock60
        guard config.folds, config.weaponsFold, config.setCount > 1 else { return false }
        resolve()
        if set > 0 {
            direction = -1
            return true
        }
        return false
    }
}

extension World {
    func resolveFoldConfig(_ ship: Ship) {
        guard !ship.fold.configResolved else { return }
        ship.fold.configResolved = true
        if let cached = foldConfigs[ship.shipTypeID] {
            ship.fold.config = cached
            return
        }
        var cfg = HullFoldConfig.none
        if ship.shipTypeID >= 128, let shan = galaxy?.game.shan(ship.shipTypeID) {
            cfg = HullFoldConfig(shan, animations: shipAnimations)
        }
        foldConfigs[ship.shipTypeID] = cfg
        ship.fold.config = cfg
    }

    /// 0x00457580, 0x004b3350: normal hulls from set 0, weapons-fold at the last set.
    public func beginPlayerHullLaunch() {
        resolveFoldConfig(player)
        player.fold.beginLaunch()
    }

    /// Lowest free slot, 1 and up (0x004254b0); 0 is the player.
    func lowestFreeShipSlot() -> Int {
        let used = Set(npcs.map { $0.slot })
        var n = 1
        while used.contains(n) { n += 1 }
        return n
    }
}
