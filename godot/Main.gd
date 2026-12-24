# Godot frontend over the Swift engine via NovaSwiftGodot. Swift owns all game state; this script only draws.
# Without EV Nova data (NOVA_DATA_DIR or data/base/) only Data Setup shows.

extends Node2D

const Controls = preload("res://Controls.gd")
const Prefs = preload("res://Prefs.gd")                      # user://settings.cfg
const Shell = preload("res://screens/Shell.gd")              # main menu, settings, pause, data setup
const NavScreens = preload("res://screens/NavScreens.gd")   # galaxy map + hyperjump
const Interactions = preload("res://screens/Interactions.gd")   # hail, board/plunder, escorts
const GameAudio = preload("res://audio/GameAudio.gd")          # snd playback (voice pool)
const BrightnessVeil = preload("res://ui/BrightnessVeil.gd")      # Preferences brightness (gamma veil)
const StoryScreens = preload("res://screens/StoryScreens.gd") # story texts, mission offers, Player/Mission Info
const Spaceport = preload("res://screens/Spaceport.gd")     # landing, trade, outfitter, shipyard
const ClassicTheme = preload("res://ui/classic/ClassicTheme.gd")   # Classic UI kit (original ïntf HUD, DLOG/DITL dialogs)
const AuthenticHUD = preload("res://ui/classic/AuthenticHUD.gd")
const DevTools = preload("res://debug/DevTools.gd")           # Debug suite (console, tools, bug report)
const ActionWheel = preload("res://ui/ActionWheel.gd")         # hold-a-button radial menus (ActionWheels.gd)
const DescMovie = preload("res://ui/DescMovie.gd")             # dësc movies (gate / wormhole entry)
const FlightRenderer = preload("res://flight/FlightRenderer.gd")   # the world drawn on screen (godot/flight/)

var _dev: Node               # DevTools: debug suite host (always captures the log)
var _shell: Node             # Shell: menus around the game (see screens/Shell.gd)

var nova                     # NovaWorld (from the NovaSwiftGodot GDExtension)
var _has_data := false
var _nav: Node               # NavScreens: galaxy map screen + hyperjump visual
var _interact: Node          # Interactions: hail / plunder / escort dialogs
var _audio: Node             # GameAudio: drains the bridge's sound cues every frame

var _story: Node            # StoryScreens: story text / offer dialogs, Player + Mission Info
var _spaceport: Node         # Spaceport: the whole docked UI
var _flight: Node2D          # FlightRenderer: stellars, ships, shots, effects, camera, starfield

# So the button that launched you (pad B) doesn't also fire a missile.
var _suppressed := {}

# One line, replaced outright; lasts 0xf0 raw sim calls, fades over 0.6 s.
var _log: Array = []
const LOG_MAX_LINES := 1
const LOG_LIFETIME := 5.0
const LOG_FADE := 0.6
const MESSAGE_LINE_H := 26.0     # the original's message rect is one 26 px line (0x0087550b)
const MESSAGE_PAD_LEFT := 16.0
const MESSAGE_PAD_RIGHT := 50.0  # + the status-bar sidebar
const MESSAGE_PAD_BOTTOM := 8.0
const MESSAGE_FONT_SIZE := 14    # NovaFont .hud base size

var _death_timer := -1.0              # game over: seconds until the main menu (the wreck plays out first)

const COLOR_PLAYER := Color(0.55, 0.85, 1.0)

const BODY_COLORS := [
	Color(0.45, 0.7, 0.5),
	Color(0.6, 0.6, 0.65),
	Color(0.5, 0.75, 1.0),
	Color(0.8, 0.5, 1.0),
	Color(0.9, 0.35, 0.3),
]
# 0 hostile, 1 neutral, 2 friendly/escort, 3 disabled, 4 self.
const RELATIONSHIP_COLORS := [
	Color(0.95, 0.25, 0.25),
	Color(0.35, 0.55, 0.95),
	Color(0.35, 0.9, 0.45),
	Color(0.55, 0.55, 0.6),
	COLOR_PLAYER,
]

const RADAR_CENTER_MARGIN := Vector2(120, 120)
const RADAR_PIXEL_RADIUS := 90.0
const RADAR_WORLD_RANGE := 4500.0   # matches the Apple app's own client-side radarRange

# The original doesn't narrate deaths, docking or launches.


## Callbacks bail until _ready() completes, so a half-built Main doesn't spam errors.
var _alive := false


func _ready() -> void:
	var hud := Label.new()   # the top-left dev status line (_update_top_label); Classic hides it
	hud.name = "HUD"
	hud.offset_left = 12.0
	hud.offset_top = 8.0
	hud.offset_right = 640.0
	hud.offset_bottom = 80.0
	hud.visible = false
	add_child(hud)
	_ready_game()
	# A runtime error in _ready_game aborts it and leaves fields null.
	_alive = nova != null and _flight != null and _audio != null and _nav != null and _interact != null \
		and _spaceport != null and _story != null and _shell != null and _dev != null and _wheel != null
	if not _alive:
		hud.visible = false
		_report_boot_failure()


func _report_boot_failure() -> void:
	var watch: Node = get_tree().root.get_node_or_null("ErrorWatch")
	var detail := "Main.gd _ready() did not finish; some systems were not created."
	if watch != null and watch.has_method("show_fatal"):
		watch.call("show_fatal", {
			"title": "NovaSwift couldn't finish starting",
			"message": "The game started but one of its parts failed while setting up, so it can't run safely.",
			"hints": ["This is almost always a bug or a damaged install; reinstalling the game files usually fixes the latter.", "Your pilots and settings are untouched."],
			"detail": detail,
			"errors": true,
			"retry": true,
		})
	else:
		push_error("NovaSwift: " + detail)


