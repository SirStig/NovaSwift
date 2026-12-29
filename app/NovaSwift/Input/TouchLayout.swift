import SwiftUI
import NovaSwiftEngine

/// Edge-anchored so layouts survive rotation and device changes.
enum TouchCorner: String, Codable, CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var isTrailing: Bool { self == .topTrailing || self == .bottomTrailing }
    var isBottom: Bool { self == .bottomLeading || self == .bottomTrailing }

    var alignment: Alignment {
        switch self {
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }

    var unitPoint: UnitPoint {
        switch self {
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }

    var mirrored: TouchCorner {
        switch self {
        case .topLeading: return .topTrailing
        case .topTrailing: return .topLeading
        case .bottomLeading: return .bottomTrailing
        case .bottomTrailing: return .bottomLeading
        }
    }
}

enum TouchHoldEffect: String, Codable, CaseIterable, Identifiable {
    case turnLeft, turnRight, thrust, reverse, afterburner, firePrimary, fireSecondary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .turnLeft: return "Turn Left"
        case .turnRight: return "Turn Right"
        case .thrust: return "Thrust"
        case .reverse: return "Reverse"
        case .afterburner: return "Afterburner"
        case .firePrimary: return "Fire Primary"
        case .fireSecondary: return "Fire Secondary"
        }
    }

    var caption: String {
        switch self {
        case .afterburner: return "Afterburn"
        case .firePrimary: return "Fire"
        case .fireSecondary: return "Fire 2nd"
        default: return title
        }
    }

    var icon: String {
        switch self {
        case .turnLeft: return "arrowtriangle.left.fill"
        case .turnRight: return "arrowtriangle.right.fill"
        case .thrust: return "chevron.up.2"
        case .reverse: return "chevron.down.2"
        case .afterburner: return "flame.fill"
        case .firePrimary: return "bolt.fill"
        case .fireSecondary: return "burst.fill"
        }
    }

    var accent: Bool {
        switch self {
        case .afterburner, .firePrimary, .fireSecondary: return true
        default: return false
        }
    }

    func apply(to intent: inout ControlIntent, down: Bool) {
        switch self {
        case .turnLeft: intent.turnLeft = down
        case .turnRight: intent.turnRight = down
        case .thrust: intent.thrust = down
        case .reverse: intent.reverse = down
        case .afterburner: intent.afterburner = down
        case .firePrimary: intent.firePrimary = down
        case .fireSecondary: intent.fireSecondary = down
        }
    }
}

extension GameAction {
    var touchIcon: String {
        switch self {
        case .targetNearest: return "scope"
        case .targetNext, .targetPrevious, .targetEscortNext: return "arrow.triangle.2.circlepath"
        case .nearestHostile: return "exclamationmark.triangle.fill"
        case .clearTarget, .clearShipTarget: return "xmark.circle"
        case .hailTarget, .hailStellar: return "antenna.radiowaves.left.and.right"
        case .openEscorts: return "person.3.fill"
        case .board: return "shippingbox.fill"
        case .toggleCloak: return "eye.slash"
        case .recallFighters, .commandEscortReturnHangar: return "airplane.arrival"
        case .eject: return "lifepreserver"
        case .galaxyMap: return "map.fill"
        case .hyperjump, .hyperspaceArm, .cycleHyperspaceLink: return "bolt.horizontal.circle.fill"
        case .land: return "arrow.down.to.line"
        case .selectSecondaryPrev, .selectSecondaryNext, .clearSecondary: return "arrow.triangle.2.circlepath"
        case .missionInfo: return "list.bullet.clipboard"
        case .playerInfo, .shipInfo: return "person.crop.circle"
        case .autopilot: return "location.fill"
        case .pauseGame: return "pause.fill"
        case .openMenu: return "line.3.horizontal"
        case .cycleCameraView: return "camera.fill"
        case .cameraZoomIn: return "plus.magnifyingglass"
        case .cameraZoomOut: return "minus.magnifyingglass"
        default: return "circle.grid.2x2.fill"
        }
    }

    static var touchTapActions: [GameAction] { allCases.filter { !$0.continuous } }
}

