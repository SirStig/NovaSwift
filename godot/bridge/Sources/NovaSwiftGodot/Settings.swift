// State for the settings callables. Keys are Apple `GameSettings` names; the rules are the engine's.

import Foundation
import NovaSwiftEngine

struct SettingsPlumbing {

    var difficulty: GameDifficulty = .normal
    var traffic: SystemTrafficLevel = .original
    var gameSpeed: GameSpeedSetting = .x1
    var autoTargetAfterFiring = false
    var confirmLanding = false
    var autoLanding = false
    var invertTurn = false
    var enhancements = GameplayEnhancements()


    var capsLock = false
    /// Caps Lock, or a jump that started at 2x.
    var x2Flag = false
    var multiplier = 1.0
    var ticks = 0
    var autoLandTarget: Int?
    var pendingLandConfirm: Int?
    var mouseAimHeading: Double?
    var wasFiring = false


    var landingRules: LandingRules { LandingRules(forgiving: enhancements.forgivingLanding) }
    var flightTuning: FlightTuning { FlightTuning(enhancements: enhancements) }
    var combatTuning: CombatTuning {
        var t = CombatTuning.default
        t.playerDamageScale = difficulty.playerDamageScale
        return t
    }


    mutating func apply(json: String) -> Bool {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        difficulty = (obj["difficulty"] as? String).flatMap(GameDifficulty.init(rawValue:)) ?? .normal
        traffic = (obj["systemAliveness"] as? String).flatMap(SystemTrafficLevel.init(rawValue:)) ?? .original
        gameSpeed = (obj["gameSpeed"] as? String).flatMap(GameSpeedSetting.init(rawValue:)) ?? .x1
        autoTargetAfterFiring = obj["autoTargetAfterFiring"] as? Bool ?? false
        confirmLanding = obj["confirmLanding"] as? Bool ?? false
        autoLanding = obj["autoLanding"] as? Bool ?? false
        invertTurn = obj["invertTurn"] as? Bool ?? false
        var e = GameplayEnhancements()
        let raw = obj["enhancements"] as? [String: Any] ?? [:]
        for entry in GameplayEnhancements.catalog { e[keyPath: entry.keyPath] = raw[entry.key] as? Bool ?? false }
        enhancements = e
        if !autoLanding { autoLandTarget = nil }
        return true
    }

    func stateJSON(world: World?) -> String {
        var enh: [String: Bool] = [:]
        for entry in GameplayEnhancements.catalog { enh[entry.key] = enhancements[keyPath: entry.keyPath] }
        let spawner = world?.spawner
        var out: [String: Any] = [
            "difficulty": difficulty.rawValue, "systemAliveness": traffic.rawValue, "gameSpeed": gameSpeed.rawValue,
            "autoTargetAfterFiring": autoTargetAfterFiring, "confirmLanding": confirmLanding,
            "autoLanding": autoLanding, "invertTurn": invertTurn, "enhancements": enh,
            "capsLock": capsLock, "x2": x2Flag, "multiplier": multiplier, "ticks": ticks,
            "autoLandTarget": autoLandTarget ?? -1, "mouseAiming": mouseAimHeading != nil,
            "playerDamageScale": world?.combatTuning.playerDamageScale ?? combatTuning.playerDamageScale,
            "timeScale": world?.timeScale ?? 1.0,
            "formationFlying": flightTuning.aiInertialess != .off,
        ]
        out["spawnModel"] = (spawner?.model ?? traffic.spawnModel) == .original ? "original" : "port"
        out["populationScale"] = spawner?.populationScale ?? traffic.populationScale
        out["worldEnhancementsMatch"] = world.map { $0.enhancements == enhancements } ?? true
        guard let d = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }


    func configure(_ world: World) {
        world.combatTuning.playerDamageScale = difficulty.playerDamageScale
        world.enhancements = enhancements
        if let spawner = world.spawner {
            spawner.model = traffic.spawnModel
            spawner.populationScale = traffic.populationScale
        }
    }


    /// Caps Lock, held off for a jump begun at 1x and on for one begun at 2x.
    func evaluateX2Flag(_ world: World) -> Bool {
        var withinTen = false, x2Cue = false, normalCue = false
        if let jump = world.playerJump {
            let off = abs(angleDelta(from: world.player.angle, to: jump.bearing)) * 180 / .pi
            withinTen = off < 11
            x2Cue = jump.cueSounding && jump.cueX2 == true
            normalCue = jump.cueSounding && jump.cueX2 == false
        }
        return GameSpeedRules.x2Flag(capsLockOn: capsLock, x2CueSounding: x2Cue,
                                     normalCueSounding: normalCue, headingWithinTenOfJump: withinTen)
    }

    mutating func resetForNewWorld() {
        autoLandTarget = nil
        pendingLandConfirm = nil
        wasFiring = false
        ticks = 0
    }
}
