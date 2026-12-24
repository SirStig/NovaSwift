import Foundation

/// Milliseconds.
public struct PerfPhase: Identifiable, Equatable, Sendable {
    public var name: String
    public var avgMs: Double
    public var worstMs: Double
    public var id: String { name }

    public init(name: String, avgMs: Double, worstMs: Double) {
        self.name = name; self.avgMs = avgMs; self.worstMs = worstMs
    }
}

/// Per-phase frame costs; inert unless the debug suite is attached.
public final class FrameProfiler {

    public init() {}

    private struct Accum { var totalMs: Double = 0; var worstMs: Double = 0 }
    private var accum: [String: Accum] = [:]
    /// First-seen order, so the list doesn't jump.
    private var order: [String] = []
    private var windowFrames = 0

    private var current: [(name: String, ms: Double)] = []


    @inline(__always) public func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Chainable: `m = lap("a", since: m)`.
    @discardableResult
    public func lap(_ name: String, since start: UInt64) -> UInt64 {
        let end = now()
        record(name, seconds: Double(end &- start) / 1_000_000_000)
        return end
    }

    public func record(_ name: String, seconds: Double) {
        let ms = seconds * 1000
        current.append((name, ms))
        if accum[name] == nil { accum[name] = Accum(); order.append(name) }
        accum[name]!.totalMs += ms
        accum[name]!.worstMs = max(accum[name]!.worstMs, ms)
    }

    /// Returns the phase breakdown only for spike frames.
    public func endFrame(spikeThresholdMs: Double) -> (frameMs: Double, phases: [PerfPhase])? {
        windowFrames += 1
        let frameMs = current.reduce(0) { $0 + $1.ms }
        defer { current.removeAll(keepingCapacity: true) }
        guard frameMs >= spikeThresholdMs else { return nil }
        let phases = current
            .map { PerfPhase(name: $0.name, avgMs: $0.ms, worstMs: $0.ms) }
            .sorted { $0.avgMs > $1.avgMs }
        return (frameMs, phases)
    }


    public func snapshot() -> [PerfPhase] {
        guard windowFrames > 0 else { reset(); return [] }
        let n = Double(windowFrames)
        let phases = order.compactMap { name -> PerfPhase? in
            guard let a = accum[name] else { return nil }
            return PerfPhase(name: name, avgMs: a.totalMs / n, worstMs: a.worstMs)
        }
        .sorted { $0.avgMs > $1.avgMs }
        reset()
        return phases
    }

    public func reset() {
        accum.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        current.removeAll(keepingCapacity: true)
        windowFrames = 0
    }
}