func recover_to_menu() -> void:
	if not _alive:
		get_tree().change_scene_to_file("res://Boot.tscn")
		return
	_pressing = false
	_shell.call("_open_main_menu")


func _ready_game() -> void:
	if not ClassDB.class_exists("NovaWorld"):
		push_error("NovaWorld class not found — is godot/bin/ built? See scripts/build-gdextension.sh")
		return
	Prefs.load_all()      # rebinds + dead zone must be in before register()
	Controls.register()
	Prefs.apply_video()
	nova = ClassDB.instantiate("NovaWorld")
	add_child(nova)
	_flight = FlightRenderer.new()
	add_child(_flight)
	_flight.setup(nova)
	_audio = GameAudio.new()
	add_child(_audio)
	_audio.setup(nova)
	Prefs.apply_audio(_audio)
	add_child(BrightnessVeil.new())   # the original Preferences brightness arrows (Package C2)

	_nav = NavScreens.new()
	add_child(_nav)
	_nav.setup(nova)
	if nova.has_method("set_gate_transport_deferred"):
		nova.set_gate_transport_deferred(true)   # wormholes wait for the entry movie (_on_land)
	_nav.log_message.connect(_push_log)
	_nav.screen_closed.connect(_suppress_held)
	_nav.arrived.connect(func(_n): _refresh_flight())

	_interact = Interactions.new()
	add_child(_interact)
	_interact.setup(nova)
	_interact.log_message.connect(_push_log)
	_interact.screen_closed.connect(_suppress_held)

	_spaceport = Spaceport.new()
	add_child(_spaceport)
	_spaceport.setup(nova)
	_spaceport.launch_requested.connect(_on_launch)
	_spaceport.command_window.connect(_on_docked_command)

	_story = StoryScreens.new()   # after the spaceport: its dialogs sit above and take input first
	add_child(_story)
	_story.setup(nova)
	_story.log_message.connect(_push_log)
	_story.screen_closed.connect(_suppress_held)
	_story.close_spaceport_screen.connect(_spaceport.story_close_screen)
	_story.forced_launch.connect(_on_launch)
	_story.command_window.connect(_on_docked_command)
	get_viewport().size_changed.connect(_sync_story_view)
	_sync_story_view()

	_shell = Shell.new()
	add_child(_shell)
	_shell.setup(nova, _audio)
	_shell.data_loaded.connect(func(_dir): _has_data = true)
	_shell.pilot_chosen.connect(_on_pilot_chosen)
	_shell.resumed.connect(_suppress_held)
	_shell.player_info_requested.connect(func(): _story.open_info("general"))

	_dev = DevTools.new()
	add_child(_dev)
	_dev.setup(nova, Callable(self, "_dbg_to_screen"))
	_dev.flight_live = func() -> bool:
		return nova != null and _shell != null and _nav != null and _interact != null and _story != null and _spaceport != null \
			and not _shell.in_menu() and not _shell.is_paused() and not nova.is_landed() \
			and not _spaceport.is_open() and not _nav.blocks_flight() and not _interact.blocks_flight() and not _story.blocks_flight()

	_wheel = ActionWheel.new()   # action wheels: LB / RB / Back hold -> radial menu (taps re-fired on release)
	add_child(_wheel)
	_wheel.escort_panel_open = func() -> bool: return nova.escort_panel_open()
	_wheel.right_inset = func() -> float: return _hud_bar_width()
	_wheel.avoid_rect = func(vp: Vector2) -> Rect2: return message_rect(vp)
	_wheel.fired.connect(func(a: String) -> void:
		if a == "pause_menu" and _can_pause():
			_shell.open_pause())
	_wheel.cancelled.connect(func() -> void: _suppressed["fire_secondary"] = true)   # B cancels; it must not fire the secondary

	_start_world()
	_nav.run_selftest_if_requested()


func _dbg_to_screen(w: Vector2) -> Vector2:
	return _flight.world_to_screen(w)


func _sync_story_view() -> void:
	if nova == null:
		return
	var sz := get_viewport_rect().size
	nova.set_story_view_size(sz.x, sz.y)


func _start_world() -> void:
	if OS.get_environment("NOVA_SKIP_PILOT_MENU") != "":
		var data_dir: String = Prefs.find_data(nova)
		if data_dir != "":
			_has_data = true
			print("NOVA Swift: loaded data from ", data_dir)
			nova.make_world(-1)
			_refresh_flight()
			return
		print("NOVA Swift: no data found — showing data setup")
	_shell.start_async()   # the data loads on a worker thread behind the loading screen


func _on_pilot_chosen() -> void:
	if not nova.make_world(-1):
		push_error("NOVA Swift: could not build a world from the loaded data")
		_shell.call("_open_main_menu")   # back to the menu rather than flying an empty world
		return
	_suppress_held()
	_refresh_flight()


