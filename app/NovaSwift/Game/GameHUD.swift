import SwiftUI
import NovaSwiftEngine

@MainActor
final class GameHUDModel: ObservableObject {
    @Published var shipName = ""
    @Published var speed = 0
    @Published var maxSpeed = 1
    @Published var shield = 1.0     // 0…1
    @Published var armor = 1.0      // 0…1
    @Published var fuel = 1.0       // 0…1
    @Published var jumps = 0        // whole hyperjumps of fuel remaining
    @Published var maxFuel = 0.0
    @Published var ionization = 0.0
    @Published var ionized = false
    @Published var thrusting = false
    @Published var afterburning = false
    @Published var headingDegrees = 0.0
    @Published var controllerConnected = false
    @Published var systemName = ""
    @Published var weaponName = ""      // selected secondary weapon (empty = none fitted/selected)
    @Published var weaponAmmo = -1      // rounds left; -1 = unlimited / n/a
    /// `weaponName` can be empty between cycles, so it doesn't imply this.
    @Published var hasSecondary = false
    @Published var hasCloak = false
    @Published var cloakEngaged = false
    @Published var hasFighterBays = false
    @Published var canEject = false
    @Published var hasEscorts = false
    /// Lingers a few seconds past the last attack run (`GameScene.updateHUD`).
    @Published var underAttack = false
    @Published var cargoUsed = 0
    @Published var cargoCapacity = 0
    @Published var credits = 0
    @Published var cargoByCommodity: [(name: String, tons: Int)] = []
    /// 0x004612c0: the one mission cargo's name, else the one junk's, else "Multiple"; empty for none.
    @Published var cargoSpecial = ""
    @Published var landPrompt = ""
    @Published var landName = ""
    @Published var landReady = false   // in range AND slow enough to set down now
    @Published var message: HUDMessage?
    /// `{G …}` conditionals and `<PSN>` wildcards, applied to every posted line.
    var expandText: ((String) -> String)?
    /// `ppat` 128-137 by id. Static tiles 128 + rand(10) over the scope (0x0045d600); a missing id draws nothing.
    var radarPatterns: [Int: CGImage] = [:]

    /// Seconds; counts raw sim calls and freezes while paused (0x0047e2d0, UI-11).
    private var messageTimeLeft: Double = 0

    /// `rawCalls`: duration in original sim calls (0xf0 ≈ 5 s). Empty text clears the line.
    func post(_ text: String, rawCalls: Int = 0xf0) {
        guard !text.isEmpty else { dismissMessage(); return }
        let msg = HUDMessage(text: expandText?(text) ?? text)
        withAnimation(.easeOut(duration: 0.2)) { message = msg }
        messageTimeLeft = Double(rawCalls) * OriginalClock.rawCallSeconds
    }

    /// The original's taunts and quotes never interrupt another message.
    func postIfIdle(_ text: String, rawCalls: Int) {
        guard message == nil else { return }
        post(text, rawCalls: rawCalls)
    }

    var isMessageIdle: Bool { message == nil }

    func dismissMessage() {
        guard message != nil else { return }
        withAnimation(.easeIn(duration: 0.2)) { message = nil }
    }

    /// FL-23: cannot-jump overlays clear once a jump engages.
    func dismissMessage(ifAnyOf texts: [String]) {
        guard let current = message?.text, texts.contains(current) else { return }
        dismissMessage()
    }

    func tickMessage(dt: Double) {
        guard message != nil else { return }
        messageTimeLeft -= dt
        if messageTimeLeft <= 0 { withAnimation(.easeIn(duration: 0.6)) { message = nil } }
    }
    @Published var targetName = ""
    @Published var targetShipTypeID: Int?
    @Published var targetShield = 1.0   // 0…1
    @Published var targetArmor = 1.0    // 0…1
    @Published var targetHostile = false
    @Published var targetDisabled = false
    @Published var targetGovtLabel = ""
    @Published var targetSubtitle = ""
    @Published var targetHidesShieldArmorLine = false
    @Published var targetCargo: [(name: String, tons: Int)] = []
    @Published var navTargetName = ""
    @Published var navTargetLandable = false
    /// Hyperspace destination (`ïntf.NavArea`), unlike `navTargetName`.
    @Published var navCourseSystemName = ""
    @Published var navCourseJumps = 0

