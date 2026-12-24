import SwiftUI
import NovaSwiftEngine
#if os(iOS)
import UIKit
#endif

enum MobilePanel { case missions, pilotInfo }

/// Compact enough to fit a landscape iPhone's 375-430 pt edge.
struct TouchMetrics {
    let s: CGFloat
    init(_ size: CGSize) {
        let minEdge = min(size.width == 0 ? 430 : size.width, size.height == 0 ? 430 : size.height)
        s = min(max(minEdge / 430, 0.8), 1.25)
        captions = minEdge >= 600
    }
    let captions: Bool
    // Hit box is 12% larger per side.
    var toggle: CGFloat { 40 * s }  // actions open/close
    var tile: CGFloat { 54 * s }    // action-grid tile
    var gap: CGFloat { 8 * s }
    var edge: CGFloat { 12 * s }
}

extension TouchLayout {
    /// The Actions toggle can't be hidden; it's the only way to the grid.
    static func isShown(_ c: TouchControl, tapToFly: Bool) -> Bool {
        if c.kind == .actionsToggle { return true }
        if c.hidden { return false }
        if tapToFly, c.kind == .hold, c.effect == .turnLeft || c.effect == .turnRight { return false }
        return true
    }

    /// `area` is the safe-area viewport minus sidebar.
    func bottomBandInsets(area: CGSize, metric s: CGFloat, band: CGFloat,
                          tapToFly: Bool) -> (leading: CGFloat, trailing: CGFloat) {
        let u = unit(metric: s)
        var leading: CGFloat = 0, trailing: CGFloat = 0
        for c in controls where c.anchor.isBottom && Self.isShown(c, tapToFly: tapToFly) {
            let r = c.frame(in: area, unit: u)
            guard r.maxY > area.height - band else { continue }
            if c.anchor.isTrailing { trailing = max(trailing, area.width - r.minX) }
            else { leading = max(leading, r.maxX) }
        }
        return (leading, trailing)
    }
}

extension View {
    /// On iOS a SwiftUI gesture over the SKView loses taps.
    @ViewBuilder
    func novaTouchTap(_ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        contentShape(Rectangle()).overlay(PressCatcher(onTap: action))
        #else
        contentShape(Rectangle()).onTapGesture(perform: action)
        #endif
    }

    func touchPlaced(anchor: TouchCorner, x: CGFloat, y: CGFloat, rightInset: CGFloat) -> some View {
        padding(anchor.isTrailing ? Edge.Set.trailing : Edge.Set.leading,
                x + (anchor.isTrailing ? rightInset : 0))
            .padding(anchor.isBottom ? Edge.Set.bottom : Edge.Set.top, y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor.alignment)
    }
}

struct TouchControlsOverlay: View {
    let input: InputController
    @ObservedObject var hud: GameHUDModel
    @EnvironmentObject private var model: AppModel
    var viewportSize: CGSize = .zero
    var tapToFly: Bool = false
    var rightInset: CGFloat = 0
    var onDiscrete: (GameAction) -> Void = { _ in }
    var onOpenPanel: (MobilePanel) -> Void = { _ in }

    @State private var menuOpen = false

    private var m: TouchMetrics { TouchMetrics(viewportSize) }
    private var layout: TouchLayout { model.touchLayout }
    private var u: CGFloat { layout.unit(metric: m.s) }

