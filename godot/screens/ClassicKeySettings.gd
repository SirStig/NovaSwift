# Key Settings (0x0048b280, DITL 4002, 594x353). Cells are items 4-37 over PICT 139 (133 Mac).
# Duplicates allowed while editing but block OK (0x00466c10). Set Default only previews.
extends CanvasLayer

const ClassicDialog = preload("res://ui/classic/ClassicDialog.gd")
const ClassicTheme = preload("res://ui/classic/ClassicTheme.gd")
const Prefs = preload("res://Prefs.gd")
const Controls = preload("res://Controls.gd")

signal closed
signal more_keys
signal changed

## DITL item 4 + n order; "" = no action in the port.
const CELLS: Array = [
	"thrust", "reverse", "turn_right", "turn_left", "afterburner", "",
	"hyperspace_arm", "cycle_hyperspace_link", "hyperjump", "clear_target", "hail_target", "land",
	"fire_primary", "fire_secondary", "secondary_next", "clear_secondary", "target_next", "target_nearest_hostile",
	"escort_panel", "escort_attack", "escort_defend", "escort_hold", "escort_formation",
	"pause_menu", "dismiss_message", "board_target", "", "eject", "self_destruct", "toggle_cloak",
	"galaxy_map", "player_info", "mission_info", "",
]
const FIRST_CELL_ITEM := 4
const ITEM_OK := 0
const ITEM_CANCEL := 1
const ITEM_DEFAULT := 2

## NovaInput_PeekActiveCommand skips DIK 2-5, 0x3a-0x3f, 0x70-0x71 (keys 1-4, Caps Lock, F1-F5).
const UNCAPTURABLE: Array = [KEY_1, KEY_2, KEY_3, KEY_4, KEY_CAPSLOCK, KEY_F1, KEY_F2, KEY_F3, KEY_F4, KEY_F5]
const BARE_MODIFIERS: Array = [KEY_SHIFT, KEY_ALT, KEY_CTRL, KEY_META]

var dialog: Control
var selected: int = 0
var conflict: int = -1

var _nova: Object
var _host: Control
var _snapshot: Dictionary = {}
var _cells: Array = []        # [{box: ColorRect, label: Label, outline: ReferenceRect}]
var _closing: bool = false


## "field:code" strings.
static func signatures(action: String) -> Array[String]:
	var out: Array[String] = []
	if action == "" or not Controls.BINDINGS.has(action):
		return out
	var spec: Dictionary = Controls.effective(action)
	for field in ["keys", "alt_keys", "shift_keys"]:
		for code in spec.get(field, []):
			out.append("%s:%d" % [field, int(code)])
	return out


## e.g. "Alt+X"; blank when unbound.
static func label_for(action: String) -> String:
	if action == "" or not Controls.BINDINGS.has(action):
		return ""
	var spec: Dictionary = Controls.effective(action)
	var keys: Array = spec.get("keys", [])
	var alts: Array = spec.get("alt_keys", [])
	var shifts: Array = spec.get("shift_keys", [])
	if not keys.is_empty():
		return OS.get_keycode_string(int(keys[0]))
	if not alts.is_empty():
		return "Alt+" + OS.get_keycode_string(int(alts[0]))
	if not shifts.is_empty():
		return "Shift+" + OS.get_keycode_string(int(shifts[0]))
	return ""


static func is_capturable(code: int) -> bool:
	return not (code in UNCAPTURABLE)


## 0x0048b6d0: leaves other holders alone; pad and analog bindings untouched.
static func assign(action: String, field: String, code: int) -> void:
	if action == "" or not Controls.BINDINGS.has(action):
		return
	var o: Dictionary = Controls.overrides.get(action, {})
	o["keys"] = []
	o["alt_keys"] = []
	o["shift_keys"] = []
	o[field] = [code]
	Controls.overrides[action] = o


## {} when not capturable.
static func capture_of(event: InputEvent) -> Dictionary:
	if not (event is InputEventKey):
		return {}
	var k: InputEventKey = event
	if not k.pressed or k.echo:
		return {}
	var code: int = int(k.physical_keycode) if int(k.physical_keycode) != 0 else int(k.keycode)
	if code == 0 or code == KEY_ESCAPE or not is_capturable(code):
		return {}
	if code in BARE_MODIFIERS:
		return {"field": "keys", "code": code}
	if k.alt_pressed:
		return {"field": "alt_keys", "code": code}
	if k.shift_pressed:
		return {"field": "shift_keys", "code": code}
	return {"field": "keys", "code": code}


## First CELLS index sharing a key, or -1.
static func first_conflict() -> int:
	var count: Dictionary = {}
	for a in CELLS:
		for s in signatures(str(a)):
			count[s] = int(count.get(s, 0)) + 1
	for i in CELLS.size():
		for s in signatures(str(CELLS[i])):
			if int(count.get(s, 0)) > 1:
				return i
	return -1