func _unhandled_input(event: InputEvent) -> void:
	if not _alive:
		return   # bridge missing / half-built: no game to drive
	if event.is_action_pressed("pause_menu") and _can_pause():
		get_viewport().set_input_as_handled()
		_shell.open_pause()
	elif event is InputEventMouseButton and _can_pause() and (_dev == null or not _dev.captures_input()):
		var world_pos: Vector2 = _flight.screen_to_world(event.position)
		if event.button_index == MOUSE_BUTTON_RIGHT and event.pressed and _dev_wants_pointer():
			get_viewport().set_input_as_handled()
			var pick := _dbg_pick(world_pos)
			_dev.show_context(pick, event.position)
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed and _dev_wants_pointer():
			get_viewport().set_input_as_handled()
			_pressing = true
			_press_at = Time.get_ticks_msec()
			_press_screen = event.position
			_press_world = world_pos
			_press_menu = false
		elif event.button_index == MOUSE_BUTTON_LEFT and not event.pressed and _pressing:
			get_viewport().set_input_as_handled()
			var menu := _press_menu
			_pressing = false
			if not menu:
				nova.click_select(_press_world.x, _press_world.y)
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			nova.click_select(world_pos.x, world_pos.y)


func _dev_wants_pointer() -> bool:
	return _dev != null and _dev.debug_enabled() and nova.has_method("dbg_pick") and not _dev.captures_input()


func _dbg_pick(world_pos: Vector2) -> Dictionary:
	var parsed = JSON.parse_string(nova.dbg_pick(world_pos.x, world_pos.y))
	return parsed if parsed is Dictionary else {}


func _dev_hold() -> void:
	if not _pressing:
		return
	if not _can_pause() or not _dev_wants_pointer():
		_pressing = false
		return
	if _press_menu or Time.get_ticks_msec() - _press_at < LONG_PRESS_MS:
		return
	var pick := _dbg_pick(_press_world)
	var kind := str(pick.get("kind", ""))
	if kind == "ship" or kind == "stellar":
		_press_menu = true
		_dev.show_context(pick, _press_screen)


func _can_pause() -> bool:
	return nova != null and _shell != null and not _shell.in_menu() and not _shell.is_paused() \
		and not nova.is_landed() and not _spaceport.is_open() \
		and not _nav.blocks_flight() and not _interact.blocks_flight() and not nova.story_blocks_flight()


# Quitting saves only while landed, an original save point.
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and _alive and _shell != null and not _shell.in_menu() and _has_data:
		nova.pilot_autosave("backgroundLanded" if nova.is_landed() else "background")


func _refresh_flight() -> void:
	_flight.has_data = _has_data
	_flight.reset_world()


func _hud_bar_width() -> float:
	if _has_data and ClassicTheme.classic("hud") and _classic_hud != null:
		return _classic_hud.get_child(0).bar_width(get_viewport_rect().size)
	return 0.0


func _flight_frame(delta: float, sim_ran: bool) -> void:
	_flight.has_data = _has_data
	_flight.set_active(true)
	_flight.frame(delta, _hud_bar_width(), sim_ran)


var _wheel: Node = null   # ui/ActionWheel.gd
var _pressing := false
var _press_at := 0
var _press_screen := Vector2.ZERO
var _press_world := Vector2.ZERO
var _press_menu := false
const LONG_PRESS_MS := 450

func _process(delta: float) -> void:
	if not _alive:
		return
	if _wheel != null:
		_wheel.live = false   # re-asserted below only in plain flight
	_cursor_state(false)   # menus / docked / pause / dialogs / map: the pad cursor may run (flight re-suppresses it below)
	_dev_hold()
	if _shell.in_menu():
		$HUD.visible = false
		_flight.set_active(false)
		return
	if _shell.is_paused():
		# With other players the sim keeps stepping so the authority keeps serving snapshots.
		if _net_background_step(delta):
			_drain_events_to_log(0.0)
		return

	for action in _suppressed.keys():
		if not Input.is_action_pressed(action):
			_suppressed.erase(action)

	var hud: Label = $HUD
	if nova.is_landed():
		# The HUD label is a Control child drawing over _draw, so hide it.
		hud.visible = false
		_flight.set_active(false)
		if not _spaceport.is_open():
			_spaceport.open()   # screens/Spaceport.gd owns input while docked
		_spaceport.set_reserved_right(_classic_bar_width())
		_flight.prewarm_step(4.0)   # warm the launch system's art while docked (off-thread decode, budgeted upload)
		var ns: Node = get_node_or_null("/root/NetService")
		if ns != null and ns.has_method("wants_landed_sim") and ns.wants_landed_sim():
			nova.net_landed_step(delta)   # multiplayer: the shared world keeps ticking under the spaceport
		_drain_events_to_log(0.0)   # docked: the sim (and the status line's clock) is stopped
		queue_redraw()
		return

	if _spaceport.is_open():
		_spaceport.close()
	hud.visible = not (_has_data and ClassicTheme.classic("hud"))

	if _nav.blocks_flight() or _interact.blocks_flight() or _story.blocks_flight():   # map / hail / plunder dialog up: sim paused
		_net_background_step(delta)   # (in a multiplayer session the sim keeps running, controls idle)
		_flight_frame(0.0, false)
		_drain_events_to_log(0.0)   # map / dialog up: the sim is paused, so is the message clock
		queue_redraw()
		return

	if _dev != null and _dev.captures_input():   # debug suite up: keys belong to it, the sim keeps running
		nova.set_intent(false, false, false, false, false, false, false)
		nova.step(delta)
		_flight_frame(delta, true)
		_drain_events_to_log(delta)
		queue_redraw()
		return

	_cursor_state(true)   # plain flight: A fires, so the gamepad UI cursor stands down
	if _wheel != null:
		_wheel.live = true   # the wheel is live in plain flight, paused or not (pausing must not close it)
		if _wheel.pausing():   # an action wheel is open: the sim holds still (Prefs [wheels] pause)
			_flight_frame(0.0, false)
			_drain_events_to_log(0.0)
			queue_redraw()
			return
	var thrust: bool = _held("thrust") and not Controls.stick_cone_blocks("thrust")
	var reverse: bool = _held("reverse") and not Controls.stick_cone_blocks("reverse")
	nova.set_intent(_held("turn_left"), _held("turn_right"), thrust, reverse,
		_held("afterburner"), _held("fire_primary"), _held("fire_secondary"))
	nova.set_self_destruct(_held("self_destruct"))   # Alt-−, held: the five-second countdown
	var aim: float = Controls.aim_heading()
	if _wheel != null and _wheel.is_open():
		aim = NAN   # an open wheel owns the right stick (it picks a slot, it doesn't aim)
	nova.set_aim_heading(not is_nan(aim), 0.0 if is_nan(aim) else aim)
	nova.step(delta)
	_check_game_over(delta)

	_flight_frame(delta, true)
	if nova.hyperjump_active():
		_flight.prewarm_step(3.0)   # the destination's art, uploaded a few ms a frame during the jump
	_process_hotkeys()
	_clear_cannot_jump_overlays()
	_drain_events_to_log(delta)
	_update_top_label()
	queue_redraw()


