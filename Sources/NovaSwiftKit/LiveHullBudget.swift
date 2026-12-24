import Foundation

/// How many hulls the "Full live 3D" presentation may draw at once
/// (docs/development/HD_PACKS.md). Each live hull is a SceneKit render pass of its
/// own, so the count is what the presentation costs.
///
/// Starts from what the device class can afford (`ceiling`) and then follows
/// the frame rate actually achieved: frames running long shed live hulls
/// (those ships draw their baked sprites instead) and a steady frame rate
/// earns them back one at a time. Phones and older Macs therefore settle at
/// whatever they can hold, down to none, without a setting to tune.
public struct LiveHullBudget: Sendable, Equatable {
    public let ceiling: Int
    public private(set) var allowed: Int

    /// Seconds.
    public static let window: Double = 1.0
    public static let slowRatio: Double = 1.2
    public static let steadyRatio: Double = 1.05
    public static let windowsToGrow = 3

    private var elapsed: Double = 0
    private var frames = 0
    private var steadyWindows = 0

    public init(ceiling: Int) {
        self.ceiling = max(0, ceiling)
        allowed = self.ceiling
    }

    /// `mobile` includes TV and headset; `lowPowerGPU` is `MTLDevice.isLowPower`.
    public static func ceiling(mobile: Bool, appleGPU: Bool, lowPowerGPU: Bool, memoryGB: Double) -> Int {
        if mobile { return memoryGB >= 6 ? 6 : (memoryGB >= 3 ? 4 : 2) }
        if !appleGPU { return lowPowerGPU ? 2 : 6 }
        return memoryGB > 8 ? 24 : 10
    }

    /// `inUse` = live hulls drawn; shedding goes below it only. `target` nil means 1/60.
    public mutating func frame(seconds: Double, target: Double?, inUse: Int) {
        guard seconds > 0, seconds < 0.5 else { return }   // a hitch (load, jump) isn't a frame rate
        elapsed += seconds
        frames += 1
        guard elapsed >= Self.window else { return }
        let average = elapsed / Double(frames)
        let goal = target ?? 1.0 / 60.0
        elapsed = 0; frames = 0
        if average > goal * Self.slowRatio {
            steadyWindows = 0
            if inUse > 0 { allowed = max(0, min(allowed, inUse) - max(1, inUse / 4)) }
        } else if average <= goal * Self.steadyRatio {
            steadyWindows += 1
            if steadyWindows >= Self.windowsToGrow, allowed < ceiling {
                allowed += 1
                steadyWindows = 0
            }
        } else {
            steadyWindows = 0
        }
    }
}
