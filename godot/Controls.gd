# Input map: keyboard defaults are the original's table (0x004b4400); pad layout mirrors `PadBindings.defaults`.
# Registered at runtime; `overrides` come from Prefs.gd. LB, RB and Back are also action-wheel triggers.

# preload(), not class_name: headless runs have no global class cache.
extends RefCounted

# Default; `stick_deadzone` is the live setting.
const STICK_DEADZONE := 0.15
static var stick_deadzone := STICK_DEADZONE
# Same floor as the Apple app.
const AIM_THRESHOLD := 0.5
# As GameControllerInput.
const TRIGGER_THRESHOLD := 0.1
# Thrust cone, so a hard sideways turn doesn't fire the engines.
const THRUST_CONE_DEG := 55.0

# Godot also matches a chord's plain key, so polling tests the chord first.
const BINDINGS := {
	"turn_left": {"keys": [KEY_LEFT], "axes": [[JOY_AXIS_LEFT_X, -1.0]]},
	"turn_right": {"keys": [KEY_RIGHT], "axes": [[JOY_AXIS_LEFT_X, 1.0]]},
	"thrust": {"keys": [KEY_UP],
		"axes": [[JOY_AXIS_LEFT_Y, -1.0], [JOY_AXIS_TRIGGER_RIGHT, 1.0]]},
	"reverse": {"keys": [KEY_DOWN],
		"axes": [[JOY_AXIS_LEFT_Y, 1.0], [JOY_AXIS_TRIGGER_LEFT, 1.0]]},
	"afterburner": {"keys": [KEY_Z], "buttons": [JOY_BUTTON_LEFT_STICK]},
	"fire_primary": {"keys": [KEY_SPACE], "buttons": [JOY_BUTTON_A]},
	"fire_secondary": {"keys": [KEY_CTRL], "buttons": [JOY_BUTTON_B]},
	"aim_left": {"axes": [[JOY_AXIS_RIGHT_X, -1.0]]},
	"aim_right": {"axes": [[JOY_AXIS_RIGHT_X, 1.0]]},
	"aim_up": {"axes": [[JOY_AXIS_RIGHT_Y, -1.0]]},
	"aim_down": {"axes": [[JOY_AXIS_RIGHT_Y, 1.0]]},
	# DIK 0x29 is backquote; the manual's Target key is Tab.
	"target_next": {"keys": [KEY_QUOTELEFT, KEY_TAB], "buttons": [JOY_BUTTON_X]},
	"target_prev": {"shift_keys": [KEY_QUOTELEFT, KEY_TAB]},
	"target_escort_next": {"alt_keys": [KEY_QUOTELEFT]},
	"target_nearest": {"alt_keys": [KEY_R]},
	"target_nearest_hostile": {"keys": [KEY_R], "buttons": [JOY_BUTTON_Y]},
	"clear_target": {"keys": [KEY_N], "buttons": [JOY_BUTTON_RIGHT_STICK]},
	"dismiss_message": {"keys": [KEY_ENTER, KEY_KP_ENTER]},
	"cycle_hyperspace_link": {"keys": [KEY_BACKSLASH]},
	"cycle_hyperspace_link_prev": {"shift_keys": [KEY_BACKSLASH]},
	"route_map_zoom_out": {"keys": [KEY_MINUS]},
	"route_map_zoom_in": {"keys": [KEY_EQUAL]},
	"clear_ship_target": {"alt_keys": [KEY_N]},
	# Port-only camera controls, on Alt like eject.
	"cycle_camera_view": {"alt_keys": [KEY_O]},
	"camera_zoom_out": {"keys": [KEY_BRACKETLEFT]},
	"camera_zoom_in": {"keys": [KEY_BRACKETRIGHT]},
	"nav_stellar_1": {"keys": [KEY_1]},
	"nav_stellar_2": {"keys": [KEY_2]},
	"nav_stellar_3": {"keys": [KEY_3]},
	"nav_stellar_4": {"keys": [KEY_4]},
	"secondary_next": {"keys": [KEY_W], "buttons": [JOY_BUTTON_RIGHT_SHOULDER]},
	"secondary_prev": {"alt_keys": [KEY_W], "buttons": [JOY_BUTTON_LEFT_SHOULDER]},
	"clear_secondary": {"keys": [KEY_S]},
	"land": {"keys": [KEY_L], "buttons": [JOY_BUTTON_DPAD_DOWN]},
	"hail_target": {"keys": [KEY_Y], "buttons": [JOY_BUTTON_DPAD_LEFT]},
	"hail_stellar": {"alt_keys": [KEY_Y]},
	"board_target": {"keys": [KEY_B], "buttons": [JOY_BUTTON_DPAD_RIGHT]},
	# Alt-− self-destruct is held 5 s, release aborts.
	"toggle_cloak": {"keys": [KEY_U]},
	"eject": {"alt_keys": [KEY_X]},
	"self_destruct": {"alt_keys": [KEY_MINUS]},
	"recall_fighters": {"keys": []},
	"escort_panel": {"keys": [KEY_E]},
	"escort_attack": {"keys": [KEY_F]},
	"escort_defend": {"keys": [KEY_D]},
	"escort_hold": {"keys": [KEY_V]},
	"escort_formation": {"keys": [KEY_C]},
	"escort_return": {"alt_keys": [KEY_C]},
	"escort_group_1": {"keys": [KEY_1]},
	"escort_group_2": {"keys": [KEY_2]},
	"escort_group_3": {"keys": [KEY_3]},
	"escort_group_4": {"keys": [KEY_4]},
	"escort_group_5": {"keys": [KEY_5]},
	# Launch deliberately isn't d-pad down, which moves the row cursor.
	"trade_sell": {"keys": [KEY_S], "buttons": [JOY_BUTTON_X]},
	"shop_buy_qty": {"keys": [KEY_Q], "buttons": [JOY_BUTTON_Y]},
	"shop_sell_qty": {"keys": [KEY_E], "buttons": [JOY_BUTTON_RIGHT_SHOULDER]},
	"ship_info": {"keys": [KEY_I], "buttons": [JOY_BUTTON_Y]},
	"launch": {"keys": [KEY_L], "buttons": [JOY_BUTTON_B]},
	"galaxy_map": {"keys": [KEY_M], "buttons": [JOY_BUTTON_BACK]},
	"hyperspace_arm": {"keys": [KEY_H]},
	"hyperjump": {"keys": [KEY_J], "buttons": [JOY_BUTTON_DPAD_UP]},
	"player_info": {"keys": [KEY_P]},
	"pause_menu": {"keys": [KEY_ESCAPE], "buttons": [JOY_BUTTON_START]},
	"mission_info": {"keys": [KEY_I]},
	"bbs_accept": {"keys": [KEY_A], "buttons": [JOY_BUTTON_X]},
	"map_cursor_left": {"axes": [[JOY_AXIS_LEFT_X, -1.0]]},
	"map_cursor_right": {"axes": [[JOY_AXIS_LEFT_X, 1.0]]},
	"map_cursor_up": {"axes": [[JOY_AXIS_LEFT_Y, -1.0]]},
	"map_cursor_down": {"axes": [[JOY_AXIS_LEFT_Y, 1.0]]},
	"map_pan_left": {"keys": [KEY_LEFT], "axes": [[JOY_AXIS_RIGHT_X, -1.0]]},
	"map_pan_right": {"keys": [KEY_RIGHT], "axes": [[JOY_AXIS_RIGHT_X, 1.0]]},
	"map_pan_up": {"keys": [KEY_UP], "axes": [[JOY_AXIS_RIGHT_Y, -1.0]]},
	"map_pan_down": {"keys": [KEY_DOWN], "axes": [[JOY_AXIS_RIGHT_Y, 1.0]]},
	"map_zoom_in": {"keys": [KEY_EQUAL, KEY_KP_ADD], "buttons": [JOY_BUTTON_RIGHT_SHOULDER]},
	"map_zoom_out": {"keys": [KEY_MINUS, KEY_KP_SUBTRACT], "buttons": [JOY_BUTTON_LEFT_SHOULDER]},
	"map_select": {"keys": [KEY_ENTER, KEY_KP_ENTER], "buttons": [JOY_BUTTON_A]},
	"map_extend": {"keys": [KEY_E], "buttons": [JOY_BUTTON_Y]},   # Tab / \ now cycle the armed link (0x004a7710)
	"map_auto_route": {"keys": [KEY_T], "buttons": [JOY_BUTTON_X]},
	"map_center": {"keys": [KEY_C], "buttons": [JOY_BUTTON_RIGHT_STICK]},
	"map_find": {"keys": [KEY_F], "buttons": [JOY_BUTTON_LEFT_STICK]},
	"map_close": {"keys": [KEY_ESCAPE], "buttons": [JOY_BUTTON_B, JOY_BUTTON_BACK]},   # Back also closes (it opens the map; an action wheel owns it in flight)
}