func _net_background_step(delta: float) -> bool:
	var ns: Node = get_node_or_null("/root/NetService")
	if ns == null or not ns.has_method("wants_background_sim") or not ns.wants_background_sim():
		return false
	nova.set_intent(false, false, false, false, false, false, false)
	nova.step(delta)
	return true


func _cursor_state(flying: bool) -> void:
	var pc: Node = get_node_or_null("/root/PadCursor")
	if pc == null:
		return
	pc.set_suppressed("flight", flying)
	pc.set_suppressed("map", _nav != null and _nav.blocks_flight() and not _nav.map_pad_outside())
	pc.set_suppressed("intro", _shell != null and _shell.intro != null)


func _on_docked_command(kind: String) -> void:
	match kind:
		"map":
			var id := -1
			if nova.has_method("mission_map_preselect"):
				id = int(nova.mission_map_preselect())
			_nav.open_docked(id)
		"player":
			_story.open_info("general")
		"missions":
			var rows = JSON.parse_string(nova.mission_list())
			if rows is Array and not rows.is_empty():
				_story.open_info("missions")


func _on_launch() -> void:
	if nova.launch():
		_suppress_held()
		_refresh_flight()


func _update_top_label() -> void:
	var hud: Label = $HUD
	var mode := "real data" if _has_data else "no data"
	var ship_name := ""
	if _has_data:
		ship_name = nova.ship_type_name(nova.player_ship_type())
	hud.text = "NOVA Swift — Godot · %s%s · ships %d\n" % [
			mode, ("  ·  " + ship_name) if ship_name != "" else "", nova.ship_count(),
		] \
		+ ("L-stick fly · R-stick aim · A/B fire · X/Y target · LB/RB weapon · L3 burn · D-pad ↓ land"
			if Controls.pad_connected() else _keyboard_hint())


func _keyboard_hint() -> String:
	var parts := [
		"%s/%s/%s/%s fly" % [Controls.describe_keys("turn_left"), Controls.describe_keys("turn_right"),
			Controls.describe_keys("thrust"), Controls.describe_keys("reverse")],
		"%s burn" % Controls.describe_keys("afterburner"),
		"%s fire" % Controls.describe_keys("fire_primary"),
		"%s secondary" % Controls.describe_keys("fire_secondary"),
		"%s target" % Controls.describe_keys("target_next"),
		"%s switch weapon" % Controls.describe_keys("secondary_next"),
		"%s land" % Controls.describe_keys("land"),
	]
	return " · ".join(parts)


# Godot matches a chord's plain key too, so test the chord first.
func _chord(chord: String, plain: String) -> String:
	if Input.is_action_just_pressed(chord):
		return "chord"
	if Input.is_action_just_pressed(plain):
		return "plain"
	return ""


# 0x0044b120: new target snd 152, none snd 153, clear snd 150; the bridge raises them.
func _process_hotkeys() -> void:
	if Input.is_action_just_pressed("target_prev"):
		nova.cycle_target(true, false)
	elif Input.is_action_just_pressed("target_escort_next"):
		nova.cycle_target(false, true)
	elif Input.is_action_just_pressed("target_next"):
		nova.cycle_target(false, false)
	match _chord("target_nearest", "target_nearest_hostile"):
		"chord": nova.select_nearest_engaged()
		"plain": nova.select_nearest_hostile_threat()
	match _chord("clear_ship_target", "clear_target"):
		"chord": nova.clear_ship_target()
		"plain": _clear_target()
	if Input.is_action_just_pressed("dismiss_message"):
		_log.clear()   # Return: dismiss the status-bar message (slot 0x06)
	if Input.is_action_just_pressed("cycle_camera_view"):
		_cycle_camera_view()
	if Input.is_action_just_pressed("camera_zoom_in") or Input.is_action_just_pressed("camera_zoom_out"):
		var z := float(Prefs.get_value("graphics", "camera_zoom"))
		z *= (1.0 / 1.15) if Input.is_action_just_pressed("camera_zoom_in") else 1.15
		Prefs.set_value("graphics", "camera_zoom", clampf(z, 0.5, 2.5))
		_flight.refresh_settings()
	if Input.is_action_just_pressed("clear_secondary"):
		nova.clear_secondary_weapon()
	if Input.is_action_just_pressed("secondary_prev"):
		_log_weapon_switch(nova.cycle_secondary_weapon(false))
	elif Input.is_action_just_pressed("secondary_next"):
		_log_weapon_switch(nova.cycle_secondary_weapon(true))
	if Input.is_action_just_pressed("land"):
		_on_land()
	if Input.is_action_just_pressed("toggle_cloak"):
		nova.toggle_cloak()
	if Input.is_action_just_pressed("eject"):
		nova.request_eject()
	if Input.is_action_just_pressed("recall_fighters"):
		nova.recall_fighters()
	if Input.is_action_just_pressed("hyperspace_arm"):
		nova.hyperspace_arm()
	_nav.process_hotkeys()   # M map, J hyperjump
	_interact.process_hotkeys()   # Y hail, B board, escort panel + orders
	_story.process_hotkeys()      # P Player Info, I Mission Info
	if not nova.escort_panel_open():
		for i in 4:
			if Input.is_action_just_pressed("nav_stellar_%d" % (i + 1)):
				nova.select_nav_stellar(i)


