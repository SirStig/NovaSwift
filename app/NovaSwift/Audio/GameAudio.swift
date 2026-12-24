import Foundation
import SwiftUI
import NovaSwiftKit

/// Playback follows `OriginalAudio`: 16-voice priority list (8 heard), 200 px / 850²/d² falloff with 1/8 floor, mono.
@MainActor
final class GameAudio: ObservableObject {
    private let engine = GameAudioEngine()
    private let library = NovaSoundLibrary()
    private var settings = GameSettings()
    private var musicURL: URL?
    private var screenAllowsMusic = false

    enum GameEvent {
        case hyperspaceCharge    // spinning up for a jump
        case hyperspaceArrive    // Warp out
        // Original beeps, snd 150-154 (preloaded 0x004b0740, priority 1):
        // beep1 confirm, beep2 alert, beep3 select/back, beep4 denied, beep5 incoming message.
        case beep1, beep2, beep3, beep4, beep5
        case redAlert            // a ship starts threatening the player's squad
        case docking             // player set down on a spöb
        case launch              // player lifted off from a spöb

        static let uiSelect = GameEvent.beep1
        /// Port-only form errors use snd 152.
        static let uiError = GameEvent.beep3

        static func beep(soundID: Int) -> GameEvent? {
            [GameEvent.beep1, .beep2, .beep3, .beep4, .beep5].first { $0.soundID == soundID }
        }

        var soundID: Int {
            switch self {
            case .hyperspaceCharge:    return 128   // "Warp up"
            case .hyperspaceArrive:    return 130   // "Warp out"
            case .beep1:               return 150   // "Beep1"
            case .beep2:               return 151   // "Beep2"
            case .beep3:               return 152   // "Beep3"
            case .beep4:               return 153   // "Beep4"
            case .beep5:               return 154   // "Beep5"
            case .redAlert:            return 370   // "Red Alert"
            case .docking, .launch:    return 390   // "Airlock"
            }
        }

        var priority: Int {
            let P = OriginalAudio.Priority.self
            switch self {
            case .hyperspaceCharge:    return P.warpUp
            case .hyperspaceArrive:    return P.warpOut
            case .beep1, .beep2, .beep3, .beep4, .beep5: return P.beep
            case .redAlert:            return P.redAlert
            case .docking, .launch:    return P.airlock
            }
        }

        /// Original only plays these when silent (0x0044f3d0:85 Warp out, :1707 Klaxxon).
        var playsOnlyWhenSilent: Bool {
            self == .hyperspaceArrive
        }
    }


    func attach(game: NovaGame?) {
        library.attach(game: game)
        weaponSoundRules.removeAll()
        engine.start()
        applyVolumes()
    }

    /// STR# 130 #2.
    func setMusic(url: URL?) { musicURL = url }

    func apply(settings: GameSettings) {
        self.settings = settings
        applyVolumes()
        updateMusicState(restart: false)
    }

    private func applyVolumes() {
        // Original: min(256, step * 8) (0x0046ab60), relative to the step-8 maximum of 64.
        let level = Float(OriginalAudio.masterVolume(preference: settings.soundVolumeStep)) / 64
        // Level goes on the SFX bus only: music has its own preference gain, so the mixer would apply it twice.
        engine.masterVolume = settings.muteAll ? 0 : Float(settings.masterVolume)
        engine.sfxVolume = Float(settings.sfxVolume) * min(1, level)
        engine.musicVolume = 1
    }


    private var musicPreference: Int { max(0, min(8, settings.soundVolumeStep)) }

    /// QuickTime scale 0...256.
    private var musicGains: (start: Float, playing: Float) {
        let p = musicPreference
        return (Float(OriginalAudio.musicStartVolume(preference: p)) / 256,
                Float(OriginalAudio.musicPlayingVolume(preference: p)) / 256)
    }

    func startMusicIfEnabled() { updateMusicState(restart: false) }

    /// Restarts on every main-menu entry (0x004ab5d0), fades on exit (0x004ab820).
    func setMusicAllowed(_ allowed: Bool) {
        let entering = allowed && !screenAllowsMusic
        let leaving = !allowed && screenAllowsMusic
        screenAllowsMusic = allowed
        if leaving { engine.fadeOutMusic(); return }
        if entering { musicPlayedThisVisit = false }
        updateMusicState(restart: entering)
    }

    private var musicEnabled: Bool {
        settings.musicEnabled && settings.introMusic && !settings.muteAll && settings.musicVolume > 0
    }

