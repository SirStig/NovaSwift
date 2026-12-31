# NOVA Swift — Godot frontend settings store (user://settings.cfg).
#
# One ConfigFile, loaded once at startup and re-applied whenever the Settings
# screen changes something:
#
#   [audio]   master · sfx · ui · music (0…1) · muted
#   [video]   fullscreen · vsync · scale (window size multiple of 1280×720)
#   [input]   deadzone (Controls.stick_deadzone) · modern_keys (Controls.layout: the port's
#             earlier key layout instead of the original's, default off)
#   [gameplay] frequent_autosave · difficulty · system_aliveness · game_speed · auto_target_after_firing ·
#             confirm_landing · auto_landing · pause_on_focus_loss · the enhancement toggles
#   [graphics] screen_shake · reduce_flashing · camera_view (0-3) · camera_zoom · chase_tilt -- flight camera and
#             accessibility (flight/FlightRenderer.gd reads them) · starfield_density · show_fps · smooth_sprites ·
#             particle_density · frame_rate_cap · ce_hyperspace_look · ship_bar_position · show_planet_labels
#   [interface] show_radar · hud_opacity · ui_scale · sidebar_pause_menu · stretched_status_bar
#   [accessibility] larger_hud · high_contrast_hud · colorblind_mode
#   [ui]      pad_keyboard (auto|off)
#   [map]     gate_links — draw hypergate / wormhole spokes on the plain galaxy map (an
#             enhancement; the original draws them only in the gate picker), default off;
#             show_borders — the political overlay (Show/Hide Borders, STR# 150 #56/#57), default off
#   [presentation] modern_menu · modern_dialogs · modern_hud · fullscreen_galaxy_map — Classic
#             (all false, default) draws the original ïntf status bar, DLOG/DITL dialogs, main
#             menu and framed galaxy map from the user's data (ui/classic/); Enhanced is Classic
#             with the full-screen map; Nova Swift (all true) keeps the port's own screens. See
#             ui_mode()/apply_ui_mode().
#   [wheels]  pause (pause the game while an action wheel is open) · one key per customised wheel
#             (combat | nav | info -> {trigger, slots, anchor}); see ActionWheels.gd
#   [developer] debug_mode · ui_debug_overlay · collapsed_sections -- the debug suite (debug/)
#   [data]    dir — the EV Nova data folder (the managed copy made by the data-setup wizard, or one chosen
#             by hand) · recent (sources imported from lately) · import_plugins (also copy plug-in folders)
#   [pilots]  dir (the Pilots folder; "" = the default, see screens/PilotFiles.gd) · recent (paths of
#             pilot files opened lately) · migrated (user://pilots copied across once)
#   [classic] the original Preferences window's (DLOG 4003) flags and levels (screens/ClassicPreferences.gd)
#   [updates] check · beta · last_check · last_attempt · skipped -- the auto-updater (updater/UpdateController.gd)
#   [keys]    action -> { keys, buttons, alt_keys } — only what the player rebound
#
# Every GameSettings field with a Godot equivalent has a key here (this file is the
# list). The engine-side ones reach the bridge through engine_settings() -> NovaWorld.apply_settings
# (SettingsPlumbing.gd autoload, which re-applies on Prefs.hub.changed); the rest are read where they act.
#
# Loaded with preload() (no class_name), like Controls.gd. All state is static so
# every screen sees the same values.
extends RefCounted

const Controls = preload("res://Controls.gd")
const ActionWheels = preload("res://ActionWheels.gd")   # radial hold-a-button menus (persisted in [wheels])

const PATH := "user://settings.cfg"
const BASE_SIZE := Vector2i(1280, 720)
const SCALES := [0.75, 1.0, 1.25, 1.5, 2.0]

