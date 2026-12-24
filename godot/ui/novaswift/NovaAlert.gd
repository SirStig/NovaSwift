# NovaAlert.swift as a NovaDialog. Cancel first; default is the last non-destructive button, never a delete.
# With `text` set, one-argument callbacks get the field text. Returns {layer, dialog, field}.
extends RefCounted

const T = preload("res://ui/novaswift/NovaTheme.gd")
const NC = preload("res://ui/novaswift/NovaControls.gd")
const Chrome = preload("res://ui/novaswift/NovaChrome.gd")


static func show(host: Node, opts: Dictionary) -> Dictionary:
	var layer := CanvasLayer.new()
	layer.layer = 200
	layer.name = "NovaAlert"
	host.add_child(layer)
	var buttons: Array = opts.get("buttons", [])
	if buttons.is_empty():
		buttons = [{"title": "OK", "role": "cancel"}]
	var ordered: Array = buttons.filter(func(b): return b.get("role", "normal") == "cancel")
	ordered.append_array(buttons.filter(func(b): return b.get("role", "normal") != "cancel"))
	var default_i := -1
	for i in ordered.size():
		if ordered[i].get("role", "normal") == "normal":
			default_i = i
	var field: Array = [null]
	var specs: Array = []
	for i in ordered.size():
		var b: Dictionary = ordered[i]
		var cbf: Callable = b.get("cb", Callable())
		specs.append({"text": b.get("title", "OK"), "default": i == default_i or (default_i < 0 and ordered.size() == 1),
			"cancel": b.get("role", "normal") == "cancel", "destructive": b.get("role", "normal") == "destructive",
			"cb": func():
				var f: LineEdit = field[0]
				var text := f.text if f != null else ""
				if is_instance_valid(layer):
					layer.queue_free()
				if cbf.is_valid():
					if f != null and cbf.get_argument_count() >= 1:
						cbf.call(text)
					else:
						cbf.call()})
	var d := Chrome.dialog(layer, {"title": opts.get("title", ""), "width": opts.get("width", 420.0), "buttons": specs})
	var body: VBoxContainer = d.body
	var msg: String = opts.get("message", "")
	if msg != "":
		var l := NC.label(body, msg, "body", "regular", T.WHITE, true)
		l.custom_minimum_size = Vector2(300, 0)
	if opts.has("text"):
		var e := NC.text_field(str(opts.get("placeholder", opts.get("title", ""))), str(opts.text))
		body.add_child(e)
		field[0] = e
		e.select_all()
		Chrome.T_focus(e)
		e.text_submitted.connect(func(_t): if d.default != null: (d.default as BaseButton).pressed.emit())
	d["layer"] = layer
	d["field"] = field[0]
	return d