const LAYOUT_ORIGINAL := "original"
const LAYOUT_MODERN := "modern"
static var layout := LAYOUT_ORIGINAL

# Only actions differing from BINDINGS; an empty list unbinds.
const MODERN_KEYS := {
	"afterburner": {"keys": [KEY_SHIFT]},
	"fire_secondary": {"keys": [KEY_ENTER]},
	"target_next": {"keys": [KEY_TAB]},
	"dismiss_message": {"keys": []},
	"cycle_hyperspace_link": {"keys": []},
	"cycle_hyperspace_link_prev": {"shift_keys": []},
	"route_map_zoom_out": {"keys": []},
	"route_map_zoom_in": {"keys": []},
	"target_prev": {"shift_keys": []},
	"target_escort_next": {"alt_keys": []},
	"target_nearest": {"keys": [KEY_R], "alt_keys": []},
	"target_nearest_hostile": {"keys": [KEY_T]},
	"clear_target": {"keys": [KEY_U]},
	"clear_ship_target": {"alt_keys": []},
	"escort_formation": {"keys": []},
	"escort_return": {"alt_keys": []},
	"toggle_cloak": {"keys": [KEY_C]},
	"recall_fighters": {"keys": [KEY_G]},
	"player_info": {"keys": []},
	"mission_info": {"keys": []},
	"pause_menu": {"keys": [KEY_ESCAPE, KEY_P]},
}


# Only changed fields are present; analog axes are never rebindable.
static var overrides := {}

# register() strips these from Flight actions; `wheel_taps` records button -> [actions] for the wheel to fire on tap.
static var wheel_triggers: Array = []
const HELD_ACTIONS := ["turn_left", "turn_right", "thrust", "reverse", "afterburner", "fire_primary",
	"fire_secondary", "self_destruct"]
static var wheel_taps: Dictionary = {}

# A key may be held by one action per group only.
const GROUPS := {
	"Flight": ["turn_left", "turn_right", "thrust", "reverse", "afterburner", "fire_primary",
		"fire_secondary", "secondary_next", "secondary_prev", "clear_secondary",
		"target_next", "target_prev", "target_escort_next", "target_nearest_hostile", "target_nearest",
		"clear_target", "clear_ship_target", "nav_stellar_1", "nav_stellar_2", "nav_stellar_3",
		"nav_stellar_4", "cycle_hyperspace_link", "cycle_hyperspace_link_prev", "route_map_zoom_out",
		"route_map_zoom_in", "cycle_camera_view", "camera_zoom_out", "camera_zoom_in", "dismiss_message", "land", "galaxy_map", "hyperspace_arm", "hyperjump", "player_info",
		"mission_info", "pause_menu", "hail_target", "hail_stellar", "board_target",
		"escort_panel", "escort_attack", "escort_defend", "escort_hold", "escort_formation",
		"toggle_cloak", "eject", "self_destruct", "recall_fighters",
		"escort_return", "escort_group_1", "escort_group_2", "escort_group_3",
		"escort_group_4", "escort_group_5"],
	"Docked": ["trade_sell", "shop_buy_qty", "shop_sell_qty", "ship_info", "launch", "bbs_accept"],
	"Galaxy map": ["map_pan_left", "map_pan_right", "map_pan_up", "map_pan_down", "map_zoom_in",
		"map_zoom_out", "map_select", "map_extend", "map_auto_route", "map_center", "map_find", "map_close"],
}

