import SwiftUI

/// Defaults follow 0x004b4400 (UI-15).
struct KeyBindings: Codable, Equatable {
    private(set) var map: [GameAction: String]

    init(map: [GameAction: String] = KeyBindings.defaults) { self.map = map }

    /// 0x004b4400. Control-arrow chords are reserved by macOS, so turning while firing a secondary can switch Spaces;
    /// iOS/tvOS can't see bare Control and default it to Return. Alt squad-cycle is open question Q-UI-04.
    static let defaults: [GameAction: String] = {
        var m: [GameAction: String] = [
            .accelerate: "up", .decelerate: "down", .turnLeft: "left", .turnRight: "right",
            .afterburner: "z",
            .firePrimary: "space", .fireSecondary: "control",
            .selectSecondaryNext: "w", .selectSecondaryPrev: "opt+w", .clearSecondary: "s",
            .toggleCloak: "u", .recallFighters: "",
            .eject: "opt+x", .selfDestruct: "opt+-",
            .targetNext: "`", .targetPrevious: "~", .targetEscortNext: "opt+`",
            .nearestHostile: "r", .targetNearest: "opt+r",
            .clearTarget: "n", .clearShipTarget: "opt+n",
            .selectNav1: "1", .selectNav2: "2", .selectNav3: "3", .selectNav4: "4",
            .hailTarget: "y", .hailStellar: "opt+y", .land: "l", .galaxyMap: "m",
            .hyperspaceArm: "h", .hyperjump: "j", .board: "b", .autopilot: "a",
            .dismissMessage: "return", .playerInfo: "p", .missionInfo: "i",
            .openEscorts: "e",
            .commandEscortAggressive: "f", .commandEscortDefensive: "d", .commandEscortHold: "v",
            .commandEscortFormation: "c", .commandEscortReturnHangar: "opt+c",
            .commandEscortEvasive: "", .shipInfo: "", .pauseGame: "",
            .openMenu: "escape", .cycleHyperspaceLink: "\\",
            .routeMapZoomOut: "-", .routeMapZoomIn: "=",
            .cycleCameraView: "opt+o", .cameraZoomOut: "[", .cameraZoomIn: "]",
        ]
        #if !os(macOS)
        m[.fireSecondary] = "return"
        m[.dismissMessage] = ""
        #endif
        return m
    }()

    static let modernDefaults: [GameAction: String] = [
        .accelerate: "up", .decelerate: "down", .turnLeft: "left", .turnRight: "right",
        .afterburner: "shift",
        .firePrimary: "space", .fireSecondary: "return",
        .selectSecondaryPrev: "opt+w", .selectSecondaryNext: "w", .toggleCloak: "c",
        .recallFighters: "g", .eject: "opt+x",
        .targetNearest: "r", .targetNext: "tab", .nearestHostile: "t", .clearTarget: "u",
        .land: "l", .hyperjump: "j", .galaxyMap: "m", .autopilot: "a",
        .hailTarget: "y", .board: "b",
        .commandEscortAggressive: "f", .commandEscortDefensive: "d",
        .commandEscortEvasive: "x", .commandEscortHold: "v",
        .openEscorts: "e",
        .shipInfo: "i",
        .pauseGame: "p", .openMenu: "escape",
        .targetPrevious: "", .targetEscortNext: "", .clearShipTarget: "",
        .selectNav1: "1", .selectNav2: "2", .selectNav3: "3", .selectNav4: "4",
        .hyperspaceArm: "h", .dismissMessage: "", .playerInfo: "", .missionInfo: "",
        .clearSecondary: "s", .hailStellar: "opt+y", .selfDestruct: "opt+-",
        .commandEscortFormation: "", .commandEscortReturnHangar: "",
        .cycleCameraView: "opt+o", .cameraZoomOut: "[", .cameraZoomIn: "]",
    ]

    func token(for action: GameAction) -> String { map[action] ?? "" }

    func action(for token: String, continuousOnly: Bool = false) -> GameAction? {
        for (action, t) in map where t == token {
            if continuousOnly && !action.continuous { continue }
            return action
        }
        return nil
    }

    /// 0x0048b6d0: duplicates allowed while editing, refused at OK.
    mutating func assign(_ action: GameAction, to token: String) { map[action] = token }

    /// 0x00466c10.
    func firstConflict(in order: [GameAction]) -> GameAction? {
        var count: [String: Int] = [:]
        for a in order { let t = token(for: a); if !t.isEmpty { count[t, default: 0] += 1 } }
        return order.first { count[token(for: $0), default: 0] > 1 }
    }

