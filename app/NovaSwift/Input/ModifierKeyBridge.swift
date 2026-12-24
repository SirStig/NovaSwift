#if os(macOS)
import SwiftUI
import AppKit

/// `onKeyPress` never delivers bare modifiers (`.flagsChanged`), so use a local monitor.
struct ModifierFlagsBridge: NSViewRepresentable {
    var onChange: (NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        context.coordinator.install(onChange: onChange)
        return view
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        context.coordinator.onChange = onChange
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var onChange: (NSEvent.ModifierFlags) -> Void = { _ in }
        private var monitor: Any?

        func install(onChange: @escaping (NSEvent.ModifierFlags) -> Void) {
            self.onChange = onChange
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.onChange(event.modifierFlags)
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private let bareModifierTokens: [(token: String, flag: NSEvent.ModifierFlags)] = [
    ("control", .control), ("option", .option), ("command", .command),
]

struct ModifierKeyControls: ViewModifier {
    let input: InputController
    let bindings: KeyBindings
    var onDiscrete: (GameAction) -> Void = { _ in }

    @State private var down: Set<String> = []

    func body(content: Content) -> some View {
        content.background(ModifierFlagsBridge(onChange: handle))
    }

    private func handle(_ flags: NSEvent.ModifierFlags) {
        for (token, flag) in bareModifierTokens {
            let isDown = flags.contains(flag)
            let wasDown = down.contains(token)
            guard isDown != wasDown else { continue }
            if isDown { down.insert(token) } else { down.remove(token) }
            guard let action = bindings.action(for: token) else { continue }
            switch action.flightEffect {
            case .turnLeft: input.keyboard.turnLeft = isDown
            case .turnRight: input.keyboard.turnRight = isDown
            case .thrust: input.keyboard.thrust = isDown
            case .reverse: input.keyboard.reverse = isDown
            case .afterburner: input.keyboard.afterburner = isDown
            case .firePrimary: input.keyboard.firePrimary = isDown
            case .fireSecondary: input.keyboard.fireSecondary = isDown
            case .selfDestruct: input.keyboard.selfDestruct = isDown
            case .none:
                if isDown { onDiscrete(action) }
            }
        }
    }
}

func bareModifierToken(_ flags: NSEvent.ModifierFlags) -> String? {
    bareModifierTokens.first { flags.contains($0.flag) }?.token
}

/// While SwiftUI is still reclaiming focus, consumes arrow keys so AppKit doesn't beep.
struct ArrowKeyFocusFallback: NSViewRepresentable {
    let input: InputController
    let bindings: KeyBindings
    let isReclaiming: () -> Bool

    func makeNSView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        context.coordinator.install(input: input, bindings: bindings, isReclaiming: isReclaiming)
        return view
    }

    func updateNSView(_ nsView: PassthroughView, context: Context) {
        context.coordinator.input = input
        context.coordinator.bindings = bindings
        context.coordinator.isReclaiming = isReclaiming
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var input: InputController?
        var bindings: KeyBindings?
        var isReclaiming: (() -> Bool)?
        private var monitor: Any?

        func install(input: InputController, bindings: KeyBindings, isReclaiming: @escaping () -> Bool) {
            self.input = input
            self.bindings = bindings
            self.isReclaiming = isReclaiming
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self, self.isReclaiming?() == true,
                      let token = Self.arrowToken(event.keyCode),
                      let action = self.bindings?.action(for: token) else { return event }
                let pressed = event.type == .keyDown
                switch action.flightEffect {
                case .turnLeft: self.input?.keyboard.turnLeft = pressed
                case .turnRight: self.input?.keyboard.turnRight = pressed
                case .thrust: self.input?.keyboard.thrust = pressed
                case .reverse: self.input?.keyboard.reverse = pressed
                default: break
                }
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        private static func arrowToken(_ keyCode: UInt16) -> String? {
            switch keyCode {
            case 123: return "left"
            case 124: return "right"
            case 125: return "down"
            case 126: return "up"
            default: return nil
            }
        }
    }

    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif
