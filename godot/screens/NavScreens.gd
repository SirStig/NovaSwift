# Owns the map and hyperjump visual; all routing and jump rules are the bridge's.
# NOVA_SELFTEST=nav flies a 2-hop route and quits.

extends Node

const GalaxyMap = preload("res://screens/GalaxyMap.gd")
const HyperjumpFx = preload("res://screens/HyperjumpFx.gd")
const RouteMiniMap = preload("res://screens/RouteMiniMap.gd")
const Prefs = preload("res://Prefs.gd")

signal log_message(text: String)
signal arrived(system_name: String)
signal screen_closed

var nova
var _map
var _fx
var _mini


func setup(world) -> void:
	nova = world
	_map = GalaxyMap.new()
	add_child(_map)
	_map.setup(nova)
	_map.message.connect(func(t): log_message.emit(t))
	_map.closed.connect(func(): screen_closed.emit())
	_map.jump_requested.connect(engage_hyperjump)
	_fx = HyperjumpFx.new()
	add_child(_fx)
	_fx.setup(nova)
	_fx.arrived.connect(_on_arrived)
	_mini = RouteMiniMap.new()
	add_child(_mini)
	_mini.setup(nova)


func blocks_flight() -> bool:
	return _map != null and _map.is_open()


func map_pad_outside() -> bool:
	return _map != null and _map.pad_outside()


func process_hotkeys() -> void:
	if Input.is_action_just_pressed("galaxy_map"):
		_map.open()
	elif Input.is_action_just_pressed("hyperjump"):
		engage_hyperjump()
	# snd 152 comes from the bridge.
	if Input.is_action_just_pressed("cycle_hyperspace_link_prev"):
		if nova.cycle_hyperspace_link(false):
			_mini.show_map()
	elif Input.is_action_just_pressed("cycle_hyperspace_link"):
		if nova.cycle_hyperspace_link(true):
			_mini.show_map()
	if Input.is_action_just_pressed("hyperspace_arm"):
		_mini.show_map()
	if not Input.is_key_pressed(KEY_ALT):   # Alt-- is the self-destruct
		if Input.is_action_just_pressed("route_map_zoom_out"):
			if _mini.zoom(true):
				nova.sound_beep(1)
		elif Input.is_action_just_pressed("route_map_zoom_in"):
			if _mini.zoom(false):
				nova.sound_beep(1)
	for m in nova.drain_nav_messages():
		log_message.emit(m)


func open_docked(system_id: int) -> void:
	_map.open_docked(system_id)


func open_gate_picker() -> void:
	_map.open_gate()


func engage_hyperjump() -> void:
	if nova.hyperjump_active():
		return
	# "" = engaged or silent refusal; else status text #29, #10 or #42.
	var refusal: String = nova.begin_hyperjump()
	if refusal == "" and nova.hyperjump_active():
		return
	# autoRoutePlotting turns a refused J into the map, silently.
	if auto_route_enabled():
		_map.open(true)
		return
	if refusal != "":
		nova.sound_beep(4)   # the refused jump sounds snd 153 (0x0044b120)
		log_message.emit(refusal)


static func auto_route_enabled() -> bool:
	return bool(Prefs.get_value("gameplay", "auto_route_plotting"))


func _on_arrived(system_name: String) -> void:
	if nova.nav_route().size() > 0:   # the jump sequence redraws the route map when a route remains
		_mini.show_map()
	arrived.emit(system_name)


var _map_test_frames := -1