    private func updateMusicState(restart: Bool) {
        guard screenAllowsMusic, musicEnabled, let url = musicURL else {
            if musicURL == nil { Log.audio.debug("updateMusicState: no title music (STR# 130 #2 not found)") }
            engine.stopMusic(); return
        }
        let gains = musicGains
        if restart || (!engine.isMusicPlaying && !musicPlayedThisVisit) {
            musicPlayedThisVisit = true
            engine.startMusic(url: url, startGain: gains.start, playingGain: gains.playing)
        } else {
            engine.setMusicGain(gains.playing)
        }
    }

    /// Plays once per main-menu visit; settings changes must not replay it.
    private var musicPlayedThisVisit = false

    func stopMusic() { engine.stopMusic() }

    func stopAllLoops() {
        engine.stopAllLoops()
        engine.stop(soundID: 0)
    }

    func setPaused(_ paused: Bool) { engine.setSustainedAudioPaused(paused) }


    func play(_ event: GameEvent) {
        if event.playsOnlyWhenSilent, engine.isPlaying(soundID: event.soundID) { return }
        switch event {
        case .beep1, .beep2, .beep3, .beep4, .beep5:
            playSound(event.soundID, priority: event.priority, gainScale: Float(settings.uiVolume))
        default:
            playSound(event.soundID, priority: event.priority)
        }
    }

    func playSound(_ id: Int, priority: Int = OriginalAudio.Priority.beep, gainScale: Float = 1) {
        guard !settings.muteAll else { return }
        guard let buffer = library.buffer(for: id) else {
            Log.audio.debug("playSound(\(id, privacy: .public)): no buffer (missing snd or undecodable)")
            return
        }
        engine.play(buffer, soundID: id, priority: priority,
                    volume: OriginalAudio.unityVolume, gainScale: gainScale)
    }

    /// Returns length in seconds (0 if unplayable) so the world can queue the next line (`DAT_00591a8c`).
    func playChatter(_ id: Int) -> Double {
        guard !settings.muteAll, let buffer = library.buffer(for: id) else { return 0 }
        engine.play(buffer, soundID: id, priority: OriginalAudio.Priority.klaxxon,
                    volume: OriginalAudio.unityVolume, gainScale: Float(settings.uiVolume))
        return Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
    }

    /// `NovaAudio_PlaySpatialByDistance`: mono, never quieter than 1/8.
    func play(_ id: Int, at source: CGPoint, listener: CGPoint,
              priority: Int = OriginalAudio.Priority.explosion) {
        guard !settings.muteAll, let buffer = library.buffer(for: id) else { return }
        let volume = OriginalAudio.spatialVolume(dx: Double(source.x - listener.x),
                                                 dy: Double(source.y - listener.y),
                                                 master: OriginalAudio.unityVolume)
        engine.play(buffer, soundID: id, priority: priority, volume: volume)
    }

    func isPlaying(_ id: Int) -> Bool { engine.isPlaying(soundID: id) }

    func stopSound(_ id: Int) { engine.stop(soundID: id) }


    private struct WeaponSoundRule {
        var retriggerOnlyWhenDone: Bool   // wëap Flags 0x0010
        var playerPriority: Int
        var pointDefense: Bool            // guidance 9/10
        var carried: Bool                 // guidance 99 (fighter bay)
    }

    private var weaponSoundRules: [Int: WeaponSoundRule] = [:]

    private func weaponRule(_ weaponID: Int) -> WeaponSoundRule {
        if let hit = weaponSoundRules[weaponID] { return hit }
        let w = library.loadedGame?.weapon(weaponID)
        let guidance = w?.guidanceRaw ?? -1
        let rule = WeaponSoundRule(
            retriggerOnlyWhenDone: w?.loopSound ?? false,
            playerPriority: OriginalAudio.Priority.playerWeapon(guidance: guidance, flags: Int(w?.flagsRaw ?? 0)),
            pointDefense: guidance == 9 || guidance == 10,
            carried: guidance == 99)
        weaponSoundRules[weaponID] = rule
        return rule
    }

