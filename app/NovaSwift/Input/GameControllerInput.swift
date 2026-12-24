import Foundation
import GameController
import NovaSwiftEngine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension GCController {
    /// tvOS nils `current` in the background and doesn't restore it, so fall back to any connected pad.
    static var active: GCController? {
        if let c = current, c.extendedGamepad != nil { return c }
        return controllers().first { $0.extendedGamepad != nil } ?? current
    }

    static var activeChangeNotifications: [Notification.Name] {
        var names: [Notification.Name] = [.GCControllerDidConnect, .GCControllerDidDisconnect,
                                          .GCControllerDidBecomeCurrent, .GCControllerDidStopBeingCurrent]
        #if canImport(UIKit)
        names += [UIApplication.didBecomeActiveNotification, UIApplication.willEnterForegroundNotification]
        #elseif canImport(AppKit)
        names.append(NSApplication.didBecomeActiveNotification)
        #endif
        return names
    }
}

final class GameControllerInput {
    private weak var input: InputController?
    private(set) var isConnected = false
    private(set) var controllerName: String?
    var deadzone: Float = 0.15
    /// Same as Godot's `Controls.THRUST_CONE_DEG` (55°).
    static let thrustConeSlope: Float = 1.428

    var bindings = PadBindings.load()
    var onDiscrete: (GameAction) -> Void = { _ in }
    var isActive: () -> Bool = { true }

    private var held: Set<PadButton> = []
    /// So the Ⓐ that closed a dialog doesn't fire the guns.
    private var blocked: Set<PadButton> = []
    private var wasActive = true


    var wheels = ActionWheels.load()
    static let wheelHoldDelay: TimeInterval = 0.22

    private struct WheelHold {
        let wheel: ActionWheel
        let button: PadButton
        let start: TimeInterval
        /// Only a push starting after the press opens the wheel early.
        var stickWasAiming: Bool
        var open = false
        var cancelled = false
        var selected: Int?
    }
    private var wheelHold: WheelHold?
    /// A wheel can't be held 5 s, so self-destruct latches until any button.
    private var selfDestructLatched = false
    private var publishedWheel: (id: String?, highlighted: Int?) = (nil, nil)
    /// Pausing freezes `update`, so a timer keeps polling or the release is never seen.
    private var lastPoll: TimeInterval = 0
    private var wheelPump: Timer?