# N clears the travel selection only; the modern layout also drops the ship target.
func _clear_target() -> void:
	if Controls.layout == Controls.LAYOUT_MODERN:
		nova.clear_player_target()
	nova.clear_travel_selection()


# Two presses: the first requests clearance, the second lands. On a gate, Land uses it.
func _on_land() -> void:
	var r = JSON.parse_string(nova.press_land())
	var result: String = r.get("result", "none") if r is Dictionary else "none"
	match result:
		"landed":
			_suppress_held()
		"gate":
			_suppress_held()
			_nav.open_gate_picker()
		"wormhole":
			# 0x00456ca0.
			_suppress_held()
			var ms: int = int(r.get("movie_desc", -1))
			DescMovie.play_gate(self, ms, func():
				if nova.has_method("wormhole_enter_pending"):
					nova.wormhole_enter_pending()
				_suppress_held())


func _held(action: String) -> bool:
	return Input.is_action_pressed(action) and not _suppressed.has(action)


func _pressed(action: String) -> bool:
	return Input.is_action_just_pressed(action) and not _suppressed.has(action)


# Pad A is both fire and buy, B both launch and missile.
func _suppress_held() -> void:
	for action in Controls.BINDINGS:
		if Input.is_action_pressed(action):
			_suppressed[action] = true


func _log_weapon_switch(new_name: String) -> void:
	pass   # Apple posts nothing on a weapon switch; the readout shows it


# FL-23 (0x0044aa70): engaging a jump clears STR# 2002 #42, #36, #30, #31.
var _cannot_jump_texts: Array = []

func _clear_cannot_jump_overlays() -> bool:
	if _log.is_empty() or not nova.hyperjump_active():
		return false
	if _cannot_jump_texts.is_empty():
		var strs: PackedStringArray = nova.classic_strings(2002)
		for n in [42, 36, 30, 31]:
			if n - 1 < strs.size() and strs[n - 1] != "":
				_cannot_jump_texts.append(strs[n - 1].replace("\r", " ").replace("\n", " "))
	if _cannot_jump_texts.has(str(_log[0]["text"])):
		_log.clear()
		return true
	return false


func _push_log(text: String) -> void:
	var line := text.replace("\r", " ").replace("\n", " ")
	if line.strip_edges() == "":
		_log.clear()    # an empty post clears the line, as in the original
		return
	# Raw sim calls: buoy 0x1e0, mission Q 0x1f4, HailQuote 0x1a4, landing 0xfa/0x168, else 0xf0.
	var life := LOG_LIFETIME
	if nova != null:
		life = float(nova.hud_message_seconds(int(nova.status_line_raw_calls(text))))
	_log = [{"text": line, "age": 0.0, "life": life}]


var _hint_keys_sig := ""

func _sync_hint_keys() -> void:
	if nova == null or not nova.has_method("set_hint_key_names"):
		return
	var land: String = Controls.first_key_name("land")
	var map_key: String = Controls.first_key_name("galaxy_map")
	var jump: String = Controls.first_key_name("hyperjump")
	var sig: String = land + "|" + map_key + "|" + jump
	if sig == _hint_keys_sig:
		return
	_hint_keys_sig = sig
	nova.set_hint_key_names(land, map_key, jump)


func _drain_events_to_log(delta: float) -> void:
	_sync_hint_keys()
	# Message timers run on sim time, scaled by game speed.
	var sim_dt: float = delta * float(nova.speed_multiplier()) if delta > 0.0 else 0.0
	for entry in _log:
		entry["age"] += sim_dt
	_log = _log.filter(func(e): return e["age"] < float(e.get("life", LOG_LIFETIME)))
	nova.set_status_line_busy(not _log.is_empty())   # the HailQuote broadcast waits for a free line

	# Safe on docked frames: it just returns empty.
	nova.drain_events()   # names only; the narrated lines arrive through the message channels


func _draw() -> void:
	if not _alive or _shell.in_menu() or nova.is_landed():
		return
	var vp := get_viewport_rect().size
	var pw: Vector2 = nova.player_position()
	var target_id: int = nova.player_target_id()

	var k := Prefs.hud_scale()
	var hv := vp / k
	_hud_high_contrast = Prefs.hud_high_contrast()
	if k != 1.0:
		draw_set_transform(Vector2.ZERO, 0.0, Vector2(k, k))
	if not _sync_classic_hud():   # Classic presentation: the ïntf status bar (a CanvasLayer) draws these
		_draw_status_bars(hv)
		_draw_weapon_readout(hv)
		_draw_target_panel(hv, target_id)
	if not _classic_hud_on:
		_draw_nav_panel(hv)
		if Prefs.show_radar():   # Settings > Show radar
			_draw_radar(hv, pw)
	if k != 1.0:
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	_draw_land_prompt(vp)
	_draw_message_log(vp)
	_draw_alert_icons(vp)