    // Target and nav panel text (0x0045f530 / 0x0045e400, UI-10), from STR# 2002.
    @Published var targetStatusLabel = ""
    @Published var targetStatusValue = ""
    @Published var targetCode = ""
    /// STR# 2002 #349.
    @Published var noTargetText = "No Target"
    @Published var navTitle = ""
    @Published var navName = ""
    @Published var navNameDim = false
    /// Next hop, not the final destination; "Unexplored System" below discovery level 1.
    @Published var navNextHopName = ""
    @Published var navJumpArmed = false
    @Published var navHyperspaceMode = false
    @Published var escortPanel: EscortPanelDisplay?
    @Published var canJumpNow = true
    /// Without an IFF (oütf ModType 14) the authentic radar uses the `ïntf` bright/dim scheme.
    @Published var hasIFF = false
    /// sÿst.Interference (OS-05).
    @Published var radarStatic = false
    /// 0x0045d600: degrees clockwise from screen-up toward the system origin; shown beyond √7,000,000 px in a system with stellars, not jumping.
    @Published var radarHomeBearing: Double?
    @Published var blips: [RadarContact] = []
    @Published var planetBlips: [RadarContact] = []
}

/// 0x0049e430. STR# 2002: title #133, All #144, groups #140-143, orders #145-149. Empty groups greyed, fade 0…32.
struct EscortPanelDisplay: Equatable {
    struct Row: Equatable {
        var label: String
        var order: String
        var enabled: Bool
        var selected: Bool
    }
    var title: String
    var rows: [Row]
    var level: Int
}

struct HUDMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

enum RadarRelationship {
    case hostile, neutral, friendlyOrOwned, disabled

    var color: Color {
        switch self {
        case .hostile: return Color(red: 0.95, green: 0.3, blue: 0.25)      // red
        // EV Nova's IFF colour code: neutral is blue.
        case .neutral: return Color(red: 0.35, green: 0.6, blue: 1.0)       // blue
        case .friendlyOrOwned: return Color(red: 0.4, green: 0.9, blue: 0.4) // green
        case .disabled: return Color(white: 0.4)
        }
    }
}

struct RadarContact {
    var x: CGFloat
    var y: CGFloat
    var relationship: RadarRelationship
    var playerColor: Color? = nil
    var playerName: String? = nil
    var isTarget: Bool = false
    var worldRadius: CGFloat = 0
    /// Ship of 100 t+ seen through a density scanner: 3×3 box (0x0045d600, OS-05).
    var large: Bool = false
    /// 0x00465f00 ships, 0x00466030 stellars; set only while an IFF is owned.
    var iffColor: Color? = nil
}

func radarPlanetBlipDiameter(worldRadius: CGFloat) -> CGFloat {
    guard worldRadius > 0 else { return 3.5 }
    return min(5.5, max(3, 2.5 + worldRadius * 0.045))
}

struct RadarPlayerArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))                // nose
        p.addLine(to: CGPoint(x: rect.minX + w * 0.88, y: rect.minY + h * 0.92))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY + h * 0.68)) // tail notch
        p.addLine(to: CGPoint(x: rect.minX + w * 0.12, y: rect.minY + h * 0.92))
        p.closeSubpath()
        return p
    }
}

struct GameHUDView: View {
    @ObservedObject var model: GameHUDModel
    var showRadar: Bool = true
    var largerHUD: Bool = false
    var highContrast: Bool = false

    private let amber = Color(red: 1.0, green: 0.7, blue: 0.28)
    private let sidebarW: CGFloat = Self.baseSidebarWidth

    private static let baseSidebarWidth: CGFloat = 196

    /// Modern mode reserves no sidebar, so other right-edge UI must inset by this.
    static func reservedRightWidth(largerHUD: Bool, viewportHeight: CGFloat) -> CGFloat {
        baseSidebarWidth * scale(largerHUD: largerHUD, viewportHeight: viewportHeight) + 12
    }

