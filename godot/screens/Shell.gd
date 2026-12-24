# App shell: data setup -> main menu -> pilot menu; pause in flight.
# Settings, Plug-ins, Story Map etc. are overlays: the screen beneath stays visible but inert (Inert.hold). `pause_menu` is only polled by Main in flight.
extends Node

const Controls = preload("res://Controls.gd")
const Prefs = preload("res://Prefs.gd")
const PilotMenu = preload("res://screens/PilotMenu.gd")
const MainMenu = preload("res://screens/MainMenu.gd")
const PauseMenu = preload("res://screens/PauseMenu.gd")
const Settings = preload("res://screens/Settings.gd")
const PluginsScreen = preload("res://screens/Plugins.gd")
const MultiplayerHub = preload("res://screens/multiplayer/MultiplayerHub.gd")   # LAN / IP / dedicated-server hub
const PluginEditor = preload("res://editor/PluginEditor.gd")
const EditorTheme = preload("res://editor/EditorTheme.gd")
const StoryGuide = preload("res://screens/StoryGuide.gd")
const DataSetup = preload("res://screens/DataSetup.gd")
const PilotFiles = preload("res://screens/PilotFiles.gd")
const LoadingScreen = preload("res://screens/LoadingScreen.gd")
const IntroSequence = preload("res://screens/IntroSequence.gd")
const Tutorial = preload("res://screens/Tutorial.gd")
const Hints = preload("res://screens/Hints.gd")
const Inert = preload("res://ui/novaswift/NovaInert.gd")
const UpdateController = preload("res://updater/UpdateController.gd")   # auto-updater (godot/updater/)

## Delay before the loading screen, and minimum time shown.
const LOADING_DELAY := 0.25
const LOADING_MIN_SHOW := 0.5

signal data_loaded(dir: String)
signal pilot_chosen
signal resumed
signal player_info_requested

var nova: Object
var audio: Node
var data_dir := ""
var has_data := false

var main_menu: Node
var plugin_editor: Node
## The editor node stays alive.
var editor_testing := false
var _test_bar: CanvasLayer
var pilot_menu: Node
var data_setup: Node
var settings: Node
var pause_menu: Node
var story_map: Node
var loading: Node              # the LoadingScreen while it is up
var intro: Node                # the new pilot's IntroSequence while it plays
var offer: Node                # the flight-training offer while it is up
var coach: Node                # the training flight's coach overlay (Tutorial.gd)
var hints: Node                # one-time hint cards (Hints.gd)
var updater: Node              # UpdateController: daily update check + prompt (group "nova_updater")
var killed_id := ""            # the loaded pilot that was killed: the menu reads "<name> has been killed"
var _training_exit := "play"   # "play" (new pilot: begin play after) | "menu" (replayed from Settings)
var _data_from_menu := false
var _loading_serial := 0       # bumped by every show/hide so stale delay timers do nothing
var _loading_wanted := false
var _booting := false          # start_async is still looking for / loading the data
var _loading_label := ""


func setup(world: Object, game_audio: Node) -> void:
	nova = world
	audio = game_audio
	if audio != null and "menu_probe" in audio:
		audio.menu_probe = in_menu   # no spaceport ambience behind a menu
	Prefs.apply_saving(nova)
	hints = Hints.new()
	add_child(hints)
	hints.setup(nova, self)
	updater = UpdateController.new()
	add_child(updater)
	updater.setup(self)


func in_menu() -> bool:
	# A test run keeps the hidden menu and editor nodes; flight must still run.
	if editor_testing:
		return pilot_menu != null or data_setup != null or _booting or intro != null or offer != null
	var editing := plugin_editor != null and is_instance_valid(plugin_editor)
	return main_menu != null or pilot_menu != null or data_setup != null or _booting \
			or intro != null or offer != null or editing


func is_paused() -> bool:
	return pause_menu != null or (settings != null and not in_menu())


func start() -> void:
	PilotFiles.migrate_legacy()
	data_dir = Prefs.find_data(nova)
	_after_data_search()


