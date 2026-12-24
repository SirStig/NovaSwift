import Foundation
import NovaSwiftEngine

/// Each source keeps its own intent; `intent` OR-merges them.
final class InputController {
    var keyboard = ControlIntent()
    var touch = ControlIntent()
    var controller = ControlIntent()
    var mouse = ControlIntent()
    var tilt = ControlIntent()

    var intent: ControlIntent {
        ControlIntent.combined(keyboard, touch, controller, mouse, tilt)
    }

    /// 0x004b68d0: a key still down reads as up until its next key-down.
    func flushKeyboard() { keyboard = ControlIntent() }

    func reset() {
        keyboard = ControlIntent(); touch = ControlIntent()
        controller = ControlIntent(); mouse = ControlIntent(); tilt = ControlIntent()
    }


    func setKeyTurnLeft(_ on: Bool) { keyboard.turnLeft = on }
    func setKeyTurnRight(_ on: Bool) { keyboard.turnRight = on }
    func setKeyThrust(_ on: Bool) { keyboard.thrust = on }
    func setKeyReverse(_ on: Bool) { keyboard.reverse = on }
    func setKeyFire(_ on: Bool) { keyboard.firePrimary = on }

    @discardableResult
    func handleKeyChar(_ c: Character, pressed: Bool) -> Bool {
        switch c {
        case "a", "A": keyboard.turnLeft = pressed; return true
        case "d", "D": keyboard.turnRight = pressed; return true
        case "w", "W": keyboard.thrust = pressed; return true
        case "s", "S": keyboard.reverse = pressed; return true
        case " ": keyboard.firePrimary = pressed; return true
        default: return false
        }
    }
}
