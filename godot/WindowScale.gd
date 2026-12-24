# Keeps 1 logical pixel = 1 screen point (window pixels / backing scale), so a larger screen shows more space.

extends Node


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	get_window().size_changed.connect(_apply)
	_apply()


func _apply() -> void:
	var win := get_window()
	var scale := maxf(1.0, DisplayServer.screen_get_scale(win.current_screen))
	win.content_scale_size = Vector2i((Vector2(win.size) / scale).round())
