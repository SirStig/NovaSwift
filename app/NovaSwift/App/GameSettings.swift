import Foundation
import NovaSwiftEngine
#if os(iOS)
import UIKit
#endif

/// Every field decodes to its default when absent, so new options never invalidate saved settings.
struct GameSettings: Codable, Equatable {


    enum ControlScheme: String, Codable, CaseIterable, Identifiable {
        case virtualCockpit  // turn zone + thrust/fire buttons
        case tapToTurn       // point toward tap
        case tilt            // tilt-to-turn
        var id: String { rawValue }
        var label: String {
            switch self {
            case .virtualCockpit: return "On-screen Buttons"
            case .tapToTurn: return "Tap / Drag to Fly"
            case .tilt: return "Tilt to Turn"
            }
        }
    }

    enum Difficulty: String, Codable, CaseIterable, Identifiable {
        case veryEasy, easy, normal, hard
        var id: String { rawValue }
        var label: String {
            switch self {
            case .veryEasy: return "Very Easy"
            case .easy: return "Easy"
            case .normal: return "Normal"
            case .hard: return "Hard"
            }
        }
        var playerDamageScale: Double { GameDifficulty(rawValue: rawValue)?.playerDamageScale ?? 1.0 }
    }

    /// `original` runs the original spawning rules (AI-09/AI-10); the others are Enhancement presets.
    enum SystemAliveness: String, Codable, CaseIterable, Identifiable {
        case original, authentic, normal, bustling
        var id: String { rawValue }
        var label: String {
            switch self {
            case .original: return "Original"
            case .authentic: return "Quiet"
            case .normal: return "Normal"
            case .bustling: return "Bustling"
            }
        }
        var blurb: String {
            switch self {
            case .original: return "Exactly the original game's traffic: the system's average ship count, with arrivals trickling in."
            case .authentic: return "Fewer ships, more passing through, on the port's traffic model."
            case .normal: return "The port's livelier mix of traffic and landings."
            case .bustling: return "Even busier systems, with fleets and traffic on top of Normal."
            }
        }
        var spawnModel: Spawner.SpawnModel { SystemTrafficLevel(rawValue: rawValue)?.spawnModel ?? .original }
        var populationScale: Double { SystemTrafficLevel(rawValue: rawValue)?.populationScale ?? 1.0 }
    }

    enum HullPresentation: String, Codable, CaseIterable, Identifiable {
        case sprites, live
        var id: String { rawValue }
        var label: String {
            switch self {
            case .sprites: return "Sprites"
            case .live: return "Full live 3D"
            }
        }
    }

    enum ModelDetail: String, Codable, CaseIterable, Identifiable {
        case full, high, medium, low
        var id: String { rawValue }
        var label: String {
            switch self {
            case .full: return "Full"
            case .high: return "High"
            case .medium: return "Medium"
            case .low: return "Low"
            }
        }
        /// Grid cubes across the model's widest side; nil = untouched.
        var cells: Int? {
            switch self {
            case .full: return nil
            case .high: return 96
            case .medium: return 56
            case .low: return 32
            }
        }
        /// Longest texture side for live models. 1024 is visually identical to the packs' 2048.
        var texturePixels: Int {
            switch self {
            case .full, .high: return 1024
            case .medium, .low: return 512
            }
        }
    }

    enum LiveLighting: String, Codable, CaseIterable, Identifiable {
        case full, simple
        var id: String { rawValue }
        var label: String { self == .full ? "Full" : "Simple" }
    }

    enum ParticleDensity: String, Codable, CaseIterable, Identifiable {
        case full, reduced, minimal
        var id: String { rawValue }
        var label: String {
            switch self {
            case .full: return "Full"
            case .reduced: return "Reduced"
            case .minimal: return "Minimal"
            }
        }
        var share: Double {
            switch self {
            case .full: return 1
            case .reduced: return 0.5
            case .minimal: return 0.25
            }
        }
    }

