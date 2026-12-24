# Make a screen under an overlay inert: Godot focus reaches any CanvasLayer, so a scrim isn't enough. Processing keeps running.
extends RefCounted


static func hold(under: Node) -> Dictionary:
	var tok := {"under": under, "focus": null, "controls": [], "inputs": []}
	if under == null or not under.is_inside_tree():
		return tok
	var fo := under.get_viewport().gui_get_focus_owner()
	if fo != null and (fo == under or under.is_ancestor_of(fo)):
		tok["focus"] = fo
	_walk(under, tok)
	return tok


static func _walk(n: Node, tok: Dictionary) -> void:
	if n is Control:
		var c: Control = n
		if c.focus_mode != Control.FOCUS_NONE:
			tok["controls"].append([c, c.focus_mode])
			if c.has_focus():
				c.release_focus()
			c.focus_mode = Control.FOCUS_NONE
	var flags := 0
	if n.is_processing_input():
		flags |= 1
		n.set_process_input(false)
	if n.is_processing_unhandled_input():
		flags |= 2
		n.set_process_unhandled_input(false)
	if n.is_processing_unhandled_key_input():
		flags |= 4
		n.set_process_unhandled_key_input(false)
	if flags != 0:
		tok["inputs"].append([n, flags])
	for ch in n.get_children():
		_walk(ch, tok)


## `fallback` runs if the opener is gone.
static func release(tok: Dictionary, fallback := Callable()) -> void:
	for pair in tok.get("controls", []):
		if is_instance_valid(pair[0]):
			pair[0].focus_mode = pair[1]
	for pair in tok.get("inputs", []):
		var n: Node = pair[0]
		if not is_instance_valid(n):
			continue
		var f: int = pair[1]
		if f & 1:
			n.set_process_input(true)
		if f & 2:
			n.set_process_unhandled_input(true)
		if f & 4:
			n.set_process_unhandled_key_input(true)
	var fo = tok.get("focus")
	if fo != null and is_instance_valid(fo) and fo.is_inside_tree() and fo.is_visible_in_tree():
		fo.grab_focus.call_deferred()
	elif fallback.is_valid():
		fallback.call_deferred()


static func is_held(tok: Dictionary) -> bool:
	for pair in tok.get("controls", []):
		if is_instance_valid(pair[0]) and pair[0].focus_mode == Control.FOCUS_NONE:
			return true
	return false