const ACTION_LABELS := {
	"turn_left": "Turn left", "turn_right": "Turn right", "thrust": "Thrust", "reverse": "Reverse / brake",
	"afterburner": "Afterburner", "fire_primary": "Fire primary", "fire_secondary": "Fire secondary",
	"target_nearest": "Target nearest ship", "target_nearest_hostile": "Target nearest hostile",
	"target_next": "Next target", "target_prev": "Previous target", "target_escort_next": "Next escort",
	"clear_target": "Clear travel selection", "dismiss_message": "Dismiss message",
	"cycle_hyperspace_link": "Next hyperspace link", "cycle_hyperspace_link_prev": "Previous hyperspace link",
	"route_map_zoom_out": "Route map: zoom out", "route_map_zoom_in": "Route map: zoom in", "clear_ship_target": "Clear ship target",
	"cycle_camera_view": "Change Camera View", "camera_zoom_in": "Camera Zoom In", "camera_zoom_out": "Camera Zoom Out",
	"nav_stellar_1": "Nav stellar 1", "nav_stellar_2": "Nav stellar 2", "nav_stellar_3": "Nav stellar 3",
	"nav_stellar_4": "Nav stellar 4", "clear_secondary": "Clear secondary", "hyperspace_arm": "Arm route (hyperspace)",
	"secondary_prev": "Previous secondary", "secondary_next": "Next secondary",
	"land": "Land", "galaxy_map": "Galaxy map", "hyperjump": "Hyperjump", "player_info": "Player info",
	"mission_info": "Mission info", "pause_menu": "Pause menu", "hail_target": "Hail target",
	"hail_stellar": "Hail stellar", "board_target": "Board target", "escort_panel": "Escort commands",
	"escort_attack": "Escorts: attack", "escort_defend": "Escorts: defend", "escort_hold": "Escorts: hold",
	"escort_formation": "Escorts: formation", "escort_return": "Escorts: return to hangar",
	"toggle_cloak": "Toggle cloak", "eject": "Eject (escape pod)", "self_destruct": "Self-destruct (hold)",
	"recall_fighters": "Recall fighters",
	"escort_group_1": "Escort group 1", "escort_group_2": "Escort group 2", "escort_group_3": "Escort group 3",
	"escort_group_4": "Escort group 4", "escort_group_5": "Escort group 5",
	"trade_sell": "Sell", "shop_buy_qty": "Buy quantity", "shop_sell_qty": "Sell quantity",
	"ship_info": "Ship info", "launch": "Launch", "bbs_accept": "Accept mission",
	"map_pan_left": "Pan left", "map_pan_right": "Pan right", "map_pan_up": "Pan up", "map_pan_down": "Pan down",
	"map_zoom_in": "Zoom in", "map_zoom_out": "Zoom out", "map_select": "Plot course", "map_extend": "Add hop",
	"map_auto_route": "Auto-route", "map_center": "Recentre", "map_find": "Find system",
	"map_close": "Close map",
}


static func effective(action: String) -> Dictionary:
	var spec: Dictionary = (BINDINGS[action] as Dictionary).duplicate(true)
	if layout == LAYOUT_MODERN and MODERN_KEYS.has(action):
		for field in MODERN_KEYS[action]:
			spec[field] = (MODERN_KEYS[action][field] as Array).duplicate()
	var o: Dictionary = overrides.get(action, {})
	for field in ["keys", "buttons", "alt_keys", "shift_keys"]:
		if o.has(field):
			spec[field] = (o[field] as Array).duplicate()
	return spec


## "" for analog-only actions.
static func group_of(action: String) -> String:
	for g in GROUPS:
		if action in GROUPS[g]:
			return g
	return ""