struct TouchControl: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case hold
        case tap
        case weaponChip
        case actionsToggle
    }

    enum Cap: String, Codable {
        case big, small, toggle
        var base: CGFloat {
            switch self {
            case .big: return 52
            case .small: return 36
            case .toggle: return 40
            }
        }
        var glyphScale: CGFloat { self == .toggle ? 0.42 : 0.4 }
    }

    var id: String
    var kind: Kind
    var effect: TouchHoldEffect?
    var action: GameAction?
    var icon: String
    var caption: String
    var accent: Bool
    var cap: Cap
    var anchor: TouchCorner
    /// In scaled metric units (`TouchLayout.unit`).
    var x: Double
    var y: Double
    var size: Double = 1
    var hidden = false
    var isCustom = false

    static let sizeRange: ClosedRange<Double> = 0.6...1.6

    static let hitPad: CGFloat = 0.12

    func capSize(unit u: CGFloat) -> CGFloat { cap.base * CGFloat(size) * u }

    func boxSize(unit u: CGFloat) -> CGSize {
        switch kind {
        case .weaponChip:
            return CGSize(width: 140 * CGFloat(size) * u, height: 26 * CGFloat(size) * u)
        default:
            let d = capSize(unit: u) * (1 + 2 * Self.hitPad)
            return CGSize(width: d, height: d)
        }
    }

    func frame(in area: CGSize, unit u: CGFloat) -> CGRect {
        let b = boxSize(unit: u)
        let px = CGFloat(x) * u, py = CGFloat(y) * u
        let ox = anchor.isTrailing ? area.width - px - b.width : px
        let oy = anchor.isBottom ? area.height - py - b.height : py
        return CGRect(x: ox, y: oy, width: b.width, height: b.height)
    }

    mutating func place(_ rect: CGRect, in area: CGSize, unit u: CGFloat, reanchor: Bool) {
        var corner = anchor
        if reanchor {
            let trailing = rect.midX > area.width / 2
            let bottom = rect.midY > area.height / 2
            switch (bottom, trailing) {
            case (false, false): corner = .topLeading
            case (false, true): corner = .topTrailing
            case (true, false): corner = .bottomLeading
            case (true, true): corner = .bottomTrailing
            }
        }
        let px = corner.isTrailing ? area.width - rect.maxX : rect.minX
        let py = corner.isBottom ? area.height - rect.maxY : rect.minY
        anchor = corner
        x = Double(px / u)
        y = Double(py / u)
    }

    mutating func setAction(_ a: GameAction) {
        action = a
        icon = a.touchIcon
        caption = a.title
    }

    mutating func setEffect(_ e: TouchHoldEffect) {
        effect = e
        icon = e.icon
        caption = e.caption
        accent = e.accent
    }
}

struct TouchLayout: Codable, Equatable {
    var scale: Double = 1
    var opacity: Double = 1
    var controls: [TouchControl]

    static let scaleRange: ClosedRange<Double> = 0.7...1.4
    static let opacityRange: ClosedRange<Double> = 0.3...1.0

    static let storageKey = "com.novaswift.touchlayout.v1"