const DEFAULTS := {
	"audio": {"master": 0.625, "sfx": 0.9, "ui": 0.8, "music": 0.7, "muted": false, "music_enabled": true},
	"video": {"fullscreen": false, "vsync": true, "scale": 1.0},
	"input": {"deadzone": Controls.STICK_DEADZONE, "modern_keys": false, "invert_turn": false,
		"mouse_aiming": false,
		"pad_cursor": true, "cursor_speed": 1.0,
		"ctl_preset": "full", "ctl_pad_style": "auto"},
	"data": {"dir": "", "recent": [], "import_plugins": true},
	"pilots": {"dir": "", "recent": [], "migrated": false},
	# Original Preferences (NovaPrefs_ResetToDefaults); flags without a Godot equivalent are stored so the dialog round-trips.
	"classic": {"share_processor_time": true, "intro_music": true, "play_movies": true,
		"smoke_trails": true, "ship_animations": true, "engine_glow": true, "running_lights": true,
		"weapon_effects": true, "parallax_starfield": true, "ambient_sounds": true,
		"hyperspace_effects": true,
		"sound_volume_step": 5, "brightness_step": 3},
	# Auto-updater (godot/updater/, docs/development/RELEASING.md). check = look for a newer release (at most once per 24 h, from
	# the main menu) and offer it -- nothing is ever downloaded without the player choosing Update now; beta =
	# = "Experimental updates" (key kept from the old "beta" name): also offer experimental releases;
	# installed_channel / pending_channel = channel of the running build / of an install in flight; last_check / last_attempt = Unix seconds; skipped = the version the player chose
	# "Skip this version" for. The original Preferences window's "Check For Updates" box (DITL item 21) IS updates/check.
	"updates": {"check": true, "beta": false, "last_check": 0, "last_attempt": 0, "skipped": "",
		"installed_channel": "stable", "pending_channel": ""},
	"map": {"gate_links": false, "show_borders": false},
	"hints": {"enabled": true, "seen": [], "flight_card": false, "completed": false},
	# x1 = "Authentic" (real time); Caps Lock doubles it. The enhancement toggles off = the original.
	"gameplay": {"frequent_autosave": false, "difficulty": "normal", "system_aliveness": "original",
		"game_speed": "x1", "auto_target_after_firing": false, "confirm_landing": false, "auto_landing": false,
		"pause_on_focus_loss": true, "formation_flying": false, "forgiving_landing": false,
		"quick_hyperjump": false, "auto_route_plotting": false, "nearest_first_targeting": false},
	# camera_view indexes FlightCamera.VIEWS (0 Classic, 1 Look ahead, 2 Ship up, 3 Chase).
	"graphics": {"screen_shake": false, "reduce_flashing": false, "camera_view": 0, "camera_zoom": 1.0,
		"chase_tilt": 30.0, "starfield_density": 1.0, "show_fps": false, "smooth_sprites": false,
		"particle_density": "full", "frame_rate_cap": "fps60", "ce_hyperspace_look": false,
		"ship_bar_position": "off", "show_planet_labels": false},
	# hd_detail 0-2: 1x, 2x, 4x. hull_presentation 0 sprites, 1 live 3D. model_detail 0 Full to 3 Low. live_lighting 0 Full, 1 Simple.
	"apple": {"hd_graphics": false, "hd_detail": 1, "hull_presentation": 0, "model_detail": 0, "live_lighting": 0},
	"interface": {"show_radar": true, "hud_opacity": 1.0, "ui_scale": 1.0, "sidebar_pause_menu": true, "stretched_status_bar": false},
	# noHyperspaceEffects is [classic] hyperspace_effects, inverted.
	"accessibility": {"larger_hud": false, "high_contrast_hud": false, "colorblind_mode": "none"},
	"ui": {"pad_keyboard": "auto"},
	"story": {"show_mission_storyline_tags": true},
	# false = original UI, true = Nova Swift screens.
	"wheels": {"pause": true},   # action wheels: pause the game while one is open (wheel layouts: one key per customised wheel id)
	"developer": {"debug_mode": false, "ui_debug_overlay": false, "collapsed_sections": ""},
	"presentation": {"modern_menu": false, "modern_dialogs": false, "modern_hud": false,
		"fullscreen_galaxy_map": false},
}

class Hub extends RefCounted:
	signal changed(section: String, key: String)

static var hub := Hub.new()
static var _cfg := ConfigFile.new()
static var _loaded := false
static var path := PATH


static func load_all() -> void:
	_cfg = ConfigFile.new()
	_cfg.load(path)   # a missing file is fine: every getter falls back to DEFAULTS
	_loaded = true
	Controls.stick_deadzone = float(get_value("input", "deadzone"))
	Controls.layout = Controls.LAYOUT_MODERN if bool(get_value("input", "modern_keys")) else Controls.LAYOUT_ORIGINAL
	Controls.overrides = {}
	if _cfg.has_section("keys"):
		for action in _cfg.get_section_keys("keys"):
			if Controls.BINDINGS.has(action) and _cfg.get_value("keys", action) is Dictionary:
				Controls.overrides[action] = _cfg.get_value("keys", action)
	# One-time migration of the old bare-O camera binding to Alt+O.
	if not _cfg.get_value("input", "camera_chord_migrated", false):
		Controls.migrate_camera_view_chord()
		_cfg.set_value("input", "camera_chord_migrated", true)
		_cfg.save(path)
	var stored_wheels: Dictionary = {}
	if _cfg.has_section("wheels"):
		for wid in _cfg.get_section_keys("wheels"):
			if wid != "pause" and _cfg.get_value("wheels", wid) is Dictionary:
				stored_wheels[wid] = _cfg.get_value("wheels", wid)
	ActionWheels.from_store(stored_wheels)
	ActionWheels.pause_while_open = bool(get_value("wheels", "pause"))