    var body: some View {
        ZStack {
            if menuOpen {
                Color.black.opacity(0.4).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { menuOpen = false } }
            }

            ZStack {
                ForEach(layout.controls) { c in
                    if isShown(c) {
                        controlView(c)
                            .opacity(layout.opacity)
                            .touchPlaced(anchor: c.anchor, x: CGFloat(c.x) * u, y: CGFloat(c.y) * u,
                                         rightInset: rightInset)
                    }
                }
                if menuOpen, let t = layout.actionsToggle {
                    actionGrid
                        .transition(.scale(scale: 0.9, anchor: t.anchor.unitPoint).combined(with: .opacity))
                        .touchPlaced(anchor: t.anchor, x: CGFloat(t.x) * u,
                                     y: CGFloat(t.y) * u + t.boxSize(unit: u).height + m.gap,
                                     rightInset: rightInset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cursorCancel(menuOpen ? { withAnimation(.easeOut(duration: 0.15)) { menuOpen = false } } : nil)
    }

    private func isShown(_ c: TouchControl) -> Bool { TouchLayout.isShown(c, tapToFly: tapToFly) }

    @ViewBuilder
    private func controlView(_ c: TouchControl) -> some View {
        let size = c.capSize(unit: u)
        switch c.kind {
        case .hold:
            HoldButton(size: size, onChange: { down in
                if let e = c.effect { e.apply(to: &input.touch, down: down) }
            }) {
                TouchControlVisual(control: c, size: size, unit: u, captions: m.captions)
            }
        case .tap:
            TapButton(size: size, onTap: { if let a = c.action { onDiscrete(a) } }) {
                TouchControlVisual(control: c, size: size, unit: u, captions: m.captions)
            }
        case .actionsToggle:
            let t = toggleControl(c)
            TapButton(size: size,
                      onTap: { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { menuOpen.toggle() } }) {
                TouchControlVisual(control: t, size: size, unit: u, captions: m.captions)
            }
        case .weaponChip:
            WeaponChipView(name: hud.weaponName, hasSecondary: hud.hasSecondary, s: m.s,
                           onPrev: { onDiscrete(.selectSecondaryPrev) },
                           onNext: { onDiscrete(.selectSecondaryNext) })
                .scaleEffect(CGFloat(layout.scale * c.size), anchor: c.anchor.unitPoint)
        }
    }

    private func toggleControl(_ c: TouchControl) -> TouchControl {
        var t = c
        if menuOpen {
            t.icon = "xmark"
            t.caption = "Close"
            t.accent = false
        }
        return t
    }


    private var actionItems: [(icon: String, label: String, run: () -> Void, enabled: Bool)] {
        [
            ("exclamationmark.triangle.fill", "Hostile", { onDiscrete(.nearestHostile) }, true),
            ("arrow.uturn.backward.circle", "Prev Tgt", { onDiscrete(.targetPrevious) }, true),
            ("person.2.circle", "Escort Tgt", { onDiscrete(.targetEscortNext) }, hud.hasEscorts),
            ("xmark.circle", "Untarget", { onDiscrete(.clearTarget) }, true),
            ("antenna.radiowaves.left.and.right", "Hail", { onDiscrete(.hailTarget) }, true),
            ("globe", "Hail Planet", { onDiscrete(.hailStellar) }, true),
            ("shippingbox.fill", "Board", { onDiscrete(.board) }, true),
            ("person.3.fill", "Escorts", { onDiscrete(.openEscorts) }, true),
            (hud.cloakEngaged ? "eye.slash.fill" : "eye.slash", hud.cloakEngaged ? "Uncloak" : "Cloak",
             { onDiscrete(.toggleCloak) }, hud.hasCloak),
            ("airplane.arrival", "Recall", { onDiscrete(.recallFighters) }, hud.hasFighterBays),
            ("minus.circle", "Clear 2nd", { onDiscrete(.clearSecondary) }, hud.hasSecondary),
            ("lifepreserver", "Eject", { onDiscrete(.eject) }, hud.canEject),
            ("map.fill", "Map", { onDiscrete(.galaxyMap) }, true),
            ("point.3.connected.trianglepath.dotted", "Next Sys", { onDiscrete(.cycleHyperspaceLink) }, true),
            ("bolt.horizontal.circle.fill", "Jump", { onDiscrete(.hyperjump) }, true),
            ("arrow.down.to.line", "Land", { onDiscrete(.land) }, hud.landReady),
            ("list.bullet.clipboard", "Missions", { onOpenPanel(.missions) }, true),
            ("person.crop.circle", "Pilot", { onOpenPanel(.pilotInfo) }, true),
            ("info.circle", "Ship Info", { onDiscrete(.shipInfo) }, true),
            ("camera.fill", "Camera", { onDiscrete(.cycleCameraView) }, true),
        ]
    }

    private var tileCount: Int { actionItems.count + 1 }

    private var actionGrid: some View {
        let spacing = 9 * m.s
        let rowH = m.tile * 0.92
        let maxH = max(rowH, viewportSize.height - m.toggle - m.edge * 2 - 40 * m.s)
        let rowsThatFit = max(1, Int((maxH + spacing) / (rowH + spacing)))
        let widthForGrid = viewportSize.width - rightInset - m.edge * 2 - 22 * m.s
        let maxColumns = max(4, Int((widthForGrid + spacing) / (m.tile + spacing)))
        let columns = min(maxColumns, max(4, (tileCount + rowsThatFit - 1) / rowsThatFit))
        let cols = Array(repeating: GridItem(.fixed(m.tile), spacing: spacing), count: columns)
        let rows = (tileCount + columns - 1) / columns
        let contentH = CGFloat(rows) * rowH + CGFloat(rows - 1) * spacing
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: cols, spacing: spacing) {
                ForEach(actionItems.indices, id: \.self) { i in
                    let item = actionItems[i]
                    tile(item.icon, item.label, item.run, enabled: item.enabled)
                }
                selfDestructTile
            }
        }
        .cursorScrollable()
        .frame(width: m.tile * CGFloat(columns) + spacing * CGFloat(columns - 1),
               height: min(contentH, maxH))
        .padding(11 * m.s)
        .novaControlPanel(corner: 14 * m.s)
    }

    private func tileFace(_ system: String, _ label: String, enabled: Bool, tint: Color = novaAmber) -> some View {
        VStack(spacing: 5 * m.s) {
            Image(systemName: system).font(.system(size: 19 * m.s, weight: .semibold))
            Text(label).font(.system(size: 10 * m.s, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(enabled ? tint : Color(white: 0.4))
        .padding(.horizontal, 2)
        .frame(width: m.tile, height: m.tile * 0.92)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10 * m.s))
        .overlay(RoundedRectangle(cornerRadius: 10 * m.s)
            .strokeBorder(tint.opacity(enabled ? 0.22 : 0.08)))
    }

    private func tile(_ system: String, _ label: String, _ action: @escaping () -> Void,
                      enabled: Bool = true) -> some View {
        Button {
            action()
            withAnimation(.easeOut(duration: 0.15)) { menuOpen = false }
        } label: {
            tileFace(system, label, enabled: enabled)
        }
        .buttonStyle(.novaPlain)
        .disabled(!enabled)
    }

    /// A hold (Alt-−, five seconds, release aborts).
    private var selfDestructTile: some View {
        HoldButton(size: m.tile, onChange: { down in input.touch.selfDestruct = down }) {
            tileFace("exclamationmark.octagon", "Self-Destruct", enabled: true,
                     tint: Color(red: 1, green: 0.35, blue: 0.3))
        }
        .padding(-m.tile * 0.12)   // HoldButton pads its hit box; the grid cell is fixed
        // Don't leave it latched if the grid closes mid-hold.
        .onDisappear { input.touch.selfDestruct = false }
        .accessibilityLabel("Self-destruct (hold)")
    }
}


struct TouchControlVisual: View {
    let control: TouchControl
    let size: CGFloat
    let unit: CGFloat
    let captions: Bool

    var body: some View {
        NovaControlCap(system: control.icon, size: size, accent: control.accent,
                       glyphScale: control.cap.glyphScale)
            .overlay(alignment: .top) {
                if captions {
                    Text(control.caption)
                        .font(.system(size: 9.5 * unit, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.85), radius: 1.5, y: 0.5)
                        .lineLimit(1)
                        .fixedSize()
                        .allowsHitTesting(false)
                        .offset(y: size + 2 * unit)
                }
            }
            .accessibilityLabel(control.caption)
    }
}

/// Chevron is disabled, not hidden: the loadout can change mid-flight.
struct WeaponChipView: View {
    let name: String
    let hasSecondary: Bool
    let s: CGFloat
    var onPrev: () -> Void = {}
    var onNext: () -> Void = {}

    var body: some View {
        HStack(spacing: 3) {
            Button(action: onPrev) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10 * s, weight: .bold))
                    .foregroundStyle(hasSecondary ? novaAmber : Color(white: 0.4))
                    .frame(width: 18 * s, height: 20 * s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.novaPlain)
            .disabled(!hasSecondary)

            Button(action: onNext) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11 * s, weight: .bold))
                    Text(name.isEmpty ? "No 2nd weapon" : name)
                        .font(.system(size: 11 * s, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                .foregroundStyle(novaAmber)
                .padding(.horizontal, 8 * s).padding(.vertical, 4 * s)
                .frame(maxWidth: 150 * s)
            }
            .buttonStyle(.novaPlain)
        }
        .padding(.leading, 2 * s)
        .novaControlPanel(corner: 7 * s)
    }
}

