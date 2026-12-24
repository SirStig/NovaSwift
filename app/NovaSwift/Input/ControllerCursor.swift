import SwiftUI
import GameController

/// `.cursorClickable` targets are scoped by host (each sheet needs `.cursorHost()`), modal layer (`.cursorModal()`) and suspension.
@MainActor
final class CursorTargets: ObservableObject {
    static let shared = CursorTargets()

    nonisolated static let rootHost = UUID()

    /// The flight scene owns the pad: cursor hidden, Ⓐ fires.
    @Published var suppressed = false

    @Published private(set) var suspensions: Set<String> = []

    @Published private(set) var hostStack: [UUID] = [CursorTargets.rootHost]
    var activeHost: UUID { hostStack.last ?? Self.rootHost }

    @Published private(set) var hoveredID: UUID?
    @Published private(set) var pressedID: UUID?

    struct Target {
        var frame: CGRect
        var action: () -> Void
        /// Point in the target's coordinates; repeats while Ⓐ is held.
        var actionAt: ((CGPoint) -> Void)?
        var hoverEffect = true
        var drags = true
        var host = CursorTargets.rootHost
        var layer = 0
    }

    struct KeyAction {
        enum Kind { case cancel, `default` }
        var kind: Kind
        var host: UUID
        var layer: Int
        /// Newest on a layer wins.
        var sequence: Int
        var action: () -> Void
    }

    /// Not `@Published`: frames change every layout pass.
    private(set) var targets: [UUID: Target] = [:]
    /// So a buttonless dialog still blocks Ⓐ.
    private var blockers: [UUID: (host: UUID, layer: Int)] = [:]
    private var keyActions: [UUID: KeyAction] = [:]
    private var nextSequence = 0

    func update(_ id: UUID, frame: CGRect, action: @escaping () -> Void,
                actionAt: ((CGPoint) -> Void)? = nil, hoverEffect: Bool = true,
                drags: Bool = true,
                host: UUID = CursorTargets.rootHost, layer: Int = 0) {
        // Don't freeze frames while hovered: the hover scale doesn't feed back, and freezing pins stale rects.
        targets[id] = Target(frame: frame, action: action, actionAt: actionAt,
                             hoverEffect: hoverEffect, drags: drags, host: host, layer: layer)
    }

    func remove(_ id: UUID) {
        targets.removeValue(forKey: id)
        if hoveredID == id { hoveredID = nil }
        if pressedID == id { pressedID = nil }
    }


    func pushHost(_ id: UUID) {
        guard hostStack.last != id else { return }
        hostStack.removeAll { $0 == id }
        hostStack.append(id)
    }

    /// Guard: a no-op mutation of a `@Published` array still publishes, which looped re-renders and ate mouse clicks.
    func popHost(_ id: UUID) {
        guard id != Self.rootHost, hostStack.contains(id) else { return }
        hostStack.removeAll { $0 == id }
    }

    func addBlocker(_ id: UUID, host: UUID, layer: Int) { blockers[id] = (host, layer) }
    func removeBlocker(_ id: UUID) { blockers.removeValue(forKey: id) }

    func suspend(_ reason: String) {
        if !suspensions.contains(reason) { suspensions.insert(reason) }
    }

    func resume(_ reason: String) {
        if suspensions.contains(reason) { suspensions.remove(reason) }
    }

    /// For views torn down without `onDisappear`.
    func forget(_ id: UUID) {
        remove(id)
        blockers.removeValue(forKey: id)
        keyActions.removeValue(forKey: id)
        popHost(id)
    }

    /// Only blockers raise the layer: they alone have a balanced lifecycle, and a leaked target would disable every button.
    func topLayer(in host: UUID) -> Int {
        var top = 0
        for b in blockers.values where b.host == host { top = max(top, b.layer) }
        return top
    }

    func live(in host: UUID) -> [(id: UUID, target: Target)] {
        let top = topLayer(in: host)
        return targets.compactMap { $0.value.host == host && $0.value.layer == top ? ($0.key, $0.value) : nil }
    }

    /// Smallest containing frame wins; `slop` catches near misses.
    func hit(at point: CGPoint, in host: UUID = CursorTargets.rootHost,
             slop: CGFloat = 0) -> (id: UUID, target: Target)? {
        let candidates = live(in: host)
        if let exact = candidates
            .filter({ $0.target.frame.contains(point) })
            .min(by: { $0.target.frame.area < $1.target.frame.area }) {
            return exact
        }
        guard slop > 0 else { return nil }
        return candidates
            .map { (hit: $0, d: $0.target.frame.distance(to: point)) }
            .filter { $0.d <= slop }
            .min { $0.d < $1.d }?.hit
    }

