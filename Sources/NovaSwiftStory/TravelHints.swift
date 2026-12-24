import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// STR# 2002 #22-#31, state `DAT_007cab1c` (0x00451f8f, 0x00456134).
/// States: -3 new pilot, -1 set at each launch below 3, 0/-2 range hints, 0x7fff off. The launch line (#55-60) needs >= 3, so the hyperspace hint repeats every launch until the first jump.
public final class TravelHintTracker {
    public static let latched = 0x7fff
    /// 0x00575650 / 0x00575658, squared distance from centre.
    public static let nearRadiusSq = 2_000_000.0
    public static let farRadiusSq = 10_000_000.0
    public static let hintRawCalls = 0x200
    public static let hintBeep = 5
    public static let framePeriod = 60

    public private(set) var state: Int
    private var frames = 0.0
    private var evaluations = 0

    public init(state: Int = TravelHintTracker.latched) { self.state = state }

    public struct Hint: Equatable, Sendable {
        public var text: String
        public var rawCalls: Int
        public var beep: Int
    }

    public struct Keys: Equatable, Sendable {
        public var land: String
        public var map: String
        public var jump: String
        public init(land: String, map: String, jump: String) {
            self.land = land; self.map = map; self.jump = jump
        }
    }

    public struct Stellar: Equatable, Sendable {
        public var name: String
        public var isStation: Bool
        public init(name: String, isStation: Bool) { self.name = name; self.isStation = isStation }
    }


    public func beginNewPilot() { state = -3; frames = 0; evaluations = 0 }

    public func latch() { state = Self.latched }

    public var isActive: Bool { state < 2 }

    public func launched() -> Bool {
        if state < 3 { state = -1; return false }
        return true
    }


    public func tick(rawCalls: Double, distanceSquared: Double, disabled: Bool, nearest: Stellar?,
                     keys: Keys, text: OriginalText) -> Hint? {
        guard state < 2, rawCalls > 0 else { return nil }
        frames += rawCalls
        let boundaries = Int(frames / Double(Self.framePeriod))
        guard boundaries > evaluations else { return nil }
        evaluations = boundaries
        return evaluate(distanceSquared: distanceSquared, disabled: disabled, nearest: nearest, keys: keys, text: text)
    }

    public func evaluate(distanceSquared: Double, disabled: Bool, nearest: Stellar?, keys: Keys,
                         text: OriginalText) -> Hint? {
        guard state < 2 else { return nil }
        var shown: Hint?
        func hint(_ s: String) -> Hint { Hint(text: s, rawCalls: Self.hintRawCalls, beep: Self.hintBeep) }

        if state == -3 {
            let docking = text.misc(22), landing = text.misc(23)
            if !docking.isEmpty, !landing.isEmpty, let nearest {
                shown = hint("\(nearest.isStation ? docking : landing) \(nearest.name) \(text.misc(24))\(keys.land)\(text.misc(25))")
            }
            state = -2
        }
        if state == -1 {
            let intro = text.misc(26)
            if !intro.isEmpty, nearest != nil {
                shown = hint("\(intro)\(keys.map)\(text.misc(27))\(keys.jump)\(text.misc(28))")
            }
            state = 0
        }
        if distanceSquared <= Self.nearRadiusSq || state > 0 {
            if distanceSquared > Self.farRadiusSq, state == 1, !disabled {
                let line = text.misc(31)
                if !line.isEmpty { shown = hint(line); state = 2 }
            }
        } else if !disabled {
            let line = text.misc(30)
            if !line.isEmpty { shown = hint(line); state = 1 }
        }
        return shown
    }
}