static func save() -> void:
	if not _loaded:
		load_all()
	if _cfg.has_section("keys"):
		_cfg.erase_section("keys")
	for action in Controls.overrides:
		_cfg.set_value("keys", action, Controls.overrides[action])
	if _cfg.has_section("wheels"):
		for wid in _cfg.get_section_keys("wheels"):
			if wid != "pause":
				_cfg.erase_section_key("wheels", wid)
	var wstore: Dictionary = ActionWheels.to_store()
	for wid in wstore:
		_cfg.set_value("wheels", wid, wstore[wid])
	_cfg.set_value("wheels", "pause", ActionWheels.pause_while_open)
	_cfg.save(path)


static func get_value(section: String, key: String) -> Variant:
	if not _loaded:
		load_all()
	return _cfg.get_value(section, key, DEFAULTS.get(section, {}).get(key))


static func set_value(section: String, key: String, value: Variant) -> void:
	if not _loaded:
		load_all()
	_cfg.set_value(section, key, value)
	if section == "input" and key == "deadzone":
		Controls.stick_deadzone = float(value)
	elif section == "wheels" and key == "pause":
		ActionWheels.pause_while_open = bool(value)
	elif section == "input" and key == "modern_keys":
		Controls.layout = Controls.LAYOUT_MODERN if bool(value) else Controls.LAYOUT_ORIGINAL
	hub.changed.emit(section, key)


static func reset_section(section: String) -> void:
	for key in DEFAULTS.get(section, {}):
		set_value(section, key, DEFAULTS[section][key])


static func reset_bindings() -> void:
	Controls.reset_defaults()


static func apply_saving(nova: Object) -> void:
	if nova != null and nova.has_method("set_frequent_autosave"):
		nova.set_frequent_autosave(bool(get_value("gameplay", "frequent_autosave")))


## Keys and raw values are Apple's GameSettings.
static func engine_settings() -> Dictionary:
	return {
		"difficulty": str(get_value("gameplay", "difficulty")),
		"systemAliveness": str(get_value("gameplay", "system_aliveness")),
		"gameSpeed": str(get_value("gameplay", "game_speed")),
		"autoTargetAfterFiring": bool(get_value("gameplay", "auto_target_after_firing")),
		"confirmLanding": bool(get_value("gameplay", "confirm_landing")),
		"autoLanding": bool(get_value("gameplay", "auto_landing")),
		"invertTurn": bool(get_value("input", "invert_turn")),
		"enhancements": {
			"formationFlying": bool(get_value("gameplay", "formation_flying")),
			"forgivingLanding": bool(get_value("gameplay", "forgiving_landing")),
			"quickHyperjump": bool(get_value("gameplay", "quick_hyperjump")),
			"frequentAutosave": bool(get_value("gameplay", "frequent_autosave")),
			"autoRoutePlotting": bool(get_value("gameplay", "auto_route_plotting")),
			"nearestFirstTargeting": bool(get_value("gameplay", "nearest_first_targeting")),
			"modernKeyBindings": bool(get_value("input", "modern_keys")),
			"screenShake": bool(get_value("graphics", "screen_shake")),
			"stretchedStatusBar": bool(get_value("interface", "stretched_status_bar")),
		},
	}


static func show_radar() -> bool:
	return bool(get_value("interface", "show_radar"))


static func hud_opacity() -> float:
	return clampf(float(get_value("interface", "hud_opacity")), 0.2, 1.0)


static func hud_scale() -> float:
	return 1.28 if bool(get_value("accessibility", "larger_hud")) else 1.0


static func hud_high_contrast() -> bool:
	return bool(get_value("accessibility", "high_contrast_hud"))


static func apply_engine(nova: Object) -> void:
	if nova == null:
		return
	if nova.has_method("apply_settings"):
		nova.apply_settings(JSON.stringify(engine_settings()))
	apply_saving(nova)


static func hints_enabled() -> bool:
	return bool(get_value("hints", "enabled"))


static func hint_seen(key: String) -> bool:
	var seen = get_value("hints", "seen")
	return seen is Array and seen.has(key)


static func mark_hint_seen(key: String) -> void:
	var seen = get_value("hints", "seen")
	var list: Array = seen.duplicate() if seen is Array else []
	if not list.has(key):
		list.append(key)
		set_value("hints", "seen", list)
		save()


static func reset_hints() -> void:
	set_value("hints", "seen", [])
	set_value("hints", "flight_card", false)
	save()


static func tutorial_completed() -> bool:
	return bool(get_value("hints", "completed"))