    /// The full stack is ~540 pt tall, so it shrinks as one piece on landscape phones.
    static func scale(largerHUD: Bool, viewportHeight: CGFloat) -> CGFloat {
        let fit = viewportHeight > 0 ? min(1, max(0.72, viewportHeight / 540)) : 1
        return fit * (largerHUD ? 1.28 : 1)
    }

    private var panel: Color { Color.black.opacity(highContrast ? 0.75 : 0.42) }
    private var edge: Color { .white.opacity(highContrast ? 0.4 : 0.12) }

    var body: some View {
        GeometryReader { geo in
            stack(scale: Self.scale(largerHUD: largerHUD, viewportHeight: geo.size.height))
        }
        .allowsHitTesting(false)
    }

    private func stack(scale: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 7) {
                systemPanel
                if showRadar { radarPanel }
                statusPanel
                navPanel
                targetPanel
            }
            .frame(width: sidebarW)
            .scaleEffect(scale, anchor: .topTrailing)
            .padding(.top, 12).padding(.trailing, 12)
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.white)
    }

    private func box<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content()
            .frame(width: sidebarW, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(edge))
    }

    private var systemPanel: some View {
        box {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.shipName.isEmpty ? "SHIP" : model.shipName.uppercased())
                    .font(.system(.footnote, design: .monospaced).weight(.bold))
                    .foregroundStyle(amber).lineLimit(1).minimumScaleFactor(0.6)
                if !model.systemName.isEmpty {
                    infoRow("location.fill", model.systemName)
                }
                infoRow("dollarsign.circle", model.credits.creditsAbbreviated)
                if model.cargoCapacity > 0 {
                    infoRow("shippingbox", "\(model.cargoUsed) / \(model.cargoCapacity) t")
                }
            }
        }
    }

    private func infoRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 12)
            Text(text).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.9))
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
    }

    private var radarPanel: some View {
        box { radar.frame(maxWidth: .infinity) }
    }

    private var statusPanel: some View {
        box {
            VStack(alignment: .leading, spacing: 6) {
                bar("SHIELD", model.shield, Color.cyan)
                bar("ARMOR", model.armor, amber)
                bar(model.jumps > 0 ? "FUEL · \(model.jumps) JUMP\(model.jumps == 1 ? "" : "S")" : "FUEL",
                    model.fuel, Color.green)
                if model.ionization > 0.001 {
                    bar(model.ionized ? "ION · IONIZED" : "ION",
                        model.ionization, Color(red: 0.6, green: 0.4, blue: 1.0))
                }
                HStack(spacing: 8) {
                    Label("\(model.speed)", systemImage: "gauge.with.dots.needle.67percent")
                    Text("\(Int(model.headingDegrees))°")
                    Spacer(minLength: 0)
                    if model.afterburning {
                        Image(systemName: "flame.circle.fill").foregroundStyle(.orange)
                    } else if model.thrusting {
                        Image(systemName: "flame.fill").foregroundStyle(amber)
                    }
                    if model.controllerConnected {
                        Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                if !model.weaponName.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "scope").font(.system(size: 9))
                        Text(model.weaponAmmo >= 0 ? "\(model.weaponName) ×\(model.weaponAmmo)" : model.weaponName)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(.cyan)
                }
            }
        }
    }

    @ViewBuilder
    private var navPanel: some View {
        if !model.navCourseSystemName.isEmpty {
            box {
                VStack(alignment: .leading, spacing: 2) {
                    sectionLabel("COURSE")
                    Text(model.navCourseSystemName.uppercased())
                        .font(.system(size: 11, design: .monospaced).weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(model.canJumpNow ? Color.primary : Color.secondary)
                    Text("\(model.navCourseJumps) JUMP\(model.navCourseJumps == 1 ? "" : "S")")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
        } else if !model.navTargetName.isEmpty {
            box {
                VStack(alignment: .leading, spacing: 2) {
                    sectionLabel("DESTINATION")
                    Text(model.navTargetName.uppercased())
                        .font(.system(size: 11, design: .monospaced).weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(model.navTargetLandable ? "Landable" : "No clearance")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var targetPanel: some View {
        if !model.targetName.isEmpty {
            box {
                VStack(alignment: .leading, spacing: 5) {
                    sectionLabel("TARGET")
                    Text(model.targetName.uppercased())
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(model.targetHostile ? Color(red: 0.95, green: 0.35, blue: 0.3) : .white)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if !model.targetGovtLabel.isEmpty {
                        Text(model.targetGovtLabel)
                            .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    if model.targetDisabled {
                        Text("DISABLED")
                            .font(.system(size: 9, design: .monospaced).weight(.bold))
                            .foregroundStyle(Color(white: 0.6))
                    } else if model.targetHostile {
                        Text("HOSTILE")
                            .font(.system(size: 9, design: .monospaced).weight(.bold))
                            .foregroundStyle(Color(red: 0.95, green: 0.35, blue: 0.3))
                    }
                    if !model.targetHidesShieldArmorLine {
                        bar("SHIELD", model.targetShield, Color.cyan)
                        bar("ARMOR", model.targetArmor, amber)
                    }
                    if !model.targetCargo.isEmpty {
                        sectionLabel("CARGO")
                        ForEach(model.targetCargo, id: \.name) { row in
                            Text("\(row.tons)t \(row.name)")
                                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 8, design: .monospaced).weight(.bold))
            .foregroundStyle(.secondary).tracking(1)
    }

    private func bar(_ label: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(color)
                        .frame(width: max(2, geo.size.width * max(0, min(1, value))))
                }
            }
            .frame(height: 7)
        }
    }

    private var radar: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.3))
            Circle().strokeBorder(amber.opacity(0.5), lineWidth: 1)
            Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1).scaleEffect(0.6)
            TimelineView(.periodic(from: .now, by: 0.35)) { timeline in
                let blinkOn = Int(timeline.date.timeIntervalSinceReferenceDate / 0.35) % 2 == 0
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = min(size.width, size.height) / 2 - 5
                    for b in model.planetBlips {
                        let d = radarPlanetBlipDiameter(worldRadius: b.worldRadius)
                        let rect = CGRect(x: c.x + b.x * r - d / 2, y: c.y + b.y * r - d / 2, width: d, height: d)
                        ctx.fill(Path(ellipseIn: rect), with: .color(b.relationship.color))
                        if b.isTarget && blinkOn {
                            let ring = rect.insetBy(dx: -3, dy: -3)
                            ctx.stroke(Path(ellipseIn: ring), with: .color(.white), lineWidth: 1.4)
                        }
                    }
                    for b in model.blips {
                        if let pc = b.playerColor {
                            let rect = CGRect(x: c.x + b.x * r - 2.5, y: c.y + b.y * r - 2.5, width: 5, height: 5)
                            ctx.fill(Path(ellipseIn: rect), with: .color(pc))
                            if let name = b.playerName {
                                ctx.draw(Text(name).font(.system(size: 7, weight: .bold)).foregroundColor(pc),
                                         at: CGPoint(x: c.x + b.x * r, y: c.y + b.y * r - 7))
                            }
                            continue
                        }
                        let rect = CGRect(x: c.x + b.x * r - 1, y: c.y + b.y * r - 1, width: 2, height: 2)
                        ctx.fill(Path(ellipseIn: rect), with: .color(b.relationship.color))
                        if b.isTarget && blinkOn {
                            let ring = rect.insetBy(dx: -3, dy: -3)
                            ctx.stroke(Path(ellipseIn: ring), with: .color(.white), lineWidth: 1.4)
                        }
                    }
                }
            }
            ZStack {
                RadarPlayerArrow().fill(.cyan)
                RadarPlayerArrow().stroke(.white.opacity(0.8), lineWidth: 0.5)
            }
            .frame(width: 9, height: 12)
            .rotationEffect(.degrees(model.headingDegrees))
        }
        .frame(width: 120, height: 120)
    }
}