func run_selftest_if_requested() -> void:
	if OS.get_environment("NOVA_SELFTEST") == "map":
		# A synthetic click exercises drawing and input (needs a few frames).
		nova.nav_refresh()
		_map.open()
		_map_test_frames = 0
		return
	if OS.get_environment("NOVA_SELFTEST") != "nav":
		return
	var ok := _selftest()
	print("NAV SELFTEST: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)


func _sys_name(id: int) -> String:
	var n: String = nova.nav_system_name(id)
	return n if n != "" else "#%d" % id


func _jump_once() -> bool:
	var tries := 0
	var refusal := ""
	while tries < 3000:
		nova.set_intent(false, false, true, false, false, false, false)
		nova.step(1.0 / 30.0)
		tries += 1
		if tries % 15 == 0:
			refusal = nova.begin_hyperjump()
			if nova.hyperjump_active():
				break
	if not nova.hyperjump_active():
		print("  could not engage after ", tries, " ticks: '", refusal, "'")
		return false
	print("  engaged after ", tries, " ticks")
	var ticks := 0
	while nova.hyperjump_active() and ticks < 6000:
		nova.set_intent(false, false, false, false, false, false, false)
		nova.step(1.0 / 30.0)
		ticks += 1
	var arrival: String = nova.take_jump_arrival()
	print("  jump flew ", ticks, " ticks, arrived: ", arrival)
	return arrival != ""


func _selftest() -> bool:
	nova.nav_refresh()
	var start: int = nova.nav_current_system()
	print("NAV SELFTEST start: ", _sys_name(start), " (", start, ")  jumps=", nova.player_jumps_remaining(),
		" max_hops=", nova.nav_max_jump_hops())
	var rows: PackedFloat32Array = nova.nav_systems()
	var stride: int = nova.nav_stride()
	var seen := 0
	for i in range(0, rows.size(), stride):
		seen += 1
	print("  drawable systems: ", seen, "  links: ", nova.nav_links().size() / 2)

	var links: PackedInt32Array = nova.nav_links()
	var first := -1
	for i in range(0, links.size(), 2):
		if links[i] == start:
			first = links[i + 1]
			break
		if links[i + 1] == start:
			first = links[i]
			break
	if first == -1:
		print("  start system has no drawable links")
		return false
	var second := -1
	for i in range(0, links.size(), 2):
		var other := -1
		if links[i] == first:
			other = links[i + 1]
		elif links[i + 1] == first:
			other = links[i]
		if other != -1 and other != start:
			second = other
			break
	if second == -1:
		print("  no second hop beyond ", first)
		return false

	if not nova.nav_click(first):
		print("  click did not arm ", first)
		return false
	nova.nav_shift_click(second)
	var route: PackedInt32Array = nova.nav_route()
	var names: PackedStringArray = []
	for id in route:
		names.append(_sys_name(id))
	print("  route: ", _sys_name(start), " -> ", " -> ".join(names), "  armed=", nova.nav_route_armed())
	if route.size() != 2:
		return false

	nova.nav_clear_route()
	print("  no-route refusal: '", nova.begin_hyperjump(), "'")
	nova.nav_click(first)
	nova.nav_shift_click(second)

	var fuel_before: int = nova.player_jumps_remaining()
	for hop in 2:
		print("  jump ", hop + 1, " from ", _sys_name(nova.nav_current_system()))
		if not _jump_once():
			return false
		print("  now in ", _sys_name(nova.nav_current_system()), " (", nova.nav_current_system(),
			")  jumps left ", nova.player_jumps_remaining(), "  route left ", nova.nav_route().size())
	var end: int = nova.nav_current_system()
	print("  fuel: ", fuel_before, " -> ", nova.player_jumps_remaining(), " jumps")
	return end == second


func _process(_delta: float) -> void:
	if _map_test_frames < 0:
		return
	_map_test_frames += 1
	if _map_test_frames == 5:
		var links: PackedInt32Array = nova.nav_links()
		var cur: int = nova.nav_current_system()
		var target := -1
		for i in range(0, links.size(), 2):
			if links[i] == cur: target = links[i + 1]
			elif links[i + 1] == cur: target = links[i]
			if target != -1: break
		var pos: Vector2 = _map._to_screen(_map._info[target]["pos"])
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		click.position = pos
		_map._input(click)   # parse_input_event is not delivered headless
	if _map_test_frames == 10:
		print("MAP SELFTEST: size=", _map._canvas.size, " zoom=", _map._zoom, " route=", nova.nav_route(),
			" armed=", nova.nav_route_armed(), " selected=", nova.nav_selected())
		get_tree().quit(0)