var _classic_hud: CanvasLayer
var _classic_hud_on := false

func _sync_classic_hud() -> bool:
	ClassicTheme.setup(nova)
	var want: bool = _has_data and ClassicTheme.classic("hud")
	if want and _classic_hud == null:
		var hud = AuthenticHUD.new()
		hud.setup(nova)
		if hud.is_ready():
			hud.active = func(): return not _shell.in_menu()   # stays up while landed, beside the spaceport
			_classic_hud = CanvasLayer.new()
			_classic_hud.layer = 5
			_classic_hud.add_child(hud)
			add_child(_classic_hud)
		else:
			hud.free()
			want = false   # data without an ïntf/backdrop keeps the primitive HUD
	elif not want and _classic_hud != null:
		_classic_hud.queue_free()
		_classic_hud = null
	_classic_hud_on = want and _classic_hud != null
	return _classic_hud_on


# No save: the pilot resumes from its last launch (OS-02, FL-03).
func _check_game_over(delta: float) -> void:
	if nova.take_player_destroyed():
		_death_timer = 2.2
	if _death_timer >= 0.0:
		_death_timer -= delta
		if _death_timer < 0.0:
			_shell.on_player_killed()


const BAR_W := 170.0
const BAR_H := 14.0
const BAR_GAP := 6.0
const HUD_FONT_SIZE := 14

var _hud_high_contrast := false   # Settings > High-contrast HUD (set each _draw)

func _bar(pos: Vector2, frac: float, fill: Color, label: String) -> void:
	var bg := Color(0.0, 0.0, 0.0, 0.95) if _hud_high_contrast else Color(0.15, 0.15, 0.18, 0.85)
	draw_rect(Rect2(pos, Vector2(BAR_W, BAR_H)), bg)
	draw_rect(Rect2(pos, Vector2(BAR_W * clampf(frac, 0.0, 1.0), BAR_H)), fill)
	draw_rect(Rect2(pos, Vector2(BAR_W, BAR_H)), Color(1, 1, 1, 0.9 if _hud_high_contrast else 0.25), false,
		2.0 if _hud_high_contrast else 1.0)
	draw_string(ThemeDB.fallback_font, pos + Vector2(6, BAR_H - 3), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE - 2, Color(1, 1, 1, 1.0 if _hud_high_contrast else 0.9))


func _draw_status_bars(vp: Vector2) -> void:
	var origin := Vector2(20, vp.y - 96)
	var shield: float = nova.player_shield_fraction()
	var armor: float = nova.player_armor_fraction()
	var fuel: float = nova.player_fuel_fraction()
	var jumps: int = nova.player_jumps_remaining()

	_bar(origin, shield, Color(0.35, 0.65, 1.0), "Shield %d%%" % int(round(shield * 100)))
	_bar(origin + Vector2(0, BAR_H + BAR_GAP), armor, Color(0.85, 0.65, 0.25), "Armor %d%%" % int(round(armor * 100)))
	_bar(origin + Vector2(0, (BAR_H + BAR_GAP) * 2), fuel, Color(0.4, 0.85, 0.5), "Fuel · %d jump%s" % [jumps, "" if jumps == 1 else "s"])


func _draw_weapon_readout(vp: Vector2) -> void:
	var pos := Vector2(vp.x * 0.5 - BAR_W * 0.5, vp.y - 40)
	if not nova.has_secondary_weapon():
		draw_string(ThemeDB.fallback_font, pos, "No Secondary Weapon",
			HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE, Color(0.7, 0.7, 0.75, 0.8))
		return

	var weapon_name: String = nova.secondary_weapon_name()
	if weapon_name == "":   # S cleared the selection
		draw_string(ThemeDB.fallback_font, pos, "No Secondary Weapon",
			HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE, Color(0.7, 0.7, 0.75, 0.8))
		return
	var ammo: int = nova.secondary_weapon_ammo()
	var cooldown: float = nova.secondary_weapon_cooldown_fraction()
	var label := "%s - %d" % [weapon_name, ammo] if ammo >= 0 else weapon_name
	draw_string(ThemeDB.fallback_font, pos, label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE, Color(1, 0.9, 0.75, 0.95))
	var bar_pos := pos + Vector2(0, 6)
	draw_rect(Rect2(bar_pos, Vector2(BAR_W, 4)), Color(0.15, 0.15, 0.18, 0.85))
	draw_rect(Rect2(bar_pos, Vector2(BAR_W * (1.0 - cooldown), 4)), Color(1.0, 0.7, 0.3))


func _draw_target_panel(vp: Vector2, target_id: int) -> void:
	if target_id < 0:
		return
	var pos := Vector2(vp.x - BAR_W - 20, 130)
	var target: String = nova.target_name()
	var hostile: bool = nova.target_is_hostile()
	var shield: float = nova.target_shield_fraction()
	var armor: float = nova.target_armor_fraction()
	var dist: float = nova.target_distance()

	var name_col := Color(0.95, 0.35, 0.3) if hostile else Color(0.55, 0.8, 1.0)
	draw_string(ThemeDB.fallback_font, pos, target,
		HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE, name_col)
	draw_string(ThemeDB.fallback_font, pos + Vector2(0, 16), "%d m" % int(dist),
		HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE - 2, Color(0.8, 0.8, 0.85, 0.8))
	_bar(pos + Vector2(0, 24), shield, Color(0.35, 0.65, 1.0), "Shield %d%%" % int(round(shield * 100)))
	_bar(pos + Vector2(0, 24 + BAR_H + BAR_GAP), armor, Color(0.85, 0.65, 0.25), "Armor %d%%" % int(round(armor * 100)))


