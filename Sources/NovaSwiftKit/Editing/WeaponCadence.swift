import Foundation

// 0x00455150, 0x00414550. Simultaneous (Flags 0x0040): N shots, cooldown `Reload`; else 1 shot, `Reload / N`. Burst counter wraps at BurstCount (×N if staggered, 0x0046f270), then BurstReload replaces the cooldown. Min one 30 Hz tick.

public struct WeaponCadence: Sendable, Equatable {
    /// A burst plus its reload, or one volley.
    public var shotsPerCycle: Double
    /// Seconds.
    public var cycleSeconds: Double
    public var shotsPerSecond: Double { cycleSeconds > 0 ? shotsPerCycle / cycleSeconds : 0 }

    public static func compute(reloadTicks: Int, burstCount: Int, burstReloadTicks: Int, mounts: Int,
                               simultaneous: Bool, framesPerSecond: Double = 30) -> WeaponCadence {
        let n = Double(max(1, mounts))
        let fps = max(1, framesPerSecond)
        let reload = Double(max(0, reloadTicks))
        let volleyTicks = max(1, simultaneous ? reload : reload / n)
        let shotsPerVolley = simultaneous ? n : 1
        guard burstCount > 0 else {
            return WeaponCadence(shotsPerCycle: shotsPerVolley, cycleSeconds: volleyTicks / fps)
        }
        let volleys = Double(burstCount) * (simultaneous ? 1 : n)
        let ticks = (volleys - 1) * volleyTicks + max(1, Double(burstReloadTicks))
        return WeaponCadence(shotsPerCycle: volleys * shotsPerVolley, cycleSeconds: ticks / fps)
    }
}

public struct SubmunitionNode: Sendable, Equatable {
    public var shieldDamage: Double
    public var armorDamage: Double
    public var subID: Int
    public var subCount: Int
    public var subLimit: Int
    /// Beams and bays add nothing as SubType.
    public var cannotBeSubmunition: Bool

    public init(shieldDamage: Double, armorDamage: Double, subID: Int = -1, subCount: Int = 0,
                subLimit: Int = 0, cannotBeSubmunition: Bool = false) {
        self.shieldDamage = shieldDamage; self.armorDamage = armorDamage
        self.subID = subID; self.subCount = subCount; self.subLimit = subLimit
        self.cannotBeSubmunition = cannotBeSubmunition
    }
}

/// 0x00420d30. Assumes every child lands. No spawn when SubLimit > 0 and <= generation; SubLimit 0 self-splitters are capped at `depthCap`.
public enum SubmunitionDamage {
    public struct Total: Sendable, Equatable {
        public var shield = 0.0
        public var armor = 0.0
        public var truncated = false
        public var isEmpty: Bool { shield == 0 && armor == 0 }
    }

    /// Excludes `root`'s own hit.
    public static func total(of root: Int, depthCap: Int = 5,
                             node: (Int) -> SubmunitionNode?) -> Total {
        var out = Total()
        func walk(_ id: Int, generation: Int) -> (shield: Double, armor: Double) {
            guard let n = node(id), n.subCount > 0, n.subID >= 128 else { return (0, 0) }
            if n.subLimit > 0, n.subLimit <= generation { return (0, 0) }
            if generation >= depthCap { out.truncated = true; return (0, 0) }
            guard let child = node(n.subID), !child.cannotBeSubmunition else { return (0, 0) }
            let deeper = walk(n.subID, generation: generation + 1)
            let count = Double(n.subCount)
            return (count * (child.shieldDamage + deeper.shield), count * (child.armorDamage + deeper.armor))
        }
        let r = walk(root, generation: 0)
        out.shield = r.shield; out.armor = r.armor
        return out
    }
}