## Loads on a worker thread; sync `start()` stays for tests and tools.
func start_async() -> void:
	PilotFiles.migrate_legacy()
	_booting = true
	data_dir = await find_data_async()
	_booting = false
	_after_data_search()


func _after_data_search() -> void:
	if data_dir == "":
		print("NOVA Swift: no EV Nova data found — showing data setup")
		_open_data_setup(false)
		return
	print("NOVA Swift: loaded data from ", data_dir)
	has_data = true
	data_loaded.emit(data_dir)
	_open_main_menu()


func find_data_async() -> String:
	for dir in Prefs.data_candidates():
		if DirAccess.dir_exists_absolute(dir) and await load_data_async(dir):
			return dir
	return ""


func load_data_async(dir: String, label := "Loading game data") -> bool:
	if not nova.load_game_async(dir):
		return false
	show_loading(label)
	var ok := false
	while true:
		var st = JSON.parse_string(nova.load_status())
		if st is Dictionary:
			set_loading_progress(str(st.get("phase", label)), float(st.get("fraction", 0.0)))
			if bool(st.get("done", false)):
				ok = bool(st.get("ok", false))
				break
		await get_tree().process_frame
	hide_loading()
	return ok


# show_loading / set_loading_progress / hide_loading; `immediate` skips the delay.
# Main-thread work can't animate it: yield a couple of frames first.

func show_loading(label := "Loading", immediate := false) -> void:
	_loading_serial += 1
	_loading_wanted = true
	_loading_label = label
	if loading != null:
		loading.set_indeterminate(label)
		return
	if immediate:
		_create_loading()
		return
	var serial := _loading_serial
	get_tree().create_timer(LOADING_DELAY).timeout.connect(func():
		if _loading_wanted and _loading_serial == serial and loading == null:
			_create_loading())


func _create_loading() -> void:
	loading = LoadingScreen.new()
	add_child(loading)
	loading.set_indeterminate(_loading_label)


func set_loading_progress(phase: String, fraction: float, count := "") -> void:
	if _loading_label != phase:
		_loading_label = phase
	if loading != null:
		loading.set_progress(phase, fraction, count)


func hide_loading() -> void:
	_loading_serial += 1
	_loading_wanted = false
	if loading == null:
		return
	var shown: float = loading.shown_seconds
	var node := loading
	if shown >= LOADING_MIN_SHOW:
		loading = null
		node.queue_free()
		return
	var serial := _loading_serial
	get_tree().create_timer(LOADING_MIN_SHOW - shown).timeout.connect(func():
		if _loading_serial == serial and loading == node:
			loading = null
			node.queue_free())


func is_loading() -> bool:
	return loading != null



func _open_main_menu() -> void:
	if audio != null and audio.has_method("stop_all"):
		audio.stop_all()   # AppModel.returnToMainMenu: no voice or loop bleeds from the game into the menu
	main_menu = MainMenu.new()
	add_child(main_menu)
	main_menu.killed_id = killed_id
	main_menu.setup(nova, data_dir, has_data)
	main_menu.new_pilot.connect(_open_pilots.bind(true))
	main_menu.open_pilot.connect(_open_pilots.bind(false))
	main_menu.settings.connect(_open_settings.bind(main_menu))
	main_menu.game_data.connect(func(): _open_data_setup(true))
	main_menu.plugins.connect(_open_plugins.bind(main_menu))
	main_menu.multiplayer_hub.connect(_open_multiplayer.bind(main_menu))
	main_menu.plugin_editor.connect(_open_plugin_editor)
	main_menu.quit.connect(quit_game)
	main_menu.enter_ship.connect(_enter_ship)
	if updater != null:
		updater.on_main_menu_shown.call_deferred()   # housekeeping + (at most daily) update check


func _enter_ship() -> void:
	if killed_id != "":
		nova.sound_beep(4)   # the loaded pilot was killed: Enter Ship only beeps until it is opened again
		return
	var dir := pilot_dir()
	var rows = JSON.parse_string(nova.pilot_list(dir))
	if rows is Array and not rows.is_empty() and nova.pilot_load(dir, str(rows[0]["id"])):
		_on_pilot_chosen()
	else:
		_open_pilots(false)