    /// Priorities as the original: NPC 4, player 5/6 at full volume, point defense 3, bay launch 5.
    /// wëap Flags 0x0010: play only if that sound isn't already playing (bay launch ignores it).
    func playWeaponFire(soundID: Int, weaponID: Int, isPlayer: Bool, at source: CGPoint, listener: CGPoint) {
        let rule = weaponRule(weaponID)
        let P = OriginalAudio.Priority.self
        if !(rule.carried && !isPlayer), rule.retriggerOnlyWhenDone, engine.isPlaying(soundID: soundID) { return }
        if rule.pointDefense {
            play(soundID, at: source, listener: listener, priority: P.turret)
        } else if isPlayer {
            play(soundID, at: listener, listener: listener, priority: rule.playerPriority)
        } else if rule.carried {
            play(soundID, at: source, listener: listener, priority: P.carrierLaunch)
        } else {
            play(soundID, at: source, listener: listener, priority: P.npcWeapon)
        }
    }


    func stopLoop(key: String) { engine.stopLoop(id: key) }

    private static let ambientLoopKey = "spaceport-ambient"

    func startAmbient(soundID: Int?) {
        // "Ambient Sounds" off (0x00491f30).
        guard settings.ambientSounds else { engine.stopLoop(id: Self.ambientLoopKey); return }
        // CustSndID only loads when >= 128 (0x00491f30). The effects bus already applies the slider.
        guard !settings.muteAll, let soundID, soundID >= 128, let buffer = library.buffer(for: soundID) else {
            engine.stopLoop(id: Self.ambientLoopKey)
            return
        }
        engine.playLoop(id: Self.ambientLoopKey, buffer: buffer, volume: 1, pan: 0)
    }

    func stopAmbient() { engine.stopLoop(id: Self.ambientLoopKey) }

    private static let hyperspaceChargeLoopKey = "hyperspace-charge"

    func startHyperspaceCharge() {
        guard !settings.muteAll, let buffer = library.buffer(for: GameEvent.hyperspaceCharge.soundID) else { return }
        engine.playLoop(id: Self.hyperspaceChargeLoopKey, buffer: buffer, volume: 1, pan: 0)   // Effects rides the bus
    }

    func stopHyperspaceCharge() { engine.stopLoop(id: Self.hyperspaceChargeLoopKey) }

    // MARK: The original jump cue

    /// snd 129 replaces snd 128 while Caps Lock 2x is on (0x0044c8d0, 0x0046efb0).
    static let warpUp2xSoundID = 129

    /// Original Warp up (0x0046ab00): played `multiplier` times faster at priority 32000, only if none is sounding.
    /// Caps Lock 2x uses snd 129; other game speeds play snd 128.
    func startWarpUp(multiplier: Double, x2: Bool = false) {
        let normal = GameEvent.hyperspaceCharge.soundID
        guard !settings.muteAll,
              !engine.isPlaying(soundID: normal), !engine.isPlaying(soundID: Self.warpUp2xSoundID)
        else { return }
        var id = normal
        var buffer = library.buffer(for: normal, rate: multiplier)
        if x2, let x2Buffer = library.buffer(for: Self.warpUp2xSoundID, rate: multiplier) {
            id = Self.warpUp2xSoundID
            buffer = x2Buffer
        }
        guard let buffer else { return }
        engine.play(buffer, soundID: id, priority: OriginalAudio.Priority.warpUp,
                    volume: OriginalAudio.unityVolume)
    }

    /// Cut at `350 / multiplier` ticks (0x0044f3d0:368-381).
    func stopWarpUp() {
        engine.stop(soundID: GameEvent.hyperspaceCharge.soundID)
        engine.stop(soundID: Self.warpUp2xSoundID)
    }


    /// `FUN_0048bc20`: snd 600, wait, snd 601, then act.
    func playMenuTransition(then action: @escaping @MainActor () -> Void) {
        playSound(600, priority: OriginalAudio.Priority.menuTransition)
        func waitThenAct() {
            if engine.isPlaying(soundID: 600) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { waitThenAct() }
                return
            }
            playSound(601, priority: OriginalAudio.Priority.menuTransition)
            action()
        }
        waitThenAct()
    }

    /// `FUN_004861b0`: snd 600 on press, 601 on leave or release.
    func playMenuButton(down: Bool) {
        playSound(down ? 600 : 601, priority: OriginalAudio.Priority.menuTransition)
    }

    /// snd 602 start, 603 landed (`FUN_0048bfb0`).
    func playMenuSlide(landed: Bool) {
        playSound(landed ? 603 : 602, priority: OriginalAudio.Priority.warpOut)
    }


    func availableSoundIDs() -> [Int] { library.availableIDs() }
    func soundName(_ id: Int) -> String? { library.name(for: id) }

    func preview(_ id: Int) {
        engine.start()
        applyVolumes()
        playSound(id)
    }
}