    /// Sideways offset costs more than distance. Skips sliders and map.
    func neighbor(from point: CGPoint, toward direction: CGVector,
                  in host: UUID, excluding current: UUID?) -> (id: UUID, target: Target)? {
        var best: (id: UUID, target: Target)?
        var bestScore = CGFloat.infinity
        for candidate in live(in: host) where candidate.target.hoverEffect && candidate.id != current {
            let c = CGPoint(x: candidate.target.frame.midX, y: candidate.target.frame.midY)
            let v = CGVector(dx: c.x - point.x, dy: c.y - point.y)
            let along = v.dx * direction.dx + v.dy * direction.dy
            guard along > 4 else { continue }
            let across = abs(v.dx * direction.dy - v.dy * direction.dx)
            // ~63° cone.
            guard across <= along * 2 else { continue }
            let score = along + across * 2.5
            if score < bestScore { bestScore = score; best = candidate }
        }
        return best
    }


    func setKeyAction(_ id: UUID, kind: KeyAction.Kind, host: UUID, layer: Int,
                      action: (() -> Void)?) {
        guard let action else { keyActions.removeValue(forKey: id); return }
        let sequence: Int
        if let existing = keyActions[id]?.sequence {
            sequence = existing
        } else {
            nextSequence += 1
            sequence = nextSequence
        }
        keyActions[id] = KeyAction(kind: kind, host: host, layer: layer,
                                   sequence: sequence, action: action)
    }

    func removeKeyAction(_ id: UUID) { keyActions.removeValue(forKey: id) }

    @discardableResult
    func performKey(_ kind: KeyAction.Kind, in host: UUID) -> Bool {
        let top = topLayer(in: host)
        guard let entry = keyActions.values
            .filter({ $0.kind == kind && $0.host == host && $0.layer == top })
            .max(by: { $0.sequence < $1.sequence }) else { return false }
        entry.action()
        return true
    }


    func setHovered(_ id: UUID?) {
        if hoveredID != id { hoveredID = id }
    }

    func setPressed(_ id: UUID?) {
        if pressedID != id { pressedID = id }
    }
}

extension CGRect {
    fileprivate var area: CGFloat { width * height }

    fileprivate func distance(to p: CGPoint) -> CGFloat {
        let dx = Swift.max(minX - p.x, 0, p.x - maxX)
        let dy = Swift.max(minY - p.y, 0, p.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// Deinit clears registrations even when `onDisappear` is skipped.
final class CursorRegistration: ObservableObject {
    let id = UUID()

    deinit {
        let id = id
        Task { @MainActor in CursorTargets.shared.forget(id) }
    }
}


private struct CursorHostKey: EnvironmentKey {
    static let defaultValue = CursorTargets.rootHost
}

private struct CursorLayerKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var cursorHost: UUID {
        get { self[CursorHostKey.self] }
        set { self[CursorHostKey.self] = newValue }
    }

    var cursorLayer: Int {
        get { self[CursorLayerKey.self] }
        set { self[CursorLayerKey.self] = newValue }
    }
}

/// `frame(in: .global)` already includes ancestor `scaleEffect` and `offset`. Never adjust hit frames for scale.
extension View {
    func cursorScaleEffect(_ scale: CGFloat) -> some View {
        scaleEffect(scale)
    }
}

private struct CursorClickable: ViewModifier {
    let action: () -> Void
    var actionAt: ((CGPoint) -> Void)?
    var drags = true
    @StateObject private var registration = CursorRegistration()
    private var id: UUID { registration.id }
    /// Off-screen views still run layout; registering then leaks a target.
    @State private var onScreen = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.cursorHost) private var host
    @Environment(\.cursorLayer) private var layer
    @Environment(\.cursorHoverScale) private var hoverScale
    @ObservedObject private var registry = CursorTargets.shared

    private var hoverEffect: Bool { actionAt == nil }

    func body(content: Content) -> some View {
        let hovered = hoverEffect && registry.hoveredID == id
        let pressed = hoverEffect && registry.pressedID == id
        content
            .scaleEffect(pressed ? 1 - (hoverScale - 1) : (hovered ? hoverScale : 1))
            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: hovered)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: pressed)
            .background(
                GeometryReader { geo in
                    // Safe during view updates: target mutation publishes nothing.
                    let _ = {
                        guard isEnabled, onScreen else { CursorTargets.shared.remove(id); return }
                        // Register verbatim; this sits outside the hover-grow so it can't feed back.
                        let drawn = geo.frame(in: .global)
                        let visualScale = geo.size.width > 0 ? drawn.width / geo.size.width : 1
                        let mappedActionAt = actionAt.map { f in
                            { (p: CGPoint) in
                                f(CGPoint(x: p.x / visualScale, y: p.y / visualScale))
                            }
                        }
                        CursorTargets.shared.update(id, frame: drawn, action: action,
                                                    actionAt: mappedActionAt,
                                                    hoverEffect: hoverEffect, drags: drags,
                                                    host: host, layer: layer)
                    }()
                    Color.clear
                        .onAppear { onScreen = true }
                        .onDisappear {
                            onScreen = false
                            CursorTargets.shared.remove(id)
                        }
                }
            )
            #if os(tvOS)
            // So Ⓐ can't also fire an invisibly focused button.
            .focusable(false)
            #endif
    }
}