func _open_pilots(start_new: bool) -> void:
	var tok := _overlay_push(main_menu)   # the menu stays on screen (inert) behind the dialog
	pilot_menu = PilotMenu.new()
	add_child(pilot_menu)
	pilot_menu.over_menu = main_menu.classic_menu != null
	pilot_menu.pilot_chosen.connect(_on_pilot_chosen)
	pilot_menu.pilot_created.connect(_on_pilot_created)
	pilot_menu.creating_changed.connect(func(on: bool): main_menu.set_creating(on))
	pilot_menu.cancelled.connect(func():
		pilot_menu = null
		main_menu.refresh_pilot()   # a pilot may have been deleted
		_overlay_pop(tok, main_menu))
	pilot_menu.setup(nova, pilot_dir(), start_new)


func pilot_dir() -> String:
	return PilotFiles.dir()


## Scenario intro, training offer (first pilot), then play.
func _on_pilot_created(scenario_id: int) -> void:
	pilot_menu = null
	killed_id = ""
	if main_menu != null:
		main_menu.killed_id = ""
		main_menu.set_creating(false)
	intro = IntroSequence.new()
	add_child(intro)
	if not intro.setup(nova, scenario_id):
		intro.queue_free()
		intro = null
		_offer_training()
		return
	intro.finished.connect(func():
		intro.queue_free()
		intro = null
		_offer_training())


## Once, until completed or skipped, with hints on.
func _offer_training() -> void:
	if not (Prefs.hints_enabled() and not Prefs.tutorial_completed() and has_data):
		_on_pilot_chosen()
		return
	offer = Tutorial.make_offer(nova, self)
	offer.start.connect(func():
		_close_offer()
		start_training("play"))
	offer.skip.connect(func():
		_close_offer()
		_on_pilot_chosen())


func _close_offer() -> void:
	if offer != null:
		offer.queue_free()
		offer = null


func is_training() -> bool:
	return coach != null


## Throwaway pilot. `exit_mode` "play" | "menu".
func start_training(exit_mode: String) -> void:
	if coach != null or not nova.tutorial_begin():
		if exit_mode == "play":
			_on_pilot_chosen()
		return
	_training_exit = exit_mode
	if main_menu != null:
		main_menu.leave()   # the title music fades out (FUN_004ab820), then the menu frees itself
		main_menu = null
	pilot_chosen.emit()          # Main builds the training world from the trainee
	coach = Tutorial.new()
	add_child(coach)
	coach.setup(nova, self, "Begin Your Journey" if exit_mode == "play" else "Return to Menu")
	coach.finished.connect(end_training)


func end_training() -> void:
	if coach == null:
		return
	coach.queue_free()
	coach = null
	nova.tutorial_end()
	Prefs.mark_tutorial_completed()
	if pause_menu != null:
		pause_menu.queue_free()
		pause_menu = null
	if _training_exit == "play":
		pilot_chosen.emit()
	else:
		_open_main_menu()


func _on_pilot_chosen() -> void:
	pilot_menu = null
	killed_id = ""
	if main_menu != null:
		main_menu.leave()   # the title music fades out (FUN_004ab820), then the menu frees itself
		main_menu = null
	pilot_chosen.emit()



func _open_data_setup(from_menu: bool, from_top := false) -> void:
	_data_from_menu = from_menu
	var tok := _overlay_push(main_menu) if from_menu and main_menu != null else {}
	data_setup = DataSetup.new()
	add_child(data_setup)
	data_setup.setup(nova, {"gated": not has_data and not from_menu, "start_at_source": from_menu and not from_top})
	data_setup.data_found.connect(_on_data_found)
	data_setup.quit.connect(quit_game)
	data_setup.settings_requested.connect(func():
		if settings == null:
			_open_settings(data_setup))
	data_setup.back.connect(func():
		if _data_from_menu:
			_close_data_setup()
			if main_menu != null and not tok.is_empty():
				_overlay_pop(tok, main_menu))


func _close_data_setup() -> void:
	if data_setup != null:
		data_setup.queue_free()
		data_setup = null