    init(input: InputController) {
        self.input = input
        for name in GCController.activeChangeNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(changed), name: name, object: nil)
        }
        GCController.startWirelessControllerDiscovery {}
        changed()
    }

    @objc private func changed() {
        let current = GCController.active
        isConnected = current?.extendedGamepad != nil
        controllerName = isConnected ? current?.vendorName : nil
        wasActive = false
        if !isConnected {
            input?.controller = ControlIntent()
            held.removeAll()
            closeWheel()
        }
    }

    /// `headingOffset`: camera rotation between screen and world.
    var headingOffset: Double = 0

    func poll() {
        lastPoll = ProcessInfo.processInfo.systemUptime
        guard let pad = GCController.active?.extendedGamepad else { return }
        var c = ControlIntent()

        // An empty intent also releases held input.
        guard isActive() else {
            if wasActive { setAdaptiveTriggers(flying: false) }
            wasActive = false
            held.removeAll()
            closeWheel()
            input?.controller = c
            return
        }

        let lx = pad.leftThumbstick.xAxis.value
        let ly = pad.leftThumbstick.yAxis.value
        let dz = max(0.05, deadzone)
        if lx < -dz { c.turnLeft = true }
        if lx > dz { c.turnRight = true }
        let inCone = abs(lx) <= abs(ly) * Self.thrustConeSlope
        if ly > dz, inCone { c.thrust = true }
        if ly < -dz, inCone { c.reverse = true }

        let rx = pad.rightThumbstick.xAxis.value
        let ry = pad.rightThumbstick.yAxis.value
        if hypot(rx, ry) > max(0.5, dz) {
            // Heading 0 = up, clockwise.
            c.desiredHeading = Double(atan2(rx, ry)) - headingOffset
        }

        let active = isActive()
        if active, !wasActive {
            blocked = Set(PadButton.allCases.filter { $0.isPressed(on: pad) })
            setAdaptiveTriggers(flying: true)
        }
        wasActive = active

        // Blocked so that press doesn't also fire the secondary.
        if var h = wheelHold, h.open, !h.cancelled,
           PadButton.buttonB.isPressed(on: pad), !held.contains(.buttonB) {
            h.cancelled = true
            wheelHold = h
            blocked.insert(.buttonB)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let stickMag = hypot(rx, ry)

        for button in PadButton.allCases {
            let pressed = button.isPressed(on: pad)
            let wasHeld = held.contains(button)
            if pressed { held.insert(button) } else { held.remove(button) }
            if !pressed { blocked.remove(button) }
            if pressed, !wasHeld, selfDestructLatched { selfDestructLatched = false }

            if active, !blocked.contains(button),
               let wheel = wheels.wheel(for: button),
               ActionWheels.canTrigger(button, bindings: bindings) {
                if pressed, !wasHeld, wheelHold == nil {
                    wheelHold = WheelHold(wheel: wheel, button: button, start: now,
                                          stickWasAiming: stickMag > 0.5)
                } else if var h = wheelHold, h.button == button {
                    if pressed {
                        if stickMag <= 0.5 { h.stickWasAiming = false }
                        if !h.open, now - h.start >= Self.wheelHoldDelay || (stickMag > 0.5 && !h.stickWasAiming) {
                            h.open = true
                        }
                        if h.open, !h.cancelled, stickMag > 0.5,
                           let i = ActionWheels.slotIndex(x: rx, y: ry, count: h.wheel.slots.count) {
                            h.selected = i      // sticky: recentring keeps the pick
                        }
                        wheelHold = h
                    } else {
                        wheelHold = nil
                        let onDiscrete = onDiscrete
                        if !h.open {
                            if let action = bindings.action(for: button), !action.continuous {
                                DispatchQueue.main.async { onDiscrete(action) }
                            }
                        } else if !h.cancelled, let i = h.selected, h.wheel.slots.indices.contains(i) {
                            let action = h.wheel.slots[i]
                            if action == .selfDestruct { selfDestructLatched = true }
                            else if !action.continuous { DispatchQueue.main.async { onDiscrete(action) } }
                        }
                    }
                }
                continue
            }
            guard active, !blocked.contains(button),
                  let action = bindings.action(for: button) else { continue }

            switch action.flightEffect {
            case .turnLeft: if pressed { c.turnLeft = true }
            case .turnRight: if pressed { c.turnRight = true }
            case .thrust: if pressed { c.thrust = true }
            case .reverse: if pressed { c.reverse = true }
            case .afterburner: if pressed { c.afterburner = true }
            case .firePrimary: if pressed { c.firePrimary = true }
            case .fireSecondary: if pressed { c.fireSecondary = true }
            case .selfDestruct: if pressed { c.selfDestruct = true }
            case .none:
                if pressed, !wasHeld {
                    let onDiscrete = onDiscrete
                    DispatchQueue.main.async { onDiscrete(action) }
                }
            }
        }

        if wheelHold?.open == true { c.desiredHeading = nil }
        if selfDestructLatched { c.selfDestruct = true }
        publishWheel()

        input?.controller = c
    }

    private func closeWheel() {
        wheelHold = nil
        selfDestructLatched = false
        publishWheel()
    }

    private func publishWheel() {
        let open = wheelHold.flatMap { $0.open && !$0.cancelled ? $0 : nil }
        updateWheelPump(running: wheelHold?.open == true)
        let id = open?.wheel.id
        let hi = open?.selected
        guard id != publishedWheel.id || hi != publishedWheel.highlighted else { return }
        publishedWheel = (id, hi)
        let wheel = open?.wheel
        DispatchQueue.main.async {
            MainActor.assumeIsolated { ActionWheelState.shared.apply(wheel: wheel, highlighted: hi) }
        }
    }

    private func updateWheelPump(running: Bool) {
        if running, wheelPump == nil {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                if ProcessInfo.processInfo.systemUptime - self.lastPoll > 0.05 { self.poll() }
            }
            RunLoop.main.add(timer, forMode: .common)
            wheelPump = timer
        } else if !running, let timer = wheelPump {
            timer.invalidate()
            wheelPump = nil
        }
    }

    private func setAdaptiveTriggers(flying: Bool) {
        guard let dualSense = GCController.active?.extendedGamepad as? GCDualSenseGamepad else { return }
        for trigger in [dualSense.leftTrigger, dualSense.rightTrigger] {
            if flying {
                trigger.setModeFeedbackWithStartPosition(0.15, resistiveStrength: 0.35)
            } else {
                trigger.setModeOff()
            }
        }
    }

    deinit {
        setAdaptiveTriggers(flying: false)
        NotificationCenter.default.removeObserver(self)
    }
}
