#if os(macOS)
import SwiftUI
import AppKit

/// AppKit local monitor that consumes keys while flying, so they can't beep or move focus.
/// Replaces `KeyboardControls` on macOS; running both double-fires toggles.
struct FlightKeyboardMonitor: NSViewRepresentable {
    let input: InputController
    let bindings: KeyBindings
    let isActive: () -> Bool
    var onDiscrete: (GameAction) -> Void = { _ in }
    var onRawKey: (String) -> Bool = { _ in false }

    func makeNSView(context: Context) -> PassthroughView {
        context.coordinator.sync(self)
        context.coordinator.install()
        return PassthroughView()
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        context.coordinator.sync(self)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var input: InputController?
        private var bindings: KeyBindings?
        private var isActive: (() -> Bool)?
        private var onDiscrete: ((GameAction) -> Void)?
        private var onRawKey: ((String) -> Bool)?
        private var monitor: Any?
        private var heldModifiers: Set<String> = []

        func sync(_ v: FlightKeyboardMonitor) {
            input = v.input
            bindings = v.bindings
            isActive = v.isActive
            onDiscrete = v.onDiscrete
            onRawKey = v.onRawKey
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
                // `self?.handle(event) ?? event` would turn a consumed nil back into the event.
                guard let self else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            // The field editor is an `NSText` first responder.
            if event.window?.firstResponder is NSText { return event }
            let active = isActive?() == true

            switch event.type {
            case .flagsChanged:
                handleFlags(event.modifierFlags, active: active)
                return event

            case .keyDown, .keyUp:
                if event.modifierFlags.contains(.command) { return event }
                let pressed = event.type == .keyDown
                if active, pressed, !event.isARepeat, let token = Self.token(for: event),
                   onRawKey?(token) == true {
                    return nil
                }
                if let token = Self.token(for: event), let action = bindings?.action(for: token) {
                    apply(action, pressed: pressed, isRepeat: event.isARepeat, active: active)
                }
                return active ? nil : event

            default:
                return event
            }
        }

        private func handleFlags(_ flags: NSEvent.ModifierFlags, active: Bool) {
            let mods: [(String, NSEvent.ModifierFlags)] = [
                ("shift", .shift), ("control", .control),
                ("option", .option), ("command", .command),
            ]
            for (token, flag) in mods {
                let isDown = flags.contains(flag)
                guard isDown != heldModifiers.contains(token) else { continue }
                if isDown { heldModifiers.insert(token) } else { heldModifiers.remove(token) }
                guard let action = bindings?.action(for: token) else { continue }
                apply(action, pressed: isDown, isRepeat: false, active: active)
            }
        }

        /// Continuous state applies even when inactive, so a release always lands.
        private func apply(_ action: GameAction, pressed: Bool, isRepeat: Bool, active: Bool) {
            guard let input else { return }
            // The original flushes keys around dialogs.
            if pressed, !active, action.flightEffect != .none { return }
            switch action.flightEffect {
            case .turnLeft: input.keyboard.turnLeft = pressed
            case .turnRight: input.keyboard.turnRight = pressed
            case .thrust: input.keyboard.thrust = pressed
            case .reverse: input.keyboard.reverse = pressed
            case .afterburner: input.keyboard.afterburner = pressed
            case .firePrimary: input.keyboard.firePrimary = pressed
            case .fireSecondary: input.keyboard.fireSecondary = pressed
            case .selfDestruct: input.keyboard.selfDestruct = pressed
            case .none:
                // Deferred: `onDiscrete` mutates SwiftUI state.
                if active, pressed, !isRepeat, let onDiscrete {
                    DispatchQueue.main.async { onDiscrete(action) }
                }
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        /// `charactersIgnoringModifiers` so Option+W stays "w".
        static func token(for event: NSEvent) -> String? {
            let base: String
            switch event.keyCode {
            case 123: base = "left"
            case 124: base = "right"
            case 125: base = "down"
            case 126: base = "up"
            case 49:  base = "space"
            case 36, 76: base = "return"     // 76 = numpad Enter
            case 48:  base = "tab"
            case 53:  base = "escape"
            case 51, 117: base = "delete"    // 117 = forward-delete
            default:
                guard let chars = event.charactersIgnoringModifiers,
                      let first = chars.first else { return nil }
                base = String(first).lowercased()
            }
            if event.modifierFlags.contains(.option) { return "opt+\(base)" }
            return base
        }
    }

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif
