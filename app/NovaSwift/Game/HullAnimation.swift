import Foundation
import SpriteKit
import NovaSwiftKit
import NovaSwiftEngine

/// Sheet layout: `set*framesPerSet + heading`. Glow, light and weapon overlays share it.
struct HullAnim {
    var framesPerSet = 36
    var setCount = 1
    var mode: ShanRes.ExtraFrames = .none
    var animDelaySec: Double = 1.0 / 30
    var weapDecay = 50
    var blinkMode = 0
    var blink: (a: Int, b: Int, c: Int, d: Int) = (0, 0, 0, 0)
    var hidesLightsWhenDisabled = false
    /// shän Flags 0x0020.
    var freezesAltWhenDisabled = false
    /// shän Flags 0x0010.
    var pausesAnimationWhenDisabled = false
    /// 0 = no alt layer.
    var altSetCount = 0
    /// `shän.BaseTransp` as alpha (1 = opaque).
    var baseOpacity: CGFloat = 1

    init() {}
    /// Animations off loads every hull with one set (0x004b4ee0).
    init(_ shan: ShanRes) { self.init(shan, animations: GameSettings.load().shipAnimations) }
    init(_ shan: ShanRes, animations: Bool) {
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
        baseOpacity = CGFloat(shan.baseOpacity)
    }

    func altSet(animClock: Double) -> Int {
        guard altSetCount > 1 else { return 0 }
        return Int(animClock / animDelaySec) % altSetCount
    }

    var hasExtraSets: Bool { setCount > 1 && (mode == .banking || mode == .animation || mode == .folding) }

    /// World radians, CCW, +y up. Matches the engine's frame pick so shots collide with the drawn frame (WP-17).
    func heading(forAngle angle: Double) -> Int {
        SpriteFrames.headingFrame(angle: angle, frames: framesPerSet)
    }

    /// `turnSign`: +1 left, -1 right. `foldSet` (0x00428340) is read only by `.folding` hulls, which ignore `disabled`.
    func baseSet(turnSign: Int, animClock: Double, disabled: Bool,
                 carriesKeyShip: Bool = false, foldSet: Int = 0) -> Int {
        guard setCount > 1 else { return 0 }
        if mode == .folding { return max(0, min(foldSet, setCount - 1)) }
        // Disabled hulls don't bank; animation keeps cycling unless shän Flags 0x0010.
        if disabled && mode != .animation { return 0 }
        switch mode {
        case .banking:
            if turnSign > 0 { return min(1, setCount - 1) }   // bank left  = set 1
            if turnSign < 0 { return min(2, setCount - 1) }   // bank right = set 2
            return 0
        case .animation:
            return Int(animClock / animDelaySec) % setCount
        case .keyCarried:
            // 0x00428340: set 1 while a key-carried ship is aboard.
            return carriesKeyShip ? min(1, setCount - 1) : 0
        case .none, .folding:
            return 0   // .folding returned above
        }
    }

    func animClockAdvances(disabled: Bool) -> Bool { !(disabled && pausesAnimationWhenDisabled) }

    func altUpdates(disabled: Bool) -> Bool { !(disabled && freezesAltWhenDisabled) }

    /// Wraps like `Sprite_SetCurrentFrame` (0x00475830).
    func frameIndex(set: Int, heading: Int, count: Int) -> Int {
        OriginalRendering.wrappedFrame(set * framesPerSet + heading, count: count)
    }

    /// Mode 0/-1 or unknown = steady. Ticks are 1/30 s.
    func lightIntensity(clock: Double) -> CGFloat {
        let t = clock * 30.0
        switch blinkMode {
        case 1:   // square wave: on A, off B, C blinks per group, D gap between groups
            let a = Double(max(1, blink.a)), b = Double(max(0, blink.b))
            let c = Double(max(1, blink.c)), d = Double(max(0, blink.d))
            let blinkLen = a + b
            let groupLen = c * blinkLen + d
            guard groupLen > 0 else { return 1 }
            let phase = t.truncatingRemainder(dividingBy: groupLen)
            if phase >= c * blinkLen { return 0 }             // in the between-groups gap
            return phase.truncatingRemainder(dividingBy: blinkLen) < a ? 1 : 0
        case 2:   // triangle pulse between min(A) and max(C), rise B/100 & fall D/100 per tick
            let mn = Double(max(1, min(blink.a, blink.c)))
            let mx = Double(max(mn + 1, Double(max(blink.a, blink.c))))
            let rise = max(0.01, Double(blink.b) / 100.0)
            let fall = max(0.01, Double(blink.d) / 100.0)
            let upT = (mx - mn) / rise, downT = (mx - mn) / fall
            let period = upT + downT
            guard period > 0 else { return CGFloat(mx / 32.0) }
            let ph = t.truncatingRemainder(dividingBy: period)
            let inten = ph < upT ? mn + rise * ph : mx - fall * (ph - upT)
            return CGFloat(min(32, max(1, inten)) / 32.0)
        case 3:   // random intensity in [A,B], a new value every C ticks
            let mn = Double(max(1, blink.a)), mx = Double(max(blink.a + 1, blink.b))
            let step = Double(max(1, blink.c))
            let bucket = Int(t / step)
            var x = UInt64(bitPattern: Int64(bucket &* 2654435761 &+ 1013904223))
            x ^= x >> 13; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
            let r = Double(x % 100_000) / 100_000.0
            return CGFloat(min(32, max(1, mn + r * (mx - mn))) / 32.0)
        default:
            return 1
        }
    }

    /// Flare 1 = value 32; loses `WeapDecay × 0.333` per 30 Hz tick (0x00428340).
    func weaponGlowAfter(_ flare: CGFloat, dt: TimeInterval) -> CGFloat {
        let perTick = Double(max(0, weapDecay)) * 0.333 / 32.0
        return CGFloat(max(0.0, Double(flare) - perTick * dt * 30.0))
    }
}

/// The sim turns at 30 Hz and the scene draws faster, so time each angle change since the last one, or banking strobes.
struct BankTracker {
    private var lastAngle: Double = .nan
    private var age: TimeInterval = 0
    private var sign = 0

    /// Just over one 30 Hz tick.
    private static let holdSeconds: TimeInterval = 0.05

    mutating func update(angle: Double, dt: TimeInterval) -> Int {
        age += dt
        if angle != lastAngle {
            if lastAngle.isFinite { sign = turnSign(fromAngle: lastAngle, toAngle: angle, dt: age) }
            lastAngle = angle
            age = 0
        } else if age > Self.holdSeconds {
            sign = 0
        }
        return sign
    }
}

/// +1 = left (CCW), -1 = right, 0 = straight.
func turnSign(fromAngle last: Double, toAngle now: Double, dt: TimeInterval) -> Int {
    guard dt > 0, last.isFinite else { return 0 }
    var delta = (now - last).truncatingRemainder(dividingBy: 2 * .pi)
    if delta > .pi { delta -= 2 * .pi }
    if delta < -.pi { delta += 2 * .pi }
    let rate = delta / dt                     // rad/s
    if rate > 0.2 { return 1 }
    if rate < -0.2 { return -1 }
    return 0
}

extension SpriteTextures {
    static func allFrames(from sheet: SpriteSheet) -> [SKTexture] {
        rotationFrames(from: sheet, rotationCount: sheet.frameCount)
    }
}