    static func load() -> TouchLayout {
        UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(TouchLayout.self, from: $0) }
            .map { $0.addingReverseIfMissing() }
            ?? .default
    }

    /// Layouts saved before the Reverse button existed; inertialess hulls can't stop without it.
    func addingReverseIfMissing() -> TouchLayout {
        guard !controls.contains(where: { $0.id == "reverse" || ($0.effect == .reverse && !$0.hidden) }),
              var button = Self.stockControls.first(where: { $0.id == "reverse" }) else { return self }
        if let thrust = controls.first(where: { $0.effect == .thrust }), !thrust.anchor.isTrailing {
            button.anchor = button.anchor.mirrored
        }
        let area = CGSize(width: 1000, height: 1000)
        let taken = controls.filter { !$0.hidden && $0.anchor == button.anchor }.map { $0.frame(in: area, unit: 1) }
        let step = Double(button.boxSize(unit: 1).height) + 4
        let spots = (0..<4).flatMap { row in
            [0, -1, 1].map { (x: button.x + Double($0) * 46, y: button.y + Double(row) * step) }
        }
        if let spot = spots.first(where: { spot in
            var c = button
            (c.x, c.y) = spot
            let frame = c.frame(in: area, unit: 1)
            return !taken.contains { $0.intersects(frame) }
        }) {
            (button.x, button.y) = spot
        }
        var out = self
        out.controls.append(button)
        return out
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func unit(metric s: CGFloat) -> CGFloat { s * CGFloat(scale) }

    var actionsToggle: TouchControl? { controls.first { $0.kind == .actionsToggle } }

    func index(of id: String) -> Int? { controls.firstIndex { $0.id == id } }

    static func customTap(_ action: GameAction) -> TouchControl {
        TouchControl(id: "custom-" + UUID().uuidString, kind: .tap, effect: nil, action: action,
                     icon: action.touchIcon, caption: action.title, accent: true, cap: .small,
                     anchor: .topTrailing, x: 12, y: 80, isCustom: true)
    }


    enum Preset: String, CaseIterable, Identifiable {
        case standard = "Default", leftHanded = "Left-handed", minimal = "Minimal"
        var id: String { rawValue }
        var controls: [TouchControl] {
            switch self {
            case .standard: return TouchLayout.stockControls
            case .leftHanded: return TouchLayout.mirroredBottom(TouchLayout.stockControls)
            case .minimal: return TouchLayout.minimalControls
            }
        }
    }

    static let `default` = TouchLayout(controls: stockControls)
    static let leftHanded = TouchLayout(controls: Preset.leftHanded.controls)
    static let minimal = TouchLayout(controls: Preset.minimal.controls)

    func matches(_ preset: Preset) -> Bool { controls == preset.controls }

    mutating func apply(_ preset: Preset) { controls = preset.controls }

    /// Units of `s`; hit box = 1.24 × cap.
    static let stockControls: [TouchControl] = {
        func hold(_ id: String, _ e: TouchHoldEffect, _ cap: TouchControl.Cap, _ a: TouchCorner,
                  _ x: Double, _ y: Double) -> TouchControl {
            TouchControl(id: id, kind: .hold, effect: e, action: nil, icon: e.icon, caption: e.caption,
                         accent: e.accent, cap: cap, anchor: a, x: x, y: y)
        }
        func tap(_ id: String, _ act: GameAction, _ icon: String, _ caption: String, accent: Bool,
                 _ cap: TouchControl.Cap, _ a: TouchCorner, _ x: Double, _ y: Double) -> TouchControl {
            TouchControl(id: id, kind: .tap, effect: nil, action: act, icon: icon, caption: caption,
                         accent: accent, cap: cap, anchor: a, x: x, y: y)
        }
        return [
            hold("turnLeft", .turnLeft, .big, .bottomLeading, 12, 16),
            hold("turnRight", .turnRight, .big, .bottomLeading, 84.48, 16),
            hold("thrust", .thrust, .big, .bottomTrailing, 12, 16),
            hold("fire", .firePrimary, .big, .bottomTrailing, 84.48, 16),
            hold("fire2", .fireSecondary, .small, .bottomTrailing, 12, 88.48),
            hold("afterburn", .afterburner, .small, .bottomTrailing, 62.24, 88.48),
            tap("next", .targetNext, "arrow.triangle.2.circlepath", "Next", accent: false,
                .small, .bottomTrailing, 112.48, 88.48),
            tap("target", .targetNearest, "scope", "Target", accent: true,
                .small, .bottomTrailing, 162.72, 88.48),
            TouchControl(id: "weapon", kind: .weaponChip, effect: nil, action: nil,
                         icon: "arrow.triangle.2.circlepath", caption: "Weapon", accent: true,
                         cap: .small, anchor: .bottomTrailing, x: 12, y: 141.12),
            TouchControl(id: "actions", kind: .actionsToggle, effect: nil, action: nil,
                         icon: "square.grid.2x2.fill", caption: "Actions", accent: true,
                         cap: .toggle, anchor: .topTrailing, x: 12, y: 12),
            tap("jump", .hyperjump, "bolt.horizontal.circle.fill", "Jump", accent: true,
                .toggle, .topTrailing, 69.6, 12),
            tap("map", .galaxyMap, "map.fill", "Map", accent: true,
                .toggle, .topTrailing, 127.2, 12),
            hold("reverse", .reverse, .small, .bottomTrailing, 156.96, 25.92),
        ]
    }()

    /// Top-right row stays: top-left is the pause menu.
    private static func mirroredBottom(_ list: [TouchControl]) -> [TouchControl] {
        list.map { c in
            var c = c
            if c.anchor.isBottom { c.anchor = c.anchor.mirrored }
            return c
        }
    }

    private static let minimalControls: [TouchControl] = {
        let keep: Set<String> = ["turnLeft", "turnRight", "thrust", "reverse", "fire", "actions"]
        return stockControls.map { c in
            var c = c
            c.hidden = !keep.contains(c.id)
            return c
        }
    }()
}
