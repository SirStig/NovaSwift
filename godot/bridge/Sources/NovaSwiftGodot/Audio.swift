// `@Godot` registers only the class body, so callables live in NovaWorld; this is shared data.

import Foundation
import NovaSwiftEngine

struct SoundState {
    /// The original's 16-voice list.
    let board = SoundVoiceBoard()
    var pending: [SoundCue] = []
    /// 0 = missing or undecodable.
    var durations: [Int: Double] = [:]
    var chatterSoundID: Int?
    var chatterEnd: TimeInterval?
    var redAlert = RedAlertCue()
    var deaths = DeathBurstSounds()
    var deathCuesEmitted = 0
    var playerDeaths = 0
    var rawCallAccumulator = 0.0
    var klaxxonOn = false
    var warpUpStarted = false
    var warpUpCut = false

    mutating func resetForNewWorld() {
        pending.removeAll(keepingCapacity: true)
        chatterSoundID = nil
        chatterEnd = nil
        redAlert = RedAlertCue()
        deaths.reset()
        playerDeaths = 0
        rawCallAccumulator = 0
        klaxxonOn = false
        warpUpStarted = false
        warpUpCut = false
    }
}