## An action in the same group holding `code` gets the old binding (swap). Returns it or "".
static func rebind(action: String, field: String, code: int) -> String:
	var group := group_of(action)
	var old: Array = effective(action).get(field, [])
	var swapped := ""
	for other in GROUPS.get(group, []):
		if other == action:
			continue
		var spec := effective(other)
		if code in spec.get(field, []):
			var o: Dictionary = overrides.get(other, {})
			o[field] = old.duplicate()
			overrides[other] = o
			swapped = other
			break
	var mine: Dictionary = overrides.get(action, {})
	mine[field] = [code]
	overrides[action] = mine
	return swapped


static func reset_defaults() -> void:
	overrides.clear()


static func migrate_camera_view_chord() -> void:
	var o: Dictionary = overrides.get("cycle_camera_view", {})
	if o.is_empty():
		return
	if o.get("keys", []) != [KEY_O]:
		return
	if not (o.get("alt_keys", []) as Array).is_empty():
		return
	o.erase("keys")
	o["alt_keys"] = [KEY_O]
	overrides["cycle_camera_view"] = o


static func describe_keys(action: String) -> String:
	var spec := effective(action)
	var parts: Array[String] = []
	for k in spec.get("keys", []):
		parts.append(OS.get_keycode_string(k))
	for k in spec.get("alt_keys", []):
		parts.append("Alt+" + OS.get_keycode_string(k))
	for k in spec.get("shift_keys", []):
		parts.append("Shift+" + OS.get_keycode_string(k))
	return " / ".join(parts) if not parts.is_empty() else "—"


## "" when unbound, as the original (STR# 2002 #24-28).
static func first_key_name(action: String) -> String:
	var spec: Dictionary = effective(action)
	for k in spec.get("keys", []):
		return OS.get_keycode_string(int(k))
	for k in spec.get("alt_keys", []):
		return "Alt+" + OS.get_keycode_string(int(k))
	for k in spec.get("shift_keys", []):
		return "Shift+" + OS.get_keycode_string(int(k))
	return ""


const _BUTTON_NAMES := {
	JOY_BUTTON_A: "A", JOY_BUTTON_B: "B", JOY_BUTTON_X: "X", JOY_BUTTON_Y: "Y",
	JOY_BUTTON_BACK: "Back", JOY_BUTTON_GUIDE: "Guide", JOY_BUTTON_START: "Start",
	JOY_BUTTON_LEFT_STICK: "L3", JOY_BUTTON_RIGHT_STICK: "R3",
	JOY_BUTTON_LEFT_SHOULDER: "LB", JOY_BUTTON_RIGHT_SHOULDER: "RB",
	JOY_BUTTON_DPAD_UP: "D-pad up", JOY_BUTTON_DPAD_DOWN: "D-pad down",
	JOY_BUTTON_DPAD_LEFT: "D-pad left", JOY_BUTTON_DPAD_RIGHT: "D-pad right",
}


static func button_name(button: int) -> String:
	return _BUTTON_NAMES.get(button, "Button %d" % button)


static func describe_buttons(action: String) -> String:
	var spec := effective(action)
	var parts: Array[String] = []
	for b in spec.get("buttons", []):
		parts.append(button_name(b))
	for axis_pair in spec.get("axes", []):
		match int(axis_pair[0]):
			JOY_AXIS_TRIGGER_RIGHT: parts.append("RT")
			JOY_AXIS_TRIGGER_LEFT: parts.append("LT")
			JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y: parts.append("L-stick")
			JOY_AXIS_RIGHT_X, JOY_AXIS_RIGHT_Y: parts.append("R-stick")
	return " / ".join(parts) if not parts.is_empty() else "—"


static func active_wheel_triggers() -> Array:
	var out: Array = []
	for t in wheel_triggers:
		var held := false
		for a in HELD_ACTIONS:
			if int(t) in effective(a).get("buttons", []):
				held = true
				break
		if not held:
			out.append(int(t))
	return out


