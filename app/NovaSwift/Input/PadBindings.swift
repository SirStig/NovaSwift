import Foundation
import GameController

/// Raw values are persisted. Sticks are not bindable.
enum PadButton: String, CaseIterable, Codable, Identifiable {
    case buttonA, buttonB, buttonX, buttonY
    case leftShoulder, rightShoulder
    case leftTrigger, rightTrigger
    case leftThumbstickButton, rightThumbstickButton
    case dpadUp, dpadDown, dpadLeft, dpadRight
    case buttonMenu, buttonOptions

    var id: String { rawValue }

    var genericLabel: String {
        switch self {
        case .buttonA: return "A"
        case .buttonB: return "B"
        case .buttonX: return "X"
        case .buttonY: return "Y"
        case .leftShoulder: return "LB"
        case .rightShoulder: return "RB"
        case .leftTrigger: return "LT"
        case .rightTrigger: return "RT"
        case .leftThumbstickButton: return "L3"
        case .rightThumbstickButton: return "R3"
        case .dpadUp: return "D-Pad ↑"
        case .dpadDown: return "D-Pad ↓"
        case .dpadLeft: return "D-Pad ←"
        case .dpadRight: return "D-Pad →"
        case .buttonMenu: return "Menu"
        case .buttonOptions: return "Options"
        }
    }

    func element(on pad: GCExtendedGamepad) -> GCControllerElement? {
        switch self {
        case .buttonA: return pad.buttonA
        case .buttonB: return pad.buttonB
        case .buttonX: return pad.buttonX
        case .buttonY: return pad.buttonY
        case .leftShoulder: return pad.leftShoulder
        case .rightShoulder: return pad.rightShoulder
        case .leftTrigger: return pad.leftTrigger
        case .rightTrigger: return pad.rightTrigger
        case .leftThumbstickButton: return pad.leftThumbstickButton
        case .rightThumbstickButton: return pad.rightThumbstickButton
        case .dpadUp: return pad.dpad.up
        case .dpadDown: return pad.dpad.down
        case .dpadLeft: return pad.dpad.left
        case .dpadRight: return pad.dpad.right
        case .buttonMenu: return pad.buttonMenu
        case .buttonOptions: return pad.buttonOptions
        }
    }

    func displayName(on pad: GCExtendedGamepad?) -> String {
        guard let pad, let element = element(on: pad) else { return genericLabel }
        return element.localizedName ?? genericLabel
    }

    func symbolName(on pad: GCExtendedGamepad?) -> String? {
        guard let pad, let element = element(on: pad) else { return nil }
        return element.sfSymbolsName
    }

    func isPressed(on pad: GCExtendedGamepad) -> Bool {
        switch self {
        case .leftTrigger: return pad.leftTrigger.value > 0.1
        case .rightTrigger: return pad.rightTrigger.value > 0.1
        default: return (element(on: pad) as? GCControllerButtonInput)?.isPressed ?? false
        }
    }

    /// The d-pad reports as one element; resolve the held direction.
    static func match(_ element: GCControllerElement, on pad: GCExtendedGamepad) -> PadButton? {
        if element === pad.dpad || element === pad.dpad.up || element === pad.dpad.down
            || element === pad.dpad.left || element === pad.dpad.right {
            if pad.dpad.up.isPressed { return .dpadUp }
            if pad.dpad.down.isPressed { return .dpadDown }
            if pad.dpad.left.isPressed { return .dpadLeft }
            if pad.dpad.right.isPressed { return .dpadRight }
            return nil
        }
        for button in PadButton.allCases where button.element(on: pad) === element {
            return button.isPressed(on: pad) ? button : nil
        }
        return nil
    }
}

struct PadBindings: Codable, Equatable {
    private(set) var map: [GameAction: PadButton]

    init(map: [GameAction: PadButton] = PadBindings.defaults) { self.map = map }

    static let defaults: [GameAction: PadButton] = [
        .accelerate: .rightTrigger, .decelerate: .leftTrigger,
        .afterburner: .leftThumbstickButton,
        .firePrimary: .buttonA, .fireSecondary: .buttonB,
        .selectSecondaryPrev: .leftShoulder, .selectSecondaryNext: .rightShoulder,
        .targetNext: .buttonX, .nearestHostile: .buttonY,
        .clearTarget: .rightThumbstickButton,
        .hyperjump: .dpadUp, .land: .dpadDown,
        .hailTarget: .dpadLeft, .board: .dpadRight,
        .openMenu: .buttonMenu, .galaxyMap: .buttonOptions,
    ]

    func button(for action: GameAction) -> PadButton? { map[action] }

    func action(for button: PadButton) -> GameAction? {
        map.first(where: { $0.value == button })?.key
    }

    mutating func rebind(_ action: GameAction, to button: PadButton) {
        for (a, b) in map where b == button && a != action { map[a] = nil }
        map[action] = button
    }

    mutating func unbind(_ action: GameAction) { map[action] = nil }

    mutating func resetToDefaults() { map = PadBindings.defaults }


    static let storageKey = "com.novaswift.padbindings.v1"

    static func load() -> PadBindings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return PadBindings()
        }
        // Replaces defaults wholesale so unbound actions stay unbound.
        var m: [GameAction: PadButton] = [:]
        for (k, v) in decoded {
            if let a = GameAction(rawValue: k), let b = PadButton(rawValue: v) { m[a] = b }
        }
        return PadBindings(map: m)
    }

    func save() {
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value.rawValue) })
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}