func _draw_radar(vp: Vector2, pw: Vector2) -> void:
	var rc := Vector2(vp.x - RADAR_CENTER_MARGIN.x, RADAR_CENTER_MARGIN.y)
	var sensor_range: float = nova.effective_sensor_range(RADAR_WORLD_RANGE)
	if sensor_range <= 0.0:
		sensor_range = RADAR_WORLD_RANGE
	var radar_scale := RADAR_PIXEL_RADIUS / sensor_range

	draw_circle(rc, RADAR_PIXEL_RADIUS, Color(0.08, 0.12, 0.1, 0.55))
	draw_arc(rc, RADAR_PIXEL_RADIUS, 0.0, TAU, 48, Color(0.4, 0.9, 0.5, 0.5), 1.0, true)

	if _has_data:
		var bodies: PackedFloat32Array = nova.body_transforms()
		var i := 0
		while i + 3 < bodies.size():
			var off := Vector2(bodies[i], bodies[i + 1]) - pw
			if off.length() <= sensor_range:
				var kind := int(bodies[i + 3])
				var col: Color = BODY_COLORS[kind] if kind < BODY_COLORS.size() else BODY_COLORS[1]
				col.a = 0.55
				draw_circle(rc + Vector2(off.x, -off.y) * radar_scale, 4.0, col)
			i += 4

	var j := 0
	var n := 0
	var _ship_xf: PackedFloat32Array = _flight.ship_xf
	var _ship_rel: PackedInt32Array = _flight.ship_rel
	while j + 3 < _ship_xf.size():
		if n > 0:  # index 0 is the player; drawn as the fixed center dot below.
			var world_offset := Vector2(_ship_xf[j], _ship_xf[j + 1]) - pw
			if world_offset.length() <= sensor_range:
				var blip_offset := Vector2(world_offset.x, -world_offset.y) * radar_scale
				var code: int = _ship_rel[n] if n < _ship_rel.size() else 1
				var col: Color = RELATIONSHIP_COLORS[code] if code < RELATIONSHIP_COLORS.size() else RELATIONSHIP_COLORS[1]
				draw_circle(rc + blip_offset, 2.5, col)
		j += 4
		n += 1

	draw_circle(rc, 3.0, COLOR_PLAYER)


func _hud_text() -> Dictionary:
	var font: Font = ThemeDB.fallback_font
	var right := 0.0
	var classic := false
	if _classic_hud_on and _classic_hud != null:
		var h = _classic_hud.get_child(0)
		font = h.text_font()
		right = h.bar_width(get_viewport_rect().size)
		classic = true
	var fv := FontVariation.new()
	fv.base_font = font
	fv.variation_embolden = 0.3    # semibold
	return {"font": fv, "size": MESSAGE_FONT_SIZE, "color": Color.WHITE, "classic": classic, "right": right}


func _shadow_string(font: Font, pos: Vector2, text: String, size: int, col: Color) -> void:
	draw_string(font, pos + Vector2(0, 1), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color(0, 0, 0, 0.9 * col.a))
	draw_string(font, pos + Vector2(1, 2), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color(0, 0, 0, 0.45 * col.a))
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, col)


func _classic_bar_width() -> float:
	if not _classic_hud_on or _classic_hud == null or not _classic_hud.get_child(0).visible:
		return 0.0
	return _classic_hud.get_child(0).bar_width(get_viewport().get_visible_rect().size)


func message_rect(vp: Vector2) -> Rect2:
	if not _classic_hud_on or _classic_hud == null:
		return Rect2()
	var h = _classic_hud.get_child(0)
	return AuthenticHUD.message_rect(vp, h.bar_width(vp), h.ui_scale(vp))


## As DrawPascalStringInFilledRect.
func message_font_px(vp: Vector2) -> int:
	if not _classic_hud_on or _classic_hud == null:
		return MESSAGE_FONT_SIZE
	return maxi(6, int(round(float(AuthenticHUD.MESSAGE_FONT_DESIGN) * _classic_hud.get_child(0).ui_scale(vp))))


func message_text_origin(vp: Vector2) -> Vector2:
	if not _classic_hud_on or _classic_hud == null:
		return Vector2(MESSAGE_PAD_LEFT, vp.y - MESSAGE_PAD_BOTTOM)
	var r: Rect2 = message_rect(vp)
	var f: Font = _classic_hud.get_child(0).text_font()
	return Vector2(r.position.x, r.position.y + f.get_ascent(message_font_px(vp)))


func _draw_message_log(vp: Vector2) -> void:
	if _log.is_empty():
		return
	var ht := _hud_text()
	var entry: Dictionary = _log[0]
	var t: float = entry["age"]
	var col: Color = ht["color"]
	if bool(ht["classic"]):
		# `FUN_0087550b`: no shadow or fade.
		var h = _classic_hud.get_child(0)
		var r: Rect2 = message_rect(vp)
		var cfont: Font = h.text_font()
		var cfs: int = message_font_px(vp)
		var ctext := str(entry["text"])
		while ctext.length() > 0 and cfont.get_string_size(ctext, HORIZONTAL_ALIGNMENT_LEFT, -1, cfs).x > r.size.x:
			ctext = ctext.substr(0, ctext.length() - 1)   # clipped to the rect, no ellipsis
		draw_string(cfont, message_text_origin(vp), ctext, HORIZONTAL_ALIGNMENT_LEFT, -1, cfs, Color.WHITE)
		return
	col.a = clampf((float(entry.get("life", LOG_LIFETIME)) - t) / LOG_FADE, 0.0, 1.0)
	var font: Font = ht["font"]
	var fs := int(ht["size"])
	var text := str(entry["text"])
	var max_w := vp.x - float(ht["right"]) - MESSAGE_PAD_LEFT - MESSAGE_PAD_RIGHT
	while text.length() > 0 and font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x > max_w:
		text = text.substr(0, text.length() - 1)
	var base := vp.y - MESSAGE_PAD_BOTTOM - font.get_descent(fs)
	_shadow_string(font, Vector2(MESSAGE_PAD_LEFT, base), text, fs, col)