static func stick_cone_blocks(action: String) -> bool:
	var spec: Dictionary = effective(action)
	var stick_signs: Array = []
	for pair in spec.get("axes", []):
		if int(pair[0]) == JOY_AXIS_LEFT_Y:
			stick_signs.append(float(pair[1]))
	if stick_signs.is_empty():
		return false
	for key in spec.get("keys", []) + spec.get("alt_keys", []) + spec.get("shift_keys", []):
		if Input.is_physical_key_pressed(key):
			return false
	var cone: float = tan(deg_to_rad(THRUST_CONE_DEG))
	var sideways := false   # some pad's left stick is pushed this way but outside the cone
	for pad: int in Input.get_connected_joypads():
		for button in spec.get("buttons", []):
			if Input.is_joy_button_pressed(pad, button):
				return false
		for pair in spec.get("axes", []):
			var axis: int = int(pair[0])
			var along: float = Input.get_joy_axis(pad, axis) * float(pair[1])
			if axis == JOY_AXIS_LEFT_Y:
				if along > stick_deadzone:
					if absf(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X)) <= along * cone:
						return false
					sideways = true
			elif axis == JOY_AXIS_TRIGGER_LEFT or axis == JOY_AXIS_TRIGGER_RIGHT:
				if along > TRIGGER_THRESHOLD:
					return false
			elif along > stick_deadzone:
				return false
	return sideways   # held by nothing physical we can see (Input.action_press, touch): never block


static func register() -> void:
	wheel_taps = {}
	var live_triggers: Array = active_wheel_triggers()
	for action in BINDINGS:
		if InputMap.has_action(action):
			InputMap.erase_action(action)
		var trigger_only := true
		var spec: Dictionary = effective(action)
		for axis_pair in spec.get("axes", []):
			if axis_pair[0] != JOY_AXIS_TRIGGER_LEFT and axis_pair[0] != JOY_AXIS_TRIGGER_RIGHT:
				trigger_only = false
		InputMap.add_action(action, TRIGGER_THRESHOLD if trigger_only and spec.has("axes") else stick_deadzone)
		for key in spec.get("keys", []):
			var k := InputEventKey.new()
			k.physical_keycode = key
			InputMap.action_add_event(action, k)
		for key in spec.get("alt_keys", []):
			var ak := InputEventKey.new()
			ak.physical_keycode = key
			ak.alt_pressed = true
			InputMap.action_add_event(action, ak)
		for key in spec.get("shift_keys", []):
			var sk := InputEventKey.new()
			sk.physical_keycode = key
			sk.shift_pressed = true
			InputMap.action_add_event(action, sk)
		for button in spec.get("buttons", []):
			if int(button) in live_triggers and action in GROUPS["Flight"]:
				var taps: Array = wheel_taps.get(int(button), [])
				taps.append(action)
				wheel_taps[int(button)] = taps
				continue
			var b := InputEventJoypadButton.new()
			b.device = -1   # any connected pad
			b.button_index = button
			InputMap.action_add_event(action, b)
		for axis_pair in spec.get("axes", []):
			var m := InputEventJoypadMotion.new()
			m.device = -1
			m.axis = axis_pair[0]
			m.axis_value = axis_pair[1]
			InputMap.action_add_event(action, m)
	_register_ui_pad_buttons()


## Godot's ui_accept/ui_cancel have no pad button; flight never reads ui_*.
static func _register_ui_pad_buttons() -> void:
	for pair in [["ui_accept", JOY_BUTTON_A], ["ui_cancel", JOY_BUTTON_B]]:
		var action: String = pair[0]
		var button: int = pair[1]
		var present := false
		for e in InputMap.action_get_events(action):
			if e is InputEventJoypadButton and (e as InputEventJoypadButton).button_index == button:
				present = true
		if not present:
			var b := InputEventJoypadButton.new()
			b.device = -1
			b.button_index = button
			InputMap.action_add_event(action, b)


## Compass radians, 0 = up, clockwise; NAN inside the threshold.
static func aim_heading() -> float:
	var v := Input.get_vector("aim_left", "aim_right", "aim_up", "aim_down", 0.0)
	if v.length() < AIM_THRESHOLD:
		return NAN
	return atan2(v.x, -v.y)


static func pad_connected() -> bool:
	return not Input.get_connected_joypads().is_empty()