func setup(nova: Object) -> void:
	_nova = nova
	layer = 80
	ClassicTheme.setup(nova)
	_snapshot = Controls.overrides.duplicate(true)
	_build()


func _build() -> void:
	var me := self
	var custom: Dictionary = {}
	for c in CELLS.size():
		custom[FIRST_CELL_ITEM + c] = func(parent: Control, rect: Rect2i): me._add_cell(parent, rect, c)
	# The PICT is smaller than the 594x353 window, so it must not size it.
	var frame: int = 139 if ClassicTheme.pict(139) != null else 133
	var bg_tex: Texture2D = ClassicTheme.pict(frame)
	if bg_tex != null:
		custom[3] = func(parent: Control, rect: Rect2i):
			var tr := TextureRect.new()
			tr.texture = bg_tex
			tr.stretch_mode = TextureRect.STRETCH_KEEP
			tr.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			tr.position = Vector2(rect.position)
			tr.size = Vector2(bg_tex.get_size())
			tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			parent.add_child(tr)
	dialog = ClassicDialog.from_ditl(_nova, 4002, {
		"fallback_size": Vector2i(594, 353), "custom": custom,
		"actions": {ITEM_OK: me._ok, ITEM_CANCEL: me._cancel, ITEM_DEFAULT: me._set_default},
		"default_item": ITEM_OK, "cancel_item": ITEM_CANCEL})
	_host = ClassicDialog.modal(self, dialog, 0.55)
	var more := Button.new()
	more.text = "More keys…"
	more.flat = true
	more.modulate = Color(1, 1, 1, 0.7)
	more.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	more.position = Vector2(-50, -40)
	more.pressed.connect(func(): me._more())
	_host.add_child(more)
	_refresh()


func _add_cell(parent: Control, rect: Rect2i, n: int) -> void:
	var box := ColorRect.new()
	box.color = Color(0, 0, 0, 0)
	box.position = Vector2(rect.position)
	box.size = Vector2(rect.size)
	box.mouse_filter = Control.MOUSE_FILTER_STOP
	box.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT:
			select_cell(n))
	var l := Label.new()
	l.set_anchors_preset(Control.PRESET_FULL_RECT)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.clip_text = true
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_override("font", ClassicTheme.body_font())
	l.add_theme_font_size_override("font_size", 12)
	box.add_child(l)
	var ring := ReferenceRect.new()
	ring.set_anchors_preset(Control.PRESET_FULL_RECT)
	ring.border_color = Color.RED
	ring.border_width = 2.0
	ring.editor_only = false
	ring.visible = false
	ring.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(ring)
	parent.add_child(box)
	while _cells.size() <= n:
		_cells.append({})
	_cells[n] = {"box": box, "label": l, "outline": ring}


func select_cell(n: int) -> void:
	selected = clampi(n, 0, CELLS.size() - 1)
	conflict = -1
	_refresh()


func _refresh() -> void:
	for n in _cells.size():
		var c: Dictionary = _cells[n]
		if c.is_empty():
			continue
		var label: Label = c["label"]
		var box: ColorRect = c["box"]
		var ring: ReferenceRect = c["outline"]
		label.text = label_for(str(CELLS[n]))
		var sel: bool = (n == selected)
		box.color = Color.BLACK if sel else Color(0, 0, 0, 0)
		label.add_theme_color_override("font_color", Color.WHITE if sel else Color.BLACK)
		ring.visible = (n == conflict)


func capture(field: String, code: int) -> void:
	var action: String = str(CELLS[selected])
	if action == "":
		selected = (selected + 1) % CELLS.size()
		_refresh()
		return
	assign(action, field, code)
	conflict = -1
	selected = (selected + 1) % CELLS.size()
	_refresh()


func _input(event: InputEvent) -> void:
	var cap: Dictionary = capture_of(event)
	if cap.is_empty():
		return
	get_viewport().set_input_as_handled()
	capture(str(cap["field"]), int(cap["code"]))


func _ok() -> void:
	var clash: int = first_conflict()
	if clash >= 0:
		conflict = clash
		selected = clash
		_refresh()
		return
	Prefs.save()
	Controls.register()
	changed.emit()
	_close()


func _cancel() -> void:
	Controls.overrides = _snapshot.duplicate(true)
	_close()


func _set_default() -> void:
	Controls.overrides = {}
	conflict = -1
	_refresh()


func _more() -> void:
	Controls.overrides = _snapshot.duplicate(true)
	more_keys.emit()
	_close()


func _close() -> void:
	if _closing:
		return
	_closing = true
	closed.emit()
	queue_free()
