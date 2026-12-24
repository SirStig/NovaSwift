import Foundation
import NovaSwiftKit

/// Audio-API-free cue table shared by the Apple and Godot frontends.
public struct SoundCue: Equatable {
    /// nil = `nv_PlaySound` (centred, unity); else spatial from this point.
    public var position: Vec2?
    public var soundID: Int
    public var priority: Int
    /// wëap Flags 0x0010 weapons, Warp out, Klaxxon.
    public var onlyWhenSilent = false
    public var interfaceVolume = false
    public var rate = 1.0

    public init(soundID: Int, priority: Int, position: Vec2? = nil) {
        self.soundID = soundID
        self.priority = priority
        self.position = position
    }
}

public enum SoundCues {
    private typealias P = OriginalAudio.Priority


    public static let hyperspaceChargeID = 128    // "Warp up"
    public static let warpUp2xID = 129
    public static let hyperspaceArriveID = 130    // "Warp out"
    public static let redAlertID = 370
    public static let klaxxonID = 371
    public static let airlockID = 390

    /// snd 150-154, priority 1.
    public static func beep(_ n: Int) -> SoundCue? {
        guard (1...5).contains(n) else { return nil }
        var cue = SoundCue(soundID: 149 + n, priority: P.beep)
        cue.interfaceVolume = true
        return cue
    }

    /// 0x0044f3d0
    public static var hyperspaceArrive: SoundCue {
        var cue = SoundCue(soundID: hyperspaceArriveID, priority: P.warpOut)
        cue.onlyWhenSilent = true
        return cue
    }

    /// 0x004b0740: snd 128 (129 in 2x), priority 32000; only when none sounds.
    public static func warpUp(multiplier: Double, x2: Bool) -> SoundCue {
        var cue = SoundCue(soundID: x2 ? warpUp2xID : hyperspaceChargeID, priority: P.warpUp)
        cue.onlyWhenSilent = true
        cue.rate = multiplier > 0 ? multiplier : 1
        return cue
    }

    public static var redAlert: SoundCue { SoundCue(soundID: redAlertID, priority: P.redAlert) }
    /// 0x0044b120
    public static var klaxxon: SoundCue {
        var cue = SoundCue(soundID: klaxxonID, priority: P.klaxxon)
        cue.onlyWhenSilent = true
        return cue
    }
    public static var docking: SoundCue { SoundCue(soundID: airlockID, priority: P.airlock) }


    /// 0x00414550 NPC priority 4; player 5/6 at full volume; PD (9/10) 3; NPC bay (99) 5.
    /// wëap Flags 0x0010 plays only if not already sounding (bays ignore it).
    public static func weaponFire(soundID: Int, weaponID: Int, isPlayer: Bool, at: Vec2, game: NovaGame?) -> SoundCue {
        let w = game?.weapon(weaponID)
        let guidance = w?.guidanceRaw ?? -1
        let pointDefense = guidance == 9 || guidance == 10
        let carried = guidance == 99
        var cue: SoundCue
        if pointDefense {
            cue = SoundCue(soundID: soundID, priority: P.turret, position: at)
        } else if isPlayer {
            cue = SoundCue(soundID: soundID, priority:
                            P.playerWeapon(guidance: guidance, flags: Int(w?.flagsRaw ?? 0)))
        } else if carried {
            cue = SoundCue(soundID: soundID, priority: P.carrierLaunch, position: at)
        } else {
            cue = SoundCue(soundID: soundID, priority: P.npcWeapon, position: at)
        }
        cue.onlyWhenSilent = !(carried && !isPlayer) && (w?.loopSound ?? false)
        return cue
    }


    public static func cues(for event: WorldEvent, game: NovaGame?) -> [SoundCue] {
        switch event {
        case let .debrisPuffSound(at):
            return [SoundCue(soundID: 372, priority: P.explosion, position: at)]
        case let .playerCloakChanged(engaging):
            // `nv_PlaySound` priority 8 (0x004680d0 / 0x00468190), player only.
            return [SoundCue(soundID: engaging ? 381 : 380, priority: P.airlock)]
        case let .combatChatter(soundID):
            var cue = SoundCue(soundID: soundID, priority: P.klaxxon)
            cue.interfaceVolume = true
            return [cue]
        case let .weaponFired(shooterID, at, _, soundID, weaponID):
            guard let soundID else { return [] }
            return [weaponFire(soundID: soundID, weaponID: weaponID, isPlayer: shooterID == 0, at: at, game: game)]
        case let .beam(shooterID, _, from, _, _, soundID, weaponID):
            guard let soundID else { return [] }
            return [weaponFire(soundID: soundID, weaponID: weaponID, isPlayer: shooterID == 0, at: from, game: game)]
        case let .explosion(at, _, soundID, _):
            guard let soundID else { return [] }
            return [SoundCue(soundID: soundID, priority: P.explosion, position: at)]
        case let .stellarDestroyed(_, at, boomID, _):
            guard let sound = boomID.flatMap({ game?.boom($0)?.soundID }) else { return [] }
            return [SoundCue(soundID: sound, priority: P.explosion, position: at)]
        case let .shipDying(_, at, boomID):
            guard let sound = boomID.flatMap({ game?.boom($0)?.soundID }) else { return [] }
            return [SoundCue(soundID: sound, priority: P.explosion, position: at)]
        case let .interfaceBeep(soundID):
            guard (150...154).contains(soundID) else { return [] }
            return beep(soundID - 149).map { [$0] } ?? []
        case let .shipLanded(entityID, _, _):
            return entityID == 0 ? [docking] : []
        case let .shipDisabled(entityID, _):
            return entityID == 0 ? beep(2).map { [$0] } ?? [] : []      // snd 151, 0x004192d0
        case .escortRejoined, .fighterRecoveredToBay:
            return beep(5).map { [$0] } ?? []                           // snd 154, 0x0045a3d0
        case .repairSystemEngaged(let entityID):
            return entityID == 0 ? beep(5).map { [$0] } ?? [] : []      // snd 154, 0x0044b120
        case let .shipCapturedByNPC(_, _, stolenLine):
            return stolenLine != nil ? beep(2).map { [$0] } ?? [] : []  // snd 151, 0x00412550
        case .assistanceDelivered:
            return (beep(2).map { [$0] } ?? []) + [docking]             // 0x00408150
        case .playerDying:
            return beep(2).map { [$0] } ?? []                           // snd 151, 0x004192d0
        default:
            return []
        }
    }
}