# x2 icon cicn 20000 (0x0042cbb0); low Red Alert blink cicn 18000+parity (0x0042cc30).
var _cicn_cache := {}

func _cicn_tex(id: int) -> Texture2D:
	if _cicn_cache.has(id):
		return _cicn_cache[id]
	var tex: Texture2D = null
	var info: PackedInt32Array = nova.cicn_info(id)
	if info.size() >= 2 and info[0] > 0 and info[1] > 0:
		var bytes: PackedByteArray = nova.cicn_rgba(id)
		if bytes.size() >= info[0] * info[1] * 4:
			tex = ImageTexture.create_from_image(Image.create_from_data(info[0], info[1], false, Image.FORMAT_RGBA8, bytes))
	_cicn_cache[id] = tex
	return tex


func alert_icon_layout(vp: Vector2) -> Array:
	var x2_rect := Rect2()
	if nova.x2_active():
		var t: Texture2D = _cicn_tex(20000)
		if t != null:
			x2_rect = Rect2(Vector2.ZERO, t.get_size())
	var frame: int = nova.red_alert_blink_frame()
	var rid := -1
	var ra_rect := Rect2()
	if frame >= 0:
		var t2: Texture2D = _cicn_tex(18000 + frame)
		if t2 != null:
			rid = 18000 + frame
			var right := vp.x
			if _classic_hud_on and _classic_hud != null:
				right -= float(_classic_hud.get_child(0).bar_width(vp))   # the playfield ends where the sidebar begins
			ra_rect = Rect2(Vector2(right - t2.get_size().x, 0.0), t2.get_size())
	return [x2_rect, ra_rect, rid]


func _draw_alert_icons(vp: Vector2) -> void:
	var vol: float = 0.0 if bool(Prefs.get_value("audio", "muted")) else float(Prefs.get_value("audio", "master")) * float(Prefs.get_value("audio", "sfx"))
	nova.set_alert_low_volume(vol * 7.0 < 2.0)   # the blink only shows below 2 of 7 (RedAlertCue)
	var lay: Array = alert_icon_layout(vp)
	var x2_rect: Rect2 = lay[0]
	if x2_rect.size.x > 0.0:
		draw_texture_rect(_cicn_tex(20000), x2_rect, false)
	var ra_rect: Rect2 = lay[1]
	if ra_rect.size.x > 0.0:
		draw_texture_rect(_cicn_tex(int(lay[2])), ra_rect, false)


func _land_label() -> String:
	return Controls.describe_buttons("land") if Controls.pad_connected() else Controls.describe_keys("land")


func _draw_land_prompt(vp: Vector2) -> void:
	var prompt: PackedStringArray = nova.land_prompt()
	if prompt.size() < 2 or prompt[0] == "none":
		return
	var spob_name := prompt[1]
	var text := ""
	match prompt[0]:
		"land": text = "Press %s to land on %s" % [_land_label(), spob_name]
		"request":
			text = "Press %s to request landing on %s" % [_land_label(), spob_name]
		_:
			text = "Slow down to land on " + spob_name
	var ht := _hud_text()
	var font: Font = ht["font"]
	var fsz := int(ht["size"])
	var lift := MESSAGE_LINE_H if not _log.is_empty() else 0.0
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz).x
	var cx := (vp.x - float(ht["right"])) * 0.5
	var pos := Vector2(cx - w * 0.5, vp.y - MESSAGE_PAD_BOTTOM - lift - font.get_descent(fsz))
	_shadow_string(font, pos, text, fsz, Color.WHITE)


# Original Nav panel (0x0045e400).
func _draw_nav_panel(vp: Vector2) -> void:
	var rd: PackedStringArray = nova.nav_readout()
	if rd.size() < 3:
		return
	var pos := Vector2(20, vp.y - 130)
	draw_string(ThemeDB.fallback_font, pos, rd[0], HORIZONTAL_ALIGNMENT_LEFT, -1, HUD_FONT_SIZE - 2,
		Color(0.7, 0.8, 0.9, 0.9))
	if rd[1] != "":
		var col := Color(0.55, 0.8, 1.0) if rd[2] != "1" else Color(0.45, 0.5, 0.58)
		draw_string(ThemeDB.fallback_font, pos + Vector2(0, 17), rd[1], HORIZONTAL_ALIGNMENT_LEFT, -1,
			HUD_FONT_SIZE, col)


## Silent: the original has no camera views. Chase needs live 3D hulls.
func _cycle_camera_view() -> void:
	var live3d: bool = bool(Prefs.get_value("apple", "hd_graphics")) and int(Prefs.get_value("apple", "hull_presentation")) == 1
	var count := 4 if live3d else 3
	var cur := int(Prefs.get_value("graphics", "camera_view"))
	if cur == 3 and not live3d:
		cur = 2   # effective(live3D:): a stored Chase flies as Ship up
	Prefs.set_value("graphics", "camera_view", (cur + 1) % count)
	_flight.refresh_settings()