struct NovaControlCap: View {
    let system: String
    let size: CGFloat
    var accent: Bool = false
    var glyphScale: CGFloat = 0.4

    var body: some View {
        Image(systemName: system)
            .font(.system(size: size * glyphScale, weight: .bold))
            .foregroundStyle(accent ? novaAmber : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.black.opacity(0.38)))
            .overlay(
                Circle().strokeBorder(
                    LinearGradient(colors: [(accent ? novaAmber : .white).opacity(0.6),
                                            (accent ? novaAmber : .white).opacity(0.12)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1.3)
            )
    }
}

private extension View {
    func novaControlPanel(corner: CGFloat) -> some View {
        background(RoundedRectangle(cornerRadius: corner).fill(Color.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(novaAmber.opacity(0.3)))
    }
}

/// On iOS uses `PressCatcher`: a SwiftUI gesture over the SKView drops presses.
struct HoldButton<Label: View>: View {
    var size: CGFloat = 60
    let onChange: (Bool) -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .overlay(pressed ? Circle().fill(novaAmber.opacity(0.18)).frame(width: size, height: size) : nil)
            .scaleEffect(pressed ? 0.93 : 1)
            .padding(size * 0.12)                 // margin around the visual cap (bigger hit area)
            .contentShape(Rectangle())            // the whole padded box is tappable
            .modifier(PressHandling(pressed: $pressed) { down in
                if pressed != down { pressed = down; onChange(down) }
            })
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

struct TapButton<Label: View>: View {
    var size: CGFloat = 52
    let onTap: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .scaleEffect(pressed ? 0.93 : 1)
            .padding(size * 0.12)
            .contentShape(Rectangle())
            .modifier(PressHandling(pressed: $pressed, onTap: onTap) { _ in })
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

private struct PressHandling: ViewModifier {
    @Binding var pressed: Bool
    var onTap: (() -> Void)? = nil
    let onPressChange: (Bool) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.overlay(PressCatcher(onPressChange: onPressChange, onTap: onTap))
        #elseif os(tvOS)
        content
        #else
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressed { pressed = true; onPressChange(true) } }
                    .onEnded { _ in if pressed { pressed = false; onPressChange(false); onTap?() } }
            )
        #endif
    }
}

#if os(iOS)
/// A UIView wins hit-testing over the SKView. Non-exclusive multitouch so two thumbs register.
struct PressCatcher: UIViewRepresentable {
    var onPressChange: (Bool) -> Void = { _ in }
    var onTap: (() -> Void)? = nil

    func makeUIView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.isMultipleTouchEnabled = true
        v.isExclusiveTouch = false
        v.backgroundColor = .clear
        v.onPressChange = onPressChange
        v.onTap = onTap
        return v
    }

    func updateUIView(_ v: CatcherView, context: Context) {
        v.onPressChange = onPressChange
        v.onTap = onTap
    }

    final class CatcherView: UIView {
        var onPressChange: (Bool) -> Void = { _ in }
        var onTap: (() -> Void)?
        private var active = Set<UITouch>()
        private var slidOff = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let wasIdle = active.isEmpty
            active.formUnion(touches)
            if wasIdle { slidOff = false; onPressChange(true) }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            // Sliding off cancels taps only, not holds.
            guard onTap != nil, let t = touches.first else { return }
            if !bounds.insetBy(dx: -28, dy: -28).contains(t.location(in: self)) { slidOff = true }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let endedInside = touches.contains { bounds.insetBy(dx: -20, dy: -20).contains($0.location(in: self)) }
            active.subtract(touches)
            if active.isEmpty {
                onPressChange(false)
                if let onTap, endedInside, !slidOff { onTap() }
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            active.subtract(touches)
            if active.isEmpty { onPressChange(false) }
        }
    }
}
#endif