    enum GraphicsQuality: String, CaseIterable, Identifiable {
        case low, medium, high, ultra, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .low: return "Low"
            case .medium: return "Medium"
            case .high: return "High"
            case .ultra: return "Ultra"
            case .custom: return "Custom"
            }
        }

        func apply(to s: inout GameSettings) {
            let d = GameSettings()
            switch self {
            case .low:
                s.hdDetail = 1; s.modelDetail = .low; s.liveLighting = .simple
                s.particleDensity = .minimal; s.starfieldDensity = 0.5
            case .medium:
                s.hdDetail = 2; s.modelDetail = .medium; s.liveLighting = .simple
                s.particleDensity = .reduced; s.starfieldDensity = 0.8
            case .high:
                s.hdDetail = 2; s.modelDetail = .full; s.liveLighting = .full
                s.particleDensity = .full; s.starfieldDensity = d.starfieldDensity
            case .ultra:
                s.hdDetail = 4; s.modelDetail = .full; s.liveLighting = .full
                s.particleDensity = .full; s.starfieldDensity = d.starfieldDensity
            case .custom:
                break
            }
        }
    }

    var matchedGraphicsQuality: GraphicsQuality {
        GraphicsQuality.allCases.first { q in
            guard q != .custom else { return false }
            var probe = self
            q.apply(to: &probe)
            return probe.hdDetail == hdDetail && probe.modelDetail == modelDetail
                && probe.liveLighting == liveLighting && probe.particleDensity == particleDensity
                && probe.starfieldDensity == starfieldDensity
        } ?? .custom
    }

    enum FrameRateCap: String, Codable, CaseIterable, Identifiable {
        case fps30, fps60, fps120, unlimited
        var id: String { rawValue }
        var label: String {
            switch self {
            case .fps30: return "30 FPS"
            case .fps60: return "60 FPS"
            case .fps120: return "120 FPS"
            case .unlimited: return "Unlimited"
            }
        }
        static var platformDefault: FrameRateCap {
            #if os(macOS)
            return .fps60
            #else
            return .fps30
            #endif
        }
        var fps: Int? {
            switch self { case .fps30: return 30; case .fps60: return 60; case .fps120: return 120; case .unlimited: return nil }
        }
    }

    /// `x1` is real time: the original ran a fixed 30fps sim with no time dilation. Other speeds scale the physics timestep and apply `GameSpeedRules`; Caps Lock doubles.
    enum GameSpeed: String, Codable, CaseIterable, Identifiable {
        case x0_5, x1, x1_5, x2, x4, x8
        var id: String { rawValue }
        var label: String {
            switch self {
            case .x0_5: return "0.5×"
            case .x1: return "Authentic"
            case .x1_5: return "1.5×"
            case .x2: return "2×"
            case .x4: return "4×"
            case .x8: return "8×"
            }
        }
        var multiplier: Double { GameSpeedSetting(rawValue: rawValue)?.multiplier ?? 1.0 }
    }

    /// The original drew no bars over ships, so `off` is faithful.
    enum ShipBarPosition: String, Codable, CaseIterable, Identifiable {
        case above, below, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .above: return "Above Ships"
            case .below: return "Below Ships"
            case .off:   return "Hidden"
            }
        }
    }

    enum ColorblindMode: String, Codable, CaseIterable, Identifiable {
        case none, protanopia, deuteranopia, tritanopia
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: return "Off"
            case .protanopia: return "Protanopia (red-weak)"
            case .deuteranopia: return "Deuteranopia (green-weak)"
            case .tritanopia: return "Tritanopia (blue-weak)"
            }
        }
    }

    /// Presentation only. Presets stamp the interface toggles; `custom` is display-only.
    enum UIMode: String, Codable, CaseIterable, Identifiable {
        case classic, enhanced, novaSwift, custom
        var id: String { rawValue }
        static var presets: [UIMode] { [.classic, .enhanced, .novaSwift] }
        var label: String {
            switch self {
            case .classic:   return "Classic"
            case .enhanced:  return "Enhanced"
            case .novaSwift: return "Nova Swift"
            case .custom:    return "Custom"
            }
        }
        var blurb: String {
            switch self {
            case .classic:   return "The faithful EV Nova look, rendered from your own game data."
            case .enhanced:  return "Classic, with the galaxy map opened up to full screen."
            case .novaSwift: return "The port's own modern interface — modern menu, dialogs and HUD."
            case .custom:    return "Your own mix of interface options."
            }
        }
    }


    var difficulty: Difficulty = .normal
    /// System traffic density/landing frequency (see `SystemAliveness`).
    /// Defaults to the closest to the original until an exact `.original`
    /// population model lands (ENGINE_RULES AI-09/AI-10).
    var systemAliveness: SystemAliveness = .original
    var gameSpeed: GameSpeed = .x1
    var autoTargetAfterFiring: Bool = false
    var confirmLanding: Bool = false
    var autoLanding: Bool = false
    var tutorialHints: Bool = true
    var pauseOnFocusLoss: Bool = true


    var enhancements = GameplayEnhancements()


    var controlScheme: ControlScheme = .virtualCockpit
    var invertTurn: Bool = false
    var tiltSensitivity: Double = 1.0
    var stickDeadzone: Double = 0.15
    /// 0.4...2, times ~900 pt/s.
    var cursorSensitivity: Double = 1.0
    var hapticsEnabled: Bool = true
    var pauseOnActionWheel: Bool = true
    var mouseAiming: Bool = false


    var starfieldDensity: Double = 1.0
    var showFPS: Bool = false
    var smoothSprites: Bool = false
    /// Presentation only: hit boxes, frames and gameplay stay the original's.
    var hdGraphics: Bool = false
    /// HD pixels per original pixel (1, 2 or 4). 4 uses four times the memory of 2.
    var hdDetail: Int = 2
    /// `live` falls back to sprites for any ship it can't fit.
    var hullPresentation: HullPresentation = .sprites
    var modelDetail: ModelDetail = .full
    var liveLighting: LiveLighting = .full
    var particleDensity: ParticleDensity = .full
    var frameRateCap: FrameRateCap = .platformDefault
    var engineGlow: Bool = true
    /// Hyperspace presentation. Off (default): the Mac build's ~1.5 s white fade
    /// in and out of a jump. On: the Windows CE build's look, whose fade is a
    /// no-op (0x00467e60), leaving only the one-frame boom flash. The jump's
    /// mechanics and timing are identical either way (ENGINE_RULES FL-04).
    var ceHyperspaceLook: Bool = false
    var shipBarPosition: ShipBarPosition = .off
    var showPlanetLabels: Bool = false
    /// Multiplier on SpriteKit's 1:1 scale (the original's zoom). Higher zooms out.
    var cameraZoom: Double = Self.defaultCameraZoom
    var cameraView: CameraView = .classic
    /// Degrees (`CameraTilt.range`).
    var chaseTilt: Double = 30

    /// Zoom is per point, so iPhone's small point space needs a different default to match desktop.
    static var defaultCameraZoom: Double {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? 1.75 : 1.0
        #else
        1.0
        #endif
    }


    var masterVolume: Double = 1.0
    var musicVolume: Double = 0.7
    var sfxVolume: Double = 0.9
    var uiVolume: Double = 0.8
    var musicEnabled: Bool = true
    var muteAll: Bool = false


    var fullscreenGalaxyMap: Bool = false
    var modernMainMenu: Bool = false
    var modernDialogs: Bool = false
    var modernHUD: Bool = false
    /// Always available on mobile via the menu button regardless of this.
    var sidebarPauseMenu: Bool = true
    var showMissionStorylineTags: Bool = true

    /// Leaves `sidebarPauseMenu` alone; it is not part of any preset.
    mutating func applyPreset(_ preset: UIMode) {
        switch preset {
        case .classic:
            fullscreenGalaxyMap = false; modernMainMenu = false
            modernDialogs = false; modernHUD = false
        case .enhanced:
            fullscreenGalaxyMap = true; modernMainMenu = false
            modernDialogs = false; modernHUD = false
        case .novaSwift:
            fullscreenGalaxyMap = true; modernMainMenu = true
            modernDialogs = true; modernHUD = true
        case .custom:
            break
        }
    }

    var matchedPreset: UIMode {
        for preset in UIMode.presets {
            var probe = self
            probe.applyPreset(preset)
            if probe.fullscreenGalaxyMap == fullscreenGalaxyMap,
               probe.modernMainMenu == modernMainMenu,
               probe.modernDialogs == modernDialogs,
               probe.modernHUD == modernHUD {
                return preset
            }
        }
        return .custom
    }

    var showRadar: Bool = true
    var hudOpacity: Double = 1.0
    var debugModeEnabled: Bool = false
    var uiDebugOverlay: Bool = false


    /// Falls back to local storage when iCloud is unavailable.
    var iCloudSaves: Bool = true

    /// Stored in the player's private iCloud; also lets tvOS recover after a cache purge.
    var iCloudGameData: Bool = true


    var largerHUD: Bool = false
    var highContrastHUD: Bool = false
    var colorblindMode: ColorblindMode = .none
    var reduceFlashing: Bool = false
    /// Original pref at prefs +0x78 (`g_nv_noHyperspaceEffects` 0x005914e0): skips the white flash and streak build-up.
    var noHyperspaceEffects: Bool = false
    var uiScale: Double = 1.0

    // MARK: The original's Preferences dialog (DLOG/DITL 4003)
    // Defaults are NovaPrefs_ResetToDefaults 0x004b4320.

    /// prefs +3 inverted, DAT_005914d3.
    var playMovies: Bool = true
    /// DAT_005914d1.
    var introMusic: Bool = true
    /// DAT_005914d5 inverted.
    var smokeTrails: Bool = true
    /// DAT_005914da.
    var shipAnimations: Bool = true
    /// DAT_005914dd.
    var runningLights: Bool = true
    /// DAT_005914dc.
    var weaponEffects: Bool = true
    /// DAT_005914d7.
    var parallaxStarfield: Bool = true
    /// DAT_005914de.
    var ambientSounds: Bool = true
    /// DAT_005914e1 inverted.
    var checkForUpdates: Bool = false
    /// DAT_005914d6.
    var shareProcessorTime: Bool = true
    /// 0...8 (DAT_005914e2); labels STR# 136.
    var soundVolumeStep: Int = 5
    /// 0...6 (DAT_005914e4); labels STR# 139.
    var brightnessStep: Int = 3


    // Stays v1: the decoder fills fields an old blob lacks, keeping saved settings.
    static let storageKey = "com.novaswift.settings.v1"

    static func load() -> GameSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let s = try? JSONDecoder().decode(GameSettings.self, from: data) else {
            return GameSettings()
        }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    mutating func resetToDefaults() { self = GameSettings() }


    init() {}

    private struct RawKey: CodingKey {
        var stringValue: String
        init(_ s: String) { stringValue = s }
        init?(stringValue s: String) { stringValue = s }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GameSettings()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil ?? fallback
        }
        difficulty            = v(.difficulty, d.difficulty)
        systemAliveness       = v(.systemAliveness, d.systemAliveness)
        gameSpeed             = v(.gameSpeed, d.gameSpeed)
        autoTargetAfterFiring = v(.autoTargetAfterFiring, d.autoTargetAfterFiring)
        confirmLanding        = v(.confirmLanding, d.confirmLanding)
        autoLanding           = v(.autoLanding, d.autoLanding)
        tutorialHints         = v(.tutorialHints, d.tutorialHints)
        pauseOnFocusLoss      = v(.pauseOnFocusLoss, d.pauseOnFocusLoss)
        enhancements          = v(.enhancements, d.enhancements)
        controlScheme         = v(.controlScheme, d.controlScheme)
        invertTurn            = v(.invertTurn, d.invertTurn)
        tiltSensitivity       = v(.tiltSensitivity, d.tiltSensitivity)
        stickDeadzone         = v(.stickDeadzone, d.stickDeadzone)
        cursorSensitivity     = v(.cursorSensitivity, d.cursorSensitivity)
        hapticsEnabled        = v(.hapticsEnabled, d.hapticsEnabled)
        pauseOnActionWheel    = v(.pauseOnActionWheel, d.pauseOnActionWheel)
        mouseAiming           = v(.mouseAiming, d.mouseAiming)
        starfieldDensity      = v(.starfieldDensity, d.starfieldDensity)
        showFPS               = v(.showFPS, d.showFPS)
        smoothSprites         = v(.smoothSprites, d.smoothSprites)
        hdGraphics            = v(.hdGraphics, d.hdGraphics)
        hdDetail              = v(.hdDetail, d.hdDetail)
        hullPresentation      = v(.hullPresentation, d.hullPresentation)
        modelDetail           = v(.modelDetail, d.modelDetail)
        liveLighting          = v(.liveLighting, d.liveLighting)
        particleDensity       = v(.particleDensity, d.particleDensity)
        frameRateCap          = v(.frameRateCap, d.frameRateCap)
        engineGlow            = v(.engineGlow, d.engineGlow)
        ceHyperspaceLook      = v(.ceHyperspaceLook, d.ceHyperspaceLook)
        shipBarPosition       = v(.shipBarPosition, d.shipBarPosition)
        showPlanetLabels      = v(.showPlanetLabels, d.showPlanetLabels)
        cameraZoom            = v(.cameraZoom, d.cameraZoom)
        cameraView            = v(.cameraView, d.cameraView)
        chaseTilt             = v(.chaseTilt, d.chaseTilt)
        masterVolume          = v(.masterVolume, d.masterVolume)
        musicVolume           = v(.musicVolume, d.musicVolume)
        sfxVolume             = v(.sfxVolume, d.sfxVolume)
        uiVolume              = v(.uiVolume, d.uiVolume)
        musicEnabled          = v(.musicEnabled, d.musicEnabled)
        muteAll               = v(.muteAll, d.muteAll)
        fullscreenGalaxyMap   = v(.fullscreenGalaxyMap, d.fullscreenGalaxyMap)
        modernMainMenu        = v(.modernMainMenu, d.modernMainMenu)
        modernDialogs         = v(.modernDialogs, d.modernDialogs)
        modernHUD             = v(.modernHUD, d.modernHUD)
        sidebarPauseMenu      = v(.sidebarPauseMenu, d.sidebarPauseMenu)
        showMissionStorylineTags = v(.showMissionStorylineTags, d.showMissionStorylineTags)
        // Migration: blobs without `modernHUD` may carry the old `uiMode` preset.
        if !c.contains(.modernHUD),
           let legacy = try? decoder.container(keyedBy: RawKey.self),
           let raw = try? legacy.decodeIfPresent(String.self, forKey: RawKey("uiMode")),
           let preset = UIMode(rawValue: raw) {
            applyPreset(preset)
        }
        showRadar             = v(.showRadar, d.showRadar)
        hudOpacity            = v(.hudOpacity, d.hudOpacity)
        debugModeEnabled      = v(.debugModeEnabled, d.debugModeEnabled)
        uiDebugOverlay        = v(.uiDebugOverlay, d.uiDebugOverlay)
        iCloudSaves           = v(.iCloudSaves, d.iCloudSaves)
        iCloudGameData        = v(.iCloudGameData, d.iCloudGameData)
        largerHUD             = v(.largerHUD, d.largerHUD)
        highContrastHUD       = v(.highContrastHUD, d.highContrastHUD)
        colorblindMode        = v(.colorblindMode, d.colorblindMode)
        reduceFlashing        = v(.reduceFlashing, d.reduceFlashing)
        noHyperspaceEffects   = v(.noHyperspaceEffects, d.noHyperspaceEffects)
        uiScale               = v(.uiScale, d.uiScale)
        playMovies            = v(.playMovies, d.playMovies)
        introMusic            = v(.introMusic, d.introMusic)
        smokeTrails           = v(.smokeTrails, d.smokeTrails)
        shipAnimations        = v(.shipAnimations, d.shipAnimations)
        runningLights         = v(.runningLights, d.runningLights)
        weaponEffects         = v(.weaponEffects, d.weaponEffects)
        parallaxStarfield     = v(.parallaxStarfield, d.parallaxStarfield)
        ambientSounds         = v(.ambientSounds, d.ambientSounds)
        checkForUpdates       = v(.checkForUpdates, d.checkForUpdates)
        shareProcessorTime    = v(.shareProcessorTime, d.shareProcessorTime)
        soundVolumeStep       = v(.soundVolumeStep, d.soundVolumeStep)
        brightnessStep        = v(.brightnessStep, d.brightnessStep)
    }
}