## On failure shows the wizard's failure page; previous data stays loaded.
func _on_data_found(dir: String) -> void:
	var ws := data_setup
	var ok := await load_data_async(dir, "Loading game data")
	if not ok:
		if ws != null and is_instance_valid(ws):
			ws.show_load_failure("The imported data couldn't be loaded. Pick the whole game folder (or its Nova Files folder) and try again.")
		return
	data_dir = dir
	has_data = true
	_close_data_setup()
	data_loaded.emit(dir)
	if main_menu != null:   # re-pointed at other data from the menu: rebuild it (new music)
		main_menu.queue_free()
		main_menu = null
	_open_main_menu()



func _open_settings(underneath: Node) -> void:
	var tok := _overlay_push(underneath)
	settings = Settings.new()
	add_child(settings)
	settings.allow_training = underneath == main_menu and has_data and main_menu != null
	settings.training_requested.connect(func():
		settings.close()
		start_training("menu"))
	settings.data_setup_requested.connect(func():
		settings.close()
		if underneath == main_menu and main_menu != null:
			_open_data_setup(true))
	settings.data_setup_preview_requested.connect(func():
		settings.close()
		if underneath == main_menu and main_menu != null:
			_open_data_setup(true, true))
	settings.setup(nova)
	settings.changed.connect(apply_prefs)
	settings.closed.connect(func():
		settings = null
		_overlay_pop(tok, underneath))


## A test run hides the editor without freeing it.
func _open_plugin_editor() -> void:
	if plugin_editor != null or main_menu == null:
		return
	main_menu.visible = false
	if main_menu.music != null and is_instance_valid(main_menu.music) and main_menu.music.playing:
		main_menu.music.fade_out()
	plugin_editor = PluginEditor.new()
	add_child(plugin_editor)
	plugin_editor.setup(nova, data_dir)
	plugin_editor.closed.connect(_close_plugin_editor)
	plugin_editor.test_requested.connect(_begin_editor_test)


func _close_plugin_editor() -> void:
	if editor_testing:
		_end_editor_test()
	if plugin_editor != null and is_instance_valid(plugin_editor):
		plugin_editor.queue_free()
	plugin_editor = null
	if main_menu != null and is_instance_valid(main_menu):
		main_menu.visible = true
		if main_menu.music != null and is_instance_valid(main_menu.music):
			main_menu.music.start(nova, data_dir)
		main_menu.refocus()


func _begin_editor_test() -> void:
	editor_testing = true
	if plugin_editor != null and is_instance_valid(plugin_editor):
		plugin_editor.visible = false
	_show_test_bar(true)
	pilot_chosen.emit()


func _end_editor_test() -> void:
	if not editor_testing:
		return
	if nova != null and nova.has_method("editor_end_test"):
		nova.editor_end_test()
	editor_testing = false
	_show_test_bar(false)
	if pause_menu != null:
		pause_menu.queue_free()
		pause_menu = null
	if plugin_editor != null and is_instance_valid(plugin_editor):
		plugin_editor.visible = true


func _show_test_bar(on: bool) -> void:
	if _test_bar == null:
		_test_bar = CanvasLayer.new()
		_test_bar.layer = 80
		add_child(_test_bar)
		var bar := PanelContainer.new()
		bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
		bar.position = Vector2(-160, 8)
		bar.custom_minimum_size = Vector2(320, 36)
		bar.add_theme_stylebox_override("panel", EditorTheme.fill(EditorTheme.BAR))
		bar.mouse_filter = Control.MOUSE_FILTER_STOP
		_test_bar.add_child(bar)
		var h := HBoxContainer.new()
		h.alignment = BoxContainer.ALIGNMENT_CENTER
		bar.add_child(h)
		h.add_child(EditorTheme.label("Test run", 13, EditorTheme.AMBER))
		h.add_child(EditorTheme.button("End Test Run", _end_editor_test, "accent"))
	_test_bar.visible = on


func _open_plugins(underneath: Node) -> void:
	var tok := _overlay_push(underneath)
	var scr = PluginsScreen.new()
	add_child(scr)
	scr.setup(nova)
	scr.closed.connect(func():
		scr.queue_free()
		_overlay_pop(tok, underneath))


