import Foundation

public enum OriginalAudio {
    /// Mixer scales samples by `vol >> 7` (0x00507f90); `Audio_AllocateVoiceSlot` clamps each channel to this.
    public static let unityVolume = 128
    /// Virtual voice slots (0x004d6550) and how many are mixed (0x00416100).
    public static let slotCount = 16
    public static let audibleVoices = 8


    /// Sound preference × 8, clamped 0...256 (0x0046ab60).
    public static func masterVolume(preference: Int) -> Int { max(0, min(256, preference * 8)) }

    /// Mono volume at (dx, dy) px from the player (0x004692e0, 0x0046aad0). Within 200 px it is `v`; beyond, `v·850²/d²`, with the far side `v·200²/d²` past 200 px sideways.
    /// Channels clamp to [max(1, v/8), v] and average: no pan, no distance cut-off.
    public static func spatialVolume(dx: Double, dy: Double, master v: Int) -> Int {
        var left = v, right = v
        if v > 0 {
            let ix = Int(dx.rounded(.towardZero)), iy = Int(dy.rounded(.towardZero))
            let d2 = ix * ix + iy * iy
            if d2 > 40000 {
                let far = v * 722_500 / d2, near = v * 40000 / d2
                if ix > 200 {
                    right = far; left = near
                } else if ix < -200 {
                    left = far; right = near
                } else {
                    left = far; right = far
                }
                let floor = max(1, v / 8)
                left = min(v, max(floor, left))
                right = min(v, max(floor, right))
            }
        }
        return monoVolume(left: left, right: right)
    }

    public static func monoVolume(left: Int, right: Int) -> Int { (left + right + 1) >> 1 }


    public enum Priority {
        public static let npcWeapon = 4
        public static let turret = 3
        /// 0x00455150: 6 for beams (guidance 0/3), carried ships (99) and wëap Flags 0x0002, else 5.
        public static func playerWeapon(guidance: Int, flags: Int) -> Int {
            (guidance == 0 || guidance == 3 || guidance == 99 || flags & 0x0002 != 0) ? 6 : 5
        }
        public static let carrierLaunch = 5
        /// bööm sounds (0x004211d0).
        public static let explosion = 6
        public static let beep = 1
        /// snd 370 "Red Alert" (0x0044aa70).
        public static let redAlert = 5
        /// snd 371 "Klaxxon" and combat chatter (0x0044f3d0).
        public static let klaxxon = 0xF
        /// snd 390 "Airlock" (0x0045a3d0) and cloak 380/381.
        public static let airlock = 8
        /// snd 130 "Warp out", snd 372, menu slide 602/603.
        public static let warpOut = 0x32
        /// "Warp up" descriptor (0x004b0740).
        public static let warpUp = 32000
        public static let menuTransition = 10
    }


    public struct Voice<Payload> {
        public var soundID: Int
        public var priority: Int
        public var volumeSum: Int
        public var payload: Payload
    }

    /// 16-slot voice list (0x004d6550), kept in insertion order. Only the first `audibleVoices` are mixed; the rest advance silently.
    public struct VoiceList<Payload> {
        public private(set) var voices: [Voice<Payload>] = []
        public init() {}

        public enum InsertResult {
            case dropped
            case inserted(index: Int, evicted: Voice<Payload>?)
        }

        /// Priority 0 counts as 1. The new voice skips every slot where its priority is lower or its volume sum is lower.
        public mutating func insert(soundID: Int, priority: Int, volume: Int, payload: Payload) -> InsertResult {
            let prio = priority == 0 ? 1 : UInt16(truncatingIfNeeded: priority).toInt
            let ch = min(UInt16(truncatingIfNeeded: volume).toInt, OriginalAudio.unityVolume)
            let sum = ch + ch
            var idx = 0
            while idx < voices.count, idx < OriginalAudio.slotCount {
                let slot = voices[idx]
                if prio < slot.priority || sum < slot.volumeSum { idx += 1 } else { break }
            }
            guard idx < OriginalAudio.slotCount else { return .dropped }
            voices.insert(Voice(soundID: soundID, priority: prio, volumeSum: sum, payload: payload), at: idx)
            var evicted: Voice<Payload>?
            if voices.count > OriginalAudio.slotCount { evicted = voices.removeLast() }
            return .inserted(index: idx, evicted: evicted)
        }

        public mutating func setPayload(at index: Int, _ payload: Payload) {
            guard voices.indices.contains(index) else { return }
            voices[index].payload = payload
        }

        /// 0 counts every voice (0x004d6770).
        public func count(soundID: Int) -> Int {
            soundID == 0 ? voices.count : voices.filter { $0.soundID == soundID }.count
        }

        @discardableResult
        public mutating func remove(where predicate: (Voice<Payload>) -> Bool) -> [Voice<Payload>] {
            let gone = voices.filter(predicate)
            voices.removeAll(where: predicate)
            return gone
        }

        public static func isAudible(index: Int) -> Bool { index < OriginalAudio.audibleVoices }
    }


    /// Raw 0..255 maps to snd 200+n; negative is silent (0x00414550, 0x00455150).
    public static func weaponSoundID(raw: Int) -> Int? { (0..<256).contains(raw) ? raw + 200 : nil }
    /// Raw 0..63 maps to snd 300+n (0x004211d0).
    public static func boomSoundID(raw: Int) -> Int? { (0..<64).contains(raw) ? raw + 300 : nil }

    /// Hail bank ids (1000 + 100·voice + 10·bank): count contiguous ids from `base`, stop at the first gap, max 9 (0x004b0740).
    public static func voiceVariants(base: Int, exists: (Int) -> Bool) -> [Int] {
        var out: [Int] = []
        for n in 0..<9 {
            guard exists(base + n) else { break }
            out.append(base + n)
        }
        return out
    }

    /// 0x004311f0. `bank` 0..2 (+0/+10/+20); gender is ship +0xc922. With an even variant count and known gender, even and odd variants split by gender.
    public static func chatterSoundID(bank: Int, voiceType: Int, gender: Int, variantCount: Int,
                                      random: (Int) -> Int) -> Int? {
        guard (0...2).contains(bank), voiceType != -1, variantCount > 0 else { return nil }
        let base = 1000 + voiceType * 100 + bank * 10
        if gender < 0 || gender > 1 || variantCount % 2 != 0 {
            return base + random(variantCount)
        }
        if variantCount == 2 { return base + gender }
        return base + random(variantCount / 2) * 2 + gender
    }


    /// Title music from STR# 130 #2: plug-ins folder then Nova Files; bare name, `.mov`, `.mp3` (0x004ab5d0).
    public static func musicCandidates(name: String) -> [(folder: String, file: String)] {
        let ext = ["", ".mov", ".mp3"]
        return ["Nova Plug-ins", "Nova Files"].flatMap { folder in ext.map { (folder, name + $0) } }
    }

    /// QuickTime volume 0...256: `pref × 0x30` at start (0x004ab5d0), `pref × 0x20` after the first 40-tick service (0x004ab8d0).
    public static func musicStartVolume(preference: Int) -> Int { max(0, min(256, preference * 0x30)) }
    public static func musicPlayingVolume(preference: Int) -> Int { max(0, min(256, preference * 0x20)) }
    /// Fade-out steps down 8 per 60 Hz tick from `pref × 0x20` (0x004ab820).
    public static func musicFadeTicks(preference: Int) -> Int {
        let v = musicPlayingVolume(preference: preference)
        return (v + 7) / 8
    }
    /// 60 Hz ticks (0x004ab8d0).
    public static let musicServiceTicks = 40
}

private extension UInt16 {
    var toInt: Int { Int(self) }
}
