# Controller support

Any extended gamepad works (Xbox, PlayStation, MFi, most Bluetooth pads). It is optional on
macOS, iOS and iPadOS, and required on tvOS.

| Control | In flight | In menus |
|---|---|---|
| Left stick | Turn, thrust, reverse (fixed) | Move the cursor |
| Right stick | Absolute aim (fixed) | Scroll or pan |
| D-pad | Jump, land, hail, board | Snap to the next button |
| A | Fire primary | Press |
| B | Fire secondary | Back |
| Menu | Game menu | Default button |
| Triggers | Throttle | Zoom the star map |
| LB / RB / Options | Tap: bound action. Hold: action wheel | Cursor keys as bound |

Buttons other than the sticks can be rebound on the Controls screen.

## Action wheels

Hold the trigger button, flick the right stick to a slot, release. B cancels. A release within
0.22 s without moving the stick is a tap and does the button's normal action. The game pauses
while a wheel is open unless you turn that off in Settings > Controls.

| Wheel | Trigger | Contents |
|---|---|---|
| Combat & Fleet | LB | Cloak, escort orders, fighters, eject, self-destruct |
| Targeting & Nav | RB | Targets, nav points, hail planet, hyperspace destination, autopilot |
| Info & View | Options (Back on Godot) | Player, mission and ship info, camera, zoom, pause |

Self-destruct picked from a wheel stays on until any button is pressed.

Triggers and slots (4 to 12) can be edited in the controller settings. The editor warns if an
action is no longer reachable from the pad.

## The UI cursor

For developers. `app/NovaSwift/Input/ControllerCursor.swift` is a registry of drawn frames, not
a hit test. A control that does not register cannot be pressed with a pad:

- Use `.cursorClickable`, `CursorButton`, the Nova button styles and the `NovaFormControls`
  wrappers. Stock SwiftUI `Toggle`, `Picker`, `Slider`, `onTapGesture` and `contextMenu` register
  nothing.
- Sheets need `.cursorHost()`. In-hierarchy overlays need `.cursorModal()`.
- Use `.novaAlert` instead of system alerts.
- `.cursorCancel` and `.cursorDefault` set a screen's B and Menu actions.
- Shift-Cmd-D with the UI debug overlay outlines every hit frame.

The Godot side is `godot/ui/PadCursor.gd` and `godot/ActionWheels.gd`.