private struct CursorHoverScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.07
}

extension EnvironmentValues {
    var cursorHoverScale: CGFloat {
        get { self[CursorHoverScaleKey.self] }
        set { self[CursorHoverScaleKey.self] = newValue }
    }
}

extension View {
    func cursorClickable(_ action: @escaping () -> Void) -> some View {
        modifier(CursorClickable(action: action))
    }

    func cursorClickable(drags: Bool = true, at actionAt: @escaping (CGPoint) -> Void) -> some View {
        modifier(CursorClickable(action: {}, actionAt: actionAt, drags: drags))
    }
}


private struct CursorModal: ViewModifier {
    @Environment(\.cursorHost) private var host
    @Environment(\.cursorLayer) private var layer
    @StateObject private var registration = CursorRegistration()

    func body(content: Content) -> some View {
        let id = registration.id
        content
            .environment(\.cursorLayer, layer + 1)
            .onAppear { CursorTargets.shared.addBlocker(id, host: host, layer: layer + 1) }
            .onDisappear { CursorTargets.shared.removeBlocker(id) }
    }
}

private struct CursorKey: ViewModifier {
    let kind: CursorTargets.KeyAction.Kind
    let action: (() -> Void)?
    @Environment(\.cursorHost) private var host
    @Environment(\.cursorLayer) private var layer
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var registration = CursorRegistration()
    /// A body re-run after `onDisappear` must not resurrect its Ⓑ action.
    @State private var onScreen = false

    func body(content: Content) -> some View {
        let id = registration.id
        let _ = CursorTargets.shared.setKeyAction(id, kind: kind, host: host, layer: layer,
                                                  action: isEnabled && onScreen ? action : nil)
        content
            .onAppear { onScreen = true }
            .onDisappear {
                onScreen = false
                CursorTargets.shared.removeKeyAction(id)
            }
    }
}

private struct CursorHost: ViewModifier {
    @StateObject private var registration = CursorRegistration()

    func body(content: Content) -> some View {
        let id = registration.id
        content
            .environment(\.cursorHost, id)
            .environment(\.cursorLayer, 0)
            .overlay { CursorHostChrome(host: id) }
            .onAppear { CursorTargets.shared.pushHost(id) }
            .onDisappear { CursorTargets.shared.popHost(id) }
    }
}

/// The keyboard must appear inside the sheet that holds the text field.
private struct CursorHostChrome: View {
    let host: UUID
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var registry = CursorTargets.shared

    var body: some View {
        ZStack {
            if registry.activeHost == host, let request = model.padKeyboard {
                PadKeyboardView(request: request)
                    .id(request.id)
                    .environment(\.cursorHost, host)
                    .transition(.opacity)
            }
            NovaAlertLayer(host: host)
            ControllerCursorOverlay(host: host)
        }
    }
}

extension View {
    func cursorModal() -> some View {
        modifier(CursorModal())
    }

    /// nil while there's nothing to cancel.
    func cursorCancel(_ action: (() -> Void)?) -> some View {
        modifier(CursorKey(kind: .cancel, action: action))
    }

    func cursorDefault(_ action: (() -> Void)?) -> some View {
        modifier(CursorKey(kind: .default, action: action))
    }

    /// The root cursor draws under sheets (iOS/tvOS) or in another window (macOS).
    func cursorHost() -> some View {
        modifier(CursorHost())
    }
}

struct CursorButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: () -> Label

    init(action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.action = action
        self.label = label
    }

    var body: some View {
        #if os(tvOS)
        // No real `Button` on tvOS: it's always focusable and gets the system's white focus platter.
        label()
            .contentShape(Rectangle())
            .cursorClickable(action)
        #else
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .cursorClickable(action)
        #endif
    }
}