static func mark_tutorial_completed() -> void:
	set_value("hints", "completed", true)
	save()


static func apply_audio(audio: Object) -> void:
	if audio == null:
		return
	audio.master_volume = float(get_value("audio", "master"))
	audio.sfx_volume = float(get_value("audio", "sfx"))
	audio.ui_volume = float(get_value("audio", "ui"))
	audio.muted = bool(get_value("audio", "muted"))


## Master = step / 8 (original `step x 0x20 / 256`). The music slider only mutes at 0.
static func music_gain() -> float:
	if bool(get_value("audio", "muted")) or not bool(get_value("audio", "music_enabled")):
		return 0.0
	if float(get_value("audio", "music")) <= 0.0:
		return 0.0
	return clampf(float(get_value("audio", "master")), 0.0, 1.0)


## `min(256, step x 0x30) / 256`, before the first 40-tick service.
static func music_start_gain() -> float:
	return minf(1.0, music_gain() * 1.5)


static func apply_video() -> void:
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_vsync_mode(
		DisplayServer.VSYNC_ENABLED if bool(get_value("video", "vsync")) else DisplayServer.VSYNC_DISABLED)
	if bool(get_value("video", "fullscreen")):
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		var size := Vector2i((Vector2(BASE_SIZE) * float(get_value("video", "scale"))).round())
		DisplayServer.window_set_size(size)


const UI_CLASSIC := "classic"
const UI_ENHANCED := "enhanced"
const UI_NOVA_SWIFT := "nova_swift"
const UI_CUSTOM := "custom"

const _UI_FLAGS := ["modern_menu", "modern_dialogs", "modern_hud", "fullscreen_galaxy_map"]


static func ui_mode() -> String:
	var on := {}
	for k in _UI_FLAGS:
		on[k] = bool(get_value("presentation", k))
	var count := on.values().count(true)
	if count == 0:
		return UI_CLASSIC
	if count == _UI_FLAGS.size():
		return UI_NOVA_SWIFT
	if count == 1 and on["fullscreen_galaxy_map"]:
		return UI_ENHANCED
	return UI_CUSTOM


static func apply_ui_mode(mode: String) -> void:
	if mode == UI_CUSTOM:
		return
	for k in _UI_FLAGS:
		var on: bool = mode == UI_NOVA_SWIFT or (mode == UI_ENHANCED and k == "fullscreen_galaxy_map")
		set_value("presentation", k, on)


static func fullscreen_map() -> bool:
	return bool(get_value("presentation", "fullscreen_galaxy_map"))


static func data_candidates() -> PackedStringArray:
	var out := PackedStringArray()
	var env := OS.get_environment("NOVA_DATA_DIR")
	if env != "":
		out.append(env)
	var saved := str(get_value("data", "dir"))
	if saved != "":
		out.append(saved)
	out.append(ProjectSettings.globalize_path("res://") + "../data/base")
	var managed := managed_data_dir()
	if managed not in out:
		out.append(managed)
	out.append(ProjectSettings.globalize_path("user://data"))
	var home := user_home()
	if home != "" :
		out.append(home.path_join(".local/share/NovaSwift/data"))
	return out


static func user_home() -> String:
	var home := OS.get_environment("HOME")
	if home == "":
		home = OS.get_environment("USERPROFILE")
	return home.replace("\\", "/")


## NOVA_DATA_IMPORT_DIR overrides; the updater never touches this folder.
static func managed_data_dir() -> String:
	var ov := OS.get_environment("NOVA_DATA_IMPORT_DIR")
	if ov != "":
		return ov.replace("\\", "/")
	var home := user_home()
	match OS.get_name():
		"Windows":
			var ad := OS.get_environment("APPDATA").replace("\\", "/")
			if ad != "":
				return ad.path_join("NovaSwift/data")
		"macOS":
			if home != "":
				return home.path_join("Library/Application Support/NovaSwift/data")
		_:
			var xdg := OS.get_environment("XDG_DATA_HOME")
			if xdg != "":
				return xdg.path_join("NovaSwift/data")
			if home != "":
				return home.path_join(".local/share/NovaSwift/data")
	return ProjectSettings.globalize_path("user://data")


static func recent_sources() -> PackedStringArray:
	var out := PackedStringArray()
	var v: Variant = get_value("data", "recent")
	if v is Array:
		for p in v:
			out.append(str(p))
	return out


static func add_recent_source(path: String) -> void:
	var list: Array = []
	for p in recent_sources():
		if p != path:
			list.append(p)
	list.push_front(path)
	set_value("data", "recent", list.slice(0, 6))


static func find_data(nova: Object) -> String:
	for dir in data_candidates():
		if DirAccess.dir_exists_absolute(dir) and nova.load_game(dir):
			return dir
	return ""