/// The original's 16-voice list; first 8 by priority/volume are audible. Time is passed in for determinism.
public final class SoundVoiceBoard {
    public struct Command: Equatable {
        public enum Action: Int { case level = 0, start = 1, stop = 2 }
        public var node: Int
        public var soundID: Int
        /// Linear 0-1, before interface-slider scale.
        public var gain: Float
        public var action: Action
        public var rate: Double
        public var interfaceVolume: Bool
    }

    private struct Slot {
        var node: Int
        var endTime: TimeInterval
        var gain: Float
        var rate: Double
        var interfaceVolume: Bool
        var started: Bool
    }

    private var list = OriginalAudio.VoiceList<Slot>()
    private var freeNodes = Array((0..<OriginalAudio.slotCount).reversed())
    private var stopped: [Command] = []
    private var dirty = false

    public init() {}

    private func purge(now: TimeInterval) {
        for gone in list.remove(where: { $0.payload.endTime <= now }) where gone.payload.node >= 0 {
            freeNodes.append(gone.payload.node)
            dirty = true
        }
    }

    /// 0 = every voice.
    public func activeCount(soundID: Int, now: TimeInterval) -> Int {
        purge(now: now)
        return list.count(soundID: soundID)
    }

    /// `duration` in seconds at rate 1. Returns false if dropped.
    @discardableResult
    public func play(_ cue: SoundCue, listener: Vec2, duration: TimeInterval, now: TimeInterval) -> Bool {
        purge(now: now)
        if cue.onlyWhenSilent, list.count(soundID: cue.soundID) > 0 { return false }
        let volume: Int
        if let at = cue.position {
            volume = OriginalAudio.spatialVolume(dx: at.x - listener.x, dy: at.y - listener.y,
                                                 master: OriginalAudio.unityVolume)
        } else {
            volume = OriginalAudio.unityVolume
        }
        let gain = Float(min(max(volume, 0), OriginalAudio.unityVolume)) / Float(OriginalAudio.unityVolume)
        let slot = Slot(node: -1, endTime: now + duration / max(cue.rate, 0.01), gain: gain,
                        rate: cue.rate, interfaceVolume: cue.interfaceVolume, started: false)
        switch list.insert(soundID: cue.soundID, priority: cue.priority, volume: volume, payload: slot) {
        case .dropped:
            return false
        case let .inserted(index, evicted):
            let node: Int
            if let evicted, evicted.payload.node >= 0 {
                node = evicted.payload.node
            } else if let free = freeNodes.popLast() {
                node = free
            } else {
                list.remove(where: { $0.payload.node < 0 })
                return false
            }
            var bound = slot
            bound.node = node
            list.setPayload(at: index, bound)
            dirty = true
            return true
        }
    }

    /// 0 = all.
    public func stop(soundID: Int) {
        let gone = list.remove(where: { soundID == 0 || $0.soundID == soundID })
        for v in gone where v.payload.node >= 0 {
            freeNodes.append(v.payload.node)
            stopped.append(Command(node: v.payload.node, soundID: v.soundID, gain: 0, action: .stop,
                                   rate: 1, interfaceVolume: false))
        }
        if !gone.isEmpty { dirty = true }
    }

    /// Stops, then levels of live voices; voices past the 8th are silent. Empty if unchanged.
    public func commands(now: TimeInterval) -> [Command] {
        purge(now: now)
        guard dirty else { return [] }
        dirty = false
        var out = stopped
        stopped.removeAll(keepingCapacity: true)
        for (i, v) in list.voices.enumerated() where v.payload.node >= 0 {
            let first = !v.payload.started
            if first {
                var bound = v.payload
                bound.started = true
                list.setPayload(at: i, bound)
            }
            let audible = OriginalAudio.VoiceList<Slot>.isAudible(index: i)
            out.append(Command(node: v.payload.node, soundID: v.soundID,
                               gain: audible ? v.payload.gain : 0,
                               action: first ? .start : .level,
                               rate: v.payload.rate, interfaceVolume: v.payload.interfaceVolume))
        }
        return out
    }
}