struct NovaPlainButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        configuration.label
            .contentShape(Rectangle())
            .cursorClickable { configuration.trigger() }
        #else
        Button(configuration)
            .buttonStyle(.plain)
            .cursorClickable { configuration.trigger() }
        #endif
    }
}

extension PrimitiveButtonStyle where Self == NovaPlainButtonStyle {
    static var novaPlain: NovaPlainButtonStyle { NovaPlainButtonStyle() }
}


/// Left stick moves, right scrolls, d-pad snaps, Ⓐ presses, Ⓑ cancels, Menu = default.
struct ControllerCursorOverlay: View {
    var host: UUID = CursorTargets.rootHost

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var padState = PadState.shared
    @ObservedObject private var registry = CursorTargets.shared

    @State private var position: CGPoint?
    @State private var lastSize: CGSize?
    @State private var visible = false
    @State private var clickPulse = false
    @State private var hovering = false

    @Environment(\.novaDebugEnabled) private var novaDebug

    /// Targets register in global coordinates, the cursor draws local; the origin maps between them.
    private struct Space: Hashable {
        var active: Bool
        var originX: CGFloat, originY: CGFloat
        var width: CGFloat, height: CGFloat
        var size: CGSize { CGSize(width: width, height: height) }
    }

    var body: some View {
        GeometryReader { geo in
            let globalFrame = geo.frame(in: .global)
            let space = Space(active: active,
                              originX: globalFrame.minX, originY: globalFrame.minY,
                              width: geo.size.width, height: geo.size.height)
            ZStack {
                if novaDebug, registry.activeHost == host {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Canvas { ctx, _ in
                            ctx.translateBy(x: -globalFrame.minX, y: -globalFrame.minY)
                            for (_, target) in CursorTargets.shared.live(in: host) {
                                ctx.stroke(Path(target.frame),
                                           with: .color(target.hoverEffect ? .green : .cyan),
                                           lineWidth: 1)
                            }
                            for target in CursorScrollTargets.shared.live(in: host) {
                                ctx.stroke(Path(target.frame),
                                           with: .color(.orange.opacity(0.7)),
                                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            }
                        }
                    }
                }
                if active, visible, let position {
                    cursorShape
                        .position(position)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.15), value: visible)
            .task(id: space) { await loop(in: space) }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var active: Bool {
        padState.isConnected && !registry.suppressed && registry.suspensions.isEmpty
            && registry.activeHost == host
    }

    private var cursorShape: some View {
        ZStack {
            Circle()
                .strokeBorder(novaAmber, lineWidth: 2.5)
                .background(Circle().fill(novaAmber.opacity(hovering ? 0.3 : 0.15)))
            Circle()
                .fill(novaAmber)
                .frame(width: 5, height: 5)
        }
        .frame(width: 30, height: 30)
        .scaleEffect(clickPulse ? 0.72 : (hovering ? 1.15 : 1))
        .shadow(color: .black.opacity(0.6), radius: 3)
        .animation(.spring(response: 0.18, dampingFraction: 0.6), value: clickPulse)
        .animation(.spring(response: 0.22, dampingFraction: 0.65), value: hovering)
    }

    static func response(_ magnitude: Double, deadzone: Double) -> Double {
        let t = min(1, max(0, (magnitude - deadzone) / max(0.01, 1 - deadzone)))
        return t * t * 0.8 + t * 0.2
    }

    private func loop(in space: Space) async {
        guard space.active else { return }
        let bounds = space.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let diagonal = Double((bounds.width * bounds.width + bounds.height * bounds.height).squareRoot())
        let registry = CursorTargets.shared
        let scrolls = CursorScrollTargets.shared

        func global(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x + space.originX, y: p.y + space.originY)
        }
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x - space.originX, y: p.y - space.originY)
        }
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
        }

        if let p = position, let last = lastSize, last != bounds, last.width > 0, last.height > 0 {
            position = CGPoint(x: p.x / last.width * bounds.width, y: p.y / last.height * bounds.height)
        }
        lastSize = bounds
        position = clamp(position ?? CGPoint(x: bounds.width / 2, y: bounds.height / 2))
        visible = true

        defer {
            registry.setHovered(nil)
            registry.setPressed(nil)
            hovering = false
            clickPulse = false
        }

        // Buttons already held must be released before they count.
        let pad0 = GCController.active?.extendedGamepad
        var wasA = pad0?.buttonA.isPressed ?? false
        var wasB = pad0?.buttonB.isPressed ?? false
        var wasMenu = pad0?.buttonMenu.isPressed ?? false
        var heldDirection: CGVector?
        var repeatAt = 0
        var tick = 0
        var idleTicks = 0
        var dragID: UUID?
        var lastDragPoint: CGPoint?

        while !Task.isCancelled {
            tick += 1
            if let pad = GCController.active?.extendedGamepad, var p = position {
                let dz = max(0.1, model.settings.stickDeadzone)
                var acted = false

                let lx = Double(pad.leftThumbstick.xAxis.value)
                let ly = Double(pad.leftThumbstick.yAxis.value)
                let lMag = (lx * lx + ly * ly).squareRoot()
                if lMag > dz {
                    var speed = diagonal * 0.75 * model.settings.cursorSensitivity
                        * Self.response(lMag, deadzone: dz) / 60
                    if hovering { speed *= 0.55 }
                    p.x += CGFloat(lx / lMag * speed)
                    p.y -= CGFloat(ly / lMag * speed)   // stick up = cursor up
                    p = clamp(p)
                    acted = true
                }

                let rx = Double(pad.rightThumbstick.xAxis.value)
                let ry = Double(pad.rightThumbstick.yAxis.value)
                let rMag = (rx * rx + ry * ry).squareRoot()
                if rMag > dz, let scroll = scrolls.target(at: global(p), in: host) {
                    let speed = Double(bounds.height) * 1.6 * Self.response(rMag, deadzone: dz) / 60
                    scroll.scrollBy(CGVector(dx: rx / rMag * speed, dy: -ry / rMag * speed))
                    acted = true
                }

                let direction: CGVector? =
                    pad.dpad.up.isPressed ? CGVector(dx: 0, dy: -1)
                    : pad.dpad.down.isPressed ? CGVector(dx: 0, dy: 1)
                    : pad.dpad.left.isPressed ? CGVector(dx: -1, dy: 0)
                    : pad.dpad.right.isPressed ? CGVector(dx: 1, dy: 0)
                    : nil
                if let direction {
                    let fire: Bool
                    if direction != heldDirection { fire = true; repeatAt = tick + 22 }   // ~0.37 s
                    else if tick >= repeatAt { fire = true; repeatAt = tick + 7 }          // then ~8.5/s
                    else { fire = false }
                    if fire {
                        let here = global(p)
                        let current = registry.hit(at: here, in: host)?.id
                        if let next = registry.neighbor(from: here, toward: direction,
                                                        in: host, excluding: current) {
                            p = clamp(local(CGPoint(x: next.target.frame.midX, y: next.target.frame.midY)))
                            Haptics.play(.selection)
                        } else if let scroll = scrolls.target(at: here, in: host) {
                            scroll.scrollBy(CGVector(dx: direction.dx * 80, dy: direction.dy * 80))
                        }
                    }
                    acted = true
                }
                heldDirection = direction

                if acted {
                    position = p
                    visible = true
                    idleTicks = 0
                } else if visible {
                    idleTicks += 1
                    if idleTicks > 240, dragID == nil { visible = false }   // ~4 s idle → fade out
                }

                let here = global(p)

                if !clickPulse {
                    let hit = visible ? registry.hit(at: here, in: host, slop: 6) : nil
                    registry.setHovered(hit?.target.hoverEffect == true ? hit?.id : nil)
                    hovering = hit != nil
                }

                let a = pad.buttonA.isPressed
                if a, !wasA {
                    clickPulse = true
                    visible = true
                    idleTicks = 0
                    if let (id, target) = registry.hit(at: here, in: host, slop: 6) {
                        registry.setPressed(id)
                        Haptics.play(.selection)
                        if let actionAt = target.actionAt {
                            actionAt(CGPoint(x: here.x - target.frame.minX, y: here.y - target.frame.minY))
                            if target.drags {
                                dragID = id
                                lastDragPoint = here
                            }
                        } else {
                            target.action()
                        }
                    }
                } else if a, let id = dragID, here != lastDragPoint,
                          let target = registry.targets[id], let actionAt = target.actionAt {
                    actionAt(CGPoint(x: here.x - target.frame.minX, y: here.y - target.frame.minY))
                    lastDragPoint = here
                } else if !a, wasA {
                    clickPulse = false
                    dragID = nil
                    lastDragPoint = nil
                    registry.setPressed(nil)
                }
                wasA = a

                let b = pad.buttonB.isPressed
                if b, !wasB, registry.performKey(.cancel, in: host) { Haptics.play(.light) }
                wasB = b
                let menu = pad.buttonMenu.isPressed
                if menu, !wasMenu, registry.performKey(.default, in: host) { Haptics.play(.light) }
                wasMenu = menu
            }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }
}