    /// 0x00466810 skips the number keys 1-4, Caps Lock and F1-F5.
    static func isCapturable(_ token: String) -> Bool {
        if ["1", "2", "3", "4", "capslock"].contains(token) { return false }
        // AppKit function-key characters.
        if let scalar = token.unicodeScalars.first, token.unicodeScalars.count == 1,
           (0xF704...0xF708).contains(scalar.value) { return false }
        return true
    }

    mutating func rebind(_ action: GameAction, to token: String) {
        for (a, t) in map where t == token && a != action { map[a] = "" }
        map[action] = token
    }

    mutating func resetToDefaults(modern: Bool = false) {
        map = modern ? KeyBindings.modernDefaults : KeyBindings.defaults
    }


    static let storageKey = "com.novaswift.keybindings.v1"

    /// Pre-existing installs keep their old layout; later actions take a default only if the key is free.
    static func load() -> KeyBindings {
        let defaults = UserDefaults.standard
        let stored = defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        guard let stored else {
            guard defaults.data(forKey: GameSettings.storageKey) != nil else {
                // Save now so a later launch doesn't treat this as a pre-existing install.
                let fresh = KeyBindings()
                fresh.save()
                UserDefaults.standard.set(true, forKey: cameraChordMigratedKey)
                return fresh
            }
            let pinned = KeyBindings(map: modernDefaults)
            pinned.save()
            UserDefaults.standard.set(true, forKey: cameraChordMigratedKey)
            return pinned
        }
        var m: [GameAction: String] = [:]
        for (k, v) in stored { if let a = GameAction(rawValue: k) { m[a] = v } }
        let base = stored["playerInfo"] == nil ? modernDefaults : KeyBindings.defaults
        let used = Set(m.values.filter { !$0.isEmpty })
        for action in GameAction.allCases where m[action] == nil {
            let token = base[action] ?? ""
            m[action] = used.contains(token) ? "" : token
        }
        migrateCameraViewChord(&m)
        return KeyBindings(map: m)
    }

    /// Moves only the factory O binding to Option+O, once.
    private static let cameraChordMigratedKey = "com.novaswift.keybindings.cameraChord.v1"

    private static func migrateCameraViewChord(_ map: inout [GameAction: String]) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: cameraChordMigratedKey) else { return }
        defaults.set(true, forKey: cameraChordMigratedKey)
        guard map[.cycleCameraView] == "o" else { return }
        let taken = map.values.contains("opt+o")
        map[.cycleCameraView] = taken ? "" : "opt+o"
        KeyBindings(map: map).save()
    }

    func save() {
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

/// Tokens: bare key, "opt+key", or bare modifier. Bare modifiers come only from `ModifierFlagsBridge` (macOS).
enum KeyToken {
    static func from(_ press: KeyPress) -> String {
        let base = baseToken(press)
        guard !base.isEmpty else { return "" }
        // Shift is already folded into the character.
        if press.modifiers.contains(.option) { return "opt+\(base)" }
        return base
    }

    /// Not `press.characters`: Option+W composes to "∑".
    private static func baseToken(_ press: KeyPress) -> String {
        switch press.key {
        case .leftArrow: return "left"
        case .rightArrow: return "right"
        case .upArrow: return "up"
        case .downArrow: return "down"
        case .space: return "space"
        case .return: return "return"
        case .tab: return "tab"
        case .escape: return "escape"
        case .delete: return "delete"
        default:
            guard !press.characters.isEmpty else { return "" }
            return String(press.key.character).lowercased()
        }
    }

    static func label(_ token: String) -> String {
        if let range = token.range(of: "+") {
            let mod = String(token[token.startIndex..<range.lowerBound])
            let base = String(token[range.upperBound...])
            return modLabel(mod) + baseLabel(base)
        }
        switch token {
        case "control": return "⌃"
        case "option": return "⌥"
        case "command": return "⌘"
        default: return baseLabel(token)
        }
    }

    private static func modLabel(_ mod: String) -> String {
        switch mod {
        case "opt": return "⌥"
        case "ctrl": return "⌃"
        case "cmd": return "⌘"
        default: return ""
        }
    }

    private static func baseLabel(_ token: String) -> String {
        switch token {
        case "": return "—"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        case "space": return "Space"
        case "return": return "Return"
        case "tab": return "Tab"
        case "escape": return "Esc"
        case "shift": return "Shift"
        case "delete": return "Delete"
        default: return token.uppercased()
        }
    }
}