func _open_multiplayer(underneath: Node) -> void:
	if underneath == null or not is_instance_valid(underneath):
		return
	var tok := _overlay_push(underneath)
	var hub = MultiplayerHub.new()
	add_child(hub)
	hub.setup(nova)
	hub.closed.connect(func():
		hub.queue_free()
		_overlay_pop(tok, underneath))


func _open_story_map() -> void:
	if pause_menu == null or story_map != null:
		return
	var underneath := pause_menu
	var tok := _overlay_push(underneath)
	story_map = StoryGuide.open(self, nova)
	story_map.closed.connect(func():
		story_map = null
		_overlay_pop(tok, underneath))


## Makes `under` inert but visible; returns the token for _overlay_pop.
func _overlay_push(under: Node) -> Dictionary:
	if under != null and under.get("classic_menu") != null:
		under.classic_menu.blocked = true
	return Inert.hold(under)


func _overlay_pop(tok: Dictionary, under: Node) -> void:
	if not is_instance_valid(under):
		return
	if under.get("classic_menu") != null:
		under.classic_menu.blocked = false
	var fb := Callable()
	if under.has_method("refocus"):
		fb = under.refocus
	elif under.has_method("set_active"):
		fb = under.set_active.bind(true)
	Inert.release(tok, fb)


func apply_prefs() -> void:
	Prefs.apply_audio(audio)
	Prefs.apply_saving(nova)
	if main_menu != null:
		main_menu.refresh_music()



func open_pause() -> void:
	if pause_menu != null:
		return
	pause_menu = PauseMenu.new()
	if nova != null and nova.has_method("pilot_ship_label") and nova.has_pilot_save():
		pause_menu.ship_name = nova.pilot_ship_label()   # Apple GameMenuView header: ship + system
		pause_menu.system_name = nova.current_system_name()
	add_child(pause_menu)
	if coach != null:
		pause_menu.save_label = "Leave Training"
	pause_menu.setup(nova, has_data)
	pause_menu.resume.connect(close_pause)
	pause_menu.player_info.connect(func(): close_pause(); player_info_requested.emit())
	pause_menu.settings.connect(func(): _open_settings(pause_menu))
	pause_menu.story_map.connect(_open_story_map)
	pause_menu.multiplayer_hub.connect(func(): _open_multiplayer(pause_menu))
	pause_menu.save_quit_to_menu.connect(_save_and_menu)
	pause_menu.quit.connect(quit_game)


func close_pause() -> void:
	if pause_menu == null:
		return
	pause_menu.queue_free()
	pause_menu = null
	resumed.emit()


func _save_and_menu() -> void:
	if editor_testing:
		_end_editor_test()
		return
	if coach != null:
		end_training()   # the training flight saves nothing
		return
	if has_data:
		nova.pilot_save_now()
	pause_menu.queue_free()
	pause_menu = null
	_open_main_menu()


## No save: the pilot resumes from its last launch, as in the original.
func return_to_menu() -> void:
	if editor_testing:
		if pause_menu != null:
			pause_menu.queue_free()
			pause_menu = null
		_end_editor_test()
		return
	if in_menu():
		return
	if coach != null:
		end_training()
		return
	if pause_menu != null:
		pause_menu.queue_free()
		pause_menu = null
	if has_data and main_menu == null:
		_open_main_menu()
	else:
		start()


## Strict Play deletes the pilot (all slots and backups); otherwise marked killed.
func on_player_killed() -> void:
	if editor_testing:
		return_to_menu()
		return
	var r = JSON.parse_string(nova.pilot_killed())
	if r is Dictionary and str(r.get("result", "")) == "killed":
		killed_id = str(r.get("id", ""))
	else:
		killed_id = ""
	return_to_menu()


func quit_game() -> void:
	if editor_testing:
		_end_editor_test()
	if has_data and pilot_menu == null and main_menu == null and data_setup == null and nova != null:
		nova.pilot_autosave("backgroundLanded" if nova.is_landed() else "background")
	Prefs.save()
	get_tree().quit()
