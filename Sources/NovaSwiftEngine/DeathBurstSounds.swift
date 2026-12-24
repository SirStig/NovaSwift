import Foundation
import NovaSwiftKit

/// NPC death sounds matching `GameScene.beginNPCDeathSequence`; no audio or scene API so Godot can share it.
public struct DeathBurstSounds {
    public static let burstCount = 9
    public static let burstInterval = 0.2
    public static let jitter = 22.0

    private struct Pending {
        var due: Double
        var cue: SoundCue
    }

    private var clock = 0.0
    private var pending: [Pending] = []
    private var started: Set<Int> = []

    public init() {}

    public mutating func reset() {
        pending.removeAll()
        started.removeAll()
        clock = 0
    }

    public var isEmpty: Bool { pending.isEmpty }

    /// Repeats are ignored; silent without a bööm sound.
    public mutating func begin(entityID: Int, at: Vec2, boomID: Int?, game: NovaGame?,
                               jitter: () -> Double = { Double.random(in: -DeathBurstSounds.jitter...DeathBurstSounds.jitter) }) {
        guard started.insert(entityID).inserted else { return }
        guard let sound = boomID.flatMap({ game?.boom($0)?.soundID }) else { return }
        for i in 0..<Self.burstCount {
            let p = Vec2(at.x + jitter(), at.y + jitter())
            pending.append(Pending(due: clock + Double(i) * Self.burstInterval,
                                   cue: SoundCue(soundID: sound, priority: OriginalAudio.Priority.explosion, position: p)))
        }
        pending.append(Pending(due: clock + Double(Self.burstCount) * Self.burstInterval,
                               cue: SoundCue(soundID: sound, priority: OriginalAudio.Priority.explosion, position: at)))
    }

    public mutating func advance(dt: Double) -> [SoundCue] {
        clock += max(0, dt)
        guard !pending.isEmpty else { return [] }
        let due = pending.filter { $0.due <= clock + 1e-9 }.map(\.cue)
        pending.removeAll { $0.due <= clock + 1e-9 }
        return due
    }
}
